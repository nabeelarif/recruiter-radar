import Foundation

public struct PrefilterResult: Equatable, Sendable {
    public let isCandidate: Bool
    public let score: Int
    public let reasons: [String]

    public init(isCandidate: Bool, score: Int, reasons: [String]) {
        self.isCandidate = isCandidate; self.score = score; self.reasons = reasons
    }
}

/// Cheap, local, deterministic first pass. Only candidates ever leave the machine (to Claude).
/// Tuned to be generous: a false positive costs one API call, a false negative loses an opportunity.
public enum PreFilter {
    /// Bump when rules change so previously rejected mail is re-evaluated (locally, for free).
    /// 2: Google's "Invitation from an unknown sender" invites, and mail from people who've sent job mail before.
    /// 3: Plain "resume", "profiles", "requirement" and "architect", for agencies asking whether you have someone for a role.
    public static let version = 3
    public static let threshold = 3

    static let linkedInMessageSenders: Set<String> = [
        "inmail-hit-reply", "hit-reply", "messages-noreply", "messaging-digest-noreply", "inmail",
    ]
    static let linkedInNoiseSenders: Set<String> = [
        "jobalerts-noreply", "jobs-listings", "notifications-noreply", "news", "editors-noreply",
        "invitations", "updates-noreply", "linkedin", "member", "groups-noreply", "learning",
    ]
    static let atsDomains = [
        "greenhouse.io", "greenhouse-mail.io", "lever.co", "myworkday.com", "workday.com",
        "ashbyhq.com", "smartrecruiters.com", "icims.com", "jobvite.com", "bamboohr.com", "successfactors.com",
        "taleo.net", "workablemail.com", "workable.com", "recruitee.com", "teamtailor.com",
    ]
    /// An applicant tracking system's domain or any subdomain of it.
    static func isATSDomain(_ domain: String) -> Bool {
        atsDomains.contains { domain == $0 || domain.hasSuffix("." + $0) }
    }
    static let personalDomains: Set<String> = ["gmail.com", "outlook.com", "hotmail.com", "yahoo.com", "icloud.com", "live.com"]

    /// (pattern, weight). Matched case-insensitively with word boundaries.
    static let strongSignals: [(String, Int)] = [
        ("recruiter", 3), ("recruiting", 3), ("talent acquisition", 3), ("right to represent", 4), ("rtr", 4),
        ("interview", 3), ("interviews", 3), ("phone screen", 3), ("screening call", 3), ("technical round", 3),
        ("job opportunity", 3), ("opportunity", 2), ("opportunities", 2), ("position", 2), ("role", 2), ("roles", 1),
        ("job description", 3), ("jd", 2), ("your profile", 2), ("your background", 2), ("your resume", 3), ("updated resume", 3),
        ("c2c", 3), ("w2", 2), ("1099", 2), ("per hour", 2), ("/hr", 2), ("contract to hire", 3), ("full-time", 1),
        ("hiring", 2), ("submission", 2), ("submitted", 1), ("your application", 3), ("offer letter", 4), ("job offer", 4),
        ("next steps", 2), ("calendly.com", 3), ("zoom.us", 2), ("teams.microsoft.com", 2), ("meet.google.com", 2),
        ("inmail", 3), ("candidate", 2), ("candidacy", 3), ("move forward", 2), ("hiring manager", 3),
        ("ios developer", 2), ("ios engineer", 2), ("mobile developer", 2), ("swift", 1), ("swiftui", 1),
        // Agencies asking whether you have someone for a role ("any potential architect profiles? reply with resume").
        ("resume", 2), ("profiles", 2), ("requirement", 2), ("architect", 1),
    ]
    static let noiseSignals: [(String, Int)] = [
        ("receipt", -4), ("invoice", -4), ("your order", -4), ("payment", -3), ("security alert", -6),
        ("verification code", -6), ("password", -4), ("sign-in", -3), ("sign in attempt", -5), ("subscription", -2),
        ("newsletter", -3), ("webinar", -3), ("% off", -4), ("sale", -2), ("shipped", -4), ("delivery", -2),
        ("jobs for you", -5), ("new jobs", -5), ("job alert", -5), ("jobs similar", -4), ("is hiring", -2),
        ("people you may know", -5), ("viewed your profile", -2), ("congratulate", -3),
    ]

    /// Recognised from the subject too: the headers-only download doesn't always show an attached invite.
    static func isCalendarInvite(_ m: EmailMessage) -> Bool {
        let subject = m.subject.lowercased()
        return m.hasCalendarInvite || m.from.email.hasPrefix("calendar-notification")
            || ["invitation:", "invitation from an unknown sender:", "updated invitation", "new event:"].contains(where: subject.hasPrefix)
    }

    /// An address that belongs to one person, so an earlier job email from it says something about the next one.
    /// Shared and automated senders (LinkedIn, applicant tracking systems, no-reply) send all sorts of mail.
    static func isPersonSender(_ address: EmailAddress) -> Bool {
        !OpportunityMatcher.isAutomated(address.email) && !address.domain.hasSuffix("linkedin.com") && !isATSDomain(address.domain)
    }

    /// `jobSenders`: people who have already sent job mail to this account.
    public static func evaluate(_ m: EmailMessage, jobThreads: Set<String> = [], jobSenders: Set<String> = []) -> PrefilterResult {
        var score = 0
        var reasons: [String] = []
        func add(_ n: Int, _ why: String) { score += n; reasons.append("\(n > 0 ? "+" : "")\(n) \(why)") }

        if m.isFromMe {
            return PrefilterResult(isCandidate: false, score: 0, reasons: ["sent by me (kept for thread context)"])
        }
        if jobThreads.contains(m.threadId) {
            add(10, "reply in a job thread")
        }

        // Their calendar invite or "does Friday work?" often has none of the keywords below.
        if jobSenders.contains(m.from.email) {
            add(6, "sender of earlier job mail")
        }

        let domain = m.from.domain
        let local = m.from.email.split(separator: "@").first.map(String.init) ?? ""
        let subject = m.subject.lowercased()
        let text = [m.subject, m.snippet, String((m.bodyText ?? "").prefix(4_000)), m.from.name ?? ""]
            .joined(separator: "\n").lowercased()

        var isLinkedInMessage = false
        if domain.hasSuffix("linkedin.com") {
            if linkedInMessageSenders.contains(local) || subject.contains("inmail") || subject.contains("sent you a message") || subject.contains("new message") {
                isLinkedInMessage = true
                add(6, "LinkedIn message")
            } else if local.hasPrefix("jobs-noreply") && subject.contains("application") {
                add(3, "LinkedIn application update")
            } else if linkedInNoiseSenders.contains(local) || local.hasPrefix("jobs") {
                add(-6, "LinkedIn alert/notification")
            }
        }
        let isATS = isATSDomain(domain)
        if isATS {
            add(4, "applicant tracking system")
        }
        if isCalendarInvite(m) { add(2, "calendar invite") }
        if !personalDomains.contains(domain), ["staff", "talent", "recruit", "hire", "careers", "consult", "infotech", "search"].contains(where: domain.contains) {
            add(2, "staffing-style domain")
        }

        var signalTotal = 0
        for (pattern, weight) in strongSignals where matches(pattern, in: text) {
            let w = matches(pattern, in: subject) ? weight + 1 : weight
            signalTotal += w
            reasons.append("+\(w) “\(pattern)”")
        }
        score += min(signalTotal, 12)   // many keywords shouldn't swamp the negatives

        for (pattern, weight) in noiseSignals where matches(pattern, in: subject) || matches(pattern, in: m.snippet.lowercased()) {
            add(weight, "“\(pattern)”")
        }
        if m.isBulk, !isATS, !isLinkedInMessage {
            add(-3, "bulk mail")
        }
        if m.labelIds.contains("CATEGORY_PROMOTIONS") { add(-3, "Promotions tab") }

        return PrefilterResult(isCandidate: score >= threshold, score: score, reasons: reasons)
    }

    private static let regexCache = RegexCache()

    static func matches(_ pattern: String, in text: String) -> Bool {
        regexCache.regex(for: pattern).firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
    }
}

final class RegexCache: @unchecked Sendable {
    private let lock = NSLock()
    private var cache: [String: NSRegularExpression] = [:]
    func regex(for pattern: String) -> NSRegularExpression {
        lock.withLock {
            if let r = cache[pattern] { return r }
            let escaped = NSRegularExpression.escapedPattern(for: pattern)
            // Word boundaries only where the pattern starts/ends with a word character.
            let lead = pattern.first.map { $0.isLetter || $0.isNumber } == true ? "\\b" : ""
            let tail = pattern.last.map { $0.isLetter || $0.isNumber } == true ? "\\b" : ""
            let r = try! NSRegularExpression(pattern: lead + escaped + tail, options: [.caseInsensitive])
            cache[pattern] = r
            return r
        }
    }
}
