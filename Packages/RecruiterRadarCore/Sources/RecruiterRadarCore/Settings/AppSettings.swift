import Foundation

/// Per-Gmail-account scan configuration. Tokens live in the Keychain, never here.
public struct GmailAccountConfig: Codable, Equatable, Hashable, Sendable, Identifiable {
    public var id: String { email }
    public private(set) var email: String
    /// Check all mail, including archived and filtered mail, instead of only `labels` and `extraQuery`.
    /// Gmail filters often move recruiter mail out of the Inbox, where an Inbox-only scan never sees it.
    public var checkAllMail: Bool
    /// Gmail label IDs/names to scan when `checkAllMail` is off. Defaults to INBOX.
    public var labels: [String]
    /// Optional extra Gmail search query (e.g. `from:linkedin.com OR subject:interview`).
    public var extraQuery: String?
    public var isEnabled: Bool

    /// `checkAllMail` left as nil means on, unless the labels or extra query were customised: that choice is kept.
    public init(email: String, labels: [String] = ["INBOX"], extraQuery: String? = nil, isEnabled: Bool = true,
                checkAllMail: Bool? = nil) {
        self.email = email.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        self.labels = Self.clean(labels)
        self.extraQuery = extraQuery.flatMap(Self.cleanQuery)
        self.isEnabled = isEnabled
        self.checkAllMail = checkAllMail ?? (self.labels == ["INBOX"] && self.extraQuery == nil)
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            email: try c.decode(String.self, forKey: .email),
            labels: try c.decodeIfPresent([String].self, forKey: .labels) ?? ["INBOX"],
            extraQuery: try c.decodeIfPresent(String.self, forKey: .extraQuery),
            isEnabled: try c.decodeIfPresent(Bool.self, forKey: .isEnabled) ?? true,
            checkAllMail: try c.decodeIfPresent(Bool.self, forKey: .checkAllMail)
        )
    }

    /// Trimmed, or nil when blank.
    public static func cleanQuery(_ query: String) -> String? {
        query.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
    }

    /// Trimmed, de-duplicated, never empty (falls back to INBOX).
    public static func clean(_ labels: [String]) -> [String] {
        var seen = Set<String>()
        let cleaned = labels
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && seen.insert($0).inserted }
        return cleaned.isEmpty ? ["INBOX"] : cleaned
    }
}

/// User-tunable settings. Non-secret; persisted via `SettingsStoring`.
public struct AppSettings: Codable, Equatable, Sendable {
    public static let defaultClaudeModel = "claude-sonnet-5-5"
    public static let lookbackRange = 1...12
    public static let syncIntervalRange = 5...1440

    public var lookbackMonths: Int
    /// Minutes between background syncs. 0 = timer off.
    public var syncIntervalMinutes: Int
    public var claudeModel: String
    public var followUpBusinessDays: Int
    public var goneQuietDays: Int
    public var notificationsEnabled: Bool
    /// Ask Gmail to return only mail matching job-related keywords (saves quota and download time).
    public var narrowToJobMail: Bool
    public var accounts: [GmailAccountConfig]

    public init(
        lookbackMonths: Int = 4,
        syncIntervalMinutes: Int = 30,
        claudeModel: String = AppSettings.defaultClaudeModel,
        followUpBusinessDays: Int = 5,
        goneQuietDays: Int = 21,
        notificationsEnabled: Bool = false,
        narrowToJobMail: Bool = true,
        accounts: [GmailAccountConfig] = []
    ) {
        self.lookbackMonths = lookbackMonths
        self.syncIntervalMinutes = syncIntervalMinutes
        self.claudeModel = claudeModel
        self.followUpBusinessDays = followUpBusinessDays
        self.goneQuietDays = goneQuietDays
        self.notificationsEnabled = notificationsEnabled
        self.narrowToJobMail = narrowToJobMail
        self.accounts = accounts
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = AppSettings()
        self.init(
            lookbackMonths: try c.decodeIfPresent(Int.self, forKey: .lookbackMonths) ?? d.lookbackMonths,
            syncIntervalMinutes: try c.decodeIfPresent(Int.self, forKey: .syncIntervalMinutes) ?? d.syncIntervalMinutes,
            claudeModel: try c.decodeIfPresent(String.self, forKey: .claudeModel) ?? d.claudeModel,
            followUpBusinessDays: try c.decodeIfPresent(Int.self, forKey: .followUpBusinessDays) ?? d.followUpBusinessDays,
            goneQuietDays: try c.decodeIfPresent(Int.self, forKey: .goneQuietDays) ?? d.goneQuietDays,
            notificationsEnabled: try c.decodeIfPresent(Bool.self, forKey: .notificationsEnabled) ?? d.notificationsEnabled,
            narrowToJobMail: try c.decodeIfPresent(Bool.self, forKey: .narrowToJobMail) ?? d.narrowToJobMail,
            accounts: try c.decodeIfPresent([GmailAccountConfig].self, forKey: .accounts) ?? d.accounts
        )
    }

    /// Returns a copy with every value forced into a sane range.
    public func validated() -> AppSettings {
        var v = self
        v.lookbackMonths = lookbackMonths.clamped(to: Self.lookbackRange)
        v.syncIntervalMinutes = syncIntervalMinutes <= 0 ? 0 : syncIntervalMinutes.clamped(to: Self.syncIntervalRange)
        let model = claudeModel.trimmingCharacters(in: .whitespacesAndNewlines)
        v.claudeModel = model.isEmpty ? Self.defaultClaudeModel : model
        v.followUpBusinessDays = followUpBusinessDays.clamped(to: 1...60)
        // N business days spans at least ceil(N * 7/5) calendar days; "gone quiet" must come after that.
        let minQuiet = Int((Double(v.followUpBusinessDays) * 7.0 / 5.0).rounded(.up))
        v.goneQuietDays = max(goneQuietDays.clamped(to: 1...365), minQuiet)
        var seen = Set<String>()
        v.accounts = accounts.filter { !$0.email.isEmpty && seen.insert($0.email).inserted }
        return v
    }
}

extension Comparable {
    func clamped(to range: ClosedRange<Self>) -> Self { min(max(self, range.lowerBound), range.upperBound) }
}
