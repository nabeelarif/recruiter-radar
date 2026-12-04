import Foundation

public enum FollowUpStatus: Equatable, Hashable, Sendable {
    case none
    /// `since`: when the ball landed in their court; `due`: when a nudge is due.
    case needsFollowUp(since: Date, due: Date, reason: String)
    case goneQuiet(since: Date)

    public var needsFollowUp: Bool { if case .needsFollowUp = self { return true }; return false }
    public var isGoneQuiet: Bool { if case .goneQuiet = self { return true }; return false }
    public var waitingSince: Date? { if case .needsFollowUp(let since, _, _) = self { return since }; return nil }
}

public struct UpcomingInterview: Identifiable, Hashable, Sendable {
    public var id: String { "\(opportunityID)|\(meeting.start.timeIntervalSince1970)" }
    public let opportunityID: String
    public let company: String
    public let title: String
    public let round: Int?
    public let meeting: Meeting
    /// Agreed in my reply, not yet confirmed by the recruiter.
    public var isTentative = false
}

public enum FollowUpRules {
    public static func status(_ o: Opportunity, now: Date, followUpBusinessDays: Int, goneQuietDays: Int,
                              calendar: Calendar = .current) -> FollowUpStatus {
        guard !o.stage.isClosed, let last = o.lastEvent else { return .none }
        if o.stage == .goneQuiet { return .goneQuiet(since: o.lastActivity) }

        // Nothing to chase while an interview is still ahead or under way.
        let meetings = o.meetings.map(\.meeting)
        if meetings.contains(where: { !$0.isOver(at: now) }) { return .none }

        // Silence starts at the last email, or when the last interview ended if that's later.
        let lastMeetingEnd = meetings.map(\.effectiveEnd).max()
        let quietSince = max(last.date, lastMeetingEnd ?? last.date)
        let daysSince = calendar.calendarDays(from: quietSince, to: now)
        if daysSince >= goneQuietDays { return .goneQuiet(since: quietSince) }

        var trigger: (Date, String)?
        if last.isFromMe {
            trigger = (last.date, "You replied and haven't heard back")
        } else if let e = last.extraction, e.eventType == .interviewCompleted {
            trigger = (last.date, "Interview done — no news since")
        }
        // An interview whose time has passed with no email afterwards.
        if let end = lastMeetingEnd, last.date <= end, trigger.map({ $0.0 < end }) ?? true {
            let isTentative = o.meetings.contains { $0.event.isTentativeMeeting && $0.meeting.effectiveEnd == end }
            trigger = (end, isTentative ? "The time you agreed to has passed — no news since" : "Interview happened — no news since")
        }
        guard let (since, reason) = trigger else { return .none }
        let due = addBusinessDays(followUpBusinessDays, to: since, calendar: calendar)
        return now >= due ? .needsFollowUp(since: since, due: due, reason: reason) : .none
    }

    /// The opportunity's stage for display, folding "gone quiet" in.
    public static func displayStage(_ o: Opportunity, status: FollowUpStatus) -> Stage {
        status.isGoneQuiet && !o.stage.isClosed && o.stageOverride == nil ? .goneQuiet : o.stage
    }

    public static func addBusinessDays(_ n: Int, to date: Date, calendar: Calendar = .current) -> Date {
        var d = date
        var added = 0
        while added < n {
            d = calendar.date(byAdding: .day, value: 1, to: d)!
            if !calendar.isDateInWeekend(d) { added += 1 }
        }
        return d
    }

    public static func businessDays(from a: Date, to b: Date, calendar: Calendar = .current) -> Int {
        guard b > a else { return 0 }
        var count = 0
        var d = calendar.startOfDay(for: a)
        let end = calendar.startOfDay(for: b)
        while d < end {
            d = calendar.date(byAdding: .day, value: 1, to: d)!
            if !calendar.isDateInWeekend(d) { count += 1 }
        }
        return count
    }

    public static func upcomingInterviews(_ opps: [Opportunity], now: Date) -> [UpcomingInterview] {
        // An update or cancellation can land on a different card from the original invite, so the newest copy
        // of each event is found across all of them.
        var newest: [String: Date] = [:]
        for ev in opps.flatMap(\.events) {
            guard let uid = ev.invite?.uid else { continue }
            newest[uid] = max(newest[uid] ?? ev.date, ev.date)
        }
        var seen = Set<String>()
        return opps.filter { !$0.stage.isClosed }.flatMap { o in
            o.meetings.filter { m in
                !m.meeting.isOver(at: now) && m.event.invite?.uid.map { newest[$0] == m.event.date } ?? true
            }.map {
                UpcomingInterview(opportunityID: o.id, company: o.displayCompany, title: o.displayTitle,
                                  round: o.interviewRound(of: $0.event), meeting: $0.meeting,
                                  isTentative: $0.event.isTentativeMeeting)
            }
        }
        .filter { seen.insert($0.id).inserted }
        .sorted { $0.meeting.start < $1.meeting.start }
    }
}

extension Calendar {
    /// How many midnights lie between two moments.
    func calendarDays(from a: Date, to b: Date) -> Int {
        dateComponents([.day], from: startOfDay(for: a), to: startOfDay(for: b)).day ?? 0
    }
}
