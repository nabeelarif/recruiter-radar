import Foundation

/// Everything the user decided by hand. Keys are email keys, so decisions survive regrouping.
public struct OpportunityDecisions: Equatable, Sendable {
    public struct Pair: Hashable, Sendable {
        public let a: String, b: String
        public init(_ x: String, _ y: String) { (a, b) = x < y ? (x, y) : (y, x) }
    }
    /// "Merge the opportunity containing key → into the one containing value."
    public var merges: [String: String] = [:]
    /// Pairs of opportunities (identified by any member key) confirmed as different roles.
    public var different: Set<Pair> = []
    /// Emails split out into their own opportunity.
    public var detached: Set<String> = []
    /// Notes / stage overrides keyed by any email key in the opportunity.
    public var notes: [String: String] = [:]
    public var stageOverrides: [String: StageOverride] = [:]
    /// Emails whose request I marked as done.
    public var handledActions: Set<String> = []

    public init() {}
}

public enum OpportunityBuilder {
    public struct Item: Sendable {
        public let message: EmailMessage
        public let extraction: Extraction?
        public let replyCheck: ReplyCheck?
        public init(message: EmailMessage, extraction: Extraction?, replyCheck: ReplyCheck? = nil) {
            self.message = message; self.extraction = extraction; self.replyCheck = replyCheck
        }
    }

    /// Deterministically groups job emails (and my replies in their threads) into opportunities.
    public static func build(_ items: [Item], decisions: OpportunityDecisions = .init()) -> [Opportunity] {
        var opps: [Opportunity] = []
        var threadOwner: [String: Int] = [:]

        let sorted = items.sorted(by: { ($0.message.date, $0.message.id) < ($1.message.date, $1.message.id) })
        var threadFollowers: [TimelineEvent] = []
        // Where a thread's replies go if its only recruiter emails were split out.
        var splitOwner: [String: Int] = [:]

        // Pass 1: recruiter emails create and link opportunities.
        for item in sorted {
            let ev = TimelineEvent(message: item.message, extraction: item.extraction, replyCheck: item.replyCheck)
            if ev.isFromMe || item.extraction == nil {
                threadFollowers.append(ev)
                continue
            }
            guard let e = item.extraction, e.isJobRelated else { continue }

            if decisions.detached.contains(ev.key) {
                opps.append(newOpportunity(ev, e))
                if splitOwner[ev.threadKey] == nil { splitOwner[ev.threadKey] = opps.count - 1 }
            } else if let i = OpportunityMatcher.match(ev, e, threadOwner: threadOwner, in: opps) {
                absorb(&opps[i], ev, e)
                if threadOwner[ev.threadKey] == nil { threadOwner[ev.threadKey] = i }
            } else {
                opps.append(newOpportunity(ev, e))
                threadOwner[ev.threadKey] = opps.count - 1
            }
        }

        // Pass 2: my emails (and unanalysed ones) join their thread's opportunity — even if I wrote first.
        for ev in threadFollowers {
            if let i = threadOwner[ev.threadKey] ?? splitOwner[ev.threadKey] { opps[i].events.append(ev) }
        }

        applyMerges(&opps, decisions.merges)

        for i in opps.indices {
            opps[i].events.sort { $0.date < $1.date }
            opps[i].computedStage = StageRules.computedStage(opps[i].events)
            let keys = opps[i].messageKeys
            // A merge can bring several notes together. Show them all (oldest email first): saving an edit
            // replaces every one of them, so a hidden note would be lost.
            opps[i].notes = opps[i].events.compactMap { decisions.notes[$0.key] }.joined(separator: "\n\n")
            opps[i].stageOverride = decisions.stageOverrides.filter { keys.contains($0.key) }.values.max(by: { $0.at < $1.at })
        }
        return opps.sorted { $0.lastActivity > $1.lastActivity }
    }

    static func newOpportunity(_ ev: TimelineEvent, _ e: Extraction) -> Opportunity {
        var o = Opportunity(id: ev.key, company: nil, isUndisclosedClient: false, title: nil, location: nil, workMode: .unknown,
                            compensation: nil, roleFingerprint: nil, recruiters: [], events: [], computedStage: .outreach,
                            stageOverride: nil, notes: "")
        absorb(&o, ev, e)
        return o
    }

    /// Adds an event and fills in details the opportunity didn't know yet (later, more specific info wins for titles).
    static func absorb(_ o: inout Opportunity, _ ev: TimelineEvent, _ e: Extraction) {
        o.events.append(ev)
        if let c = e.company {
            o.company = o.company ?? c
            o.isUndisclosedClient = false
        } else if e.isUndisclosedClient, o.company == nil {
            o.isUndisclosedClient = true
        }
        if o.title == nil { o.title = e.jobTitle }   // first title wins; later ones are usually decorated variants
        o.location = o.location ?? e.location
        if o.workMode == .unknown { o.workMode = e.workMode }
        o.compensation = e.compensation ?? o.compensation
        o.roleFingerprint = [o.roleFingerprint, e.roleFingerprint].compactMap { $0 }.joined(separator: " ").nilIfEmpty
        if let r = OpportunityMatcher.recruiter(ev, e), !o.recruiterIdentities.contains(r.identity) {
            o.recruiters.append(r)
        }
    }

    static func applyMerges(_ opps: inout [Opportunity], _ merges: [String: String]) {
        guard !merges.isEmpty else { return }
        var changed = true
        while changed {   // ends: every pass that continues has removed an opportunity
            changed = false
            for (from, into) in merges {
                guard let src = opps.firstIndex(where: { $0.contains(messageKey: from) }),
                      let dst = opps.firstIndex(where: { $0.contains(messageKey: into) }), src != dst else { continue }
                let moved = opps[src]
                for ev in moved.events {
                    if let e = ev.extraction, e.isJobRelated, !ev.isFromMe { absorb(&opps[dst], ev, e) } else { opps[dst].events.append(ev) }
                }
                opps.remove(at: src)
                changed = true
                break
            }
        }
    }
}

public enum OpportunityMatcher {
    public static func recruiter(_ ev: TimelineEvent, _ e: Extraction) -> Recruiter? {
        let fromDomain = ev.message.from.domain
        let viaPlatform = fromDomain.hasSuffix("linkedin.com") || fromDomain.hasSuffix("google.com")
            || PreFilter.isATSDomain(fromDomain)
        var email = e.recruiterEmail ?? (viaPlatform ? nil : ev.message.from.email)
        if let e = email, isAutomated(e) { email = nil }
        var name = e.recruiterName ?? (viaPlatform ? nil : ev.message.from.name)
        if let n = name, isAutomated(n) || n.lowercased().hasSuffix(" team") || n.lowercased().contains("recruiting") && !n.contains(" ") { name = nil }
        guard email != nil || name != nil else { return nil }
        return Recruiter(name: name, email: email, agency: e.agency)
    }

    /// no-reply@…, notifications@…, "Workday", etc. are systems, not people.
    static func isAutomated(_ s: String) -> Bool {
        let local = s.lowercased().split(separator: "@").first.map(String.init) ?? s.lowercased()
        let sharedInboxes: Set<String> = ["careers", "jobs", "talent", "recruiting", "recruitment", "hr", "talentacquisition", "hiring"]
        let systemFragments = ["noreply", "no-reply", "no_reply", "donotreply", "do-not-reply", "notification", "mailer-daemon",
                               "automated", "invitations"]
        return sharedInboxes.contains(local) || systemFragments.contains { local.contains($0) }
    }

    /// Index of the opportunity this email belongs to, or nil for a new one.
    public static func match(_ ev: TimelineEvent, _ e: Extraction, threadOwner: [String: Int], in opps: [Opportunity]) -> Int? {
        if let i = threadOwner[ev.threadKey] { return i }
        let r = recruiter(ev, e)
        var best: (index: Int, score: Double)?

        for (i, o) in opps.enumerated() {
            let sameRecruiter = r.map { rec in
                o.recruiterIdentities.contains(rec.identity) || o.recruiters.contains { Recruiter.sameName($0.name, rec.name) }
            } ?? false
            let companySim = zip2(e.company, o.company).map(Similarity.company)
            let companyCompatible = companySim.map { $0 >= 0.6 } ?? true   // unknown/undisclosed on either side
            // Titles only matter to the rules below in these two cases, so skip comparing them otherwise.
            let titleMatters = (sameRecruiter && companyCompatible) || (companySim ?? 0) >= 0.8
            let titleSim = titleMatters ? zip2(e.jobTitle, o.title).map(Similarity.title) ?? 0 : 0

            var score: Double?
            if sameRecruiter, titleSim >= 0.6, companyCompatible {
                score = 1 + titleSim                      // re-pitch / follow-up from the same recruiter
            } else if sameRecruiter, e.eventType == .rejectionRetracted, e.jobTitle == nil, companyCompatible,
                      StageRules.computedStage(o.events) == .rejected {
                score = 0.6                               // "ignore my rejection": the role they turned me down for
            } else if sameRecruiter, e.jobTitle == nil, companyCompatible, !StageRules.computedStage(o.events).isClosed {
                score = 0.5                               // generic follow-up from a recruiter: their latest open role
            } else if r == nil, o.recruiters.isEmpty, let c = companySim, c >= 0.85, titleSim >= 0.8 {
                score = 0.9 + titleSim / 10               // direct application: ATS confirmation → update → rejection
            } else if !sameRecruiter, let c = companySim, c >= 0.8, titleSim >= 0.8,
                      let agencyA = e.agency, o.recruiters.contains(where: { $0.agency.map { Similarity.company($0, agencyA) >= 0.9 } ?? false }) {
                score = 0.8 + titleSim / 10               // colleague at the same agency, same role
            }
            if let s = score {
                let recency = o.lastActivity.timeIntervalSince1970 / 1e12   // tie-break: most recent
                if best == nil || s + recency > best!.score { best = (i, s + recency) }
            }
        }
        return best?.index
    }

    private static func zip2(_ a: String?, _ b: String?) -> (String, String)? {
        guard let a, let b else { return nil }
        return (a, b)
    }
}

extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}
