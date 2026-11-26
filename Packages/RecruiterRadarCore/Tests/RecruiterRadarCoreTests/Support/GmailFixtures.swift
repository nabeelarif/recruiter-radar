import Foundation
@testable import RecruiterRadarCore

/// Builds Gmail API JSON payloads for tests.
enum GmailFixture {
    static func b64(_ s: String) -> String { Data(s.utf8).base64URLEncoded }

    static func headers(_ h: [(String, String)]) -> String {
        h.map { #"{"name": \#(json($0.0)), "value": \#(json($0.1))}"# }.joined(separator: ",")
    }

    static func json(_ s: String) -> String {
        String(data: try! JSONEncoder().encode(s), encoding: .utf8)!
    }

    static func messageJSON(id: String, threadId: String? = nil, from: String, to: String = "me@gmail.com",
                            subject: String, date: Date = Date(timeIntervalSince1970: 1_790_000_000),
                            labels: [String] = ["INBOX"], snippet: String = "",
                            plain: String? = nil, html: String? = nil, calendar: String? = nil,
                            extraHeaders: [(String, String)] = []) -> String {
        var parts: [String] = []
        if let plain { parts.append(#"{"partId":"0","mimeType":"text/plain","body":{"size":\#(plain.utf8.count),"data":"\#(b64(plain))"}}"#) }
        if let html { parts.append(#"{"partId":"1","mimeType":"text/html","body":{"size":\#(html.utf8.count),"data":"\#(b64(html))"}}"#) }
        if let calendar { parts.append(#"{"partId":"2","mimeType":"text/calendar; method=REQUEST","body":{"size":\#(calendar.utf8.count),"data":"\#(b64(calendar))"}}"#) }
        let hdrs = headers([("From", from), ("To", to), ("Subject", subject)] + extraHeaders)
        let ms = Int(date.timeIntervalSince1970 * 1000)
        return """
        {"id":"\(id)","threadId":"\(threadId ?? id)","labelIds":\(try! String(data: JSONEncoder().encode(labels), encoding: .utf8)!),
         "snippet":\(json(snippet)),"historyId":"100","internalDate":"\(ms)",
         "payload":{"partId":"","mimeType":"multipart/alternative","headers":[\(hdrs)],"body":{"size":0},"parts":[\(parts.joined(separator: ","))]}}
        """
    }

    static func message(_ json: String) -> GmailMessage {
        try! JSONDecoder().decode(GmailMessage.self, from: Data(json.utf8))
    }
}
