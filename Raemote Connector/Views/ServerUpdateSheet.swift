import SwiftUI
import UIKit

/// One server shown in the update sheet.
struct ServerUpdateEntry: Identifiable {
    let id: String
    let name: String
    let currentVersion: String?
}

/// Instructions for updating one or more servers. The app cannot run the
/// installer itself, so this sheet gives the exact command and copies it.
struct ServerUpdateSheet: View {
    let entries: [ServerUpdateEntry]
    let latestVersion: String

    @Environment(\.dismiss) private var dismiss
    @State private var copied = false

    private let installCommand =
        "curl -fsSL https://github.com/raemote/raemote_cli/raw/main/install.sh | sh"
    private let giteeCommand =
        "curl -fsSL https://gitee.com/pppkin/raemote_cli/raw/main/install.sh | sh"

    var body: some View {
        NavigationStack {
            List {
                Section("Servers") {
                    ForEach(entries) { entry in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(entry.name)
                                .font(.headline)
                            Text("\(entry.currentVersion ?? String(localized: "unknown")) → \(latestVersion)")
                                .font(.footnote.monospaced())
                                .foregroundStyle(.secondary)
                        }
                    }
                }

                Section {
                    Text(installCommand)
                        .font(.footnote.monospaced())
                        .textSelection(.enabled)
                    RaemoteSecondaryButton(
                        copied ? "Copied" : "Copy Install Command",
                        systemImage: copied ? "checkmark" : "doc.on.doc"
                    ) {
                        UIPasteboard.general.string = installCommand
                        copied = true
                    }
                } header: {
                    Text("On each server")
                } footer: {
                    RaemoteNote(
                        "Run on the server to upgrade in place.",
                        helpTitle: "Server update",
                        helpMessage: "Run this in a terminal on the server (or its SSH Shell). It verifies the release checksum and upgrades in place. The installer returns immediately; the daemon switches versions when live sessions disconnect (or after about 15 minutes). Newer CLI versions also support `raemote update`."
                    )
                }

                Section {
                    Text("Slow GitHub? Use the Gitee mirror.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    Text(giteeCommand)
                        .font(.footnote.monospaced())
                        .textSelection(.enabled)
                }
            }
            .raemoteListStyle()
            .navigationTitle("Server Update")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }
}

#Preview {
    ServerUpdateSheet(
        entries: [
            ServerUpdateEntry(id: "abcdef01", name: "Mac mini", currentVersion: "0.4.1")
        ],
        latestVersion: "0.5.0"
    )
}
