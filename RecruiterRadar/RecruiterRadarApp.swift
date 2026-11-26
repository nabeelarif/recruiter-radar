import SwiftUI
import RecruiterRadarCore

@main
struct RecruiterRadarApp: App {
    @State private var model = AppModel.launch()
    @AppStorage("appearance") private var appearance = Appearance.system

    var body: some Scene {
        WindowGroup("Recruiter Radar", id: "main") {
            RootView()
                .environment(model)
                .frame(minWidth: 1180, minHeight: 680)
                .preferredColorScheme(appearance.colorScheme)
                .task { await model.start() }
        }
        .defaultSize(width: 1360, height: 860)
        .windowToolbarStyle(.unified)
        .commands {
            CommandGroup(after: .newItem) {
                Button("Sync Now") { Task { await model.syncAll() } }
                    .keyboardShortcut("r", modifiers: .command)
                    .disabled(model.settings.accounts.isEmpty || model.isSyncing)
            }
        }

        Settings {
            SettingsView()
                .environment(model)
                .preferredColorScheme(appearance.colorScheme)
                .frame(width: 640, height: 600)
        }
    }
}

enum Appearance: String, CaseIterable, Identifiable {
    case system, light, dark
    var id: String { rawValue }
    var title: String { rawValue.capitalized }
    var colorScheme: ColorScheme? {
        switch self { case .system: nil; case .light: .light; case .dark: .dark }
    }
}
