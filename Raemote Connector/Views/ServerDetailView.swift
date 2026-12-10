import SwiftUI

struct ServerDetailView: View {
    let server: Server
    /// The shared once-a-day release check; observed so the update row appears
    /// as soon as the latest version is known.
    @State private var updateChecker = ServerUpdateChecker.shared
    let irohService: IrohService
    let monitor: IrohConnectionMonitor
    let onAppsUpdated: ([AppInfo]) -> Void
    let onAliasChange: (String) -> Void
    let onReportedName: (String) -> Void
    let onVersion: (String) -> Void
    /// The user tapped an app; the root list owns the navigation stack, so it
    /// presents the app (which gates on the connection first).
    let onOpenApp: (AppKey) -> Void
    /// The user tapped the distinct SSH row; the root presents the login sheet.
    let onOpenSSH: () -> Void

    @State private var apps: [AppInfo]
    /// Optional launch paths (e.g. `/?token=…`) keyed by the server's name for
    /// the app (`AppLaunchStore`).
    @State private var launchPaths: [String: String]
    @State private var alias: String
    /// The name the server reports about itself. Local state (not the pushed
    /// snapshot) so the title reflects a name fetched after this view appeared.
    @State private var reportedName: String?
    /// The raemote version this server reports (`/_hub/info`).
    @State private var serverVersion: String?
    @State private var isRefreshing = false
    /// Whether this server has opted into SSH forwarding (`/_hub/info`).
    /// `false` also covers older servers that don't report the capability.
    @State private var sshEnabled = false
    /// An invitation is being minted (may reconnect first); shows progress.
    @State private var isCreatingInvitation = false
    @State private var refreshError: String?
    @State private var showRename = false
    @State private var renameText = ""
    /// The app whose launch path is being edited, if any.
    @State private var launchPrompt: AppInfo?
    @State private var launchText = ""
    @State private var invitation: InvitationPresentation?
    /// The invite sheet (the access picker, then the minted QR — the sheet's
    /// content swaps in place once `invitation` is set).
    @State private var showInviteSheet = false
    /// This device's reported scope for the access picker (`nil` on servers
    /// that predate per-device scopes — then the picker never shows).
    @State private var deviceAccess: DeviceAccess?
    /// Mint failure shown *inside* the access picker (the sheet covers the
    /// screen, so the root view's alert would not be visible).
    @State private var inviteError: String?
    /// The hidden connection-diagnosis modal (long-press the status line, or
    /// the "…" menu's Connection Logs item).
    @State private var showConnectionLogs = false
    /// The "Server Info…" sheet — the full node id lives there, not on the
    /// main screen.
    @State private var showServerInfo = false
    /// This device's SSH public key / export screen.
    @State private var showSSHKey = false
    /// Push notification settings, key registration, and the premium plan.
    @State private var showPushSettings = false
    /// Instructions for applying a server update.
    @State private var showUpdateSheet = false

    /// A minted invitation presented in a sheet.
    private struct InvitationPresentation: Identifiable {
        let id = UUID()
        let uri: String
        let expiresAt: Date
    }

    @Environment(\.scenePhase) private var scenePhase

    init(
        server: Server,
        irohService: IrohService,
        monitor: IrohConnectionMonitor,
        onAppsUpdated: @escaping ([AppInfo]) -> Void,
        onAliasChange: @escaping (String) -> Void,
        onReportedName: @escaping (String) -> Void,
        onVersion: @escaping (String) -> Void,
        onOpenApp: @escaping (AppKey) -> Void,
        onOpenSSH: @escaping () -> Void
    ) {
        self.server = server
        self.irohService = irohService
        self.monitor = monitor
        self.onAppsUpdated = onAppsUpdated
        self.onAliasChange = onAliasChange
        self.onReportedName = onReportedName
        self.onVersion = onVersion
        self.onOpenApp = onOpenApp
        self.onOpenSSH = onOpenSSH
        _apps = State(initialValue: server.apps)
        _launchPaths = State(initialValue: AppLaunchStore.paths(nodeId: server.nodeId))
        _alias = State(initialValue: server.name)
        _reportedName = State(initialValue: server.reportedName)
        _serverVersion = State(initialValue: server.serverVersion)
    }

    var body: some View {
        List {
            Section {
                statusLine
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                    .listRowInsets(EdgeInsets(top: 6, leading: 16, bottom: 2, trailing: 16))
            }

            if let latest = updateChecker.latestVersion,
               let version = serverVersion,
               ServerUpdateChecker.isNewer(latest, than: version) {
                Section {
                    Button {
                        showUpdateSheet = true
                    } label: {
                        HStack(spacing: 12) {
                            Image(systemName: "arrow.down.circle.fill")
                                .font(.title3)
                                .foregroundStyle(.orange)
                                .frame(width: 32, height: 32)
                                .background(.orange.opacity(0.14), in: .circle)
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Server Update Available")
                                    .font(.body)
                                    .foregroundStyle(.primary)
                                Text("Raemote \(version) → \(latest)")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Image(systemName: "chevron.right")
                                .font(.caption)
                                .foregroundStyle(.tertiary)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }

            if sshEnabled {
                Section {
                    Button(action: onOpenSSH) {
                        HStack(spacing: 12) {
                            Image(systemName: "terminal.fill")
                                .font(.title3)
                                .foregroundStyle(.orange)
                                .frame(width: 32, height: 32)
                                .background(.orange.opacity(0.14), in: .circle)
                            VStack(alignment: .leading, spacing: 2) {
                                Text("SSH Shell")
                                    .font(.body)
                                    .foregroundStyle(.primary)
                                Text("Terminal on this computer")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Image(systemName: "chevron.right")
                                .font(.caption)
                                .foregroundStyle(.tertiary)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)

                    Button {
                        showSSHKey = true
                    } label: {
                        HStack(spacing: 12) {
                            Image(systemName: "key.fill")
                                .font(.title3)
                                .foregroundStyle(.blue)
                                .frame(width: 32, height: 32)
                                .background(.blue.opacity(0.14), in: .circle)
                            VStack(alignment: .leading, spacing: 2) {
                                Text("SSH Public Key")
                                    .font(.body)
                                    .foregroundStyle(.primary)
                                Text("Export this device's key")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Image(systemName: "chevron.right")
                                .font(.caption)
                                .foregroundStyle(.tertiary)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                } footer: {
                    Text("The shell uses this device's SSH key when the server account trusts it, with the account password as a fallback. Add the public key to ~/.ssh/authorized_keys for key-only servers.")
                }
            }

            Section {
                Button {
                    showPushSettings = true
                } label: {
                    HStack(spacing: 12) {
                        Image(systemName: "bell.badge.fill")
                            .font(.title3)
                            .foregroundStyle(.purple)
                            .frame(width: 32, height: 32)
                            .background(.purple.opacity(0.14), in: .circle)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Notifications")
                                .font(.body)
                                .foregroundStyle(.primary)
                            Text(PushRegistrationManager.shared.isPushEnabled(nodeId: server.nodeId)
                                 ? "On — raemote notify reaches this iPhone"
                                 : "Off — receive raemote notify alerts")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Image(systemName: "chevron.right")
                            .font(.caption)
                            .foregroundStyle(.tertiary)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            } footer: {
                Text("Notifications are end-to-end encrypted between this server and this iPhone. The Raemote relay only sees routing metadata.")
            }

            Section {
                if apps.isEmpty {
                    ContentUnavailableView {
                        Label("No Apps", systemImage: "app.badge")
                    } description: {
                        Text("Refresh to scan the server for apps. If none appear, make sure they're running on the computer.")
                    } actions: {
                        Button("Scan Again") {
                            Task { await refresh() }
                        }
                        .disabled(isRefreshing)
                    }
                } else {
                    ForEach(apps) { app in
                        appRow(app)
                    }
                }
            }
        }
        .refreshable { await refresh() }
        .navigationTitle(displayTitle)
        .toolbar {
            // One "…" menu for all server actions — add future actions here.
            ToolbarItem(placement: .primaryAction) {
                Menu {
                    Button("Rename…", systemImage: "pencil") {
                        renameText = alias
                        showRename = true
                    }
                    Button("Refresh Apps", systemImage: "arrow.clockwise") {
                        Task { await refresh() }
                    }
                    .disabled(isRefreshing)

                    Divider()

                    Button("Invite Device…", systemImage: "person.badge.plus") {
                        Task { await prepareInvite() }
                    }
                    .disabled(isCreatingInvitation || isRefreshing)

                    Divider()

                    Button("Server Info…", systemImage: "info.circle") {
                        showServerInfo = true
                    }
                    Button("Connection Logs", systemImage: "waveform.path.ecg") {
                        showConnectionLogs = true
                    }
                } label: {
                    // Any server action in flight spins the icon, so it is
                    // always obvious that something is happening.
                    if isRefreshing || isCreatingInvitation {
                        ProgressView()
                    } else {
                        Image(systemName: "ellipsis")
                    }
                }
                .buttonStyle(.bordered)
                .buttonBorderShape(.circle)
                .accessibilityLabel("Server actions")
            }
        }
        .alert("Rename Server", isPresented: $showRename) {
            TextField("Name", text: $renameText)
                .textInputAutocapitalization(.words)
                .autocorrectionDisabled()
            Button("Cancel", role: .cancel) {}
            Button("Save") {
                let trimmed = renameText.trimmingCharacters(in: .whitespacesAndNewlines)
                alias = trimmed
                onAliasChange(trimmed)
            }
        } message: {
            Text(aliasFooter)
        }
        .alert("Launch URL", isPresented: .constant(launchPrompt != nil)) {
            TextField("/?token=…", text: $launchText)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            Button("Cancel", role: .cancel) { launchPrompt = nil }
            Button("Save") {
                if let app = launchPrompt {
                    launchPaths[app.name] = AppLaunchStore.remember(
                        launchText,
                        nodeId: server.nodeId,
                        app: app.name
                    )
                }
                launchPrompt = nil
            }
        } message: {
            Text("Paste the URL the app printed on the server (raemote keeps just its path and query and opens the app with it, so token-gated apps can start). Leave it empty to clear.")
        }
        .alert("Refresh Failed", isPresented: .constant(refreshError != nil)) {
            Button("OK") { refreshError = nil }
        } message: {
            if let refreshError {
                Text(refreshError)
            }
        }
        .sheet(isPresented: $showInviteSheet) {
            if let invitation {
                InviteDeviceView(
                    serverName: displayTitle,
                    uri: invitation.uri,
                    expiresAt: invitation.expiresAt
                )
            } else {
                InviteAccessView(
                    apps: apps,
                    access: deviceAccess,
                    nodeId: server.nodeId,
                    irohService: irohService,
                    isMinting: isCreatingInvitation,
                    errorMessage: inviteError,
                    onCreate: { ports in
                        Task { await mintInvitation(ports: ports, inSheet: true) }
                    }
                )
            }
        }
        .onChange(of: showInviteSheet) { _, shown in
            // A dismissed sheet must not leak a stale QR (or scope) into the
            // next invitation.
            if !shown {
                invitation = nil
                deviceAccess = nil
                inviteError = nil
            }
        }
        .sheet(isPresented: $showConnectionLogs) {
            ConnectionLogView(nodeId: server.nodeId, title: displayTitle, monitor: monitor)
        }
        .sheet(isPresented: $showServerInfo) {
            ServerInfoView(
                title: displayTitle,
                nodeId: server.nodeId,
                appCount: apps.count,
                version: serverVersion
            )
        }
        .sheet(isPresented: $showUpdateSheet) {
            ServerUpdateSheet(
                entries: [
                    ServerUpdateEntry(
                        id: server.nodeId,
                        name: displayTitle,
                        currentVersion: serverVersion
                    )
                ],
                latestVersion: updateChecker.latestVersion ?? "latest"
            )
        }
        .sheet(isPresented: $showSSHKey) {
            SSHKeyView()
        }
        .sheet(isPresented: $showPushSettings) {
            PushSettingsView(server: server, irohService: irohService)
        }
        .task(id: server.nodeId) {
            // Establish/probe the serve connection so the indicator reflects
            // reality as soon as this screen appears.
            await revalidateOnAppear()
        }
        .onChange(of: connectionState) { _, newState in
            // (Re)read the name once the connection is up, in case the first
            // fetch ran before it was ready.
            if case .connected = newState {
                Task { await loadServerInfo() }
            }
        }
        .onChange(of: scenePhase) { _, phase in
            // Lock/unlock or background/foreground: the serve connection may
            // have been torn down while suspended, so revalidate on return.
            guard phase == .active else { return }
            Task { await revalidateOnAppear() }
        }
    }

    private func revalidateOnAppear() async {
        await irohService.validateConnection(nodeId: server.nodeId)
        await loadServerInfo()
    }

    /// Read the name the server reports about itself.
    private func loadServerInfo() async {
        guard case .connected = connectionState else { return }
        guard let info = try? await irohService.fetchServerInfo(nodeId: server.nodeId) else { return }
        sshEnabled = info.sshdEnabled
        if let version = info.version, !version.isEmpty, version != serverVersion {
            serverVersion = version
            onVersion(version)
        }
        if !info.name.isEmpty, info.name != reportedName {
            reportedName = info.name
            onReportedName(info.name)
        }
    }

    /// Prepare an invitation: connect, read this device's access scope, and
    /// decide whether the inviter has a choice to make.
    ///
    /// The access picker only appears when choosing would matter — this
    /// device reported a scope with at least two ports and there are apps to
    /// pick from. Otherwise the classic inherit-everything link is minted
    /// directly, exactly as before. Runs behind `isCreatingInvitation`, which
    /// disables the menu item and spins the toolbar icon.
    private func prepareInvite() async {
        guard !isCreatingInvitation else { return }
        isCreatingInvitation = true
        defer { isCreatingInvitation = false }

        await irohService.validateConnection(nodeId: server.nodeId)
        guard case .connected = connectionState else {
            refreshError = "Not connected to the server. Try again once it reconnects."
            return
        }

        // `nil` on a server that predates per-device scopes — such a server
        // would silently ignore a narrowed invitation, so we must not offer
        // one. A fetch failure is treated the same way (no picker, no claim).
        let access = try? await irohService.fetchDeviceAccess(nodeId: server.nodeId)
        deviceAccess = access
        inviteError = nil

        if InviteAccess.shouldOfferChoice(access: access, apps: apps) {
            showInviteSheet = true
        } else {
            invitation = nil
            // Release the flag: mintInvitation guards on it (the `defer`
            // below re-clears it, which is a no-op).
            isCreatingInvitation = false
            if await mintInvitation(ports: nil, inSheet: false) {
                showInviteSheet = true
            }
        }
    }

    /// Mint a one-time invitation and present it as a QR/link sheet.
    ///
    /// `ports` narrows the grant (`nil` inherits this device's access);
    /// `inSheet` decides where a failure surfaces — inside the access picker,
    /// which covers the screen, or the root view's alert on the direct path.
    /// Can take a few seconds, so it runs behind `isCreatingInvitation`.
    private func mintInvitation(ports: [UInt16]?, inSheet: Bool) async -> Bool {
        guard !isCreatingInvitation else { return false }
        isCreatingInvitation = true
        defer { isCreatingInvitation = false }

        func fail(_ message: String) -> Bool {
            if inSheet {
                inviteError = message
            } else {
                refreshError = message
            }
            return false
        }

        if inSheet { inviteError = nil }
        await irohService.validateConnection(nodeId: server.nodeId)
        guard case .connected = connectionState else {
            return fail("Not connected to the server. Try again once it reconnects.")
        }
        do {
            let invite = try await irohService.createInvitation(
                nodeId: server.nodeId,
                ports: ports
            )
            invitation = InvitationPresentation(
                uri: invite.uri,
                expiresAt: Date(timeIntervalSince1970: TimeInterval(invite.expiresAtUnix))
            )
            return true
        } catch {
            return fail(InviteAccess.mintErrorMessage(error))
        }
    }

    /// Trigger a server-side discovery scan and refresh the app list.
    private func refresh() async {
        isRefreshing = true
        defer { isRefreshing = false }

        await irohService.validateConnection(nodeId: server.nodeId)
        guard case .connected = connectionState else {
            refreshError = "Not connected to the server. Try again once it reconnects."
            return
        }
        await loadServerInfo()

        do {
            let updated = try await irohService.discoverCatalog(nodeId: server.nodeId)
            apps = updated
            onAppsUpdated(updated)
        } catch {
            refreshError = error.localizedDescription
        }
    }

    // MARK: - Connection status

    /// This server's connection state. Keyed by node id, so a *different*
    /// server's connection is never shown here (the NodeId-isolation rule) —
    /// the bug this replaced: a connected server's state leaked into an
    /// unreachable one's detail screen.
    private var connectionState: IrohConnectionState {
        monitor.state(for: server.nodeId)
    }

    /// The quiet connection line — a dot and one word — except while the
    /// client is actually connecting, when it becomes a live narration: a
    /// rotating phrase, an elapsed clock that counts up, and a hint once the
    /// wait stops being ordinary. That is the whole point of the section: a
    /// connection to a laptop across the internet takes seconds in which
    /// nothing visible happens, and one frozen "Connecting…" is what makes
    /// that wait feel like a hang.
    ///
    /// `TimelineView` (not a timer) drives the motion: the copy is a pure
    /// function of `(stage, elapsed)`, so a tick just re-evaluates it and the
    /// line advances on its own. The whole row keeps the connection-logs
    /// long-press, and the retry button appears only when it can help.
    @ViewBuilder
    private var statusLine: some View {
        TimelineView(.periodic(from: .now, by: 0.5)) { timeline in
            statusLineContent(now: timeline.date)
        }
    }

    private func statusLineContent(now: Date) -> some View {
        let progress = monitor.progress(for: server.nodeId)
        let elapsed = progress?.elapsed(now: now) ?? 0
        let line = progress.map { ConnectionCopy.line(for: $0.stage, elapsed: elapsed) }
        return HStack(spacing: 8) {
            HStack(spacing: 8) {
                Circle()
                    .fill(statusColor)
                    .frame(width: 9, height: 9)
                    .opacity(statusDotOpacity(elapsed: elapsed, connecting: progress != nil))
                VStack(alignment: .leading, spacing: 2) {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(line ?? statusText)
                            .font(.subheadline)
                            // Keep the row width stable while phrases of
                            // different lengths crossfade. Without this the
                            // clock slides first and the text changes second.
                            .lineLimit(1, reservesSpace: true)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentTransition(.opacity)
                            .animation(.easeInOut(duration: 0.22), value: line)
                        if progress != nil, elapsed >= 1 {
                            Text(ConnectionCopy.elapsedText(elapsed))
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.tertiary)
                                .frame(minWidth: 48, alignment: .trailing)
                        }
                    }
                    if let hint = ConnectionCopy.hint(elapsed: elapsed) {
                        Text(hint)
                            .font(.caption)
                            .foregroundStyle(.tertiary)
                            .lineLimit(3)
                    } else if case .disconnected(let reason) = connectionState,
                              let reason, !reason.isEmpty {
                        Text(reason)
                            .font(.caption)
                            .lineLimit(2)
                    }
                }
            }
            .foregroundStyle(.secondary)
            .contentShape(Rectangle())
            .onLongPressGesture {
                showConnectionLogs = true
            }
            .accessibilityElement(children: .combine)
            .accessibilityAction(named: "Connection Logs") {
                showConnectionLogs = true
            }

            Spacer(minLength: 8)

            // A wait that has gone on a while gets an escape hatch: retrying
            // mid-dial joins the attempt already in flight (the service dedupes
            // it), so the button is safe to press and visibly does something.
            if shouldShowRetry(elapsed: elapsed) {
                Button {
                    Task { await irohService.validateConnection(nodeId: server.nodeId) }
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .buttonStyle(.bordered)
                .buttonBorderShape(.circle)
                .controlSize(.small)
                .accessibilityLabel(progress == nil ? "Reconnect" : "Try again now")
            }
        }
    }

    /// Reconnect when disconnected; offer a nudge only once connecting has
    /// clearly overrun its usual few seconds.
    private func shouldShowRetry(elapsed: TimeInterval) -> Bool {
        switch connectionState {
        case .disconnected: return true
        case .connecting: return elapsed >= 10
        case .connected, .unknown: return false
        }
    }

    /// A slow breath (≈1.3 s per cycle) while connecting, steady otherwise: the
    /// dot reads as alive without blinking at the user.
    private func statusDotOpacity(elapsed: TimeInterval, connecting: Bool) -> Double {
        guard connecting else { return 1 }
        return 0.45 + 0.55 * (0.5 + 0.5 * sin(elapsed * 2 * .pi / 1.3))
    }

    private var statusColor: Color {
        switch connectionState {
        case .connected: return .green
        case .connecting: return .orange
        case .disconnected: return .red
        case .unknown: return .gray
        }
    }

    private var statusText: String {
        switch connectionState {
        case .connected: return "Connected"
        case .connecting: return "Connecting…"
        case .disconnected: return "Disconnected"
        // Before the first check the state is genuinely unknown; say so in a
        // way that reads as "working on it" rather than as a failure.
        case .unknown: return "Checking…"
        }
    }

    private var displayTitle: String {
        let trimmed = alias.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty { return trimmed }
        if let reported = reportedName, !reported.isEmpty { return reported }
        return "Server \(server.nodeId.prefix(8))"
    }

    private var aliasFooter: String {
        if let reported = reportedName, !reported.isEmpty {
            return "The server calls itself \"\(reported)\". Leave this empty to use that name."
        }
        return "Give this server a name you'll recognize. Leave empty to use its own name."
    }

    /// One app, one line: the circular icon, the name, and — when it applies —
    /// the launch-URL link. No port, no chevron: the row *is* the affordance,
    /// and a plain list stays scannable however many apps the server runs.
    ///
    /// Nothing here reports live state: an app is only alive while its screen is
    /// open, so "running" is not a fact this list could know or offer to close.
    private func appRow(_ app: AppInfo) -> some View {
        let hasLaunch = launchPaths[app.name] != nil
        return Button {
            onOpenApp(AppKey(nodeId: server.nodeId, app: app.name))
        } label: {
            HStack(spacing: 12) {
                AppIconView(nodeId: server.nodeId, app: app.name, service: irohService, size: 32)
                Text(app.name)
                    .font(.body)
                    .lineLimit(1)
                Spacer(minLength: 8)
                if hasLaunch {
                    Image(systemName: "link")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.vertical, 4)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(app.name)
        .accessibilityHint(hasLaunch ? "Opens with a launch URL" : "")
        .contextMenu {
            Button("Launch URL…", systemImage: "link") {
                launchText = launchPaths[app.name] ?? ""
                launchPrompt = app
            }
            if launchPaths[app.name] != nil {
                Button("Clear Launch URL", role: .destructive) {
                    AppLaunchStore.remember("", nodeId: server.nodeId, app: app.name)
                    launchPaths[app.name] = nil
                }
            }
        }
    }

}

#Preview("Server detail") {
    let service = IrohService(monitor: IrohConnectionMonitor())
    let server = Server(
        nodeId: "abcdef0123456789",
        name: "Mac mini",
        reportedName: "mac-mini.local",
        serverVersion: "0.4.1",
        apps: [
            AppInfo(name: "jellyfin", path: "/", port: 8096, icon: "/favicon.ico"),
            AppInfo(name: "home-assistant", path: "/", port: 8123),
            AppInfo(name: "a-very-long-application-name", path: "/", port: 3000),
            AppInfo(name: "dsh", path: "/", port: 8080),
        ]
    )
    NavigationStack {
        ServerDetailView(
            server: server,
            irohService: service,
            monitor: IrohConnectionMonitor(),
            onAppsUpdated: { _ in },
            onAliasChange: { _ in },
            onReportedName: { _ in },
            onVersion: { _ in },
            onOpenApp: { _ in },
            onOpenSSH: {}
        )
    }
}
