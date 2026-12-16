import SwiftUI
import UIKit

/// The "Server Info…" sheet: the handful of facts about a server that aren't
/// part of day-to-day use — above all the full **node id**, which is needed
/// for bug reports and when re-pairing a device, and nowhere else. It lives
/// here so the main screens never show it: users should not have to care
/// about cryptographic identities to open Jellyfin.
struct ServerInfoView: View {
    let title: String
    let nodeId: String
    let appCount: Int
    let version: String?

    @Environment(\.dismiss) private var dismiss
    @State private var copied = false

    var body: some View {
        NavigationStack {
            List {
                Section("Server") {
                    LabeledContent("Name", value: title)
                    LabeledContent("Version", value: version ?? "Unknown")
                    LabeledContent("Apps", value: "\(appCount)")
                }

                Section {
                    Text(nodeId)
                        .font(.footnote.monospaced())
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                    RaemoteSecondaryButton(
                        copied ? "Copied" : "Copy Node ID",
                        systemImage: copied ? "checkmark" : "doc.on.doc"
                    ) {
                        UIPasteboard.general.string = nodeId
                        copied = true
                    }
                } header: {
                    Text("Node ID")
                } footer: {
                    RaemoteNote(
                        "This server's cryptographic identity.",
                        helpTitle: "Node ID",
                        helpMessage: "You never type this id — it is useful in bug reports and when re-pairing a device."
                    )
                }
            }
            .raemoteListStyle()
            .navigationTitle("Server Info")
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
    ServerInfoView(
        title: "Mac mini",
        nodeId: "abcdef0123456789abcdef0123456789abcdef01",
        appCount: 4,
        version: "0.5.0"
    )
}
