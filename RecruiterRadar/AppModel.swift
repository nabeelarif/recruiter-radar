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
            if settings.followUpBusinessDays != oldValue.followUpBusinessDays || settings.goneQuietDays != oldValue.goneQuietDays {
                Task { await rebuildOpportunities() }
            }
            if settings.notificationsEnabled && !oldValue.notificationsEnabled {
                Task { await enableNotifications() }
            } else if !settings.notificationsEnabled && oldValue.notificationsEnabled {
                notifications?.clearAll()
            }
        }
    }
    var lastError: String?
    var accountStatus: [String: AccountStatus] = [:]
    var messageCounts: [String: Int] = [:]
    /// Emails per account that failed too often to be tried again without asking.
    var exhaustedCounts: [String: Int] = [:]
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
    /// nil in demo mode, so it never touches real notifications.
    @ObservationIgnored private let notifications: NotificationService?
    /// Where view preferences live (`@AppStorage`).
    @ObservationIgnored let uiDefaults: UserDefaults
    @ObservationIgnored private let work = AccountWorkQueue()
    @ObservationIgnored private var pendingSyncs: Set<String> = []
    /// Only the newest rebuild may publish its results.
    @ObservationIgnored private var rebuildGeneration = 0
    var notificationsDenied = false
    @ObservationIgnored private var retryTasks: [String: Task<Void, Never>] = [:]
    /// When an account's sync is paused for Gmail quota, when it resumes.
    var quotaPausedUntil: [String: Date] = [:]
    var opportunities: [Opportunity] = []
    var followUp: [String: FollowUpStatus] = [:]
    var duplicateGroups: [DuplicateGroup] = []
    var upcomingInterviews: [UpcomingInterview] = []
    /// Requests still waiting on me, most pressing first.
    var pendingActions: [PendingAction] = []
    private var handledActions: Set<String> = []
    /// Recent job emails analysed before requests were detected.
    var recheckCount = 0
    var isRechecking = false
    @ObservationIgnored private var makeClient: (@Sendable (String) -> GmailClient)?
    @ObservationIgnored private var pipeline: (model: String, pipeline: ExtractionPipeline)?

    /// `--demo`: fictional data, in-memory store, no Gmail/Claude calls, nothing touches the real Keychain or settings.
    @ObservationIgnored let isDemo: Bool

    private static let demoSuite = "rr.demo"

    static func launch(arguments: [String] = CommandLine.arguments) -> AppModel {
        guard arguments.contains("--demo") else { return AppModel() }
        let defaults = UserDefaults(suiteName: demoSuite)!
        defaults.removePersistentDomain(forName: demoSuite)
        let secrets = InMemorySecretStore([.oauthClientID: "demo-client.apps.googleusercontent.com",
                                           .oauthClientSecret: "demo", .anthropicAPIKey: "demo"])
        return AppModel(settingsStore: UserDefaultsSettingsStore(defaults: defaults), secrets: secrets, inMemoryStore: true, isDemo: true)
    }

    init(settingsStore: any SettingsStoring = UserDefaultsSettingsStore(),
         secrets: any SecretStore = KeychainSecretStore(),
         inMemoryStore: Bool = false,
         isDemo: Bool = false) {
        self.isDemo = isDemo
        self.notifications = isDemo ? nil : NotificationService()
        self.uiDefaults = isDemo ? UserDefaults(suiteName: Self.demoSuite)! : .standard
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
                // A separate task, so changing the interval doesn't cancel a sync that's under way.
                await Task { await self?.syncAll() }.value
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
        let email = account.email
        // One sync per account at a time, counting one still waiting its turn.
        guard !isDemo, pendingSyncs.insert(email).inserted else { return }
        defer { pendingSyncs.remove(email) }
        retryTasks[email]?.cancel()
        await work.run(email) { await self.performSync(email) }
    }

    private func configuredAccount(_ email: String) -> GmailAccountConfig? {
        settings.accounts.first { $0.email == email }
    }

    /// Only call through `work`.
    private func performSync(_ email: String) async {
        guard let engine, let account = configuredAccount(email) else { return }
        accountStatus[email] = .syncing("Starting…")
        await budgets.budget(for: email).setOnPause { [weak self] until in
            Task { @MainActor [weak self] in self?.quotaPaused(email, until: until) }
        }
        do {
            _ = try await engine.sync(account: account, lookbackMonths: settings.lookbackMonths,
                                      narrowToJobMail: settings.narrowToJobMail) { [weak self] progress in
                Task { @MainActor [weak self] in self?.apply(progress) }
            }
            accountStatus[email] = .ok(.now)
            await extractNewMail(email)
        } catch where Task.isCancelled {
            accountStatus[email] = nil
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
        switch p.phase {
        case .listing:
            showProgress("Checking for new mail…", for: p.account)
        case .fetching(let done, let total):
            // ~20 quota units per message at 5,000 units/min ≈ 250 messages/min.
            let minutesLeft = Int((Double(total - done) / 250).rounded(.up))
            let eta = minutesLeft > 1 ? " · ~\(minutesLeft) min left" : ""
            showProgress("Fetching \(done) of \(total)\(eta)", for: p.account)
        }
    }

    /// Progress updates arrive asynchronously: drop any that land after the sync ended or during a quota pause.
    private func showProgress(_ text: String, for account: String) {
        guard accountStatus[account]?.isSyncing == true else { return }
        if let until = quotaPausedUntil[account], until > .now { return }
        accountStatus[account] = .syncing(text)
    }

    /// Pre-filter + Claude extraction for anything new in this account.
    func analyze(_ email: String) async {
        await work.run(email) {
            await self.extractNewMail(email)
            await self.refreshFromStore()
        }
    }

    /// nil when there's no way to analyse anything yet.
    private func currentPipeline() -> ExtractionPipeline? {
        guard !isDemo, let store, let makeClient, hasSecret(.anthropicAPIKey) else { return nil }
        let model = settings.validated().claudeModel   // a cleared model field means the default
        if pipeline?.model != model {
            let secrets = self.secrets
            let extractor = ClaudeExtractor(apiKey: { try secrets.get(.anthropicAPIKey) }, model: model)
            pipeline = (model, ExtractionPipeline(store: store, makeClient: makeClient, extractor: extractor, model: model))
        }
        return pipeline?.pipeline
    }

    private var pipelineReport: @Sendable (PipelineProgress) -> Void {
        { [weak self] p in Task { @MainActor [weak self] in self?.apply(p) } }
    }

    /// `analyze` without the refresh, for `performSync`, which refreshes once itself at the end.
    /// Only call through `work`: two runs for one account must never overlap.
    private func extractNewMail(_ email: String) async {
        guard configuredAccount(email) != nil, let pipeline = currentPipeline() else { return }
        accountStatus[email] = .syncing("Screening new mail…")
        let report = pipelineReport
        await runAnalysis(email) {
            var summary = try await pipeline.run(account: email, progress: report)
            if summary.needsAnotherRun {
                // Thread backfill found replies, or a new recruiter's other mail now passes: screen/analyse them too.
                summary = try await pipeline.run(account: email, progress: report)
            }
            return summary
        }
    }

    /// Runs an analysis and shows how it went on the account.
    private func runAnalysis(_ email: String, _ work: () async throws -> PipelineSummary) async {
        do {
            let summary = try await work()
            accountStatus[email] = summary.failed > 0
                ? .error("\(summary.failed) email(s) couldn't be analysed — \(summary.lastFailure ?? "unknown error")")
                : .ok(.now)
        } catch where Task.isCancelled {
            accountStatus[email] = nil
        } catch OAuthError.reauthorizationRequired {
            accountStatus[email] = .needsSignIn
        } catch {
            accountStatus[email] = .error(error.localizedDescription)
        }
    }

    /// Looks for requests in recent job emails that were analysed before the app could detect them.
    /// Only on demand: every email is another Claude request.
    func recheckRecentMail() async {
        guard !isRechecking else { return }
        isRechecking = true
        defer { isRechecking = false }
        for account in settings.accounts where account.isEnabled {
            let email = account.email
            await work.run(email) {
                guard self.configuredAccount(email) != nil, let pipeline = self.currentPipeline() else { return }
                self.accountStatus[email] = .syncing("Checking recent emails…")
                let report = self.pipelineReport
                await self.runAnalysis(email) {
                    try await pipeline.recheck(account: email, since: ActionRules.cutoff(now: .now), progress: report)
                }
                await self.refreshFromStore()
            }
        }
    }

    func analyzeAll() async {
        for a in settings.accounts where a.isEnabled { await analyze(a.email) }
    }

    /// Gives emails that ran out of attempts another go.
    func retryFailedAnalysis(_ email: String) async {
        guard let store else { return }
        do {
            try await store.retryExhaustedExtractions(account: email, maxAttempts: ExtractionPipeline.maxAttempts)
        } catch {
            lastError = error.localizedDescription
        }
        await analyze(email)
    }

    private func apply(_ p: PipelineProgress) {
        switch p.phase {
        case .filtering: showProgress("Screening new mail…", for: p.account)
        case .analyzing(let d, let t): showProgress("Analyzing \(d) of \(t) with Claude…", for: p.account)
        }
    }

    // MARK: Opportunities

    func rebuildOpportunities() async {
        guard let store else { return }
        rebuildGeneration += 1
        let generation = rebuildGeneration
        guard let items = try? await store.opportunityItems(), let decisions = try? await store.decisions() else { return }
        let s = settings.validated()
        let isDemo = self.isDemo
        let result = await Task.detached(priority: .userInitiated) {
            let opps = OpportunityBuilder.build(items, decisions: decisions)
            let now = Date.now
            var status: [String: FollowUpStatus] = [:]
            for o in opps {
                status[o.id] = FollowUpRules.status(o, now: now, followUpBusinessDays: s.followUpBusinessDays, goneQuietDays: s.goneQuietDays)
            }
            let enabled = Set(s.accounts.filter(\.isEnabled).map(\.email))
            let cutoff = ActionRules.cutoff(now: now)
            let outdated = isDemo ? 0 : items.filter {
                $0.extraction?.needsRecheck == true && $0.message.date >= cutoff && enabled.contains($0.message.account)
            }.count
            return (opps, status, DuplicateDetector.groups(opps, decisions: decisions), FollowUpRules.upcomingInterviews(opps, now: now),
                    ActionRules.all(opps, handled: decisions.handledActions, now: now), outdated)
        }.value
        guard generation == rebuildGeneration else { return }   // superseded by a newer rebuild or a deletion
        opportunities = result.0
        followUp = result.1
        duplicateGroups = result.2
        upcomingInterviews = result.3
        pendingActions = result.4
        handledActions = decisions.handledActions
        recheckCount = result.5
        if settings.notificationsEnabled { await deliverNotifications() }
    }

    private func deliverNotifications() async {
        await notifications?.deliver(opportunities: opportunities, followUp: followUp, interviews: upcomingInterviews,
                                     actions: pendingActions)
    }

    private func enableNotifications() async {
        guard let notifications else { return }
        let ok = await notifications.requestAuthorization()
        notificationsDenied = !ok
        if ok {
            await deliverNotifications()
        } else {
            settings.notificationsEnabled = false
        }
    }

    // MARK: Reset

    /// Wipes every email, analysis, decision, account and sync state. Optionally also the API keys / OAuth client.
    func resetAllData(includingAPIKeys: Bool) async {
        timerTask?.cancel()
        signInTask?.cancel()
        // Running syncs and analyses must end first, or they could write back what we delete.
        let accounts = work.busyAccounts.union(settings.accounts.map(\.email))
        await work.stop(accounts) {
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
            notifications?.clearAll()
            settingsStore.reset()
            settings = AppSettings()
            accountStatus = [:]
            quotaPausedUntil = [:]
            pipeline = nil
            messageCounts = [:]
            exhaustedCounts = [:]
            rebuildGeneration += 1
            opportunities = []
            followUp = [:]
            duplicateGroups = []
            upcomingInterviews = []
            pendingActions = []
            handledActions = []
            recheckCount = 0
        }
        scheduleTimer()
    }

    func followUpStatus(for o: Opportunity) -> FollowUpStatus {
        followUp[o.id] ?? .none
    }

    func displayStage(_ o: Opportunity) -> Stage {
        FollowUpRules.displayStage(o, status: followUpStatus(for: o))
    }

    func pendingAction(for o: Opportunity) -> PendingAction? {
        pendingActions.first { $0.opportunityID == o.id }
    }

    func dismissedAction(for o: Opportunity) -> PendingAction? {
        ActionRules.dismissed(o, handled: handledActions, now: .now)
    }

    func setActionDone(_ action: PendingAction, done: Bool = true) async {
        await decide { try await $0.recordActionDone(action.eventKey, done: done) }
    }

    var activeOpportunities: [Opportunity] {
        opportunities.filter { displayStage($0).isActive }
    }

    func opportunity(_ id: String?) -> Opportunity? {
        guard let id else { return nil }
        return opportunities.first { $0.id == id || $0.contains(messageKey: id) }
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
                  let config = self.configuredAccount(account), config.isEnabled else { return }
            self.retryTasks[account] = nil   // or `sync` would cancel the very task it's running in
            await self.sync(config)
        }
    }

    func refreshFromStore() async {
        guard let store else { return }
        var counts: [String: Int] = [:]
        var exhausted: [String: Int] = [:]
        for a in settings.accounts {
            counts[a.email] = (try? await store.messageCount(account: a.email)) ?? 0
            exhausted[a.email] = try? await store.exhaustedExtractionCount(account: a.email, maxAttempts: ExtractionPipeline.maxAttempts)
        }
        messageCounts = counts
        exhaustedCounts = exhausted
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
        guard !isDemo, !isSigningIn else { return }
        isSigningIn = true
        signInTask = Task {
            defer { isSigningIn = false }
            do {
                let flow = GoogleSignInFlow(secrets: secrets)
                let result = try await flow.signIn(loginHint: loginHint) { url in
                    await MainActor.run { _ = NSWorkspace.shared.open(url) }
                }
                await tokens.seed(account: result.email, accessToken: result.accessToken, expiresIn: result.expiresIn)
                if Task.isCancelled {   // cancelled or reset while finishing: leave nothing behind
                    if configuredAccount(result.email) == nil {
                        setSecret(nil, for: .refreshToken(account: result.email))
                        await tokens.invalidate(account: result.email)
                    }
                    return
                }
                secretsRevision += 1
                if configuredAccount(result.email) == nil {
                    settings.accounts.append(GmailAccountConfig(email: result.email))
                }
                accountStatus[result.email] = nil
                NSApp.activate(ignoringOtherApps: true)
                if let config = configuredAccount(result.email) {
                    await sync(config)
                }
            } catch is CancellationError {
            } catch where Task.isCancelled {
            } catch {
                lastError = error.localizedDescription
            }
        }
    }

    func cancelSignIn() {
        signInTask?.cancel()
    }

    func removeAccount(_ email: String) async {
        await work.stop([email]) {
            retryTasks.removeValue(forKey: email)?.cancel()
            setSecret(nil, for: .refreshToken(account: email))
            await tokens.invalidate(account: email)
            do { try await store?.deleteAll(account: email) } catch { lastError = "Couldn't delete the account's data: \(error.localizedDescription)" }
            settings.accounts.removeAll { $0.email == email }
            accountStatus[email] = nil
            quotaPausedUntil[email] = nil
            rebuildGeneration += 1
        }
        await refreshFromStore()
    }

    // MARK: Settings & secrets

    private func persist() {
        do { try settingsStore.save(settings) } catch { lastError = "Couldn't save settings: \(error.localizedDescription)" }
    }

    func hasSecret(_ key: SecretKey) -> Bool {
        secret(key) != nil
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
