import Foundation

/// Calls the Anthropic Messages API with structured outputs (`output_config.format` JSON schema),
/// then validates the result locally and retries once with the validation error.
public struct ClaudeExtractor: Sendable {
    private let http: any HTTPClient
    private let apiKey: @Sendable () throws -> String?
    private let model: String
    private let retry: RetryPolicy
    private let endpoint: URL
    private let timeZone: TimeZone

    public init(http: any HTTPClient = URLSessionHTTPClient(),
                apiKey: @escaping @Sendable () throws -> String?,
                model: String,
                retry: RetryPolicy = RetryPolicy(maxAttempts: 4),
                endpoint: URL = URL(string: "https://api.anthropic.com/v1/messages")!,
                timeZone: TimeZone = .current) {
        self.http = http; self.apiKey = apiKey; self.model = model; self.retry = retry
        self.endpoint = endpoint; self.timeZone = timeZone
    }

    public func extract(_ message: EmailMessage) async throws -> Extraction {
        let prompt = EmailPreparer.prompt(for: message, timeZone: timeZone)
        let result = try await correctingOnce { correction in
            let data = try await send { structured in
                try Self.requestBody(model: model, prompt: prompt, correction: correction, structured: structured)
            }
            return try Self.parseResponse(data, timeZone: timeZone)
        }
        return Self.droppingUnseenActionLink(result, prompt: prompt)
    }

    public func checkReply(_ reply: EmailMessage, to earlier: [EmailMessage]) async throws -> ReplyCheck {
        let prompt = EmailPreparer.replyPrompt(for: reply, to: earlier, timeZone: timeZone)
        let invitedAt = earlier.first?.date ?? .distantPast
        return try await correctingOnce { correction in
            let data = try await send { structured in
                try Self.requestBody(model: model, prompt: prompt, correction: correction, structured: structured,
                                     system: Self.replySystemPrompt, schema: Self.replySchema)
            }
            return try ExtractionParser.parseReplyCheck(Self.answerObject(data), notBefore: invitedAt, timeZone: timeZone)
        }
    }

    /// Asks again, once, saying what was wrong with the first answer.
    private func correctingOnce<T>(_ attempt: (_ correction: String?) async throws -> T) async throws -> T {
        do {
            return try await attempt(nil)
        } catch ExtractionError.invalid(let why) {
            return try await attempt(why)
        } catch ExtractionError.noToolCall {
            return try await attempt("it contained no JSON object")
        }
    }

    /// The app offers this link as a button, so it must be one the email really contains, not one the model made up.
    static func droppingUnseenActionLink(_ e: Extraction, prompt: String) -> Extraction {
        guard let link = e.action?.link, !prompt.contains(link) else { return e }
        var out = e
        out.action?.link = nil
        return out
    }

    private func send(_ body: (_ structured: Bool) throws -> Data) async throws -> Data {
        guard let key = try apiKey(), !key.isEmpty else { throw ExtractionError.missingAPIKey }
        var req = URLRequest(url: endpoint)
        req.httpMethod = "POST"
        req.timeoutInterval = 90
        req.setValue(key, forHTTPHeaderField: "x-api-key")
        req.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
        req.setValue("application/json", forHTTPHeaderField: "content-type")
        req.httpBody = try body(true)

        let data: Data
        do {
            do {
                (data, _) = try await retry.run(http, req)
            } catch let e as HTTPError where e.status == 400
                        && (e.body.contains("output_config") || e.body.contains("too complex")) {
                // Model/API doesn't accept structured outputs: ask for plain JSON; local validation still applies.
                req.httpBody = try body(false)
                (data, _) = try await retry.run(http, req)
            }
        } catch let e as HTTPError {
            throw ExtractionError.api(status: e.status, message: Self.apiMessage(e.body))
        }
        return data
    }

    // MARK: Request / response (static for testability)

    static let systemPrompt = """
    You analyse emails for a senior software developer who is job hunting, and extract recruiting information.
    Decide whether the email is part of a real recruiting conversation about a specific job or the job search \
    (recruiter outreach, LinkedIn InMail/messages from recruiters, job details, RTR / right-to-represent requests or \
    confirmations, submissions to a client, interview scheduling or confirmations, interview feedback, offers, rejections, \
    replies in such threads). Job-alert digests, newsletters, marketing, course ads, receipts, and generic notifications are NOT job related.

    Rules:
    - hiring_company is the END CLIENT that would employ the candidate, not the staffing agency. If the recruiter hides it, use "undisclosed client".
    - recruiter is the person writing (for LinkedIn notifications, the member who sent the message, not LinkedIn).
    - event_type is what THIS email does. A first pitch is initial_outreach; a follow-up that mainly adds the JD, rate or details is job_details_shared;
      asking the candidate to confirm/sign exclusivity is rtr_requested; confirming it is in place is rtr_signed; "I submitted you"/"your profile is with the client" is submitted_to_client;
      setting a time is interview_scheduled (with interview_round when inferable: 1 for first/screen, 2, 3…); feedback after an interview is interview_completed.
      rejection_retracted is an email that takes back an earlier rejection: it says the rejection was sent by mistake or should be disregarded, \
    or that the candidate it turned down is still being considered. Use it even if the email also mentions next steps. \
    The email itself must say so; thanks, "let's keep in touch" and ordinary status updates are not a retraction.
      interview_invitation is an invitation to an interview or screening call as the next step in a specific application or conversation, with no time fixed yet \
    (a booking link, or "what times work for you?"). Use it even if this is the first email from that person. A cold pitch that only offers a chat about a role is still initial_outreach.
    - action_required is what this email directly asks the candidate to do so that their application can move forward. The app reminds the candidate until it's done, \
    so a missed request can cost them an interview, and a false one is noise. kind: schedule (choose or propose a time), reply (answer questions or confirm something), \
    assessment (a test or take-home task), send_documents (resume, references, ID), sign (right to represent, offer or other form), other. \
    Use kind "none" with empty strings when nothing is needed: cold pitches asking about interest, job alerts, application acknowledgements, "we'll be in touch", \
    confirmations of something already arranged, and optional surveys. link: the URL from the email used to do it, copied exactly. \
    deadline: only if the email states one, as ISO-8601 with UTC offset, resolved against the Date header.
    - meeting.start: ISO-8601 with UTC offset. Resolve relative dates ("tomorrow at 2pm ET") against the email's Date header. Omit meeting if no concrete time.
    - role_fingerprint: 8–20 words capturing the role's distinctive details (domain, stack, seniority, client industry, duration) — used to spot the same job pitched by different agencies.
    - Never invent facts. Use null when something isn't stated.
    """

    /// JSON schema for `output_config.format`. Rules: every object has `additionalProperties: false`,
    /// no numeric/string range constraints (we validate those locally), nullable values via `anyOf`.
    static var outputSchema: [String: Any] {
        func nullable(_ type: String, _ desc: String) -> [String: Any] {
            ["anyOf": [["type": type], ["type": "null"]], "description": desc]
        }
        let meeting: [String: Any] = [
            "type": "object",
            "properties": [
                "start": ["type": "string", "description": "ISO-8601 date-time with UTC offset"],
                "end": nullable("string", "ISO-8601 date-time with UTC offset"),
                "platform": nullable("string", "Zoom, Teams, Google Meet, Phone, Onsite…"),
                "join_url": nullable("string", "Meeting link if present"),
            ],
            "required": ["start", "end", "platform", "join_url"],
            "additionalProperties": false,
        ]
        let recruiter: [String: Any] = [
            "type": "object",
            "properties": [
                "name": nullable("string", "Recruiter's full name"),
                "email": nullable("string", "Recruiter's email address"),
                "agency": nullable("string", "Staffing agency / recruiting firm, or the company's own talent team"),
            ],
            "required": ["name", "email", "agency"],
            "additionalProperties": false,
        ]
        // Plain strings with "" for absent: structured outputs allow only 16 nullable fields, and these would exceed it.
        let action: [String: Any] = [
            "type": "object",
            "properties": [
                "kind": ["type": "string", "enum": ["none"] + ActionKind.allCases.map(\.rawValue)],
                "description": ["type": "string", "description": "What to do, in a few words, or empty"],
                "link": ["type": "string", "description": "URL copied from the email, or empty"],
                "deadline": ["type": "string", "description": "ISO-8601 date-time with UTC offset, or empty"],
            ],
            "required": ["kind", "description", "link", "deadline"],
            "additionalProperties": false,
        ]
        let properties: [String: Any] = [
            "is_job_related": ["type": "boolean"],
            "confidence": ["type": "number", "description": "0 to 1"],
            "recruiter": recruiter,
            "hiring_company": nullable("string", "End client, or \"undisclosed client\""),
            "job_title": nullable("string", "Normalised job title, e.g. Senior iOS Developer"),
            "location": nullable("string", "City/region, or Remote"),
            "work_mode": ["type": "string", "enum": WorkMode.allCases.map(\.rawValue)],
            "rate_or_salary": nullable("string", "Exactly as stated, e.g. $85/hr C2C or $150k–170k"),
            "event_type": ["type": "string", "enum": EventType.allCases.map(\.rawValue)],
            "interview_round": nullable("integer", "1 for the first interview/screen"),
            "meeting": ["anyOf": [meeting, ["type": "null"]], "description": "Concrete scheduled time, or null"],
            "summary": nullable("string", "One short sentence describing what this email says"),
            "role_fingerprint": nullable("string", "8–20 distinctive words about the role"),
            "action_required": action,
        ]
        return [
            "type": "object",
            "properties": properties,
            "required": Array(properties.keys).sorted(),
            "additionalProperties": false,
        ]
    }

    static let replySystemPrompt = """
    A job seeker was invited to an interview with no time fixed yet. You are given the recruiter's email(s) and then the job seeker's reply. \
    Decide what the reply does about the interview time.
    - outcome "confirmed": the reply agrees to one specific date and start time that the recruiter offered, or picks one inside a window the recruiter offered.
    - outcome "withdrawn": the reply declines the interview, cancels it, or asks for a different time.
    - outcome "unchanged": anything else, such as thanks, questions, several possible times, only a window of availability, \
    a time nobody offered when none was agreed before, or notice of a short delay.
    - start: only when confirmed, ISO-8601 with UTC offset, resolving relative dates against the Date header of the email that uses them. Otherwise empty.
    - end: ISO-8601 with UTC offset when an end time or duration is stated, otherwise empty.
    - platform: Zoom, Teams, Google Meet, Phone, Onsite… when stated, otherwise empty.
    - Never invent facts.
    """

    static var replySchema: [String: Any] {
        func text(_ description: String) -> [String: Any] { ["type": "string", "description": description] }
        let properties: [String: Any] = [
            "outcome": ["type": "string", "enum": ReplyCheck.Outcome.allCases.map(\.rawValue)],
            "start": text("ISO-8601 date-time with UTC offset, or empty"),
            "end": text("ISO-8601 date-time with UTC offset, or empty"),
            "platform": text("Meeting platform, or empty"),
        ]
        return [
            "type": "object",
            "properties": properties,
            "required": Array(properties.keys).sorted(),
            "additionalProperties": false,
        ]
    }

    static func requestBody(model: String, prompt: String, correction: String?, structured: Bool = true,
                            system: String = systemPrompt, schema: [String: Any] = outputSchema) throws -> Data {
        var content = prompt
        if let correction {
            content += "\n\nNote: a previous answer was rejected because \(correction). Reply again with valid values."
        }
        var body: [String: Any] = [
            "model": model,
            "max_tokens": 4_000,   // a ceiling that also covers thinking; answers are much shorter
            "system": system,
            "messages": [["role": "user", "content": content]],
        ]
        if structured {
            body["output_config"] = ["format": ["type": "json_schema", "schema": schema]]
        } else {
            body["system"] = system + "\n\nReply with ONE JSON object only (no prose, no code fences) matching this JSON schema:\n"
                + String(decoding: try JSONSerialization.data(withJSONObject: schema, options: [.sortedKeys]), as: UTF8.self)
        }
        return try JSONSerialization.data(withJSONObject: body)
    }

    static func parseResponse(_ data: Data, timeZone: TimeZone) throws -> Extraction {
        try ExtractionParser.parse(answerObject(data), timeZone: timeZone)
    }

    /// The JSON object Claude answered with, wherever in the response it put it.
    static func answerObject(_ data: Data) throws -> [String: Any] {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let content = obj["content"] as? [[String: Any]] else {
            throw ExtractionError.invalid("unexpected response shape")
        }
        switch obj["stop_reason"] as? String {
        case "max_tokens": throw ExtractionError.invalid("the answer was cut off (max_tokens)")
        case "refusal": throw ExtractionError.invalid("the model declined to answer")
        default: break
        }
        if let tool = content.first(where: { $0["type"] as? String == "tool_use" }),
           let input = tool["input"] as? [String: Any] {
            return input
        }
        let text = content.compactMap { $0["text"] as? String }.joined(separator: "\n")
        if let object = (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any] {
            return object
        }
        if let json = ExtractionParser.firstJSONObject(in: text) {
            guard let object = (try? JSONSerialization.jsonObject(with: json)) as? [String: Any] else {
                throw ExtractionError.invalid("not a JSON object")
            }
            return object
        }
        throw ExtractionError.noToolCall
    }

    static func apiMessage(_ body: String) -> String {
        struct E: Decodable { struct Inner: Decodable { let message: String? }; let error: Inner? }
        return (try? JSONDecoder().decode(E.self, from: Data(body.utf8)))?.error?.message ?? String(body.prefix(200))
    }
}
