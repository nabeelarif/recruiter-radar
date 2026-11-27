import SwiftUI
import RecruiterRadarCore

enum OpportunityFilter { case all, needsAction, needsFollowUp, closed }

/// List + detail split used by All / Needs your action / Needs follow-up / Closed.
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
            case .needsAction: return model.pendingAction(for: o) != nil
            case .needsFollowUp: return model.followUpStatus(for: o).needsFollowUp
            case .closed: return !stage.isActive
            }
        }
    }

    private var rows: [Opportunity] {
        let r = query.apply(base, now: .now) { model.displayStage($0) }
        if filter == .needsAction {
            // `pendingActions` is already in order of urgency.
            let shown = Dictionary(uniqueKeysWithValues: r.map { ($0.id, $0) })
            return model.pendingActions.compactMap { shown[$0.opportunityID] }
        }
        guard filter == .needsFollowUp else { return r }
        // Oldest-waiting first.
        func waitingSince(_ o: Opportunity) -> Date { model.followUpStatus(for: o).waitingSince ?? o.lastActivity }
        return r.sorted { waitingSince($0) < waitingSince($1) }
    }

    private var isTodoList: Bool { filter == .needsAction || filter == .needsFollowUp }

    private var emptyDescription: String {
        switch filter {
        case .needsAction: "No recruiter is waiting for you to do something."
        case .needsFollowUp: "Nothing is waiting on a reply right now."
        case .all, .closed: "Opportunities appear here as recruiter emails come in."
        }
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
                            ContentUnavailableView(isTodoList ? "You're all caught up" : "Nothing here",
                                                   systemImage: isTodoList ? "checkmark.circle" : "tray",
                                                   description: Text(emptyDescription))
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
