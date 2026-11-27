import Foundation

public enum EventType: String, Codable, CaseIterable, Sendable {
    case initialOutreach = "initial_outreach"
    case jobDetailsShared = "job_details_shared"
    case rtrRequested = "rtr_requested"
    case rtrSigned = "rtr_signed"
    case submittedToClient = "submitted_to_client"
    case interviewScheduled = "interview_scheduled"
    case interviewCompleted = "interview_completed"
    case offer
    case rejection
    case other

    public var title: String {
        switch self {
        case .initialOutreach: "Initial outreach"
        case .jobDetailsShared: "Job details shared"
        case .rtrRequested: "RTR requested"
        case .rtrSigned: "RTR signed"
        case .submittedToClient: "Submitted to client"
        case .interviewScheduled: "Interview scheduled"
        case .interviewCompleted: "Interview completed"
        case .offer: "Offer"
        case .rejection: "Rejection"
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

/// Validated output of the Claude extraction step. Stored per message.
public struct Extraction: Codable, Equatable, Hashable, Sendable {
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

    public init(isJobRelated: Bool, confidence: Double? = nil, recruiterName: String? = nil, recruiterEmail: String? = nil,
                agency: String? = nil, company: String? = nil, isUndisclosedClient: Bool = false, jobTitle: String? = nil,
                location: String? = nil, workMode: WorkMode = .unknown, compensation: String? = nil,
                eventType: EventType = .other, interviewRound: Int? = nil, meeting: Meeting? = nil,
                summary: String? = nil, roleFingerprint: String? = nil) {
        self.isJobRelated = isJobRelated; self.confidence = confidence; self.recruiterName = recruiterName
        self.recruiterEmail = recruiterEmail; self.agency = agency; self.company = company
        self.isUndisclosedClient = isUndisclosedClient; self.jobTitle = jobTitle; self.location = location
        self.workMode = workMode; self.compensation = compensation; self.eventType = eventType
        self.interviewRound = interviewRound; self.meeting = meeting; self.summary = summary
        self.roleFingerprint = roleFingerprint
    }

    public static let notJobRelated = Extraction(isJobRelated: false)
}
