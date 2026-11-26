import SwiftUI
import RecruiterRadarCore

enum OpportunityFilter { case all, needsFollowUp, closed }

/// List + detail split used by All / Needs follow-up / Closed.
struct OpportunityBrowser: View {
    @Environment(AppModel.self) private var model
    let filter: OpportunityFilter
    @Binding var selection: Opportunity.ID?
    @State private var query = OpportunityQuery()

    private var base: [Opportunity] {
        model.opportunities.filter { o in
            let stage = model.displayStage(o)
            switch filter {
            case .all: return stage.isActive
            case .needsFollowUp: return model.followUpStatus(for: o).needsFollowUp
            case .closed: return !stage.isActive
            }
        }
    }

    private var rows: [Opportunity] {
        let r = query.apply(base, now: .now) { model.displayStage($0) }
        guard filter == .needsFollowUp else { return r }
        // Oldest-waiting first.
        func waitingSince(_ o: Opportunity) -> Date { model.followUpStatus(for: o).waitingSince ?? o.lastActivity }
        return r.sorted { waitingSince($0) < waitingSince($1) }
    }

    var body: some View {
        let rows = rows   // filtering and searching isn't free: do it once per render
        return HSplitView {
            VStack(spacing: 0) {
                FilterBar(query: $query, resultCount: rows.count)
                Divider()
                List(rows, selection: $selection) { o in
                    OpportunityRow(opportunity: o).tag(o.id)
                }
                .listStyle(.inset)
                .overlay {
                    if rows.isEmpty {
                        if query.isFiltering {
                            ContentUnavailableView.search(text: query.text)
                        } else {
                            ContentUnavailableView(filter == .needsFollowUp ? "You're all caught up" : "Nothing here",
                                                   systemImage: filter == .needsFollowUp ? "checkmark.circle" : "tray",
                                                   description: Text(filter == .needsFollowUp
                                                                     ? "Nothing is waiting on a reply right now."
                                                                     : "Opportunities appear here as recruiter emails come in."))
                        }
                    }
                }
            }
            .frame(minWidth: 280, idealWidth: 340, maxWidth: 500)

            Group {
                if let o = model.opportunity(selection) {
                    OpportunityDetailView(opportunity: o)
                } else {
                    ContentUnavailableView("Select an opportunity", systemImage: "sidebar.right",
                                           description: Text("\(rows.count) in this list"))
                }
            }
            .frame(minWidth: 380, maxWidth: .infinity, maxHeight: .infinity)
        }
        .searchable(text: $query.text, placement: .toolbar, prompt: "Company, role, recruiter, notes…")
    }
}
