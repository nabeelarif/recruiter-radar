import Foundation
import Testing
@testable import RecruiterRadarCore

private let base = ISO8601DateFormatter().date(from: "2026-12-04T15:00:00Z")!
private func day(_ n: Double) -> Date { base.addingTimeInterval(n * 86_400) }
private let agreed = Meeting(start: day(7), end: day(7).addingTimeInterval(3_600))
private let confirmed = ReplyCheck(outcome: .confirmed, meeting: agreed)

private func theirs(_ id: String, at date: Date) -> EmailMessage {
    EmailMessage(id: id, threadId: "t", account: "me@gmail.com", from: EmailAddress(name: "Casey", email: "casey@acme.example"),
                 subject: "Interview", date: date, labelIds: ["INBOX"], bodyText: "Would you be available Friday after 12?")
}

private func mine(_ id: String, at date: Date, thread: String = "t") -> EmailMessage {
    EmailMessage(id: id, threadId: thread, account: "me@gmail.com", from: EmailAddress(email: "me@gmail.com"),
                 subject: "Re: Interview", date: date, labelIds: ["SENT"], bodyText: "Friday at 12 works.")
}

private func extraction(_ event: EventType, meeting: Meeting? = nil) -> Extraction {
    Extraction(isJobRelated: true, company: "Acme", jobTitle: "iOS Engineer", eventType: event, interviewRound: 1, meeting: meeting)
}

private func invitation(_ id: String = "invite", at date: Date = day(0)) -> OpportunityBuilder.Item {
    .init(message: theirs(id, at: date), extraction: extraction(.interviewInvitation))
}

private func answer(_ id: String, at date: Date, _ check: ReplyCheck) -> OpportunityBuilder.Item {
    .init(message: mine(id, at: date), extraction: nil, replyCheck: check)
}

private func later(_ event: EventType, meeting: Meeting? = nil) -> OpportunityBuilder.Item {
    .init(message: theirs("later", at: day(2)), extraction: extraction(event, meeting: meeting))
}

private func interviews(_ items: [OpportunityBuilder.Item]) -> [UpcomingInterview] {
    FollowUpRules.upcomingInterviews(OpportunityBuilder.build(items), now: day(3))
}

@Suite("Tentative interviews")
struct TentativeInterviewTests {
    @Test func aTimeIAgreedToShowsAsTentativeWithTheInvitationsRound() {
        let found = interviews([invitation(), answer("yes", at: day(1), confirmed)])
        #expect(found.map(\.meeting) == [agreed])
        #expect(found.map(\.isTentative) == [true])
        #expect(found.map(\.round) == [1])
    }

    @Test func theRecruitersOwnTimeReplacesMine() {
        let real = Meeting(start: day(8))
        let found = interviews([invitation(), answer("yes", at: day(1), confirmed), later(.interviewScheduled, meeting: real)])
        #expect(found.map(\.meeting) == [real])
        #expect(found.map(\.isTentative) == [false])
    }

    @Test func agreeingToATimeTheyAlreadySentDoesNotListItTwice() {
        let o = OpportunityBuilder.build([invitation(), later(.interviewScheduled, meeting: agreed), answer("yes", at: day(2.5), confirmed)])[0]
        #expect(o.meetings.map(\.event.isTentativeMeeting) == [false])
    }

    @Test func anAcknowledgementWithoutATimeLeavesItStanding() {
        #expect(interviews([invitation(), answer("yes", at: day(1), confirmed), later(.interviewScheduled)]).count == 1)
        #expect(interviews([invitation(), answer("yes", at: day(1), confirmed),
                            answer("thanks", at: day(2), ReplyCheck(outcome: .unchanged))]).count == 1)
    }

    @Test func cancellingARejectionOrAFreshInvitationRemovesIt() {
        let yes = answer("yes", at: day(1), confirmed)
        #expect(interviews([invitation(), yes, answer("no", at: day(2), ReplyCheck(outcome: .withdrawn))]).isEmpty)
        #expect(interviews([invitation(), yes, later(.rejection)]).isEmpty)
        #expect(interviews([invitation(), yes, later(.interviewInvitation)]).isEmpty)
    }

    @Test func afterTheTimePassesTheReminderSaysItWasOnlyAgreed() {
        let o = OpportunityBuilder.build([invitation(), answer("yes", at: day(1), confirmed)])[0]
        let status = FollowUpRules.status(o, now: day(18), followUpBusinessDays: 5, goneQuietDays: 21)
        guard case .needsFollowUp(_, _, let reason) = status else { Issue.record("expected a follow-up, got \(status)"); return }
        #expect(reason.hasPrefix("The time you agreed to"))
    }

    // MARK: Which replies are sent for checking

    private func store(_ messages: [(EmailMessage, Extraction?)]) async throws -> RadarStore {
        let store = try RadarStore.make(inMemory: true)
        for (m, e) in messages {
            try await store.upsert([m])
            try await store.recordPrefilter(m, result: PrefilterResult(isCandidate: e != nil, score: 0, reasons: []))
            if let e { try await store.recordExtraction(account: m.account, id: m.id, extraction: e, model: "m") }
            try await store.markThreadBackfilled(account: m.account, threadID: m.threadId)
        }
        return store
    }

    private func run(_ store: RadarStore, _ extractor: StubExtractor, now: Date = day(2)) async throws -> PipelineSummary {
        try await ExtractionPipeline(store: store, makeClient: MockHTTPClient().gmailClients, extractor: extractor, model: "m",
                                     now: { now }).run(account: "me@gmail.com")
    }

    private func stub(_ check: ReplyCheck = confirmed) -> StubExtractor {
        StubExtractor(replies: { _ in check }) { _ in .notJobRelated }
    }

    @Test func onlyAReplyAfterAnOpenInvitationIsCheckedAndOnlyOnce() async throws {
        let store = try await store([
            (mine("before", at: day(-1)), nil),
            (theirs("invite", at: day(0)), extraction(.interviewInvitation)),
            (mine("yes", at: day(1)), nil),
            (mine("elsewhere", at: day(1), thread: "other"), nil),
        ])
        let extractor = stub()
        #expect(try await run(store, extractor).repliesChecked == 1)
        #expect(extractor.replyCalls.map(\.reply.id) == ["yes"])
        #expect(extractor.replyCalls.map(\.earlier) == [["invite"]])
        #expect(extractor.calls.isEmpty)
        #expect(try await run(store, extractor).repliesChecked == 0)
        let opps = OpportunityBuilder.build(try await store.opportunityItems())
        #expect(FollowUpRules.upcomingInterviews(opps, now: day(2)).map(\.isTentative) == [true])
    }

    @Test func nothingIsSentOnceTheRecruiterGaveATimeOrTheReplyIsOld() async throws {
        let settled = try await store([
            (theirs("invite", at: day(0)), extraction(.interviewInvitation)),
            (theirs("booked", at: day(0.5)), extraction(.interviewScheduled, meeting: agreed)),
            (mine("thanks", at: day(1)), nil),
        ])
        let extractor = stub()
        _ = try await run(settled, extractor)
        let old = try await store([(theirs("invite", at: day(0)), extraction(.interviewInvitation)), (mine("yes", at: day(1)), nil)])
        _ = try await run(old, extractor, now: day(40))
        #expect(extractor.replyCalls.isEmpty)
    }

    @Test func aFailingReplyGivesUpAfterItsAttemptsButAnOutageUsesNone() async throws {
        let messages = [(theirs("invite", at: day(0)), extraction(.interviewInvitation)), (mine("yes", at: day(1)), nil)]
        let broken = try await store(messages)
        let bad = StubExtractor(replies: { _ in throw ExtractionError.invalid("bad") }) { _ in .notJobRelated }
        for _ in 0..<5 { _ = try await run(broken, bad) }
        #expect(bad.replyCalls.count == ExtractionPipeline.maxAttempts)

        let offline = try await store(messages)
        let down = StubExtractor(replies: { _ in throw URLError(.notConnectedToInternet) }) { _ in .notJobRelated }
        #expect(try await run(offline, down).failed == 1)
        #expect(try await offline.processing(account: "me@gmail.com", id: "yes")?.attempts == 0)
    }

    // MARK: Claude's answer

    @Test func theAnswerIsValidated() throws {
        let zone = TimeZone(identifier: "America/Toronto")!
        func parse(_ o: [String: Any]) throws -> ReplyCheck { try ExtractionParser.parseReplyCheck(o, notBefore: day(0), timeZone: zone) }
        let yes = try parse(["outcome": "confirmed", "start": "2026-12-11T12:00:00-05:00", "end": "2026-12-11T13:00:00-05:00", "platform": ""])
        #expect(yes == ReplyCheck(outcome: .confirmed, meeting: agreedFriday))
        #expect(try parse(["outcome": "unchanged", "start": "2026-12-11T12:00:00-05:00"]).meeting == nil)
        #expect(throws: ExtractionError.self) { try parse(["outcome": "confirmed", "start": ""]) }
        #expect(throws: ExtractionError.self) { try parse(["outcome": "confirmed", "start": "2025-12-11T12:00:00-05:00"]) }
        #expect(throws: ExtractionError.self) { try parse(["outcome": "maybe"]) }
    }

    private var agreedFriday: Meeting {
        let start = ISO8601DateFormatter().date(from: "2026-12-11T17:00:00Z")!
        return Meeting(start: start, end: start.addingTimeInterval(3_600))
    }

    @Test func theRequestCarriesTheInvitationAndMyReply() async throws {
        let http = MockHTTPClient()
        let text = #"{\"outcome\":\"withdrawn\",\"start\":\"\",\"end\":\"\",\"platform\":\"\"}"#
        http.on("/messages", json: #"{"stop_reason":"end_turn","content":[{"type":"text","text":"TEXT"}]}"#
            .replacingOccurrences(of: "TEXT", with: text))
        let claude = ClaudeExtractor(http: http, apiKey: { "k" }, model: "m", retry: noSleepRetry)
        let check = try await claude.checkReply(mine("yes", at: day(1)), to: [theirs("invite", at: day(0))])
        #expect(check == ReplyCheck(outcome: .withdrawn))
        let body = String(decoding: http.requests[0].httpBody ?? Data(), as: UTF8.self)
        #expect(body.contains("Would you be available Friday after 12?"))
        #expect(body.contains("Friday at 12 works."))
    }
}
