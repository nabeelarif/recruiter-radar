import Foundation
import Testing
@testable import RecruiterRadarCore

// MARK: - Helpers

private let base = ISO8601DateFormatter().date(from: "2026-11-02T15:00:00Z")!   // a Monday
private func day(_ n: Double, hour: Double = 0) -> Date { base.addingTimeInterval(n * 86_400 + hour * 3_600) }

private var utc: Calendar {
    var c = Calendar(identifier: .gregorian)
    c.timeZone = TimeZone(identifier: "UTC")!
    return c
}

private func job(_ id: String, thread: String? = nil, from: String = "Priya Shah <priya@techstaff.example>", at date: Date,
                 event: EventType, company: String? = nil, undisclosed: Bool = false, title: String? = "Senior iOS Developer",
                 recruiter: String? = nil, recruiterEmail: String? = nil, agency: String? = "TechStaff",
                 location: String? = "Remote", round: Int? = nil, meeting: Meeting? = nil, fingerprint: String? = nil,
                 rate: String? = nil, account: String = "me@gmail.com") -> OpportunityBuilder.Item {
    let m = EmailMessage(id: id, threadId: thread ?? "t-\(id)", account: account, from: EmailAddress(parsing: from),
                         subject: "About \(title ?? "a role")", date: date, labelIds: ["INBOX"])
    let e = Extraction(isJobRelated: true, recruiterName: recruiter, recruiterEmail: recruiterEmail, agency: agency,
                       company: company, isUndisclosedClient: undisclosed, jobTitle: title, location: location,
                       workMode: location == "Remote" ? .remote : .unknown, compensation: rate, eventType: event,
                       interviewRound: round, meeting: meeting, roleFingerprint: fingerprint)
    return .init(message: m, extraction: e)
}

private func mine(_ id: String, thread: String, at date: Date, account: String = "me@gmail.com") -> OpportunityBuilder.Item {
    let m = EmailMessage(id: id, threadId: thread, account: account, from: EmailAddress(parsing: "Jane <\(account)>"),
                         subject: "Re:", date: date, labelIds: ["SENT"])
    return .init(message: m, extraction: nil)
}

private func key(_ id: String, _ account: String = "me@gmail.com") -> String { MessageRecord.key(account: account, id: id) }

// MARK: - Similarity

@Suite("Similarity")
struct SimilarityTests {
    @Test(arguments: [
        ("Maple Reads", "Maple (Reads)", 1.0),
        ("Reads Inc.", "Maple Reads", 0.9),
        ("Acme", "Acme Bank", 0.9),
        ("Royal Bank of Canada", "RBC", 0.0),
        ("Blue Harbor", "BlueHarbor", 1.0),
        ("Info-Sys Ltd", "Infosys", 1.0),
    ])
    func company(_ a: String, _ b: String, _ expected: Double) {
        #expect(abs(Similarity.company(a, b) - expected) < 0.01)
    }

    @Test func differentCompaniesScoreLow() {
        #expect(Similarity.company("Shopify", "Spotify") < 0.3)
    }

    @Test func titlesNormaliseAbbreviationsAndNoise() {
        #expect(Similarity.title("Sr. iOS Dev", "Senior iOS Developer") == 1)
        #expect(Similarity.title("iOS Developer (12 month contract)", "iOS Developer") == 1)
        #expect(Similarity.title("Senior iOS Engineer - Remote", "Senior iOS Developer") == 1)
        #expect(Similarity.title("iOS Developer", "Senior iOS Developer") >= 0.6)
        #expect(Similarity.title("Senior Android Developer", "Senior iOS Developer") == 0)
    }

    @Test func locations() {
        #expect(Similarity.location("Remote", "Remote (Canada)") == 1)
        #expect(Similarity.location("Toronto, ON", "Toronto") == 1)
        #expect(Similarity.location("Toronto", "Vancouver") == 0)
        #expect(Similarity.location(nil, "Toronto") == 0.5)
    }
}

// MARK: - Stages

@Suite("Stages")
struct StageTests {
    func stage(_ items: [OpportunityBuilder.Item]) -> Stage {
        OpportunityBuilder.build(items).first!.stage
    }

    @Test func progressesThroughThePipeline() {
        let t = "T1"
        #expect(stage([job("a", thread: t, at: day(0), event: .initialOutreach)]) == .outreach)
        #expect(stage([job("a", thread: t, at: day(0), event: .initialOutreach), mine("r", thread: t, at: day(1))]) == .discussing)
        #expect(stage([job("a", thread: t, at: day(0), event: .initialOutreach), job("b", thread: t, at: day(1), event: .rtrRequested)]) == .rtr)
        #expect(stage([job("a", thread: t, at: day(0), event: .rtrSigned), job("b", thread: t, at: day(2), event: .submittedToClient)]) == .submitted)
        #expect(stage([job("a", thread: t, at: day(0), event: .submittedToClient), job("b", thread: t, at: day(3), event: .interviewScheduled, round: 2)]) == .interview2)
        #expect(stage([job("a", thread: t, at: day(0), event: .interviewCompleted, round: 4)]) == .interview3Plus)
        #expect(stage([job("a", thread: t, at: day(0), event: .interviewScheduled, round: 3), job("b", thread: t, at: day(9), event: .offer)]) == .offer)
    }

    @Test func otherAndOlderEventsNeverMoveBackwards() {
        let t = "T"
        #expect(stage([job("a", thread: t, at: day(0), event: .submittedToClient), job("b", thread: t, at: day(1), event: .jobDetailsShared),
                       job("c", thread: t, at: day(2), event: .other)]) == .submitted)
    }

    @Test func rejectionClosesUnlessThingsMoveOnAfterIt() {
        let t = "T"
        #expect(stage([job("a", thread: t, at: day(0), event: .interviewCompleted, round: 1), job("b", thread: t, at: day(4), event: .rejection)]) == .rejected)
        #expect(stage([job("a", thread: t, at: day(0), event: .rejection), job("b", thread: t, at: day(30), event: .interviewScheduled, round: 1)]) == .interview1)
    }

    @Test func aWithdrawnRejectionRestoresTheEarlierStage() {
        let t = "T"
        // The rejection and its correction arrive 14 minutes apart, after only a scheduling update and my reply.
        let sequence = [job("a", thread: t, at: day(0), event: .other, title: nil),
                        mine("r", thread: t, at: day(0, hour: 1)),
                        job("b", thread: t, at: day(12), event: .rejection, title: nil),
                        job("c", thread: t, at: day(12, hour: 0.25), event: .rejectionRetracted, title: nil, round: 1)]
        #expect(stage(sequence) == .discussing)
        #expect(stage(sequence + [mine("s", thread: t, at: day(13))]) == .discussing)
        #expect(stage([job("a", thread: t, at: day(0), event: .interviewScheduled, round: 2), job("b", thread: t, at: day(1), event: .rejection),
                       job("c", thread: t, at: day(2), event: .rejectionRetracted)]) == .interview2)
    }

    @Test func aRejectionAfterAWithdrawalClosesItAgain() {
        let t = "T"
        #expect(stage([job("a", thread: t, at: day(0), event: .rejection), job("b", thread: t, at: day(1), event: .rejectionRetracted),
                       job("c", thread: t, at: day(5), event: .rejection)]) == .rejected)
    }

    @Test func anOrdinaryFollowUpDoesNotReopenARejection() {
        let t = "T"
        #expect(stage([job("a", thread: t, at: day(0), event: .submittedToClient), job("b", thread: t, at: day(1), event: .rejection),
                       job("c", thread: t, at: day(2), event: .other)]) == .rejected)
    }

    @Test func manualStagesAroundAWithdrawnRejection() {
        let t = "T"
        let items = [job("a", thread: t, at: day(0), event: .initialOutreach), job("b", thread: t, at: day(2), event: .rejection),
                     job("c", thread: t, at: day(3), event: .rejectionRetracted)]
        var d = OpportunityDecisions()
        d.stageOverrides[key("a")] = StageOverride(stage: .submitted, at: day(1))
        #expect(OpportunityBuilder.build(items, decisions: d).first?.stage == .submitted)
        // A stage I closed by hand stays closed.
        d.stageOverrides[key("a")] = StageOverride(stage: .rejected, at: day(2, hour: 1))
        #expect(OpportunityBuilder.build(items, decisions: d).first?.stage == .rejected)
    }

    @Test func manualOverrideSticksUntilANewerEmailMovesItOn() {
        let t = "T"
        let items = [job("a", thread: t, at: day(0), event: .initialOutreach)]
        var d = OpportunityDecisions()
        d.stageOverrides[key("a")] = StageOverride(stage: .submitted, at: day(1))
        #expect(OpportunityBuilder.build(items, decisions: d).first?.stage == .submitted)

        // A later "job details" email doesn't undo it…
        let later = items + [job("b", thread: t, at: day(2), event: .jobDetailsShared)]
        #expect(OpportunityBuilder.build(later, decisions: d).first?.stage == .submitted)
        // …but an interview invite does.
        let interview = later + [job("c", thread: t, at: day(3), event: .interviewScheduled, round: 1)]
        #expect(OpportunityBuilder.build(interview, decisions: d).first?.stage == .interview1)
        // Manual "withdrawn" sticks even if the recruiter writes again.
        d.stageOverrides[key("a")] = StageOverride(stage: .withdrawn, at: day(1))
        #expect(OpportunityBuilder.build(later, decisions: d).first?.stage == .withdrawn)
    }
}

// MARK: - Linking

@Suite("Opportunity linking")
struct LinkingTests {
    @Test func aWithdrawalInANewThreadRejoinsTheRejectedRole() {
        let opps = OpportunityBuilder.build([
            job("a", thread: "T1", at: day(0), event: .submittedToClient, company: "Acme"),
            job("b", thread: "T1", at: day(1), event: .rejection, company: "Acme"),
            // Another open role from the same recruiter, which a title-less follow-up would otherwise join.
            job("c", thread: "T2", at: day(2), event: .initialOutreach, company: "Acme", title: "Android Team Lead"),
            job("d", thread: "T3", at: day(3), event: .rejectionRetracted, company: "Acme", title: nil),
        ])
        #expect(opps.count == 2)
        let reopened = opps.first { $0.contains(messageKey: key("a")) }
        #expect(reopened?.contains(messageKey: key("d")) == true)
        #expect(reopened?.stage == .submitted)
    }

    @Test func sameThreadIsOneOpportunity() {
        let opps = OpportunityBuilder.build([
            job("a", thread: "T", at: day(0), event: .initialOutreach, title: "Senior iOS Developer"),
            job("b", thread: "T", at: day(1), event: .jobDetailsShared, title: nil),
            job("c", thread: "T", at: day(2), event: .rtrRequested, company: "RBC"),
        ])
        #expect(opps.count == 1)
        #expect(opps[0].events.count == 3)
        #expect(opps[0].company == "RBC")      // learned later in the thread
        #expect(opps[0].id == key("a"))
    }

    @Test func recruiterRepitchingTheSameRoleInANewThreadIsLinked() {
        let opps = OpportunityBuilder.build([
            job("a", thread: "T1", at: day(0), event: .initialOutreach, undisclosed: true, title: "Senior iOS Developer - Remote"),
            job("b", thread: "T2", at: day(7), event: .jobDetailsShared, undisclosed: true, title: "Sr iOS Developer"),
        ])
        #expect(opps.count == 1)
        #expect(opps[0].events.map(\.message.id) == ["a", "b"])
    }

    @Test func sameRecruiterDifferentRoleIsSeparate() {
        let opps = OpportunityBuilder.build([
            job("a", at: day(0), event: .initialOutreach, title: "Senior iOS Developer"),
            job("b", at: day(1), event: .initialOutreach, title: "Senior Android Developer"),
        ])
        #expect(opps.count == 2)
    }

    @Test func sameRecruiterDifferentDisclosedCompaniesAreSeparate() {
        let opps = OpportunityBuilder.build([
            job("a", at: day(0), event: .initialOutreach, company: "RBC"),
            job("b", at: day(1), event: .initialOutreach, company: "Shopify"),
        ])
        #expect(opps.count == 2)
    }

    @Test func differentAgenciesSameRoleStaySeparate() {
        // That's a duplicate to *flag*, not to merge silently.
        let opps = OpportunityBuilder.build([
            job("a", at: day(0), event: .initialOutreach, company: "Wealthsimple"),
            job("b", from: "Kevin <kevin@insightglobal.example>", at: day(1), event: .initialOutreach, company: "Wealthsimple", agency: "Insight Global"),
        ])
        #expect(opps.count == 2)
    }

    @Test func linkedInMessagesMatchRecruiterByName() {
        let opps = OpportunityBuilder.build([
            job("a", from: "Sarah Chen via LinkedIn <inmail-hit-reply@linkedin.com>", at: day(0), event: .initialOutreach,
                title: "Senior iOS Developer", recruiter: "Sarah Chen", agency: "Northbridge"),
            job("b", from: "Sarah Chen via LinkedIn <messages-noreply@linkedin.com>", at: day(2), event: .jobDetailsShared,
                title: nil, recruiter: "Sarah Chen", agency: "Northbridge"),
        ])
        #expect(opps.count == 1)
        #expect(opps[0].recruiters.count == 1)
        #expect(opps[0].recruiters[0].email == nil)   // never "linkedin.com"
    }

    @Test func shortenedLinkedInNamesAreTheSameRecruiter() {
        #expect(Recruiter.sameName("Elena Hartley", "Elena H."))
        #expect(Recruiter.sameName("elena hartley", "Elena Hartley"))
        #expect(!Recruiter.sameName("Elena Hartley", "Elena Morris"))
        #expect(!Recruiter.sameName("Elena", "Elena Hartley"))      // first name alone is too weak
        let opps = OpportunityBuilder.build([
            job("a", from: "Elena Hartley via LinkedIn <inmail-hit-reply@linkedin.com>", at: day(0), event: .interviewScheduled,
                company: "Corvid Pay", recruiter: "Elena Hartley", agency: "Corvid Pay", round: 1),
            job("b", from: "Elena H. via LinkedIn <messages-noreply@linkedin.com>", at: day(13), event: .initialOutreach,
                company: "Corvid Pay", recruiter: "Elena H.", agency: nil),
        ])
        #expect(opps.count == 1)
        #expect(opps[0].stage == .interview1)
    }

    @Test func automatedSendersAreNotRecruiters() {
        #expect(OpportunityMatcher.isAutomated("no-reply@us.greenhouse-mail.io"))
        #expect(OpportunityMatcher.isAutomated("noreply@ashbyhq.com"))
        #expect(OpportunityMatcher.isAutomated("careers@shopify.com"))
        #expect(!OpportunityMatcher.isAutomated("priya.shah@techstaff.example"))
        #expect(!OpportunityMatcher.isAutomated("careersmith@agency.com"))
        let opps = OpportunityBuilder.build([
            job("a", from: "Brightwave <no-reply@us.greenhouse-mail.io>", at: day(0), event: .rejection, company: "Brightwave",
                recruiterEmail: "no-reply@us.greenhouse-mail.io", agency: nil),
        ])
        #expect(opps[0].recruiters.isEmpty)
    }

    @Test func directApplicationEmailsWithoutARecruiterLinkByCompanyAndTitle() {
        let ats = "Lumora <no-reply@us.greenhouse-mail.io>"
        let opps = OpportunityBuilder.build([
            job("a", from: ats, at: day(0), event: .other, company: "Lumora", title: "Senior iOS Engineer",
                recruiterEmail: "no-reply@us.greenhouse-mail.io", agency: nil),
            job("b", from: ats, at: day(20), event: .rejection, company: "Lumora", title: "Senior iOS Engineer",
                recruiterEmail: "no-reply@us.greenhouse-mail.io", agency: nil),
            job("c", from: ats, at: day(21), event: .other, company: "Lumora", title: "Staff Android Engineer",
                recruiterEmail: "no-reply@us.greenhouse-mail.io", agency: nil),
        ])
        #expect(opps.count == 2)
        #expect(opps.first { $0.title == "Senior iOS Engineer" }?.stage == .rejected)
        #expect(DuplicateDetector.groups(opps).isEmpty)
    }

    @Test func myRepliesJoinTheirThreadOnly() {
        let opps = OpportunityBuilder.build([
            job("a", thread: "T", at: day(0), event: .initialOutreach),
            mine("r1", thread: "T", at: day(1)),
            mine("r2", thread: "UNRELATED", at: day(1)),
        ])
        #expect(opps.count == 1)
        #expect(opps[0].events.map(\.message.id) == ["a", "r1"])
        #expect(opps[0].lastEvent?.isFromMe == true)
    }

    @Test func myMessageThatStartedTheThreadIsKept() {
        let opps = OpportunityBuilder.build([
            mine("m", thread: "T", at: day(0)),
            job("a", thread: "T", at: day(1), event: .jobDetailsShared),
        ])
        #expect(opps.count == 1)
        #expect(opps[0].events.map(\.message.id) == ["m", "a"])
        #expect(opps[0].stage == .discussing)
    }

    @Test func emailsFromBothAccountsCombine() {
        let opps = OpportunityBuilder.build([
            job("a", at: day(0), event: .initialOutreach, account: "one@gmail.com"),
            job("b", at: day(3), event: .jobDetailsShared, account: "two@gmail.com"),
        ])
        #expect(opps.count == 1)
        #expect(opps[0].accounts == ["one@gmail.com", "two@gmail.com"])
    }

    @Test func notJobRelatedIsIgnored() {
        let m = EmailMessage(id: "x", threadId: "t", account: "me@gmail.com", from: EmailAddress(email: "a@b.com"), subject: "", date: day(0))
        #expect(OpportunityBuilder.build([.init(message: m, extraction: .notJobRelated)]).isEmpty)
    }
}

// MARK: - Decisions

@Suite("User decisions")
struct DecisionTests {
    let items = [
        job("a", at: day(0), event: .initialOutreach, company: "Wealthsimple"),
        job("b", from: "Kevin <kevin@insightglobal.example>", at: day(1), event: .rtrRequested, company: "Wealthsimple", agency: "Insight Global"),
    ]

    @Test func mergeCombinesTimelinesAndRecruiters() {
        var d = OpportunityDecisions()
        d.merges[key("b")] = key("a")
        let opps = OpportunityBuilder.build(items, decisions: d)
        #expect(opps.count == 1)
        #expect(opps[0].id == key("a"))
        #expect(opps[0].recruiters.count == 2)
        #expect(opps[0].stage == .rtr)
    }

    @Test func detachSplitsAnEmailOut() {
        let threadItems = [
            job("a", thread: "T", at: day(0), event: .initialOutreach),
            job("b", thread: "T", at: day(1), event: .initialOutreach, title: "iOS Lead"),
        ]
        #expect(OpportunityBuilder.build(threadItems).count == 1)
        var d = OpportunityDecisions()
        d.detached = [key("b")]
        let opps = OpportunityBuilder.build(threadItems, decisions: d)
        #expect(opps.count == 2)
        #expect(Set(opps.map(\.id)) == [key("a"), key("b")])
    }

    @Test func notesAttachByMembershipSoTheySurviveRegrouping() {
        var d = OpportunityDecisions()
        d.notes[key("b")] = "Kevin pays better"
        d.merges[key("b")] = key("a")
        let o = OpportunityBuilder.build(items, decisions: d)[0]
        #expect(o.id == key("a"))
        #expect(o.notes == "Kevin pays better")
    }
}

// MARK: - Duplicates

@Suite("Duplicate detection")
struct DuplicateTests {
    @Test func sameCompanyAndTitleFromDifferentAgenciesIsAHighConfidenceDuplicate() {
        let opps = OpportunityBuilder.build([
            job("a", at: day(0), event: .initialOutreach, company: "Wealthsimple", title: "Senior iOS Developer"),
            job("b", from: "Kevin <kevin@insightglobal.example>", at: day(1), event: .initialOutreach, company: "Wealthsimple Inc.",
                title: "Sr. iOS Engineer", agency: "Insight Global"),
            job("c", from: "Bob <bob@other.com>", at: day(1), event: .initialOutreach, company: "Shopify", agency: "Other"),
        ])
        let groups = DuplicateDetector.groups(opps)
        #expect(groups.count == 1)
        #expect(Set(groups[0].members.map(\.id)) == [key("a"), key("b")])
        #expect(groups[0].level == .high)
        #expect(groups[0].reasons.contains("same company"))
    }

    @Test func undisclosedClientRolesWithSimilarDescriptionsAreFlaggedWithLowerConfidence() {
        let opps = OpportunityBuilder.build([
            job("a", at: day(0), event: .initialOutreach, undisclosed: true,
                fingerprint: "senior iOS SwiftUI Canadian bank remote 6 month contract extendable", rate: "$90/hr C2C"),
            job("b", from: "Kevin <kevin@insightglobal.example>", at: day(2), event: .initialOutreach, undisclosed: true, agency: "Insight Global",
                fingerprint: "iOS SwiftUI developer for large Canadian bank, remote, 6 months extendable", rate: "$95/hr C2C"),
            job("c", from: "Ann <ann@third.com>", at: day(2), event: .initialOutreach, undisclosed: true, agency: "Third",
                fingerprint: "iOS developer healthcare startup equity onsite Austin"),
        ])
        let groups = DuplicateDetector.groups(opps)
        #expect(groups.count == 1)
        #expect(Set(groups[0].members.map(\.id)) == [key("a"), key("b")])
        #expect(groups[0].level != .high)
        #expect(groups[0].confidence < 0.85)
    }

    @Test func markingDifferentIsRemembered() {
        let opps = OpportunityBuilder.build([
            job("a", at: day(0), event: .initialOutreach, company: "Wealthsimple"),
            job("b", from: "Kevin <kevin@insightglobal.example>", at: day(1), event: .initialOutreach, company: "Wealthsimple", agency: "IG"),
        ])
        var d = OpportunityDecisions()
        d.different.insert(.init(key("b"), key("a")))
        #expect(DuplicateDetector.groups(opps, decisions: d).isEmpty)
    }

    @Test func differentLocationsOrPlatformsAreNotDuplicates() {
        let opps = OpportunityBuilder.build([
            job("a", at: day(0), event: .initialOutreach, company: "RBC", location: "Toronto"),
            job("b", from: "K <k@x.com>", at: day(1), event: .initialOutreach, company: "RBC", agency: "X", location: "Vancouver"),
            job("c", from: "L <l@y.com>", at: day(1), event: .initialOutreach, company: "RBC", title: "Senior Android Developer", agency: "Y", location: "Toronto"),
        ])
        #expect(DuplicateDetector.groups(opps).isEmpty)
    }

    @Test func chainsDoNotDragInUnrelatedOpportunities() {
        // A≈B (same company+title) and B≈C (undisclosed, similar description) but A and C are clearly different jobs.
        let opps = OpportunityBuilder.build([
            job("a", at: day(0), event: .initialOutreach, company: "Acme", location: "Toronto", fingerprint: "Acme payments iOS team"),
            job("b", from: "K <k@x.com>", at: day(1), event: .initialOutreach, company: "Acme Bank", agency: "X", location: "Toronto",
                fingerprint: "senior iOS SwiftUI bank Toronto hybrid contract"),
            job("c", from: "L <l@y.com>", at: day(2), event: .initialOutreach, undisclosed: true, agency: "Y", location: "Toronto",
                fingerprint: "senior iOS SwiftUI bank Toronto hybrid contract extendable"),
        ])
        let all = DuplicateDetector.groups(opps)
        #expect(all.allSatisfy { $0.members.count == 2 })
        #expect(!all.contains { Set($0.members.map(\.id)) == [key("a"), key("c")] })
    }

    @Test func threeAgenciesFormOneGroup() {
        let opps = OpportunityBuilder.build([
            job("a", at: day(0), event: .initialOutreach, company: "Acme"),
            job("b", from: "K <k@x.com>", at: day(1), event: .initialOutreach, company: "Acme Bank", agency: "X"),
            job("c", from: "L <l@y.com>", at: day(2), event: .initialOutreach, company: "Acme", agency: "Y"),
        ])
        let groups = DuplicateDetector.groups(opps)
        #expect(groups.count == 1)
        #expect(groups[0].members.count == 3)
        #expect(groups[0].members.first?.id == key("a"))   // oldest first: the natural merge target
    }
}

// MARK: - Follow-ups

@Suite("Follow-up rules")
struct FollowUpTests {
    func status(_ items: [OpportunityBuilder.Item], now: Date, n: Int = 5, m: Int = 21) -> FollowUpStatus {
        FollowUpRules.status(OpportunityBuilder.build(items)[0], now: now, followUpBusinessDays: n, goneQuietDays: m, calendar: utc)
    }

    @Test func businessDayMathSkipsWeekends() {
        // Mon + 5 business days = next Mon
        #expect(FollowUpRules.addBusinessDays(5, to: day(0), calendar: utc) == day(7))
        // Fri + 1 business day = Mon
        #expect(FollowUpRules.addBusinessDays(1, to: day(4), calendar: utc) == day(7))
        #expect(FollowUpRules.businessDays(from: day(0), to: day(7), calendar: utc) == 5)
    }

    @Test func myLastMessageWithNoReplyNeedsFollowUpAfterNBusinessDays() {
        let items = [job("a", thread: "T", at: day(0), event: .initialOutreach), mine("r", thread: "T", at: day(0, hour: 2))]
        #expect(status(items, now: day(6)) == .none)                  // Sunday: only 4 business days
        let s = status(items, now: day(7, hour: 3))
        #expect(s.needsFollowUp)
        if case .needsFollowUp(let since, let due, _) = s {
            #expect(since == day(0, hour: 2))
            #expect(due == day(7, hour: 2))
        }
    }

    @Test func recruiterHasTheLastWordMeansNoFollowUp() {
        let items = [mineFirstThenRecruiter()].flatMap { $0 }
        #expect(status(items, now: day(10)) == .none)
    }

    private func mineFirstThenRecruiter() -> [OpportunityBuilder.Item] {
        [job("a", thread: "T", at: day(0), event: .initialOutreach), mine("r", thread: "T", at: day(1)),
         job("b", thread: "T", at: day(2), event: .jobDetailsShared)]
    }

    @Test func interviewThatHappenedWithNoNewsNeedsFollowUp() {
        let meeting = Meeting(start: day(1, hour: 1), end: day(1, hour: 2))
        let items = [job("a", thread: "T", at: day(0), event: .interviewScheduled, round: 1, meeting: meeting)]
        #expect(status(items, now: day(5)) == .none)
        let s = status(items, now: day(8, hour: 3))
        #expect(s.needsFollowUp)
        if case .needsFollowUp(let since, _, let reason) = s {
            #expect(since == day(1, hour: 2))
            #expect(reason.contains("Interview"))
        }
    }

    @Test func goneQuietAfterMDays() {
        let items = [job("a", thread: "T", at: day(0), event: .initialOutreach), mine("r", thread: "T", at: day(1))]
        #expect(status(items, now: day(22)).isGoneQuiet)
        let o = OpportunityBuilder.build(items)[0]
        #expect(FollowUpRules.displayStage(o, status: status(items, now: day(22))) == .goneQuiet)
    }

    @Test func closedOpportunitiesNeverNeedFollowUp() {
        let items = [job("a", thread: "T", at: day(0), event: .interviewCompleted, round: 1), job("b", thread: "T", at: day(1), event: .rejection)]
        #expect(status(items, now: day(40)) == .none)
    }

    @Test func customThresholds() {
        let items = [job("a", thread: "T", at: day(0), event: .initialOutreach), mine("r", thread: "T", at: day(0, hour: 1))]
        #expect(status(items, now: day(2, hour: 2), n: 2).needsFollowUp)
        #expect(status(items, now: day(8), m: 7).isGoneQuiet)
    }

    @Test func upcomingInterviewsAreFutureOnlyAndSorted() {
        let opps = OpportunityBuilder.build([
            job("a", thread: "A", at: day(0), event: .interviewScheduled, company: "RBC", round: 1, meeting: Meeting(start: day(3))),
            job("b", thread: "B", from: "K <k@x.com>", at: day(0), event: .interviewScheduled, company: "Acme", title: "iOS Lead", agency: "X", round: 2, meeting: Meeting(start: day(2))),
            job("c", thread: "C", from: "L <l@y.com>", at: day(0), event: .interviewScheduled, company: "Old", title: "Mobile Architect", agency: "Y", meeting: Meeting(start: day(-1))),
        ])
        let up = FollowUpRules.upcomingInterviews(opps, now: day(1))
        #expect(up.map(\.company) == ["Acme", "RBC"])
        #expect(up.first?.round == 2)
    }
}

// MARK: - Persistence of decisions

@Suite("Decision persistence")
struct DecisionPersistenceTests {
    @Test func decisionsRoundTrip() async throws {
        let store = try RadarStore.make(inMemory: true)
        try await store.recordMerge(from: "x|b", into: "x|a", at: day(1))
        try await store.recordDifferent("x|c", "x|a")
        try await store.recordNote("Call Friday", opportunityKeys: ["x|a", "x|b"], anchor: "x|a")
        try await store.recordStageOverride(.withdrawn, opportunityKeys: ["x|a"], anchor: "x|a", at: day(2))
        var d = try await store.decisions()
        #expect(d.merges == ["x|b": "x|a"])
        #expect(d.different == [.init("x|a", "x|c")])
        #expect(d.notes == ["x|a": "Call Friday"])
        #expect(d.stageOverrides["x|a"] == StageOverride(stage: .withdrawn, at: day(2)))

        try await store.recordDetach("x|b")                    // split undoes the merge
        try await store.recordStageOverride(nil, opportunityKeys: ["x|a"], anchor: "x|a")
        try await store.recordNote("", opportunityKeys: ["x|a"], anchor: "x|a")
        d = try await store.decisions()
        #expect(d.merges.isEmpty)
        #expect(d.detached == ["x|b"])
        #expect(d.stageOverrides.isEmpty)
        #expect(d.notes.isEmpty)
    }

    @Test func threadBackfillPicksUpMyRepliesOnce() async throws {
        let store = try RadarStore.make(inMemory: true)
        let outreach = EmailFixture.load("recruiter_outreach")
        try await store.upsert([outreach.message])
        let http = MockHTTPClient()
        http.on("/messages/recruiter_outreach", json: GmailFixture.messageJSON(id: "recruiter_outreach", threadId: outreach.threadId,
                                                                               from: outreach.from, subject: outreach.subject, plain: outreach.body ?? ""))
        let threadJSON = """
        {"id":"\(outreach.threadId)","messages":[
          \(GmailFixture.messageJSON(id: "recruiter_outreach", threadId: outreach.threadId, from: outreach.from, subject: outreach.subject)),
          \(GmailFixture.messageJSON(id: "my_reply", threadId: outreach.threadId, from: "Jane <me@gmail.com>", subject: "Re: role", date: Date(timeIntervalSince1970: 1_800_000_000), labels: ["SENT"]))
        ]}
        """
        http.on("/threads/\(outreach.threadId)", json: threadJSON)
        let extractor = StubExtractor { _ in Extraction(isJobRelated: true, jobTitle: "Senior iOS Developer", eventType: .initialOutreach) }
        let pipeline = ExtractionPipeline(store: store, makeClient: http.gmailClients, extractor: extractor, model: "m")
        let s = try await pipeline.run(account: "me@gmail.com")
        #expect(s.backfilledMessages == 1)
        _ = try await pipeline.run(account: "me@gmail.com")
        #expect(http.requests(matching: "/threads/\(outreach.threadId)").count == 1)
        #expect(extractor.calls == ["recruiter_outreach"])     // my reply is never sent to Claude

        let opps = OpportunityBuilder.build(try await store.opportunityItems())
        #expect(opps.count == 1)
        #expect(opps[0].lastEvent?.isFromMe == true)
        #expect(opps[0].stage == .discussing)
    }
}
