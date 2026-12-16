import SwiftUI

@main struct RaemoteConnectorApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    var body: some Scene {
        WindowGroup {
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
}
