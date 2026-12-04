import Foundation

public struct EmailAddress: Codable, Hashable, Sendable {
    public var name: String?
    public var email: String

    public init(name: String? = nil, email: String) {
        let n = name?.trimmingCharacters(in: CharacterSet(charactersIn: " \"'"))
        self.name = (n?.isEmpty ?? true) ? nil : n
        self.email = email.trimmingCharacters(in: CharacterSet(charactersIn: " <>")).lowercased()
    }

    /// Parses `"Jane Doe" <jane@x.com>`, `Jane <jane@x.com>`, or `jane@x.com`.
    public init(parsing raw: String) {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let lt = s.lastIndex(of: "<"), let gt = s.lastIndex(of: ">"), lt < gt {
            self.init(name: String(s[..<lt]), email: String(s[s.index(after: lt)..<gt]))
        } else {
            self.init(name: nil, email: s)
        }
    }

    public var domain: String { email.split(separator: "@").last.map(String.init) ?? "" }
    public var displayName: String { name ?? email }

    /// Splits a header like `A <a@x.com>, "Doe, B" <b@x.com>` respecting quotes.
    public static func list(_ header: String) -> [EmailAddress] {
        var out: [String] = []
        var cur = ""
        var inQuotes = false
        var depth = 0
        for ch in header {
            switch ch {
            case "\"": inQuotes.toggle(); cur.append(ch)
            case "<": depth += 1; cur.append(ch)
            case ">": depth -= 1; cur.append(ch)
            case "," where !inQuotes && depth == 0: out.append(cur); cur = ""
            default: cur.append(ch)
            }
        }
        out.append(cur)
        return out.map { $0.trimmingCharacters(in: .whitespaces) }.filter { $0.contains("@") }.map(EmailAddress.init(parsing:))
    }
}

/// Normalised email used everywhere above the Gmail layer.
public struct EmailMessage: Codable, Hashable, Sendable, Identifiable {
    public var id: String
    public var threadId: String
    public var account: String
    public var from: EmailAddress
    public var to: [EmailAddress]
    public var replyTo: EmailAddress?
    public var subject: String
    public var date: Date
    public var snippet: String
    public var labelIds: [String]
    public var bodyText: String?
    public var hasCalendarInvite: Bool
    public var calendarText: String?
    public var isBulk: Bool

    public init(id: String, threadId: String, account: String, from: EmailAddress, to: [EmailAddress] = [],
                replyTo: EmailAddress? = nil, subject: String, date: Date, snippet: String = "",
                labelIds: [String] = [], bodyText: String? = nil, hasCalendarInvite: Bool = false,
                calendarText: String? = nil, isBulk: Bool = false) {
        self.id = id; self.threadId = threadId; self.account = account; self.from = from; self.to = to
        self.replyTo = replyTo; self.subject = subject; self.date = date; self.snippet = snippet
        self.labelIds = labelIds; self.bodyText = bodyText; self.hasCalendarInvite = hasCalendarInvite
        self.calendarText = calendarText; self.isBulk = isBulk
    }

    public var isFromMe: Bool { labelIds.contains("SENT") || from.email == account }
    public var hasFullBody: Bool { bodyText != nil }
    /// Spam, binned or unsent: never worth storing.
    var isDiscarded: Bool { labelIds.contains { ["SPAM", "TRASH", "DRAFT"].contains($0) } }

    public var gmailURL: URL {
        var c = URLComponents(string: "https://mail.google.com/mail/")!
        c.queryItems = [URLQueryItem(name: "authuser", value: account)]
        return URL(string: c.string! + "#all/\(id)")!
    }
}

extension EmailMessage {
    public init(gmail m: GmailMessage, account: String) {
        let headers = m.payload?.headers ?? []
        func header(_ name: String) -> String? {
            headers.first { $0.name.caseInsensitiveCompare(name) == .orderedSame }?.value
        }
        let date: Date = {
            if let ms = m.internalDate.flatMap(Double.init) { return Date(timeIntervalSince1970: ms / 1000) }
            return header("Date").flatMap(Self.parseRFC2822) ?? Date(timeIntervalSince1970: 0)
        }()
        let walk = m.payload.map(MIMEWalker.walk) ?? MIMEWalker.Result()
        let body = walk.plain ?? walk.html.map(HTMLText.plainText)

        self.init(
            id: m.id,
            threadId: m.threadId,
            account: account.lowercased(),
            from: EmailAddress(parsing: header("From") ?? ""),
            to: EmailAddress.list((header("To") ?? "") + "," + (header("Cc") ?? "")),
            replyTo: header("Reply-To").map(EmailAddress.init(parsing:)),
            subject: header("Subject") ?? "",
            date: date,
            snippet: HTMLText.decodeEntities(m.snippet ?? ""),
            labelIds: m.labelIds ?? [],
            bodyText: body,
            hasCalendarInvite: walk.hasCalendar || (m.payload?.mimeType ?? "").contains("calendar"),
            calendarText: walk.calendar,
            isBulk: header("List-Unsubscribe") != nil
        )
    }

    static func parseRFC2822(_ s: String) -> Date? {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        let cleaned = s.replacingOccurrences(of: #"\s*\(.*\)$"#, with: "", options: .regularExpression)
        for fmt in ["EEE, d MMM yyyy HH:mm:ss Z", "d MMM yyyy HH:mm:ss Z", "EEE, d MMM yyyy HH:mm Z"] {
            f.dateFormat = fmt
            if let d = f.date(from: cleaned) { return d }
        }
        return nil
    }
}

enum MIMEWalker {
    struct Result {
        var plain: String?
        var html: String?
        /// The invite's text, when Gmail sent it with the message.
        var calendar: String?
        var hasCalendar = false
        /// Where to download invite files Gmail only points to.
        var calendarAttachmentIDs: [String] = []
    }

    static func walk(_ part: GmailPart) -> Result {
        var r = Result()
        visit(part, &r)
        return r
    }

    private static func visit(_ p: GmailPart, _ r: inout Result) {
        let type = (p.mimeType ?? "").lowercased()
        let name = (p.filename ?? "").lowercased()
        let isCalendar = type.hasPrefix("text/calendar") || type.hasPrefix("application/ics") || name.hasSuffix(".ics")
        let text = p.body?.data.flatMap { Data(base64URLEncoded: $0) }.map { String(decoding: $0, as: UTF8.self) }
        if isCalendar {
            r.hasCalendar = true
            if let text, !text.isEmpty {
                r.calendar = r.calendar ?? text
            } else if let id = p.body?.attachmentId {
                r.calendarAttachmentIDs.append(id)
            }
        } else if name.isEmpty, let text {
            if type.hasPrefix("text/plain"), r.plain == nil { r.plain = text }
            else if type.hasPrefix("text/html"), r.html == nil { r.html = text }
        }
        for child in p.parts ?? [] { visit(child, &r) }
    }
}

public enum HTMLText {
    public static func plainText(_ html: String) -> String {
        var s = html
        s = s.replacingOccurrences(of: #"(?is)<(script|style|head)[^>]*>.*?</\1>"#, with: "", options: .regularExpression)
        s = s.replacingOccurrences(of: #"(?i)<br\s*/?>"#, with: "\n", options: .regularExpression)
        s = s.replacingOccurrences(of: #"(?i)</(p|div|tr|li|h[1-6]|table)>"#, with: "\n", options: .regularExpression)
        s = s.replacingOccurrences(of: #"(?s)<[^>]+>"#, with: "", options: .regularExpression)
        s = decodeEntities(s)
        s = s.replacingOccurrences(of: #"[ \t\u{00A0}]+"#, with: " ", options: .regularExpression)
        s = s.replacingOccurrences(of: #"\n\s*\n+"#, with: "\n\n", options: .regularExpression)
        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public static func decodeEntities(_ s: String) -> String {
        var out = s
        for (k, v) in ["&nbsp;": " ", "&amp;": "&", "&lt;": "<", "&gt;": ">", "&quot;": "\"", "&#39;": "'", "&apos;": "'", "&#x27;": "'"] {
            out = out.replacingOccurrences(of: k, with: v)
        }
        // Numeric entities
        let regex = try! NSRegularExpression(pattern: "&#(\\d+);")
        let ns = out as NSString
        var result = ""
        var last = 0
        for m in regex.matches(in: out, range: NSRange(location: 0, length: ns.length)) {
            result += ns.substring(with: NSRange(location: last, length: m.range.location - last))
            if let code = Int(ns.substring(with: m.range(at: 1))), let u = UnicodeScalar(code) {
                result.unicodeScalars.append(u)
            }
            last = m.range.location + m.range.length
        }
        result += ns.substring(from: last)
        return result
    }
}
