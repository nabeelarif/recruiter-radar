import Foundation
import UserNotifications
import RecruiterRadarCore

/// Delivers what `NotificationPlanner` decides; remembers what was sent so nothing repeats.
@MainActor
final class NotificationService: NSObject, UNUserNotificationCenterDelegate {
    private let center = UNUserNotificationCenter.current()
    private let defaults: UserDefaults
    private let sentKey = "rr.notifications.sent.v1"

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        super.init()
        center.delegate = self   // set at launch, before anything can be delivered
    }

    /// macOS stays silent about notifications from the frontmost app unless asked to show them.
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                            withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner, .list, .sound])
    }

    private var sent: Set<String> {
        get { Set(defaults.stringArray(forKey: sentKey) ?? []) }
        set { defaults.set(Array(newValue.suffix(2_000)), forKey: sentKey) }
    }

    /// Returns whether notifications are allowed (asks the first time).
    func requestAuthorization() async -> Bool {
        let settings = await center.notificationSettings()
        switch settings.authorizationStatus {
        case .authorized, .provisional: return true
        case .denied: return false
        default: return (try? await center.requestAuthorization(options: [.alert, .sound, .badge])) ?? false
        }
    }

    func deliver(opportunities: [Opportunity], followUp: [String: FollowUpStatus], interviews: [UpcomingInterview],
                 actions: [PendingAction]) async {
        guard await center.notificationSettings().authorizationStatus == .authorized else { return }
        await withdraw(allBut: actions)
        let plan = NotificationPlanner.plan(opportunities: opportunities, followUp: followUp, interviews: interviews,
                                            actions: actions, alreadySent: sent, now: .now)
        var sentNow = sent
        for n in plan {
            let content = UNMutableNotificationContent()
            content.title = n.title
            content.body = n.body
            content.sound = .default
            content.threadIdentifier = n.kind.rawValue
            content.userInfo = ["opportunityID": n.opportunityID]
            var trigger: UNNotificationTrigger?
            if let at = n.deliverAt, at > .now {
                let comps = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute], from: at)
                trigger = UNCalendarNotificationTrigger(dateMatching: comps, repeats: false)
            }
            do {
                try await center.add(UNNotificationRequest(identifier: n.id, content: content, trigger: trigger))
                sentNow.insert(n.id)
            } catch {
                // Not fatal; it'll be planned again next time.
            }
        }
        sent = sentNow
    }

    /// Removes notices about requests that are no longer open, including ones still waiting for morning.
    private func withdraw(allBut actions: [PendingAction]) async {
        let waiting = NotificationPlanner.staleActionIDs(await center.pendingNotificationRequests().map(\.identifier), open: actions)
        let shown = NotificationPlanner.staleActionIDs(await center.deliveredNotifications().map(\.request.identifier), open: actions)
        center.removePendingNotificationRequests(withIdentifiers: waiting)
        center.removeDeliveredNotifications(withIdentifiers: shown)
        sent.subtract(waiting)   // never seen, so it can be sent again if the request comes back
    }

    func clearAll() {
        center.removeAllPendingNotificationRequests()
        center.removeAllDeliveredNotifications()
        defaults.removeObject(forKey: sentKey)
    }
}
