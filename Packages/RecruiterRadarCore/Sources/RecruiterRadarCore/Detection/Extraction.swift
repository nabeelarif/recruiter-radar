import Foundation

public enum EventType: String, Codable, CaseIterable, Sendable {
    case initialOutreach = "initial_outreach"
    case jobDetailsShared = "job_details_shared"
    case rtrRequested = "rtr_requested"
    case rtrSigned = "rtr_signed"
    case submittedToClient = "submitted_to_client"
    case interviewInvitation = "interview_invitation"
    case interviewScheduled = "interview_scheduled"
    case interviewCompleted = "interview_completed"
    case offer
    case rejection
    case rejectionRetracted = "rejection_retracted"
    case other

    public var title: String {
        switch self {
        case .initialOutreach: "Initial outreach"
        case .jobDetailsShared: "Job details shared"
        case .rtrRequested: "RTR requested"
        case .rtrSigned: "RTR signed"
        case .submittedToClient: "Submitted to client"
        case .interviewInvitation: "Interview invitation"
        case .interviewScheduled: "Interview scheduled"
        case .interviewCompleted: "Interview completed"
        case .offer: "Offer"
        case .rejection: "Rejection"
        case .rejectionRetracted: "Rejection withdrawn"
        case .other: "Other"
        }
    }
}

public enum WorkMode: String, Codable, CaseIterable, Sendable {
    case remote, hybrid, onsite, unknown
}

public struct Meeting: Codable, Equatable, Hashable, Sendable {
    public var start: Date
    public var end: Date?
    public var platform: String?
    public var joinURL: String?

    public init(start: Date, end: Date? = nil, platform: String? = nil, joinURL: String? = nil) {
        self.start = start; self.end = end; self.platform = platform; self.joinURL = joinURL
    }

    /// An hour after the start when the email gave no end time.
    public var effectiveEnd: Date { end ?? start.addingTimeInterval(3_600) }
    /// False while it's still ahead or under way.
    public func isOver(at now: Date) -> Bool { effectiveEnd <= now }

    public var joinLink: URL? { joinURL.flatMap(URL.init(string:)) }
    /// " · Zoom", or empty when the platform is unknown. For appending to a time or title.
    public var platformSuffix: String { platform.map { " · \($0)" } ?? "" }
}

public enum ActionKind: String, Codable, CaseIterable, Sendable {
    case schedule, reply, assessment
    case sendDocuments = "send_documents"
    case sign, other

    public var title: String {
        switch self {
        case .schedule: "Book a time"
        case .reply: "Reply"
        case .assessment: "Complete an assessment"
        case .sendDocuments: "Send documents"
        case .sign: "Sign or confirm"
        case .other: "Action needed"
        }
    }
}

/// Something an email asks me to do before my application can move on.
public struct ActionRequest: Codable, Equatable, Hashable, Sendable {
    public var kind: ActionKind
    public var detail: String?
    /// Where to do it. Only ever a web address copied from the email.
    public var link: String?
    public var deadline: Date?

    public init(kind: ActionKind, detail: String? = nil, link: String? = nil, deadline: Date? = nil) {
        self.kind = kind; self.detail = detail; self.link = link; self.deadline = deadline
    }

    public var url: URL? { link.flatMap(URL.init(string:)) }
    public func hasDeadline(after date: Date) -> Bool { deadline.map { $0 > date } ?? false }
}

/// What one of my replies to an interview invitation did about its time. Stored per reply.
public struct ReplyCheck: Codable, Equatable, Hashable, Sendable {
    public enum Outcome: String, Codable, CaseIterable, Sendable {
        /// I agreed to one specific time that was offered.
        case confirmed
        /// I declined, cancelled or asked to change it.
        case withdrawn
        case unchanged
    }
    public var outcome: Outcome
    /// The agreed time; only with `.confirmed`.
    public var meeting: Meeting?

    public init(outcome: Outcome, meeting: Meeting? = nil) {
        self.outcome = outcome; self.meeting = meeting
    }
}

/// Validated output of the Claude extraction step. Stored per message.
public struct Extraction: Codable, Equatable, Hashable, Sendable {
    /// Bump when the analysis learns to extract something new, so older results can be checked again on request.
    /// 2: action requests and interview invitations. 3: withdrawn rejections.
    public static let currentVersion = 3

    public var isJobRelated: Bool
    public var confidence: Double?
    public var recruiterName: String?
    public var recruiterEmail: String?
    public var agency: String?
    /// Hiring company; nil together with `isUndisclosedClient` when the recruiter hides it.
    public var company: String?
    public var isUndisclosedClient: Bool
    public var jobTitle: String?
    public var location: String?
    public var workMode: WorkMode
    public var compensation: String?
    public var eventType: EventType
    public var interviewRound: Int?
    public var meeting: Meeting?
    public var summary: String?
    /// Short distinctive description of the role, used for duplicate detection of undisclosed-client pitches.
    public var roleFingerprint: String?
    public var action: ActionRequest?
    /// The `currentVersion` that produced this. nil for results saved before versions were recorded.
    public var version: Int?

    public init(isJobRelated: Bool, confidence: Double? = nil, recruiterName: String? = nil, recruiterEmail: String? = nil,
                agency: String? = nil, company: String? = nil, isUndisclosedClient: Bool = false, jobTitle: String? = nil,
                location: String? = nil, workMode: WorkMode = .unknown, compensation: String? = nil,
                eventType: EventType = .other, interviewRound: Int? = nil, meeting: Meeting? = nil,
                summary: String? = nil, roleFingerprint: String? = nil, action: ActionRequest? = nil) {
        self.isJobRelated = isJobRelated; self.confidence = confidence; self.recruiterName = recruiterName
        self.recruiterEmail = recruiterEmail; self.agency = agency; self.company = company
        self.isUndisclosedClient = isUndisclosedClient; self.jobTitle = jobTitle; self.location = location
        self.workMode = workMode; self.compensation = compensation; self.eventType = eventType
        self.interviewRound = interviewRound; self.meeting = meeting; self.summary = summary
        self.roleFingerprint = roleFingerprint; self.action = action
    }

    /// A job email analysed before the analysis learned what it extracts now.
    public var needsRecheck: Bool { isJobRelated && (version ?? 1) < Self.currentVersion }

    /// An interview invitation with the time still to be agreed, so my reply may settle it.
    public var proposesInterviewTime: Bool { eventType == .interviewInvitation && meeting == nil }

    /// A recruiter email after which a time I agreed to earlier no longer stands on its own:
    /// they gave the real time, or the process moved past it.
    public var closesInterviewProposal: Bool { meeting != nil || [.rejection, .interviewCompleted, .offer].contains(eventType) }

    public static let notJobRelated = Extraction(isJobRelated: false)
}
