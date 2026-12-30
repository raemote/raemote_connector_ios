import SwiftUI

/// A destination in the root navigation stack.
///
/// `.app` carries the app it shows (`AppKey`), so a pushed screen knows exactly
/// which server and app it belongs to without consulting any manager, and two
/// identically-named apps on different servers are different destinations.
enum Route: Hashable {
    case server(Server)
    case app(AppKey)
    /// A live SSH shell. The session lives in `SSHSessionStore`, so pushing
    /// and popping this route hides/reveals a surface without killing the shell.
    case sshSession(SSHSessionKey)
}

/// The SSH login sheet's target, including the username remembered in Recent.
private struct SSHLoginTarget: Identifiable {
    let server: Server
    let username: String?

    var id: String { server.nodeId }
}

/// The root's tabs: apps the user has used, the servers they live on, and the
/// notification history from those servers.
enum RootTab: Hashable {
    case recent
    case paired
    case notifications
}

/// Keeps every live terminal in step with the resolved app appearance.
/// Isolated from `ContentView`'s large body so the environment dependency does
/// not complicate its type-checking.
private struct TerminalAppearanceScope<Content: View>: View {
    @Environment(\.colorScheme) private var colorScheme
    let content: Content

    init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    var body: some View {
        content
            .onAppear {
                SSHSessionStore.shared.applyAppearance(TerminalScheme(colorScheme))
            }
            .onChange(of: colorScheme) { _, newScheme in
                SSHSessionStore.shared.applyAppearance(TerminalScheme(newScheme))
            }
    }
}

struct ContentView: View {
    @State private var servers: [Server] = []
    @State private var isBinding = false
    @State private var showPairingCancel = false
    @State private var bindingTask: Task<Void, Never>?
    @State private var bindingTimer: Task<Void, Never>?
    @State private var errorMessage: String?
    @State private var showManualSetup = false
    @State private var showAbout = false
    @State private var showPro = false
    @State private var uriInput = ""
    @State private var inputError: String?
    @State private var connectionMonitor: IrohConnectionMonitor
    @State private var irohService: IrohService
    @State private var path: [Route] = []
    /// Which root tab is showing. Starts on **Recent** when there is history,
    /// on **Paired** otherwise (a first-run user has servers to find, not
    /// recents to revisit).
    @State private var selectedTab: RootTab = .recent
    @State private var didChooseInitialTab = false
    @State private var pendingDeepLink: DeepLink?
    /// An app tapped while its server was not connected (see
    /// `requestOpenPrompt`). Presented as an alert; the tap never pushes the
    /// app host on a connection that isn't there.
    @State private var pendingAppOpen: PendingAppOpen?
    /// The connect-and-open attempt the user asked for from that alert. While
    /// it runs the screen narrates it (`appOpenProgressOverlay`), so a wait
    /// started by a tap always looks like work in progress.
    @State private var appOpenAttempt: AppOpenAttempt?
    @State private var appOpenTask: Task<Void, Never>?
    /// The attempt failed: say so, with the server's own reason when there is
    /// one, rather than leaving the user with a dismissed alert.
    @State private var appOpenFailure: String?
    /// Set once after the first successful pairing, to show the network tip.
    @State private var firstPairingName: String?
    /// Throttles the foreground catalog refresh.
    @State private var lastCatalogRefresh: Date = .distantPast
    /// A pending SSH login (from the server detail page or the Recent tab).
    @State private var sshLoginTarget: SSHLoginTarget?
    /// The shared release check: drives the per-server "Update available" row
    /// and the native notification.
    @State private var updateChecker = ServerUpdateChecker.shared
    /// A server-update notification was tapped before the server list was
    /// ready (notably on a cold launch). Resolved after `loadServers()`.
    @State private var pendingNotificationNodeId: String?
    /// A remote push notification tap, resolved after the server list and
    /// catalog are available.
    @State private var pendingPushTarget: RaemoteNotificationTarget?

    @Environment(\.scenePhase) private var scenePhase

    private let storageKey = "boundServers"

    init() {
        let monitor = IrohConnectionMonitor()
        let service = IrohService(monitor: monitor)
        _connectionMonitor = State(initialValue: monitor)
        _irohService = State(initialValue: service)
        PushRegistrationManager.shared.configure(irohService: service)
    }

    var body: some View {
        TerminalAppearanceScope {
            NavigationStack(path: $path) {
            // Three tabs — Recent, Paired, and Notifications — with the
            // system's Liquid Glass tab bar at the bottom. It minimises itself
            // while a tab's list scrolls, which is the behaviour people now
            // expect from a scroll.
            TabView(selection: $selectedTab) {
                Tab("Recent", systemImage: "clock.arrow.circlepath", value: RootTab.recent) {
                    RecentAppsView(
                        entries: RecentAppStore.shared.entries,
                        sshEntries: RecentSSHStore.shared.entries,
                        servers: servers,
                        irohService: irohService,
                        onOpen: { openApp($0) },
                        onOpenSSH: { nodeId, username in
                            openSSH(nodeId: nodeId, username: username)
                        }
                    )
                }
                Tab("Paired", systemImage: "server.rack", value: RootTab.paired) {
                    pairedList
                }
                Tab("Notifications", systemImage: "bell", value: RootTab.notifications) {
                    NotificationHistoryView(
                        servers: servers,
                        onOpen: { target in
                            pendingPushTarget = target
                            resolvePendingPushNotification()
                        }
                    )
                }
            }
            .modifier(MinimizingTabBar())
            // No title: the screen is the recent row and the server list. An
            // empty inline bar keeps the "+" button without the large-title
            // block that used to sit above everything.
            .navigationTitle("")
            .navigationBarTitleDisplayMode(.inline)
            .navigationDestination(for: Route.self) { route in
                destination(for: route)
            }
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Menu {
                        Button("Scan QR Code", systemImage: "qrcode.viewfinder") {
                            ScannerPresentation.present { QRScannerScreen() }
                        }
                        Button("Manual Setup") {
                            uriInput = ""
                            inputError = nil
                            showManualSetup = true
                        }
                        Divider()
                        if RaemoteFeatures.proEnabled {
                            Button("Subscription", systemImage: "sparkles") {
                                showPro = true
                            }
                        }
                        Button("About Raemote", systemImage: "info.circle") {
                            showAbout = true
                        }
                    } label: {
                        if isBinding {
                            ProgressView()
                        } else {
                            Image(systemName: "plus")
                        }
                    }
                    .disabled(isBinding)
                }
            }
            .alert("Invalid URI", isPresented: .constant(inputError != nil)) {
                Button("OK") { inputError = nil }
            } message: {
                if let inputError {
                    Text(inputError)
                }
            }
            .alert("Binding Failed", isPresented: .constant(errorMessage != nil)) {
                Button("OK") { errorMessage = nil }
            } message: {
                if let errorMessage {
                    Text(errorMessage)
                }
            }
            .alert(
                "Connected to \(firstPairingName ?? "your server")",
                isPresented: .constant(firstPairingName != nil)
            ) {
                Button("Got it") { firstPairingName = nil }
            } message: {
                Text("Try opening this server on both Wi-Fi and cellular to confirm it works.")
            }
            .alert("Pair to this server?", isPresented: .constant(pendingPairing != nil)) {
                Button("Pair") {
                    if let pending = pendingPairing {
                        pendingPairing = nil
                        beginBinding(nodeId: pending.nodeId, token: pending.token)
                    }
                }
                Button("Cancel", role: .cancel) { pendingPairing = nil }
            } message: {
                Text("Connect to the server ending in …\(pendingPairing?.nodeId.suffix(8) ?? "")?")
            }
            .alert(appOpenTitle, isPresented: .constant(pendingAppOpen != nil)) {
                Button(pendingAppOpen?.isConnecting == true ? "Wait & Open" : "Connect & Open") {
                    connectAndOpenPendingApp()
                }
                Button("Not Now", role: .cancel) { pendingAppOpen = nil }
            } message: {
                Text(appOpenMessage)
            }
            .alert("Couldn’t connect", isPresented: .constant(appOpenFailure != nil)) {
                Button("OK") { appOpenFailure = nil }
            } message: {
                if let appOpenFailure {
                    Text(appOpenFailure)
                }
            }
            .sheet(isPresented: $showManualSetup) {
                manualSetupSheet
            }
            .sheet(isPresented: $showAbout) {
                AboutView(nodeIds: servers.map(\.nodeId), irohService: irohService)
            }
            .sheet(isPresented: $showPro) {
                ProSubscriptionView()
            }
            .sheet(item: $sshLoginTarget) { target in
                SSHLoginSheet(
                    server: target.server,
                    irohService: irohService,
                    initialUsername: target.username
                ) { key in
                    path.append(.sshSession(key))
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: .qrScannerScanned)) { note in
                guard let uri = note.object as? String else { return }
                print("[ContentView] received scanned URI")
                uriInput = uri
                startBinding()
            }
            .onReceive(NotificationCenter.default.publisher(for: .serverUpdateNotificationTapped)) { _ in
                consumePendingServerUpdateNotification()
            }
            .onReceive(NotificationCenter.default.publisher(for: .raemoteNotificationTapped)) { _ in
                NotificationHistoryStore.shared.reload()
                consumePendingPushNotification()
            }
            .overlay {
                if isBinding {
                    bindingProgressOverlay
                }
            }
            .overlay {
                if let appOpenAttempt {
                    appOpenProgressOverlay(appOpenAttempt)
                }
            }
            .task {
                await bootstrap()
            }
            .onChange(of: scenePhase) { _, phase in
                handleScenePhaseChange(phase)
            }
            .onOpenURL { handleDeepLink($0) }
            }
        }
    }

    private func handleScenePhaseChange(_ phase: ScenePhase) {
        if phase == .background {
            // SSH shells belong to the foreground: switching apps, locking the
            // screen, or the system suspending the app ends every live session
            // and its connection. A brief .inactive (Control Center, a system
            // alert) does not.
            SSHSessionStore.shared.closeAll()
            // The serve connection(s) will be frozen by suspension too. Drop
            // them now so returning to the app dials a fresh connection
            // instead of probing a stale one until its timeouts expire; a new
            // connection also supersedes the old one on the server.
            let service = irohService
            Task { await service.suspendForBackground() }
            return
        }
        guard phase == .active else { return }
        NotificationHistoryStore.shared.reload()
        consumePendingServerUpdateNotification()
        consumePendingPushNotification()
        Task {
            await PushRegistrationManager.shared.refreshAuthorizationStatus()
            await refreshAfterActivation()
        }
    }

    /// The iOS 26 tab bar hides itself while the list scrolls — the behaviour
    /// the system's own apps show. Guarded because the app still deploys back
    /// to 18.6, where the bar simply stays put.
    private struct MinimizingTabBar: ViewModifier {
        func body(content: Content) -> some View {
            if #available(iOS 26.0, *) {
                content.tabBarMinimizeBehavior(.onScrollDown)
            } else {
                content
            }
        }
    }

    /// The **Paired** tab: one row per known server. Tapping one opens its app
    /// catalog; swiping deletes it.
    private var pairedList: some View {
        List {
            if servers.isEmpty {
                ContentUnavailableView(
                    "No Servers Yet",
                    systemImage: "server.rack",
                    description: Text("On your computer run “raemote pair”, then tap + and scan.")
                )
            } else {
                ForEach(servers) { server in
                    NavigationLink(value: Route.server(server)) {
                        serverRow(server)
                    }
                }
                .onDelete(perform: deleteServers)
            }
        }
        .raemoteListStyle()
    }

    // MARK: - Server updates

    private func isServerUpdateAvailable(_ server: Server) -> Bool {
        updateChecker.updateAvailable(for: server.serverVersion)
    }

    /// Root-level destinations. Extracted from `body` so the type-checker does
    /// not have to solve one enormous expression.
    @ViewBuilder
    private func destination(for route: Route) -> some View {
        switch route {
        case .server(let server):
            ServerDetailView(
                server: server,
                irohService: irohService,
                monitor: connectionMonitor,
                onAppsUpdated: { updateServerApps(nodeId: server.nodeId, apps: $0) },
                onAliasChange: { updateServerAlias(nodeId: server.nodeId, alias: $0) },
                onReportedName: { updateServerReportedName(nodeId: server.nodeId, reportedName: $0) },
                onVersion: { updateServerVersion(nodeId: server.nodeId, version: $0) },
                onOpenApp: { openApp($0) },
                onOpenSSH: {
                    openSSH(nodeId: server.nodeId)
                }
            )
        case .app(let key):
            AppHostView(
                key: key,
                irohService: irohService,
                monitor: connectionMonitor
            )
        case .sshSession(let key):
            SSHHostView(key: key, store: SSHSessionStore.shared)
        }
    }

    // MARK: - Manual Setup Sheet
    private var manualSetupSheet: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("raemote://bind?node=...&token=...", text: $uriInput)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                } header: {
                    Text("Pairing link")
                } footer: {
                    RaemoteNote(
                        "Run “raemote pair” on the server to get this link.",
                        helpTitle: "Manual setup",
                        helpMessage: "On the server, run “raemote pair” to print a QR code and a link like raemote://bind?node=…&token=… Paste the whole link here."
                    )
                }
            }
            .raemoteListStyle()
            .navigationTitle("Connect to Server")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") {
                        showManualSetup = false
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Connect") {
                        startBinding()
                    }
                    .disabled(uriInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            .interactiveDismissDisabled()
        }
    }

    // MARK: - Binding Progress

    private var bindingProgressOverlay: some View {
        ZStack {
            Color.black.opacity(0.4)
                .ignoresSafeArea()

            VStack(spacing: 14) {
                ProgressView()
                    .controlSize(.large)
                Text(showPairingCancel ? "Still connecting…" : "Connecting…")
                    .font(.headline)
                if showPairingCancel {
                    RaemoteSecondaryButton("Cancel Pairing") {
                        cancelBinding()
                    }
                    .frame(maxWidth: 180)
                }
            }
            .padding(24)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
        }
    }

    // MARK: - Actions

    /// A parsed pairing URI awaiting the user's confirmation. Pairing must
    /// never start without showing which node the user is about to trust: a
    /// decoy QR/link otherwise enrolls the phone on an attacker's server
    /// silently (target identity only appears after a successful bind).
    @State private var pendingPairing: (nodeId: String, token: String)?

    /// Parse the pasted/scanned link and stage pairing for confirmation.
    private func startBinding() {
        let trimmed = uriInput.trimmingCharacters(in: .whitespacesAndNewlines)

        guard let (nodeId, token) = Self.parseRaemoteURI(trimmed) else {
            inputError = "Could not parse URI. Make sure it starts with `raemote://bind?node=...&token=...`."
            return
        }

        showManualSetup = false
        pendingPairing = (nodeId: nodeId, token: token)
    }

    /// Pair in the background. There is no hard timeout: after 15s the overlay
    /// offers a Cancel Pairing button instead of failing on its own.
    private func beginBinding(nodeId: String, token: String) {
        guard !isBinding else { return }
        isBinding = true
        showPairingCancel = false

        let timer = Task {
            try? await Task.sleep(for: .seconds(15))
            guard !Task.isCancelled else { return }
            showPairingCancel = true
        }
        bindingTimer = timer

        bindingTask = Task {
            defer {
                timer.cancel()
                isBinding = false
                showPairingCancel = false
                bindingTimer = nil
                bindingTask = nil
            }

            do {
                print("[ContentView] binding to node \(nodeId.prefix(16))...")
                try await irohService.bind(serverNodeId: nodeId, token: token)
                print("[ContentView] fetching catalog...")
                let apps = try await irohService.fetchCatalog(nodeId: nodeId)
                print("[ContentView] got \(apps.count) app(s): \(apps.map(\.name))")

                let existing = servers.first(where: { $0.nodeId == nodeId })
                var server = Server(
                    nodeId: nodeId,
                    name: existing?.name ?? "",
                    reportedName: existing?.reportedName,
                    serverVersion: existing?.serverVersion,
                    apps: apps
                )
                // Ask the server for its own name (best effort).
                if let info = try? await irohService.fetchServerInfo(nodeId: nodeId) {
                    if !info.name.isEmpty {
                        server.reportedName = info.name
                    }
                    if let version = info.version, !version.isEmpty {
                        server.serverVersion = version
                    }
                }

                let isFirstPairing = servers.isEmpty
                if let idx = servers.firstIndex(where: { $0.nodeId == nodeId }) {
                    servers[idx] = server
                } else {
                    servers.append(server)
                }
                AppIconStore.shared.register(nodeId: nodeId, apps: apps)
                saveServers()
                // Show the server that was just paired.
                selectedTab = .paired

                if isFirstPairing, OnboardingStore.shouldShowNetworkTip() {
                    OnboardingStore.markNetworkTipShown()
                    firstPairingName = server.displayName
                }
            } catch is CancellationError {
                // The user cancelled pairing; no error to show.
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    /// Abort an in-flight pairing (also called from the overlay's button).
    private func cancelBinding() {
        bindingTimer?.cancel()
        bindingTask?.cancel()
        bindingTimer = nil
        bindingTask = nil
        isBinding = false
        showPairingCancel = false
    }

    // MARK: - Presenting apps

    /// Open an app — but only once its server is actually connected.
    ///
    /// Pushing the app host before the connection is up mounts a Safari view on
    /// a tunnel that does not exist yet: the user gets an open-ended
    /// "connecting" screen for a page that could not possibly load, and the
    /// only way out is backing out of it. So a tap on a server that is still
    /// connecting — or simply not connected — explains itself instead, and
    /// offers to do the connecting. Called from the server detail and the
    /// Recent row; deep links are deliberately exempt (an explicit
    /// `raemote://open` intent lands on the narrating connection gate, which
    /// still never shows a page before the tunnel is there).
    ///
    /// (While the host is already on top — e.g. a deep link — this just swaps
    /// the active session; `pathAfterOpen` leaves the path alone.)
    private func openApp(_ key: AppKey) {
        guard case .connected = connectionMonitor.state(for: key.nodeId) else {
            requestOpenPrompt(key)
            return
        }
        present(key)
        path = Self.pathAfterOpen(from: path, opening: key)
    }

    /// Record the app as recently used and push its host. The caller owns the
    /// navigation path.
    private func present(_ key: AppKey) {
        RecentAppStore.shared.record(key)
    }

    /// Push exactly one app host, however deep the stack already is. Opening the
    /// app that is already on top changes nothing (it is the same destination),
    /// and opening another app while one is hosted replaces it rather than
    /// stacking a second host behind it.
    static func pathAfterOpen(from current: [Route], opening key: AppKey) -> [Route] {
        if case .app = current.last { return current }
        return current + [.app(key)]
    }

    // MARK: - Opening an app on a server that is not connected

    /// Explain why nothing opened, and let the user start the wait from here.
    private func requestOpenPrompt(_ key: AppKey) {
        let isConnecting: Bool
        if case .connecting = connectionMonitor.state(for: key.nodeId) {
            isConnecting = true
        } else {
            isConnecting = false
        }
        pendingAppOpen = PendingAppOpen(
            key: key,
            appName: key.app,
            serverName: serverDisplayName(key.nodeId),
            isConnecting: isConnecting
        )
    }

    private func serverDisplayName(_ nodeId: String) -> String {
        servers.first { $0.nodeId == nodeId }?.displayName ?? "your server"
    }

    private var appOpenTitle: String {
        guard let pending = pendingAppOpen else { return "" }
        return pending.isConnecting
            ? "\(pending.appName) is almost there"
            : "\(pending.appName) isn’t connected yet"
    }

    private var appOpenMessage: String {
        guard let pending = pendingAppOpen else { return "" }
        if pending.isConnecting {
            return "\(pending.serverName) is still connecting."
        }
        return "\(pending.serverName) isn’t connected yet."
    }

    /// Do what the alert offered: dial (or join the dial already in flight),
    /// then open the app if the server answers.
    private func connectAndOpenPendingApp() {
        guard let pending = pendingAppOpen else { return }
        pendingAppOpen = nil
        appOpenTask?.cancel()
        appOpenAttempt = AppOpenAttempt(nodeId: pending.key.nodeId, appName: pending.appName)
        appOpenTask = Task {
            await irohService.validateConnection(nodeId: pending.key.nodeId)
            guard !Task.isCancelled else { return }
            appOpenAttempt = nil
            appOpenTask = nil
            let state = connectionMonitor.state(for: pending.key.nodeId)
            guard case .connected = state else {
                appOpenFailure = Self.failureMessage(for: state, serverName: pending.serverName)
                return
            }
            openApp(pending.key)
        }
    }

    private func cancelAppOpen() {
        appOpenTask?.cancel()
        appOpenTask = nil
        appOpenAttempt = nil
    }

    /// What a failed connect-and-open says. Pure, so the wording is testable and
    /// stays honest: the server's own reason is passed through when there is
    /// one, instead of a generic "something went wrong".
    static func failureMessage(for state: IrohConnectionState, serverName: String) -> String {
        var message = "Raemote couldn’t reach \(serverName)."
        if case .disconnected(let reason) = state, let reason, !reason.isEmpty {
            message += "\n\n\(reason)"
        }
        return message + "\n\nMake sure the computer is awake and online."
    }

    /// A wait the user started by tapping an app, made visible: what the client
    /// is doing, how long it has been doing it, and a way out. The copy comes
    /// from `ConnectionCopy` — the same narration the server detail screen
    /// uses — so the two surfaces never tell different stories.
    private func appOpenProgressOverlay(_ attempt: AppOpenAttempt) -> some View {
        TimelineView(.periodic(from: .now, by: 0.5)) { timeline in
            let progress = connectionMonitor.progress(for: attempt.nodeId)
            let elapsed = progress?.elapsed(now: timeline.date) ?? 0
            let line = ConnectionCopy.line(for: progress?.stage ?? .knocking, elapsed: elapsed)
            VStack(spacing: 10) {
                ProgressView()
                Text("Opening \(attempt.appName)")
                    .font(.headline)
                Text(line)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .lineLimit(2, reservesSpace: true)
                    .frame(maxWidth: .infinity, alignment: .center)
                    .contentTransition(.opacity)
                    .animation(.easeInOut(duration: 0.22), value: line)
                Text(ConnectionCopy.elapsedText(elapsed))
                    .font(.footnote.monospacedDigit())
                    .foregroundStyle(.secondary)
                if let hint = ConnectionCopy.hint(elapsed: elapsed) {
                    Text(hint)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .lineLimit(2)
                }
                RaemoteSecondaryButton("Cancel") { cancelAppOpen() }
                    .frame(maxWidth: 180)
                    .padding(.top, 2)
            }
            .padding(22)
            .frame(maxWidth: 320)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 20))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.black.opacity(0.18))
    }

    /// An app the user asked to open while its server was unreachable.
    private struct PendingAppOpen: Identifiable {
        let key: AppKey
        let appName: String
        let serverName: String
        /// The server was already dialing when the tap arrived — which changes
        /// both the wording and the button the alert offers.
        let isConnecting: Bool
        var id: String { "\(key.nodeId)/\(key.app)" }
    }

    /// A connect-and-open in flight, driven from the alert above.
    private struct AppOpenAttempt: Equatable {
        let nodeId: String
        let appName: String
    }

    private func serverRow(_ server: Server) -> some View {
        HStack(spacing: RaemoteMetrics.spacing) {
            RaemoteIcon(systemName: "server.rack")
            VStack(alignment: .leading, spacing: 3) {
                Text(server.displayName)
                    .font(.headline)
                    .lineLimit(1)
                if !server.name.trimmingCharacters(in: .whitespaces).isEmpty,
                   let reported = server.reportedName, !reported.isEmpty {
                    Text(reported)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Text("\(server.apps.count) app\(server.apps.count == 1 ? "" : "s")")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            if isServerUpdateAvailable(server) {
                Image(systemName: "arrow.down.circle.fill")
                    .foregroundStyle(.orange)
                    .accessibilityLabel("Update available")
            }
        }
        .padding(.vertical, 2)
    }

    // MARK: - URI Parser

    static func parseRaemoteURI(_ uri: String) -> (nodeId: String, token: String)? {
        guard let url = URL(string: uri),
              url.scheme == "raemote",
              url.host == "bind",
              let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let items = components.queryItems,
              let node = items.first(where: { $0.name == "node" })?.value,
              let token = items.first(where: { $0.name == "token" })?.value,
              !node.isEmpty,
              !token.isEmpty
        else { return nil }
        return (node, token)
    }

    // MARK: - Persistence

    private func deleteServers(at offsets: IndexSet) {
        let removed = offsets.map { servers[$0] }
        servers.remove(atOffsets: offsets)
        saveServers()
        // Sessions of a deleted server would keep dialing a node the user no
        // longer has a list entry for. Forgetting its recents is what cleanup
        // now means — an app screen owns its own proxy and dies with it.
        for server in removed {
            RecentAppStore.shared.removeAll(nodeId: server.nodeId)
            RecentSSHStore.shared.removeAll(nodeId: server.nodeId)
            SSHSessionStore.shared.closeAll(nodeId: server.nodeId)
            ProxyPortStore.forget(nodeId: server.nodeId)
            ProxySlugStore.forget(nodeId: server.nodeId)
            NotificationHistoryStore.shared.removeAll(nodeId: server.nodeId)
            PushRegistrationManager.shared.serverRemoved(nodeId: server.nodeId)
        }
        Task { await refreshUpdateNotifications() }
    }

    /// Open an SSH session to a server: resume the hidden live session if
    /// there is one (matching the username when the entry names one), else
    /// show the login sheet. The store keys sessions by node id, so several
    /// servers can keep their shells alive side by side while the app stays
    /// in the foreground.
    private func openSSH(nodeId: String, username: String? = nil) {
        guard let server = servers.first(where: { $0.nodeId == nodeId }) else { return }
        let store = SSHSessionStore.shared
        store.discardFinished(nodeId: nodeId)
        if let live = store.liveSessionRoute(nodeId: nodeId, username: username) {
            store.markOpened(live)
            path.append(.sshSession(live))
        } else {
            sshLoginTarget = SSHLoginTarget(server: server, username: username)
        }
    }

    /// Startup work, pulled out of the view body so the Swift 6 type checker
    /// doesn't time out on one very long modifier chain.
    private func bootstrap() async {
        loadServers()
        NotificationHistoryStore.shared.start()
        NotificationHistoryStore.shared.reload()
        PushRegistrationManager.shared.serversDidChange(servers)
        if RaemoteFeatures.proEnabled {
            RaemoteStoreKitManager.shared.start()
        }
        if !didChooseInitialTab {
            didChooseInitialTab = true
            if RecentAppStore.shared.entries.isEmpty {
                selectedTab = .paired
            }
        }
        if let link = pendingDeepLink {
            resolve(link)
        }
        if let nodeId = ServerUpdateRouter.shared.takePendingNodeId() {
            pendingNotificationNodeId = nodeId
        }
        if let target = RaemoteNotificationRouter.shared.takePendingTarget() {
            pendingPushTarget = target
        }
        resolvePendingServerUpdateNotification()
        resolvePendingPushNotification()
        await refreshAfterActivation()
    }

    /// The release check and catalog refresh can run together. Only after both
    /// settle do we know which servers are genuinely outdated, so the native
    /// notification is posted last.
    private func refreshAfterActivation() async {
        let releaseCheck = Task { await updateChecker.checkIfDue() }
        await refreshCatalogsIfStale()
        await releaseCheck.value
        await refreshUpdateNotifications()
    }

    private func refreshUpdateNotifications() async {
        await ServerUpdateNotifier.shared.refresh(
            servers: servers,
            latestVersion: updateChecker.latestVersion
        )
    }

    /// A notification tap can arrive before the stored server list is loaded
    /// (cold launch) or while the app is already running. The router keeps the
    /// node id until one of those moments consumes it.
    private func consumePendingServerUpdateNotification() {
        guard let nodeId = ServerUpdateRouter.shared.takePendingNodeId() else { return }
        pendingNotificationNodeId = nodeId
        resolvePendingServerUpdateNotification()
    }

    private func resolvePendingServerUpdateNotification() {
        guard let nodeId = pendingNotificationNodeId else { return }
        guard let server = servers.first(where: { $0.nodeId == nodeId }) else {
            // Once the list is known, an id that is no longer paired has no
            // destination (the server may have been deleted meanwhile).
            if !servers.isEmpty { pendingNotificationNodeId = nil }
            return
        }
        pendingNotificationNodeId = nil
        selectedTab = .paired
        path = [.server(server)]
    }

    /// A remote notification tap can arrive before the paired-server list is
    /// loaded (cold launch) or while the app is already running. Keep it until
    /// the list is available, then resolve it to a real destination.
    private func consumePendingPushNotification() {
        guard let target = RaemoteNotificationRouter.shared.takePendingTarget() else { return }
        pendingPushTarget = target
        resolvePendingPushNotification()
    }

    private func resolvePendingPushNotification() {
        guard let target = pendingPushTarget else { return }
        guard let server = servers.first(where: { $0.nodeId == target.nodeId }) else {
            if !servers.isEmpty { pendingPushTarget = nil }
            return
        }
        pendingPushTarget = nil
        selectedTab = .paired
        switch target {
        case .server(let nodeId):
            guard nodeId == server.nodeId else { return }
            path = [.server(server)]
        case .app(let nodeId, let appName, _):
            guard nodeId == server.nodeId else { return }
            path = [.server(server)]
            guard let app = server.apps.first(where: { $0.name == appName }) else {
                // The server detail's normal refresh path explains a missing
                // app; never open an arbitrary URL from a notification.
                return
            }
            let key = AppKey(nodeId: nodeId, app: app.name)
            RecentAppStore.shared.record(key)
            path.append(.app(key))
        case .ssh(let nodeId, let username):
            guard nodeId == server.nodeId else { return }
            path = [.server(server)]
            openSSH(nodeId: nodeId, username: username)
        }
    }

    private func loadServers() {
        guard let data = UserDefaults.standard.data(forKey: storageKey),
              let decoded = try? JSONDecoder().decode([Server].self, from: data)
        else { return }
        servers = decoded
        registerAppIcons()
        PushRegistrationManager.shared.serversDidChange(servers)
    }

    /// Tell the icon store where each catalog app keeps its favicon, so rows
    /// and the Recent chips can load icons by `(nodeId, app)` alone.
    private func registerAppIcons() {
        for server in servers {
            AppIconStore.shared.register(nodeId: server.nodeId, apps: server.apps)
        }
    }

    private func saveServers() {
        guard let data = try? JSONEncoder().encode(servers) else { return }
        UserDefaults.standard.set(data, forKey: storageKey)
        PushRegistrationManager.shared.serversDidChange(servers)
    }

    // MARK: - Deep links

    /// Handle a `raemote://` URL. The `raemote` scheme is registered in
    /// `Info.plist`, so iOS launches the app for a matching link.
    private func handleDeepLink(_ url: URL) {
        guard let link = DeepLink(url: url) else { return }
        pendingDeepLink = link
        resolve(link)
    }

    /// Navigate to a deep link's server (and app, when it is cached). Keeps the
    /// link pending if the server isn't bound yet, so it can be resolved after
    /// the stored servers load.
    private func resolve(_ link: DeepLink) {
        guard let nodeId = link.nodeId,
              let server = servers.first(where: { $0.nodeId == nodeId }) else {
            return
        }
        if link.kind == .ssh {
            pendingDeepLink = nil
            selectedTab = .paired
            path = [.server(server)]
            openSSH(nodeId: nodeId, username: link.username)
            return
        }
        var newPath: [Route] = [.server(server)]
        if let appName = link.appName,
           let app = server.apps.first(where: { $0.name == appName }) {
            let key = AppKey(nodeId: nodeId, app: app.name)
            RecentAppStore.shared.record(key)
            newPath.append(.app(key))
        }
        pendingDeepLink = nil
        path = newPath
    }

    /// Refresh every paired server's catalog when the app returns to the
    /// foreground (throttled). This is what makes a server that newly reports
    /// app icons picked up without the user hunting for "Refresh Apps" — and
    /// the icon rows refetch when the descriptor changes.
    private func refreshCatalogsIfStale() async {
        guard Date().timeIntervalSince(lastCatalogRefresh) > 60 else { return }
        lastCatalogRefresh = .now
        for server in servers {
            if let info = try? await irohService.fetchServerInfo(nodeId: server.nodeId) {
                applyServerInfo(info, nodeId: server.nodeId)
            }
            guard let apps = try? await irohService.fetchCatalog(nodeId: server.nodeId) else {
                continue
            }
            updateServerApps(nodeId: server.nodeId, apps: apps)
        }
    }

    /// Persist a refreshed app list coming back from `ServerDetailView`.
    private func updateServerApps(nodeId: String, apps: [AppInfo]) {
        guard let index = servers.firstIndex(where: { $0.nodeId == nodeId }) else { return }
        servers[index].apps = apps
        AppIconStore.shared.register(nodeId: nodeId, apps: apps)
        saveServers()
    }

    /// Persist the user's alias for a server.
    private func updateServerAlias(nodeId: String, alias: String) {
        guard let index = servers.firstIndex(where: { $0.nodeId == nodeId }) else { return }
        servers[index].name = alias
        saveServers()
    }

    /// Persist the name the server reports about itself.
    private func updateServerReportedName(nodeId: String, reportedName: String) {
        guard let index = servers.firstIndex(where: { $0.nodeId == nodeId }) else { return }
        guard servers[index].reportedName != reportedName else { return }
        servers[index].reportedName = reportedName
        saveServers()
    }

    /// Persist the server's reported raemote version.
    private func updateServerVersion(nodeId: String, version: String) {
        guard let index = servers.firstIndex(where: { $0.nodeId == nodeId }) else { return }
        guard servers[index].serverVersion != version else { return }
        servers[index].serverVersion = version
        saveServers()
        Task { await refreshUpdateNotifications() }
    }

    /// Apply `/_hub/info` to the saved server row, persisting only on changes.
    private func applyServerInfo(_ info: IrohService.ServerInfo, nodeId: String) {
        guard let index = servers.firstIndex(where: { $0.nodeId == nodeId }) else { return }
        var changed = false
        if let version = info.version, !version.isEmpty,
           servers[index].serverVersion != version {
            servers[index].serverVersion = version
            changed = true
        }
        if !info.name.isEmpty, servers[index].reportedName != info.name {
            servers[index].reportedName = info.name
            changed = true
        }
        if changed { saveServers() }
    }
}

#Preview {
    ContentView()
}
