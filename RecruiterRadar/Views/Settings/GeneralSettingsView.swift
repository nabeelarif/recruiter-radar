import SwiftUI
import RecruiterRadarCore

struct GeneralSettingsView: View {
    @Environment(AppModel.self) private var model
    @AppStorage("appearance") private var appearance = Appearance.system
    @State private var confirmReset = false
    @State private var resetKeysToo = false

    private let syncOptions: [(String, Int)] = [
        ("Off", 0), ("Every 15 minutes", 15), ("Every 30 minutes", 30),
        ("Every hour", 60), ("Every 2 hours", 120), ("Every 6 hours", 360),
    ]

    var body: some View {
        @Bindable var model = model
        Form {
            Section("Sync") {
                Picker("Look back", selection: $model.settings.lookbackMonths) {
                    ForEach(AppSettings.lookbackRange, id: \.self) { m in
                        Text("\(m) month\(m == 1 ? "" : "s")").tag(m)
                    }
                }
                Picker("Sync automatically", selection: $model.settings.syncIntervalMinutes) {
                    ForEach(syncOptions, id: \.1) { Text($0.0).tag($0.1) }
                }
                Toggle(isOn: $model.settings.narrowToJobMail) {
                    Text("Only download job-related mail")
                    Text("Asks Gmail for messages mentioning recruiters, roles, interviews, RTRs, LinkedIn, etc. Much faster first sync; turn off to download everything in the mail being checked.")
                }
                Text("Recruiter Radar also syncs at launch and when you click Sync Now. Big first syncs are paced to stay under Gmail’s per-minute quota.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            Section("Follow-ups") {
                Stepper(value: $model.settings.followUpBusinessDays, in: 1...30) {
                    LabeledContent("Needs follow-up after", value: "\(model.settings.followUpBusinessDays) business days")
                }
                Stepper(value: $model.settings.goneQuietDays, in: 7...120) {
                    LabeledContent("Mark “Gone quiet” after", value: "\(model.settings.goneQuietDays) days")
                }
            }

            Section("Older analysis") {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Check recent emails again")
                        Text(model.recheckCount == 0
                             ? "New emails are checked automatically, and no older ones are waiting."
                             : "\(model.recheckCount) job email(s) from the last \(ActionRules.maxAgeDays) days were analysed by an older version, which could miss requests or withdrawn rejections. Checking them uses about that many Claude API requests.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    if model.isRechecking { ProgressView().controlSize(.small) }
                    Button("Check Now") { Task { await model.recheckRecentMail() } }
                        .disabled(model.recheckCount == 0 || model.isRechecking || !model.hasSecret(.anthropicAPIKey))
                }
            }

            Section("Appearance") {
                Picker("Theme", selection: $appearance) {
                    ForEach(Appearance.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
            }

            Section {
                Toggle("Notify me about requests, follow-ups and tomorrow’s interviews", isOn: $model.settings.notificationsEnabled)
                if model.notificationsDenied {
                    Label("Notifications are turned off for Recruiter Radar in System Settings → Notifications.", systemImage: "exclamationmark.triangle")
                        .font(.caption).foregroundStyle(.orange)
                }
            } header: {
                Text("Notifications")
            } footer: {
                Text("A request is notified when it arrives and daily for \(NotificationPlanner.actionReminderDays) days until it’s done, never 9 pm–8 am. Follow-up reminders arrive during the day (never 9 pm–8 am); interview reminders arrive at 6 pm the evening before.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            Section {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Reset all data")
                        Text("Deletes every downloaded email, analysis, note, merge and account from this Mac. Gmail is not changed.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Reset…", role: .destructive) { resetKeysToo = false; confirmReset = true }
                }
            } header: {
                Text("Data")
            }
        }
        .formStyle(.grouped)
        .sheet(isPresented: $confirmReset) {
            VStack(alignment: .leading, spacing: 14) {
                Label("Reset all data?", systemImage: "exclamationmark.triangle.fill")
                    .font(.title3.weight(.semibold)).foregroundStyle(.red)
                Text("This permanently removes from this Mac: all fetched emails and Claude analyses, opportunities, notes, merges and stage changes, your connected Gmail accounts and their sign-in tokens, and settings. It can’t be undone. Your Gmail is not touched.")
                    .fixedSize(horizontal: false, vertical: true)
                Toggle("Also remove the Google OAuth client and Anthropic API key", isOn: $resetKeysToo)
                HStack {
                    Spacer()
                    Button("Cancel", role: .cancel) { confirmReset = false }.keyboardShortcut(.cancelAction)
                    Button("Reset All Data", role: .destructive) {
                        confirmReset = false
                        let keys = resetKeysToo
                        Task { await model.resetAllData(includingAPIKeys: keys) }
                    }
                    .buttonStyle(.borderedProminent).tint(.red)
                }
            }
            .padding(22)
            .frame(width: 460)
        }
        .onChange(of: model.settings.followUpBusinessDays) { _, _ in
            model.settings = model.settings.validated()
        }
    }
}
