import Foundation

public enum ExtractionError: Error, Equatable, Sendable, LocalizedError {
    case invalid(String)
    case noToolCall
    case missingAPIKey
    case api(status: Int, message: String)

    /// Errors that mean the setup is wrong (bad key, model name) — retrying each email won't help.
    /// A 400 can also be caused by one email, so the pipeline judges those separately.
    public var isConfigurationError: Bool {
        switch self {
        case .missingAPIKey: true
        case .api(let status, _): [401, 403, 404].contains(status)
        default: false
        }
    }

    public var errorDescription: String? {
        switch self {
        case .invalid(let why): "Claude returned invalid data: \(why)"
        case .noToolCall: "Claude didn't return a JSON object."
        case .missingAPIKey: "Add your Anthropic API key in Settings → API Keys."
        case .api(let s, let m): "Anthropic API error \(s): \(m)"
        }
    }
}

/// Strictly validates the JSON object Claude produced. Lenient on cosmetics, strict on meaning.
public enum ExtractionParser {
    public static func parse(_ data: Data, timeZone: TimeZone = .current) throws -> Extraction {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw ExtractionError.invalid("not a JSON object")
        }
        return try parse(obj, timeZone: timeZone)
    }

    /// Pulls the first top-level `{…}` out of free text (fallback when a model replies in prose).
    public static func firstJSONObject(in text: String) -> Data? {
        guard let start = text.firstIndex(of: "{") else { return nil }
        var depth = 0
        var inString = false
        var escaped = false
        for i in text[start...].indices {
            let c = text[i]
            if inString {
                if escaped { escaped = false } else if c == "\\" { escaped = true } else if c == "\"" { inString = false }
                continue
            }
            switch c {
            case "\"": inString = true
            case "{": depth += 1
            case "}":
                depth -= 1
                if depth == 0 { return Data(text[start...i].utf8) }
            default: break
            }
        }
        return nil
    }

    public static func parse(_ o: [String: Any], timeZone: TimeZone = .current) throws -> Extraction {
        guard let isJob = o["is_job_related"] as? Bool else {
            throw ExtractionError.invalid("is_job_related must be a boolean")
        }
        guard isJob else { return .notJobRelated }

        let rawEvent = (string(o["event_type"]) ?? "").lowercased().replacingOccurrences(of: " ", with: "_")
        guard let event = EventType(rawValue: rawEvent) else {
            throw ExtractionError.invalid("event_type '\(rawEvent)' is not one of \(EventType.allCases.map(\.rawValue).joined(separator: ", "))")
        }

        var e = Extraction(isJobRelated: true, eventType: event)
        if let c = o["confidence"] as? Double {
            guard (0...1).contains(c) else { throw ExtractionError.invalid("confidence must be between 0 and 1") }
            e.confidence = c
        }

        let recruiter = o["recruiter"] as? [String: Any] ?? [:]
        e.recruiterName = string(recruiter["name"])
        e.recruiterEmail = string(recruiter["email"])?.lowercased()
        if let email = e.recruiterEmail, !email.contains("@") { e.recruiterEmail = nil }
        e.agency = string(recruiter["agency"])

        if let company = string(o["hiring_company"]) {
            if isUndisclosed(company) { e.isUndisclosedClient = true } else { e.company = company }
        }
        if o["is_undisclosed_client"] as? Bool == true { e.isUndisclosedClient = true; e.company = nil }

        e.jobTitle = string(o["job_title"])
        e.location = string(o["location"])
        e.workMode = WorkMode(rawValue: (string(o["work_mode"]) ?? "unknown").lowercased().replacingOccurrences(of: "on-site", with: "onsite")) ?? .unknown
        e.compensation = string(o["rate_or_salary"])
        e.summary = string(o["summary"])
        e.roleFingerprint = string(o["role_fingerprint"])
        e.action = action(o["action_required"], timeZone: timeZone)
        e.version = Extraction.currentVersion

        if let round = o["interview_round"] as? Int {
            guard (1...20).contains(round) else { throw ExtractionError.invalid("interview_round must be 1–20") }
            e.interviewRound = round
        } else if let roundString = string(o["interview_round"]), let round = Int(roundString) {
            e.interviewRound = round
        }

        if let m = o["meeting"] as? [String: Any], let startString = string(m["start"]) {
            guard let start = parseDate(startString, timeZone: timeZone) else {
                throw ExtractionError.invalid("meeting.start '\(startString)' is not an ISO-8601 date-time")
            }
            let end = string(m["end"]).flatMap { parseDate($0, timeZone: timeZone) }
            e.meeting = Meeting(start: start, end: end, platform: string(m["platform"]), joinURL: string(m["join_url"]))
        }
        if [.interviewInvitation, .interviewScheduled, .interviewCompleted].contains(event), e.interviewRound == nil {
            e.interviewRound = 1
        }
        return e
    }

    /// `notBefore`: when the invitation arrived. An agreed time earlier than that is a wrong date.
    static func parseReplyCheck(_ o: [String: Any], notBefore: Date, timeZone: TimeZone) throws -> ReplyCheck {
        let raw = (string(o["outcome"]) ?? "").lowercased()
        guard let outcome = ReplyCheck.Outcome(rawValue: raw) else {
            throw ExtractionError.invalid("outcome '\(raw)' is not one of \(ReplyCheck.Outcome.allCases.map(\.rawValue).joined(separator: ", "))")
        }
        guard outcome == .confirmed else { return ReplyCheck(outcome: outcome) }
        guard let start = string(o["start"]).flatMap({ parseDate($0, timeZone: timeZone) }), start >= notBefore else {
            throw ExtractionError.invalid("a confirmed time needs an ISO-8601 start after the invitation was sent")
        }
        let end = string(o["end"]).flatMap { parseDate($0, timeZone: timeZone) }.flatMap { $0 > start ? $0 : nil }
        return ReplyCheck(outcome: outcome, meeting: Meeting(start: start, end: end, platform: string(o["platform"])))
    }

    /// nil when nothing is asked. Lenient on the details: a request with a bad link or date is still a request.
    static func action(_ v: Any?, timeZone: TimeZone) -> ActionRequest? {
        guard let a = v as? [String: Any], let raw = string(a["kind"])?.lowercased() else { return nil }
        let link = string(a["link"]).flatMap { isWebLink($0) ? $0 : nil }
        let deadline = string(a["deadline"]).flatMap { parseDeadline($0, timeZone: timeZone) }
        return ActionRequest(kind: ActionKind(rawValue: raw) ?? .other, detail: string(a["description"]),
                             link: link, deadline: deadline)
    }

    /// Links come from email text, so nothing but http(s) may be opened.
    static func isWebLink(_ s: String) -> Bool {
        guard let url = URL(string: s), let scheme = url.scheme?.lowercased(), url.host()?.isEmpty == false else { return false }
        return scheme == "https" || scheme == "http"
    }

    /// A date with no time means by the end of that day.
    static func parseDeadline(_ s: String, timeZone: TimeZone) -> Date? {
        parseDate(s.count == 10 ? s + "T23:59" : s, timeZone: timeZone)
    }

    static func isUndisclosed(_ s: String) -> Bool {
        let l = s.lowercased()
        return ["undisclosed", "confidential", "not disclosed", "unnamed", "our client", "a client", "stealth"].contains(where: l.contains)
    }

    /// Treats "", "null", "n/a", "unknown" as absent.
    static func string(_ v: Any?) -> String? {
        guard let s = (v as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !s.isEmpty else {
            if let n = v as? NSNumber { return n.stringValue }
            return nil
        }
        return ["null", "none", "n/a", "na", "unknown", "not mentioned", "not specified"].contains(s.lowercased()) ? nil : s
    }

    /// Accepts full ISO-8601 with offset, or local date-times (interpreted in `timeZone`).
    static func parseDate(_ s: String, timeZone: TimeZone) -> Date? {
        let iso = ISO8601DateFormatter()
        for opts: ISO8601DateFormatter.Options in [[.withInternetDateTime], [.withInternetDateTime, .withFractionalSeconds]] {
            iso.formatOptions = opts
            if let d = iso.date(from: s) { return d }
        }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = timeZone
        for fmt in ["yyyy-MM-dd'T'HH:mm:ss", "yyyy-MM-dd'T'HH:mm", "yyyy-MM-dd HH:mm"] {
            f.dateFormat = fmt
            if let d = f.date(from: s) { return d }
        }
        return nil
    }
}
