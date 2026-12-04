import Foundation
import Testing
@testable import RecruiterRadarCore

private func date(_ s: String) -> Date { ISO8601DateFormatter().date(from: s)! }
private let toronto = TimeZone(identifier: "America/Toronto")!

/// The shape Outlook sends: a Windows zone name defined by rules in the file, and folded lines.
private func outlook(start: String = "20261211T120000", end: String = "20261211T130000", method: String = "REQUEST",
                     uid: String = "event-1", zone: String = "Eastern Standard Time") -> String {
    [
        "BEGIN:VCALENDAR", "METHOD:\(method)", "PRODID:Microsoft Exchange Server 2010",
        "BEGIN:VTIMEZONE", "TZID:Eastern Standard Time",
        "BEGIN:STANDARD", "DTSTART:16010101T020000", "TZOFFSETFROM:-0400", "TZOFFSETTO:-0500",
        "RRULE:FREQ=YEARLY;INTERVAL=1;BYDAY=1SU;BYMONTH=11", "END:STANDARD",
        "BEGIN:DAYLIGHT", "DTSTART:16010101T020000", "TZOFFSETFROM:-0500", "TZOFFSETTO:-0400",
        "RRULE:FREQ=YEARLY;INTERVAL=1;BYDAY=2SU;BYMONTH=3", "END:DAYLIGHT", "END:VTIMEZONE",
        "BEGIN:VEVENT", #"ORGANIZER;CN="Recruiter, Casey":mailto:casey@acme.example"#,
        "UID:\(uid)", "SUMMARY;LANGUAGE=en-US:Technical interview\\, round 1",
        "DTSTART;TZID=\(zone):\(start)", "DTEND;TZID=\(zone):\(end)",
        "DESCRIPTION:Agenda https://acme.example/agenda\\nJoin: https://teams.microsoft.com/meet/123",
        " 456?p=abc", "LOCATION:Microsoft Teams Meeting",
        "BEGIN:VALARM", "DESCRIPTION:REMINDER", "TRIGGER:-PT15M", "END:VALARM",
        "END:VEVENT", "END:VCALENDAR",
    ].joined(separator: "\r\n")
}

private func email(_ id: String, thread: String = "t", at: String, ics: String? = nil) -> EmailMessage {
    EmailMessage(id: id, threadId: thread, account: "me@gmail.com", from: EmailAddress(name: "Casey", email: "casey@acme.example"),
                 subject: "Interview", date: date(at), labelIds: ["INBOX"], bodyText: "See the invite.",
                 hasCalendarInvite: ics != nil, calendarText: ics)
}

private func item(_ m: EmailMessage, _ event: EventType = .interviewScheduled, company: String = "Acme") -> OpportunityBuilder.Item {
    .init(message: m, extraction: Extraction(isJobRelated: true, company: company, jobTitle: "iOS Engineer", eventType: event, interviewRound: 1))
}

private func upcoming(_ items: [OpportunityBuilder.Item]) -> [UpcomingInterview] {
    FollowUpRules.upcomingInterviews(OpportunityBuilder.build(items), now: date("2026-12-01T00:00:00Z"))
}

@Suite("Calendar invites")
struct CalendarInviteTests {
    @Test func readsAnOutlookInviteWithAWindowsTimeZone() throws {
        let i = try #require(CalendarInvite(ics: outlook()))
        #expect(i.start == date("2026-12-11T17:00:00Z"))
        #expect(i.end == date("2026-12-11T18:00:00Z"))
        #expect(i.title == "Technical interview, round 1")
        #expect(i.uid == "event-1")
        #expect(i.platform == "Teams")
        #expect(i.joinURL == "https://teams.microsoft.com/meet/123456?p=abc")
        #expect(!i.isCancelled)
    }

    @Test(arguments: [("20260715T120000", "2026-07-15T16:00:00Z"), ("20260308T010000", "2026-03-08T06:00:00Z"),
                      ("20260308T030000", "2026-03-08T07:00:00Z"), ("20261101T030000", "2026-11-01T08:00:00Z")])
    func followsDaylightSaving(local: String, expected: String) {
        #expect(CalendarInvite(ics: outlook(start: local, end: local))?.start == date(expected))
    }

    @Test func readsGoogleUTCAndNamedZones() throws {
        func ics(_ lines: String) -> String { "BEGIN:VCALENDAR\nBEGIN:VEVENT\n\(lines)\nEND:VEVENT\nEND:VCALENDAR" }
        let named = try #require(CalendarInvite(ics: ics("DTSTART;TZID=America/Toronto:20261127T160000\nDURATION:PT30M\nX-GOOGLE-CONFERENCE:https://meet.google.com/abc-defg-hij")))
        #expect(named.start == date("2026-11-27T21:00:00Z"))
        #expect(named.end == date("2026-11-27T21:30:00Z"))
        #expect(named.platform == "Google Meet")
        #expect(CalendarInvite(ics: ics("DTSTART:20261201T190000Z"))?.start == date("2026-12-01T19:00:00Z"))
        #expect(CalendarInvite(ics: ics("DTSTART:20261201T140000"), timeZone: toronto)?.start == date("2026-12-01T19:00:00Z"))
    }

    @Test func offersNoTimeItCannotTrust() {
        #expect(CalendarInvite(ics: outlook(zone: "Nowhere Time")) == nil)
        #expect(CalendarInvite(ics: outlook(method: "REPLY")) == nil)
        #expect(CalendarInvite(ics: "BEGIN:VCALENDAR\nBEGIN:VEVENT\nDTSTART;VALUE=DATE:20261211\nEND:VEVENT\nEND:VCALENDAR") == nil)
        #expect(CalendarInvite(ics: "") == nil)
    }

    @Test func aLinkToAnythingButAMeetingIsNotOfferedAsJoin() {
        let ics = "BEGIN:VCALENDAR\nBEGIN:VEVENT\nDTSTART:20261201T190000Z\nLOCATION:https://evil.example/meet.google.com\nEND:VEVENT\nEND:VCALENDAR"
        #expect(CalendarInvite(ics: ics)?.joinURL == nil)
    }

    // MARK: On the timeline

    @Test func anInviteGivesTheTimeTheEmailTextDidNot() {
        let found = upcoming([item(email("a", at: "2026-12-02T10:00:00Z", ics: outlook()))])
        #expect(found.map(\.meeting.start) == [date("2026-12-11T17:00:00Z")])
        #expect(found.map(\.isTentative) == [false])
    }

    @Test func anUpdateMovesItAndACancellationRemovesItEvenFromAnotherCard() {
        let original = item(email("a", at: "2026-12-02T10:00:00Z", ics: outlook()))
        let moved = outlook(start: "20261214T090000", end: "20261214T100000")
        for (thread, company) in [("t", "Acme"), ("other", "Elsewhere Corp")] {
            let update = item(email("b", thread: thread, at: "2026-12-03T10:00:00Z", ics: moved), company: company)
            #expect(upcoming([original, update]).map(\.meeting.start) == [date("2026-12-14T14:00:00Z")])
            let cancel = item(email("c", thread: thread, at: "2026-12-04T10:00:00Z", ics: outlook(method: "CANCEL")), .other, company: company)
            #expect(upcoming([original, cancel]).isEmpty)
        }
    }

    @Test func theirInviteReplacesTheTimeIAgreedTo() {
        let invitation = item(email("a", at: "2026-12-02T10:00:00Z"), .interviewInvitation)
        let mine = EmailMessage(id: "me", threadId: "t", account: "me@gmail.com", from: EmailAddress(email: "me@gmail.com"),
                                subject: "Re:", date: date("2026-12-02T11:00:00Z"), labelIds: ["SENT"])
        let yes = OpportunityBuilder.Item(message: mine, extraction: nil,
                                          replyCheck: ReplyCheck(outcome: .confirmed, meeting: Meeting(start: date("2026-12-11T17:00:00Z"))))
        let theirs = item(email("b", at: "2026-12-03T10:00:00Z", ics: outlook(start: "20261211T140000", end: "20261211T150000")))
        let found = upcoming([invitation, yes, theirs])
        #expect(found.map(\.meeting.start) == [date("2026-12-11T19:00:00Z")])
        #expect(found.map(\.isTentative) == [false])
    }

    // MARK: Downloading

    private func gmailMessage(_ id: String) -> String {
        let plain = GmailFixture.b64("See the invite.")
        return #"{"id":"\#(id)","threadId":"t","labelIds":["INBOX"],"internalDate":"1796205600000","payload":{"mimeType":"multipart/mixed","headers":[{"name":"From","value":"casey@acme.example"},{"name":"Subject","value":"Interview"}],"parts":[{"mimeType":"text/plain","body":{"data":"\#(plain)"}},{"mimeType":"text/calendar","filename":"invite.ics","body":{"size":900,"attachmentId":"att-1"}}]}}"#
    }

    private func gmail() -> MockHTTPClient {
        let http = MockHTTPClient()
        http.on("/messages/a", json: gmailMessage("a"))
        http.on("/attachments/att-1", json: #"{"size":900,"data":"\#(GmailFixture.b64(outlook()))"}"#)
        return http
    }

    @Test func anInviteGmailOnlyPointsToIsDownloaded() async throws {
        let m = try await gmail().gmailClients("me@gmail.com").fullMessage(id: "a")
        #expect(m.hasCalendarInvite)
        #expect(m.bodyText == "See the invite.")
        #expect(m.calendarText == outlook())
    }

    @Test func invitesSavedEmptyAreFetchedOnceWithoutAskingClaudeAgain() async throws {
        let store = try RadarStore.make(inMemory: true)
        let saved = email("a", at: "2026-12-02T10:00:00Z", ics: "")
        try await store.upsert([saved])
        try await store.recordPrefilter(saved, result: PrefilterResult(isCandidate: true, score: 5, reasons: []))
        try await store.recordExtraction(account: "me@gmail.com", id: "a",
                                         extraction: Extraction(isJobRelated: true, company: "Acme", eventType: .interviewScheduled), model: "m")
        try await store.markThreadBackfilled(account: "me@gmail.com", threadID: "t")
        let http = gmail()
        let extractor = StubExtractor { _ in .notJobRelated }
        let pipeline = ExtractionPipeline(store: store, makeClient: http.gmailClients, extractor: extractor, model: "m")

        _ = try await pipeline.run(account: "me@gmail.com")
        _ = try await pipeline.run(account: "me@gmail.com")

        #expect(http.requests(matching: "/attachments/att-1").count == 1)
        #expect(extractor.calls.isEmpty)
        let opps = OpportunityBuilder.build(try await store.opportunityItems())
        #expect(FollowUpRules.upcomingInterviews(opps, now: date("2026-12-04T00:00:00Z")).map(\.meeting.start) == [date("2026-12-11T17:00:00Z")])
    }

    @Test func claudeGetsTheInvitesTimeRatherThanTheRawFile() {
        let prompt = EmailPreparer.prompt(for: email("a", at: "2026-12-02T10:00:00Z", ics: outlook()), timeZone: toronto)
        #expect(prompt.contains("Starts: 2026-12-11T12:00:00-05:00"))
        #expect(!prompt.contains("ORGANIZER"))
    }
}
