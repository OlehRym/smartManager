import SwiftUI

/// Дві вкладки: список задач і календар з усіма подіями.
struct RootView: View {
    @Environment(TaskManager.self) private var manager
    @State private var tab = 0

    var body: some View {
        TabView(selection: $tab) {
            ContentView()
                .tabItem { Label("Задачі", systemImage: "checklist") }
                .tag(0)
            CalendarScreen()
                .tabItem { Label("Календар", systemImage: "calendar") }
                .tag(1)
        }
        .onChange(of: manager.voiceRequested) { _, requested in
            // Siri / кнопка дії відкривають диктування на вкладці задач
            if requested { tab = 0 }
        }
    }
}
