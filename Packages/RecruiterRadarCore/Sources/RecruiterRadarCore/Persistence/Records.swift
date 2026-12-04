import Foundation
import SwiftData

@Model
public final class MessageRecord {
    @Attribute(.unique) public var key: String
    public var gmailID: String
    public var threadID: String
    public var account: String
    public var fromName: String?
    public var fromEmail: String
    public var toEmails: [String]
    public var replyToEmail: String?
    public var subject: String
    public var date: Date
    public var snippet: String
    public var labelIDs: [String]
    public var bodyText: String?
    public var hasCalendarInvite: Bool
    public var calendarText: String?
    /// When a missing invite file was last asked for, so one that Gmail can't supply is asked for once.
    public var inviteCheckedAt: Date?
    public var isBulk: Bool
    public var fetchedAt: Date

    public init(_ m: EmailMessage, fetchedAt: Date = .now) {
        key = Self.key(account: m.account, id: m.id)
        gmailID = m.id; threadID = m.threadId; account = m.account
        fromName = m.from.name; fromEmail = m.from.email
        toEmails = m.to.map(\.email); replyToEmail = m.replyTo?.email
        subject = m.subject; date = m.date; snippet = m.snippet; labelIDs = m.labelIds
        bodyText = m.bodyText; hasCalendarInvite = m.hasCalendarInvite; calendarText = m.calendarText
        isBulk = m.isBulk; self.fetchedAt = fetchedAt
    }

    func update(from m: EmailMessage) {
        labelIDs = m.labelIds
        snippet = m.snippet
        if m.bodyText != nil { bodyText = m.bodyText }
        if m.calendarText != nil { calendarText = m.calendarText }
        hasCalendarInvite = hasCalendarInvite || m.hasCalendarInvite
    }

    public static func key(account: String, id: String) -> String { "\(account.lowercased())|\(id)" }

    public var message: EmailMessage {
        EmailMessage(id: gmailID, threadId: threadID, account: account,
                     from: EmailAddress(name: fromName, email: fromEmail),
                     to: toEmails.map { EmailAddress(email: $0) },
                     replyTo: replyToEmail.map { EmailAddress(email: $0) },
                     subject: subject, date: date, snippet: snippet, labelIds: labelIDs,
                     bodyText: bodyText, hasCalendarInvite: hasCalendarInvite,
                     calendarText: calendarText, isBulk: isBulk)
    }
}

@Model
public final class SyncStateRecord {
    @Attribute(.unique) public var account: String
    public var historyID: String?
    public var scopeFingerprint: String?
    public var lastSyncAt: Date?
    public var lastFullSyncAt: Date?
    public var lastError: String?

    public init(account: String) { self.account = account }
}

/// Per-message processing cache: pre-filter verdict and (for candidates) the Claude extraction.
@Model
public final class ProcessingRecord {
    @Attribute(.unique) public var key: String
    public var account: String
    public var gmailID: String
    public var threadID: String
    public var prefilterVersion: Int
    public var prefilterPassed: Bool
    public var prefilterScore: Int
    public var prefilterReasons: [String]
    public var extractionJSON: Data?
    /// A `ReplyCheck`, only for my replies to interview invitations.
    public var replyCheckJSON: Data?
    public var isJobRelated: Bool?
    public var model: String?
    public var extractedAt: Date?
    public var lastError: String?
    public var attempts: Int

    public init(account: String, gmailID: String, threadID: String, prefilter: PrefilterResult) {
        key = MessageRecord.key(account: account, id: gmailID)
        self.account = account; self.gmailID = gmailID; self.threadID = threadID
        prefilterVersion = PreFilter.version
        prefilterPassed = prefilter.isCandidate
        prefilterScore = prefilter.score
        prefilterReasons = prefilter.reasons
        attempts = 0
    }
}

public struct ProcessingState: Equatable, Sendable {
    public var account: String
    public var gmailID: String
    public var threadID: String
    public var prefilterVersion: Int
    public var prefilterPassed: Bool
    public var prefilterScore: Int
    public var prefilterReasons: [String]
    public var extraction: Extraction?
    public var replyCheck: ReplyCheck?
    public var model: String?
    public var extractedAt: Date?
    public var lastError: String?
    public var attempts: Int
}

/// A user decision (merge, "different", split, note, stage override). Survives every rebuild.
@Model
public final class UserDecisionRecord {
    @Attribute(.unique) public var key: String     // "<kind>|<subject>"
    public var kind: String
    public var subject: String
    public var value: String
    public var date: Date

    public init(kind: String, subject: String, value: String, date: Date) {
        self.key = Self.key(kind: kind, subject: subject)
        self.kind = kind; self.subject = subject; self.value = value; self.date = date
    }

    static func key(kind: String, subject: String) -> String { "\(kind)|\(subject)" }
}

/// Job threads whose full message list (incl. my replies) has been fetched once.
@Model
public final class ThreadBackfillRecord {
    @Attribute(.unique) public var key: String     // "<account>|<threadID>"
    public var fetchedAt: Date
    public init(key: String, fetchedAt: Date) { self.key = key; self.fetchedAt = fetchedAt }
}

/// One of my replies waiting to be checked for an agreed interview time.
public struct ReplyToCheck: Equatable, Sendable {
    public var reply: EmailMessage
    /// The invitation, then anything else the recruiter wrote before my reply.
    public var earlier: [EmailMessage]
}

public struct ExtractedMessage: Equatable, Sendable, Identifiable {
    public var id: String { message.id }
    public var message: EmailMessage
    public var extraction: Extraction
}

public struct SyncState: Equatable, Sendable {
    public var account: String
    public var historyID: String?
    public var scopeFingerprint: String?
    public var lastSyncAt: Date?
    public var lastFullSyncAt: Date?
    public var lastError: String?

    public init(account: String, historyID: String? = nil, scopeFingerprint: String? = nil,
                lastSyncAt: Date? = nil, lastFullSyncAt: Date? = nil, lastError: String? = nil) {
        self.account = account; self.historyID = historyID; self.scopeFingerprint = scopeFingerprint
        self.lastSyncAt = lastSyncAt; self.lastFullSyncAt = lastFullSyncAt; self.lastError = lastError
    }
}

public enum RadarSchema {
    public static let models: [any PersistentModel.Type] = [MessageRecord.self, SyncStateRecord.self, ProcessingRecord.self, UserDecisionRecord.self, ThreadBackfillRecord.self]
}
