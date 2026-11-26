import Foundation
import Testing
@testable import RecruiterRadarCore

@Suite("Notification planning")
struct NotificationPlannerTests {
    var cal: Calendar { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "America/Toronto")!; return c }
    func at(_ s: String) -> Date { ISO8601DateFormatter().date(from: s)! }

    func opp(_ id: String, at date: Date) -> Opportunity {
        let m = EmailMessage(id: id, threadId: "t\(id)", account: "me@gmail.com", from: EmailAddress(name: "Priya Shah", email: "p@x.com"),
                             subject: "Role", date: date)
        let e = Extraction(isJobRelated: true, recruiterName: "Priya Shah", recruiterEmail: "p@x.com", company: "RBC",
                           jobTitle: "Senior iOS Developer", eventType: .initialOutreach)
        return OpportunityBuilder.build([.init(message: m, extraction: e)])[0]
    }

    @Test func followUpIsSentOnceAndRespectsQuietHours() {
        let o = opp("a", at: at("2026-11-02T15:00:00Z"))
        let status = [o.id: FollowUpStatus.needsFollowUp(since: at("2026-11-02T15:00:00Z"), due: at("2026-11-09T15:00:00Z"), reason: "You replied and haven't heard back")]

        // 2pm Toronto: deliver now
        let day = NotificationPlanner.plan(opportunities: [o], followUp: status, interviews: [], alreadySent: [], now: at("2026-11-10T19:00:00Z"), calendar: cal)
        #expect(day.count == 1)
        #expect(day[0].deliverAt == nil)
        #expect(day[0].title == "Follow up with Priya Shah: RBC")
        #expect(day[0].body.contains("Senior iOS Developer"))

        // 11pm Toronto: wait until 9am tomorrow
        let night = NotificationPlanner.plan(opportunities: [o], followUp: status, interviews: [], alreadySent: [], now: at("2026-11-11T04:00:00Z"), calendar: cal)
        #expect(night[0].deliverAt == at("2026-11-11T14:00:00Z"))

        // Already sent → nothing
        #expect(NotificationPlanner.plan(opportunities: [o], followUp: status, interviews: [], alreadySent: [day[0].id], now: at("2026-11-10T19:00:00Z"), calendar: cal).isEmpty)
    }

    @Test func noFollowUpNoNotification() {
        let o = opp("a", at: at("2026-11-02T15:00:00Z"))
        #expect(NotificationPlanner.plan(opportunities: [o], followUp: [o.id: .none], interviews: [], alreadySent: [], now: .now, calendar: cal).isEmpty)
        #expect(NotificationPlanner.plan(opportunities: [o], followUp: [o.id: .goneQuiet(since: .now)], interviews: [], alreadySent: [], now: .now, calendar: cal).isEmpty)
    }

    @Test func interviewTomorrowRemindsAtSixTheEveningBefore() {
        let i = UpcomingInterview(opportunityID: "o1", company: "Maple Reads", title: "iOS Developer", round: 2,
                                  meeting: Meeting(start: at("2026-11-25T20:00:00Z"), platform: "Zoom"))   // Wed 3pm Toronto
        // Tuesday 10am Toronto → scheduled for Tuesday 6pm
        let morning = NotificationPlanner.plan(opportunities: [], followUp: [:], interviews: [i], alreadySent: [], now: at("2026-11-24T15:00:00Z"), calendar: cal)
        #expect(morning.count == 1)
        #expect(morning[0].kind == .interviewTomorrow)
        #expect(morning[0].deliverAt == at("2026-11-24T23:00:00Z"))
        #expect(morning[0].title.hasPrefix("Interview tomorrow at"))
        #expect(morning[0].body == "Maple Reads — iOS Developer · round 2 · Zoom")
        // Tuesday 7pm → now
        let evening = NotificationPlanner.plan(opportunities: [], followUp: [:], interviews: [i], alreadySent: [], now: at("2026-11-25T00:00:00Z"), calendar: cal)
        #expect(evening[0].deliverAt == nil)
        // Monday → not tomorrow yet
        #expect(NotificationPlanner.plan(opportunities: [], followUp: [:], interviews: [i], alreadySent: [], now: at("2026-11-23T15:00:00Z"), calendar: cal).isEmpty)
    }
}
