import Foundation
import SwiftData
import Testing
@testable import RecruiterRadarCore

private let base = ISO8601DateFormatter().date(from: "2026-11-02T15:00:00Z")!   // a Monday, 10:00 in Toronto
private func day(_ n: Double, hour: Double = 0) -> Date { base.addingTimeInterval(n * 86_400 + hour * 3_600) }

private var toronto: Calendar {
    var c = Calendar(identifier: .gregorian)
    c.timeZone = TimeZone(identifier: "America/Toronto")!
    return c
}

private let booking = ActionRequest(kind: .schedule, detail: "Pick a time for a 30 minute call", link: "https://calendly.com/example/30min")

private func email(_ id: String, thread: String = "t", at date: Date, event: EventType, action: ActionRequest? = nil) -> OpportunityBuilder.Item {
    let m = EmailMessage(id: id, threadId: thread, account: "me@gmail.com", from: EmailAddress(name: "Casey Recruiter", email: "casey@acme.example"),
                         subject: "Next step", date: date, labelIds: ["Label_1"])
    return .init(message: m, extraction: Extraction(isJobRelated: true, company: "Acme", jobTitle: "iOS Engineer",
                                                    eventType: event, action: action))
}

private func reply(_ id: String, thread: String = "t", at date: Date) -> OpportunityBuilder.Item {
    let m = EmailMessage(id: id, threadId: thread, account: "me@gmail.com", from: EmailAddress(email: "me@gmail.com"),
                         subject: "Re:", date: date, labelIds: ["SENT"])
    return .init(message: m, extraction: nil)
}

private func pending(_ items: [OpportunityBuilder.Item], now: Date, handled: Set<String> = []) -> PendingAction? {
    ActionRules.pending(OpportunityBuilder.build(items)[0], handled: handled, now: now)
}

// MARK: - Checking all mail

@Suite("Checking all mail")
struct AllMailTests {
    let now = Date(timeIntervalSince1970: 1_795_000_000)
    let account = GmailAccountConfig(email: "me@gmail.com")

    @Test func isTheDefaultAndSkipsSpamBinDraftsAndSent() {
        #expect(account.checkAllMail)
        #expect(GmailQueryBuilder.scopeClause(for: account) == "-in:spam -in:trash -in:draft -in:sent")
        #expect(GmailQueryBuilder.scopeClause(for: account, narrowToJobMail: true).contains(GmailQueryBuilder.jobKeywordClause))
    }

    @Test func savedAccountsMoveOverUnlessTheirScopeWasCustomised() throws {
        func decode(_ json: String) throws -> GmailAccountConfig {
            try JSONDecoder().decode(GmailAccountConfig.self, from: Data(json.utf8))
        }
        #expect(try decode(#"{"email":"a@x.com","labels":["INBOX"],"isEnabled":true}"#).checkAllMail)
        #expect(try !decode(#"{"email":"a@x.com","labels":["INBOX","Jobs"]}"#).checkAllMail)
        #expect(try !decode(#"{"email":"a@x.com","labels":["INBOX"],"extraQuery":"from:linkedin.com"}"#).checkAllMail)
        // Once saved, the choice sticks either way.
        #expect(try !decode(#"{"email":"a@x.com","labels":["INBOX"],"checkAllMail":false}"#).checkAllMail)
        let saved = try JSONEncoder().encode(GmailAccountConfig(email: "a@x.com", labels: ["Jobs"], checkAllMail: true))
        #expect(try JSONDecoder().decode(GmailAccountConfig.self, from: saved).checkAllMail)
    }

    @Test func incrementalSyncKeepsAFiledInvitationButNotUnrelatedMail() async throws {
        let http = MockHTTPClient()
        let store = try RadarStore.make(inMemory: true)
        let fingerprint = "4|" + GmailQueryBuilder.scopeClause(for: account, narrowToJobMail: true)
        try await store.save(SyncState(account: "me@gmail.com", historyID: "1", scopeFingerprint: fingerprint, lastSyncAt: now))
        let ids = ["invite", "shop", "inbox", "sent", "spam"]
        let added = ids.map { #"{"message":{"id":"\#($0)","threadId":"t-\#($0)"}}"# }.joined(separator: ",")
        http.on("/history", json: #"{"history":[{"id":"2","messagesAdded":[\#(added)]}],"historyId":"9"}"#)
        func serve(_ id: String, _ subject: String, _ snippet: String, _ labels: [String], from: String = "casey@acme.example") {
            http.on("/messages/\(id)", json: GmailFixture.messageJSON(id: id, threadId: "t-\(id)", from: from, subject: subject,
                                                                       labels: labels, snippet: snippet))
        }
        let invitation = "Thanks for your interest in our iOS position. We reviewed your application. Please pick a time to chat."
        serve("invite", "Next steps", invitation, ["Label_subscriptions", "UNREAD"])
        serve("shop", "Your order has shipped", "Delivery is on the way", ["Label_shopping"])
        serve("inbox", "Lunch?", "Are you free", ["INBOX"])
        serve("sent", "Re: your position", invitation, ["SENT"], from: "me@gmail.com")
        serve("spam", "Next steps", invitation, ["SPAM"])
        let now = self.now
        let engine = SyncEngine(store: store, makeClient: http.gmailClients, now: { now }, concurrency: 2)

        let result = try await engine.sync(account: account, lookbackMonths: 4, narrowToJobMail: true)

        #expect(result.mode == .incremental)
        #expect(Set(result.newMessages.map(\.id)) == ["invite", "inbox"])
        #expect(http.requests(matching: "/labels").isEmpty)
    }

    @Test func movingToAllMailRunsAFullSyncAcrossAllMail() async throws {
        let http = MockHTTPClient()
        let store = try RadarStore.make(inMemory: true)
        try await store.save(SyncState(account: "me@gmail.com", historyID: "1",
                                       scopeFingerprint: "4|in:inbox " + GmailQueryBuilder.jobKeywordClause))
        http.on("/profile", json: #"{"emailAddress":"me@gmail.com","historyId":"900"}"#)
        http.on("/messages", json: #"{"messages":[]}"#)
        let engine = SyncEngine(store: store, makeClient: http.gmailClients, concurrency: 2)
        let result = try await engine.sync(account: account, lookbackMonths: 4, narrowToJobMail: true)
        #expect(result.mode == .full)
        let q = try #require(http.requests(matching: "/messages").first?.query("q").first)
        #expect(q.contains("-in:spam -in:trash -in:draft -in:sent"))
        #expect(!q.contains("in:inbox"))
    }
}

// MARK: - Reading the request

@Suite("Action extraction")
struct ActionExtractionTests {
    let utc = TimeZone(identifier: "UTC")!

    func parse(_ action: Any, event: String = "interview_invitation") throws -> Extraction {
        try ExtractionParser.parse(["is_job_related": true, "event_type": event, "action_required": action], timeZone: utc)
    }

    @Test func readsARequestAndDefaultsTheInvitationToRoundOne() throws {
        let e = try parse(["kind": "schedule", "description": "Pick a time", "link": "https://calendly.com/example/30min",
                           "deadline": "2026-11-30"])
        #expect(e.eventType == .interviewInvitation)
        #expect(e.interviewRound == 1)
        #expect(Stage.from(e) == .interview1)
        #expect(e.action?.kind == .schedule)
        #expect(e.action?.url?.host() == "calendly.com")
        #expect(e.action?.deadline == ISO8601DateFormatter().date(from: "2026-11-30T23:59:00Z"))
        #expect(e.version == Extraction.currentVersion)
    }

    @Test func noneMeansNoRequest() throws {
        #expect(try parse(["kind": "none", "description": "", "link": "", "deadline": ""]).action == nil)
    }

    @Test(arguments: ["file:///etc/passwd", "javascript:alert(1)", "mailto:a@b.com", "calendly.com/x", ""])
    func onlyWebLinksAreKept(_ link: String) throws {
        let e = try parse(["kind": "reply", "description": "Answer", "link": link, "deadline": "soon"])
        #expect(e.action?.kind == .reply)
        #expect(e.action?.link == nil)
        #expect(e.action?.deadline == nil)
    }

    @Test func aLinkTheEmailDoesNotContainIsDropped() {
        let e = Extraction(isJobRelated: true, action: booking)
        let seen = ClaudeExtractor.droppingUnseenActionLink(e, prompt: "Body:\nBook here: https://calendly.com/example/30min")
        #expect(seen.action?.link == booking.link)
        let unseen = ClaudeExtractor.droppingUnseenActionLink(e, prompt: "Body:\nReply to book.")
        #expect(unseen.action?.link == nil)
        #expect(unseen.action?.kind == .schedule)
    }

    @Test func resultsSavedBeforeThisStillDecode() throws {
        let old = #"{"isJobRelated":true,"isUndisclosedClient":false,"workMode":"unknown","eventType":"other"}"#
        let e = try JSONDecoder().decode(Extraction.self, from: Data(old.utf8))
        #expect(e.action == nil)
        #expect(e.version == nil)
    }
}

// MARK: - Open requests

@Suite("Action rules")
struct ActionRulesTests {
    let invite = email("a", at: day(0), event: .interviewInvitation, action: booking)

    @Test func anUnansweredRequestIsPending() {
        let a = pending([invite], now: day(1))
        #expect(a?.request == booking)
        #expect(a?.company == "Acme")
        #expect(a?.requester == "Casey Recruiter")
        #expect(OpportunityBuilder.build([invite])[0].stage == .interview1)
    }

    @Test func myReplyClearsIt() {
        #expect(pending([invite, reply("r", at: day(0, hour: 1))], now: day(1)) == nil)
    }

    @Test func aNewRequestAfterMyReplyIsPendingAgain() {
        let again = email("b", at: day(2), event: .other, action: ActionRequest(kind: .reply))
        #expect(pending([invite, reply("r", at: day(1)), again], now: day(3))?.request.kind == .reply)
    }

    @Test(arguments: [EventType.interviewScheduled, .interviewCompleted, .rejection])
    func laterEventsClearIt(_ event: EventType) {
        #expect(pending([invite, email("b", at: day(1), event: event)], now: day(2)) == nil)
    }

    @Test func aWithdrawnRejectionBringsTheRequestBack() {
        let rejection = email("b", at: day(1), event: .rejection)
        let withdrawal = email("c", at: day(1, hour: 1), event: .rejectionRetracted)
        #expect(pending([invite, rejection, withdrawal], now: day(2))?.request == booking)
        // A second rejection clears it again, and so does anything else that had already answered it.
        #expect(pending([invite, rejection, withdrawal, email("d", at: day(2), event: .rejection)], now: day(3)) == nil)
        #expect(pending([invite, reply("r", at: day(0, hour: 1)), rejection, withdrawal], now: day(2)) == nil)
    }

    @Test func anUnrelatedFollowUpDoesNotClearIt() {
        #expect(pending([invite, email("b", at: day(1), event: .jobDetailsShared)], now: day(2)) != nil)
    }

    @Test func aConfirmedTimeDoesNotCountAsSigning() {
        let rtr = email("a", at: day(0), event: .rtrRequested, action: ActionRequest(kind: .sign))
        #expect(pending([rtr, email("b", at: day(1), event: .interviewScheduled)], now: day(2)) != nil)
        #expect(pending([rtr, email("b", at: day(1), event: .rtrSigned)], now: day(2)) == nil)
    }

    @Test func markingItDoneClearsItWithoutBringingBackOlderOnes() {
        let reminder = email("b", at: day(2), event: .interviewInvitation, action: booking)
        let handled: Set<String> = [MessageRecord.key(account: "me@gmail.com", id: "b")]
        #expect(pending([invite, reminder], now: day(3), handled: handled) == nil)
    }

    @Test func oldRequestsExpireUnlessTheDeadlineIsAhead() {
        #expect(pending([invite], now: day(31)) == nil)
        var later = booking
        later.deadline = day(40)
        #expect(pending([email("a", at: day(0), event: .interviewInvitation, action: later)], now: day(31)) != nil)
    }

    @Test func aWithdrawnOpportunityHasNothingPending() {
        var d = OpportunityDecisions()
        d.stageOverrides[MessageRecord.key(account: "me@gmail.com", id: "a")] = StageOverride(stage: .withdrawn, at: day(1))
        #expect(ActionRules.pending(OpportunityBuilder.build([invite], decisions: d)[0], now: day(2)) == nil)
    }

    @Test func deadlinesComeFirst() {
        var urgent = booking
        urgent.deadline = day(5)
        let other = OpportunityBuilder.Item(
            message: EmailMessage(id: "z", threadId: "z", account: "me@gmail.com", from: EmailAddress(name: "Z Z", email: "z@zed.example"),
                                  subject: "s", date: day(1)),
            extraction: Extraction(isJobRelated: true, company: "Zed", jobTitle: "Designer", eventType: .other, action: urgent))
        let all = ActionRules.all(OpportunityBuilder.build([invite, other]), now: day(2))
        #expect(all.map(\.company) == ["Zed", "Acme"])
    }
}

// MARK: - Reminders

@Suite("Action notifications")
struct ActionNotificationTests {
    let action = pending([email("a", at: day(0), event: .interviewInvitation, action: booking)], now: day(0, hour: 1))!

    func plan(_ now: Date, sent: Set<String> = []) -> [PlannedNotification] {
        NotificationPlanner.plan(opportunities: [], followUp: [:], interviews: [], actions: [action],
                                 alreadySent: sent, now: now, calendar: toronto)
    }

    @Test func notifiesOnArrivalThenOnceADay() {
        let first = plan(day(0, hour: 1))
        #expect(first.count == 1)
        #expect(first[0].kind == .actionRequired)
        #expect(first[0].title == "Book a time: Acme")
        #expect(first[0].deliverAt == nil)
        let sent: Set<String> = [first[0].id]
        #expect(plan(day(0, hour: 5), sent: sent).isEmpty)
        let next = plan(day(1), sent: sent)
        #expect(next.first?.title == "Still to do: Acme")
    }

    @Test func aNightArrivalWaitsForMorningAndIsNotRepeatedThatMorning() {
        let night = plan(day(0, hour: 13))   // 23:00
        #expect(night[0].deliverAt == day(0, hour: 23))   // 09:00 the next day
        #expect(plan(day(1, hour: 1), sent: [night[0].id]).isEmpty)
    }

    @Test func remindersStopAfterAWeek() {
        #expect(!plan(day(7)).isEmpty)
        #expect(plan(day(8)).isEmpty)
    }
}

// MARK: - Checking older emails again

@Suite("Re-checking recent emails")
struct RecheckTests {
    /// Two job emails analysed by the old version, and one by the current one.
    func setup() async throws -> RadarStore {
        let store = try RadarStore.make(inMemory: true)
        for (id, version) in [("old1", nil), ("old2", nil), ("new", Extraction.currentVersion)] as [(String, Int?)] {
            let m = EmailMessage(id: id, threadId: id, account: "me@gmail.com", from: EmailAddress(email: "r@x.com"),
                                 subject: "Role", date: day(id == "old1" ? 1 : 2), bodyText: "Body")
            try await store.upsert([m])
            try await store.recordPrefilter(m, result: PrefilterResult(isCandidate: true, score: 5, reasons: []))
            var e = Extraction(isJobRelated: true, company: "Acme", eventType: .initialOutreach)
            e.version = version
            try await store.recordExtraction(account: "me@gmail.com", id: id, extraction: e, model: "m")
        }
        return store
    }

    func run(_ store: RadarStore, _ extractor: StubExtractor) async throws -> PipelineSummary {
        let pipeline = ExtractionPipeline(store: store, makeClient: MockHTTPClient().gmailClients, extractor: extractor, model: "m2")
        return try await pipeline.recheck(account: "me@gmail.com", since: day(0))
    }

    @Test func onlyOutdatedRecentEmailsAreSentAndOnlyOnce() async throws {
        let store = try await setup()
        #expect(try await store.recheckCandidates(account: "me@gmail.com", since: day(1, hour: 1)).map(\.id) == ["old2"])
        let extractor = StubExtractor { _ in Extraction(isJobRelated: true, company: "Acme", eventType: .interviewInvitation, action: booking) }
        #expect(try await run(store, extractor).analyzed == 2)
        #expect(extractor.calls == ["old1", "old2"])
        #expect(try await store.processing(account: "me@gmail.com", id: "old1")?.extraction?.action == booking)
        #expect(try await run(store, extractor).analyzed == 0)
    }

    @Test func aFailureOrAnUnrelatedVerdictKeepsTheOldResult() async throws {
        let store = try await setup()
        let extractor = StubExtractor { m in
            if m.id == "old1" { throw ExtractionError.invalid("bad") }
            return .notJobRelated
        }
        let summary = try await run(store, extractor)
        #expect(summary.failed == 1)
        for id in ["old1", "old2"] {
            #expect(try await store.processing(account: "me@gmail.com", id: id)?.extraction?.company == "Acme")
        }
        // The failed one is still waiting; the other isn't asked about again.
        #expect(try await store.recheckCandidates(account: "me@gmail.com", since: day(0)).map(\.id) == ["old1"])
    }

    @Test func emailsThatFailOnTheirOwnDoNotStopTheRest() async throws {
        let store = try RadarStore.make(inMemory: true)
        for i in 0..<8 {
            let m = EmailMessage(id: "m\(i)", threadId: "m\(i)", account: "me@gmail.com", from: EmailAddress(email: "r@x.com"),
                                 subject: "Role", date: day(Double(i)), bodyText: "Body")
            try await store.upsert([m])
            try await store.recordPrefilter(m, result: PrefilterResult(isCandidate: true, score: 5, reasons: []))
            var old = Extraction(isJobRelated: true)
            old.version = nil
            try await store.recordExtraction(account: "me@gmail.com", id: m.id, extraction: old, model: "m")
        }
        // More unreadable emails than would end the run if they were outages.
        let extractor = StubExtractor { m in
            if m.id != "m7" { throw ExtractionError.invalid("bad") }
            return Extraction(isJobRelated: true)
        }
        let summary = try await run(store, extractor)
        #expect(summary.failed == 7)
        #expect(summary.analyzed == 1)
    }

    @Test func doneIsRememberedAndCanBeUndone() async throws {
        let store = try await setup()
        try await store.recordActionDone("k")
        #expect(try await store.decisions().handledActions == ["k"])
        try await store.recordActionDone("k", done: false)
        #expect(try await store.decisions().handledActions.isEmpty)
    }
}

// MARK: - A recruiter's calendar invite

@Suite("Recruiter calendar invites")
struct RecruiterInviteTests {
    let casey = "casey@acme.example"
    let subject = "Invitation from an unknown sender: Jane and Casey @ Fri Dec 11, 2026 11:30am - 12pm (GMT-5)"
    let preview = "Jane and Casey This event isn't in your calendar yet"

    /// As the headers-only download sees it: no attachment, no keywords.
    func invite(_ id: String = "invite", from: String = "casey@acme.example", labels: [String] = ["INBOX"]) -> EmailMessage {
        EmailMessage(id: id, threadId: "t-\(id)", account: "me@gmail.com", from: EmailAddress(name: "Casey", email: from),
                     subject: subject, date: day(3), snippet: preview, labelIds: labels)
    }

    let firstEmail = EmailMessage(id: "first", threadId: "t-first", account: "me@gmail.com",
                                  from: EmailAddress(name: "Casey", email: "casey@acme.example"),
                                  subject: "Your application", date: day(0),
                                  snippet: "We reviewed your application for the iOS position.", labelIds: ["INBOX"])

    func http() -> MockHTTPClient {
        let http = MockHTTPClient()
        http.onAny(containing: "/threads/", json: #"{"id":"t","messages":[]}"#)
        for (id, title) in [("first", "Your application"), ("invite", subject)] {
            http.on("/messages/\(id)", json: GmailFixture.messageJSON(id: id, threadId: "t-\(id)", from: casey, subject: title,
                                                                      plain: "Body", calendar: id == "invite" ? "BEGIN:VCALENDAR" : nil))
        }
        return http
    }

    let extractor = StubExtractor { m in
        Extraction(isJobRelated: true, recruiterEmail: "casey@acme.example", company: m.id == "first" ? "Acme" : nil,
                   jobTitle: m.id == "first" ? "iOS Engineer" : nil,
                   eventType: m.id == "first" ? .interviewInvitation : .interviewScheduled,
                   meeting: m.id == "first" ? nil : Meeting(start: day(18)))
    }

    func pipeline(_ store: RadarStore) -> ExtractionPipeline {
        ExtractionPipeline(store: store, makeClient: http().gmailClients, extractor: extractor, model: "m")
    }

    @Test func passesOnlyFromSomeoneWhoHasSentJobMail() {
        let unknown = PreFilter.evaluate(invite())
        #expect(unknown.reasons.contains("+2 calendar invite"))
        #expect(!unknown.isCandidate)
        #expect(PreFilter.evaluate(invite(), jobSenders: [casey]).isCandidate)
    }

    @Test(arguments: ["no-reply@acme.example", "careers@acme.example", "inmail-hit-reply@linkedin.com",
                      "messaging-digest-noreply@linkedin.com", "jane@greenhouse-mail.io", "other@gmail.com", "me@gmail.com"])
    func sharedAutomatedAndMyOwnAddressesGetNoCredit(_ address: String) async throws {
        let store = try RadarStore.make(inMemory: true)
        try await store.save(SyncState(account: "other@gmail.com"))   // my second connected account
        let m = invite(from: address)
        try await store.upsert([m])
        try await store.recordPrefilter(m, result: PrefilterResult(isCandidate: true, score: 5, reasons: []))
        try await store.recordExtraction(account: "me@gmail.com", id: "invite", extraction: Extraction(isJobRelated: true), model: "m")
        #expect(try await store.jobSenders(account: "me@gmail.com").isEmpty)
    }

    @Test func anInviteSkippedByTheOldFilterIsRescreenedJoinsTheCardAndShowsAsAnInterview() async throws {
        let store = try RadarStore.make(inMemory: true)
        try await store.upsert([firstEmail])
        _ = try await pipeline(store).run(account: "me@gmail.com")
        // Saved by the previous filter version: turned down, never analysed.
        try await store.upsert([invite()])
        try await store.recordPrefilter(invite(), result: PrefilterResult(isCandidate: false, score: 0, reasons: []))
        try await store.makeVerdictOutdated(account: "me@gmail.com", id: "invite")

        let summary = try await pipeline(store).run(account: "me@gmail.com")

        #expect(summary.analyzed == 1)
        let opps = OpportunityBuilder.build(try await store.opportunityItems())
        #expect(opps.count == 1)
        #expect(FollowUpRules.upcomingInterviews(opps, now: day(4)).map(\.meeting.start) == [day(18)])
    }

    @Test func anInviteArrivingWithTheFirstEmailIsPickedUpOnTheSecondRun() async throws {
        let store = try RadarStore.make(inMemory: true)
        try await store.upsert([firstEmail, invite()])
        let p = pipeline(store)

        let first = try await p.run(account: "me@gmail.com")
        #expect(first.analyzed == 1)
        #expect(first.rescreened == 1)
        #expect(first.needsAnotherRun)

        let second = try await p.run(account: "me@gmail.com")
        #expect(second.analyzed == 1)
        #expect(!second.needsAnotherRun)
        #expect(OpportunityBuilder.build(try await store.opportunityItems()).count == 1)
    }

    @Test func invitesAndRecruiterMailOutsideTheInboxAreSaved() {
        let filed = invite(labels: ["Label_1"])
        #expect(SyncEngine.keepFromAllMail(filed, narrow: true, knownThreads: [], jobSenders: []))
        var plain = filed
        plain.subject = "Does Friday work?"
        #expect(!SyncEngine.keepFromAllMail(plain, narrow: true, knownThreads: [], jobSenders: []))
        #expect(SyncEngine.keepFromAllMail(plain, narrow: true, knownThreads: [], jobSenders: [casey]))
    }
}

private extension RadarStore {
    func makeVerdictOutdated(account: String, id: String) throws {
        let key = MessageRecord.key(account: account, id: id)
        for r in try modelContext.fetch(FetchDescriptor<ProcessingRecord>(predicate: #Predicate { $0.key == key })) {
            r.prefilterVersion = PreFilter.version - 1
        }
        try modelContext.save()
    }
}
