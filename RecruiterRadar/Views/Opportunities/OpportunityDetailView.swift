import SwiftUI
import RecruiterRadarCore

struct OpportunityDetailView: View {
    @Environment(AppModel.self) private var model
    let opportunity: Opportunity
    @State private var notes = ""
    @State private var noteTask: Task<Void, Never>?

    var body: some View {
        let o = opportunity
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                header(o)
                banners(o)
                recruiters(o)
                notesEditor(o)
                timeline(o)
            }
            .padding(24)
            .frame(maxWidth: 820, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
        .background(.background)
        .onAppear { notes = o.notes }
        .onChange(of: o.id) { _, _ in notes = o.notes }
        // A merge or split can change the notes under an open editor. Follow it unless there are unsaved edits,
        // otherwise the next keystroke would save the old text over the combined notes.
        .onChange(of: o.notes) { old, new in if notes == old { notes = new } }
    }

    // MARK: Header

    private func header(_ o: Opportunity) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(o.displayCompany.uppercased())
                        .font(.caption.weight(.semibold)).tracking(0.6)
                        .foregroundStyle(.secondary)
                    Text(o.displayTitle)
                        .font(.title.weight(.semibold))
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer()
                actionsMenu(o)
            }
            FlowLayout(spacing: 6) {
                StageMenu(opportunity: o)
                if let loc = o.location { Chip(text: loc, systemImage: "mappin.and.ellipse") }
                if o.workMode != .unknown { Chip(text: o.workMode.rawValue.capitalized, systemImage: "house") }
                if let pay = o.compensation { Chip(text: pay, systemImage: "dollarsign.circle", tint: .green) }
                ForEach(o.accounts, id: \.self) { Chip(text: $0, systemImage: "envelope") }
                Chip(text: "\(o.events.count) email\(o.events.count == 1 ? "" : "s")", systemImage: "tray.full")
            }
        }
    }

    private func actionsMenu(_ o: Opportunity) -> some View {
        Menu {
            if let last = o.events.last {
                Button("Open Latest Email in Gmail", systemImage: "arrow.up.right.square") { NSWorkspace.shared.open(last.message.gmailURL) }
            }
            if let dismissed = model.dismissedAction(for: o) {
                Button("Restore Request Marked Done", systemImage: "arrow.uturn.backward.circle") {
                    Task { await model.setActionDone(dismissed, done: false) }
                }
            }
            if o.stageOverride != nil {
                Button("Reset Stage to Automatic", systemImage: "arrow.uturn.backward") { Task { await model.setStage(nil, for: o) } }
            }
            Menu("Merge Into", systemImage: "arrow.triangle.merge") {
                ForEach(model.opportunities.filter { $0.id != o.id }) { other in
                    Button(other.headline) { Task { await model.merge(o, into: other) } }
                }
            }
        } label: {
            Image(systemName: "ellipsis.circle").imageScale(.large)
        }
        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
        .help("More actions")
    }

    // MARK: Banners

    @ViewBuilder
    private func banners(_ o: Opportunity) -> some View {
        if let action = model.pendingAction(for: o) {
            Banner(tint: .red, systemImage: "exclamationmark.circle") {
                VStack(alignment: .leading, spacing: 2) {
                    Text(action.request.kind.title).font(.headline)
                    if let detail = action.request.detail {
                        Text(detail).font(.callout).fixedSize(horizontal: false, vertical: true)
                    }
                    ActionTiming(action: action)
                }
            } trailing: {
                ActionButtons(action: action)
            }
        }
        if let next = o.meetings.filter({ !$0.meeting.isOver(at: .now) }).min(by: { $0.meeting.start < $1.meeting.start }) {
            Banner(tint: .blue, systemImage: "calendar.badge.clock") {
                VStack(alignment: .leading, spacing: 2) {
                    Text((next.event.isTentativeMeeting ? "Tentative interview" : "Interview")
                         + (o.interviewRound(of: next.event).map { " · round \($0)" } ?? "")).font(.headline)
                    Text(next.meeting.start.formatted(date: .complete, time: .shortened)
                         + next.meeting.platformSuffix).font(.callout)
                    if next.event.isTentativeMeeting {
                        Text("You agreed to this time in a reply. Waiting for the recruiter to confirm.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
            } trailing: {
                if let url = next.meeting.joinLink {
                    Link("Join", destination: url).buttonStyle(.borderedProminent)
                }
            }
        }
        let status = model.followUpStatus(for: o)
        if case .needsFollowUp(let since, let due, let reason) = status {
            Banner(tint: .orange, systemImage: "bell.badge") {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Time to follow up").font(.headline)
                    Text("\(reason) — waiting since \(since.formatted(date: .abbreviated, time: .omitted)), due \(due.formatted(.relative(presentation: .named))).")
                        .font(.callout)
                }
            } trailing: {
                if let last = o.events.last(where: { !$0.isFromMe }) ?? o.events.last {
                    Button("Open in Gmail") { NSWorkspace.shared.open(last.message.gmailURL) }
                }
            }
        } else if case .goneQuiet(let since) = status {
            Banner(tint: .brown, systemImage: "moon.zzz") {
                Text("Gone quiet — nothing since \(since.formatted(date: .abbreviated, time: .omitted)).").font(.callout)
            } trailing: { EmptyView() }
        }
    }

    // MARK: Recruiters

    private func recruiters(_ o: Opportunity) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionHeader(title: "Recruiters", count: o.recruiters.count)
            if o.recruiters.isEmpty {
                Text("No recruiter identified.").foregroundStyle(.secondary)
            }
            ForEach(o.recruiters) { r in
                HStack(spacing: 10) {
                    Avatar(name: r.displayName)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(r.displayName).font(.body.weight(.medium))
                        Text([r.agency, r.email].compactMap { $0 }.joined(separator: " · "))
                            .font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                    }
                    Spacer()
                    if let email = r.email {
                        Button { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(email, forType: .string) } label: {
                            Image(systemName: "doc.on.doc")
                        }
                        .buttonStyle(.borderless).help("Copy email address")
                    }
                }
            }
        }
    }

    // MARK: Notes

    private func notesEditor(_ o: Opportunity) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionHeader(title: "Notes")
            TextEditor(text: $notes)
                .font(.body)
                .scrollContentBackground(.hidden)
                .padding(8)
                .frame(minHeight: 80)
                .background(.background.secondary, in: RoundedRectangle(cornerRadius: 8))
                .overlay(alignment: .topLeading) {
                    if notes.isEmpty {
                        Text("Rate negotiated, who to ping, anything worth remembering…")
                            .foregroundStyle(.tertiary).padding(.horizontal, 13).padding(.vertical, 8).allowsHitTesting(false)
                    }
                }
                .onChange(of: notes) { _, new in
                    guard new != o.notes else { return }
                    noteTask?.cancel()
                    noteTask = Task {
                        try? await Task.sleep(for: .milliseconds(700))
                        guard !Task.isCancelled else { return }
                        await model.setNote(new, for: o)
                    }
                }
        }
    }

    // MARK: Timeline

    private func timeline(_ o: Opportunity) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionHeader(title: "Timeline", count: o.events.count)
            VStack(alignment: .leading, spacing: 0) {
                let events = Array(o.events.reversed())
                ForEach(Array(events.enumerated()), id: \.element.id) { i, ev in
                    TimelineItemView(event: ev, isLast: i == events.count - 1, canSplit: o.events.count > 1 && !ev.isFromMe) {
                        Task { await model.splitOut(ev) }
                    }
                }
            }
        }
    }
}

struct TimelineItemView: View {
    let event: TimelineEvent
    let isLast: Bool
    let canSplit: Bool
    let onSplit: () -> Void
    @State private var hovering = false

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(spacing: 0) {
                Circle()
                    .fill(event.isFromMe ? Color.secondary : (event.extraction.flatMap(Stage.from)?.color ?? .accentColor))
                    .frame(width: 10, height: 10)
                    .padding(.top, 6)
                if !isLast {
                    Rectangle().fill(.separator).frame(width: 1.5).frame(maxHeight: .infinity)
                }
            }
            .frame(width: 12)

            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    if event.isFromMe {
                        Chip(text: "You", systemImage: "arrowshape.turn.up.left")
                    } else if let e = event.extraction {
                        EventBadge(type: e.eventType, round: e.interviewRound)
                    } else {
                        Chip(text: "Reply")
                    }
                    Text(event.isFromMe ? "You" : event.message.from.displayName)
                        .font(.callout.weight(.medium)).lineLimit(1)
                    Spacer()
                    Text(event.date.formatted(date: .abbreviated, time: .shortened))
                        .font(.caption).foregroundStyle(.secondary).monospacedDigit()
                }
                if let summary = event.extraction?.summary {
                    Text(summary).font(.callout).fixedSize(horizontal: false, vertical: true)
                } else {
                    Text(event.message.subject).font(.callout.weight(.medium))
                }
                if !event.message.snippet.isEmpty {
                    Text(event.message.snippet).font(.caption).foregroundStyle(.secondary).lineLimit(3)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let m = event.meeting {
                    HStack(spacing: 8) {
                        Image(systemName: "calendar").foregroundStyle(.blue)
                        Text((event.isTentativeMeeting ? "Tentative · " : "")
                             + m.start.formatted(date: .abbreviated, time: .shortened) + m.platformSuffix).font(.caption)
                        if let url = m.joinLink, !m.isOver(at: .now) {
                            Link("Join", destination: url).font(.caption)
                        }
                    }
                    .padding(.horizontal, 8).padding(.vertical, 5)
                    .background(.blue.opacity(0.08), in: RoundedRectangle(cornerRadius: 6))
                }
                HStack(spacing: 12) {
                    Button("Open in Gmail", systemImage: "arrow.up.right.square") { NSWorkspace.shared.open(event.message.gmailURL) }
                    if canSplit && hovering {
                        Button("Move to New Opportunity", systemImage: "arrow.branch", action: onSplit)
                    }
                    Spacer(minLength: 4)
                    Text(event.message.account).font(.caption2).foregroundStyle(.tertiary).lineLimit(1).truncationMode(.middle)
                }
                .buttonStyle(.borderless).font(.caption)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(12)
            .background(hovering ? AnyShapeStyle(.background.secondary) : AnyShapeStyle(.clear), in: RoundedRectangle(cornerRadius: 10))
            .padding(.bottom, 10)
        }
        .onHover { hovering = $0 }
        .contextMenu {
            Button("Open in Gmail") { NSWorkspace.shared.open(event.message.gmailURL) }
            if canSplit { Button("Move to New Opportunity", action: onSplit) }
        }
    }
}

struct Banner<Content: View, Trailing: View>: View {
    let tint: Color
    let systemImage: String
    @ViewBuilder var content: Content
    @ViewBuilder var trailing: Trailing

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: systemImage).font(.title2).foregroundStyle(tint)
            content
            Spacer()
            trailing
        }
        .padding(12)
        .background(tint.opacity(0.1), in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(tint.opacity(0.25)))
    }
}

/// Stage badge that doubles as the manual-override menu.
struct StageMenu: View {
    @Environment(AppModel.self) private var model
    let opportunity: Opportunity

    var body: some View {
        let o = opportunity
        Menu {
            Button("Automatic (\(o.computedStage.title))") { Task { await model.setStage(nil, for: o) } }
            Divider()
            ForEach(Stage.pipeline + [.rejected, .withdrawn], id: \.self) { s in
                Button { Task { await model.setStage(s, for: o) } } label: {
                    if o.stageOverride?.stage == s { Label(s.title, systemImage: "checkmark") } else { Text(s.title) }
                }
            }
        } label: {
            HStack(spacing: 3) {
                StageBadge(stage: model.displayStage(o))
                if o.stageOverride != nil { Image(systemName: "hand.raised.fill").imageScale(.small).foregroundStyle(.secondary).help("Set manually") }
            }
        }
        .menuStyle(.borderlessButton).menuIndicator(.visible).fixedSize()
        .help("Change stage")
    }
}
