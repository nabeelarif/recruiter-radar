import Foundation
@testable import RecruiterRadarCore

struct EmailFixture: Decodable {
    let id: String
    let threadId: String
    let from: String
    let subject: String
    let date: String
    let snippet: String
    let body: String?
    let labels: [String]
    let bulk: Bool
    let calendar: String?
    let expectCandidate: Bool
    let needsJobThread: Bool

    var message: EmailMessage {
        EmailMessage(id: id, threadId: threadId, account: "me@gmail.com", from: EmailAddress(parsing: from),
                     subject: subject, date: ISO8601DateFormatter().date(from: date)!, snippet: snippet,
                     labelIds: labels, bodyText: body, hasCalendarInvite: calendar != nil, calendarText: calendar, isBulk: bulk)
    }

    static func url(_ sub: String) -> URL {
        Bundle.module.url(forResource: "Fixtures", withExtension: nil)!.appendingPathComponent(sub)
    }

    static func load(_ name: String) -> EmailFixture {
        try! JSONDecoder().decode(EmailFixture.self, from: Data(contentsOf: url("emails/\(name).json")))
    }

    static func all() -> [EmailFixture] {
        let dir = url("emails")
        let files = try! FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "json" }.sorted { $0.lastPathComponent < $1.lastPathComponent }
        return files.map { try! JSONDecoder().decode(EmailFixture.self, from: Data(contentsOf: $0)) }
    }

    static func claudeResponse(_ name: String) -> Data {
        try! Data(contentsOf: url("claude/\(name).json"))
    }
}

/// Scripted extractor for pipeline tests.
final class StubExtractor: EmailExtracting, @unchecked Sendable {
    private let lock = NSLock()
    private(set) var calls: [String] = []
    let handler: @Sendable (EmailMessage) throws -> Extraction
    init(_ handler: @escaping @Sendable (EmailMessage) throws -> Extraction) { self.handler = handler }
    func extract(_ message: EmailMessage) async throws -> Extraction {
        lock.withLock { calls.append(message.id) }
        return try handler(message)
    }
}
