import SwiftUI
import RecruiterRadarCore

struct SettingsView: View {
    var body: some View {
        TabView {
            GeneralSettingsView()
                .tabItem { Label("General", systemImage: "gearshape") }
            AccountsSettingsView()
                .tabItem { Label("Accounts", systemImage: "person.2") }
            APISettingsView()
                .tabItem { Label("API Keys", systemImage: "key") }
        }
        .scenePadding()
    }
}

#Preview { SettingsView().environment(AppModel.preview()) }
