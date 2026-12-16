import SwiftUI

@main
struct SmartManagerApp: App {
    @State private var manager: TaskManager
    @Environment(\.scenePhase) private var scenePhase

    init() {
        AppSettings.registerDefaults()
        _manager = State(initialValue: TaskManager.shared)
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(manager)
                .onOpenURL { url in
                    if url.scheme == "smartmanager", url.host == "voice" {
                        manager.voiceRequested = true
                    } else {
                        _ = manager.auth.handle(url: url)
                    }
                }
                .task { await manager.start() }
                .onChange(of: scenePhase) { _, phase in
                    // Повернулися в застосунок: дописуємо в календар те, що не вдалося раніше
                    // (не було мережі/доступу, змінили календар), і оновлюємо нагадування про підпис.
                    guard phase == .active else { return }
                    Task {
                        await manager.syncPending()
                        await SigningExpiry.scheduleReminders()
                    }
                }
        }
    }
}
