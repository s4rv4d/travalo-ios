import Foundation
import Testing
@testable import TripCore

// "Check this route": every rule, with made-up data.

private let tokyoPoint = JourneyStop(name: "Start", lat: 35.66, lon: 139.70)
private let nearPoint = JourneyStop(name: "End", lat: 35.68, lon: 139.76)

private func ride(
    _ id: String, from: String = "A", to: String = "B", line: String = "Line", direction: String? = nil,
    departs: String? = nil, arrives: String? = nil, stops: Int? = 6, minutes: Int? = nil,
    transfer: TransferHint? = nil, operatorName: String? = nil
) -> JourneyLeg {
    JourneyLeg(
        id: id, kind: .ride, source: .router, from: JourneyStop(name: from, lat: 35.1, lon: 139.1, isStation: true),
        to: JourneyStop(name: to, lat: 35.2, lon: 139.2, isStation: true), line: line, direction: direction,
        stops: stops, minutes: minutes, departs: departs.map { t($0) }, arrives: arrives.map { t($0) },
        operatorName: operatorName, transfer: transfer)
}

private func walk(_ id: String, minutes: Int? = nil, from: (Double, Double)? = nil, to: (Double, Double)? = nil,
                  name: String = "Next") -> JourneyLeg {
    JourneyLeg(
        id: id, kind: .walk, source: .router,
        from: from.map { JourneyStop(name: "From", lat: $0.0, lon: $0.1) },
        to: to.map { JourneyStop(name: name, lat: $0.0, lon: $0.1) } ?? JourneyStop(name: name),
        minutes: minutes)
}

private func input(_ legs: [JourneyLeg], origin: JourneyStop = tokyoPoint, destination: JourneyStop = nearPoint,
                   apple: Int? = nil, moving: Bool = false, noRoute: Bool = false, retried: Bool = false,
                   walkMeters: [String: Double] = [:], places: [RoutePlaceCheck] = []) -> RouteCheckInput {
    RouteCheckInput(origin: origin, destination: destination, legs: legs, appleTransitMinutes: apple, isMovingDay: moving,
                    noRoute: noRoute, retriedNoRoute: retried, walkMeters: walkMeters, places: places)
}

private func codes(_ check: JourneyCheck) -> [String] { check.findings.map(\.code) }

@Suite struct RouteCheckRuleTests {
    // MARK: Total time vs Apple

    // 10:00 to 11:00 by train: 60 minutes.
    let hour = [ride("r", departs: "2030-04-02T10:00", arrives: "2030-04-02T11:00")]

    @Test func totalTimeOverTwentyPercentIsFlagged() {
        // 60 min against Apple's 45: 33% and 15 min (the percentage rule fires, the minutes rule does not).
        let check = RouteCheck.check(input(hour, apple: 45))
        #expect(codes(check) == [RouteFindingCode.totalTime])
        #expect(check.findings[0].severity == .warning)
        #expect(check.findings[0].message.contains("1 h") && check.findings[0].message.contains("45 min"))
        #expect(check.appleMinutes == 45)
    }

    @Test func totalTimeOverFifteenMinutesIsFlaggedEvenWhenUnderTwentyPercent() {
        let long = [ride("r", departs: "2030-04-02T10:00", arrives: "2030-04-02T13:00")]
        #expect(codes(RouteCheck.check(input(long, apple: 160))) == [RouteFindingCode.totalTime])  // 20 min, 12.5%
    }

    @Test func totalTimeCloseToApplesIsFine() {
        #expect(codes(RouteCheck.check(input(hour, apple: 55))).isEmpty)  // 5 min, 9%
        #expect(codes(RouteCheck.check(input(hour, apple: nil))).isEmpty)  // no Apple answer: nothing to compare
    }

    @Test func totalTimeCountsWalksAroundTheRide() {
        let legs = [walk("w1", minutes: 10), ride("r", departs: "2030-04-02T10:10", arrives: "2030-04-02T11:00"), walk("w2", minutes: 10)]
        // 10 + 50 + 10 = 70 minutes.
        #expect(RouteCheck.totalMinutes(of: legs) == 70)
        #expect(codes(RouteCheck.check(input(legs, apple: 70))).isEmpty)
    }

    @Test func aTinyShortTripDifferenceIsNotNoise() {
        // 12 against 10 minutes is 20% but only 2 minutes: ignored.
        let short = [ride("r", departs: "2030-04-02T10:00", arrives: "2030-04-02T10:12")]
        #expect(codes(RouteCheck.check(input(short, apple: 10))).isEmpty)
    }

    // MARK: No route, and the retry

    @Test func noRouteIsFlaggedAndSaysWhenTheRetryHappened() {
        let plain = RouteCheck.check(input([walk("w", minutes: 40)], noRoute: true))
        #expect(plain.findings.first?.code == RouteFindingCode.noRoute && plain.retriedNoRoute == false)
        #expect(!plain.findings[0].message.contains("30 minutes"))

        let retried = RouteCheck.check(input([walk("w", minutes: 40)], noRoute: true, retried: true))
        #expect(retried.findings.first?.code == RouteFindingCode.noRoute && retried.retriedNoRoute)
        #expect(retried.findings[0].message.contains("30 minutes"))
        #expect(retried.findings[0].fix.contains("bus or a taxi"))
        #expect(retried.showsBadge)
    }

    @Test func theRetryAsksForThirtyMinuteWalkingLimits() {
        let from = JourneyCoordinate(lat: 35.0, lon: 135.0), to = JourneyCoordinate(lat: 35.1, lon: 135.1)
        let first = TransitousPlan.requestQuery(from: from, to: to, at: t("2030-04-02T10:00").instant)
        let again = TransitousPlan.requestQuery(from: from, to: to, at: t("2030-04-02T10:00").instant, longWalks: true)
        #expect(first.contains("maxPreTransitTime=1200") && first.contains("maxPostTransitTime=1200"))
        #expect(again.contains("maxPreTransitTime=1800") && again.contains("maxPostTransitTime=1800"))
        #expect(again.contains("fromPlace=35.000000,135.000000&"))  // comma still not encoded
    }

    // MARK: Walks

    @Test func aWalkOverFifteenMinutesIsFlagged() {
        let legs = [walk("w1", minutes: 18, name: "Far Station"), ride("r")]
        let check = RouteCheck.check(input(legs))
        #expect(codes(check) == [RouteFindingCode.longWalk])
        #expect(check.findings[0].legId == "w1" && check.findings[0].severity == .warning)
        #expect(check.findings[0].message.contains("Far Station") && check.findings[0].message.contains("18 minutes"))
        #expect(check.findings[0].fix.contains("bus or a taxi"))
        #expect(codes(RouteCheck.check(input([walk("w1", minutes: 15), ride("r")]))).isEmpty)
    }

    @Test func aWalkThatIsTheWholeJourneyOnlyGetsAnInfoNote() {
        let check = RouteCheck.check(input([walk("w1", minutes: 20)]))
        #expect(check.findings.map(\.severity) == [.info] && !check.showsBadge)
    }

    @Test func aTwoPointOneKilometreWalkOnAMovingDayIsFlaggedWithLuggage() {
        let legs = [walk("w1", from: (35.0, 135.0), to: (35.017, 135.0)), ride("r")]
        let check = RouteCheck.check(input(legs, moving: true, walkMeters: ["w1": 2100]))
        #expect(codes(check) == [RouteFindingCode.longWalk])
        #expect(check.findings[0].message.contains("2.1 km") && check.findings[0].message.contains("luggage"))
    }

    @Test func aTwelveHundredMetreWalkIsOnlyFlaggedOnAMovingDay() {
        // 15 minutes at 80 m/min: not over 15 minutes, but over 1 km with luggage.
        let legs = [walk("w1"), ride("r")]
        #expect(codes(RouteCheck.check(input(legs, walkMeters: ["w1": 1200]))).isEmpty)
        let moving = RouteCheck.check(input(legs, moving: true, walkMeters: ["w1": 1200]))
        #expect(codes(moving) == [RouteFindingCode.longWalk] && moving.findings[0].message.contains("far with luggage"))
    }

    @Test func aMediumWalkOnAMovingDayIsJustInfo() {
        let check = RouteCheck.check(input([walk("w1"), ride("r")], moving: true, walkMeters: ["w1": 700]))
        #expect(codes(check) == [RouteFindingCode.luggageWalk] && !check.showsBadge)
    }

    // MARK: Changes

    @Test func aTightChangeBetweenTwoSpellingsOfABigStationIsFlagged() {
        // Arrives SHINJUKU 10:20, the next train leaves "Shinjuku" at 10:22: two minutes.
        let legs = [
            ride("r1", to: "Shinjuku", departs: "2030-04-02T10:00", arrives: "2030-04-02T10:20"),
            ride("r2", from: "Shinjuku", departs: "2030-04-02T10:22", arrives: "2030-04-02T10:50",
                 transfer: TransferHint(arrivalName: "SHINJUKU", departureName: "Shinjuku", walkMeters: 45, walkSeconds: 60)),
        ]
        let check = RouteCheck.check(input(legs))
        #expect(codes(check) == [RouteFindingCode.tightStationChange])
        #expect(check.findings[0].legId == "r2" && check.findings[0].message.contains("2 min"))
        #expect(check.findings[0].message.contains("Shinjuku"))
    }

    @Test func aTightChangeWithTheSameSpellingOrAnOrdinaryStationIsFine() {
        func legs(_ a: String, _ b: String, station: String = "Shinjuku") -> [JourneyLeg] {
            [ride("r1", to: station, departs: "2030-04-02T10:00", arrives: "2030-04-02T10:20"),
             ride("r2", from: station, departs: "2030-04-02T10:22", arrives: "2030-04-02T10:50",
                  transfer: TransferHint(arrivalName: a, departureName: b, walkMeters: 40, walkSeconds: 60))]
        }
        #expect(codes(RouteCheck.check(input(legs("Shinjuku", "Shinjuku"))))  .isEmpty)
        #expect(codes(RouteCheck.check(input(legs("MINOR", "Minor", station: "Minor")))).isEmpty)  // not a big station
        // A comfortable change (8 minutes) between two spellings.
        let relaxed = [ride("r1", to: "Tokyo", departs: "2030-04-02T10:00", arrives: "2030-04-02T10:20"),
                       ride("r2", from: "Tokyo", departs: "2030-04-02T10:28", arrives: "2030-04-02T10:50",
                            transfer: TransferHint(arrivalName: "TOKYO", departureName: "Tōkyō Station", walkMeters: 40, walkSeconds: 60))]
        #expect(codes(RouteCheck.check(input(relaxed))).isEmpty)
    }

    @Test func aTransferWalkListedAsZeroMetresIsFlagged() {
        let legs = [
            ride("r1", to: "Somewhere", departs: "2030-04-02T10:00", arrives: "2030-04-02T10:20"),
            ride("r2", from: "Somewhere Sta", departs: "2030-04-02T10:35", arrives: "2030-04-02T10:50",
                 transfer: TransferHint(arrivalName: "Somewhere", departureName: "Somewhere Sta", walkMeters: 0, walkSeconds: 0)),
        ]
        #expect(codes(RouteCheck.check(input(legs))) == [RouteFindingCode.zeroMeterTransfer])
    }

    @Test func aTransferWalkFasterThanPeopleWalkIsFlagged() {
        // 150 m in 60 s is 2.5 m/s.
        let legs = [
            ride("r1", to: "X", departs: "2030-04-02T10:00", arrives: "2030-04-02T10:20"),
            ride("r2", from: "Y", departs: "2030-04-02T10:35", arrives: "2030-04-02T10:50",
                 transfer: TransferHint(arrivalName: "X", departureName: "Y", walkMeters: 150, walkSeconds: 60)),
        ]
        let check = RouteCheck.check(input(legs))
        #expect(codes(check) == [RouteFindingCode.fastTransferWalk] && check.findings[0].message.contains("2.5 m/s"))
        // 1.4 m/s is fine.
        var slow = legs
        slow[1].transfer = TransferHint(arrivalName: "X", departureName: "Y", walkMeters: 84, walkSeconds: 60)
        #expect(codes(RouteCheck.check(input(slow))).isEmpty)
    }

    @Test func aKeptChangeWalkLegIsAlsoChecked() {
        // No hint: the change is a walk leg of 300 m in 2 minutes (2.5 m/s).
        let legs = [
            ride("r1", to: "X", departs: "2030-04-02T10:00", arrives: "2030-04-02T10:20"),
            walk("w", minutes: 2, from: (35.2, 139.2), to: (35.2027, 139.2)),
            ride("r2", from: "Y", departs: "2030-04-02T10:35", arrives: "2030-04-02T10:50"),
        ]
        #expect(codes(RouteCheck.check(input(legs))) == [RouteFindingCode.fastTransferWalk])
    }

    // MARK: Limited express

    @Test func aLimitedExpressForAShortHopIsFlagged() {
        let hop = [ride("r", direction: "Odawara [Limited Express]", stops: 1, minutes: 9)]
        let check = RouteCheck.check(input(hop))
        #expect(codes(check) == [RouteFindingCode.limitedExpressHop] && check.findings[0].message.contains("surcharge"))
        #expect(check.findings[0].severity == .warning)
    }

    @Test func aLongLimitedExpressOnlyGetsAnInfoNote() {
        let far = [ride("r", direction: "Matsumoto [Limited Express]", stops: 8, minutes: 90)]
        let check = RouteCheck.check(input(far))
        #expect(codes(check) == [RouteFindingCode.limitedExpressSurcharge] && check.findings[0].severity == .info)
        #expect(!check.showsBadge)
    }

    // MARK: Intercity

    @Test func anIntercityTripWithoutHighSpeedRailIsFlagged() {
        let tokyo = JourneyStop(name: "T", lat: 35.68, lon: 139.77), osaka = JourneyStop(name: "O", lat: 34.70, lon: 135.50)
        let slow = RouteCheck.check(input([ride("r", line: "Tokaido Line")], origin: tokyo, destination: osaka))
        #expect(codes(slow) == [RouteFindingCode.intercityNoHighSpeed] && slow.findings[0].message.contains("km"))
        for fast in [ride("r", line: "Tokaido Shinkansen"), ride("r", line: "Nozomi", operatorName: "JR Central"),
                     ride("r", line: "東海道新幹線")] {
            #expect(codes(RouteCheck.check(input([fast], origin: tokyo, destination: osaka))).isEmpty)
        }
        // Under 300 km: no worry.
        let kyoto = JourneyStop(name: "K", lat: 35.01, lon: 135.77)
        #expect(codes(RouteCheck.check(input([ride("r")], origin: osaka, destination: kyoto))).isEmpty)
    }

    // MARK: Places

    @Test func aPlaceMatchedThirtyKilometresAwayIsFlagged() {
        // A university "in Kyoto" pinned about 30 km south of the city centre.
        let far = RoutePlaceCheck(label: "destination", name: "Some University", coordinate: JourneyCoordinate(lat: 34.74, lon: 135.78),
                                  expectedAreas: ["kyoto"])
        let check = RouteCheck.check(input([ride("r")], places: [far]))
        #expect(codes(check) == [RouteFindingCode.placeFarFromArea])
        #expect(check.findings[0].message.contains("Kyoto") && check.findings[0].message.contains("km"))
        #expect(check.findings[0].legId == nil)
    }

    @Test func aPlaceInItsWardOrCityIsFine() {
        let inKyoto = RoutePlaceCheck(label: "destination", name: "Inn", coordinate: JourneyCoordinate(lat: 35.0, lon: 135.76), expectedAreas: ["Shimogyo, Kyoto"])
        let inShibuya = RoutePlaceCheck(label: "start", name: "Flat", coordinate: JourneyCoordinate(lat: 35.662, lon: 139.70), expectedAreas: ["Shibuya, Tokyo"])
        let unknown = RoutePlaceCheck(label: "start", name: "Flat", coordinate: JourneyCoordinate(lat: 10, lon: 10), expectedAreas: ["Nowhereville"])
        #expect(codes(RouteCheck.check(input([ride("r")], places: [inKyoto, inShibuya, unknown]))).isEmpty)
    }

    @Test func aWardPlaceMoreThanTwoKilometresFromTheWardIsFlagged() {
        // Said to be in Shibuya ward, but pinned in Ota ward (about 9 km away).
        let wrong = RoutePlaceCheck(label: "destination", name: "Flat", coordinate: JourneyCoordinate(lat: 35.56, lon: 139.72), expectedAreas: ["Shibuya, Tokyo"])
        #expect(codes(RouteCheck.check(input([ride("r")], places: [wrong]))) == [RouteFindingCode.placeFarFromArea])
    }

    @Test func aMatchOnAnotherCampusOrBranchIsFlagged() {
        func check(_ query: String, _ matched: String) -> [String] {
            let place = RoutePlaceCheck(label: "destination", name: "P", coordinate: nil, query: query, matchedName: matched)
            return codes(RouteCheck.check(input([ride("r")], places: [place])))
        }
        #expect(check("Example University", "Example University Hillside Campus") == [RouteFindingCode.placeOtherBranch])
        #expect(check("Example University Main Campus", "Example University Hillside Campus") == [RouteFindingCode.placeOtherBranch])
        #expect(check("Example Bank Shibuya Branch", "Example Bank Shinjuku Branch") == [RouteFindingCode.placeOtherBranch])
        #expect(check("Example University Hillside Campus", "Example University Hillside Campus").isEmpty)
        #expect(check("Example Bank Shibuya Branch", "Example Bank Shibuya Branch").isEmpty)
        #expect(check("Example Hall", "Example Hall").isEmpty)
        #expect(check("大学", "大学 吉田キャンパス") == [RouteFindingCode.placeOtherBranch])
    }

    // MARK: Ordering and the badge

    @Test func warningsComeBeforeInfoAndInfoNeverShowsTheBadge() {
        let legs = [walk("w1", minutes: 20), ride("r", direction: "X [Limited Express]", stops: 9, minutes: 60)]
        let check = RouteCheck.check(input(legs))
        #expect(codes(check) == [RouteFindingCode.longWalk, RouteFindingCode.limitedExpressSurcharge])
        #expect(check.activeWarnings(forLeg: "w1").count == 1 && check.activeWarnings(forLeg: "r").isEmpty)
        #expect(check.infos.count == 1)
    }

    @Test func aCleanJourneyHasNoFindings() {
        let legs = [walk("w1", minutes: 5), ride("r", departs: "2030-04-02T10:05", arrives: "2030-04-02T10:35"), walk("w2", minutes: 4)]
        let check = RouteCheck.check(input(legs, apple: 45))
        #expect(check.findings.isEmpty && !check.showsBadge)
    }
}

// MARK: - Storage, dismissal, moving day

@Suite struct RouteCheckStorageTests {
    let finding = RouteFinding(code: RouteFindingCode.longWalk, severity: .warning, message: "m", fix: "f", legId: "x#1")

    @Test func theCheckRoundTripsWithTheJourney() throws {
        let check = JourneyCheck(findings: [finding], appleMinutes: 44, retriedNoRoute: true, dismissedIds: [finding.id])
        let journey = Journey(origin: tokyoPoint, destination: nearPoint, legs: [walk("x#1")], check: check)
        let again = try JSONDecoder().decode(Journey.self, from: JSONEncoder().encode(journey))
        #expect(again == journey && again.check == check)
        #expect(again.check?.showsBadge == false)
    }

    @Test func journeysWithoutACheckOrWithAnUnreadableOneStillDecode() throws {
        let old = #"{"origin":{"name":"A"},"destination":{"name":"B"},"legs":[]}"#
        #expect(try JSONDecoder().decode(Journey.self, from: Data(old.utf8)).check == nil)
        let odd = #"{"origin":{"name":"A"},"destination":{"name":"B"},"legs":[],"check":{"findings":[{"code":"x","severity":"loud","message":1},{"nope":true}],"appleMinutes":"soon","dismissed":7}}"#
        let check = try #require(try JSONDecoder().decode(Journey.self, from: Data(odd.utf8)).check)
        #expect(check.findings.count == 1 && check.findings[0].severity.isUnknown && check.appleMinutes == nil)
        #expect(check.dismissedIds.isEmpty)
        let bad = #"{"origin":{"name":"A"},"destination":{"name":"B"},"legs":[],"check":"what"}"#
        #expect(try JSONDecoder().decode(Journey.self, from: Data(bad.utf8)).check == nil)
        // An unknown key on a leg is ignored; a garbled hint reads as empty.
        let leg = #"{"id":"a","kind":"ride","transfer":{"arrivalName":3}}"#
        #expect(try JSONDecoder().decode(JourneyLeg.self, from: Data(leg.utf8)).transfer?.arrivalName == "")
    }

    @Test func looksRightHidesTheBadgeUntilAFindingChanges() {
        var check = JourneyCheck(findings: [finding])
        #expect(check.showsBadge)
        check.dismissAllWarnings()
        #expect(!check.showsBadge && check.warnings.count == 1)
        // The same finding on a re-check stays dismissed; a different one shows.
        let same = check.carryingDismissals(into: JourneyCheck(findings: [finding], appleMinutes: 50))
        #expect(!same.showsBadge)
        let other = RouteFinding(code: RouteFindingCode.totalTime, severity: .warning, message: "m", fix: "f")
        let changed = check.carryingDismissals(into: JourneyCheck(findings: [finding, other]))
        #expect(changed.showsBadge && changed.activeWarnings.map(\.code) == [RouteFindingCode.totalTime])
    }

    func pack() -> Pack {
        makePack(days: [Day(id: "d1", date: date("2030-04-02"), city: "Tokyo", zone: "Asia/Tokyo", itemIds: ["go"])],
                 items: [flexible("go", 10, place: "A")])
    }

    @Test func editsStoreDismissAndReplanClearsTheBadge() throws {
        var edits = Edits()
        let legs = [JourneyLeg(id: "go#1", kind: .walk, source: .router, from: tokyoPoint, to: nearPoint)]
        _ = try edits.applyPlan(legs, origin: tokyoPoint, destination: nearPoint, forItem: "go", base: pack(),
                                check: JourneyCheck(findings: [finding]))
        #expect(edits.journeys["go"]?.check?.showsBadge == true)
        edits.dismissJourneyCheck(ofItem: "go")
        #expect(edits.journeys["go"]?.check?.showsBadge == false)
        // The Apple time arrives later: a new check, same finding, still dismissed.
        edits.setJourneyCheck(JourneyCheck(findings: [finding], appleMinutes: 30), ofItem: "go")
        #expect(edits.journeys["go"]?.check?.showsBadge == false && edits.journeys["go"]?.check?.appleMinutes == 30)
        // A re-plan brings its own check.
        _ = try edits.applyPlan(legs, origin: tokyoPoint, destination: nearPoint, forItem: "go", base: pack(),
                                check: JourneyCheck(findings: [finding]))
        #expect(edits.journeys["go"]?.check?.showsBadge == true)
        edits.setJourneyCheck(nil, ofItem: "missing")  // no journey: nothing happens
    }

    @Test func aDayWithACheckOutAndADifferentNextStayIsAMovingDay() {
        let out = stayBooking("bk-a", checkIn: "2030-04-01T15:00", checkOut: "2030-04-03T11:00")
        let next = stayBooking("bk-b", checkIn: "2030-04-03T15:00", checkOut: "2030-04-05T11:00")
        func item(_ id: String, _ booking: String, _ role: StayRole) -> PlanItem {
            PlanItem(id: id, kind: .stay, title: id, placeId: "A", bookingId: booking,
                     timing: .flexible(minutes: 0, preferredStart: nil), stayRole: role)
        }
        let days = [
            Day(id: "d1", date: date("2030-04-02"), city: "Tokyo", zone: "Asia/Tokyo", itemIds: []),
            Day(id: "d2", date: date("2030-04-03"), city: "Tokyo", zone: "Asia/Tokyo", itemIds: ["leave-a", "in-b"]),
            Day(id: "d3", date: date("2030-04-04"), city: "Tokyo", zone: "Asia/Tokyo", itemIds: ["leave-b"]),
            Day(id: "d4", date: date("2030-04-05"), city: "Tokyo", zone: "Asia/Tokyo", itemIds: ["in-a"]),
        ]
        let trip = EffectiveTrip(pack: makePack(days: days, items: [
            item("leave-a", "bk-a", .leave), item("in-b", "bk-b", .goTo), item("leave-b", "bk-b", .leave), item("in-a", "bk-a", .goTo),
        ], bookings: [out, next]))
        #expect(trip.isMovingDay(trip.days[1]))      // out of A, into B
        #expect(!trip.isMovingDay(trip.days[0]))     // nothing
        #expect(!trip.isMovingDay(trip.days[2]))     // leaving B, nowhere to go
        #expect(!trip.isMovingDay(trip.days[3]))     // only checking in
    }
}

// MARK: - Clean-ups when reading Transitous legs

@Suite struct TransitousCleanUpTests {
    let origin = JourneyStop(name: "O", lat: 35.0, lon: 135.0)
    let destination = JourneyStop(name: "D", lat: 35.1, lon: 135.1)

    func leg(mode: String = "REGIONAL_RAIL", from: String = "A", to: String = "B", short: String? = nil, display: String? = nil,
             long: String? = nil, agency: String? = nil, headsign: String? = nil, start: String = "2026-11-21T03:00:00Z",
             end: String = "2026-11-21T03:20:00Z") -> String {
        func field(_ key: String, _ value: String?) -> String { value.map { ",\"\(key)\":\"\($0)\"" } ?? "" }
        return """
        {"mode":"\(mode)","from":{"name":"\(from)","stopId":"a","lat":35.1,"lon":135.1,"tz":"Asia/Tokyo"},
         "to":{"name":"\(to)","stopId":"b","lat":35.2,"lon":135.2,"tz":"Asia/Tokyo"},
         "startTime":"\(start)","endTime":"\(end)"\(field("routeShortName", short))\(field("displayName", display))\(field("routeLongName", long))\(field("agencyName", agency))\(field("headsign", headsign))}
        """
    }

    func walk(_ from: String, _ to: String, distance: Double, seconds: Double) -> String {
        """
        {"mode":"WALK","from":{"name":"\(from)","lat":35.0,"lon":135.0,"stopId":"s1"},"to":{"name":"\(to)","lat":35.0,"lon":135.0,"stopId":"s2"},
         "duration":\(seconds),"distance":\(distance)}
        """
    }

    func legs(_ items: [String]) throws -> [JourneyLeg] {
        let itinerary = "{\"duration\":3000,\"transfers\":0,\"legs\":[\(items.joined(separator: ","))]}"
        let body = Data("{\"itineraries\":[\(itinerary)]}".utf8)
        return try #require(try TransitousPlan.routes(from: body, itemId: "it", origin: origin, destination: destination)).legs
    }

    @Test func numericLineNamesShowTheOperatorInstead() throws {
        let rides = try legs([leg(short: "1687091", display: "1687091", long: "1687091", agency: "京都市バス")])
        #expect(rides[0].line == "Kyoto City Bus" && rides[0].operatorName == "Kyoto City Bus")
        #expect(TransitousPlan.lineName(short: "205", display: "205", long: "205", agency: "Some Bus Co") == "Some Bus Co")
        // A real name still wins; nothing else left keeps the number.
        #expect(TransitousPlan.lineName(short: "G", display: nil, long: nil, agency: "Tokyo Metro") == "G")
        #expect(TransitousPlan.lineName(short: "42", display: nil, long: nil, agency: nil) == "42")
    }

    @Test func fullWidthCharactersAreMadeOrdinary() throws {
        #expect(TransitNames.normalizeWidth("宿４１") == "宿41")
        #expect(TransitNames.normalizeWidth("ＪＲ　ｎａｍｂａ") == "JR namba")
        #expect(TransitNames.normalizeWidth("カタカナ") == "カタカナ")  // kana stay as they are
        let rides = try legs([leg(from: "ＳＨＩＮＪＵＫＵ", to: "宿４１", short: "Ｙ線", headsign: "ＵＥＮＯ")])
        #expect(rides[0].from?.name == "Shinjuku" && rides[0].to?.name == "宿41" && rides[0].line == "Y線")
        #expect(rides[0].direction == "Ueno")
    }

    @Test func stationNamesAreTitleCased() {
        #expect(TransitousPlan.cleanStationName("SHIN-OSAKA") == "Shin-Osaka")
        #expect(TransitousPlan.cleanStationName("shin-osaka") == "Shin-Osaka")
        #expect(TransitousPlan.cleanStationName("jr namba") == "JR Namba")
        #expect(TransitousPlan.cleanStationName("Kyoto Station") == "Kyoto Station")
        #expect(TransitousPlan.cleanStationName("京都") == "京都")
    }

    @Test func japaneseOperatorsAreMappedToEnglish() throws {
        let cases: [(String, String)] = [
            ("京阪電気鉄道", "Keihan"), ("南海電気鉄道", "Nankai"), ("東日本旅客鉄道", "JR East"), ("東京地下鉄", "Tokyo Metro"),
            ("小田急電鉄", "Odakyu"), ("阪急電鉄", "Hankyu"), ("近畿日本鉄道", "Kintetsu"), ("大阪市高速電気軌道", "Osaka Metro"),
            ("京都市交通局", "Kyoto Municipal Subway"), ("叡山電鉄", "Eizan Electric Railway"), ("京福電気鉄道", "Keifuku (Randen)"),
            ("西日本旅客鉄道 近畿統括本部", "JR West"),
        ]
        for (japanese, english) in cases { #expect(TransitNames.englishOperator(japanese) == english) }
        #expect(TransitNames.englishOperator("Keisei") == "Keisei")
        #expect(TransitNames.englishOperator("未知の鉄道") == "未知の鉄道")
        let rides = try legs([leg(display: "京阪本線", long: "京阪本線", agency: "京阪電気鉄道")])
        #expect(rides[0].operatorName == "Keihan")
    }

    @Test func modeOtherIsARideAndTheModeNeverNamesTheLine() throws {
        let monorail = try legs([leg(mode: "OTHER", from: "HANEDA", to: "HAMAMATSUCHO")])
        #expect(monorail[0].kind == .ride && monorail[0].line == "Monorail" && monorail[0].from?.name == "Haneda")
        let named = try legs([leg(mode: "OTHER", display: "Tokyo Monorail Haneda Line", agency: "東京モノレール")])
        #expect(named[0].line == "Tokyo Monorail Haneda Line" && named[0].operatorName == "Tokyo Monorail")
        // The same line under two modes reads the same.
        let a = try legs([leg(mode: "REGIONAL_RAIL", short: "Keihan Line", agency: "京阪電気鉄道")])
        let b = try legs([leg(mode: "SUBWAY", short: "Keihan Line", agency: "京阪電気鉄道")])
        #expect(a[0].line == b[0].line && a[0].operatorName == b[0].operatorName)
    }

    @Test func aChangeKeepsTheRawSpellingsAndTheShortWalkForTheCheck() throws {
        let planned = try legs([
            leg(from: "Shinjuku", to: "SHINJUKU", short: "A", start: "2026-11-21T03:00:00Z", end: "2026-11-21T03:20:00Z"),
            walk("SHINJUKU", "Shinjuku", distance: 45, seconds: 20),
            leg(from: "Shinjuku", to: "Naka", short: "B", start: "2026-11-21T03:22:00Z", end: "2026-11-21T03:50:00Z"),
        ])
        #expect(planned.map(\.kind) == [.ride, .ride])
        let hint = try #require(planned[1].transfer)
        #expect(hint.arrivalName == "SHINJUKU" && hint.departureName == "Shinjuku" && hint.walkMeters == 45 && hint.walkSeconds == 20)
        #expect(planned[0].transfer == nil)
        // The route check reads it: two minutes, two spellings, a big station, and 45 m in 20 s (2.3 m/s).
        let check = RouteCheck.check(RouteCheckInput(origin: origin, destination: destination, legs: planned))
        #expect(Set(codes(check)) == [RouteFindingCode.tightStationChange, RouteFindingCode.fastTransferWalk])
    }

    @Test func aZeroMetreChangeWalkIsKept() throws {
        let planned = try legs([
            leg(from: "A", to: "Tokyo", short: "A", start: "2026-11-21T03:00:00Z", end: "2026-11-21T03:20:00Z"),
            walk("Tokyo", "Tokyo", distance: 0, seconds: 0),
            leg(from: "Tokyo", to: "Naka", short: "B", start: "2026-11-21T03:40:00Z", end: "2026-11-21T03:50:00Z"),
        ])
        #expect(planned[1].transfer?.walkMeters == 0)
        #expect(codes(RouteCheck.check(RouteCheckInput(origin: origin, destination: destination, legs: planned))) == [RouteFindingCode.zeroMeterTransfer])
    }
}
