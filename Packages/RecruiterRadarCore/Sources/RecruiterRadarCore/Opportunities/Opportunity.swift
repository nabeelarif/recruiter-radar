import Foundation

/// One email on an opportunity's timeline: a recruiter email with its extraction, or one of my replies.
public struct TimelineEvent: Identifiable, Hashable, Sendable {
    public var id: String { key }
    public let key: String
    public let message: EmailMessage
    public let extraction: Extraction?

    /// Only on my replies to interview invitations.
    public let replyCheck: ReplyCheck?

    /// The calendar invite attached to a recruiter's email.
    public let invite: CalendarInvite?

    public init(message: EmailMessage, extraction: Extraction?, replyCheck: ReplyCheck? = nil) {
        self.key = MessageRecord.key(account: message.account, id: message.id)
        self.message = message
        self.extraction = extraction
        self.replyCheck = replyCheck
        self.invite = message.isFromMe ? nil : message.calendarText.flatMap { CalendarInvite(ics: $0) }
    }

    /// The time this email puts on the timeline: the recruiter's, or one I agreed to in a reply.
    /// An attached invite is exact, so it outranks what was read from the text; a cancellation has no time.
    public var meeting: Meeting? {
        if isFromMe { return replyCheck?.meeting }
        guard let invite else { return extraction?.meeting }
        if invite.isCancelled { return nil }
        var m = invite.meeting
        m.platform = m.platform ?? extraction?.meeting?.platform
        m.joinURL = m.joinURL ?? extraction?.meeting?.joinURL
        return m
    }
    /// A time only my reply vouches for, until the recruiter sends their own.
    public var isTentativeMeeting: Bool { isFromMe && meeting != nil }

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

    /// Meetings the recruiter gave anywhere in the timeline, plus a time I've agreed to that still stands
    /// (its event is my reply). The recruiter's own time, a fresh invitation or a rejection replaces mine.
    public var meetings: [(event: TimelineEvent, meeting: Meeting)] {
        var out: [(event: TimelineEvent, meeting: Meeting)] = []
        var tentative: (event: TimelineEvent, meeting: Meeting)?
        for ev in events {
            if ev.isFromMe {
                switch ev.replyCheck?.outcome {
                case .confirmed: tentative = ev.meeting.map { (ev, $0) }
                case .withdrawn: tentative = nil
                case .unchanged, nil: break
                }
            } else {
                if let invite = ev.invite {
                    // A newer copy of an event replaces the older one. A cancellation also removes
                    // any other mention of that time.
                    out.removeAll {
                        invite.uid != nil && $0.event.invite?.uid == invite.uid || invite.isCancelled && $0.meeting.start == invite.start
                    }
                    if invite.isCancelled {
                        if tentative?.meeting.start == invite.start { tentative = nil }
                        continue
                    }
                }
                if let m = ev.meeting { out.append((ev, m)) }
                if ev.meeting != nil || ev.extraction.map({ $0.closesInterviewProposal || $0.proposesInterviewTime }) == true {
                    tentative = nil
                }
            }
        }
        // Not twice when their invite for that time had already arrived before I answered.
        if let tentative, !out.contains(where: { $0.meeting.start == tentative.meeting.start }) { out.append(tentative) }
        return out
    }

    /// The interview round of a meeting's email. My reply doesn't say, so it takes the invitation's.
    public func interviewRound(of event: TimelineEvent) -> Int? {
        guard event.isFromMe else { return event.extraction?.interviewRound }
        return events.last { !$0.isFromMe && $0.date <= event.date && $0.extraction?.interviewRound != nil }?.extraction?.interviewRound
    }
}
