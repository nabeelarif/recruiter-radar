import Foundation
import Testing
@testable import RecruiterRadarCore

@Suite("Search & filters")
struct QueryTests {
    let now = ISO8601DateFormatter().date(from: "2026-11-26T12:00:00Z")!

    func item(_ id: String, company: String, title: String, recruiter: String, email: String, agency: String,
              account: String = "a@gmail.com", daysAgo: Double, event: EventType = .initialOutreach) -> OpportunityBuilder.Item {
        let m = EmailMessage(id: id, threadId: "t\(id)", account: account, from: EmailAddress(name: recruiter, email: email),
                             subject: "\(title) opportunity", date: now.addingTimeInterval(-daysAgo * 86_400))
        return .init(message: m, extraction: Extraction(isJobRelated: true, recruiterName: recruiter, recruiterEmail: email, agency: agency,
                                                        company: company, jobTitle: title, location: "Toronto", eventType: event))
    }

    var opps: [Opportunity] {
        var d = OpportunityDecisions()
        d.notes[MessageRecord.key(account: "b@gmail.com", id: "2")] = "great rate, call Friday"
        return OpportunityBuilder.build([
            item("1", company: "RBC", title: "Senior iOS Developer", recruiter: "Priya Shah", email: "priya@techstaff.example", agency: "TechStaff", daysAgo: 2),
            item("2", company: "Shopify", title: "Staff Mobile Engineer", recruiter: "Kevin Brooks", email: "kevin@ig.example", agency: "Insight Global",
                 account: "b@gmail.com", daysAgo: 20, event: .interviewScheduled),
            item("3", company: "Acme Bank", title: "iOS Lead", recruiter: "Priya Shah", email: "priya@techstaff.example", agency: "TechStaff", daysAgo: 60),
        ], decisions: d)
    }

    func ids(_ q: OpportunityQuery) -> Set<String> {
        Set(q.apply(opps, now: now).map { $0.events[0].message.id })
    }

    @Test func emptyQueryReturnsEverything() {
        #expect(ids(OpportunityQuery()) == ["1", "2", "3"])
        #expect(!OpportunityQuery().isFiltering)
    }

    @Test func textSearchMatchesAllTermsAcrossFields() {
        var q = OpportunityQuery()
        q.text = "ios"
        #expect(ids(q) == ["1", "3"])
        q.text = "techstaff lead"          // agency + title
        #expect(ids(q) == ["3"])
        q.text = "friday"                  // notes
        #expect(ids(q) == ["2"])
        q.text = "KEVIN"
        #expect(ids(q) == ["2"])
    }

    @Test func filtersCombine() {
        var q = OpportunityQuery()
        q.account = "b@gmail.com"
        #expect(ids(q) == ["2"])
        q = OpportunityQuery(); q.stage = .interview1
        #expect(ids(q) == ["2"])
        q = OpportunityQuery(); q.recruiter = "priya@techstaff.example"
        #expect(ids(q) == ["1", "3"])
        q.dateRange = .month
        #expect(ids(q) == ["1"])
        #expect(q.isFiltering)
    }

    @Test func recruiterListIsDistinctAndSorted() {
        #expect(OpportunityQuery.recruiters(in: opps).map(\.displayName) == ["Kevin Brooks", "Priya Shah"])
    }

    @Test func stageCounts() {
        let c = DashboardStats.counts(opps) { $0.stage }
        #expect(c.first { $0.stage == .outreach }?.count == 2)
        #expect(c.first { $0.stage == .interview1 }?.count == 1)
        #expect(c.count == Stage.allCases.count)
    }
}
