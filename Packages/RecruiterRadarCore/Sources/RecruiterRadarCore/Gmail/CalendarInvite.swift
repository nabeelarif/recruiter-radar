import Foundation

/// The facts of an emailed calendar invite (an .ics file), read on this Mac.
public struct CalendarInvite: Equatable, Hashable, Sendable {
    /// The same for every update and cancellation of one event.
    public var uid: String?
    public var title: String?
    public var start: Date
    public var end: Date?
    public var isCancelled: Bool
    public var platform: String?
    public var joinURL: String?

    public var meeting: Meeting { Meeting(start: start, end: end, platform: platform, joinURL: joinURL) }

    /// nil when there's no timed event to show: unreadable text, an all-day entry, an unknown time zone,
    /// or someone's answer to an invite rather than the invite itself.
    /// `timeZone` is for times that name none.
    public init?(ics: String, timeZone: TimeZone = .current) {
        guard let calendar = ICSComponent.parse(ics).children.first(where: { $0.name == "VCALENDAR" }) else { return nil }
        let method = calendar.value("METHOD")?.uppercased()
        guard !["REPLY", "COUNTER", "DECLINECOUNTER", "REFRESH"].contains(method ?? "") else { return nil }
        let events = calendar.children.filter { $0.name == "VEVENT" }
        // A repeating meeting lists changed occurrences separately; the series itself has no RECURRENCE-ID.
        guard let event = events.first(where: { $0.property("RECURRENCE-ID") == nil }) ?? events.first else { return nil }
        let zones = ICSTimeZones(calendar.children.filter { $0.name == "VTIMEZONE" }, floating: timeZone)
        guard let start = event.property("DTSTART").flatMap(zones.date) else { return nil }

        self.start = start
        let end = event.property("DTEND").flatMap(zones.date)
            ?? event.value("DURATION").flatMap(Self.seconds).map { start.addingTimeInterval($0) }
        self.end = end.flatMap { $0 > start ? $0 : nil }
        uid = event.value("UID")?.nilIfEmpty
        title = event.value("SUMMARY").map(Self.unescape)?.nilIfEmpty
        isCancelled = method == "CANCEL" || event.value("STATUS")?.uppercased() == "CANCELLED"

        let location = event.value("LOCATION").map(Self.unescape) ?? ""
        let places = [event.value("X-GOOGLE-CONFERENCE"), event.value("X-MICROSOFT-SKYPETEAMSMEETINGURL"),
                      location, event.value("DESCRIPTION").map(Self.unescape)]
        let link = places.lazy.compactMap { $0 }.flatMap(Self.links).compactMap { url in Self.platform(of: url).map { (url, $0) } }.first
        joinURL = link?.0
        platform = link?.1 ?? (location.localizedCaseInsensitiveContains("teams") ? "Teams" : nil)
    }

    private static func links(in text: String) -> [String] {
        guard text.contains("http") else { return [] }
        let regex = try! NSRegularExpression(pattern: #"https?://[^\s<>"\\]+"#)
        return regex.matches(in: text, range: NSRange(text.startIndex..., in: text))
            .compactMap { Range($0.range, in: text).map { String(text[$0]) } }
    }

    /// Only known meeting services are offered as a Join link; an invite's other links could be anything.
    private static func platform(of link: String) -> String? {
        guard ExtractionParser.isWebLink(link), let url = URL(string: link), let host = url.host()?.lowercased() else { return nil }
        func isOn(_ domain: String) -> Bool { host == domain || host.hasSuffix("." + domain) }
        if isOn("meet.google.com") { return "Google Meet" }
        if isOn("zoom.us"), url.path().hasPrefix("/j/") || url.path().hasPrefix("/my/") || url.path().hasPrefix("/w/") { return "Zoom" }
        if isOn("teams.microsoft.com") || isOn("teams.live.com"), url.path().contains("meet") { return "Teams" }
        if isOn("webex.com") { return "Webex" }
        return nil
    }

    private static func unescape(_ s: String) -> String {
        var out = ""
        var escaped = false
        for c in s {
            if escaped {
                out.append(c == "n" || c == "N" ? "\n" : c)
                escaped = false
            } else if c == "\\" {
                escaped = true
            } else {
                out.append(c)
            }
        }
        return out
    }

    /// An ICS duration such as `PT45M` or `P1DT2H`.
    private static func seconds(_ duration: String) -> TimeInterval? {
        var total = 0.0
        var digits = ""
        for c in duration.uppercased() {
            if c.isNumber { digits.append(c); continue }
            guard let n = Double(digits) else { continue }
            switch c {
            case "W": total += n * 604_800
            case "D": total += n * 86_400
            case "H": total += n * 3_600
            case "M": total += n * 60
            case "S": total += n
            default: return nil
            }
            digits = ""
        }
        return total > 0 ? total : nil
    }
}

struct ICSProperty {
    var name: String
    var params: [String: String]
    var value: String

    /// `NAME;KEY=VALUE;KEY="quoted: value":the value`
    init?(_ line: String) {
        var inQuotes = false
        var head: [String] = [""]
        var colon: String.Index?
        for i in line.indices {
            let c = line[i]
            if c == "\"" { inQuotes.toggle(); continue }
            if !inQuotes, c == ":" { colon = i; break }
            if !inQuotes, c == ";" { head.append("") } else { head[head.count - 1].append(c) }
        }
        guard let colon, !head[0].isEmpty else { return nil }
        name = head[0].uppercased()
        params = [:]
        for p in head.dropFirst() {
            let kv = p.split(separator: "=", maxSplits: 1).map(String.init)
            if kv.count == 2 { params[kv[0].uppercased()] = kv[1] }
        }
        value = String(line[line.index(after: colon)...])
    }
}

struct ICSComponent {
    var name: String
    var properties: [ICSProperty] = []
    var children: [ICSComponent] = []

    func property(_ name: String) -> ICSProperty? { properties.first { $0.name == name } }
    func value(_ name: String) -> String? { property(name)?.value.trimmingCharacters(in: .whitespaces) }

    /// A nameless root holding every complete component.
    static func parse(_ text: String) -> ICSComponent {
        // Long lines are folded: a line starting with a space or tab continues the one before.
        let unfolded = text.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\n ", with: "")
            .replacingOccurrences(of: "\n\t", with: "")
        var stack = [ICSComponent(name: "")]
        for line in unfolded.components(separatedBy: "\n") {
            guard let p = ICSProperty(line) else { continue }
            switch p.name {
            case "BEGIN":
                stack.append(ICSComponent(name: p.value.trimmingCharacters(in: .whitespaces).uppercased()))
            case "END" where stack.count > 1:
                let done = stack.removeLast()
                stack[stack.count - 1].children.append(done)
            default:
                stack[stack.count - 1].properties.append(p)
            }
        }
        return stack[0]
    }
}

/// Turns ICS date-times into moments. Google names zones the system knows ("America/Toronto"); Outlook uses
/// Windows names ("Eastern Standard Time"), so those are worked out from the rules the file includes.
struct ICSTimeZones {
    private let definitions: [ICSComponent]
    private let floating: TimeZone

    init(_ definitions: [ICSComponent], floating: TimeZone) {
        self.definitions = definitions
        self.floating = floating
    }

    private static let utc: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "GMT")!
        return c
    }()

    /// nil for a date with no time, or a zone neither the system nor the file defines.
    func date(_ p: ICSProperty) -> Date? {
        let raw = p.value.trimmingCharacters(in: .whitespaces)
        guard let clock = Self.clock(raw) else { return nil }
        if raw.hasSuffix("Z") { return Self.utc.date(from: clock) }
        guard let id = p.params["TZID"] else { return Self.date(clock, in: floating) }
        if let zone = TimeZone(identifier: id) { return Self.date(clock, in: zone) }
        guard let local = Self.utc.date(from: clock), let offset = offset(of: id, at: local) else { return nil }
        return local.addingTimeInterval(-offset)
    }

    private static func date(_ clock: DateComponents, in zone: TimeZone) -> Date? {
        var c = utc
        c.timeZone = zone
        return c.date(from: clock)
    }

    /// `20261123T153000`, optionally ending in Z.
    private static func clock(_ s: String) -> DateComponents? {
        let c = Array(s.hasSuffix("Z") ? s.dropLast() : s[...])
        guard c.count == 15, c[8] == "T" else { return nil }
        func n(_ from: Int, _ length: Int) -> Int? { Int(String(c[from..<from + length])) }
        guard let y = n(0, 4), let mo = n(4, 2), let d = n(6, 2), let h = n(9, 2), let mi = n(11, 2), let sec = n(13, 2) else { return nil }
        return DateComponents(year: y, month: mo, day: d, hour: h, minute: mi, second: sec)
    }

    /// Seconds east of GMT in the file's zone `id` at the wall-clock time `local` (held as if it were GMT):
    /// the offset of whichever standard or daylight rule last took effect.
    private func offset(of id: String, at local: Date) -> TimeInterval? {
        guard let zone = definitions.first(where: { $0.value("TZID") == id }) else { return nil }
        var latest: (since: Date, offset: TimeInterval)?
        var earliest: (since: Date, before: TimeInterval)?
        for rule in zone.children {
            guard let to = rule.value("TZOFFSETTO").flatMap(Self.offsetSeconds),
                  let first = rule.value("DTSTART").flatMap(Self.clock), let firstDate = Self.utc.date(from: first) else { continue }
            let before = rule.value("TZOFFSETFROM").flatMap(Self.offsetSeconds) ?? to
            if earliest.map({ firstDate < $0.since }) ?? true { earliest = (firstDate, before) }
            let year = Self.utc.component(.year, from: local)
            let changes = rule.value("RRULE").map { r in
                [year - 1, year].compactMap { Self.change(r, in: $0, at: first) }.filter { $0 >= firstDate }
            } ?? [firstDate]
            for change in changes where change <= local && (latest.map { change > $0.since } ?? true) {
                latest = (change, to)
            }
        }
        return latest?.offset ?? earliest?.before
    }

    /// When a yearly rule such as `FREQ=YEARLY;BYDAY=2SU;BYMONTH=3` takes effect in `year`.
    private static func change(_ rrule: String, in year: Int, at time: DateComponents) -> Date? {
        var parts: [String: String] = [:]
        for p in rrule.split(separator: ";") {
            let kv = p.split(separator: "=", maxSplits: 1).map(String.init)
            if kv.count == 2 { parts[kv[0].uppercased()] = kv[1].uppercased() }
        }
        if let until = parts["UNTIL"].flatMap({ Int($0.prefix(4)) }), year > until { return nil }
        guard let month = parts["BYMONTH"].flatMap(Int.init), let byDay = parts["BYDAY"], byDay.count > 2,
              let nth = Int(byDay.dropLast(2)), nth != 0,
              let weekday = ["SU", "MO", "TU", "WE", "TH", "FR", "SA"].firstIndex(of: String(byDay.suffix(2))).map({ $0 + 1 }),
              let first = utc.date(from: DateComponents(year: year, month: month, day: 1)),
              let days = utc.range(of: .day, in: .month, for: first)?.count else { return nil }
        let firstWeekday = utc.component(.weekday, from: first)
        let lastWeekday = (firstWeekday - 1 + days - 1) % 7 + 1
        let day = nth > 0 ? 1 + (weekday - firstWeekday + 7) % 7 + (nth - 1) * 7
                          : days - (lastWeekday - weekday + 7) % 7 + (nth + 1) * 7
        return utc.date(from: DateComponents(year: year, month: month, day: day, hour: time.hour, minute: time.minute))
    }

    /// `-0500` or `+053000`.
    private static func offsetSeconds(_ s: String) -> TimeInterval? {
        guard s.count >= 5, let sign = s.first, sign == "+" || sign == "-",
              let h = Int(s.dropFirst().prefix(2)), let m = Int(s.dropFirst(3).prefix(2)) else { return nil }
        return TimeInterval((h * 3_600 + m * 60) * (sign == "-" ? -1 : 1))
    }
}
