import Foundation
import Testing
@testable import RecruiterRadarCore

@Suite("AppSettings")
struct AppSettingsTests {
    @Test func defaultsMatchSpec() {
        let s = AppSettings()
        #expect(s.lookbackMonths == 4)
        #expect(s.syncIntervalMinutes == 30)
        #expect(s.followUpBusinessDays == 5)
        #expect(s.goneQuietDays == 21)
        #expect(s.notificationsEnabled == false)
        #expect(s.accounts.isEmpty)
        #expect(!s.claudeModel.isEmpty)
    }

    @Test(arguments: [(0, 1), (-5, 1), (3, 3), (6, 6), (12, 12), (40, 12)])
    func lookbackIsClamped(input: Int, expected: Int) {
        var s = AppSettings()
        s.lookbackMonths = input
        #expect(s.validated().lookbackMonths == expected)
    }

    @Test func syncIntervalZeroMeansOffAndOthersAreClamped() {
        var s = AppSettings()
        s.syncIntervalMinutes = 0
        #expect(s.validated().syncIntervalMinutes == 0)
        s.syncIntervalMinutes = 1
        #expect(s.validated().syncIntervalMinutes == 5)
        s.syncIntervalMinutes = 99_999
        #expect(s.validated().syncIntervalMinutes == 1440)
    }

    @Test func goneQuietIsNeverShorterThanFollowUp() {
        var s = AppSettings()
        s.followUpBusinessDays = 10
        s.goneQuietDays = 3
        let v = s.validated()
        #expect(v.goneQuietDays >= 14) // 10 business days ≈ 14 calendar days
    }

    @Test func blankModelFallsBackToDefault() {
        var s = AppSettings()
        s.claudeModel = "   "
        #expect(s.validated().claudeModel == AppSettings.defaultClaudeModel)
    }

    @Test func decodingOldPayloadFillsMissingKeysWithDefaults() throws {
        let json = #"{"lookbackMonths": 6}"#.data(using: .utf8)!
        let s = try JSONDecoder().decode(AppSettings.self, from: json)
        #expect(s.lookbackMonths == 6)
        #expect(s.followUpBusinessDays == 5)
        #expect(s.goneQuietDays == 21)
    }

    @Test func roundTripsThroughJSON() throws {
        var s = AppSettings()
        s.lookbackMonths = 5
        s.accounts = [GmailAccountConfig(email: "a@gmail.com", labels: ["INBOX", "Jobs"], extraQuery: "from:linkedin.com")]
        let data = try JSONEncoder().encode(s)
        let back = try JSONDecoder().decode(AppSettings.self, from: data)
        #expect(back == s)
    }
}

@Suite("GmailAccountConfig")
struct GmailAccountConfigTests {
    @Test func defaultsToInbox() {
        let a = GmailAccountConfig(email: "x@gmail.com")
        #expect(a.labels == ["INBOX"])
        #expect(a.extraQuery == nil)
        #expect(a.isEnabled)
    }

    @Test func emailIsNormalised() {
        let a = GmailAccountConfig(email: "  Jane@Example.COM ")
        #expect(a.email == "jane@example.com")
        #expect(a.id == "jane@example.com")
    }

    @Test func emptyLabelsAndBlankQueryAreCleanedUp() {
        let a = GmailAccountConfig(email: "x@gmail.com", labels: [" ", "Jobs", "Jobs"], extraQuery: "  ")
        #expect(a.labels == ["Jobs"])
        #expect(a.extraQuery == nil)
        let b = GmailAccountConfig(email: "x@gmail.com", labels: [])
        #expect(b.labels == ["INBOX"])
    }
}

@Suite("Settings stores")
struct SettingsStoreTests {
    @Test func userDefaultsStoreRoundTrips() throws {
        let suite = "rr.tests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = UserDefaultsSettingsStore(defaults: defaults)

        #expect(store.load() == AppSettings())   // empty → defaults
        var s = AppSettings()
        s.lookbackMonths = 3
        s.accounts = [GmailAccountConfig(email: "b@gmail.com")]
        try store.save(s)
        #expect(store.load() == s)
    }

    @Test func storeSavesValidatedSettings() throws {
        let suite = "rr.tests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = UserDefaultsSettingsStore(defaults: defaults)
        var s = AppSettings()
        s.lookbackMonths = 99
        try store.save(s)
        #expect(store.load().lookbackMonths == 12)
    }

    @Test func resetClearsStoredSettings() throws {
        let suite = "rr.tests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = UserDefaultsSettingsStore(defaults: defaults)
        var s = AppSettings(); s.lookbackMonths = 6
        try store.save(s)
        store.reset()
        #expect(store.load() == AppSettings())
    }
}
