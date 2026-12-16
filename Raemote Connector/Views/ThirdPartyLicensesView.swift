import SwiftUI

/// The full license texts of every third-party component shipped in the app.
/// Kept in-app (rather than only in the repository) so the binary itself
/// carries the notices MIT and Apache-2.0 require.
struct ThirdPartyLicensesView: View {
    private struct Notice: Identifiable {
        let title: String
        let resource: String
        var id: String { resource }
    }

    private let notices: [Notice] = [
        Notice(title: "libghostty-spm (MIT)", resource: "libghostty-spm-LICENSE"),
        Notice(title: "GhosttyTheme (MIT)", resource: "GhosttyTheme-LICENSE"),
        Notice(title: "bash-preexec (MIT)", resource: "bash-preexec-LICENSE"),
        Notice(title: "DisplayLink (MIT)", resource: "DisplayLink-LICENSE"),
        Notice(title: "iroh-ffi (MIT)", resource: "iroh-ffi-LICENSE-MIT"),
        Notice(title: "iroh-ffi (Apache-2.0)", resource: "iroh-ffi-LICENSE-APACHE"),
        Notice(title: "swift-nio-ssh (Apache-2.0)", resource: "swift-nio-ssh-LICENSE"),
        Notice(title: "swift-nio (Apache-2.0)", resource: "swift-nio-LICENSE"),
        Notice(title: "swift-nio NOTICE", resource: "swift-nio-NOTICE"),
        Notice(title: "CNIOLLHTTP (MIT)", resource: "CNIOLLHTTP-LICENSE"),
        Notice(title: "swift-crypto (Apache-2.0)", resource: "swift-crypto-LICENSE"),
        Notice(title: "swift-crypto NOTICE", resource: "swift-crypto-NOTICE"),
        Notice(title: "swift-atomics (Apache-2.0)", resource: "swift-atomics-LICENSE"),
    ]

    var body: some View {
        List {
            Section {
                RaemoteNote(
                    "Raemote Connector is AGPL-3.0-or-later.",
                    helpTitle: "Third-party licenses",
                    helpMessage: "The components below are used unmodified as Swift package dependencies; their license texts are reproduced in full."
                )
            } header: {
                Text("About these notices")
            }
            Section("License texts") {
                ForEach(notices) { notice in
                    NavigationLink(notice.title) {
                        LicenseTextView(title: notice.title, resource: notice.resource)
                    }
                }
            }
        }
        .raemoteListStyle()
        .navigationTitle("Third-party licenses")
        .navigationBarTitleDisplayMode(.inline)
    }
}

private struct LicenseTextView: View {
    let title: String
    let resource: String

    private var text: String {
        guard let url = Bundle.main.url(forResource: resource, withExtension: "txt"),
              let contents = try? String(contentsOf: url, encoding: .utf8)
        else {
            return "The license text for \(resource) could not be found in the app bundle."
        }
        return contents
    }

    var body: some View {
        ScrollView {
            Text(text)
                .font(.system(.footnote, design: .monospaced))
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding()
        }
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
    }
}

#Preview {
    NavigationStack { ThirdPartyLicensesView() }
}
