import Foundation

// MARK: - CalendarDate

/// A calendar day with no time and no zone. JSON: the string `"YYYY-MM-DD"`.
public struct CalendarDate: Sendable, Hashable, Comparable, Codable, CustomStringConvertible {
    public let year: Int
    public let month: Int
    public let day: Int

    /// Fails when the combination is not a real Gregorian date.
    public init?(year: Int, month: Int, day: Int) {
        guard (1...9999).contains(year), (1...12).contains(month), day >= 1,
              day <= CalendarDate.daysInMonth(year: year, month: month) else { return nil }
        self.year = year
        self.month = month
        self.day = day
    }

    /// Parses `"YYYY-MM-DD"`.
    public init?(_ string: String) {
        let parts = string.split(separator: "-", omittingEmptySubsequences: false)
        guard parts.count == 3, parts[0].count == 4, parts[1].count == 2, parts[2].count == 2,
              let y = CalendarDate.digits(parts[0]), let m = CalendarDate.digits(parts[1]),
              let d = CalendarDate.digits(parts[2]) else { return nil }
        self.init(year: y, month: m, day: d)
    }

    public var description: String {
        CalendarDate.pad(year, 4) + "-" + CalendarDate.pad(month, 2) + "-" + CalendarDate.pad(day, 2)
    }

    public static func < (lhs: CalendarDate, rhs: CalendarDate) -> Bool {
        (lhs.year, lhs.month, lhs.day) < (rhs.year, rhs.month, rhs.day)
    }

    /// The date `days` later (negative for earlier).
    public func adding(days: Int) -> CalendarDate {
        let (y, m, d) = CalendarDate.civil(fromDays: ordinal + days)
        return CalendarDate(year: y, month: m, day: d) ?? self
    }

    /// Whole days from this date to `other` (positive when `other` is later).
    public func days(until other: CalendarDate) -> Int {
        other.ordinal - ordinal
    }

    /// `"Sat 21 Nov"`. English, independent of the device locale.
    public var displayText: String {
        "\(CalendarDate.weekdayNames[weekdayIndex]) \(day) \(CalendarDate.monthNames[month - 1])"
    }

    /// 0 = Sunday ... 6 = Saturday.
    public var weekdayIndex: Int {
        let z = ordinal
        return ((z + 4) % 7 + 7) % 7
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let string = try container.decode(String.self)
        guard let value = CalendarDate(string) else {
            throw DecodingError.dataCorruptedError(
                in: container, debugDescription: "'\(string)' is not a YYYY-MM-DD date")
        }
        self = value
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(description)
    }

    // MARK: Integer calendar arithmetic (proleptic Gregorian, no Foundation calendar involved)

    /// Days since 1970-01-01.
    var ordinal: Int { CalendarDate.days(fromCivil: year, month, day) }

    static func days(fromCivil year: Int, _ month: Int, _ day: Int) -> Int {
        let y = month <= 2 ? year - 1 : year
        let era = (y >= 0 ? y : y - 399) / 400
        let yoe = y - era * 400
        let doy = (153 * (month + (month > 2 ? -3 : 9)) + 2) / 5 + day - 1
        let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy
        return era * 146_097 + doe - 719_468
    }

    static func civil(fromDays days: Int) -> (year: Int, month: Int, day: Int) {
        let z = days + 719_468
        let era = (z >= 0 ? z : z - 146_096) / 146_097
        let doe = z - era * 146_097
        let yoe = (doe - doe / 1460 + doe / 36_524 - doe / 146_096) / 365
        let y = yoe + era * 400
        let doy = doe - (365 * yoe + yoe / 4 - yoe / 100)
        let mp = (5 * doy + 2) / 153
        let d = doy - (153 * mp + 2) / 5 + 1
        let m = mp < 10 ? mp + 3 : mp - 9
        return (m <= 2 ? y + 1 : y, m, d)
    }

    static func daysInMonth(year: Int, month: Int) -> Int {
        switch month {
        case 4, 6, 9, 11: return 30
        case 2: return (year % 4 == 0 && year % 100 != 0) || year % 400 == 0 ? 29 : 28
        default: return 31
        }
    }

    static func digits(_ text: Substring) -> Int? {
        guard !text.isEmpty, text.utf8.allSatisfy({ $0 >= 48 && $0 <= 57 }) else { return nil }
        return Int(text)
    }

    static func pad(_ value: Int, _ width: Int) -> String {
        let text = String(value)
        return text.count >= width ? text : String(repeating: "0", count: width - text.count) + text
    }

    static let weekdayNames = ["Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat"]
    static let monthNames = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"]
}

// MARK: - LocalTime

/// A local wall-clock time plus the IANA zone it is read in.
///
/// JSON: `{"local": "2026-11-21T11:55", "zone": "Asia/Tokyo"}` (seconds are accepted as
/// `"...T11:55:30"` and written only when non-zero).
///
/// Equality is structural (same wall time and same zone). Compare `instant` to ask whether two
/// values are the same moment. Nothing here reads the device's current time zone.
public struct LocalTime: Sendable, Hashable, Codable, CustomStringConvertible {
    public let day: CalendarDate
    public let hour: Int
    public let minute: Int
    public let second: Int
    /// IANA zone identifier, for example `Asia/Tokyo`.
    public let zone: String

    /// Fails when the time is out of range or the zone is not known to the system.
    public init?(day: CalendarDate, hour: Int, minute: Int, second: Int = 0, zone: String) {
        guard (0...23).contains(hour), (0...59).contains(minute), (0...59).contains(second),
              TimeZone(identifier: zone) != nil else { return nil }
        self.day = day
        self.hour = hour
        self.minute = minute
        self.second = second
        self.zone = zone
    }

    /// Parses `"YYYY-MM-DDTHH:mm"` or `"YYYY-MM-DDTHH:mm:ss"`.
    public init?(local: String, zone: String) {
        let halves = local.split(separator: "T", omittingEmptySubsequences: false)
        guard halves.count == 2, let day = CalendarDate(String(halves[0])) else { return nil }
        let clock = halves[1].split(separator: ":", omittingEmptySubsequences: false)
        guard clock.count == 2 || clock.count == 3, clock.allSatisfy({ $0.count == 2 }),
              let h = CalendarDate.digits(clock[0]), let m = CalendarDate.digits(clock[1]) else { return nil }
        var s = 0
        if clock.count == 3 {
            guard let parsed = CalendarDate.digits(clock[2]) else { return nil }
            s = parsed
        }
        self.init(day: day, hour: h, minute: m, second: s, zone: zone)
    }

    /// The wall time that `instant` shows in `zone`. Sub-second precision is dropped.
    public init(instant: Date, zone: TimeZone) {
        let seconds = Int(instant.timeIntervalSince1970.rounded(.down)) + zone.secondsFromGMT(for: instant)
        let days = seconds >= 0 ? seconds / 86_400 : -((-seconds + 86_399) / 86_400)
        let rest = seconds - days * 86_400
        let (y, m, d) = CalendarDate.civil(fromDays: days)
        self.day = CalendarDate(year: y, month: m, day: d) ?? CalendarDate(year: 1970, month: 1, day: 1)!
        self.hour = rest / 3600
        self.minute = (rest % 3600) / 60
        self.second = rest % 60
        self.zone = zone.identifier
    }

    /// The wall time that `instant` shows in the zone named `zone`; nil for an unknown zone.
    public init?(instant: Date, zone: String) {
        guard let timeZone = TimeZone(identifier: zone) else { return nil }
        self.init(instant: instant, zone: timeZone)
    }

    /// `"YYYY-MM-DDTHH:mm"`, with `:ss` appended only when seconds are non-zero.
    public var local: String {
        var text = "\(day)T\(CalendarDate.pad(hour, 2)):\(CalendarDate.pad(minute, 2))"
        if second != 0 { text += ":" + CalendarDate.pad(second, 2) }
        return text
    }

    public var timeZone: TimeZone {
        TimeZone(identifier: zone) ?? TimeZone(secondsFromGMT: 0)!
    }

    /// The absolute moment this wall time denotes. A wall time skipped by a daylight-saving jump
    /// resolves to the moment after the jump; an ambiguous one resolves to a single fixed choice.
    public var instant: Date {
        let wall = Double(day.ordinal * 86_400 + hour * 3600 + minute * 60 + second)
        let tz = timeZone
        let firstOffset = tz.secondsFromGMT(for: Date(timeIntervalSince1970: wall))
        let guess = Date(timeIntervalSince1970: wall - Double(firstOffset))
        let offset = tz.secondsFromGMT(for: guess)
        return Date(timeIntervalSince1970: wall - Double(offset))
    }

    /// The same zone, `minutes` later as real elapsed time.
    public func adding(minutes: Int) -> LocalTime {
        LocalTime(instant: instant.addingTimeInterval(Double(minutes) * 60), zone: timeZone)
    }

    /// The same wall-clock time `days` calendar days later, in the same zone.
    public func adding(days: Int) -> LocalTime {
        LocalTime(day: day.adding(days: days), hour: hour, minute: minute, second: second, zone: zone) ?? self
    }

    /// The same moment read in another zone; nil for an unknown zone.
    public func converted(to zone: String) -> LocalTime? {
        LocalTime(instant: instant, zone: zone)
    }

    /// The same wall-clock reading placed in another zone (a different moment); nil for an unknown zone.
    public func replacingZone(_ zone: String) -> LocalTime? {
        LocalTime(day: day, hour: hour, minute: minute, second: second, zone: zone)
    }

    public var description: String { "\(local) \(zone)" }

    // MARK: Display (English, 12-hour, independent of device locale and zone)

    /// The clock part of a 12-hour reading, no leading zero: `"8:50"`, `"12:05"`.
    public static func clockText(hour: Int, minute: Int) -> String {
        let h = hour % 12 == 0 ? 12 : hour % 12
        return String(h) + ":" + CalendarDate.pad(minute, 2)
    }

    /// `"AM"` or `"PM"`, always uppercase English whatever the device locale.
    public static func meridiem(hour: Int) -> String { hour < 12 ? "AM" : "PM" }

    /// A 12-hour reading: `"8:50 PM"`, `"12:00 AM"`, `"12:05 PM"`. The space is a plain space.
    public static func text12(hour: Int, minute: Int) -> String {
        clockText(hour: hour, minute: minute) + " " + meridiem(hour: hour)
    }

    /// `"8:50"`: the clock part, for big numerals set beside a small `meridiem`.
    public var clockText: String { LocalTime.clockText(hour: hour, minute: minute) }

    /// `"PM"`.
    public var meridiem: String { LocalTime.meridiem(hour: hour) }

    /// Splits a 12-hour reading for big-numeral layouts: `"8:50 PM"` becomes `("8:50", "PM")`;
    /// text with no trailing AM or PM comes back whole with a nil meridiem.
    public static func splitMeridiem(_ text: String) -> (clock: String, meridiem: String?) {
        guard let space = text.lastIndex(of: " ") else { return (text, nil) }
        let tail = text[text.index(after: space)...]
        guard tail == "AM" || tail == "PM" else { return (text, nil) }
        return (String(text[..<space]), String(tail))
    }

    /// `"11:55 AM"`.
    public var timeText: String { LocalTime.text12(hour: hour, minute: minute) }

    /// `"Sat 21 Nov"`.
    public var dateText: String { day.displayText }

    /// `"Sat 21 Nov, 11:55 AM"`.
    public var dateTimeText: String { dateText + ", " + timeText }

    /// The zone's offset at this moment: `"UTC+9"`, `"UTC+5:30"`, `"UTC"`.
    public var zoneLabel: String {
        let offset = timeZone.secondsFromGMT(for: instant)
        if offset == 0 { return "UTC" }
        let magnitude = abs(offset)
        let hours = magnitude / 3600
        let minutes = (magnitude % 3600) / 60
        var text = "UTC" + (offset < 0 ? "-" : "+") + String(hours)
        if minutes != 0 { text += ":" + CalendarDate.pad(minutes, 2) }
        return text
    }

    /// A friendly name for this time's zone: the city part of the IANA identifier
    /// (`"Asia/Tokyo"` → `"Tokyo"`), else the UTC offset (`"UTC+9"`).
    public var zoneName: String { LocalTime.friendlyZoneName(zone, at: instant) }

    /// The city part of an IANA identifier (`"America/Argentina/Buenos_Aires"` →
    /// `"Buenos Aires"`), or the zone's UTC offset at `instant` when the identifier names no
    /// city (`"UTC"`, `"Etc/GMT-9"`, an abbreviation).
    public static func friendlyZoneName(_ identifier: String, at instant: Date) -> String {
        let parts = identifier.split(separator: "/")
        if parts.count >= 2, parts.first != "Etc", let city = parts.last,
           city.first?.isLetter == true, city.contains(where: \.isLowercase) {
            return city.replacingOccurrences(of: "_", with: " ")
        }
        let zone = TimeZone(identifier: identifier) ?? TimeZone(secondsFromGMT: 0)!
        return LocalTime(instant: instant, zone: zone).zoneLabel
    }

    /// True when a phone in `deviceZone` shows a different wall time at this moment, so the
    /// event's zone should be labelled next to the time.
    public func needsZoneLabel(deviceZone: TimeZone) -> Bool {
        let moment = instant
        return deviceZone.secondsFromGMT(for: moment) != timeZone.secondsFromGMT(for: moment)
    }

    /// The time in the event's own zone, labelled when the phone's zone differs:
    /// `"11:55 AM"` or `"11:55 AM UTC+9"`.
    public func displayTime(deviceZone: TimeZone) -> String {
        needsZoneLabel(deviceZone: deviceZone) ? timeText + " " + zoneLabel : timeText
    }

    /// Date and time in the event's own zone, labelled when the phone's zone differs:
    /// `"Sat 21 Nov, 11:55 AM"` or `"Sat 21 Nov, 11:55 AM UTC+9"`.
    public func displayDateTime(deviceZone: TimeZone) -> String {
        needsZoneLabel(deviceZone: deviceZone) ? dateTimeText + " " + zoneLabel : dateTimeText
    }

    // MARK: Codable

    private enum CodingKeys: String, CodingKey { case local, zone }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let local = try container.decode(String.self, forKey: .local)
        let zone = try container.decode(String.self, forKey: .zone)
        guard TimeZone(identifier: zone) != nil else {
            throw DecodingError.dataCorruptedError(
                forKey: .zone, in: container, debugDescription: "'\(zone)' is not a known IANA time zone")
        }
        guard let value = LocalTime(local: local, zone: zone) else {
            throw DecodingError.dataCorruptedError(
                forKey: .local, in: container, debugDescription: "'\(local)' is not a YYYY-MM-DDTHH:mm local time")
        }
        self = value
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(local, forKey: .local)
        try container.encode(zone, forKey: .zone)
    }
}
