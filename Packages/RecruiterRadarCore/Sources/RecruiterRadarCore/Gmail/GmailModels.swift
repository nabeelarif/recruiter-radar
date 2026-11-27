import Foundation

public struct GmailProfile: Decodable, Equatable, Sendable {
    public let emailAddress: String
    public let messagesTotal: Int?
    public let historyId: String
}

public struct GmailMessageRef: Decodable, Hashable, Sendable {
    public let id: String
    public let threadId: String
}

public struct GmailMessageList: Decodable, Sendable {
    public let messages: [GmailMessageRef]?
    public let nextPageToken: String?
    public let resultSizeEstimate: Int?
}

public struct GmailHeader: Decodable, Equatable, Sendable {
    public let name: String
    public let value: String
}

public struct GmailBody: Decodable, Equatable, Sendable {
    public let size: Int?
    public let data: String?
    public let attachmentId: String?
}

public struct GmailPart: Decodable, Equatable, Sendable {
    public let partId: String?
    public let mimeType: String?
    public let filename: String?
    public let headers: [GmailHeader]?
    public let body: GmailBody?
    public let parts: [GmailPart]?
}

public struct GmailMessage: Decodable, Equatable, Sendable {
    public let id: String
    public let threadId: String
    public let labelIds: [String]?
    public let snippet: String?
    public let historyId: String?
    public let internalDate: String?
    public let payload: GmailPart?
}

public struct GmailThread: Decodable, Sendable {
    public let id: String
    public let messages: [GmailMessage]?
}

public struct GmailLabel: Decodable, Equatable, Sendable {
    public let id: String
    public let name: String
    public let type: String?
}

struct GmailLabelList: Decodable { let labels: [GmailLabel]? }

public struct GmailHistoryList: Decodable, Sendable {
    public struct Record: Decodable, Sendable {
        public struct Added: Decodable, Sendable {
            public let message: GmailMessageRef
        }
        public let id: String
        public let messagesAdded: [Added]?
        public let labelsAdded: [GmailLabelChange]?
        public let labelsRemoved: [GmailLabelChange]?
    }
    public let history: [Record]?
    public let nextPageToken: String?
    public let historyId: String?
}

/// Labels put on, or taken off, a message that already existed.
public struct GmailLabelChange: Decodable, Sendable {
    public let message: GmailMessageRef
    public let labelIds: [String]?
}

/// Everything the History API reported since a given point, across all pages.
public struct GmailChanges: Sendable {
    public var added: [GmailMessageRef] = []
    public var labelsAdded: [GmailLabelChange] = []
    public var labelsRemoved: [GmailLabelChange] = []
    public var latestHistoryId: String?

    public var isEmpty: Bool { added.isEmpty && labelsAdded.isEmpty && labelsRemoved.isEmpty }
}

public enum GmailMessageFormat: String, Sendable {
    case metadata, full
}
