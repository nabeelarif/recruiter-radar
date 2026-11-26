import Foundation

public struct DuplicateGroup: Identifiable, Hashable, Sendable {
    public enum Level: String, Sendable { case high, medium, low }
    public var id: String { members.map(\.id).sorted().joined(separator: "+") }
    public let members: [Opportunity]
    public let confidence: Double
    public let reasons: [String]

    public var level: Level { confidence >= 0.85 ? .high : confidence >= 0.7 ? .medium : .low }
}

/// Finds opportunities that are probably the same job pitched by different recruiters/agencies.
public enum DuplicateDetector {
    public static let threshold = 0.6

    public static func groups(_ opps: [Opportunity], decisions: OpportunityDecisions = .init()) -> [DuplicateGroup] {
        var edges: [(Int, Int, Double, [String])] = []
        let features = opps.map(Features.init)
        for i in opps.indices {
            for j in opps.indices where j > i {
                // Score first: most pairs fail it cheaply, so few need the "marked different" key sets.
                guard let (score, why) = pairScore(opps[i], opps[j], features[i], features[j]), score >= threshold,
                      !isMarkedDifferent(opps[i], opps[j], decisions) else { continue }
                edges.append((i, j, score, why))
            }
        }
        // Complete-linkage clustering: two clusters join only if EVERY cross pair is a likely duplicate.
        // (Avoids chains where A≈B and B≈C drag in an unrelated C.)
        var score: [Int: [Int: (Double, [String])]] = [:]
        for (i, j, sc, why) in edges { score[i, default: [:]][j] = (sc, why); score[j, default: [:]][i] = (sc, why) }
        var clusters: [[Int]] = []
        var clusterOf: [Int: Int] = [:]
        for (i, j, _, _) in edges.sorted(by: { $0.2 > $1.2 }) {
            let ci = clusterOf[i], cj = clusterOf[j]
            if ci != nil, ci == cj { continue }
            let a = ci.map { clusters[$0] } ?? [i]
            let b = cj.map { clusters[$0] } ?? [j]
            guard a.allSatisfy({ x in b.allSatisfy { y in score[x]?[y] != nil } }) else { continue }
            let merged = a + b
            let target = ci ?? cj ?? clusters.count
            if target == clusters.count { clusters.append(merged) } else { clusters[target] = merged }
            if let other = (ci == target ? cj : ci), other != target { clusters[other] = [] }
            for x in merged { clusterOf[x] = target }
        }
        return clusters.filter { $0.count > 1 }.map { idxs in
            let members = idxs.map { opps[$0] }.sorted { $0.firstSeen < $1.firstSeen }
            var pairs: [(Double, [String])] = []
            for (n, x) in idxs.enumerated() { for y in idxs[(n + 1)...] { if let p = score[x]?[y] { pairs.append(p) } } }
            let confidence = pairs.map(\.0).reduce(0, +) / Double(max(1, pairs.count))
            let reasons = pairs.max(by: { $0.0 < $1.0 })?.1 ?? []
            return DuplicateGroup(members: members, confidence: (confidence * 100).rounded() / 100, reasons: reasons)
        }
        .sorted { $0.confidence > $1.confidence }
    }

    static func isMarkedDifferent(_ a: Opportunity, _ b: Opportunity, _ d: OpportunityDecisions) -> Bool {
        guard !d.different.isEmpty else { return false }
        let ka = a.messageKeys, kb = b.messageKeys
        return d.different.contains { (ka.contains($0.a) && kb.contains($0.b)) || (ka.contains($0.b) && kb.contains($0.a)) }
    }

    /// Confidence (0–1) that two opportunities are the same job, with human-readable reasons.
    public static func pairScore(_ a: Opportunity, _ b: Opportunity) -> (Double, [String])? {
        pairScore(a, b, Features(a), Features(b))
    }

    /// Per-opportunity values every pairing needs, so `groups` derives them once rather than once per pair.
    private struct Features {
        let recruiterIdentities: Set<String>
        let titleTokens: Set<String>?

        init(_ o: Opportunity) {
            recruiterIdentities = o.recruiterIdentities
            titleTokens = o.title.map(Similarity.titleTokens)
        }
    }

    private static func pairScore(_ a: Opportunity, _ b: Opportunity, _ fa: Features, _ fb: Features) -> (Double, [String])? {
        // The same recruiter pitching twice is handled by linking; separate opportunities there are separate roles.
        guard fa.recruiterIdentities.isDisjoint(with: fb.recruiterIdentities) || a.recruiters.isEmpty || b.recruiters.isEmpty else { return nil }
        guard let ta = fa.titleTokens, let tb = fb.titleTokens else { return nil }
        let titleSim = Similarity.title(tokens: ta, tb)
        guard titleSim >= 0.5 else { return nil }
        let loc = Similarity.location(a.location, b.location)
        guard loc > 0 || (a.workMode == .remote && b.workMode == .remote) else { return nil }

        var reasons = ["similar title (\(Int(titleSim * 100))%)"]
        if let ca = a.company, let cb = b.company {
            let c = Similarity.company(ca, cb)
            guard c >= 0.6 else { return nil }
            reasons.append(c >= 1 ? "same company" : "similar company name")
            if loc == 1 { reasons.append("same location") }
            return (0.45 * c + 0.4 * titleSim + 0.15 * loc, reasons)
        }

        // At least one side is an undisclosed client: compare what the role looks like.
        let textA = [a.roleFingerprint, a.compensation, a.location].compactMap { $0 }.joined(separator: " ")
        let textB = [b.roleFingerprint, b.compensation, b.location].compactMap { $0 }.joined(separator: " ")
        let desc = Similarity.text(textA, textB)
        guard desc >= 0.25 else { return nil }
        reasons.append("undisclosed client with a similar description (\(Int(desc * 100))%)")
        if let pa = a.compensation, let pb = b.compensation, Similarity.text(pa, pb) >= 0.5 { reasons.append("similar rate") }
        let score = min(0.84, 0.35 * titleSim + 0.5 * min(1, desc * 1.6) + 0.15 * loc)
        return (score, reasons)
    }
}
