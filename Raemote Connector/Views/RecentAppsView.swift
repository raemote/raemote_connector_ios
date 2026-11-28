import SwiftUI

/// The **Recent** tab: every app the user has opened, most recent first, one
/// line each.
///
/// This is deliberately just *history* — the same idea as a browser's history
/// list. There is no live state behind a row: no running app to close, no green
/// dot, no session to remember. Tapping a row simply opens the app again (which
/// shows the server's connection gate first if it isn't connected yet), and the
/// list is unbounded because history costs nothing but a longer scroll.
struct RecentAppsView: View {
    let entries: [RecentAppStore.Entry]
    let servers: [Server]
    let irohService: IrohService
    let onOpen: (AppKey) -> Void

    private let iconSize: CGFloat = 32

    var body: some View {
        List {
            if entries.isEmpty {
                ContentUnavailableView(
                    "No Recent Apps",
                    systemImage: "clock.arrow.circlepath",
                    description: Text("Apps you open from a server show up here, ready to reopen with one tap.")
                )
            } else {
                ForEach(entries) { entry in
                    row(entry)
                }
            }
        }
    }

    /// One line: icon, app name, and the server it lives on as a quiet
    /// trailing label (two servers can run an app with the same name).
    private func row(_ entry: RecentAppStore.Entry) -> some View {
        let key = entry.key
        let serverName = servers.first { $0.nodeId == key.nodeId }?.displayName
        return Button {
            onOpen(key)
        } label: {
            HStack(spacing: 10) {
                AppIconView(nodeId: key.nodeId, app: key.app, service: irohService, size: iconSize)
                Text(key.app)
                    .font(.body)
                    .lineLimit(1)
                Spacer(minLength: 8)
                if let serverName {
                    Text(serverName)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(key.app)
        .accessibilityHint(serverName.map { "on \($0)" } ?? "")
        .contextMenu {
            Button("Forget This Entry", role: .destructive) {
                RecentAppStore.shared.remove(key)
            }
        }
    }
}

#Preview {
    let service = IrohService(monitor: IrohConnectionMonitor())
    return RecentAppsView(
        entries: [
            .init(nodeId: "server-a", app: "jellyfin", lastUsed: .now),
            .init(nodeId: "server-a", app: "grafana", lastUsed: .now),
            .init(nodeId: "server-b", app: "home-assistant", lastUsed: .now),
            .init(nodeId: "server-a", app: "very-long-application-name-here", lastUsed: .now),
        ],
        servers: [
            Server(nodeId: "server-a", name: "Mac mini"),
            Server(nodeId: "server-b", name: "Raspberry Pi"),
        ],
        irohService: service,
        onOpen: { _ in }
    )
}
