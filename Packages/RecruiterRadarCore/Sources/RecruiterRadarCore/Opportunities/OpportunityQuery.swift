import Foundation

/// Search + filters for opportunity lists.
public struct OpportunityQuery: Equatable, Sendable {
    public enum DateRange: String, CaseIterable, Sendable, Identifiable {
        case any, week, month, quarter
        public var id: String { rawValue }
        public var days: Int? { switch self { case .any: nil; case .week: 7; case .month: 30; case .quarter: 90 } }
        public var title: String {
            switch self { case .any: "Any time"; case .week: "Last 7 days"; case .month: "Last 30 days"; case .quarter: "Last 90 days" }
        }
    }

    public var text = ""
    public var account: String?
    public var stage: Stage?
    public var recruiter: String?          // Recruiter.identity
    public var dateRange: DateRange = .any

    public init() {}

    public var isFiltering: Bool { !text.trimmingCharacters(in: .whitespaces).isEmpty || account != nil || stage != nil || recruiter != nil || dateRange != .any }

    /// `displayStage` lets the app fold "gone quiet" into the stage filter.
    public func apply(_ opps: [Opportunity], now: Date, displayStage: (Opportunity) -> Stage = { $0.stage }) -> [Opportunity] {
        let terms = text.lowercased().split(whereSeparator: \.isWhitespace).map(String.init)
        let cutoff = dateRange.days.map { now.addingTimeInterval(-Double($0) * 86_400) }
        return opps.filter { o in
            if let account, !o.accounts.contains(account) { return false }
            if let stage, displayStage(o) != stage { return false }
            if let recruiter, !o.recruiterIdentities.contains(recruiter) { return false }
            if let cutoff, o.lastActivity < cutoff { return false }
            guard !terms.isEmpty else { return true }
            let haystack = Self.searchText(o)
            return terms.allSatisfy { haystack.contains($0) }
        }
    }

    static func searchText(_ o: Opportunity) -> String {
        var parts = [o.displayCompany, o.displayTitle, o.location ?? "", o.compensation ?? "", o.notes]
        for r in o.recruiters { parts += [r.name ?? "", r.email ?? "", r.agency ?? ""] }
        parts += o.events.map(\.message.subject)
        return parts.joined(separator: " ").lowercased()
    }

    /// Distinct recruiters across opportunities, for the filter menu.
    public static func recruiters(in opps: [Opportunity]) -> [Recruiter] {
        var seen = Set<String>()
        return opps.flatMap(\.recruiters).filter { seen.insert($0.identity).inserted }
            .sorted { $0.displayName.localizedCaseInsensitiveCompare($1.displayName) == .orderedAscending }
    }
}

public struct StageCount: Identifiable, Equatable, Sendable {
    public var id: Stage { stage }
    public let stage: Stage
    public let count: Int
}

public enum DashboardStats {
    public static func counts(_ opps: [Opportunity], displayStage: (Opportunity) -> Stage) -> [StageCount] {
        var c: [Stage: Int] = [:]
        for o in opps { c[displayStage(o), default: 0] += 1 }
        return Stage.allCases.map { StageCount(stage: $0, count: c[$0] ?? 0) }
    }
}
