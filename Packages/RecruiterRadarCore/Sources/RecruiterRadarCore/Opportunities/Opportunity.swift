import Foundation

/// One email on an opportunity's timeline: a recruiter email with its extraction, or one of my replies.
public struct TimelineEvent: Identifiable, Hashable, Sendable {
    public var id: String { key }
    public let key: String
    public let message: EmailMessage
    public let extraction: Extraction?

    public init(message: EmailMessage, extraction: Extraction?) {
        self.key = MessageRecord.key(account: message.account, id: message.id)
        self.message = message
        self.extraction = extraction
    }

    public var date: Date { message.date }
    public var isFromMe: Bool { message.isFromMe }
    public var threadKey: String { Self.threadKey(account: message.account, threadID: message.threadId) }

    /// Also the stored `ThreadBackfillRecord.key` format.
    static func threadKey(account: String, threadID: String) -> String { "\(account)|\(threadID)" }
}

public struct Recruiter: Hashable, Sendable, Identifiable {
    public var id: String { identity }
    public var name: String?
    public var email: String?
    public var agency: String?

    /// Email when known, else normalised name (LinkedIn messages often lack the recruiter's address).
    public var identity: String { email ?? "name:" + (name ?? "?").lowercased().filter { $0.isLetter || $0 == " " } }
    public var displayName: String { name ?? email ?? "Unknown recruiter" }

    /// "Elena Hartley" ≈ "Elena H." ≈ "elena hartley": same first name and matching last-name initial.
    public static func sameName(_ a: String?, _ b: String?) -> Bool {
        func parts(_ s: String?) -> [String]? {
            guard let s else { return nil }
            let p = s.lowercased().components(separatedBy: CharacterSet.letters.inverted).filter { !$0.isEmpty }
            return p.count >= 2 ? p : nil
        }
        guard let pa = parts(a), let pb = parts(b), pa[0] == pb[0] else { return false }
        let la = pa.last!, lb = pb.last!
        if la == lb { return true }
        return (la.count == 1 || lb.count == 1) && la.first == lb.first
    }
}

public struct Opportunity: Identifiable, Hashable, Sendable {
    /// Key of the first email that created it. Stable as long as that email exists.
    public let id: String
    public var company: String?
    public var isUndisclosedClient: Bool
    public var title: String?
    public var location: String?
    public var workMode: WorkMode
    public var compensation: String?
    public var roleFingerprint: String?
    public var recruiters: [Recruiter]
    public var events: [TimelineEvent]
    public var computedStage: Stage
    public var stageOverride: StageOverride?
    public var notes: String

    public var stage: Stage { StageRules.effectiveStage(computed: computedStage, override: stageOverride, events: events) }
    public var accounts: [String] { Array(Set(events.map(\.message.account))).sorted() }
    public var messageKeys: Set<String> { Set(events.map(\.key)) }
    /// Same as `messageKeys.contains`, without building the set.
    public func contains(messageKey: String) -> Bool { events.contains { $0.key == messageKey } }
    public var firstSeen: Date { events.first?.date ?? .distantPast }
    public var lastActivity: Date { events.last?.date ?? .distantPast }
    public var lastEvent: TimelineEvent? { events.last }
    public var recruiterIdentities: Set<String> { Set(recruiters.map(\.identity)) }

    public var displayCompany: String { company ?? (isUndisclosedClient ? "Undisclosed client" : "Unknown company") }
    public var displayTitle: String { title ?? events.first(where: { !$0.isFromMe })?.message.subject ?? "Untitled role" }
    public var headline: String { "\(displayCompany) — \(displayTitle)" }

    /// Meetings mentioned anywhere in the timeline.
    public var meetings: [(event: TimelineEvent, meeting: Meeting)] {
        events.compactMap { ev in ev.extraction?.meeting.map { (ev, $0) } }
    }
}
