import SwiftUI

/// The **Recent** tab: apps and SSH destinations the user has opened, most
/// recent first, one line each.
///
/// This is deliberately just *history* — the same idea as a browser's history
/// list. There is no live state behind a row: no running app to close, no green
/// dot, no session to remember. Tapping a row starts a fresh session (which
/// shows the server's connection gate first if it isn't connected yet), and the
/// list is unbounded because history costs nothing but a longer scroll.
struct RecentAppsView: View {
    let entries: [RecentAppStore.Entry]
    let sshEntries: [RecentSSHStore.Entry]
    let servers: [Server]
    let irohService: IrohService
    let onOpen: (AppKey) -> Void
    let onOpenSSH: (String, String) -> Void

    private let iconSize = RaemoteMetrics.iconSize

    var body: some View {
        List {
            if !sshEntries.isEmpty {
                Section("SSH Sessions") {
                    ForEach(sshEntries) { entry in
                        sshRow(entry)
                    }
                }
            }

            if entries.isEmpty {
                ContentUnavailableView(
                    "No Recent Apps",
                    systemImage: "clock.arrow.circlepath",
                    description: Text("Open an app from a server and it appears here.")
                )
            } else {
                ForEach(entries) { entry in
                    row(entry)
                }
            }
        }
        .raemoteListStyle()
    }

    /// One recent SSH destination: terminal glyph, username, and the server.
    /// Tapping resumes a live hidden shell for this destination when there is
    /// one; otherwise it opens the login sheet (see `SSHLoginSheet`).
    private func sshRow(_ entry: RecentSSHStore.Entry) -> some View {
        let serverName = servers.first { $0.nodeId == entry.nodeId }?.displayName
        return Button {
            onOpenSSH(entry.nodeId, entry.username)
        } label: {
            HStack(spacing: RaemoteMetrics.spacing) {
                RaemoteIcon(systemName: "terminal.fill", color: .orange, size: iconSize)
                Text(entry.username)
                    .font(.body)
                    .lineLimit(1)
                Spacer(minLength: 8)
                if let serverName {
                    Text(serverName)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("SSH as \(entry.username)")
        .contextMenu {
            Button("Forget This Entry", role: .destructive) {
                RecentSSHStore.shared.remove(entry)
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
            HStack(spacing: RaemoteMetrics.spacing) {
                AppIconView(nodeId: key.nodeId, app: key.app, service: irohService, size: iconSize)
                Text(key.app)
                    .font(.body)
                    .lineLimit(1)
                Spacer(minLength: 8)
                if let serverName {
                    Text(serverName)
                        .font(.footnote)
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

// Xcode 27's type checker crashes ("failed to produce diagnostic for
// expression") when expanding a #Preview for this view after adding the SSH
// section. Previews are a development convenience only; the view itself builds
// and runs fine, so the preview is intentionally omitted here.
