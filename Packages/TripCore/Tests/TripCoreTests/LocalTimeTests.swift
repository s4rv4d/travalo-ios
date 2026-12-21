import Foundation
import Testing
@testable import TripCore

@Suite struct LocalTimeTests {
    @Test func convertsWallTimeToInstant() {
        // 11:55 in Tokyo (UTC+9) is 02:55 UTC.
        let tokyo = t("2026-11-21T11:55")
        let expected = ISO8601DateFormatter().date(from: "2026-11-21T02:55:00Z")!
        #expect(tokyo.instant == expected)

        // Half-hour offsets and a date change: 01:15 in Kolkata (UTC+5:30) is 19:45 UTC the day before.
        let kolkata = t("2027-03-11T01:15", "Asia/Kolkata")
        #expect(kolkata.instant == ISO8601DateFormatter().date(from: "2027-03-10T19:45:00Z")!)
    }

    @Test func sameInstantInTwoZonesIsNotEqualButComparesByInstant() {
        let singapore = t("2027-03-11T22:40", "Asia/Singapore")
        let tokyo = singapore.converted(to: "Asia/Tokyo")!
        #expect(tokyo.local == "2027-03-11T23:40")
        #expect(tokyo != singapore)
        #expect(tokyo.instant == singapore.instant)
    }

    @Test func roundTripsThroughInstant() {
        let original = t("2027-03-12T06:30")
        #expect(LocalTime(instant: original.instant, zone: "Asia/Tokyo") == original)
        #expect(original.adding(minutes: 45).local == "2027-03-12T07:15")
        #expect(original.adding(minutes: -7 * 60).local == "2027-03-11T23:30")
        #expect(original.adding(days: 20).local == "2027-04-01T06:30")
    }

    @Test func handlesDaylightSaving() {
        // Europe/Paris is UTC+1 in winter and UTC+2 in summer.
        #expect(t("2027-01-15T12:00", "Europe/Paris").instant == ISO8601DateFormatter().date(from: "2027-01-15T11:00:00Z")!)
        #expect(t("2027-07-15T12:00", "Europe/Paris").instant == ISO8601DateFormatter().date(from: "2027-07-15T10:00:00Z")!)
    }

    @Test func encodesAsLocalPlusZone() throws {
        let time = t("2026-11-21T11:55")
        let json = String(decoding: try JSONEncoder().encode(time), as: UTF8.self)
        #expect(json.contains("\"local\":\"2026-11-21T11:55\""))
        #expect(json.contains("\"zone\":\"Asia\\/Tokyo\"") || json.contains("\"zone\":\"Asia/Tokyo\""))
        let decoded = try JSONDecoder().decode(LocalTime.self, from: Data(#"{"local":"2026-11-21T11:55","zone":"Asia/Tokyo"}"#.utf8))
        #expect(decoded == time)
        let withSeconds = try JSONDecoder().decode(LocalTime.self, from: Data(#"{"local":"2026-11-21T11:55:30","zone":"Asia/Tokyo"}"#.utf8))
        #expect(withSeconds.second == 30)
        #expect(withSeconds.local == "2026-11-21T11:55:30")
    }

    @Test func rejectsMalformedValues() {
        #expect(LocalTime(local: "2026-11-21 11:55", zone: "Asia/Tokyo") == nil)
        #expect(LocalTime(local: "2026-13-21T11:55", zone: "Asia/Tokyo") == nil)
        #expect(LocalTime(local: "2026-02-30T11:55", zone: "Asia/Tokyo") == nil)
        #expect(LocalTime(local: "2026-11-21T24:00", zone: "Asia/Tokyo") == nil)
        #expect(LocalTime(local: "2026-11-21T11:55", zone: "Mars/Olympus") == nil)
        #expect(throws: DecodingError.self) {
            try JSONDecoder().decode(LocalTime.self, from: Data(#"{"local":"3 PM","zone":"Asia/Tokyo"}"#.utf8))
        }
        #expect(throws: DecodingError.self) {
            try JSONDecoder().decode(LocalTime.self, from: Data(#"{"local":"2026-11-21T11:55","zone":"Nowhere/City"}"#.utf8))
        }
    }

    @Test func formatsForDisplayAndLabelsTheZoneOnlyWhenThePhoneDiffers() {
        let time = t("2026-11-21T11:55")
        #expect(time.timeText == "11:55 AM")
        #expect(time.dateText == "Sat 21 Nov")
        #expect(time.dateTimeText == "Sat 21 Nov, 11:55 AM")
        #expect(time.zoneLabel == "UTC+9")
        #expect(t("2027-03-10T11:30", "Asia/Kolkata").zoneLabel == "UTC+5:30")
        #expect(t("2027-03-10T11:30", "UTC").zoneLabel == "UTC")

        let tokyoPhone = TimeZone(identifier: "Asia/Tokyo")!
        let seoulPhone = TimeZone(identifier: "Asia/Seoul")!  // same offset as Tokyo
        let dohaPhone = TimeZone(identifier: "Asia/Qatar")!
        #expect(time.displayTime(deviceZone: tokyoPhone) == "11:55 AM")
        #expect(time.displayTime(deviceZone: seoulPhone) == "11:55 AM")
        #expect(time.displayTime(deviceZone: dohaPhone) == "11:55 AM UTC+9")
        #expect(time.displayDateTime(deviceZone: dohaPhone) == "Sat 21 Nov, 11:55 AM UTC+9")
    }

    @Test func twelveHourTextHandlesMidnightNoonAndMorning() {
        #expect(t("2026-11-21T00:00").timeText == "12:00 AM")
        #expect(t("2026-11-21T00:30").timeText == "12:30 AM")
        #expect(t("2026-11-21T12:05").timeText == "12:05 PM")
        #expect(t("2026-11-21T09:05").timeText == "9:05 AM")
        #expect(t("2026-11-21T20:50").timeText == "8:50 PM")
        #expect(t("2026-11-21T23:59").timeText == "11:59 PM")
        #expect(t("2026-11-21T20:50").clockText == "8:50" && t("2026-11-21T20:50").meridiem == "PM")
        #expect(LocalTime.text12(hour: 6, minute: 37) == "6:37 AM")
    }

    @Test func twelveHourTextIgnoresTheDeviceLocale() {
        // Plain code, not a locale-aware DateFormatter: a 24-hour locale cannot change it.
        #expect(LocalTime.text12(hour: 17, minute: 5) == "5:05 PM")
        #expect(t("2026-11-21T17:05").timeText == "5:05 PM")
    }

    @Test func calendarDateArithmetic() {
        #expect(date("2026-11-30").adding(days: 1) == date("2026-12-01"))
        #expect(date("2028-02-28").adding(days: 1) == date("2028-02-29"))
        #expect(date("2026-11-18").days(until: date("2026-12-07")) == 19)
        #expect(date("2026-11-21") < date("2026-12-01"))
        #expect(CalendarDate("2026-2-3") == nil)
        #expect(CalendarDate("2027-02-29") == nil)
        #expect(date("2026-11-18").description == "2026-11-18")
        #expect(date("2026-11-18").displayText == "Wed 18 Nov")
    }
}
