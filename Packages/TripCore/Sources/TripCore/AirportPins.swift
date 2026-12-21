import Foundation

// Where airports are, so an answer to "SIN airport terminal 3" can be checked before it becomes
// the start of a journey.
//
// Why: every airport lookup was held to Japan, and the first answer whose name said "terminal"
// was taken. Landing at Singapore Changi Terminal 3, the search found Haneda Terminal 3, so the
// ride "into town" began with "Walk to Haneda Airport Terminal 3". Terminal names repeat across
// airports (Narita, Haneda and Changi all have a Terminal 3; Narita, Haneda and Kansai a
// Terminal 2), so a terminal is only taken when it lies at the airport the flight lands at: near
// that airport's known pin, or near the airport's own search answer when the code is not listed
// here. Whether to search in Japan comes from the airport, not from the app being for Japan.

public enum AirportPins {
    /// How far a terminal (or the airport's own answer) may be from the airport's pin. The
    /// terminals of one airport are a few kilometres apart at most (Narita T1 to T3, Kansai T1 to
    /// T2); the nearest other airport is much further (Haneda and Narita are 60 km apart, Kansai
    /// and Itami 45 km, Kansai and Kobe 20 km).
    public static let terminalMeters = 8_000.0

    /// Airports in Japan, by code: the middle of their passenger terminals.
    public static let japan: [String: JourneyCoordinate] = [
        "NRT": .init(lat: 35.7720, lon: 140.3929), "HND": .init(lat: 35.5494, lon: 139.7798),
        "KIX": .init(lat: 34.4347, lon: 135.2440), "ITM": .init(lat: 34.7855, lon: 135.4382),
        "UKB": .init(lat: 34.6328, lon: 135.2239), "NGO": .init(lat: 34.8584, lon: 136.8054),
        "CTS": .init(lat: 42.7752, lon: 141.6923), "FUK": .init(lat: 33.5859, lon: 130.4507),
        "OKA": .init(lat: 26.1958, lon: 127.6459), "SDJ": .init(lat: 38.1397, lon: 140.9170),
        "HIJ": .init(lat: 34.4361, lon: 132.9194), "KOJ": .init(lat: 31.8034, lon: 130.7194),
        "KMJ": .init(lat: 32.8373, lon: 130.8550), "NGS": .init(lat: 32.9169, lon: 129.9136),
        "KMQ": .init(lat: 36.3946, lon: 136.4065), "FSZ": .init(lat: 34.7960, lon: 138.1894),
        "TAK": .init(lat: 34.2142, lon: 134.0156), "MYJ": .init(lat: 33.8272, lon: 132.6997),
        "OIT": .init(lat: 33.4794, lon: 131.7372), "AOJ": .init(lat: 40.7347, lon: 140.6908),
        "HKD": .init(lat: 41.7700, lon: 140.8219), "ISG": .init(lat: 24.3964, lon: 124.2450),
    ]

    /// Airports elsewhere that trips to Japan pass through.
    public static let elsewhere: [String: JourneyCoordinate] = [
        "SIN": .init(lat: 1.3644, lon: 103.9915), "DOH": .init(lat: 25.2731, lon: 51.6081),
        "BLR": .init(lat: 13.1986, lon: 77.7066), "BOM": .init(lat: 19.0896, lon: 72.8656),
        "DEL": .init(lat: 28.5562, lon: 77.1000), "MAA": .init(lat: 12.9941, lon: 80.1709),
        "HYD": .init(lat: 17.2403, lon: 78.4294), "CCU": .init(lat: 22.6547, lon: 88.4467),
        "COK": .init(lat: 10.1520, lon: 76.4019), "DXB": .init(lat: 25.2532, lon: 55.3657),
        "AUH": .init(lat: 24.4330, lon: 54.6511), "HKG": .init(lat: 22.3080, lon: 113.9185),
        "ICN": .init(lat: 37.4602, lon: 126.4407), "GMP": .init(lat: 37.5583, lon: 126.7906),
        "TPE": .init(lat: 25.0797, lon: 121.2342), "BKK": .init(lat: 13.6900, lon: 100.7501),
        "DMK": .init(lat: 13.9126, lon: 100.6068), "KUL": .init(lat: 2.7456, lon: 101.7072),
        "MNL": .init(lat: 14.5086, lon: 121.0194), "CGK": .init(lat: -6.1256, lon: 106.6559),
        "PVG": .init(lat: 31.1443, lon: 121.8083), "PEK": .init(lat: 40.0799, lon: 116.6031),
        "LHR": .init(lat: 51.4700, lon: -0.4543), "CDG": .init(lat: 49.0097, lon: 2.5479),
        "FRA": .init(lat: 50.0379, lon: 8.5622), "IST": .init(lat: 41.2753, lon: 28.7519),
    ]

    /// The airport's pin, when its code is listed.
    public static func pin(for airport: Airport) -> JourneyCoordinate? { pin(code: airport.iata) }

    public static func pin(code: String) -> JourneyCoordinate? {
        let code = code.trimmingCharacters(in: .whitespaces).uppercased()
        return japan[code] ?? elsewhere[code]
    }

    /// Whether the airport is in Japan: by its code when listed, else by the zone the flight
    /// lands in (`arrivalZone`), else by its city. Unknown counts as not in Japan, so the search
    /// is not held to Japan and the answer is checked instead.
    public static func isInJapan(_ airport: Airport, arrivalZone: String?) -> Bool {
        let code = airport.iata.trimmingCharacters(in: .whitespaces).uppercased()
        if japan[code] != nil { return true }
        if elsewhere[code] != nil { return false }
        if let arrivalZone, !arrivalZone.isEmpty { return arrivalZone == "Asia/Tokyo" }
        return TransitNames.area(in: [airport.city]) != nil
    }

    /// True when a coordinate lies in Japan (a box from Okinawa and Yonaguni to Hokkaido).
    public static func isInJapan(_ c: JourneyCoordinate) -> Bool {
        c.lat >= 24 && c.lat <= 45.8 && c.lon >= 122.9 && c.lon <= 146
    }

    /// True when `coordinate` can stand for the airport: within `terminalMeters` of its pin when
    /// listed, else of `reference` (the airport's own search answer) when known, else in Japan
    /// exactly when the airport is.
    public static func accepts(_ coordinate: JourneyCoordinate, for airport: Airport,
                               reference: JourneyCoordinate? = nil, arrivalZone: String? = nil) -> Bool {
        if let pin = pin(for: airport) ?? reference { return coordinate.distance(to: pin) <= terminalMeters }
        return isInJapan(coordinate) == isInJapan(airport, arrivalZone: arrivalZone)
    }

    /// True when a place's name says it is terminal `number` ("Narita International Airport
    /// Terminal 2", "Terminal 2·3", "T2", "第2ターミナル", "第１旅客ターミナル").
    public static func namesTerminal(_ name: String, _ number: String) -> Bool {
        // Full-width digits ("第１") as plain ones.
        let text = String(String.UnicodeScalarView(name.lowercased().unicodeScalars.map { scalar in
            (0xFF10...0xFF19).contains(scalar.value) ? Unicode.Scalar(scalar.value - 0xFF10 + 0x30)! : scalar
        }))
        let n = NSRegularExpression.escapedPattern(for: number.lowercased())
        let patterns = [
            #"terminal\s*(?:\d+\s*(?:[·・/&,]|and)\s*)*"# + n + #"(?![0-9a-z])"#,
            #"(?<![0-9a-z])t"# + n + #"(?![0-9a-z])"#,
            "第" + n + #"[^0-9]{0,3}ターミナル"#,
            #"ターミナル\s*"# + n + #"(?![0-9])"#,
        ]
        return patterns.contains { text.range(of: $0, options: .regularExpression) != nil }
    }

    /// One answer of a place search, for judging.
    public struct Candidate: Sendable, Hashable {
        public var name: String
        public var coordinate: JourneyCoordinate

        public init(name: String, coordinate: JourneyCoordinate) {
            self.name = name
            self.coordinate = coordinate
        }
    }

    /// The first answer that can stand for the airport's terminal: its name says it is that
    /// terminal and it lies at the airport (`accepts`). Nil when none does.
    public static func terminalPick(_ answers: [Candidate], for airport: Airport, reference: JourneyCoordinate?,
                                    arrivalZone: String? = nil) -> Int? {
        guard let number = airport.terminalNumber else { return nil }
        return answers.firstIndex {
            namesTerminal($0.name, number)
                && accepts($0.coordinate, for: airport, reference: reference, arrivalZone: arrivalZone)
        }
    }

    /// The first answer that can stand for the airport itself (`accepts`, with no reference).
    public static func airportPick(_ answers: [Candidate], for airport: Airport, arrivalZone: String? = nil) -> Int? {
        answers.firstIndex { accepts($0.coordinate, for: airport, arrivalZone: arrivalZone) }
    }
}

extension Airport {
    /// The key under which the airport's pin is kept and which a journey from it carries as its
    /// origin's `placeId`: `airport:NRT`, `airport:NRT:t2`, or `airport:<city>` with no code.
    /// The terminal is part of the key: its pin is not the airport's (Narita T1 and T2 are 2 km apart).
    public var placeKey: String {
        let base = "airport:" + (iata.isEmpty ? city.lowercased() : iata.uppercased())
        guard let terminal = terminalNumber else { return base }
        return base + ":t" + terminal
    }
}

extension EffectiveTrip {
    /// The zone a flight to `airport` lands in, from the trip's flight bookings.
    public func arrivalZone(of airport: Airport) -> String? {
        let key = airport.placeKey
        for id in bookings.keys.sorted() {
            if case .flight(let flight)? = bookings[id]?.details, flight.to.placeKey == key {
                return flight.scheduledArrive.zone
            }
        }
        return nil
    }

    /// Items whose stored journey starts at an airport somewhere else than the airport its key
    /// names (`AirportPins.accepts`): planned from a wrong lookup, such as Haneda Terminal 3 for
    /// a landing at Changi Terminal 3. Sorted.
    public func journeysFromWrongAirport() -> [String] {
        var airports: [String: (Airport, String)] = [:]
        for id in bookings.keys.sorted() {
            guard case .flight(let flight)? = bookings[id]?.details else { continue }
            for (airport, zone) in [(flight.to, flight.scheduledArrive.zone), (flight.from, flight.scheduledDepart.zone)]
            where airports[airport.placeKey] == nil {
                airports[airport.placeKey] = (airport, zone)
            }
        }
        return journeys.compactMap { itemId, journey -> String? in
            guard let key = journey.origin.placeId, key.hasPrefix("airport:"), let at = journey.origin.coordinate,
                  let (airport, zone) = airports[key] else { return nil }
            return AirportPins.accepts(at, for: airport, arrivalZone: zone) ? nil : itemId
        }.sorted()
    }
}
