import Foundation

/// Runs each account's syncs and analyses one at a time, and can stop an account's work before its data is deleted.
@MainActor
public final class AccountWorkQueue {
    private var queued: [String: [(id: Int, task: Task<Void, Never>)]] = [:]
    private var stopping: Set<String> = []
    private var lastID = 0

    public init() {}

    /// Accounts with work running or waiting.
    public var busyAccounts: Set<String> { Set(queued.filter { !$0.value.isEmpty }.keys) }

    /// Runs `work` after anything already queued for `account`, and returns when it has finished.
    /// Cancelling the caller cancels the work. Does nothing while the account is being stopped.
    public func run(_ account: String, _ work: @escaping @MainActor @Sendable () async -> Void) async {
        guard !stopping.contains(account) else { return }
        let previous = queued[account]?.last?.task
        lastID += 1
        let id = lastID
        let task = Task { @MainActor in
            await previous?.value
            guard !Task.isCancelled else { return }
            await work()
        }
        queued[account, default: []].append((id, task))
        await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() }
        queued[account]?.removeAll { $0.id == id }
    }

    /// Cancels these accounts' work, waits until it has all ended, then runs `cleanup`.
    /// New work for them is refused until `cleanup` returns, so nothing can write while it deletes.
    public func stop(_ accounts: Set<String>, then cleanup: () async -> Void) async {
        stopping.formUnion(accounts)
        defer { stopping.subtract(accounts) }
        let tasks = accounts.flatMap { queued[$0] ?? [] }.map(\.task)
        for t in tasks { t.cancel() }
        for t in tasks { await t.value }
        await cleanup()
    }
}
