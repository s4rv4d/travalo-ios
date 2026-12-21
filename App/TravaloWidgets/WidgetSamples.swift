import Foundation
import TripCore

/// A made-up day for the widget gallery and previews (the island.png wireframe's day).
enum WidgetSamples {
    static func at(_ local: String) -> Date {
        LocalTime(local: local, zone: "Asia/Tokyo")?.instant ?? Date()
    }

    /// The 12-hour label the app would show for a wall time such as "13:10": "1:10 PM".
    static func label(_ hhmm: String) -> String {
        let parts = hhmm.split(separator: ":").compactMap { Int($0) }
        return parts.count == 2 ? LocalTime.text12(hour: parts[0], minute: parts[1]) : hhmm
    }

    static let snapshot: WidgetSnapshot = {
        let stay = WidgetStay(bookingId: "s", name: "Asakusa Airbnb", checkIn: at("2026-11-21T15:00"), checkInText: label("15:00"),
                              checkOutText: "Mon 23 Nov, 10:00 AM", isCheckInNight: true, goToStepId: "go", goToDayId: "d1")
        let steps = [
            WidgetStep(id: "land", dayId: "d1", kind: .landing, title: "Land at Narita T1", symbol: "airplane.arrival",
                       start: at("2026-11-21T13:10"), timeText: label("13:10"), detail: "NH 9 · Terminal 1", status: .done),
            WidgetStep(id: "walk", dayId: "d1", kind: .walk, title: "Walk to Narita Airport T1 Station", symbol: "figure.walk",
                       start: at("2026-11-21T13:53"), end: at("2026-11-21T14:00"), timeText: label("13:53"),
                       leaveBy: at("2026-11-21T13:53"), detail: "7 min walk"),
            WidgetStep(id: "ride", dayId: "d1", kind: .ride, title: "Skyliner to Ueno", symbol: "tram.fill",
                       start: at("2026-11-21T14:05"), end: at("2026-11-21T14:46"), timeText: label("14:05"),
                       leaveBy: at("2026-11-21T14:05"), detail: "Platform 4 · for Keisei Ueno", lineColor: "#1F4AA8"),
            WidgetStep(id: "go", dayId: "d1", kind: .arrival, title: "Go to Asakusa Airbnb", symbol: "house.fill",
                       area: "Asakusa"),
            WidgetStep(id: "sushi", dayId: "d1", kind: .item, title: "Dinner in Asakusa", symbol: "mappin.and.ellipse",
                       isTimeNotSet: true),
        ]
        let day = WidgetDay(id: "d1", date: CalendarDate("2026-11-21")!, number: 4, city: "Tokyo", zone: "Asia/Tokyo",
                            start: at("2026-11-21T00:00"), end: at("2026-11-22T00:00"), steps: steps, stay: stay)
        return WidgetSnapshot(generatedAt: at("2026-11-21T13:40"), tripTitle: "Japan", tripStart: at("2026-11-18T00:00"),
                              tripEnd: at("2026-12-08T00:00"), departure: steps[0], days: [day])
    }()

    static let now = at("2026-11-21T13:41")
    static let entry = TripEntry(date: now, snapshot: snapshot, now: now)

    static func at(_ local: String, _ zone: String) -> Date {
        LocalTime(local: local, zone: zone)?.instant ?? Date()
    }

    // Invented airports, each on a real zone so the local times and the "+1" come out right.
    static let hometownZone = "Europe/Paris"
    static let hubZone = "Asia/Riyadh"

    /// SA 123, Hometown (HMT) 8:50 PM to Exampleton (EXM) 1:10 PM the next day: 8 h 20 in the air.
    static let outboundFlight = WidgetFlight(
        airline: "Sample Air", number: "SA 123",
        from: .init(code: "HMT", city: "Hometown", terminal: "2", at: at("2026-11-20T20:50", hometownZone), zone: hometownZone),
        to: .init(code: "EXM", city: "Exampleton", terminal: "1", at: at("2026-11-21T13:10"), zone: "Asia/Tokyo"),
        seat: "14A", leaveBy: at("2026-11-20T17:50", hometownZone))

    /// Hours before a trip whose first day holds only the flight out (invented data; the trip starts at the flight).
    static let beforeTripSnapshot: WidgetSnapshot = {
        let depart = outboundFlight.from.at
        let flight = WidgetStep(id: "fly", dayId: "b1", kind: .item, title: "SA 123 · Hometown to Exampleton", symbol: "airplane",
                                start: depart, end: outboundFlight.to.at, timeText: label("20:50"),
                                leaveBy: outboundFlight.leaveBy, area: "Hometown Airport", flight: outboundFlight)
        let d1 = WidgetDay(id: "b1", date: CalendarDate("2026-11-20")!, number: 1, city: "Hometown", zone: hometownZone,
                           start: at("2026-11-20T00:00", hometownZone), end: at("2026-11-21T00:00", hometownZone), steps: [flight])
        func later(_ id: String, _ kind: WidgetStep.Kind, _ title: String, _ symbol: String, _ time: String) -> WidgetStep {
            WidgetStep(id: id, dayId: "b2", kind: kind, title: title, symbol: symbol,
                       start: at("2026-11-21T\(time)"), timeText: label(time))
        }
        let d2 = WidgetDay(id: "b2", date: CalendarDate("2026-11-21")!, number: 2, city: "Exampleton", zone: "Asia/Tokyo",
                           start: at("2026-11-21T00:00"), end: at("2026-11-22T00:00"), steps: [
            later("land", .landing, "Land at Exampleton Airport", "airplane.arrival", "13:10"),
            later("train", .ride, "Express to Central Station", "tram.fill", "14:05"),
            later("hotel", .item, "Check in at Example Hotel", "bed.double.fill", "15:30"),
            later("dinner", .item, "Dinner at Sample Noodles", "fork.knife", "19:00"),
        ])
        let d3 = WidgetDay(id: "b3", date: CalendarDate("2026-11-22")!, number: 3, city: "Exampleton", zone: "Asia/Tokyo",
                           start: at("2026-11-22T00:00"), end: at("2026-11-23T00:00"), steps: [
            WidgetStep(id: "tour", dayId: "b3", kind: .item, title: "Old town walking tour", symbol: "ticket.fill",
                       start: at("2026-11-22T09:30"), timeText: label("09:30")),
            WidgetStep(id: "castle", dayId: "b3", kind: .item, title: "Sample Castle", symbol: "ticket.fill",
                       start: at("2026-11-22T13:00"), timeText: label("13:00")),
            WidgetStep(id: "ramen", dayId: "b3", kind: .item, title: "Lunch at Sample Ramen", symbol: "fork.knife",
                       start: at("2026-11-22T15:00"), timeText: label("15:00")),
        ])
        return WidgetSnapshot(generatedAt: at("2026-11-20T15:00", hometownZone), tripTitle: "Japan Trip", tripStart: depart,
                              tripEnd: at("2026-11-23T00:00"), departure: flight, days: [d1, d2, d3])
    }()

    static func flightEntry(at now: Date) -> TripEntry { TripEntry(date: now, snapshot: beforeTripSnapshot, now: now) }

    /// Five hours before take-off, an hour before leaving for the airport.
    static let beforeTripNow = at("2026-11-20T15:55", hometownZone)
    static let beforeTripEntry = flightEntry(at: beforeTripNow)
    /// 25 minutes before take-off.
    static let boardingEntry = flightEntry(at: at("2026-11-20T20:25", hometownZone))
    /// Over halfway there.
    static let inAirEntry = flightEntry(at: at("2026-11-21T09:30"))

    /// Day 3 of a trip, a layover day: its only step is the long-haul connection out of the hub,
    /// the night after landing there from Hometown (invented data).
    static let connectionSnapshot: WidgetSnapshot = {
        let first = WidgetFlight(
            airline: "Sample Air", number: "SA 77",
            from: .init(code: "HMT", city: "Hometown", terminal: "2", at: at("2026-11-19T14:10", hometownZone), zone: hometownZone),
            to: .init(code: "HUB", city: "Hub City", at: at("2026-11-19T23:40", hubZone), zone: hubZone), seat: "21C",
            leaveBy: at("2026-11-19T11:10", hometownZone))
        let second = WidgetFlight(
            airline: "Example Airways", number: "XY 0418",
            from: .init(code: "HUB", city: "Hub City", at: at("2026-11-20T19:50", hubZone), zone: hubZone),
            to: .init(code: "EXM", city: "Exampleton", terminal: "1", at: at("2026-11-21T11:35"), zone: "Asia/Tokyo"),
            seat: "32K")
        func flightStep(_ id: String, _ day: String, _ flight: WidgetFlight, status: WidgetStep.Status) -> WidgetStep {
            WidgetStep(id: id, dayId: day, kind: .item, title: "\(flight.number) · \(flight.from.label) to \(flight.to.label)",
                       symbol: "airplane", start: flight.from.at, end: flight.to.at, timeText: flight.from.timeText,
                       leaveBy: flight.leaveBy, status: status, flight: flight)
        }
        func day(_ id: String, _ date: String, _ number: Int, _ city: String, _ zone: String, _ steps: [WidgetStep]) -> WidgetDay {
            let calendarDate = CalendarDate(date)!
            return WidgetDay(id: id, date: calendarDate, number: number, city: city, zone: zone,
                             start: at("\(date)T00:00", zone), end: at("\(calendarDate.adding(days: 1))T00:00", zone), steps: steps)
        }
        func later(_ id: String, _ kind: WidgetStep.Kind, _ title: String, _ symbol: String, _ time: String) -> WidgetStep {
            WidgetStep(id: id, dayId: "c4", kind: kind, title: title, symbol: symbol,
                       start: at("2026-11-21T\(time)"), timeText: label(time))
        }
        let days = [
            day("c1", "2026-11-18", 1, "Hometown", hometownZone, [
                WidgetStep(id: "pack", dayId: "c1", kind: .item, title: "Pack the bags", symbol: "suitcase.fill",
                           start: at("2026-11-18T19:00", hometownZone), timeText: label("19:00"), status: .done),
            ]),
            day("c2", "2026-11-19", 2, "Hometown", hometownZone, [flightStep("out", "c2", first, status: .done)]),
            day("c3", "2026-11-20", 3, "Hub City", hubZone, [flightStep("on", "c3", second, status: .upcoming)]),
            day("c4", "2026-11-21", 4, "Exampleton", "Asia/Tokyo", [
                later("land2", .landing, "Land at Exampleton Airport", "airplane.arrival", "11:35"),
                later("train2", .ride, "Express to Central Station", "tram.fill", "12:40"),
                later("hotel2", .item, "Check in at Example Hotel", "bed.double.fill", "15:00"),
            ]),
        ]
        return WidgetSnapshot(generatedAt: at("2026-11-20T15:00", hubZone), tripTitle: "Japan Trip", tripStart: days[0].start,
                              tripEnd: days[3].end, departure: days[0].steps.first, days: days)
    }()

    /// 3:47 PM in Hub City, 4 h 3 min before the connection.
    static let connectionNow = at("2026-11-20T15:47", hubZone)
    static let connectionEntry = TripEntry(date: connectionNow, snapshot: connectionSnapshot, now: connectionNow)

    static let liveContent = LiveLegContent(
        itemId: "go", legId: "ride", dayId: "d1", kind: "ride", symbol: "tram.fill", title: "Skyliner to Ueno",
        detail: "from Narita T1 · for Keisei Ueno · 5 stops left", line: "Skyliner", lineColor: "#1F4AA8",
        direction: "Keisei Ueno", toName: "Keisei Ueno", stopsLeft: 5, departs: Date().addingTimeInterval(11 * 60 + 42),
        arrives: Date().addingTimeInterval(53 * 60), destination: "Asakusa Airbnb",
        journeyArrives: Date().addingTimeInterval(80 * 60), legIndex: 1, legCount: 4,
        segments: [
            .init(kind: "walk", status: "done"), .init(kind: "ride", status: "active", color: "#1F4AA8"),
            .init(kind: "walk", status: "upcoming"), .init(kind: "ride", status: "upcoming", color: "#8F4E00"),
        ],
        nextTitle: "Walk to Ueno Station")
}
