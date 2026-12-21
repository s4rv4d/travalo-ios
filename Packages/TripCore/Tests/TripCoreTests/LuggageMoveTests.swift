import Foundation
import Testing
@testable import TripCore

@Suite struct LuggageMoveTests {
    func stay(_ id: String, _ name: String, _ inAt: String, _ outAt: String, status: BookingStatus = .confirmed) -> Booking {
        Booking(id: id, provider: "Rooms", status: status,
                details: .stay(StayDetails(name: name, address: "1-2-3 Testcho, Sample Ward, Testville",
                                           checkIn: t(inAt), checkOut: t(outAt))))
    }

    func trip(_ bookings: [Booking], cities: [String], items: [PlanItem] = []) -> EffectiveTrip {
        let days = cities.enumerated().map { i, c in
            Day(id: "d\(i)", date: date("2030-04-01").adding(days: i), city: c, zone: "Asia/Tokyo")
        }
        return EffectiveTrip(pack: makePack(days: days, items: items, bookings: bookings))
    }

    @Test func differentCitiesGiveAMove() throws {
        let tr = trip([stay("a", "Flat A", "2030-04-01T15:00", "2030-04-03T11:00"),
                       stay("b", "Flat B", "2030-04-03T16:00", "2030-04-05T11:00")],
                      cities: ["Tokyo", "Tokyo", "Osaka", "Osaka", "Osaka"])
        let move = try #require(LuggageMoves.moves(in: tr).first)
        #expect(move.fromCity == "Tokyo" && move.toCity == "Osaka")
        #expect(move.checkOutDay == date("2030-04-03"))
        #expect(move.dropOffDay == date("2030-04-02"))
        #expect(move.dropOffBy.local == "2030-04-02T18:00")
        #expect(move.arrivalDay == date("2030-04-03"))
        #expect(move.sameDayChangeover)
        #expect(LuggageMoves.summary(move).contains("Drop bags by 6:00 PM on"))
        #expect(LuggageMoves.summary(move).contains("Pack a bag for one night"))
        #expect(LuggageMoves.move(leaving: "a", in: tr) == move)
        #expect(LuggageMoves.move(leaving: "b", in: tr) == nil)
    }

    @Test func sameCityNearbyGivesNone() {
        let tr = trip([stay("a", "A", "2030-04-01T15:00", "2030-04-03T11:00"),
                       stay("b", "B", "2030-04-03T16:00", "2030-04-05T11:00")],
                      cities: ["Tokyo", "Tokyo", "Tokyo", "Tokyo", "Tokyo"])
        #expect(LuggageMoves.moves(in: tr).isEmpty)
    }

    @Test func sameCityNameButFarApartGivesMove() {
        let items = [
            PlanItem(id: "ia", kind: .stay, title: "Go to A", placeId: "A", bookingId: "a",
                     timing: .flexible(minutes: 0, preferredStart: nil), stayRole: .goTo),
            PlanItem(id: "ib", kind: .stay, title: "Go to B", placeId: "FAR", bookingId: "b",
                     timing: .flexible(minutes: 0, preferredStart: nil), stayRole: .goTo),
        ]
        let tr = trip([stay("a", "A", "2030-04-01T15:00", "2030-04-03T11:00"),
                       stay("b", "B", "2030-04-03T16:00", "2030-04-05T11:00")],
                      cities: ["Tokyo", "Tokyo", "Tokyo", "Tokyo", "Tokyo"], items: items)
        let move = LuggageMoves.moves(in: tr).first
        #expect(move != nil)
        #expect((move?.distanceKm ?? 0) > 100)
        // Coordinates are rounded to three decimals and no street address is in the link.
        let url = LuggageMoves.bounceURL(for: move!).absoluteString
        #expect(url.hasPrefix("https://bounce.com/s/delivery?origin=Tokyo&originLat=35.000&originLng=135.000"))
        #expect(url.contains("destinationLat=36.000"))
        #expect(!url.contains("Testcho"))
    }

    @Test func noCoordinatesFallsBackAndCancelledStaysAreSkipped() throws {
        let tr = trip([stay("a", "A", "2030-04-01T15:00", "2030-04-03T11:00"),
                       stay("x", "X", "2030-04-03T12:00", "2030-04-03T13:00", status: .cancelled),
                       stay("b", "B", "2030-04-03T16:00", "2030-04-05T11:00")],
                      cities: ["Tokyo", "Tokyo", "Osaka", "Osaka", "Osaka"])
        let moves = LuggageMoves.moves(in: tr)
        #expect(moves.count == 1)
        #expect(LuggageMoves.bounceURL(for: moves[0]) == LuggageMoves.bounceFallbackURL)
        #expect(LuggageMoves.yamatoURL().host == "www.global-yamato.com")
    }

    @Test func laterCheckInArrivesBeforeIt() throws {
        let tr = trip([stay("a", "A", "2030-04-01T15:00", "2030-04-03T11:00"),
                       stay("b", "B", "2030-04-05T16:00", "2030-04-06T11:00")],
                      cities: ["Tokyo", "Tokyo", "Tokyo", "Tokyo", "Osaka", "Osaka"])
        let move = try #require(LuggageMoves.moves(in: tr).first)
        #expect(!move.sameDayChangeover && move.arrivesBeforeCheckIn)
        #expect(LuggageMoves.summary(move).contains("host must hold"))
    }

    @Test func hostMessageHasBothLanguages() throws {
        let tr = trip([stay("a", "A", "2030-04-01T15:00", "2030-04-03T11:00"),
                       stay("b", "B", "2030-04-03T16:00", "2030-04-05T11:00")],
                      cities: ["Tokyo", "Tokyo", "Osaka", "Osaka", "Osaka"])
        let text = LuggageMoves.hostMessage(try #require(LuggageMoves.moves(in: tr).first))
        #expect(text.contains("TA-Q-BIN") && text.contains("宅急便") && text.contains("4月3日"))
    }

    @Test func reminderIsFivePMTheDayBeforeAndOnlyWhenFuture() throws {
        let tr = trip([stay("a", "A", "2030-04-01T15:00", "2030-04-03T11:00"),
                       stay("b", "B", "2030-04-03T16:00", "2030-04-05T11:00")],
                      cities: ["Tokyo", "Tokyo", "Osaka", "Osaka", "Osaka"])
        let move = try #require(LuggageMoves.moves(in: tr).first)
        let early = t("2030-04-01T09:00").instant
        let note = try #require(LuggageMoves.reminder(for: move, now: early))
        #expect(LocalTime(instant: note.fireAt, zone: "Asia/Tokyo")?.local == "2030-04-02T17:00")
        #expect(LuggageMoves.reminder(for: move, now: t("2030-04-02T17:30").instant) == nil)
        #expect(LuggageMoves.reminders(for: tr, enabled: [], now: early).isEmpty)
        #expect(LuggageMoves.reminders(for: tr, enabled: [move.id], now: early).count == 1)
    }

    @Test func areaNameDropsNumbersAndCountry() {
        #expect(LuggageMoves.areaName(address: "1-2-3 Testcho, Sample Ward, Tokyo 160-0022, Japan") == "Tokyo")
        #expect(LuggageMoves.areaName(address: "1-2-3") == nil)
    }
}
