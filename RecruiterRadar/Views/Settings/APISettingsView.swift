import SwiftUI
import RecruiterRadarCore

struct APISettingsView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        Form {
            Section {
                SecretField(title: "Client ID", key: .oauthClientID, revealable: true)
                SecretField(title: "Client secret", key: .oauthClientSecret)
            } header: {
                Text("Google OAuth (Desktop app client)")
            } footer: {
                Text("Create a “Desktop app” OAuth client in Google Cloud Console. See the README for step-by-step setup.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            Section {
                SecretField(title: "API key", key: .anthropicAPIKey)
                TextField("Model", text: $model.settings.claudeModel, prompt: Text(AppSettings.defaultClaudeModel))
            } header: {
                Text("Anthropic (Claude)")
            } footer: {
                Text("Only emails that pass the local pre-filter are sent to Claude, plus your replies to interview invitations that have no time yet. Keys are stored in your macOS Keychain.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }
}

/// Shows a saved/not-saved state for a Keychain secret; never displays the stored value unless revealable.
struct SecretField: View {
    @Environment(AppModel.self) private var model
    let title: String
    let key: SecretKey
    var revealable = false
    @State private var draft = ""
    @State private var editing = false

    var body: some View {
        let saved = model.hasSecret(key)
        LabeledContent(title) {
            if saved && !editing {
                HStack(spacing: 8) {
                    Label(revealable ? (model.secret(key) ?? "") : "Saved in Keychain", systemImage: "checkmark.seal.fill")
                        .labelStyle(.titleAndIcon)
                        .foregroundStyle(.green)
                        .lineLimit(1).truncationMode(.middle)
                    Button("Replace") { draft = ""; editing = true }
                    Button("Remove", role: .destructive) { model.setSecret(nil, for: key) }
                }
            } else {
                HStack(spacing: 8) {
                    Group {
                        if revealable { TextField("", text: $draft) } else { SecureField("", text: $draft) }
                    }
                    .textFieldStyle(.roundedBorder)
                    .frame(minWidth: 240)
                    .onSubmit(save)
                    Button("Save", action: save).disabled(draft.trimmingCharacters(in: .whitespaces).isEmpty)
                    if editing { Button("Cancel") { editing = false } }
                }
            }
        }
    }

    private func save() {
        model.setSecret(draft, for: key)
        draft = ""
        editing = false
    }
}
