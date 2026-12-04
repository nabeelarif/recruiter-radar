import SwiftUI
import RecruiterRadarCore

struct DashboardView: View {
    @Environment(AppModel.self) private var model
    @Binding var sidebar: SidebarItem?
    @State private var detail: Opportunity.ID?

    private var followUps: [(Opportunity, Date, String)] {
        model.opportunities.compactMap { o in
            if case .needsFollowUp(let since, _, let reason) = model.followUpStatus(for: o) { return (o, since, reason) }
            return nil
        }
        .sorted { $0.1 < $1.1 }
    }
    private var interviewsThisWeek: Int {
        let end = Date.now.addingTimeInterval(7 * 86_400)
        return model.upcomingInterviews.filter { $0.meeting.start <= end }.count
    }

    var body: some View {
        let open = model.activeOpportunities
        let followUps = followUps
        return ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                if !model.pendingActions.isEmpty {
                    ActionCard(onOpen: { detail = $0 }, onSeeAll: { sidebar = .actions })
                }

                HStack(spacing: 14) {
                    StatCard(title: "Open", value: open.count, systemImage: "briefcase", tint: .blue) { sidebar = .all }
                    StatCard(title: "Need follow-up", value: followUps.count, systemImage: "bell.badge", tint: .orange) { sidebar = .followUp }
                    StatCard(title: "Interviews this week", value: interviewsThisWeek, systemImage: "calendar", tint: .purple) { sidebar = .interviews }
                    StatCard(title: "Offers", value: open.filter { model.displayStage($0) == .offer }.count, systemImage: "star", tint: .green) { sidebar = .all }
                    StatCard(title: "Possible duplicates", value: model.duplicateGroups.count, systemImage: "square.on.square", tint: .gray) { sidebar = .duplicates }
                }

                StageStrip()

                HStack(alignment: .top, spacing: 14) {
                    Card {
                        VStack(alignment: .leading, spacing: 10) {
                            SectionHeader(title: "Follow up today", count: followUps.count, systemImage: "bell.badge")
                            if followUps.isEmpty {
                                Text("Nothing waiting on you. 🎉").foregroundStyle(.secondary).padding(.vertical, 6)
                            }
                            ForEach(followUps.prefix(6), id: \.0.id) { (o, since, reason) in
                                Button { detail = o.id } label: {
                                    HStack(spacing: 10) {
                                        Avatar(name: o.recruiters.first?.displayName ?? o.displayCompany, size: 26)
                                        VStack(alignment: .leading, spacing: 1) {
                                            Text(o.headline).lineLimit(1)
                                            Text("\(reason) · \(since.formatted(.relative(presentation: .named)))")
                                                .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                                        }
                                        Spacer()
                                        StageBadge(stage: model.displayStage(o))
                                    }
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                            }
                            if followUps.count > 6 {
                                Button("See all \(followUps.count)") { sidebar = .followUp }.buttonStyle(.link)
                            }
                        }
                    }
                    Card {
                        VStack(alignment: .leading, spacing: 10) {
                            SectionHeader(title: "Upcoming interviews", count: model.upcomingInterviews.count, systemImage: "calendar")
                            if model.upcomingInterviews.isEmpty {
                                Text("No interviews scheduled.").foregroundStyle(.secondary).padding(.vertical, 6)
                            }
                            ForEach(model.upcomingInterviews.prefix(6)) { i in
                                Button { detail = i.opportunityID } label: {
                                    HStack(spacing: 10) {
                                        VStack(spacing: 0) {
                                            Text(i.meeting.start.formatted(.dateTime.month(.abbreviated))).font(.caption2).foregroundStyle(.secondary)
                                            Text(i.meeting.start.formatted(.dateTime.day())).font(.headline)
                                        }
                                        .frame(width: 34)
                                        VStack(alignment: .leading, spacing: 1) {
                                            Text("\(i.company) — \(i.title)").lineLimit(1)
                                            Text(i.meeting.start.formatted(date: .omitted, time: .shortened)
                                                 + (i.round.map { " · Round \($0)" } ?? "") + i.meeting.platformSuffix
                                                 + (i.isTentative ? " · Tentative" : ""))
                                                .font(.caption).foregroundStyle(.secondary)
                                        }
                                        Spacer()
                                    }
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }

                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        SectionHeader(title: "Pipeline", systemImage: "rectangle.split.3x1")
                        Text("Drag a card to another column to change its stage.").font(.caption).foregroundStyle(.secondary)
                    }
                    PipelineBoard(open: open) { detail = $0 }
                }
            }
            .padding(24)
        }
        .sheet(item: Binding(get: { detail.map(IdentifiedID.init) }, set: { detail = $0?.id })) { item in
            if let o = model.opportunity(item.id) {
                VStack(spacing: 0) {
                    OpportunityDetailView(opportunity: o)
                    Divider()
                    HStack {
                        Spacer()
                        Button("Done") { detail = nil }.keyboardShortcut(.defaultAction)
                    }
                    .padding(12)
                }
                .frame(minWidth: 680, minHeight: 640)
            }
        }
    }
}

struct IdentifiedID: Identifiable { let id: String }

struct StatCard: View {
    let title: String
    let value: Int
    let systemImage: String
    let tint: Color
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 8) {
                Image(systemName: systemImage).font(.title3).foregroundStyle(tint)
                Text("\(value)").font(.system(size: 30, weight: .semibold, design: .rounded)).monospacedDigit()
                Text(title).font(.callout).foregroundStyle(.secondary).lineLimit(1)
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.background.secondary, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(hovering ? tint.opacity(0.6) : Color.primary.opacity(0.08)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
    }
}

/// Counts by stage, pipeline order, then closed.
struct StageStrip: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let counts = DashboardStats.counts(model.opportunities) { model.displayStage($0) }
        let total = max(1, counts.filter { Stage.pipeline.contains($0.stage) }.map(\.count).reduce(0, +))
        VStack(alignment: .leading, spacing: 8) {
            GeometryReader { geo in
                HStack(spacing: 2) {
                    ForEach(counts.filter { Stage.pipeline.contains($0.stage) && $0.count > 0 }) { c in
                        Rectangle().fill(c.stage.color.gradient)
                            .frame(width: max(4, geo.size.width * CGFloat(c.count) / CGFloat(total)))
                            .help("\(c.stage.title): \(c.count)")
                    }
                }
                .clipShape(Capsule())
            }
            .frame(height: 8)
            FlowLayout(spacing: 14) {
                ForEach(counts) { c in
                    HStack(spacing: 5) {
                        Circle().fill(c.stage.color).frame(width: 8, height: 8)
                        Text(c.stage.title).foregroundStyle(.secondary)
                        Text("\(c.count)").fontWeight(.semibold).monospacedDigit()
                    }
                    .font(.callout)
                    .opacity(c.count == 0 ? 0.45 : 1)
                }
            }
        }
    }
}

/// Kanban of open opportunities; dropping a card on a column sets the stage.
struct PipelineBoard: View {
    @Environment(AppModel.self) private var model
    let open: [Opportunity]
    let onOpen: (Opportunity.ID) -> Void

    var body: some View {
        ScrollView(.horizontal) {
            HStack(alignment: .top, spacing: 12) {
                ForEach(Stage.pipeline, id: \.self) { stage in
                    PipelineColumn(stage: stage,
                                   items: open.filter { model.displayStage($0) == stage }.sorted { $0.lastActivity > $1.lastActivity },
                                   onOpen: onOpen)
                }
            }
            .padding(.bottom, 8)
        }
    }
}

struct PipelineColumn: View {
    @Environment(AppModel.self) private var model
    let stage: Stage
    let items: [Opportunity]
    let onOpen: (Opportunity.ID) -> Void
    @State private var targeted = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Circle().fill(stage.color).frame(width: 8, height: 8)
                Text(stage.title).font(.subheadline.weight(.semibold))
                Text("\(items.count)").font(.subheadline).foregroundStyle(.secondary).monospacedDigit()
                Spacer()
            }
            .padding(.horizontal, 4)
            ScrollView {
                LazyVStack(spacing: 8) {
                    ForEach(items) { o in
                        PipelineCard(opportunity: o)
                            .onTapGesture { onOpen(o.id) }
                            .draggable(o.id) { PipelineCard(opportunity: o).frame(width: 220).opacity(0.9) }
                    }
                    if items.isEmpty {
                        Text("Drop here").font(.caption).foregroundStyle(.tertiary)
                            .frame(maxWidth: .infinity, minHeight: 60)
                    }
                }
                .padding(.bottom, 4)
            }
            .scrollIndicators(.automatic)
        }
        .padding(8)
        .frame(width: 236, height: 440, alignment: .top)
        .background(targeted ? stage.color.opacity(0.12) : Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(targeted ? stage.color.opacity(0.6) : .clear, lineWidth: 1.5))
        .dropDestination(for: String.self) { ids, _ in
            for id in ids {
                guard let o = model.opportunity(id) else { continue }
                Task { await model.setStage(stage == o.computedStage ? nil : stage, for: o) }
            }
            return !ids.isEmpty
        } isTargeted: { targeted = $0 }
        .animation(.snappy, value: targeted)
    }
}

struct PipelineCard: View {
    @Environment(AppModel.self) private var model
    let opportunity: Opportunity
    @State private var hovering = false

    var body: some View {
        let o = opportunity
        VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .firstTextBaseline) {
                Text(o.displayCompany).font(.callout.weight(.semibold)).lineLimit(1)
                    .foregroundStyle(o.company == nil ? .secondary : .primary)
                Spacer(minLength: 4)
                if model.pendingAction(for: o) != nil {
                    Image(systemName: "exclamationmark.circle.fill").foregroundStyle(.red).imageScale(.small)
                }
                if model.followUpStatus(for: o).needsFollowUp {
                    Image(systemName: "bell.badge.fill").foregroundStyle(.orange).imageScale(.small)
                }
                if o.stageOverride != nil {
                    Image(systemName: "hand.raised.fill").foregroundStyle(.secondary).imageScale(.small)
                }
            }
            Text(o.displayTitle).font(.caption).lineLimit(2).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 4) {
                if let r = o.recruiters.first {
                    Avatar(name: r.displayName, size: 16)
                    Text(r.displayName).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 4)
                Text(o.lastActivity.formatted(.relative(presentation: .numeric, unitsStyle: .abbreviated)))
                    .font(.caption2).foregroundStyle(.tertiary)
            }
        }
        .padding(10)
        .background(.background, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(hovering ? Color.accentColor.opacity(0.5) : Color.primary.opacity(0.08)))
        .shadow(color: .black.opacity(hovering ? 0.12 : 0.04), radius: hovering ? 4 : 1, y: 1)
        .onHover { hovering = $0 }
        .contentShape(Rectangle())
    }
}
