import Foundation

public struct PlannedNotification: Equatable, Hashable, Sendable, Identifiable {
    public enum Kind: String, Sendable { case followUp, interviewTomorrow }
    /// Stable identifier — the same reminder is never sent twice.
    public let id: String
    public let kind: Kind
    public let opportunityID: String
    public let title: String
    public let body: String
    /// nil = deliver now.
    public let deliverAt: Date?
}

/// Decides which macOS notifications to send. Pure, so it's easy to test; the app does the delivering.
public enum NotificationPlanner {
    /// Quiet hours: nothing is delivered between 21:00 and 08:00; it waits until 09:00.
    public static let quietStartHour = 21
    public static let quietEndHour = 8
    public static let morningHour = 9
    /// "Interview tomorrow" reminders go out at 18:00 the evening before (or right away if that's passed).
    public static let eveningHour = 18

    public static func plan(opportunities: [Opportunity], followUp: [String: FollowUpStatus],
                            interviews: [UpcomingInterview], alreadySent: Set<String>,
                            now: Date, calendar: Calendar = .current) -> [PlannedNotification] {
        var out: [PlannedNotification] = []

        for o in opportunities {
            guard case .needsFollowUp(let since, _, let reason) = followUp[o.id] ?? .none else { continue }
            let id = "followup|\(o.id)|\(Int(since.timeIntervalSince1970))"
            guard !alreadySent.contains(id) else { continue }
            let who = o.recruiters.first?.name.map { " with \($0)" } ?? ""
            out.append(PlannedNotification(
                id: id, kind: .followUp, opportunityID: o.id,
                title: "Follow up\(who): \(o.displayCompany)",
                body: "\(o.displayTitle) — \(reason.lowercased()) since \(since.formatted(date: .abbreviated, time: .omitted)).",
                deliverAt: outsideQuietHours(now, calendar: calendar)))
        }

        let tomorrow = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: now))!
        let dayAfter = calendar.date(byAdding: .day, value: 1, to: tomorrow)!
        for i in interviews where i.meeting.start >= tomorrow && i.meeting.start < dayAfter {
            let id = "interview|\(i.opportunityID)|\(Int(i.meeting.start.timeIntervalSince1970))"
            guard !alreadySent.contains(id) else { continue }
            let evening = calendar.date(bySettingHour: eveningHour, minute: 0, second: 0, of: now)!
            let time = i.meeting.start.formatted(date: .omitted, time: .shortened)
            out.append(PlannedNotification(
                id: id, kind: .interviewTomorrow, opportunityID: i.opportunityID,
                title: "Interview tomorrow at \(time)",
                body: "\(i.company) — \(i.title)" + (i.round.map { " · round \($0)" } ?? "") + (i.meeting.platform.map { " · \($0)" } ?? ""),
                deliverAt: now < evening ? evening : outsideQuietHours(now, calendar: calendar)))
        }
        return out
    }

    /// nil (= now) during the day; otherwise the next 09:00.
    static func outsideQuietHours(_ now: Date, calendar: Calendar) -> Date? {
        let hour = calendar.component(.hour, from: now)
        if hour >= quietEndHour && hour < quietStartHour { return nil }
        let base = hour >= quietStartHour ? calendar.date(byAdding: .day, value: 1, to: now)! : now
        return calendar.date(bySettingHour: morningHour, minute: 0, second: 0, of: base)
    }
}
