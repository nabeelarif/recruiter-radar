import SwiftUI
import RecruiterRadarCore

@main
struct RecruiterRadarApp: App {
    @State private var model: AppModel
    @AppStorage private var appearance: Appearance

    init() {
        let model = AppModel.launch()
        _model = State(initialValue: model)
        _appearance = AppStorage(wrappedValue: .system, "appearance", store: model.uiDefaults)
    }

    var body: some Scene {
        WindowGroup("Recruiter Radar", id: "main") {
            RootView()
                .environment(model)
                .frame(minWidth: 1180, minHeight: 680)
                .preferredColorScheme(appearance.colorScheme)
                .defaultAppStorage(model.uiDefaults)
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
                .defaultAppStorage(model.uiDefaults)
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
