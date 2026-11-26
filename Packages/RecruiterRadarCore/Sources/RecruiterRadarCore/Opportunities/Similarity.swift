import Foundation

/// Normalisation + fuzzy similarity for companies, titles and free text.
public enum Similarity {
    static let companyStopwords: Set<String> = [
        "inc", "incorporated", "ltd", "limited", "llc", "llp", "corp", "corporation", "co", "company", "the", "group",
        "holdings", "plc", "gmbh", "sa", "ag", "canada", "usa", "us", "na",
    ]
    static let titleNoise: Set<String> = [
        "remote", "hybrid", "onsite", "on", "site", "contract", "contractor", "fulltime", "full", "time", "parttime", "part",
        "month", "months", "mo", "position", "role", "opportunity", "job", "opening", "urgent", "immediate", "need", "needed",
        "w2", "c2c", "1099", "with", "for", "at", "the", "a", "an", "and", "of", "in", "to", "hire", "temp", "perm", "permanent",
        "canada", "usa", "toronto", "montreal", "vancouver", "ottawa", "only", "local", "via",
    ]
    static let titleSynonyms: [String: String] = [
        "sr": "senior", "snr": "senior", "jr": "junior", "dev": "developer", "devs": "developer", "developers": "developer",
        "engineer": "developer", "engineers": "developer", "programmer": "developer", "eng": "developer", "swe": "developer",
        "mgr": "manager", "apple": "ios", "iphone": "ios", "tech": "technical",
        "principle": "principal", "architecture": "architect",
    ]
    static let textStopwords: Set<String> = [
        "the", "and", "for", "with", "you", "your", "our", "are", "this", "that", "will", "have", "has", "from", "role",
        "position", "candidate", "experience", "years", "yrs", "plus", "strong", "looking", "client", "team",
    ]

    static func words(_ s: String) -> [String] {
        s.lowercased()
            .replacingOccurrences(of: "&", with: " and ")
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }
    }

    public static func companyTokens(_ s: String) -> Set<String> {
        Set(companyWordsInOrder(s))
    }

    public static func titleTokens(_ s: String) -> Set<String> {
        // Drop parenthetical asides: "iOS Developer (12 month contract)".
        let stripped = s.replacingOccurrences(of: #"\([^)]*\)|\[[^\]]*\]"#, with: " ", options: .regularExpression)
        return Set(words(stripped)
            .map { titleSynonyms[$0] ?? $0 }
            .filter { !titleNoise.contains($0) && Int($0) == nil })
    }

    public static func textTokens(_ s: String) -> Set<String> {
        Set(words(s).filter { $0.count >= 3 && !textStopwords.contains($0) })
    }

    public static func jaccard<T>(_ a: Set<T>, _ b: Set<T>) -> Double {
        guard !a.isEmpty || !b.isEmpty else { return 0 }
        return Double(a.intersection(b).count) / Double(a.union(b).count)
    }

    /// 1.0 for same name; 0.9 when one name's tokens contain the other's ("Acme" ⊂ "Acme Bank"); else Jaccard.
    public static func company(_ a: String, _ b: String) -> Double {
        let ta = companyTokens(a), tb = companyTokens(b)
        guard !ta.isEmpty, !tb.isEmpty else { return 0 }
        if ta == tb { return 1 }
        // "BlueHarbor" vs "Blue Harbor", "Info-Sys" vs "Infosys"
        let squashedA = companyWordsInOrder(a).joined(), squashedB = companyWordsInOrder(b).joined()
        if squashedA == squashedB { return 1 }
        if ta.isSubset(of: tb) || tb.isSubset(of: ta) { return 0.9 }
        if squashedA.count >= 4, squashedB.count >= 4, squashedA.hasPrefix(squashedB) || squashedB.hasPrefix(squashedA) { return 0.85 }
        return jaccard(ta, tb)
    }

    static func companyWordsInOrder(_ s: String) -> [String] {
        let w = words(s).filter { !companyStopwords.contains($0) }
        return w.isEmpty ? words(s) : w
    }

    public static func title(_ a: String, _ b: String) -> Double {
        title(tokens: titleTokens(a), titleTokens(b))
    }

    /// For callers comparing the same titles many times: pass precomputed `titleTokens`.
    static func title(tokens ta: Set<String>, _ tb: Set<String>) -> Double {
        guard !ta.isEmpty, !tb.isEmpty else { return 0 }
        // Different platforms are never the same role.
        let platforms: Set<String> = ["ios", "android", "flutter", "web", "backend", "frontend", "react", "kotlin", "java", "net", "python"]
        let pa = ta.intersection(platforms), pb = tb.intersection(platforms)
        if !pa.isEmpty, !pb.isEmpty, pa.isDisjoint(with: pb) { return 0 }
        return jaccard(ta, tb)
    }

    public static func text(_ a: String, _ b: String) -> Double {
        jaccard(textTokens(a), textTokens(b))
    }

    /// 1 = same place or both remote, 0.5 = unknown, 0 = different.
    public static func location(_ a: String?, _ b: String?) -> Double {
        guard let a, let b, !a.isEmpty, !b.isEmpty else { return 0.5 }
        let ta = companyTokens(a), tb = companyTokens(b)
        if ta.contains("remote") && tb.contains("remote") { return 1 }
        return ta.isDisjoint(with: tb) ? 0 : 1
    }
}
