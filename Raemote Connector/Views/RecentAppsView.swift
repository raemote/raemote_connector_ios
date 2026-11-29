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

    private let iconSize: CGFloat = 32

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
                    description: Text("Apps you open from a server show up here, ready to reopen with one tap.")
                )
            } else {
                ForEach(entries) { entry in
                    row(entry)
                }
            }
        }
    }

    /// One recent SSH destination: terminal glyph, username, and the server.
    /// Tapping starts a fresh shell with this username; the password is asked
    /// again every time (see `SSHLoginSheet`).
    private func sshRow(_ entry: RecentSSHStore.Entry) -> some View {
        let serverName = servers.first { $0.nodeId == entry.nodeId }?.displayName
        return Button {
            onOpenSSH(entry.nodeId, entry.username)
        } label: {
            HStack(spacing: 10) {
                Image(systemName: "terminal.fill")
                    .font(.footnote)
                    .foregroundStyle(.orange)
                    .frame(width: iconSize, height: iconSize)
                    .background(.orange.opacity(0.14), in: .circle)
                Text(entry.username)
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

// Xcode 27's type checker crashes ("failed to produce diagnostic for
// expression") when expanding a #Preview for this view after adding the SSH
// section. Previews are a development convenience only; the view itself builds
// and runs fine, so the preview is intentionally omitted here.
