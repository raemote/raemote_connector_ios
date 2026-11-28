import SafariServices
import SwiftUI

/// `SFSafariViewController`, the plain way: one controller for one URL, handed
/// to SwiftUI, thrown away with the view.
///
/// No retained controller, no shared container, no swapping tabs underneath —
/// the app deliberately has no web-view state of its own, because Safari's
/// background lifecycle (thumbnail snapshots, web-process suspension, safe-area
/// insets on a re-parented controller) caused more trouble than the instant
/// switching was worth. Speech/site state still survives *between* visits
/// because each app keeps a stable loopback origin (cookies live in Safari's
/// store, not in this view).
struct SafariView: UIViewControllerRepresentable {
    let url: URL
    /// Safari's **Done** button. The screen belongs to the app, so Done means
    /// leave the app.
    let onFinish: () -> Void

    func makeUIViewController(context: Context) -> SFSafariViewController {
        let configuration = SFSafariViewController.Configuration()
        configuration.entersReaderIfAvailable = false
        configuration.barCollapsingEnabled = true
        let controller = SFSafariViewController(url: url, configuration: configuration)
        controller.delegate = context.coordinator
        controller.dismissButtonStyle = .done
        controller.preferredControlTintColor = .tintColor
        return controller
    }

    func updateUIViewController(_ controller: SFSafariViewController, context: Context) {
        // Nothing to update: a URL change creates a new page (the screen bumps
        // `pageGeneration`), never a re-used controller.
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(onFinish: onFinish)
    }

    final class Coordinator: NSObject, SFSafariViewControllerDelegate {
        private let onFinish: () -> Void

        init(onFinish: @escaping () -> Void) {
            self.onFinish = onFinish
        }

        func safariViewControllerDidFinish(_ controller: SFSafariViewController) {
            onFinish()
        }
    }
}
