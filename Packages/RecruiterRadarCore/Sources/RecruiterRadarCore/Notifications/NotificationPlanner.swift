import Foundation

public struct PlannedNotification: Equatable, Hashable, Sendable, Identifiable {
    public enum Kind: String, Sendable { case followUp, interviewTomorrow, actionRequired }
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
    /// A request is notified when it arrives, then once a day until it's done, for this many days
    /// (longer while its deadline is still ahead).
    public static let actionReminderDays = 7

    public static func plan(opportunities: [Opportunity], followUp: [String: FollowUpStatus],
                            interviews: [UpcomingInterview], actions: [PendingAction] = [], alreadySent: Set<String>,
                            now: Date, calendar: Calendar = .current) -> [PlannedNotification] {
        var out: [PlannedNotification] = actionNotifications(actions, alreadySent: alreadySent, now: now, calendar: calendar)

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
                title: "\(i.isTentative ? "Tentative interview" : "Interview") tomorrow at \(time)",
                body: "\(i.company) — \(i.title)" + (i.round.map { " · round \($0)" } ?? "") + i.meeting.platformSuffix,
                deliverAt: now < evening ? evening : outsideQuietHours(now, calendar: calendar)))
        }
        return out
    }

    private static let actionIDStart = "action|"
    /// Every notification about one email's request starts with this.
    static func actionPrefix(_ eventKey: String) -> String { "\(actionIDStart)\(eventKey)|" }

    /// Those of `ids` that are about a request no longer open.
    public static func staleActionIDs(_ ids: [String], open: [PendingAction]) -> [String] {
        let prefixes = open.map { actionPrefix($0.eventKey) }
        return ids.filter { id in id.hasPrefix(actionIDStart) && !prefixes.contains { id.hasPrefix($0) } }
    }

    private static func actionNotifications(_ actions: [PendingAction], alreadySent: Set<String>,
                                            now: Date, calendar: Calendar) -> [PlannedNotification] {
        actions.compactMap { a in
            let age = calendar.calendarDays(from: a.receivedAt, to: now)
            guard age <= actionReminderDays || a.request.hasDeadline(after: now) else { return nil }
            let deliverAt = outsideQuietHours(now, calendar: calendar)
            // One per day of delivery, so a notice held overnight isn't followed by a second one that morning.
            let day = calendar.dateComponents([.year, .month, .day], from: deliverAt ?? now)
            let prefix = actionPrefix(a.eventKey)
            let id = prefix + "\(day.year!)-\(day.month!)-\(day.day!)"
            guard !alreadySent.contains(id) else { return nil }
            let isReminder = alreadySent.contains { $0.hasPrefix(prefix) }
            let due = a.request.deadline.map { " Due \($0.formatted(date: .abbreviated, time: .shortened))." } ?? ""
            return PlannedNotification(
                id: id, kind: .actionRequired, opportunityID: a.opportunityID,
                title: "\(isReminder ? "Still to do" : a.request.kind.title): \(a.company)",
                body: (a.request.detail ?? a.title) + (a.requester.map { " — \($0)" } ?? "") + "." + due,
                deliverAt: deliverAt)
        }
    }

    /// nil (= now) during the day; otherwise the next 09:00.
    static func outsideQuietHours(_ now: Date, calendar: Calendar) -> Date? {
        let hour = calendar.component(.hour, from: now)
        if hour >= quietEndHour && hour < quietStartHour { return nil }
        let base = hour >= quietStartHour ? calendar.date(byAdding: .day, value: 1, to: now)! : now
        return calendar.date(bySettingHour: morningHour, minute: 0, second: 0, of: base)
    }
}
