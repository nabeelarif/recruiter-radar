import SwiftUI
import RecruiterRadarCore

struct OpportunityRow: View {
    @Environment(AppModel.self) private var model
    let opportunity: Opportunity

    var body: some View {
        let o = opportunity
        let stage = model.displayStage(o)
        let status = model.followUpStatus(for: o)
        HStack(alignment: .top, spacing: 10) {
            RoundedRectangle(cornerRadius: 2).fill(stage.color).frame(width: 4)
            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .firstTextBaseline) {
                    Text(o.displayCompany)
                        .font(.headline)
                        .foregroundStyle(o.company == nil ? .secondary : .primary)
                        .lineLimit(1)
                    Spacer(minLength: 6)
                    Text(o.lastActivity.formatted(.relative(presentation: .named)))
                        .font(.caption).foregroundStyle(.secondary)
                }
                Text(o.displayTitle).font(.subheadline).lineLimit(1)
                HStack(spacing: 6) {
                    StageBadge(stage: stage)
                    if let action = model.pendingAction(for: o) {
                        Image(systemName: "exclamationmark.circle.fill").foregroundStyle(.red).imageScale(.small)
                            .help("Needs your action: \(action.request.kind.title)")
                    }
                    if status.needsFollowUp {
                        Image(systemName: "bell.badge.fill").foregroundStyle(.orange).imageScale(.small)
                            .help("Needs follow-up")
                    }
                    if o.meetings.contains(where: { !$0.meeting.isOver(at: .now) }) {
                        Image(systemName: "calendar.badge.clock").foregroundStyle(.blue).imageScale(.small)
                            .help("Upcoming interview")
                    }
                    Text(o.recruiters.map(\.displayName).joined(separator: ", "))
                        .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
            }
        }
        .padding(.vertical, 4)
        .contentShape(Rectangle())
    }
}
