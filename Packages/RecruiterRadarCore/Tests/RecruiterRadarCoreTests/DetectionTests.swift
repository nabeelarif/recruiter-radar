import Foundation
import Testing
@testable import RecruiterRadarCore

@Suite("PreFilter")
struct PreFilterTests {
    @Test(arguments: EmailFixture.all().map(\.id))
    func fixtureVerdict(id: String) {
        let f = EmailFixture.load(id)
        let jobThreads: Set<String> = f.needsJobThread ? [f.threadId] : []
        let r = PreFilter.evaluate(f.message, jobThreads: jobThreads)
        #expect(r.isCandidate == f.expectCandidate, "\(id): score \(r.score) — \(r.reasons.joined(separator: ", "))")
    }

    @Test func threadReplyWithoutKeywordsIsOnlyACandidateInsideAJobThread() {
        var m = EmailFixture.load("thread_reply_no_keywords").message
        m.subject = "Re: quick call"
        #expect(!PreFilter.evaluate(m).isCandidate)
        #expect(PreFilter.evaluate(m, jobThreads: [m.threadId]).isCandidate)
    }

    @Test func wordBoundariesAvoidFalseMatches() {
        #expect(PreFilter.matches("role", in: "the role is remote"))
        #expect(!PreFilter.matches("role", in: "controller enrolled"))
        #expect(PreFilter.matches("rtr", in: "please sign the rtr"))
        #expect(!PreFilter.matches("rtr", in: "dirtroad"))
        #expect(PreFilter.matches("/hr", in: "$90/hr c2c"))
        #expect(PreFilter.matches("calendly.com", in: "book at https://calendly.com/priya"))
    }

    @Test func myOwnMailIsNeverSentToClaude() {
        let r = PreFilter.evaluate(EmailFixture.load("my_reply").message, jobThreads: ["t-my_reply"])
        #expect(!r.isCandidate)
    }
}

@Suite("Email preparation")
struct EmailPreparerTests {
    @Test func stripsQuotedHistory() {
        let body = """
        Thanks Jane, I'll submit you today.

        Priya
        On Tue, Nov 24, 2026 at 3:02 PM Jane Developer <me@gmail.com> wrote:
        > Yes I'm interested
        > Thanks
        """
        #expect(EmailPreparer.cleanBody(body) == "Thanks Jane, I'll submit you today.\n\nPriya")
    }

    @Test func truncatesKeepingHeadAndTail() {
        let long = String(repeating: "a", count: 10_000) + "SIGNATURE"
        let t = EmailPreparer.truncate(long, limit: 1_000)
        #expect(t.count < 1_100)
        #expect(t.hasSuffix("SIGNATURE"))
        #expect(t.contains("[…truncated…]"))
    }

    @Test func promptContainsHeadersAndCalendar() {
        let m = EmailFixture.load("calendar_interview").message
        let p = EmailPreparer.prompt(for: m, timeZone: TimeZone(identifier: "America/Toronto")!)
        #expect(p.contains("From: Google Calendar <calendar-notification@google.com>"))
        #expect(p.contains("Subject: Invitation: Technical Interview"))
        #expect(p.contains("America/Toronto"))
        #expect(p.contains("Starts: 2026-12-01T14:00:00-05:00"))
        #expect(p.contains("meet.google.com"))
    }
}

@Suite("Extraction parsing")
struct ExtractionParsingTests {
    let tz = TimeZone(identifier: "America/Toronto")!

    @Test func acceptsAWithdrawnRejection() throws {
        let e = try ExtractionParser.parse(["is_job_related": true, "event_type": "rejection_retracted"])
        #expect(e.eventType == .rejectionRetracted)
    }

    @Test func parsesOutreachAndNormalisesUndisclosedClient() throws {
        let e = try ClaudeExtractor.parseResponse(EmailFixture.claudeResponse("outreach_tool_use"), timeZone: tz)
        #expect(e.isJobRelated)
        #expect(e.eventType == .initialOutreach)
        #expect(e.recruiterName == "Priya Shah")
        #expect(e.recruiterEmail == "priya.shah@techstaff.example")
        #expect(e.agency == "TechStaff Inc.")
        #expect(e.company == nil)
        #expect(e.isUndisclosedClient)
        #expect(e.jobTitle == "Senior iOS Developer")
        #expect(e.workMode == .remote)
        #expect(e.compensation == "$90/hr C2C")
        #expect(e.meeting == nil)
        #expect(e.roleFingerprint?.contains("Canadian bank") == true)
    }

    @Test func parsesInterviewWithMeetingAndBlankFieldsBecomeNil() throws {
        let e = try ClaudeExtractor.parseResponse(EmailFixture.claudeResponse("interview_tool_use"), timeZone: tz)
        #expect(e.eventType == .interviewScheduled)
        #expect(e.interviewRound == 1)
        #expect(e.company == "RBC")
        #expect(e.compensation == nil)    // "" → nil
        #expect(e.location == nil)
        let m = try #require(e.meeting)
        #expect(m.start == ISO8601DateFormatter().date(from: "2026-12-03T16:00:00Z"))
        #expect(m.platform == "Microsoft Teams")
        #expect(m.joinURL?.hasPrefix("https://teams.microsoft.com") == true)
    }

    @Test func notJobRelatedShortCircuits() throws {
        #expect(try ClaudeExtractor.parseResponse(EmailFixture.claudeResponse("not_job_tool_use"), timeZone: tz) == .notJobRelated)
    }

    @Test func rejectsUnknownEventType() {
        #expect(throws: ExtractionError.self) {
            try ClaudeExtractor.parseResponse(EmailFixture.claudeResponse("invalid_event_tool_use"), timeZone: tz)
        }
    }

    @Test func fallsBackToJSONInText() throws {
        let e = try ClaudeExtractor.parseResponse(EmailFixture.claudeResponse("text_json"), timeZone: tz)
        #expect(e.eventType == .rejection)
        #expect(e.company == "Shopify")
        #expect(e.summary == "Shopify declined {politely}.")
    }

    @Test func validatesFieldRanges() {
        #expect(throws: ExtractionError.self) {
            try ExtractionParser.parse(["is_job_related": true, "event_type": "offer", "confidence": 3.0])
        }
        #expect(throws: ExtractionError.self) {
            try ExtractionParser.parse(["is_job_related": true, "event_type": "interview_scheduled", "meeting": ["start": "next Tuesday"]])
        }
        #expect(throws: ExtractionError.self) { try ExtractionParser.parse(["event_type": "offer"]) }
    }

    @Test func localMeetingTimesUseUsersTimeZoneAndInterviewsDefaultToRoundOne() throws {
        let e = try ExtractionParser.parse(["is_job_related": true, "event_type": "Interview Scheduled",
                                            "meeting": ["start": "2026-12-01T14:00"]], timeZone: tz)
        #expect(e.meeting?.start == ISO8601DateFormatter().date(from: "2026-12-01T19:00:00Z"))
        #expect(e.interviewRound == 1)
    }
}

@Suite("ClaudeExtractor")
struct ClaudeExtractorTests {
    let message = EmailFixture.load("recruiter_outreach").message

    func extractor(_ http: MockHTTPClient, key: String? = "sk-ant-test") -> ClaudeExtractor {
        ClaudeExtractor(http: http, apiKey: { key }, model: "claude-sonnet-5-5", retry: noSleepRetry, timeZone: TimeZone(identifier: "UTC")!)
    }

    @Test func sendsStructuredOutputRequestWithHeaders() async throws {
        let http = MockHTTPClient()
        http.on("/v1/messages") { _ in (200, EmailFixture.claudeResponse("structured_text"), [:]) }
        let e = try await extractor(http).extract(message)
        #expect(e.eventType == .rtrRequested)
        #expect(e.isUndisclosedClient)

        let req = try #require(http.requests.first)
        #expect(req.value(forHTTPHeaderField: "x-api-key") == "sk-ant-test")
        #expect(req.value(forHTTPHeaderField: "anthropic-version") == "2023-06-01")
        let body = try #require(JSONSerialization.jsonObject(with: req.httpBody!) as? [String: Any])
        #expect(body["model"] as? String == "claude-sonnet-5-5")
        #expect(body["tools"] == nil)
        #expect(body["tool_choice"] == nil)    // rejected by current models
        let format = try #require((body["output_config"] as? [String: Any])?["format"] as? [String: Any])
        #expect(format["type"] as? String == "json_schema")
        let content = ((body["messages"] as? [[String: Any]])?.first?["content"] as? String) ?? ""
        #expect(content.contains("Subject: Senior iOS Developer - Remote - 6 month contract"))
        #expect(content.contains("$90/hr C2C"))
    }

    /// Structured outputs reject schemas with unsupported keywords (400). Enforce the rules here.
    @Test func outputSchemaFollowsStructuredOutputRules() {
        var problems: [String] = []
        var nullableFields = 0
        func walk(_ node: Any, _ path: String) {
            if let dict = node as? [String: Any] {
                for banned in ["minimum", "maximum", "multipleOf", "minLength", "maxLength", "oneOf", "not"] where dict[banned] != nil {
                    problems.append("\(path): uses \(banned)")
                }
                if dict["type"] as? String == "object" {
                    if dict["additionalProperties"] as? Bool != false { problems.append("\(path): object without additionalProperties:false") }
                    let props = Set((dict["properties"] as? [String: Any] ?? [:]).keys)
                    let required = Set(dict["required"] as? [String] ?? [])
                    if !required.isSubset(of: props) { problems.append("\(path): required lists unknown keys") }
                }
                if dict["anyOf"] != nil { nullableFields += 1 }
                if dict["anyOf"] != nil, dict["type"] != nil || dict["properties"] != nil {
                    problems.append("\(path): anyOf mixed with type/properties")
                }
                if let t = dict["type"], !(t is String) { problems.append("\(path): type must be a single string") }
                for (k, v) in dict { walk(v, path + "." + k) }
            } else if let arr = node as? [Any] {
                for (i, v) in arr.enumerated() { walk(v, path + "[\(i)]") }
            }
        }
        walk(ClaudeExtractor.outputSchema, "$")
        #expect(problems.isEmpty, "\(problems)")
        // Beyond 16 the API rejects the whole request, which would stop every analysis.
        #expect(nullableFields <= 16)
        let props = ClaudeExtractor.outputSchema["properties"] as? [String: Any]
        let events = (props?["event_type"] as? [String: Any])?["enum"] as? [String]
        #expect(events?.count == EventType.allCases.count)
    }

    @Test func fallsBackToPlainJSONWhenStructuredOutputsAreRejected() async throws {
        let http = MockHTTPClient()
        http.on("/v1/messages") { req in
            let body = String(decoding: req.httpBody ?? Data(), as: UTF8.self)
            return body.contains("output_config")
                ? (400, Data(#"{"type":"error","error":{"type":"invalid_request_error","message":"output_config: not supported"}}"#.utf8), [:])
                : (200, EmailFixture.claudeResponse("structured_text"), [:])
        }
        let e = try await extractor(http).extract(message)
        #expect(e.eventType == .rtrRequested)
        #expect(http.requests.count == 2)
        let second = String(decoding: http.requests[1].httpBody!, as: UTF8.self)
        #expect(second.contains("Reply with ONE JSON object only"))
    }

    @Test func truncatedAnswerIsRetried() async throws {
        let http = MockHTTPClient()
        let calls = Counter()
        http.on("/v1/messages") { _ in
            calls.next() == 0 ? (200, EmailFixture.claudeResponse("max_tokens"), [:])
                              : (200, EmailFixture.claudeResponse("structured_text"), [:])
        }
        #expect(try await extractor(http).extract(message).eventType == .rtrRequested)
        #expect(http.requests.count == 2)
    }

    @Test func retriesOnceWithCorrectionThenSucceeds() async throws {
        let http = MockHTTPClient()
        let calls = Counter()
        http.on("/v1/messages") { _ in
            calls.next() == 0 ? (200, EmailFixture.claudeResponse("invalid_event_tool_use"), [:])
                              : (200, EmailFixture.claudeResponse("outreach_tool_use"), [:])
        }
        _ = try await extractor(http).extract(message)
        #expect(http.requests.count == 2)
        let second = String(decoding: http.requests[1].httpBody!, as: UTF8.self)
        #expect(second.contains("previous answer was rejected"))
        #expect(second.contains("phone_call"))
    }

    @Test func givesUpAfterOneRetry() async {
        let http = MockHTTPClient()
        http.on("/v1/messages") { _ in (200, EmailFixture.claudeResponse("invalid_event_tool_use"), [:]) }
        await #expect(throws: ExtractionError.self) { try await extractor(http).extract(message) }
        #expect(http.requests.count == 2)
    }

    @Test func missingKeyFailsWithoutCallingAPI() async {
        let http = MockHTTPClient()
        await #expect(throws: ExtractionError.missingAPIKey) { try await extractor(http, key: nil).extract(message) }
        #expect(http.requests.isEmpty)
    }

    @Test func apiErrorsAreReadable() async {
        let http = MockHTTPClient()
        http.on("/v1/messages", status: 401, json: #"{"type":"error","error":{"type":"authentication_error","message":"invalid x-api-key"}}"#)
        await #expect(throws: ExtractionError.api(status: 401, message: "invalid x-api-key")) {
            try await extractor(http).extract(message)
        }
    }

    @Test func overloadedIsRetried() async throws {
        let http = MockHTTPClient()
        let calls = Counter()
        http.on("/v1/messages") { _ in
            calls.next() == 0 ? (529, Data(#"{"error":{"message":"Overloaded"}}"#.utf8), [:])
                              : (200, EmailFixture.claudeResponse("not_job_tool_use"), [:])
        }
        #expect(try await extractor(http).extract(message) == .notJobRelated)
    }
}

@Suite("ExtractionPipeline")
struct ExtractionPipelineTests {
    func setup(_ fixtures: [String]) async throws -> (RadarStore, MockHTTPClient) {
        let store = try RadarStore.make(inMemory: true)
        var msgs = fixtures.map { EmailFixture.load($0).message }
        for i in msgs.indices { msgs[i].bodyText = nil }   // as synced: metadata only
        try await store.upsert(msgs)
        let http = MockHTTPClient()
        http.onAny(containing: "/threads/", json: #"{"id":"t","messages":[]}"#)
        for f in fixtures.map(EmailFixture.load) {
            http.on("/messages/\(f.id)", json: GmailFixture.messageJSON(id: f.id, threadId: f.threadId, from: f.from, subject: f.subject,
                                                                        labels: f.labels, plain: f.body ?? f.snippet, calendar: f.calendar))
        }
        return (store, http)
    }

    func pipeline(_ store: RadarStore, _ http: MockHTTPClient, _ extractor: StubExtractor) -> ExtractionPipeline {
        ExtractionPipeline(store: store, makeClient: http.gmailClients, extractor: extractor, model: "test-model")
    }

    @Test func onlyCandidatesAreDownloadedAndSentToClaude() async throws {
        let (store, http) = try await setup(["recruiter_outreach", "receipt", "linkedin_job_alert", "rejection", "my_reply"])
        let extractor = StubExtractor { m in
            Extraction(isJobRelated: true, company: m.id == "rejection" ? "Shopify" : nil, eventType: m.id == "rejection" ? .rejection : .initialOutreach)
        }
        let s = try await pipeline(store, http, extractor).run(account: "me@gmail.com")
        #expect(s.screened == 5)
        #expect(Set(extractor.calls) == ["recruiter_outreach", "rejection"])
        #expect(http.requests(matching: "/messages/receipt").isEmpty)
        #expect(http.requests(matching: "/messages/recruiter_outreach").first?.query("format") == ["full"])
        #expect(s.jobRelated == 2)
        // Full body was persisted.
        #expect(try await store.message(account: "me@gmail.com", id: "recruiter_outreach")?.bodyText?.contains("$90/hr") == true)
        #expect(try await store.jobRelatedMessages().map(\.message.id).sorted() == ["recruiter_outreach", "rejection"])
    }

    @Test func nothingIsReprocessed() async throws {
        let (store, http) = try await setup(["recruiter_outreach", "receipt"])
        let extractor = StubExtractor { _ in Extraction(isJobRelated: true, eventType: .initialOutreach) }
        let p = pipeline(store, http, extractor)
        _ = try await p.run(account: "me@gmail.com")
        let second = try await p.run(account: "me@gmail.com")
        #expect(extractor.calls == ["recruiter_outreach"])
        #expect(second.screened == 0)
        #expect(second.analyzed == 0)
    }

    @Test func failuresAreRecordedAndRetriedUpToLimit() async throws {
        let (store, http) = try await setup(["recruiter_outreach"])
        let extractor = StubExtractor { _ in throw ExtractionError.invalid("bad") }
        let p = pipeline(store, http, extractor)
        for _ in 0..<5 { _ = try await p.run(account: "me@gmail.com") }
        #expect(extractor.calls.count == ExtractionPipeline.maxAttempts)
        let state = try #require(try await store.processing(account: "me@gmail.com", id: "recruiter_outreach"))
        #expect(state.lastError?.contains("bad") == true)
        #expect(state.extraction == nil)
    }

    @Test func replyInAJobThreadIsPickedUpEvenWithoutKeywords() async throws {
        let (store, http) = try await setup(["recruiter_outreach"])
        let extractor = StubExtractor { _ in Extraction(isJobRelated: true, eventType: .initialOutreach) }
        let p = pipeline(store, http, extractor)
        _ = try await p.run(account: "me@gmail.com")

        let reply = EmailFixture.load("thread_reply_no_keywords")
        try await store.upsert([reply.message])
        http.on("/messages/\(reply.id)", json: GmailFixture.messageJSON(id: reply.id, threadId: reply.threadId, from: reply.from, subject: reply.subject, plain: reply.snippet))
        let s = try await p.run(account: "me@gmail.com")
        #expect(s.candidates == 1)
        #expect(extractor.calls.last == "thread_reply_no_keywords")
    }

    @Test func configurationErrorStopsTheRunWithoutUsingAttempts() async throws {
        let (store, http) = try await setup(["recruiter_outreach", "rejection", "rtr_request"])
        let extractor = StubExtractor { _ in throw ExtractionError.api(status: 400, message: "tool_choice not supported") }
        let p = pipeline(store, http, extractor)
        await #expect(throws: ExtractionError.self) { try await p.run(account: "me@gmail.com") }
        #expect(extractor.calls.count <= 3)     // only the in-flight batch, not every email
        let pending = try await store.pendingExtraction(account: "me@gmail.com", maxAttempts: ExtractionPipeline.maxAttempts)
        #expect(pending.count == 3)            // all still eligible once the setting is fixed
        #expect(try await store.processing(account: "me@gmail.com", id: "recruiter_outreach")?.attempts == 0)
    }

    @Test func notJobRelatedIsCachedToo() async throws {
        let (store, http) = try await setup(["recruiter_outreach"])
        let extractor = StubExtractor { _ in .notJobRelated }
        let p = pipeline(store, http, extractor)
        let s = try await p.run(account: "me@gmail.com")
        #expect(s.analyzed == 1 && s.jobRelated == 0)
        #expect(try await store.processing(account: "me@gmail.com", id: "recruiter_outreach")?.extraction == .notJobRelated)
        _ = try await p.run(account: "me@gmail.com")
        #expect(extractor.calls.count == 1)
    }
}
