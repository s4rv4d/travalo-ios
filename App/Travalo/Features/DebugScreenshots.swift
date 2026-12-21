#if DEBUG
import SwiftUI
import TripCore

// Debug-only test hooks for screenshots of single screens, compiled out of Release:
//   -TravaloDemo YES                 loads the bundled demo trip when the phone has none
//   -TravaloScreenshot <screen>      opens one screen on launch, for example `flightDetail`,
//                                    `trainDetail` (the demo train's step) or `trainConfirm`
//                                  `phrasebook`, `phrasebookSearch`, `phraseCard`, `translateTab` open the Translate tab
// Step details open in the map sheet at its full height; forms open as their sheet.

enum DebugScreenshot: String, CaseIterable {
    // Step details on the map
    case flightDetail, landingDetail, journeyDetail, rideDetail, walkDetail, stayDetail, activityDetail, planDetail, timeNotSetDetail
    // A booked train's step (seat, platform, "Collect tickets first", its stations)
    case trainDetail
    // A train planned but not bought yet (the demo's "Train back to Tokyo"): its step with
    // "Add ticket details", and the day it moves between stays (the map's day list at full height)
    case plannedTrainDetail, travelDay
    // "Ticket details" for that planned train (the form "Add ticket details" opens)
    case ticketDetails
    // A booking's detail screen, pushed on the Docs tab
    case bookingFlight, bookingStay, bookingTrain
    // Input sheets
    case addSomething, editItem, setTime, manualBooking, importReview, importConfirm, legEdit, stationChooser, placeSearch, pinEdit, arTest
    // "Send bags ahead": the trip's first move, else an invented Tokyo to Kyoto one
    case luggageSheet
    // The Confirm screen with a train e-voucher and its stations on the map
    case trainConfirm
    // The Currency tab, with ¥1,280 and tax on
    case currency, currencySwapped, currencySettings
    // The Food layer on the map (live MapKit results around Shibuya)
    case foodMap, foodRamen, foodDetail, foodList
    // The toilets, bins and konbini layer around Shibuya, with hand-made places (no network)
    case toiletMap, toiletNearest, toiletDetail

    // The Translate tab: the tab itself (Type), the Words list, a search in it, a word full screen
    case translateTab, phrasebook, phrasebookSearch, phraseCard

    // "Go home": the pill over the tab bar on the map, its sheet, the sheet while the route updates
    // (a demo evening at Akihabara, a canned route to the Asakusa stay, no network)
    case homePill, homeRoute, homeRouteUpdating

    static let current: DebugScreenshot? = UserDefaults.standard.string(forKey: "TravaloScreenshot").flatMap(Self.init)
    static let loadsDemo = UserDefaults.standard.bool(forKey: "TravaloDemo")

    var isHome: Bool { self == .homePill || self == .homeRoute || self == .homeRouteUpdating }

    var isFood: Bool { self == .foodMap || self == .foodRamen || self == .foodDetail || self == .foodList }

    var isAmenity: Bool { self == .toiletMap || self == .toiletNearest || self == .toiletDetail }

    var isWords: Bool { self == .phrasebook || self == .phrasebookSearch || self == .phraseCard }

    var isTranslate: Bool { self == .translateTab || isWords }

    var isCurrency: Bool { self == .currency || self == .currencySwapped || self == .currencySettings }

    var isBookingDetail: Bool { self == .bookingFlight || self == .bookingStay || self == .bookingTrain }

    /// The first booking of the demo trip this screen shows.
    func booking(in trip: EffectiveTrip) -> Booking? {
        trip.bookings.values.sorted { BookingText.sortInstant($0) < BookingText.sortInstant($1) }.first {
            switch (self, $0.details) {
            case (.bookingFlight, .flight), (.bookingStay, .stay), (.bookingTrain, .transport): return true
            default: return false
            }
        }
    }

    var isStepDetail: Bool {
        switch self {
        case .flightDetail, .landingDetail, .journeyDetail, .rideDetail, .walkDetail, .stayDetail, .activityDetail, .planDetail,
             .timeNotSetDetail, .trainDetail, .plannedTrainDetail, .travelDay: return true
        default: return false
        }
    }

    /// The first day with a train planned but not bought yet (`travelDay`).
    static func plannedTrainDay(in trip: EffectiveTrip) -> String? {
        trip.days.first { day in trip.items(on: day).contains { trip.booking(for: $0)?.isPlannedRide == true } }?.id
    }

    /// The first step of the trip this screen shows.
    @MainActor
    func target(in trip: EffectiveTrip, now: Date) -> (dayId: String, step: DayStep)? {
        // A journey or ride with timetable times first, else any.
        for strict in [true, false] {
            for day in trip.days {
                let context = DayContext(trip: trip, day: day, now: now)
                if let step = context.steps.first(where: { matches($0, trip: trip, strict: strict) }) { return (day.id, step) }
            }
        }
        return nil
    }

    private func matches(_ step: DayStep, trip: EffectiveTrip, strict: Bool) -> Bool {
        switch (self, step.kind) {
        case (.flightDetail, .item): return step.entry?.item.kind == .flight
        case (.landingDetail, .landing): return true
        case (.journeyDetail, .arrival):
            return step.itemId.flatMap { trip.journeys[$0] }?.legs.contains { $0.kind == .ride && (!strict || $0.departs != nil) } == true
        case (.rideDetail, .leg(let leg, _, _)): return leg.kind == .ride && (!strict || leg.departs != nil)
        case (.walkDetail, .leg(let leg, _, _)): return leg.kind == .walk
        case (.stayDetail, .item): return step.entry?.stayRole != nil
        case (.activityDetail, .item), (.activityDetail, .arrival):
            return step.entry?.item.kind == .activity && step.entry?.isTimeNotSet == false
        case (.planDetail, .item), (.planDetail, .arrival):
            return step.entry?.item.kind == .plan && step.entry?.isUntimed == false
        case (.timeNotSetDetail, .item), (.timeNotSetDetail, .arrival): return step.entry?.isTimeNotSet == true
        case (.trainDetail, .item), (.trainDetail, .arrival):
            guard let entry = step.entry, !entry.isUntimed, case .transport? = trip.booking(for: entry.item)?.details else { return false }
            return true
        case (.plannedTrainDetail, .item), (.plannedTrainDetail, .arrival):
            return step.entry.flatMap { trip.booking(for: $0.item) }?.isPlannedRide == true
        default: return false
        }
    }

    /// Plans the journeys of every day (the map only plans the day it shows), so journey and
    /// leg screens have legs to show.
    @MainActor
    static func planAllJourneys(store: TripStore, journeys: JourneyCoordinator, resolver: PlaceResolver) async {
        guard let trip = store.trip else { return }
        for day in trip.days {
            for entry in schedule(day, in: trip).entries where journeys.needsAttention(entry, in: trip) {
                await journeys.ensureJourney(for: entry.item.id, store: store, resolver: resolver)
            }
        }
    }
}

// MARK: - "Go home" with invented data

extension DebugScreenshot {
    /// 17:33 on the demo trip's second Tokyo day, staying at its Asakusa hotel.
    static let homeNow = LocalTime(local: "2027-03-13T17:33", zone: "Asia/Tokyo")!.instant
    /// Akihabara Electric Town, where the demo day's last plan is.
    static let homeHere = JourneyCoordinate(lat: 35.6984, lon: 139.7731)

    /// An invented route: a short walk, the Ginza Line to Asakusa, a walk to the hotel; and an
    /// invented other route on the Tsukuba Express.
    @MainActor
    static func homeRoute() -> GoHomeModel.Route {
        func at(_ local: String) -> LocalTime { LocalTime(local: "2027-03-13T" + local, zone: "Asia/Tokyo")! }
        func stop(_ name: String, _ lat: Double, _ lon: Double, station: Bool = true) -> JourneyStop {
            JourneyStop(name: name, lat: lat, lon: lon, isStation: station)
        }
        let here = JourneyStop(name: "Your location", lat: homeHere.lat, lon: homeHere.lon)
        let hotel = JourneyStop(name: "Kaminari Lane Hotel", lat: 35.7106, lon: 139.7949, placeId: "p-stay-asakusa")
        let suehirocho = stop("Suehirocho", 35.7027, 139.7717)
        let asakusa = stop("Asakusa", 35.7111, 139.7976)
        let along = [("Ueno-hirokoji", "17:42"), ("Ueno", "17:44"), ("Inaricho", "17:46"), ("Tawaramachi", "17:48")]
            .map { JourneyStop(name: $0.0, isStation: true, arrives: at($0.1)) }
        let id = "owner-home-demo"
        let legs = [
            JourneyLeg(id: id + "#1", kind: .walk, source: .router, from: here, to: suehirocho, minutes: 4),
            JourneyLeg(id: id + "#2", kind: .ride, source: .router, from: suehirocho, to: asakusa, line: "Ginza Line",
                       lineColor: "F39700", direction: "Asakusa", stops: 5, minutes: 10, departs: at("17:41"),
                       arrives: at("17:51"), lineTextColor: "FFFFFF", operatorName: "Tokyo Metro", intermediateStops: along),
            JourneyLeg(id: id + "#3", kind: .walk, source: .router, from: asakusa, to: hotel, minutes: 6),
        ]
        let txAkihabara = stop("Akihabara", 35.6981, 139.7742)
        let txAsakusa = stop("Asakusa (TX)", 35.7135, 139.7922)
        let other = [
            JourneyLeg(id: id + "#1", kind: .walk, source: .router, from: here, to: txAkihabara, minutes: 3),
            JourneyLeg(id: id + "#2", kind: .ride, source: .router, from: txAkihabara, to: txAsakusa, line: "Tsukuba Express",
                       lineColor: "2E3192", direction: "Tsukuba", stops: 2, minutes: 4, departs: at("17:44"),
                       arrives: at("17:48"), lineTextColor: "FFFFFF"),
            JourneyLeg(id: id + "#3", kind: .walk, source: .router, from: txAsakusa, to: hotel, minutes: 9),
        ]
        let planned = homeNow.addingTimeInterval(-20)
        return GoHomeModel.Route(
            legs: legs, otherRoutes: [other], origin: here, destination: hotel,
            stamp: HomePlanStamp(bookingId: "b-stay-asakusa", origin: homeHere, plannedAt: planned,
                                 firstDeparture: at("17:41").instant),
            usedTransit: true)
    }
}

extension DebugScreenshot: Identifiable {
    var id: String { rawValue }
}

/// The input sheet a screenshot asks for, filled from the demo trip.
struct DebugScreenshotSheet: View {
    @Environment(TripStore.self) private var store
    let shot: DebugScreenshot
    @State private var session = ImportSession()

    var body: some View {
        if let trip = store.trip {
            content(trip)
        }
    }

    @ViewBuilder
    private func content(_ trip: EffectiveTrip) -> some View {
        let items = trip.days.flatMap { day in day.itemIds.compactMap { trip.items[$0] } }
        switch shot {
        case .addSomething:
            AddItemSheet(target: AddTarget(dayId: trip.days.dropFirst(2).first?.id ?? trip.days.first?.id ?? ""))
        case .editItem:
            if let item = items.first(where: { if case .flexible = $0.timing { return true } else { return false } }) ?? items.first {
                EditItemSheet(itemId: item.id)
            }
        case .setTime:
            if let item = items.first(where: { $0.awaitsTime }) ?? items.first(where: { $0.kind == .activity }) ?? items.first {
                SetPlanTimeSheet(itemId: item.id)
            }
        case .manualBooking:
            ManualBookingForm(session: session)
        case .importReview:
            if let booking = trip.bookings.values.sorted(by: { $0.id < $1.id }).first(where: { $0.type == .flight }) {
                BookingReviewSheet(bookingId: booking.id)
            }
        case .ticketDetails:
            if let booking = trip.bookings.values.sorted(by: { $0.id < $1.id }).first(where: \.isPlannedRide)
                ?? trip.bookings.values.sorted(by: { $0.id < $1.id }).first(where: { $0.type == .transport }) {
                BookingReviewSheet(bookingId: booking.id, ticket: true)
            }
        case .importConfirm:
            DebugImportConfirm()
        case .trainConfirm:
            DebugImportConfirm(train: true)
        case .legEdit:
            if let (itemId, leg) = firstLeg(trip, kind: .ride) {
                LegDetailsSheet(route: LegRoute(itemId: itemId, legId: leg.id))
            }
        case .stationChooser:
            if let (itemId, leg) = firstLeg(trip, kind: .ride) {
                StationChooserSheet(choice: StationChoice(itemId: itemId, legId: leg.id, end: .to, current: leg.to,
                                                          anchor: leg.to?.coordinate))
            }
        case .placeSearch:
            PlaceSearchSheet(initialQuery: "Senso-ji", inJapan: true) { _ in }
        case .pinEdit:
            if let place = trip.places.values.sorted(by: { $0.id < $1.id }).first(where: { $0.hasCoordinates && $0.address != nil }) {
                PinEditorSheet(place: place)
            }
        case .arTest:
            ARTestWalkSheet()
        case .luggageSheet:
            LuggageSheet(move: LuggageMoves.moves(in: trip).first ?? Self.demoLuggageMove)
        default:
            EmptyView()
        }
    }

    /// An invented move (made-up stays, a Shibuya-area pin) for trips with no city change.
    private static let demoLuggageMove: LuggageMove = {
        let out = CalendarDate("2026-11-24")!
        return LuggageMove(
            fromBookingId: "demo-a", toBookingId: "demo-b", fromName: "Sample Garden Inn", toName: "Example Machiya",
            fromCity: "Tokyo", toCity: "Kyoto", fromLat: 35.659, fromLon: 139.700, toLat: 35.011, toLon: 135.768,
            checkOutDay: out, nextCheckInDay: out, dropOffDay: out.adding(days: -1),
            dropOffBy: LocalTime(day: out.adding(days: -1), hour: 18, minute: 0, zone: "Asia/Tokyo")!,
            arrivalDay: out, sameDayChangeover: true)
    }()

    private func firstLeg(_ trip: EffectiveTrip, kind: JourneyLegKind) -> (String, JourneyLeg)? {
        for (itemId, journey) in trip.journeys.sorted(by: { $0.key < $1.key }) {
            if let leg = journey.legs.first(where: { $0.kind == kind }) { return (itemId, leg) }
        }
        return nil
    }
}

/// The import "Check what was read" screen filled with invented bookings (some values flagged).
private struct DebugImportConfirm: View {
    @State private var session: ImportSession

    init(train: Bool = false) {
        _session = State(initialValue: train ? Self.trainSession() : Self.demoSession())
    }

    /// A rail e-voucher (invented seller), with its stations already found so the screen does not
    /// wait for Apple's search: Shinjuku printed in Japanese, the lake station in English.
    @MainActor
    private static func trainSession() -> ImportSession {
        func f(_ s: String, review: Bool = false, snippet: String? = nil) -> WrappedField {
            WrappedField(value: .string(s), snippet: snippet, review: review)
        }
        func t(_ s: String) -> WrappedField { WrappedField(value: .dateTime(local: s, zone: "Asia/Tokyo"), review: false) }
        let train = ExtractedBooking(type: "transport", matchId: nil, mergeKey: "demo-train", fields: [
            "mode": f("Limited Express"), "name": f("Fuji Excursion"), "trainNumber": f("Fuji Excursion 7"),
            "from": f("新宿", snippet: "新宿 → 河口湖"), "to": f("Kawaguchiko Station"),
            "depart": t("2026-11-23T08:30"), "arrive": t("2026-11-23T10:26"),
            "car": f("3"), "seat": f("5A"),
            "ticketCollection": f("Please exchange this voucher for a physical ticket at a JR ticket machine before boarding."),
            "status": f("confirmed"), "reference": f("DEMO-RAIL-21")])
        let session = ImportSession()
        let draft = DraftFactory.makeDraft(from: train, sourceDocId: nil, existing: [:])
        draft.startZone = "Asia/Tokyo"
        draft.endZone = "Asia/Tokyo"
        for key in ["from", "to"] {
            let name = draft.text(key)
            if let pin = TrainStations.pin(for: name) {
                draft.stationMatches[key] = PlaceMatch(name: pin.name, formattedAddress: nil, latitude: pin.coordinate.lat,
                                                       longitude: pin.coordinate.lon, isApproximate: false, query: name)
                draft.stationLookupNames[key] = name
            }
        }
        session.drafts = [draft]
        return session
    }

    var body: some View {
        NavigationStack {
            ScrollView { ConfirmContent(session: session).padding(16) }
                .safeAreaInset(edge: .bottom) {
                    Button("Add to my trip") {}.buttonStyle(.tvPrimary).padding(16).background(Color.tvPage)
                }
                .foregroundStyle(Color.tvText)
                .pageBackground()
                .navigationTitle("Check what was read")
                .navigationBarTitleDisplayMode(.inline)
        }
        .presentationBackground(Color.tvPage)
    }

    @MainActor
    private static func demoSession() -> ImportSession {
        func f(_ s: String, review: Bool = false, snippet: String? = nil, reason: String? = nil) -> WrappedField {
            WrappedField(value: .string(s), snippet: snippet, review: review, reason: reason)
        }
        func t(_ s: String, review: Bool = false, zone: String? = nil) -> WrappedField {
            WrappedField(value: .dateTime(local: s, zone: zone), review: review)
        }
        let flight = ExtractedBooking(type: "flight", matchId: nil, mergeKey: "demo-flight", fields: [
            "airline": f("Sample Air"), "number": f("SA 123"),
            "fromIata": f("AAA"), "fromCity": f("Exampleton"), "fromTerminal": f("2"),
            "toIata": f("BBB"), "toCity": f("Testville"),
            "scheduledDepart": t("2026-11-21T09:40", zone: "Asia/Kolkata"),
            "scheduledArrive": t("2026-11-21T19:15", review: true, zone: "Asia/Tokyo"),
            "seat": f("14A", review: true, snippet: "Seat 14A", reason: "value_not_in_snippet"),
            "cabin": f("Economy"), "status": f("confirmed"), "reference": f("DEMO42")])
        let stay = ExtractedBooking(type: "stay", matchId: nil, mergeKey: "demo-stay", fields: [
            "name": f("Sample Garden Inn"), "address": f("1-2-3 Example Street, Testville", review: true, reason: "snippet_not_found"),
            "checkIn": t("2026-11-21T15:00", zone: "Asia/Tokyo"), "checkOut": t("2026-11-24T11:00", zone: "Asia/Tokyo"),
            "guests": WrappedField(value: .number(2), review: false), "status": f("confirmed"), "reference": f("DEMO-7788")])
        let session = ImportSession()
        let drafts = [flight, stay].map { DraftFactory.makeDraft(from: $0, sourceDocId: nil, existing: [:]) }
        drafts[1].isDuplicate = false
        session.drafts = drafts
        return session
    }
}
#endif
