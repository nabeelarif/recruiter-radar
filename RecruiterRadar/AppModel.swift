import AppKit
import Foundation
import Observation
import RecruiterRadarCore

enum AccountStatus: Equatable {
    case idle
    case syncing(String)
    case ok(Date)
    case error(String)
    case needsSignIn

    var isSyncing: Bool { if case .syncing = self { return true }; return false }
}

/// App-wide state shared by every window and the Settings scene.
@MainActor
@Observable
final class AppModel {
    var settings: AppSettings {
        didSet {
            guard settings != oldValue else { return }
            persist()
            if settings.syncIntervalMinutes != oldValue.syncIntervalMinutes { scheduleTimer() }
            if settings.notificationsEnabled && !oldValue.notificationsEnabled {
                Task { await enableNotifications() }
            } else if !settings.notificationsEnabled && oldValue.notificationsEnabled {
                notifications.clearAll()
            }
        }
    }
    var lastError: String?
    var accountStatus: [String: AccountStatus] = [:]
    var messageCounts: [String: Int] = [:]
    var recentMessages: [EmailMessage] = []
    var isSigningIn = false
    private(set) var secretsRevision = 0

    var isSyncing: Bool { accountStatus.values.contains { $0.isSyncing } }
    var isGoogleConfigured: Bool { hasSecret(.oauthClientID) && hasSecret(.oauthClientSecret) }

    @ObservationIgnored let secrets: any SecretStore
    @ObservationIgnored private let settingsStore: any SettingsStoring
    @ObservationIgnored private(set) var store: RadarStore?
    @ObservationIgnored private var tokens: TokenProvider!
    @ObservationIgnored private var engine: SyncEngine?
    @ObservationIgnored private var timerTask: Task<Void, Never>?
    @ObservationIgnored private var signInTask: Task<Void, Never>?
    @ObservationIgnored private var started = false
    @ObservationIgnored private let budgets = BudgetRegistry()
    @ObservationIgnored private let notifications = NotificationService()
    var notificationsDenied = false
    @ObservationIgnored private var retryTasks: [String: Task<Void, Never>] = [:]
    /// When an account's sync is paused for Gmail quota, when it resumes.
    var quotaPausedUntil: [String: Date] = [:]
    var jobMessages: [ExtractedMessage] = []
    var opportunities: [Opportunity] = []
    var followUp: [String: FollowUpStatus] = [:]
    var duplicateGroups: [DuplicateGroup] = []
    var upcomingInterviews: [UpcomingInterview] = []
    var processingStats: [String: RadarStore.ProcessingStats] = [:]
    @ObservationIgnored private var makeClient: (@Sendable (String) -> GmailClient)?
    @ObservationIgnored private var pipeline: (model: String, pipeline: ExtractionPipeline)?

    /// `--demo`: fictional data, in-memory store, no Gmail/Claude calls, nothing touches the real Keychain or settings.
    @ObservationIgnored let isDemo: Bool

    static func launch(arguments: [String] = CommandLine.arguments) -> AppModel {
        guard arguments.contains("--demo") else { return AppModel() }
        let defaults = UserDefaults(suiteName: "rr.demo")!
        defaults.removePersistentDomain(forName: "rr.demo")
        let secrets = InMemorySecretStore([.oauthClientID: "demo-client.apps.googleusercontent.com",
                                           .oauthClientSecret: "demo", .anthropicAPIKey: "demo"])
        return AppModel(settingsStore: UserDefaultsSettingsStore(defaults: defaults), secrets: secrets, inMemoryStore: true, isDemo: true)
    }

    init(settingsStore: any SettingsStoring = UserDefaultsSettingsStore(),
         secrets: any SecretStore = KeychainSecretStore(),
         inMemoryStore: Bool = false,
         isDemo: Bool = false) {
        self.isDemo = isDemo
        self.settingsStore = settingsStore
        self.secrets = secrets
        self.settings = settingsStore.load()

        let secretsRef = secrets
        let http = URLSessionHTTPClient()
        self.tokens = TokenProvider(secrets: secretsRef, http: http, config: { try GoogleOAuthConfig.load(from: secretsRef) })
        do {
            let store = inMemoryStore ? try RadarStore.make(inMemory: true) : try RadarStore.make(url: try RadarStore.defaultURL())
            self.store = store
            let tokens = self.tokens!
            let budgets = self.budgets
            let makeClient: @Sendable (String) -> GmailClient = { account in
                GmailClient(account: account, http: http, tokens: tokens, budget: budgets.budget(for: account))
            }
            self.makeClient = makeClient
            self.engine = SyncEngine(store: store, makeClient: makeClient)
        } catch {
            lastError = "Couldn't open the local database: \(error.localizedDescription)"
        }
    }

    // MARK: Lifecycle

    func start() async {
        guard !started else { return }
        started = true
        if isDemo {
            await startDemo()
            return
        }
        await refreshFromStore()
        scheduleTimer()
        await syncAll()
    }

    private func scheduleTimer() {
        timerTask?.cancel()
        let minutes = settings.syncIntervalMinutes
        guard minutes > 0 else { return }
        timerTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(minutes * 60))
                guard !Task.isCancelled else { return }
                await self?.syncAll()
            }
        }
    }

    // MARK: Sync

    private func startDemo() async {
        guard let store else { return }
        settings.accounts = DemoData.accounts.map { GmailAccountConfig(email: $0) }
        do { try await DemoData.seed(store) } catch { lastError = "Demo data: \(error)" }
        for a in DemoData.accounts { accountStatus[a] = .ok(.now.addingTimeInterval(-120)) }
        await refreshFromStore()
    }

    func syncAll() async {
        if isDemo { return }
        await withTaskGroup(of: Void.self) { group in
            for account in settings.accounts where account.isEnabled {
                group.addTask { await self.sync(account) }
            }
        }
    }

    func sync(_ account: GmailAccountConfig) async {
        guard !isDemo, let engine else { return }
        if accountStatus[account.email]?.isSyncing == true { return }
        retryTasks[account.email]?.cancel()
        accountStatus[account.email] = .syncing("Starting…")
        let email = account.email
        await budgets.budget(for: email).setOnPause { until in
            Task { @MainActor [weak self] in self?.quotaPaused(email, until: until) }
        }
        do {
            _ = try await engine.sync(account: account, lookbackMonths: settings.lookbackMonths,
                                      narrowToJobMail: settings.narrowToJobMail) { progress in
                Task { @MainActor [weak self] in self?.apply(progress) }
            }
            accountStatus[email] = .ok(.now)
            await analyze(email)
        } catch OAuthError.reauthorizationRequired {
            accountStatus[email] = .needsSignIn
        } catch let error as HTTPError where error.isRateLimit {
            // Everything fetched so far is saved; the next run resumes where this one stopped.
            let at = Date.now.addingTimeInterval(5 * 60)
            accountStatus[email] = .error("Gmail rate limit — retrying at \(at.formatted(date: .omitted, time: .shortened))")
            scheduleRetry(email, at: at)
        } catch {
            accountStatus[email] = .error(error.localizedDescription)
        }
        quotaPausedUntil[email] = nil
        await refreshFromStore()
    }

    private func apply(_ p: SyncProgress) {
        guard accountStatus[p.account]?.isSyncing == true else { return }
        if let until = quotaPausedUntil[p.account], until > .now { return }
        switch p.phase {
        case .listing:
            accountStatus[p.account] = .syncing("Checking for new mail…")
        case .fetching(let done, let total):
            // ~20 quota units per message at 5,000 units/min ≈ 250 messages/min.
            let minutesLeft = Int((Double(total - done) / 250).rounded(.up))
            let eta = minutesLeft > 1 ? " · ~\(minutesLeft) min left" : ""
            accountStatus[p.account] = .syncing("Fetching \(done) of \(total)\(eta)")
        default:
            break
        }
    }

    /// Pre-filter + Claude extraction for anything new in this account.
    func analyze(_ email: String) async {
        guard let store, let makeClient else { return }
        guard hasSecret(.anthropicAPIKey) else {
            await refreshFromStore()
            return
        }
        let model = settings.claudeModel
        if pipeline?.model != model {
            let secrets = self.secrets
            let extractor = ClaudeExtractor(apiKey: { try secrets.get(.anthropicAPIKey) }, model: model)
            pipeline = (model, ExtractionPipeline(store: store, makeClient: makeClient, extractor: extractor, model: model))
        }
        guard let pipeline = pipeline?.pipeline else { return }
        accountStatus[email] = .syncing("Screening new mail…")
        do {
            var summary = try await pipeline.run(account: email) { p in
                Task { @MainActor [weak self] in self?.apply(p) }
            }
            if summary.backfilledMessages > 0 {
                // Thread backfill found recruiter replies the inbox query missed: screen/analyse them too.
                summary = try await pipeline.run(account: email) { p in
                    Task { @MainActor [weak self] in self?.apply(p) }
                }
            }
            accountStatus[email] = summary.failed > 0
                ? .error("\(summary.failed) email(s) couldn't be analysed — will retry next sync")
                : .ok(.now)
        } catch OAuthError.reauthorizationRequired {
            accountStatus[email] = .needsSignIn
        } catch {
            accountStatus[email] = .error(error.localizedDescription)
        }
        await refreshFromStore()
    }

    func analyzeAll() async {
        for a in settings.accounts where a.isEnabled { await analyze(a.email) }
    }

    private func apply(_ p: PipelineProgress) {
        guard accountStatus[p.account]?.isSyncing == true else { return }
        if let until = quotaPausedUntil[p.account], until > .now { return }
        switch p.phase {
        case .filtering: accountStatus[p.account] = .syncing("Screening new mail…")
        case .downloading(let d, let t): accountStatus[p.account] = .syncing("Downloading \(d) of \(t)…")
        case .analyzing(let d, let t): accountStatus[p.account] = .syncing("Analyzing \(d) of \(t) with Claude…")
        case .finished: break
        }
    }

    // MARK: Opportunities

    func rebuildOpportunities() async {
        guard let store else { return }
        guard let items = try? await store.opportunityItems(), let decisions = try? await store.decisions() else { return }
        let s = settings
        let result = await Task.detached(priority: .userInitiated) {
            let opps = OpportunityBuilder.build(items, decisions: decisions)
            let now = Date.now
            var status: [String: FollowUpStatus] = [:]
            for o in opps {
                status[o.id] = FollowUpRules.status(o, now: now, followUpBusinessDays: s.followUpBusinessDays, goneQuietDays: s.goneQuietDays)
            }
            return (opps, status, DuplicateDetector.groups(opps, decisions: decisions), FollowUpRules.upcomingInterviews(opps, now: now))
        }.value
        opportunities = result.0
        followUp = result.1
        duplicateGroups = result.2
        upcomingInterviews = result.3
        if settings.notificationsEnabled {
            await notifications.deliver(opportunities: opportunities, followUp: followUp, interviews: upcomingInterviews)
        }
    }

    private func enableNotifications() async {
        let ok = await notifications.requestAuthorization()
        notificationsDenied = !ok
        if ok {
            await notifications.deliver(opportunities: opportunities, followUp: followUp, interviews: upcomingInterviews)
        } else {
            settings.notificationsEnabled = false
        }
    }

    // MARK: Reset

    /// Wipes every email, analysis, decision, account and sync state. Optionally also the API keys / OAuth client.
    func resetAllData(includingAPIKeys: Bool) async {
        timerTask?.cancel()
        for t in retryTasks.values { t.cancel() }
        retryTasks = [:]
        for a in settings.accounts {
            setSecret(nil, for: .refreshToken(account: a.email))
            await tokens.invalidate(account: a.email)
        }
        if includingAPIKeys {
            do { try secrets.removeAll() } catch { lastError = "Keychain: \(error)" }
            secretsRevision += 1
        }
        do { try await store?.deleteEverything() } catch { lastError = "Couldn't clear the database: \(error.localizedDescription)" }
        notifications.clearAll()
        settingsStore.reset()
        settings = AppSettings()
        accountStatus = [:]
        quotaPausedUntil = [:]
        pipeline = nil
        messageCounts = [:]
        processingStats = [:]
        recentMessages = []
        jobMessages = []
        opportunities = []
        followUp = [:]
        duplicateGroups = []
        upcomingInterviews = []
        scheduleTimer()
    }

    func displayStage(_ o: Opportunity) -> Stage {
        FollowUpRules.displayStage(o, status: followUp[o.id] ?? .none)
    }

    func opportunity(_ id: String?) -> Opportunity? {
        guard let id else { return nil }
        return opportunities.first { $0.id == id || $0.messageKeys.contains(id) }
    }

    private func decide(_ change: (RadarStore) async throws -> Void) async {
        guard let store else { return }
        do { try await change(store) } catch { lastError = error.localizedDescription }
        await rebuildOpportunities()
    }

    func merge(_ group: DuplicateGroup) async {
        guard let target = group.members.first else { return }
        await decide { store in
            for m in group.members.dropFirst() { try await store.recordMerge(from: m.id, into: target.id) }
        }
    }

    func merge(_ source: Opportunity, into target: Opportunity) async {
        await decide { try await $0.recordMerge(from: source.id, into: target.id) }
    }

    func markDifferent(_ group: DuplicateGroup) async {
        await decide { store in
            for (i, a) in group.members.enumerated() {
                for b in group.members[(i + 1)...] { try await store.recordDifferent(a.id, b.id) }
            }
        }
    }

    func splitOut(_ event: TimelineEvent) async {
        await decide { try await $0.recordDetach(event.key) }
    }

    func setNote(_ text: String, for o: Opportunity) async {
        await decide { try await $0.recordNote(text, opportunityKeys: o.messageKeys, anchor: o.id) }
    }

    func setStage(_ stage: Stage?, for o: Opportunity) async {
        await decide { try await $0.recordStageOverride(stage, opportunityKeys: o.messageKeys, anchor: o.id) }
    }

    private func quotaPaused(_ account: String, until: Date) {
        quotaPausedUntil[account] = until
        if accountStatus[account]?.isSyncing == true {
            accountStatus[account] = .syncing("Gmail rate limit — resuming at \(until.formatted(date: .omitted, time: .shortened))")
        }
    }

    private func scheduleRetry(_ account: String, at date: Date) {
        retryTasks[account]?.cancel()
        retryTasks[account] = Task { [weak self] in
            try? await Task.sleep(for: .seconds(max(1, date.timeIntervalSinceNow)))
            guard !Task.isCancelled, let self,
                  let config = self.settings.accounts.first(where: { $0.email == account && $0.isEnabled }) else { return }
            await self.sync(config)
        }
    }

    func refreshFromStore() async {
        guard let store else { return }
        var counts: [String: Int] = [:]
        for a in settings.accounts { counts[a.email] = (try? await store.messageCount(account: a.email)) ?? 0 }
        messageCounts = counts
        recentMessages = (try? await store.messages(limit: 300)) ?? []
        jobMessages = (try? await store.jobRelatedMessages()) ?? []
        var stats: [String: RadarStore.ProcessingStats] = [:]
        for a in settings.accounts { stats[a.email] = try? await store.processingStats(account: a.email) }
        processingStats = stats
        await rebuildOpportunities()
        for a in settings.accounts where accountStatus[a.email] == nil {
            if let s = try? await store.syncState(account: a.email) {
                if let err = s.lastError { accountStatus[a.email] = .error(err) }
                else if let at = s.lastSyncAt { accountStatus[a.email] = .ok(at) }
            }
        }
    }

    // MARK: Accounts

    func beginAddAccount(loginHint: String? = nil) {
        guard !isSigningIn else { return }
        isSigningIn = true
        signInTask = Task {
            defer { isSigningIn = false }
            do {
                let flow = GoogleSignInFlow(secrets: secrets)
                let result = try await flow.signIn(loginHint: loginHint) { url in
                    await MainActor.run { _ = NSWorkspace.shared.open(url) }
                }
                await tokens.seed(account: result.email, accessToken: result.accessToken, expiresIn: result.expiresIn)
                secretsRevision += 1
                if !settings.accounts.contains(where: { $0.email == result.email }) {
                    settings.accounts.append(GmailAccountConfig(email: result.email))
                }
                accountStatus[result.email] = nil
                NSApp.activate(ignoringOtherApps: true)
                if let config = settings.accounts.first(where: { $0.email == result.email }) {
                    await sync(config)
                }
            } catch is CancellationError {
            } catch {
                lastError = error.localizedDescription
            }
        }
    }

    func cancelSignIn() {
        signInTask?.cancel()
    }

    func removeAccount(_ email: String) async {
        retryTasks[email]?.cancel()
        setSecret(nil, for: .refreshToken(account: email))
        await tokens.invalidate(account: email)
        try? await store?.deleteAll(account: email)
        settings.accounts.removeAll { $0.email == email }
        accountStatus[email] = nil
        await refreshFromStore()
    }

    // MARK: Settings & secrets

    private func persist() {
        do { try settingsStore.save(settings) } catch { lastError = "Couldn't save settings: \(error.localizedDescription)" }
    }

    func hasSecret(_ key: SecretKey) -> Bool {
        _ = secretsRevision
        return ((try? secrets.get(key)) ?? nil) != nil
    }

    func secret(_ key: SecretKey) -> String? {
        _ = secretsRevision
        return (try? secrets.get(key)) ?? nil
    }

    func setSecret(_ value: String?, for key: SecretKey) {
        do {
            try secrets.set(value?.trimmingCharacters(in: .whitespacesAndNewlines), for: key)
            secretsRevision += 1
            if key == .anthropicAPIKey, let value, !value.isEmpty, started {
                Task { await analyzeAll() }
            }
        } catch {
            lastError = "Keychain: \(error)"
        }
    }

    // Defined here so it's reachable from the nonisolated makeClient closure.
    final class BudgetRegistry: @unchecked Sendable {
        private let lock = NSLock()
        private var budgets: [String: QuotaBudget] = [:]
        func budget(for account: String) -> QuotaBudget {
            lock.withLock {
                if let b = budgets[account] { return b }
                let b = QuotaBudget()
                budgets[account] = b
                return b
            }
        }
    }

    static func preview() -> AppModel {
        let defaults = UserDefaults(suiteName: "rr.preview")!
        return AppModel(settingsStore: UserDefaultsSettingsStore(defaults: defaults), secrets: InMemorySecretStore(), inMemoryStore: true)
    }
}
