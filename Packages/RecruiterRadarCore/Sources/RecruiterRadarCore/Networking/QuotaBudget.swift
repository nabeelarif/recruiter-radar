import Foundation

/// Gmail quota-unit costs per method (Google's current table for new Cloud projects).
public enum GmailCost {
    public static let profile = 1
    public static let labelsList = 1
    public static let historyList = 2
    public static let messagesList = 5
    public static let messagesGetMetadata = 20
    public static let messagesGetFull = 60
    public static let threadsGetMetadata = 40
    public static let threadsGetFull = 120
}

/// Client-side token bucket so a big first sync stays under Gmail's per-user per-minute quota
/// instead of hammering it and getting 403/429s. One budget per Gmail account.
public actor QuotaBudget {
    public let unitsPerMinute: Double
    private var available: Double
    private var last: Date
    private var pausedUntil: Date?
    private let now: @Sendable () -> Date
    private let sleep: @Sendable (TimeInterval) async throws -> Void
    private var onPause: (@Sendable (Date) -> Void)?

    /// Default 5,000 units/min leaves headroom under Google's 6,000/user/min limit for new projects.
    public init(unitsPerMinute: Int = 5_000,
                now: @escaping @Sendable () -> Date = Date.init,
                sleep: @escaping @Sendable (TimeInterval) async throws -> Void = { try await Task.sleep(for: .seconds($0)) }) {
        self.unitsPerMinute = Double(unitsPerMinute)
        self.available = Double(unitsPerMinute) / 4   // modest initial burst
        self.now = now
        self.last = now()
        self.sleep = sleep
    }

    public func setOnPause(_ handler: @escaping @Sendable (Date) -> Void) { onPause = handler }

    public var pausedUntilDate: Date? { pausedUntil.flatMap { $0 > now() ? $0 : nil } }

    /// Waits until `units` can be spent without exceeding the budget.
    public func spend(_ units: Int) async throws {
        let cost = min(Double(units), unitsPerMinute)
        while true {
            try Task.checkCancellation()
            if let p = pausedUntil {
                let remaining = p.timeIntervalSince(now())
                if remaining > Self.minimumWait {
                    try await sleep(remaining)
                    continue
                }
                pausedUntil = nil
            }
            refill()
            if available >= cost {
                available -= cost
                return
            }
            try await sleep(max(Self.minimumWait, (cost - available) / (unitsPerMinute / 60)))
        }
    }

    /// Called when Gmail says we're rate limited anyway: stop everyone on this account for a while.
    public func pause(for seconds: TimeInterval) {
        let until = now().addingTimeInterval(seconds)
        if (pausedUntil ?? .distantPast) < until {
            pausedUntil = until
            onPause?(until)
        }
        available = 0
        last = until   // no refill accrues while paused
    }

    /// Never spin on sub-10ms waits (float rounding near a deadline must not cause a busy loop).
    static let minimumWait: TimeInterval = 0.01

    private func refill() {
        let t = now()
        if t > last {
            available = min(unitsPerMinute, available + t.timeIntervalSince(last) * unitsPerMinute / 60)
            last = t
        }
    }
}
