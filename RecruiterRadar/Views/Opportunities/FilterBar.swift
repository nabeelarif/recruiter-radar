import SwiftUI
import RecruiterRadarCore

struct FilterBar: View {
    @Environment(AppModel.self) private var model
    @Binding var query: OpportunityQuery
    let resultCount: Int

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) { menus }.labelStyle(.titleAndIcon)
                HStack(spacing: 8) { menus }.labelStyle(.iconOnly)
            }
            if query.isFiltering {
                HStack {
                    Text("\(resultCount) match\(resultCount == 1 ? "" : "es")").font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    Button("Clear Filters") { query = OpportunityQuery() }.buttonStyle(.link).font(.caption)
                }
            }
        }
        .controlSize(.small)
        .padding(.horizontal, 12).padding(.vertical, 8)
    }

    @ViewBuilder private var menus: some View {
            Menu {
            Picker("Account", selection: $query.account) {
                Text("All accounts").tag(String?.none)
                ForEach(model.settings.accounts) { Text($0.email).tag(String?.some($0.email)) }
            }
            .pickerStyle(.inline)
        } label: {
            Label(query.account ?? "Account", systemImage: "person.crop.circle")
        }
        .menuStyle(.button).fixedSize()

        Menu {
            Picker("Stage", selection: $query.stage) {
                Text("All stages").tag(Stage?.none)
                ForEach(Stage.allCases, id: \.self) { Text($0.title).tag(Stage?.some($0)) }
            }
            .pickerStyle(.inline)
        } label: {
            Label(query.stage?.title ?? "Stage", systemImage: "flag")
        }
        .menuStyle(.button).fixedSize()

        Menu {
            Picker("Recruiter", selection: $query.recruiter) {
                Text("All recruiters").tag(String?.none)
                ForEach(OpportunityQuery.recruiters(in: model.opportunities)) { r in
                    Text([r.displayName, r.agency].compactMap { $0 }.joined(separator: " · ")).tag(String?.some(r.identity))
                }
            }
            .pickerStyle(.inline)
        } label: {
            Label(query.recruiter.flatMap { id in model.opportunities.flatMap(\.recruiters).first { $0.identity == id }?.displayName } ?? "Recruiter",
                  systemImage: "person.2")
        }
        .menuStyle(.button).fixedSize()

        Menu {
            Picker("Date", selection: $query.dateRange) {
                ForEach(OpportunityQuery.DateRange.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.inline)
        } label: {
            Label(query.dateRange == .any ? "Date" : query.dateRange.title, systemImage: "calendar")
        }
        .menuStyle(.button).fixedSize()

        Spacer(minLength: 0)
    }
}
