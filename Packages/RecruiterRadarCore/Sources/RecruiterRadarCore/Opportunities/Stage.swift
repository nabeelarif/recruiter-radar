import Foundation

public enum Stage: String, Codable, CaseIterable, Sendable, Hashable {
    case outreach, discussing, rtr, submitted, interview1, interview2, interview3Plus, offer
    case rejected, withdrawn, goneQuiet

    /// Stages shown as pipeline columns, in order.
    public static let pipeline: [Stage] = [.outreach, .discussing, .rtr, .submitted, .interview1, .interview2, .interview3Plus, .offer]
    public static let closed: [Stage] = [.rejected, .withdrawn, .goneQuiet]

    /// Progress order; terminal stages sit outside it.
    public var rank: Int { Stage.pipeline.firstIndex(of: self) ?? -1 }
    /// Explicitly over. A "gone quiet" opportunity can still come back, so it doesn't count here.
    public var isClosed: Bool { [.rejected, .withdrawn].contains(self) }
    /// Still in play: what "open" means in lists, badges and the dashboard.
    public var isActive: Bool { !Stage.closed.contains(self) }

    public var title: String {
        switch self {
        case .outreach: "Outreach"
        case .discussing: "Discussing"
        case .rtr: "RTR"
        case .submitted: "Submitted"
        case .interview1: "Interview 1"
        case .interview2: "Interview 2"
        case .interview3Plus: "Interview 3+"
        case .offer: "Offer"
        case .rejected: "Rejected"
        case .withdrawn: "Withdrawn"
        case .goneQuiet: "Gone quiet"
        }
    }

    public static func interview(round: Int?) -> Stage {
        switch round ?? 1 {
        case ...1: .interview1
        case 2: .interview2
        default: .interview3Plus
        }
    }

    /// The stage an event moves an opportunity to (nil = no change).
    public static func from(_ e: Extraction) -> Stage? {
        switch e.eventType {
        case .initialOutreach: .outreach
        case .jobDetailsShared: .discussing
        case .rtrRequested, .rtrSigned: .rtr
        case .submittedToClient: .submitted
        case .interviewInvitation, .interviewScheduled, .interviewCompleted: interview(round: e.interviewRound)
        case .offer: .offer
        case .rejection: .rejected
        case .rejectionRetracted, .other: nil
        }
    }
}

public struct StageOverride: Codable, Equatable, Hashable, Sendable {
    public var stage: Stage
    public var at: Date
    public init(stage: Stage, at: Date) { self.stage = stage; self.at = at }
}

public enum StageRules {
    /// Highest progress stage reached; `.rejected` if a rejection is the latest decisive event.
    /// A withdrawn rejection is as if it never happened: the earlier progress stands.
    public static func computedStage(_ events: [TimelineEvent]) -> Stage {
        var best: Stage = .outreach
        var bestDate = Date.distantPast
        var rejectedAt: Date?
        for ev in events.sorted(by: { $0.date < $1.date }) {
            if ev.isFromMe {
                // Answering a rejection doesn't reopen it; only the recruiter moving things on does.
                let isRejected = rejectedAt.map { $0 >= bestDate } ?? false
                if best == .outreach, !isRejected { best = .discussing; bestDate = ev.date }
                continue
            }
            if ev.extraction?.eventType == .rejectionRetracted { rejectedAt = nil }
            guard let e = ev.extraction, let s = Stage.from(e) else { continue }
            if s == .rejected {
                rejectedAt = ev.date
            } else if s.rank >= best.rank {
                best = s
                bestDate = ev.date
            }
        }
        if let rejectedAt, rejectedAt >= bestDate { return .rejected }
        return best
    }

    /// A manual stage sticks until a *newer* email clearly moves things on (further stage, rejection or offer).
    public static func effectiveStage(computed: Stage, override: StageOverride?, events: [TimelineEvent]) -> Stage {
        guard let override else { return computed }
        let newer = events.filter { $0.date > override.at && !$0.isFromMe }
        guard !newer.isEmpty else { return override.stage }
        let newerStage = computedStage(newer)
        if newerStage == .rejected { return .rejected }
        if override.stage.isClosed { return override.stage }
        let hasProgress = newer.contains { $0.extraction.flatMap(Stage.from) != nil }
        return hasProgress && newerStage.rank > override.stage.rank ? newerStage : override.stage
    }
}
