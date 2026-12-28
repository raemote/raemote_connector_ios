import SwiftUI

@main struct RaemoteConnectorApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var appearance = TerminalAppearanceStore.shared

    var body: some Scene {
        WindowGroup {
            root
                .preferredColorScheme(appearance.mode.preferredColorScheme)
        }
    }

    @ViewBuilder private var root: some View {
#if DEBUG
        if let index = ProcessInfo.processInfo.arguments.firstIndex(of: "-uiPreview"),
           index + 1 < ProcessInfo.processInfo.arguments.count {
            UIDebugRoot(name: ProcessInfo.processInfo.arguments[index + 1])
        } else {
            ContentView()
        }
#else
        ContentView()
#endif
    }
}
