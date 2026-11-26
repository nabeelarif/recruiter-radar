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
            case .all: return !stage.isClosed && stage != .goneQuiet
            case .needsFollowUp: return model.followUp[o.id]?.needsFollowUp == true
            case .closed: return stage.isClosed || stage == .goneQuiet
            }
        }
    }

    private var rows: [Opportunity] {
        let r = query.apply(base, now: .now) { model.displayStage($0) }
        guard filter == .needsFollowUp else { return r }
        // Oldest-waiting first.
        return r.sorted { a, b in
            if case .needsFollowUp(let sa, _, _) = model.followUp[a.id] ?? .none,
               case .needsFollowUp(let sb, _, _) = model.followUp[b.id] ?? .none { return sa < sb }
            return a.lastActivity < b.lastActivity
        }
    }

    var body: some View {
        HSplitView {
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
