import Foundation
import RecruiterRadarCore

/// Fictional data for `--demo` mode (screenshots, trying the app without keys). Nothing here is real.
enum DemoData {
    static let accounts = ["jane.dev@gmail.com", "jane.contracts@gmail.com"]

    static func items(now: Date = .now) -> [OpportunityBuilder.Item] {
        var out: [OpportunityBuilder.Item] = []
        var n = 0
        let cal = Calendar.current
        func day(_ d: Double, _ hour: Double = 10) -> Date {
            cal.startOfDay(for: now).addingTimeInterval(d * 86_400 + hour * 3_600)
        }
        func recruiter(_ thread: String, _ account: Int = 0, from: String, subject: String, snippet: String, at: Date, _ e: Extraction) {
            n += 1
            let m = EmailMessage(id: "demo-\(n)", threadId: thread, account: accounts[account], from: EmailAddress(parsing: from),
                                 subject: subject, date: at, snippet: snippet, labelIds: ["INBOX"], bodyText: snippet)
            out.append(.init(message: m, extraction: e))
        }
        func me(_ thread: String, _ account: Int = 0, subject: String, snippet: String, at: Date) {
            n += 1
            let m = EmailMessage(id: "demo-\(n)", threadId: thread, account: accounts[account],
                                 from: EmailAddress(name: "Jane Developer", email: accounts[account]),
                                 subject: subject, date: at, snippet: snippet, labelIds: ["SENT"], bodyText: snippet)
            out.append(.init(message: m, extraction: nil))
        }
        func x(_ type: EventType, _ company: String?, _ title: String, _ name: String, _ email: String, _ agency: String?,
               location: String? = nil, mode: WorkMode = .unknown, pay: String? = nil, round: Int? = nil,
               meeting: Meeting? = nil, summary: String, fingerprint: String? = nil, action: ActionRequest? = nil) -> Extraction {
            Extraction(isJobRelated: true, confidence: 0.95, recruiterName: name, recruiterEmail: email.isEmpty ? nil : email, agency: agency,
                       company: company, isUndisclosedClient: company == nil, jobTitle: title, location: location, workMode: mode,
                       compensation: pay, eventType: type, interviewRound: round, meeting: meeting, summary: summary,
                       roleFingerprint: fingerprint, action: action)
        }

        // 1. Polar Fintech — moving fast, interview tomorrow.
        let maya = ("Maya Chen <maya.chen@talentbridge.example>", "Maya Chen", "maya.chen@talentbridge.example", "TalentBridge")
        recruiter("polar", from: maya.0, subject: "Senior iOS Developer – Polar Fintech (Toronto, hybrid)",
                  snippet: "Hi Jane, I'm working on a Senior iOS role at Polar Fintech — SwiftUI, TCA, payments. 12-month contract, $95–105/hr.",
                  at: day(-12), x(.initialOutreach, "Polar Fintech", "Senior iOS Developer", maya.1, maya.2, maya.3, location: "Toronto, ON",
                                  mode: .hybrid, pay: "$95–105/hr", summary: "Maya pitches a 12-month Senior iOS contract at Polar Fintech.",
                                  fingerprint: "senior iOS SwiftUI TCA payments fintech Toronto hybrid 12 month contract"))
        me("polar", subject: "Re: Senior iOS Developer – Polar Fintech", snippet: "Hi Maya, sounds great — resume attached. Available for a call Thursday.", at: day(-11, 14))
        recruiter("polar", from: maya.0, subject: "RTR – Polar Fintech", snippet: "Please confirm you give TalentBridge the right to represent you for this role.",
                  at: day(-10), x(.rtrRequested, "Polar Fintech", "Senior iOS Developer", maya.1, maya.2, maya.3, summary: "Maya asks for the right-to-represent confirmation."))
        me("polar", subject: "Re: RTR – Polar Fintech", snippet: "I give TalentBridge the right to represent me for the Senior iOS Developer role at Polar Fintech.", at: day(-10, 11))
        recruiter("polar", from: maya.0, subject: "Submitted to Polar Fintech", snippet: "Great news — your profile is with the hiring manager.",
                  at: day(-8), x(.submittedToClient, "Polar Fintech", "Senior iOS Developer", maya.1, maya.2, maya.3, summary: "Maya submitted the profile to the hiring manager."))
        recruiter("polar", from: maya.0, subject: "Interview confirmed – Polar Fintech round 1",
                  snippet: "First round with the mobile lead is confirmed for tomorrow at 2 pm on Zoom.",
                  at: day(-1, 16), x(.interviewScheduled, "Polar Fintech", "Senior iOS Developer", maya.1, maya.2, maya.3, round: 1,
                                     meeting: Meeting(start: day(1, 14), end: day(1, 15), platform: "Zoom", joinURL: "https://zoom.us/j/0000000000"),
                                     summary: "First-round interview with the mobile lead confirmed for tomorrow, 2 pm, Zoom."))

        // 2 + 3. Northwind Bank — same role from two agencies (duplicate); waiting on Daniel.
        let daniel = ("Daniel Ortiz <dortiz@apexstaffing.example>", "Daniel Ortiz", "dortiz@apexstaffing.example", "Apex Staffing")
        recruiter("northwind-a", 1, from: daniel.0, subject: "iOS Lead – Northwind Bank – Remote (Canada)",
                  snippet: "Northwind Bank is hiring an iOS Lead to own their retail banking app. Remote, $120–130/hr C2C.",
                  at: day(-20), x(.initialOutreach, "Northwind Bank", "iOS Lead", daniel.1, daniel.2, daniel.3, location: "Remote (Canada)",
                                  mode: .remote, pay: "$120–130/hr C2C", summary: "Daniel pitches an iOS Lead contract at Northwind Bank."))
        recruiter("northwind-a", 1, from: daniel.0, subject: "Re: iOS Lead – Northwind Bank", snippet: "Here's the full JD — team of 6, SwiftUI migration, accessibility focus.",
                  at: day(-19), x(.jobDetailsShared, "Northwind Bank", "iOS Lead", daniel.1, daniel.2, daniel.3, summary: "Daniel shares the full job description."))
        me("northwind-a", 1, subject: "Re: iOS Lead – Northwind Bank", snippet: "Thanks Daniel — very interested. What's the interview process?", at: day(-18, 9))
        let priya = ("Priya Nair <priya@horizontalent.example>", "Priya Nair", "priya@horizontalent.example", "Horizon Talent")
        recruiter("northwind-b", from: priya.0, subject: "Lead iOS Engineer opportunity – Northwind Bank",
                  snippet: "I have an exclusive Lead iOS Engineer role with Northwind Bank, fully remote.",
                  at: day(-15), x(.initialOutreach, "Northwind Bank Inc.", "Lead iOS Engineer", priya.1, priya.2, priya.3, location: "Remote",
                                  mode: .remote, pay: "$125/hr", summary: "Priya pitches what looks like the same Northwind Bank lead role."))

        // 4. Lumen Health — deep in interviews.
        let sarah = ("Sarah Kim <sarah.kim@lumenhealth.example>", "Sarah Kim", "sarah.kim@lumenhealth.example", "Lumen Health")
        recruiter("lumen", from: sarah.0, subject: "Thanks for meeting the team!", snippet: "The team loved your system design session — moving you to the final round.",
                  at: day(-6), x(.interviewCompleted, "Lumen Health", "Staff Mobile Engineer", sarah.1, sarah.2, sarah.3, location: "Montreal, QC",
                                 mode: .hybrid, pay: "$185k–205k + equity", round: 2, summary: "Round 2 went well; moving to the final round."))
        recruiter("lumen", from: sarah.0, subject: "Final round – Lumen Health", snippet: "Final round with the CTO is booked for Monday at 11 am on Microsoft Teams.",
                  at: day(-1, 11), x(.interviewScheduled, "Lumen Health", "Staff Mobile Engineer", sarah.1, sarah.2, sarah.3, round: 3,
                                     meeting: Meeting(start: day(3, 11), end: day(3, 12), platform: "Microsoft Teams"),
                                     summary: "Final interview with the CTO booked on Teams."))

        // 5. Arcadia Games — offer.
        let tom = ("Tom Becker <tom@arcadiagames.example>", "Tom Becker", "tom@arcadiagames.example", "Arcadia Games")
        recruiter("arcadia", from: tom.0, subject: "Senior Swift Engineer at Arcadia Games", snippet: "We'd love to talk about our Senior Swift Engineer opening on the game client team.",
                  at: day(-30), x(.initialOutreach, "Arcadia Games", "Senior Swift Engineer", tom.1, tom.2, tom.3, location: "Remote", mode: .remote,
                                  summary: "Tom reaches out about a Senior Swift Engineer opening."))
        recruiter("arcadia", from: tom.0, subject: "Round 2 feedback", snippet: "Great news — the panel was unanimous.",
                  at: day(-10), x(.interviewCompleted, "Arcadia Games", "Senior Swift Engineer", tom.1, tom.2, tom.3, round: 2, summary: "Panel feedback after round 2 is very positive."))
        recruiter("arcadia", from: tom.0, subject: "Your offer from Arcadia Games 🎉", snippet: "We're thrilled to offer you the Senior Swift Engineer position — details attached.",
                  at: day(-1, 15), x(.offer, "Arcadia Games", "Senior Swift Engineer", tom.1, tom.2, tom.3, pay: "$178k + bonus",
                                     summary: "Arcadia Games sends a written offer."))

        // 6. Kestrel Labs — rejected after round 1.
        let rita = ("Rita Gomez <rita@kestrellabs.example>", "Rita Gomez", "rita@kestrellabs.example", "Kestrel Labs")
        recruiter("kestrel", from: rita.0, subject: "Interview – Mobile Architect", snippet: "Round 1 is scheduled with the platform team.",
                  at: day(-16), x(.interviewScheduled, "Kestrel Labs", "Mobile Architect", rita.1, rita.2, rita.3, round: 1,
                                  meeting: Meeting(start: day(-14, 15), platform: "Google Meet"), summary: "Round 1 scheduled with the platform team."))
        recruiter("kestrel", from: rita.0, subject: "Update on your application", snippet: "Unfortunately we've decided to move forward with another candidate.",
                  at: day(-4), x(.rejection, "Kestrel Labs", "Mobile Architect", rita.1, rita.2, rita.3, summary: "Kestrel Labs decided to go with another candidate."))

        // 7 + 8. Undisclosed client — similar pitch from two agencies (medium-confidence duplicate).
        let omar = ("Omar Haddad <omar@insightrecruit.example>", "Omar Haddad", "omar@insightrecruit.example", "Insight Recruit")
        recruiter("undisclosed-a", 1, from: omar.0, subject: "RTR – Senior iOS Developer – confidential banking client",
                  snippet: "Before I submit you, please confirm the right to represent for the Senior iOS role with our banking client.",
                  at: day(-3), x(.rtrRequested, nil, "Senior iOS Developer", omar.1, omar.2, omar.3, location: "Toronto, ON", mode: .hybrid,
                                 pay: "$95/hr inc.", summary: "Omar requests RTR for a confidential banking client.",
                                 fingerprint: "senior iOS SwiftUI large Canadian bank Toronto hybrid contract mobile banking app",
                                 action: ActionRequest(kind: .sign, detail: "Confirm the right to represent before Omar can submit you",
                                                       deadline: day(2, 17))))
        let lena = ("Lena Park <lena@novastaffing.example>", "Lena Park", "lena@novastaffing.example", "Nova Staffing")
        recruiter("undisclosed-b", from: lena.0, subject: "Senior iOS Developer – bank – Toronto hybrid",
                  snippet: "Large Canadian bank needs a Senior iOS dev for their mobile banking app. Hybrid Toronto, $92/hr.",
                  at: day(-2), x(.initialOutreach, nil, "Sr. iOS Developer", lena.1, lena.2, lena.3, location: "Toronto", mode: .hybrid,
                                 pay: "$92/hr", summary: "Lena pitches a Senior iOS contract with a large Canadian bank.",
                                 fingerprint: "senior iOS SwiftUI Canadian bank mobile banking app Toronto hybrid contract"))

        // 9. Brightline Retail — fresh LinkedIn InMail.
        recruiter("brightline", from: "Jordan Lee via LinkedIn <inmail-hit-reply@linkedin.com>", subject: "iOS Developer at Brightline Retail",
                  snippet: "Jordan Lee: Hi Jane, your SwiftUI work caught my eye — open to a chat about Brightline?",
                  at: now.addingTimeInterval(-3 * 3_600), x(.initialOutreach, "Brightline Retail", "iOS Developer", "Jordan Lee", "", "Brightline Retail", location: "Vancouver, BC",
                                   summary: "Jordan reaches out on LinkedIn about an iOS role at Brightline."))

        // 10. Summit Insurance — submitted, waiting on the recruiter.
        let alex = ("Alex Morgan <alex@peakpeople.example>", "Alex Morgan", "alex@peakpeople.example", "Peak People")
        recruiter("summit", 1, from: alex.0, subject: "Senior iOS Developer – Summit Insurance", snippet: "Summit is modernising its claims app. Contract-to-hire, hybrid Ottawa.",
                  at: day(-14), x(.initialOutreach, "Summit Insurance", "Senior iOS Developer", alex.1, alex.2, alex.3, location: "Ottawa, ON",
                                  mode: .hybrid, summary: "Alex pitches a contract-to-hire role at Summit Insurance."))
        recruiter("summit", 1, from: alex.0, subject: "Submitted!", snippet: "You're submitted to Summit — I'll update you as soon as I hear back.",
                  at: day(-12), x(.submittedToClient, "Summit Insurance", "Senior iOS Developer", alex.1, alex.2, alex.3, summary: "Alex submitted the profile to Summit."))
        me("summit", 1, subject: "Re: Submitted!", snippet: "Hi Alex, any update from Summit?", at: day(-9, 10))

        // 11. Orbit Media — gone quiet.
        recruiter("orbit", from: "Chris Wu <chris@orbitmedia.example>", subject: "iOS Engineer – Orbit Media", snippet: "Would you be interested in our streaming app team?",
                  at: day(-40), x(.initialOutreach, "Orbit Media", "iOS Engineer", "Chris Wu", "chris@orbitmedia.example", "Orbit Media",
                                  summary: "Chris asks about interest in the streaming app team."))

        // 12. Cedar Health — details shared.
        let nina = ("Nina Patel <nina@cedarhealth.example>", "Nina Patel", "nina@cedarhealth.example", "Cedar Health")
        recruiter("cedar", from: nina.0, subject: "Senior Mobile Developer – Cedar Health", snippet: "Thanks for your interest! Here are the details on the patient app role.",
                  at: day(-5), x(.jobDetailsShared, "Cedar Health", "Senior Mobile Developer", nina.1, nina.2, nina.3, location: "Remote", mode: .remote,
                                 pay: "$150k–170k", summary: "Nina shares details for the patient app role."))

        // 13. Harbor Logistics — outreach.
        recruiter("harbor", 1, from: "Sam Rivera <sam@bluewaverecruiting.example>", subject: "iOS Developer – Harbor Logistics",
                  snippet: "Harbor Logistics needs an iOS dev for their driver app. 6 months, remote.",
                  at: day(-6), x(.initialOutreach, "Harbor Logistics", "iOS Developer", "Sam Rivera", "sam@bluewaverecruiting.example", "BlueWave Recruiting",
                                 location: "Remote", mode: .remote, pay: "$85/hr", summary: "Sam pitches a 6-month driver-app contract."))

        // 15. Meridian Maps — invited to book a call.
        recruiter("meridian", from: "Casey Brooks <casey@meridianmaps.example>", subject: "Next step – Sr. iOS Engineer",
                  snippet: "Thanks for applying! The next step is a 30 min call with me. Please pick a time.",
                  at: now.addingTimeInterval(-26 * 3_600), x(.interviewInvitation, "Meridian Maps", "Sr. iOS Engineer", "Casey Brooks",
                                  "casey@meridianmaps.example", "Meridian Maps", round: 1,
                                  summary: "Casey invites you to book a 30-minute screening call.",
                                  action: ActionRequest(kind: .schedule, detail: "Pick a time for a 30-minute call with Casey",
                                                        link: "https://calendly.example/casey/30min")))

        // 14. Vela Travel — interview happened, no news since.
        let ivy = ("Ivy Chen <ivy@velatravel.example>", "Ivy Chen", "ivy@velatravel.example", "Vela Travel")
        recruiter("vela", from: ivy.0, subject: "Interview – Lead iOS Engineer", snippet: "You're booked with the engineering manager.",
                  at: day(-13), x(.interviewScheduled, "Vela Travel", "Lead iOS Engineer", ivy.1, ivy.2, ivy.3, location: "Remote", mode: .remote, round: 1,
                                  meeting: Meeting(start: day(-10, 15), end: day(-10, 16), platform: "Google Meet"),
                                  summary: "First interview with the engineering manager booked."))
        return out
    }

    @MainActor
    static func seed(_ store: RadarStore) async throws {
        for item in items() {
            try await store.upsert([item.message])
            if let e = item.extraction {
                try await store.recordPrefilter(item.message, result: PrefilterResult(isCandidate: true, score: 10, reasons: ["demo"]))
                try await store.recordExtraction(account: item.message.account, id: item.message.id, extraction: e, model: "demo")
            } else {
                try await store.recordPrefilter(item.message, result: PrefilterResult(isCandidate: false, score: 0, reasons: ["sent by me"]))
            }
        }
        // A note, to show what notes look like.
        let polarFirst = MessageRecord.key(account: accounts[0], id: "demo-1")
        try await store.recordNote("Rate: pushing for $105/hr. Ask about the TCA migration timeline.", opportunityKeys: [polarFirst], anchor: polarFirst)
    }
}
