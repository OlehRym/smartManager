import SwiftUI

@main
struct SmartManagerApp: App {
    @State private var manager: TaskManager

    init() {
        AppSettings.registerDefaults()
        _manager = State(initialValue: TaskManager.shared)
    }

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environment(manager)
                .onOpenURL { url in
                    if url.scheme == "smartmanager", url.host == "voice" {
                        manager.voiceRequested = true
                    } else {
                        _ = manager.auth.handle(url: url)
                    }
                }
                .task { await manager.start() }
        }
    }
}
