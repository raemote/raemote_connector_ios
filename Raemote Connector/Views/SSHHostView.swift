import GhosttyTerminal
import SwiftUI

/// The full-screen SSH terminal.
///
/// The shell itself lives in `SSHSessionStore`, not here: leaving this screen
/// (to open a web app or another shell) hides the terminal surface but keeps
/// the iroh stream and the SSH channel alive. Coming back reattaches to the
/// same in-memory terminal, with its scrollback intact.
struct SSHHostView: View {
    let key: SSHSessionKey
    let store: SSHSessionStore

    @Environment(\.dismiss) private var dismiss

    private var session: SSHSession? { store.sessions[key] }

    var body: some View {
        ZStack {
            if let session {
                switch session.state {
                case .connected:
                    TerminalSurfaceView(context: session.surface)
                        .ignoresSafeArea()
                        .onAppear { session.surface.isSurfaceVisible = true }
                        .onDisappear { session.surface.isSurfaceVisible = false }
                case .connecting:
                    VStack(spacing: 16) {
                        ProgressView()
                        Text("Starting SSH session as \(session.username)…")
                            .foregroundStyle(.secondary)
                        Text("Waiting for the shell to answer.")
                            .font(.caption)
                            .foregroundStyle(.tertiary)
                    }
                case .failed(let reason), .closed(let reason):
                    VStack(spacing: 12) {
                        Image(systemName: "terminal")
                            .font(.largeTitle)
                        Text("SSH session ended")
                            .font(.headline)
                        Text(reason.isEmpty ? "The server closed the connection." : reason)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                        Button("Close") { close() }
                            .buttonStyle(.borderedProminent)
                    }
                    .padding()
                }
            } else {
                VStack(spacing: 10) {
                    Image(systemName: "terminal")
                        .font(.largeTitle)
                    Text("SSH session closed")
                        .foregroundStyle(.secondary)
                    Button("Done") { dismiss() }
                }
            }
        }
        .navigationTitle(session?.displayName ?? "SSH")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button("Disconnect", systemImage: "power") {
                    close()
                }
            }
        }
    }

    private func close() {
        store.close(key)
        dismiss()
    }
}
