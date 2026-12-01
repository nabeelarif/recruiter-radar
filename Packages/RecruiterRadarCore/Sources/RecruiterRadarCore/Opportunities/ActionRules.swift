import Foundation

/// A request that's still waiting on me.
public struct PendingAction: Identifiable, Hashable, Sendable {
    public var id: String { eventKey }
    public let opportunityID: String
    /// The email that asked.
    public let eventKey: String
    public let company: String
    public let title: String
    public let requester: String?
    public let request: ActionRequest
    public let receivedAt: Date
    public let gmailURL: URL

    public func isOverdue(at now: Date) -> Bool { request.deadline.map { $0 < now } ?? false }
}

/// Decides which requests are still open. Worked out from the emails each time, so nothing can get out of step.
public enum ActionRules {
    /// Requests older than this are dropped, unless their deadline is still ahead.
    public static let maxAgeDays = 30

    /// The opportunity's latest request, unless I've answered it, it's been overtaken, or I marked it done.
    /// Only the latest counts: a newer request replaces an older one, which is often just a reminder.
    public static func pending(_ o: Opportunity, handled: Set<String> = [], now: Date) -> PendingAction? {
        guard !o.stage.isClosed,
              let index = o.events.lastIndex(where: { !$0.isFromMe && $0.extraction?.action != nil }) else { return nil }
        let ev = o.events[index]
        guard let request = ev.extraction?.action, !handled.contains(ev.key) else { return nil }
        let later = o.events[(index + 1)...]
        let retractedAt = later.last { !$0.isFromMe && $0.extraction?.eventType == .rejectionRetracted }?.date
        let isSettled = later.contains { next in
            if next.isFromMe { return true }
            guard let event = next.extraction?.eventType else { return false }
            // A rejection that was later withdrawn settles nothing.
            if event == .rejection, let retractedAt, next.date <= retractedAt { return false }
            return settles(event, request.kind)
        }
        if isSettled { return nil }
        guard ev.date >= cutoff(now: now) || request.hasDeadline(after: now) else { return nil }
        return PendingAction(opportunityID: o.id, eventKey: ev.key, company: o.displayCompany, title: o.displayTitle,
                             requester: ev.extraction?.recruiterName ?? ev.message.from.name,
                             request: request, receivedAt: ev.date, gmailURL: ev.message.gmailURL)
    }

    /// Emails older than this are too old to act on.
    public static func cutoff(now: Date) -> Date { now.addingTimeInterval(-Double(maxAgeDays) * 86_400) }

    /// The request I marked done on this opportunity, if bringing it back would show it again.
    public static func dismissed(_ o: Opportunity, handled: Set<String>, now: Date) -> PendingAction? {
        guard let action = pending(o, now: now), handled.contains(action.eventKey) else { return nil }
        return action
    }

    /// Whether a later email shows the request no longer needs doing.
    static func settles(_ event: EventType, _ kind: ActionKind) -> Bool {
        switch event {
        case .rejection, .interviewCompleted: true
        // A confirmed time answers a request for one, or for the reply that would lead to it.
        case .interviewScheduled: [.schedule, .reply, .assessment, .sendDocuments].contains(kind)
        case .rtrSigned, .submittedToClient: [.sign, .reply, .sendDocuments].contains(kind)
        default: false
        }
    }

    /// Open requests, most pressing first: by deadline, then the longest waiting.
    public static func all(_ opps: [Opportunity], handled: Set<String> = [], now: Date) -> [PendingAction] {
        opps.compactMap { pending($0, handled: handled, now: now) }.sorted {
            ($0.request.deadline ?? .distantFuture, $0.receivedAt) < ($1.request.deadline ?? .distantFuture, $1.receivedAt)
        }
    }
}
