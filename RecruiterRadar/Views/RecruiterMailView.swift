import SwiftUI
import RecruiterRadarCore

/// Phase 3 preview: every email Claude judged job-related, with what it extracted.
/// Phase 4 groups these into opportunities; Phase 5 replaces this with the real dashboard.
struct RecruiterMailView: View {
    @Environment(AppModel.self) private var model
    @State private var selection: ExtractedMessage.ID?
    @State private var showRaw = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 12) {
                ForEach(model.settings.accounts) { a in
                    let s = model.processingStats[a.email] ?? .init()
                    VStack(alignment: .leading, spacing: 2) {
                        Text("\(s.jobRelated)").font(.title2.weight(.semibold)).monospacedDigit()
                        Text("recruiter emails").font(.caption)
                        Text("\(a.email) · \(s.total) scanned · \(s.candidates) sent to Claude")
                            .font(.caption2).foregroundStyle(.secondary)
                    }
                    .padding(12)
                    .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 10))
                }
                Spacer()
                Toggle("Show all fetched mail", isOn: $showRaw).toggleStyle(.switch).controlSize(.small)
            }
            .padding()

            if !model.hasSecret(.anthropicAPIKey) {
                Label("Add your Anthropic API key in Settings → API Keys to start detecting recruiter emails.", systemImage: "key")
                    .padding(.horizontal).padding(.bottom, 8).foregroundStyle(.orange)
            }

            if showRaw {
                RecentMailView(showHeader: false)
            } else {
                Table(model.jobMessages, selection: $selection) {
                    TableColumn("Date") { m in Text(m.message.date.formatted(date: .abbreviated, time: .shortened)).monospacedDigit() }
                        .width(min: 120, ideal: 140, max: 160)
                    TableColumn("Event") { m in EventBadge(type: m.extraction.eventType, round: m.extraction.interviewRound) }
                        .width(min: 120, ideal: 150, max: 180)
                    TableColumn("Company") { m in
                        Text(m.extraction.company ?? (m.extraction.isUndisclosedClient ? "Undisclosed client" : "—"))
                            .foregroundStyle(m.extraction.company == nil ? .secondary : .primary)
                    }
                    .width(min: 100, ideal: 140)
                    TableColumn("Role") { m in Text(m.extraction.jobTitle ?? "—") }
                        .width(min: 120, ideal: 180)
                    TableColumn("Recruiter") { m in
                        VStack(alignment: .leading, spacing: 1) {
                            Text(m.extraction.recruiterName ?? m.message.from.displayName).lineLimit(1)
                            if let agency = m.extraction.agency { Text(agency).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
                        }
                    }
                    .width(min: 120, ideal: 160)
                    TableColumn("Summary") { m in
                        VStack(alignment: .leading, spacing: 1) {
                            Text(m.extraction.summary ?? m.message.subject).lineLimit(2)
                            if let meeting = m.extraction.meeting {
                                Label(meeting.start.formatted(date: .abbreviated, time: .shortened), systemImage: "calendar")
                                    .font(.caption).foregroundStyle(.blue)
                            }
                        }
                    }
                }
                .contextMenu(forSelectionType: ExtractedMessage.ID.self) { ids in
                    if let m = model.jobMessages.first(where: { ids.contains($0.id) }) {
                        Button("Open in Gmail") { NSWorkspace.shared.open(m.message.gmailURL) }
                    }
                } primaryAction: { ids in
                    if let m = model.jobMessages.first(where: { ids.contains($0.id) }) { NSWorkspace.shared.open(m.message.gmailURL) }
                }
                .overlay {
                    if model.jobMessages.isEmpty && model.hasSecret(.anthropicAPIKey) {
                        ContentUnavailableView("No recruiter emails yet", systemImage: "tray",
                                               description: Text("They'll appear here after the next sync finishes analysing your mail."))
                    }
                }
            }
        }
    }
}

struct EventBadge: View {
    let type: EventType
    var round: Int? = nil

    var body: some View {
        Text(label)
            .font(.caption.weight(.medium))
            .padding(.horizontal, 8).padding(.vertical, 3)
            .background(color.opacity(0.18), in: Capsule())
            .foregroundStyle(color)
            .lineLimit(1)
    }

    private var label: String {
        if let round, [.interviewScheduled, .interviewCompleted].contains(type) {
            return type == .interviewScheduled ? "Interview \(round) scheduled" : "Interview \(round) done"
        }
        return type.title
    }

    private var color: Color {
        switch type {
        case .initialOutreach, .jobDetailsShared: .blue
        case .rtrRequested, .rtrSigned: .purple
        case .submittedToClient: .teal
        case .interviewScheduled, .interviewCompleted: .orange
        case .offer: .green
        case .rejection: .red
        case .other: .gray
        }
    }
}
