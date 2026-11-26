import Foundation

/// Turns an email into the compact text sent to Claude: no quoted history, no tracking junk, bounded length.
public enum EmailPreparer {
    public static let maxBodyCharacters = 6_000

    public static func cleanBody(_ body: String) -> String {
        var lines: [String] = []
        for raw in body.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n") {
            let line = raw.trimmingCharacters(in: .whitespaces)
            // Stop at the start of quoted history.
            if line.range(of: #"^On .{3,200} wrote:$"#, options: .regularExpression) != nil { break }
            if line.hasPrefix("-----Original Message-----") || line.hasPrefix("________________________________") { break }
            if line.range(of: #"^From: .+"#, options: .regularExpression) != nil && lines.count > 3 { break }
            if line.hasPrefix(">") { continue }
            lines.append(line)
        }
        var text = lines.joined(separator: "\n")
        text = text.replacingOccurrences(of: #"https?://\S{120,}"#, with: "[long link]", options: .regularExpression)
        text = text.replacingOccurrences(of: #"\n{3,}"#, with: "\n\n", options: .regularExpression)
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public static func truncate(_ text: String, limit: Int = maxBodyCharacters) -> String {
        guard text.count > limit else { return text }
        // Keep most of the head (role details) and a little of the tail (signature: agency, phone).
        let head = text.prefix(Int(Double(limit) * 0.85))
        let tail = text.suffix(Int(Double(limit) * 0.12))
        return head + "\n[…truncated…]\n" + tail
    }

    public static func prompt(for m: EmailMessage, timeZone: TimeZone = .current) -> String {
        let body = truncate(cleanBody(m.bodyText ?? m.snippet))
        let iso = ISO8601DateFormatter()
        iso.timeZone = timeZone
        var parts = [
            "Account: \(m.account)",
            "From: \(m.from.name.map { "\($0) <\(m.from.email)>" } ?? m.from.email)",
        ]
        if let r = m.replyTo, r.email != m.from.email { parts.append("Reply-To: \(r.email)") }
        parts += [
            "Date: \(iso.string(from: m.date)) (user's time zone: \(timeZone.identifier))",
            "Subject: \(m.subject)",
        ]
        if m.hasCalendarInvite {
            parts.append("Calendar invite attached:\n\(String((m.calendarText ?? "").prefix(1_500)))")
        }
        parts.append("Body:\n\(body)")
        return parts.joined(separator: "\n")
    }
}
