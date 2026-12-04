import Foundation

public enum GmailError: Error, Equatable, Sendable, LocalizedError {
    case historyExpired
    public var errorDescription: String? { "Gmail history is too old; a full resync is needed." }
}

/// Thin, typed wrapper over the Gmail REST API (read-only endpoints only).
public struct GmailClient: Sendable {
    public let account: String
    private let http: any HTTPClient
    private let tokens: any AccessTokenSource
    private let retry: RetryPolicy
    private let baseURL: URL
    private let budget: QuotaBudget?
    /// How many times to pause-and-resume on rate limits before giving up on one request.
    private let maxRateLimitPauses: Int

    public static let metadataHeaders = ["From", "To", "Cc", "Subject", "Date", "List-Unsubscribe", "Content-Type", "Reply-To"]

    public init(account: String, http: any HTTPClient, tokens: any AccessTokenSource,
                retry: RetryPolicy = .default,
                budget: QuotaBudget? = nil,
                maxRateLimitPauses: Int = 8,
                baseURL: URL = URL(string: "https://gmail.googleapis.com/gmail/v1/users/me")!) {
        self.account = account
        self.http = http
        self.tokens = tokens
        var retry = retry
        if budget != nil { retry.retriesRateLimits = false }
        self.retry = retry
        self.budget = budget
        self.maxRateLimitPauses = maxRateLimitPauses
        self.baseURL = baseURL
    }

    /// Seconds to pause the account after the n-th consecutive rate-limit response (60s, 90s, 135s … max 5 min).
    static func pauseSeconds(afterRateLimit n: Int) -> TimeInterval {
        min(300, 60 * pow(1.5, Double(max(0, n - 1))))
    }

    // MARK: Endpoints

    public func profile() async throws -> GmailProfile {
        try await get("profile", cost: GmailCost.profile)
    }

    public func labels() async throws -> [GmailLabel] {
        let list: GmailLabelList = try await get("labels", cost: GmailCost.labelsList)
        return list.labels ?? []
    }

    public func listMessages(query: String, pageToken: String? = nil, maxResults: Int = 500) async throws -> GmailMessageList {
        var items = [URLQueryItem(name: "q", value: query), URLQueryItem(name: "maxResults", value: String(maxResults))]
        if let pageToken { items.append(URLQueryItem(name: "pageToken", value: pageToken)) }
        return try await get("messages", items, cost: GmailCost.messagesList)
    }

    /// Pages through every message matching `query`, up to `limit`.
    public func allMessageRefs(query: String, limit: Int = 20_000) async throws -> [GmailMessageRef] {
        var refs: [GmailMessageRef] = []
        var token: String?
        repeat {
            let page = try await listMessages(query: query, pageToken: token)
            refs += page.messages ?? []
            token = page.nextPageToken
        } while token != nil && refs.count < limit
        return Array(refs.prefix(limit))
    }

    public func message(id: String, format: GmailMessageFormat = .metadata) async throws -> GmailMessage {
        try await get("messages/\(id)", Self.formatItems(format),
                      cost: format == .metadata ? GmailCost.messagesGetMetadata : GmailCost.messagesGetFull)
    }

    /// The whole email, with its calendar invite downloaded when Gmail only points to the file.
    public func fullMessage(id: String) async throws -> EmailMessage {
        let raw = try await message(id: id, format: .full)
        var m = EmailMessage(gmail: raw, account: account)
        guard m.calendarText == nil, let payload = raw.payload else { return m }
        // Several parts usually hold copies of the same invite, so the first that downloads will do.
        for attachment in MIMEWalker.walk(payload).calendarAttachmentIDs {
            let data = try await Self.ifExists { try await self.attachment(messageID: id, id: attachment) }
            guard let data, !data.isEmpty else { continue }
            m.calendarText = String(decoding: data, as: UTF8.self)
            break
        }
        return m
    }

    public func attachment(messageID: String, id: String) async throws -> Data {
        let body: GmailBody = try await get("messages/\(messageID)/attachments/\(id)", cost: GmailCost.attachmentsGet)
        return body.data.flatMap { Data(base64URLEncoded: $0) } ?? Data()
    }

    public func thread(id: String, format: GmailMessageFormat = .metadata) async throws -> GmailThread {
        try await get("threads/\(id)", Self.formatItems(format),
                      cost: format == .metadata ? GmailCost.threadsGetMetadata : GmailCost.threadsGetFull)
    }

    private static func formatItems(_ format: GmailMessageFormat) -> [URLQueryItem] {
        var items = [URLQueryItem(name: "format", value: format.rawValue)]
        if format == .metadata {
            items += metadataHeaders.map { URLQueryItem(name: "metadataHeaders", value: $0) }
        }
        return items
    }

    /// New messages and label changes since `startHistoryId`, plus the newest history id.
    public func changes(since startHistoryId: String) async throws -> GmailChanges {
        var changes = GmailChanges()
        var seen = Set<String>()
        var token: String?
        repeat {
            var items = [URLQueryItem(name: "startHistoryId", value: startHistoryId),
                         URLQueryItem(name: "maxResults", value: "500")]
            items += ["messageAdded", "labelAdded", "labelRemoved"].map { URLQueryItem(name: "historyTypes", value: $0) }
            if let token { items.append(URLQueryItem(name: "pageToken", value: token)) }
            let page: GmailHistoryList
            do {
                page = try await get("history", items, cost: GmailCost.historyList)
            } catch let e as HTTPError where e.status == 404 {
                throw GmailError.historyExpired
            }
            for rec in page.history ?? [] {
                for added in rec.messagesAdded ?? [] where seen.insert(added.message.id).inserted {
                    changes.added.append(added.message)
                }
                changes.labelsAdded += rec.labelsAdded ?? []
                changes.labelsRemoved += rec.labelsRemoved ?? []
            }
            changes.latestHistoryId = page.historyId ?? changes.latestHistoryId
            token = page.nextPageToken
        } while token != nil
        return changes
    }

    /// nil when Gmail says the item no longer exists (deleted since it was listed, or a replaced draft).
    static func ifExists<T: Sendable>(_ fetch: @Sendable () async throws -> T) async throws -> T? {
        do { return try await fetch() } catch let e as HTTPError where e.status == 404 { return nil }
    }

    // MARK: Plumbing

    private func get<T: Decodable>(_ path: String, _ query: [URLQueryItem] = [], cost: Int) async throws -> T {
        var comps = URLComponents(url: baseURL.appendingPathComponent(path), resolvingAgainstBaseURL: false)!
        if !query.isEmpty { comps.queryItems = query }
        var reauthorized = false
        var rateLimitPauses = 0
        while true {
            try await budget?.spend(cost)
            var req = URLRequest(url: comps.url!)
            req.setValue("Bearer \(try await tokens.accessToken(for: account))", forHTTPHeaderField: "Authorization")
            req.setValue("application/json", forHTTPHeaderField: "Accept")
            do {
                let (data, _) = try await retry.run(http, req)
                return try JSONDecoder().decode(T.self, from: data)
            } catch let e as HTTPError where e.status == 401 && !reauthorized {
                reauthorized = true
                await tokens.invalidate(account: account)
            } catch let e as HTTPError where e.isRateLimit && budget != nil && rateLimitPauses < maxRateLimitPauses {
                rateLimitPauses += 1
                await budget?.pause(for: Self.pauseSeconds(afterRateLimit: rateLimitPauses))
            }
        }
    }
}
