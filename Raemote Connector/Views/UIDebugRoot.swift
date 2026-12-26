#if DEBUG
import GhosttyTerminal
import SwiftUI

/// Temporary simulator verification harness (launch with `-uiPreview <name>`).
struct UIDebugRoot: View {
    let name: String

    @State private var monitor = IrohConnectionMonitor()
    @State private var service: IrohService

    init(name: String) {
        self.name = name
        let monitor = IrohConnectionMonitor()
        _monitor = State(initialValue: monitor)
        _service = State(initialValue: IrohService(monitor: monitor))
    }

    private static let nodeId = "abcdef0123456789abcdef0123456789abcdef0123456789abcdef0123456789"

    private var apps: [AppInfo] {
        [
            AppInfo(name: "jellyfin", path: "/", port: 8096, icon: "/favicon.ico"),
            AppInfo(name: "home-assistant", path: "/", port: 8123),
            AppInfo(name: "dev-server", path: "/", port: 3000),
        ]
    }

    private var server: Server {
        Server(
            nodeId: Self.nodeId,
            name: "Studio Mac mini",
            reportedName: "studio-mac-mini.local",
            serverVersion: "0.4.2",
            apps: apps
        )
    }

    private func seedHistoryIfNeeded() {
        guard name == "notifications" else { return }
        let store = RaemoteNotificationHistoryStore.shared
        if store.entries().isEmpty {
            let now = Date()
            store.append(RaemoteNotificationHistoryEntry(
                id: "ui-preview-1",
                title: "Build finished",
                body: "The nightly build completed on Studio Mac mini.",
                nodeId: Self.nodeId,
                target: .server(nodeId: Self.nodeId),
                receivedAt: now.addingTimeInterval(-120),
                isGeneric: false
            ))
            store.append(RaemoteNotificationHistoryEntry(
                id: "ui-preview-2",
                title: "Jellyfin",
                body: "New episode added to your library.",
                nodeId: Self.nodeId,
                target: .app(nodeId: Self.nodeId, appName: "jellyfin", path: "/"),
                receivedAt: now.addingTimeInterval(-3600),
                isGeneric: false
            ))
            store.append(RaemoteNotificationHistoryEntry(
                id: "ui-preview-3",
                title: "Raemote",
                body: "New Raemote notification",
                nodeId: Self.nodeId,
                target: .ssh(nodeId: Self.nodeId, username: "leo"),
                receivedAt: now.addingTimeInterval(-7200),
                isGeneric: true
            ))
        }
    }

    var body: some View {
        Group {
            switch name {
            case "about":
                AboutView(nodeIds: [Self.nodeId], irohService: service)
            case "pro":
                ProSubscriptionView()
            case "push":
                PushSettingsView(server: server, irohService: service)
            case "sshKey":
                SSHKeyView()
            case "sshPicker":
                SSHKeyPickerView(currentKey: nil) { _ in }
            case "sshLogin":
                SSHLoginSheet(server: server, irohService: service) { _, _ in }
            case "invite":
                InviteDeviceView(
                    serverName: "Studio Mac mini",
                    uri: "raemote://bind?node=abcdef0123456789&token=0123456789abcdef&exp=9999999999",
                    expiresAt: Date().addingTimeInterval(300)
                )
            case "inviteAccess":
                InviteAccessView(
                    apps: apps,
                    access: .all,
                    nodeId: Self.nodeId,
                    irohService: service,
                    sshEnabled: true,
                    deviceSshGranted: true,
                    isMinting: false,
                    errorMessage: nil,
                    onCreate: { _, _ in }
                )
            case "update":
                ServerUpdateSheet(
                    entries: [ServerUpdateEntry(id: Self.nodeId, name: "Studio Mac mini", currentVersion: "0.4.1")],
                    latestVersion: "0.4.2"
                )
            case "serverInfo":
                ServerInfoView(
                    title: "Studio Mac mini",
                    nodeId: Self.nodeId,
                    appCount: 3,
                    version: "0.4.2"
                )
            case "logs":
                ConnectionLogView(nodeId: Self.nodeId, title: "Studio Mac mini", monitor: monitor)
            case "font":
                TerminalFontSheet(settings: .default) { _ in }
            case "sshTerminal":
                SSHShortcutBarPreview()
            case "tmux":
                TmuxPreviewScreen()
            case "recent":
                RecentAppsView(
                    entries: [
                        RecentAppStore.Entry(nodeId: Self.nodeId, app: "jellyfin", lastUsed: Date()),
                        RecentAppStore.Entry(nodeId: Self.nodeId, app: "home-assistant", lastUsed: Date().addingTimeInterval(-60)),
                    ],
                    sshEntries: [
                        RecentSSHStore.Entry(nodeId: Self.nodeId, username: "leo", lastUsed: Date().addingTimeInterval(-300)),
                    ],
                    servers: [server],
                    irohService: service,
                    onOpen: { _ in },
                    onOpenSSH: { _, _ in }
                )
            case "notifications":
                NotificationHistoryView(servers: [server], onOpen: { _ in })
            case "serverDetail":
                NavigationStack {
                    ServerDetailView(
                        server: server,
                        irohService: service,
                        monitor: monitor,
                        onAppsUpdated: { _ in },
                        onAliasChange: { _ in },
                        onReportedName: { _ in },
                        onVersion: { _ in },
                        onOpenApp: { _ in },
                        onOpenSSH: {}
                    )
                }
            default:
                ContentView()
            }
        }
        .onAppear {
            seedHistoryIfNeeded()
        }
    }
}

/// Standalone tmux screen for verifying tab switching, pane layout and the
/// keyboard lift without a live server.
private struct TmuxPreviewScreen: View {
    @State private var session: TmuxSession

    init() {
        _session = State(initialValue: TmuxSession(previewSessionName: "raemote"))
    }

    var body: some View {
        NavigationStack {
            TmuxConnectedView(session: session, showingShortcuts: true)
                .navigationTitle("tmux")
                .navigationBarTitleDisplayMode(.inline)
        }
    }
}

/// Standalone SSH terminal screen for verifying the floating shortcut bar
/// and keyboard dismissal without a live server.
private struct SSHShortcutBarPreview: View {
    @State private var surface: TerminalViewState
    @State private var showingShortcuts = true

    init() {
        let terminal = InMemoryTerminalSession { _ in } resize: { _ in }
        let state = TerminalViewState(theme: .raemote)
        state.makePlatformView = { SSHTerminalView(frame: .zero) }
        state.configuration = TerminalSurfaceOptions(backend: .inMemory(terminal))
        state.inputAccessoryItems = []
        _surface = State(initialValue: state)
    }

    var body: some View {
        NavigationStack {
            ConnectedTerminal(surface: surface, showingShortcuts: showingShortcuts)
                .navigationTitle("SSH Terminal")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItemGroup(placement: .primaryAction) {
                        Button {} label: {
                            Image(systemName: "textformat.size")
                        }
                        Button {
                            showingShortcuts.toggle()
                        } label: {
                            Image(systemName: "ellipsis")
                                .foregroundStyle(showingShortcuts ? Color.accentColor : Color.primary)
                        }
                    }
                }
        }
    }
}
#endif
