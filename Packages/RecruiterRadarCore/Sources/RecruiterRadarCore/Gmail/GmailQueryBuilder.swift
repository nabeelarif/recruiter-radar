import Foundation

public enum GmailQueryBuilder {
    static let systemLabels: [String: String] = [
        "INBOX": "in:inbox", "SENT": "in:sent", "STARRED": "is:starred", "IMPORTANT": "is:important",
        "UNREAD": "is:unread", "SPAM": "in:spam", "TRASH": "in:trash",
        "CATEGORY_SOCIAL": "category:social", "CATEGORY_UPDATES": "category:updates",
        "CATEGORY_PROMOTIONS": "category:promotions", "CATEGORY_FORUMS": "category:forums",
        "CATEGORY_PERSONAL": "category:primary",
    ]

    public static func lookbackStart(months: Int, now: Date, calendar: Calendar = .current) -> Date {
        calendar.date(byAdding: .month, value: -max(1, months), to: now) ?? now
    }

    /// Everything worth looking at. Sent mail is left out; my replies come with their job thread.
    static let allMailClause = "-in:spam -in:trash -in:draft -in:sent"

    /// The part of the query that doesn't depend on time; used to detect config changes.
    public static func scopeClause(for account: GmailAccountConfig) -> String {
        if account.checkAllMail { return allMailClause }
        var clauses = account.labels.map(labelClause)
        if let extra = account.extraQuery { clauses.append("(\(extra))") }
        return clauses.count == 1 ? clauses[0] : "(" + clauses.joined(separator: " OR ") + ")"
    }

    /// Gmail `{a b c}` means OR. Broad on purpose: the local pre-filter and Claude do the precise work.
    public static let jobKeywordClause = "{" + [
        "recruiter", "recruiting", "recruitment", "hiring", "opportunity", "opportunities",
        "role", "position", "job", "jobs", "interview", "interviews", "candidate", "candidacy",
        "resume", "CV", "RTR", "\"right to represent\"", "\"right-to-represent\"", "salary", "\"full-time\"",
        "W2", "C2C", "offer", "onsite", "calendly", "\"zoom.us\"", "\"teams.microsoft.com\"", "\"meet.google.com\"",
        "from:linkedin.com", "from:indeed.com", "from:glassdoor.com", "from:dice.com", "from:greenhouse.io",
        "from:lever.co", "from:workday.com", "from:ashbyhq.com",
    ].joined(separator: " ") + "}"

    public static func scopeClause(for account: GmailAccountConfig, narrowToJobMail: Bool) -> String {
        narrowToJobMail ? scopeClause(for: account) + " " + jobKeywordClause : scopeClause(for: account)
    }

    public static func query(for account: GmailAccountConfig, after: Date, narrowToJobMail: Bool = false) -> String {
        "after:\(Int(after.timeIntervalSince1970)) \(scopeClause(for: account, narrowToJobMail: narrowToJobMail))"
    }

    static func labelClause(_ label: String) -> String {
        if let sys = systemLabels[label.uppercased()] { return sys }
        let needsQuotes = label.contains(where: { $0 == " " || $0 == "\"" || $0 == "(" || $0 == ")" })
        return needsQuotes ? "label:\"\(label.replacingOccurrences(of: "\"", with: ""))\"" : "label:\(label)"
    }

    /// Maps configured label names to Gmail label IDs for local filtering of History API results.
    public static func labelIDs(for account: GmailAccountConfig, available: [GmailLabel]) -> Set<String> {
        var ids = Set<String>()
        for name in account.labels {
            if let l = available.first(where: { $0.id.caseInsensitiveCompare(name) == .orderedSame || $0.name.caseInsensitiveCompare(name) == .orderedSame }) {
                ids.insert(l.id)
            } else if systemLabels[name.uppercased()] != nil {
                ids.insert(name.uppercased())
            }
        }
        return ids
    }
}
