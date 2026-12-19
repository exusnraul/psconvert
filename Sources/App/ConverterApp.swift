import SwiftUI
import AppKit

/// Receives files dropped on the Dock icon or opened with "Open With".
final class AppDelegate: NSObject, NSApplicationDelegate {
    static var pendingURLs: [URL] = []
    static var modelReady = false

    func application(_ application: NSApplication, open urls: [URL]) {
        if Self.modelReady {
            NotificationCenter.default.post(name: .openVideos, object: urls)
        } else {
            Self.pendingURLs += urls
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}

extension Notification.Name {
    static let chooseVideos = Notification.Name("PSConvert.chooseVideos")
}

@main
struct PSConvertApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    var body: some Scene {
        Window("PS Convert", id: "main") {
            ContentView()
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1180, height: 780)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("Add Videos…") { NotificationCenter.default.post(name: .chooseVideos, object: nil) }
                    .keyboardShortcut("o")
            }
        }
    }
}
