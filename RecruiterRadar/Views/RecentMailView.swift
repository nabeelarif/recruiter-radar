import SwiftUI
import RecruiterRadarCore

/// Phase 2 preview: everything fetched from Gmail, before recruiter detection exists.
struct RecentMailView: View {
    @Environment(AppModel.self) private var model
    @State private var selection: EmailMessage.ID?
    var showHeader = true

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if showHeader { HStack(spacing: 16) {
                ForEach(model.settings.accounts) { a in
                    VStack(alignment: .leading) {
                        Text("\(model.messageCounts[a.email] ?? 0)").font(.title2.weight(.semibold)).monospacedDigit()
                        Text(a.email).font(.caption).foregroundStyle(.secondary)
                    }
                    .padding(12)
                    .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 10))
                }
                Spacer()
                Text("Raw fetched mail.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            .padding() }

            Table(model.recentMessages, selection: $selection) {
                TableColumn("Date") { m in Text(m.date.formatted(date: .abbreviated, time: .shortened)).monospacedDigit() }
                    .width(min: 130, ideal: 150, max: 170)
                TableColumn("Account") { m in Text(m.account).foregroundStyle(.secondary) }
                    .width(min: 120, ideal: 170)
                TableColumn("From") { m in Text(m.from.displayName) }
                    .width(min: 120, ideal: 180)
                TableColumn("Subject") { m in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(m.subject).lineLimit(1)
                        Text(m.snippet).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
            }
            .contextMenu(forSelectionType: EmailMessage.ID.self) { ids in
                if let id = ids.first, let m = model.recentMessages.first(where: { $0.id == id }) {
                    Button("Open in Gmail") { NSWorkspace.shared.open(m.gmailURL) }
                }
            } primaryAction: { ids in
                if let id = ids.first, let m = model.recentMessages.first(where: { $0.id == id }) {
                    NSWorkspace.shared.open(m.gmailURL)
                }
            }
        }
    }
}
