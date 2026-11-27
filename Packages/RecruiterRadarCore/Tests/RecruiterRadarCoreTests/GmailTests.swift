import Foundation
import Testing
@testable import RecruiterRadarCore

@Suite("GmailQueryBuilder")
struct GmailQueryBuilderTests {
    @Test func inboxOnlyWhenNotCheckingAllMail() {
        let after = Date(timeIntervalSince1970: 1_780_000_000)
        let q = GmailQueryBuilder.query(for: GmailAccountConfig(email: "a@gmail.com", checkAllMail: false), after: after)
        #expect(q == "after:1780000000 in:inbox")
    }

    @Test func labelsAndExtraQueryAreOred() {
        let a = GmailAccountConfig(email: "a@gmail.com", labels: ["INBOX", "Job Search", "Recruiters"], extraQuery: "from:linkedin.com")
        #expect(GmailQueryBuilder.scopeClause(for: a) == #"(in:inbox OR label:"Job Search" OR label:Recruiters OR (from:linkedin.com))"#)
    }

    @Test func lookbackIsCalendarMonths() {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "UTC")!
        let now = ISO8601DateFormatter().date(from: "2026-11-25T12:00:00Z")!
        let start = GmailQueryBuilder.lookbackStart(months: 4, now: now, calendar: cal)
        #expect(ISO8601DateFormatter().string(from: start) == "2026-07-25T12:00:00Z")
    }

    @Test func mapsLabelNamesToIDs() {
        let a = GmailAccountConfig(email: "a@gmail.com", labels: ["INBOX", "job search", "Missing"])
        let ids = GmailQueryBuilder.labelIDs(for: a, available: [
            GmailLabel(id: "INBOX", name: "INBOX", type: "system"),
            GmailLabel(id: "Label_12", name: "Job Search", type: "user"),
        ])
        #expect(ids == ["INBOX", "Label_12"])
    }
}

@Suite("Email parsing")
struct EmailParsingTests {
    @Test func parsesAddresses() {
        #expect(EmailAddress(parsing: #""Jane Doe" <Jane@Agency.com>"#) == EmailAddress(name: "Jane Doe", email: "jane@agency.com"))
        #expect(EmailAddress(parsing: "bob@x.io").name == nil)
        #expect(EmailAddress(parsing: "bob@x.io").domain == "x.io")
        let list = EmailAddress.list(#""Doe, Jane" <jane@a.com>, bob@b.com"#)
        #expect(list.map(\.email) == ["jane@a.com", "bob@b.com"])
        #expect(list.first?.name == "Doe, Jane")
    }

    @Test func prefersPlainTextBody() {
        let m = GmailFixture.message(GmailFixture.messageJSON(
            id: "m1", from: "Priya Shah <priya@techstaff.example>", subject: "iOS Lead – Toronto (Remote)",
            plain: "Hi Jane,\nI have a Senior iOS role.", html: "<p>ignored</p>"))
        let e = EmailMessage(gmail: m, account: "Me@Gmail.com")
        #expect(e.account == "me@gmail.com")
        #expect(e.from.email == "priya@techstaff.example")
        #expect(e.from.name == "Priya Shah")
        #expect(e.subject == "iOS Lead – Toronto (Remote)")
        #expect(e.bodyText == "Hi Jane,\nI have a Senior iOS role.")
        #expect(e.date == Date(timeIntervalSince1970: 1_790_000_000))
        #expect(!e.hasCalendarInvite)
    }

    @Test func fallsBackToStrippedHTML() {
        let html = "<html><head><style>p{color:red}</style></head><body><p>Hello&nbsp;Jane,</p><p>Rate: $95&#47;hr &amp; remote</p><script>x()</script></body></html>"
        let e = EmailMessage(gmail: GmailFixture.message(GmailFixture.messageJSON(id: "m2", from: "a@b.com", subject: "s", html: html)), account: "me@gmail.com")
        #expect(e.bodyText == "Hello Jane,\nRate: $95/hr & remote")
    }

    @Test func detectsCalendarInvite() {
        let ics = "BEGIN:VCALENDAR\nMETHOD:REQUEST\nBEGIN:VEVENT\nSUMMARY:Interview\nDTSTART:20261201T150000Z\nEND:VEVENT\nEND:VCALENDAR"
        let e = EmailMessage(gmail: GmailFixture.message(GmailFixture.messageJSON(
            id: "m3", from: "Google Calendar <calendar-notification@google.com>", subject: "Invitation: Interview @ Tue Dec 1",
            plain: "You have been invited", calendar: ics)), account: "me@gmail.com")
        #expect(e.hasCalendarInvite)
        #expect(e.calendarText?.contains("DTSTART:20261201T150000Z") == true)
    }

    @Test func metadataOnlyMessageHasNoBodyAndFlagsBulk() {
        let json = """
        {"id":"m4","threadId":"t4","labelIds":["INBOX","CATEGORY_PROMOTIONS"],"snippet":"50% off &amp; more","internalDate":"1790000000000",
         "payload":{"mimeType":"multipart/alternative","headers":[{"name":"From","value":"deals@shop.com"},{"name":"Subject","value":"Sale"},{"name":"List-Unsubscribe","value":"<mailto:u@shop.com>"}]}}
        """
        let e = EmailMessage(gmail: GmailFixture.message(json), account: "me@gmail.com")
        #expect(e.bodyText == nil)
        #expect(e.isBulk)
        #expect(e.snippet == "50% off & more")
        #expect(!e.hasFullBody)
    }

    @Test func sentMessageIsFromMe() {
        let e = EmailMessage(gmail: GmailFixture.message(GmailFixture.messageJSON(
            id: "m5", from: "Jane <me@gmail.com>", subject: "Re: role", labels: ["SENT"], plain: "Thanks!")), account: "me@gmail.com")
        #expect(e.isFromMe)
    }

    @Test func gmailLinkUsesAccountAndMessageID() {
        let e = EmailMessage(id: "18c2", threadId: "18c1", account: "me@gmail.com", from: EmailAddress(email: "a@b.com"), subject: "", date: .now)
        #expect(e.gmailURL.absoluteString == "https://mail.google.com/mail/?authuser=me@gmail.com#all/18c2")
    }
}

@Suite("GmailClient")
struct GmailClientTests {
    @Test func paginatesMessageList() async throws {
        let http = MockHTTPClient()
        http.on("/messages") { req in
            let token = req.query("pageToken").first
            let json = token == nil
                ? #"{"messages":[{"id":"1","threadId":"t1"},{"id":"2","threadId":"t2"}],"nextPageToken":"p2"}"#
                : #"{"messages":[{"id":"3","threadId":"t3"}]}"#
            return (200, Data(json.utf8), [:])
        }
        let client = GmailClient(account: "a@gmail.com", http: http, tokens: StaticTokenSource("tok"), retry: noSleepRetry)
        let refs = try await client.allMessageRefs(query: "in:inbox")
        #expect(refs.map(\.id) == ["1", "2", "3"])
        #expect(http.requests.first?.query("q") == ["in:inbox"])
        #expect(http.requests.first?.value(forHTTPHeaderField: "Authorization") == "Bearer tok")
    }

    @Test func metadataRequestAsksForHeaders() async throws {
        let http = MockHTTPClient()
        http.on("/messages/abc", json: GmailFixture.messageJSON(id: "abc", from: "a@b.com", subject: "s"))
        let client = GmailClient(account: "a@gmail.com", http: http, tokens: StaticTokenSource("tok"), retry: noSleepRetry)
        _ = try await client.message(id: "abc")
        let req = try #require(http.requests.first)
        #expect(req.query("format") == ["metadata"])
        #expect(req.query("metadataHeaders").contains("Subject"))
        #expect(req.query("metadataHeaders").contains("List-Unsubscribe"))
    }

    @Test func retriesOnceAfter401WithFreshToken() async throws {
        final class Tokens: AccessTokenSource, @unchecked Sendable {
            let lock = NSLock(); var n = 0; var invalidated = 0
            func accessToken(for account: String) async throws -> String { lock.withLock { n += 1; return "t\(n)" } }
            func invalidate(account: String) async { lock.withLock { invalidated += 1 } }
        }
        let tokens = Tokens()
        let http = MockHTTPClient()
        http.on("/profile") { req in
            req.value(forHTTPHeaderField: "Authorization") == "Bearer t1"
                ? (401, Data("{}".utf8), [:])
                : (200, Data(#"{"emailAddress":"a@gmail.com","historyId":"5"}"#.utf8), [:])
        }
        let client = GmailClient(account: "a@gmail.com", http: http, tokens: tokens, retry: noSleepRetry)
        #expect(try await client.profile().historyId == "5")
        #expect(tokens.invalidated == 1)
    }

    @Test func historyCollectsAddedMessagesAcrossPages() async throws {
        let http = MockHTTPClient()
        http.on("/history") { req in
            let json = req.query("pageToken").isEmpty
                ? #"{"history":[{"id":"101","messagesAdded":[{"message":{"id":"n1","threadId":"t1"}}]},{"id":"102"}],"nextPageToken":"x","historyId":"105"}"#
                : #"{"history":[{"id":"103","messagesAdded":[{"message":{"id":"n2","threadId":"t2"}},{"message":{"id":"n1","threadId":"t1"}}]}],"historyId":"110"}"#
            return (200, Data(json.utf8), [:])
        }
        let client = GmailClient(account: "a@gmail.com", http: http, tokens: StaticTokenSource("t"), retry: noSleepRetry)
        let r = try await client.changes(since: "100")
        #expect(r.added.map(\.id) == ["n1", "n2"])
        #expect(r.latestHistoryId == "110")
        #expect(http.requests.first?.query("historyTypes") == ["messageAdded", "labelAdded", "labelRemoved"])
    }

    @Test func expiredHistoryIsReported() async {
        let http = MockHTTPClient()
        http.on("/history", status: 404, json: #"{"error":{"code":404,"status":"NOT_FOUND"}}"#)
        let client = GmailClient(account: "a@gmail.com", http: http, tokens: StaticTokenSource("t"), retry: noSleepRetry)
        await #expect(throws: GmailError.historyExpired) { try await client.changes(since: "1") }
    }
}
