import AppKit
import SwiftUI
import RecruiterRadarCore

/// "Due Friday at 5 PM" in red when late, otherwise how long ago it was asked.
struct ActionTiming: View {
    let action: PendingAction

    var body: some View {
        if let deadline = action.request.deadline {
            let overdue = action.isOverdue(at: .now)
            Text("\(overdue ? "Overdue — was due" : "Due") \(deadline.formatted(date: .abbreviated, time: .shortened))")
                .font(.caption.weight(.semibold))
                .foregroundStyle(overdue ? .red : .primary)
        } else {
            Text("Asked \(action.receivedAt.formatted(.relative(presentation: .named)))")
                .font(.caption).foregroundStyle(.secondary)
        }
    }
}

/// Where to do it, and "Done" for what the app can't see, such as a time booked through a link.
struct ActionButtons: View {
    @Environment(AppModel.self) private var model
    let action: PendingAction

    var body: some View {
        HStack(spacing: 8) {
            if let url = action.request.url, let host = url.host() {
                // The site's name is on the button because the link came from an email.
                Button("Open \(host)") { NSWorkspace.shared.open(url) }
                    .buttonStyle(.borderedProminent)
                    .help(url.absoluteString)
            }
            Button("Open in Gmail") { NSWorkspace.shared.open(action.gmailURL) }
            Button("Done", systemImage: "checkmark") { Task { await model.setActionDone(action) } }
                .help("I’ve done this. It also clears by itself when you reply in the thread or a time is confirmed.")
        }
        .fixedSize()
    }
}

/// The top of the Dashboard: everything someone is waiting for me to do.
struct ActionCard: View {
    @Environment(AppModel.self) private var model
    let onOpen: (Opportunity.ID) -> Void
    let onSeeAll: () -> Void
    private let limit = 5

    var body: some View {
        let actions = model.pendingActions
        Card {
            VStack(alignment: .leading, spacing: 10) {
                SectionHeader(title: "Needs your action", count: actions.count, systemImage: "exclamationmark.circle")
                ForEach(actions.prefix(limit)) { action in
                    HStack(spacing: 12) {
                        Button { onOpen(action.opportunityID) } label: {
                            HStack(spacing: 10) {
                                Avatar(name: action.requester ?? action.company, size: 26)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("\(action.request.kind.title) · \(action.company) — \(action.title)")
                                        .fontWeight(.medium).lineLimit(1)
                                    if let detail = action.request.detail {
                                        Text(detail).font(.callout).foregroundStyle(.secondary).lineLimit(1)
                                    }
                                    ActionTiming(action: action)
                                }
                                Spacer(minLength: 0)
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        ActionButtons(action: action)
                    }
                    .padding(10)
                    .background(.red.opacity(0.07), in: RoundedRectangle(cornerRadius: 9))
                }
                if actions.count > limit {
                    Button("See all \(actions.count)", action: onSeeAll).buttonStyle(.link)
                }
            }
        }
    }
}
