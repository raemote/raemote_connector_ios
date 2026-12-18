import Combine
import SwiftUI
import UIKit

/// The invite sheet: a paired device shows this so another device can pair.
struct InviteDeviceView: View {
    /// The server this invitation is for (display name).
    let serverName: String
    /// The one-time `raemote://bind?...` link.
    let uri: String
    /// When the invitation expires.
    let expiresAt: Date

    @Environment(\.dismiss) private var dismiss
    @State private var showShare = false
    @State private var now = Date()

    private let ticker = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: RaemoteMetrics.sectionSpacing) {
                    Text("Scan this code on the other device.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .lineLimit(2)

                    if let image = QRCodeImage.make(from: uri) {
                        Image(uiImage: image)
                            .interpolation(.none)
                            .resizable()
                            .scaledToFit()
                            .frame(maxWidth: 260, maxHeight: 260)
                            .padding(12)
                            .background(.white, in: RoundedRectangle(cornerRadius: RaemoteMetrics.cornerRadius))
                            .accessibilityLabel("Invitation QR code")
                    }

                    Text(expiryText)
                        .font(.footnote.weight(.medium))
                        .foregroundStyle(expired ? .red : .secondary)

                    Text(uri)
                        .font(.footnote.monospaced())
                        .lineLimit(2)
                        .truncationMode(.middle)
                        .textSelection(.enabled)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)

                    HStack(spacing: RaemoteMetrics.spacing) {
                        RaemoteSecondaryButton("Copy Link", systemImage: "doc.on.doc") {
                            UIPasteboard.general.string = uri
                        }

                        RaemotePrimaryButton("Share", systemImage: "square.and.arrow.up") {
                            showShare = true
                        }
                    }
                    .disabled(expired)

                    Text("One device · one use.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                .padding(RaemoteMetrics.cardPadding)
            }
            .navigationTitle("Invite Device")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .sheet(isPresented: $showShare) {
                ActivityView(items: shareItems)
            }
            .onReceive(ticker) { now = $0 }
        }
    }

    private var expired: Bool {
        expiresAt.timeIntervalSince(now) <= 0
    }

    private var expiryText: String {
        let remaining = Int(expiresAt.timeIntervalSince(now))
        guard remaining > 0 else { return String(localized: "This invitation has expired.") }
        return String(format: String(localized: "Expires in %d:%02d"), remaining / 60, remaining % 60)
    }

    private var shareItems: [Any] {
        [
            serverName.isEmpty
                ? String(localized: "Raemote invitation")
                : String(format: String(localized: "Raemote invitation for %@"), serverName),
            uri,
        ]
    }
}

#Preview {
    InviteDeviceView(
        serverName: "Studio Mac mini",
        uri: "raemote://bind?node=abc&token=def&exp=9999999999",
        expiresAt: Date().addingTimeInterval(300)
    )
}
