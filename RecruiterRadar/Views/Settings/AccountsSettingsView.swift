import SwiftUI
import RecruiterRadarCore

struct AccountsSettingsView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        Form {
            Section {
                if model.settings.accounts.isEmpty {
                    ContentUnavailableView("No Gmail accounts",
                                           systemImage: "envelope.badge.person.crop",
                                           description: Text("Connect one or more Gmail accounts with read-only access."))
                } else {
                    ForEach($model.settings.accounts) { $account in
                        AccountRow(account: $account)
                    }
                }
            } header: {
                Text("Gmail accounts")
            } footer: {
                VStack(alignment: .trailing, spacing: 6) {
                    HStack {
                        if model.isSigningIn {
                            ProgressView().controlSize(.small)
                            Text("Finish signing in with Google in your browser…").foregroundStyle(.secondary)
                            Button("Cancel") { model.cancelSignIn() }
                        }
                        Spacer()
                        Button("Add Gmail Account…") { model.beginAddAccount() }
                            .disabled(model.isDemo || !model.isGoogleConfigured || model.isSigningIn)
                    }
                    if model.isDemo {
                        Text("Demo mode doesn't connect to Google.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    if !model.isGoogleConfigured {
                        Text("Add your Google OAuth client ID and secret under API Keys first.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Text("Read-only access (gmail.readonly). Refresh tokens are stored in your Keychain.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .formStyle(.grouped)
    }
}

private struct AccountRow: View {
    @Environment(AppModel.self) private var model
    @Binding var account: GmailAccountConfig
    @State private var labelsText = ""
    @State private var queryText = ""
    @State private var confirmRemove = false

    var body: some View {
        let status = model.accountStatus[account.email] ?? .idle
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top) {
                Toggle("", isOn: $account.isEnabled).labelsHidden().toggleStyle(.switch).controlSize(.small)
                AccountStatusLine(email: account.email, status: status)
                Spacer()
                Text("\(model.messageCounts[account.email] ?? 0) emails").font(.caption).foregroundStyle(.secondary)
                if status == .needsSignIn {
                    Button("Sign In Again") { model.beginAddAccount(loginHint: account.email) }
                }
                Button("Sync") { Task { await model.sync(account) } }.disabled(status.isSyncing)
                Button("Remove…", role: .destructive) { confirmRemove = true }
            }
            if let exhausted = model.exhaustedCounts[account.email], exhausted > 0 {
                HStack {
                    Label("\(exhausted) email(s) couldn't be analysed after \(ExtractionPipeline.maxAttempts) tries.",
                          systemImage: "exclamationmark.triangle")
                        .font(.caption).foregroundStyle(.orange)
                    Spacer()
                    Button("Try Again") { Task { await model.retryFailedAnalysis(account.email) } }
                        .controlSize(.small).disabled(status.isSyncing)
                }
            }
            Toggle(isOn: $account.checkAllMail) {
                Text("Check all mail")
                Text("Includes archived mail and mail your Gmail filters move out of the Inbox. Spam, Bin, Drafts and Sent are skipped; replies in job conversations are still fetched.")
            }
            if !account.checkAllMail {
                LabeledContent("Labels") {
                    TextField("", text: $labelsText, prompt: Text("INBOX, Job Search"))
                        .onSubmit(applyLabels)
                }
                LabeledContent("Also include") {
                    TextField("", text: $queryText, prompt: Text("Gmail search, e.g. from:linkedin.com"))
                        .onSubmit(applyQuery)
                }
            }
        }
        .padding(.vertical, 4)
        .onAppear {
            labelsText = account.labels.joined(separator: ", ")
            queryText = account.extraQuery ?? ""
        }
        .confirmationDialog("Remove \(account.email)?", isPresented: $confirmRemove) {
            Button("Remove Account and Its Data", role: .destructive) {
                let email = account.email
                Task { await model.removeAccount(email) }
            }
        } message: {
            Text("This deletes the stored token and every email fetched from this account. Gmail itself is not changed.")
        }
    }

    private func applyLabels() {
        account.labels = GmailAccountConfig.clean(labelsText.split(separator: ",").map(String.init))
        labelsText = account.labels.joined(separator: ", ")
    }

    private func applyQuery() {
        account.extraQuery = GmailAccountConfig.cleanQuery(queryText)
    }
}
