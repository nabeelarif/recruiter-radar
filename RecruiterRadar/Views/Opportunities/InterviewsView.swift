import SwiftUI
import RecruiterRadarCore

/// Upcoming interviews grouped by day, with the opportunity's detail alongside.
struct InterviewsView: View {
    @Environment(AppModel.self) private var model
    @Binding var selection: Opportunity.ID?

    private var byDay: [(day: Date, items: [UpcomingInterview])] {
        let cal = Calendar.current
        let groups = Dictionary(grouping: model.upcomingInterviews) { cal.startOfDay(for: $0.meeting.start) }
        return groups.keys.sorted().map { ($0, groups[$0]!) }   // `upcomingInterviews` is already in start order
    }

    var body: some View {
        HSplitView {
            List(selection: $selection) {
                ForEach(byDay, id: \.day) { group in
                    Section(dayTitle(group.day)) {
                        ForEach(group.items) { i in
                            HStack(spacing: 12) {
                                VStack(spacing: 0) {
                                    Text(i.meeting.start.formatted(date: .omitted, time: .shortened))
                                        .font(.callout.weight(.semibold)).monospacedDigit()
                                    if let p = i.meeting.platform { Text(p).font(.caption2).foregroundStyle(.secondary).lineLimit(1) }
                                }
                                .frame(width: 70, alignment: .leading)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(i.company).font(.headline)
                                    Text(i.title).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                                }
                                Spacer()
                                if i.isTentative {
                                    Chip(text: "Tentative", tint: .secondary)
                                        .help("You agreed to this time in a reply. The recruiter hasn't confirmed it yet.")
                                }
                                if let r = i.round { Chip(text: "Round \(r)", tint: .orange) }
                                if let url = i.meeting.joinLink {
                                    Link("Join", destination: url).buttonStyle(.bordered).controlSize(.small)
                                }
                            }
                            .padding(.vertical, 4)
                            .tag(i.opportunityID)
                        }
                    }
                }
            }
            .listStyle(.inset)
            .frame(minWidth: 280, idealWidth: 340, maxWidth: 500)
            .overlay {
                if model.upcomingInterviews.isEmpty {
                    ContentUnavailableView("No upcoming interviews", systemImage: "calendar",
                                           description: Text("Interview times found in recruiter emails and calendar invites show up here."))
                }
            }

            Group {
                if let o = model.opportunity(selection) {
                    OpportunityDetailView(opportunity: o)
                } else {
                    ContentUnavailableView("Select an interview", systemImage: "calendar")
                }
            }
            .frame(minWidth: 380, maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func dayTitle(_ d: Date) -> String {
        let cal = Calendar.current
        if cal.isDateInToday(d) { return "Today" }
        if cal.isDateInTomorrow(d) { return "Tomorrow" }
        return d.formatted(.dateTime.weekday(.wide).month(.wide).day())
    }
}
