import Foundation

// The stations of a booked ride, found on the map. A Klook e-voucher or a JR ticket names its
// stations the way a ticket does ("Shinjuku", "新宿", "Kawaguchiko Station", "JR Tokyo Sta."); the
// app searches Apple's map for them and this file decides which answer is the station: its name
// has to be the station's name, a big station has to be near where it really is (`pins`, the
// way `AirportPins` keeps an airport from being matched at another one), and among stations of
// the same name the one nearest the trip's places for that day wins. A city centre is never used
// in place of a station: when nothing passes, the station stays unpinned (the person picks it on
// the Confirm screen) unless the pin table knows it.

public enum TrainStations {
    // MARK: Names

    /// Station names as tickets print them in Japanese, with the English name the map search knows.
    /// The stations a first trip meets: Tokyo, Kansai, Fuji Five Lakes, Hakone, and the
    /// Shinkansen stops between them.
    public static let japaneseNames: [(japanese: String, english: String)] = [
        ("東京", "Tokyo"), ("新宿", "Shinjuku"), ("渋谷", "Shibuya"), ("品川", "Shinagawa"), ("池袋", "Ikebukuro"),
        ("上野", "Ueno"), ("秋葉原", "Akihabara"), ("浜松町", "Hamamatsucho"), ("新横浜", "Shin-Yokohama"),
        ("横浜", "Yokohama"), ("大月", "Otsuki"), ("河口湖", "Kawaguchiko"), ("富士山", "Fujisan"),
        ("富士急ハイランド", "Fuji-Q Highland"), ("小田原", "Odawara"), ("箱根湯本", "Hakone-Yumoto"), ("三島", "Mishima"),
        ("静岡", "Shizuoka"), ("名古屋", "Nagoya"), ("京都", "Kyoto"), ("新大阪", "Shin-Osaka"), ("大阪", "Osaka"),
        ("梅田", "Umeda"), ("難波", "Namba"), ("なんば", "Namba"), ("天王寺", "Tennoji"), ("奈良", "Nara"),
        ("新神戸", "Shin-Kobe"), ("三ノ宮", "Sannomiya"), ("三宮", "Sannomiya"), ("姫路", "Himeji"), ("岡山", "Okayama"),
        ("広島", "Hiroshima"), ("博多", "Hakata"), ("金沢", "Kanazawa"), ("長野", "Nagano"), ("仙台", "Sendai"),
        ("日光", "Nikko"), ("東武日光", "Tobu-Nikko"), ("鎌倉", "Kamakura"), ("成田空港", "Narita Airport"),
        ("空港第2ビル", "Airport Terminal 2"), ("羽田空港", "Haneda Airport"), ("舞浜", "Maihama"), ("高山", "Takayama"),
    ]

    /// Operator words printed before a station's name ("JR Shinjuku", "Fujikyu Kawaguchiko").
    static let operatorPrefixes = ["jr", "fujikyu", "fujikyuko", "odakyu", "keio", "keisei", "tobu", "seibu", "kintetsu",
                                   "hankyu", "hanshin", "keihan", "nankai", "meitetsu", "tokyu"]

    /// The name to search the map for: brackets, "Station", "Sta.", "駅" and an operator in front
    /// dropped, and a Japanese name the table knows given in English. "JR Shinjuku Station (新宿駅)"
    /// gives "Shinjuku"; "河口湖駅" gives "Kawaguchiko"; a name the table does not know is kept as
    /// written ("大月駅" gives "Otsuki", "下吉田駅" gives "下吉田").
    public static func searchName(_ text: String) -> String {
        var name = TransitNames.normalizeWidth(text).trimmingCharacters(in: .whitespacesAndNewlines)
        // "(新宿駅)" after an English name is the same station; a name only in brackets is kept.
        let unbracketed = name.replacingOccurrences(of: #"[\(\[（【][^\)\]）】]*[\)\]）】]"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespaces)
        if !unbracketed.isEmpty { name = unbracketed }
        name = name.replacingOccurrences(of: #"[\(\)\[\]（）【】]"#, with: " ", options: .regularExpression)
        name = name.replacingOccurrences(of: #"(?i)\b(station|sta\.?|stn\.?)(?=\s|$)"#, with: " ", options: .regularExpression)
        name = name.replacingOccurrences(of: "駅", with: " ")
        var words = name.split(whereSeparator: \.isWhitespace).map(String.init)
        while words.count > 1, operatorPrefixes.contains(words[0].lowercased().trimmingCharacters(in: .punctuationCharacters)) {
            words.removeFirst()
        }
        // "新宿 Shinjuku": the Latin spelling is what the map search reads best.
        let latin = words.filter { $0.unicodeScalars.allSatisfy { $0.value < 0x2E80 } }
        if !latin.isEmpty, latin.count < words.count { words = latin }
        name = words.joined(separator: " ").trimmingCharacters(in: CharacterSet(charactersIn: " -–,.:"))
        if let english = japaneseNames.first(where: { $0.japanese == name })?.english { return english }
        return name
    }

    /// A station name reduced for comparing: the search name's `TransitNames.stationKey`, so
    /// "Shinjuku Station", "新宿駅" and "JR Shinjuku" all read `shinjuku`, and "Shin-Osaka" and
    /// "Shinosaka" agree.
    public static func key(_ text: String) -> String {
        TransitNames.stationKey(searchName(text))
    }

    // MARK: Known stations

    /// Where a big or often-booked station is, for checking an answer from the map (an answer
    /// more than `pinToleranceMeters` away is another place of the same name) and, when the map
    /// finds nothing usable, as the station's pin. Coordinates are the station building.
    public struct Pin: Sendable, Hashable {
        /// Station keys (`key(_:)`) this pin answers to.
        public var keys: [String]
        /// The name to show.
        public var name: String
        public var coordinate: JourneyCoordinate
    }

    private static func pin(_ keys: String, _ name: String, _ lat: Double, _ lon: Double) -> Pin {
        Pin(keys: keys.split(separator: "|").map(String.init), name: name, coordinate: JourneyCoordinate(lat: lat, lon: lon))
    }

    public static let pins: [Pin] = [
        pin("tokyo", "Tokyo Station", 35.6812, 139.7671),
        pin("shinjuku", "Shinjuku Station", 35.6896, 139.7006),
        pin("shibuya", "Shibuya Station", 35.6580, 139.7016),
        pin("shinagawa", "Shinagawa Station", 35.6285, 139.7387),
        pin("ikebukuro", "Ikebukuro Station", 35.7295, 139.7109),
        pin("ueno", "Ueno Station", 35.7138, 139.7773),
        pin("shinyokohama", "Shin-Yokohama Station", 35.5075, 139.6175),
        pin("yokohama", "Yokohama Station", 35.4658, 139.6223),
        pin("otsuki", "Otsuki Station", 35.6105, 138.9399),
        pin("kawaguchiko|fujikyukawaguchiko", "Kawaguchiko Station", 35.4983, 138.7688),
        pin("fujisan|mtfuji", "Fujisan Station", 35.4846, 138.7955),
        pin("fujiqhighland", "Fuji-Q Highland Station", 35.4877, 138.7803),
        pin("odawara", "Odawara Station", 35.2564, 139.1551),
        pin("hakoneyumoto", "Hakone-Yumoto Station", 35.2326, 139.1050),
        pin("mishima", "Mishima Station", 35.1263, 138.9110),
        pin("nagoya", "Nagoya Station", 35.1709, 136.8815),
        pin("kyoto", "Kyoto Station", 34.9858, 135.7588),
        pin("shinosaka", "Shin-Osaka Station", 34.7334, 135.5001),
        pin("osaka", "Osaka Station", 34.7025, 135.4959),
        pin("shinkobe", "Shin-Kobe Station", 34.7068, 135.1955),
        pin("hiroshima", "Hiroshima Station", 34.3976, 132.4752),
        pin("hakata", "Hakata Station", 33.5897, 130.4207),
        pin("kanazawa", "Kanazawa Station", 36.5781, 136.6480),
        pin("nagano", "Nagano Station", 36.6431, 138.1889),
        pin("sendai", "Sendai Station", 38.2601, 140.8822),
    ]

    /// An answer this far from a station's listed pin is another place of the same name.
    public static let pinToleranceMeters = 3000.0

    /// The listed pin for a station name, if there is one.
    public static func pin(for name: String) -> Pin? {
        let wanted = key(name)
        guard !wanted.isEmpty else { return nil }
        return pins.first { $0.keys.contains(wanted) }
    }

    // MARK: Choosing an answer

    /// True when a map answer can be the station called `name`: the same station key, and near
    /// the listed pin when the station has one. Lines and exits of a station ("Shinjuku Station
    /// South Exit") do not count; neither does another station that starts with the same word
    /// ("Shinjuku-sanchome").
    public static func accepts(_ stop: JourneyStop, for name: String) -> Bool {
        let wanted = key(name)
        guard !wanted.isEmpty, key(stop.name) == wanted else { return false }
        if let pin = pin(for: name) {
            guard let at = stop.coordinate else { return false }
            return at.distance(to: pin.coordinate) <= pinToleranceMeters
        }
        return stop.coordinate != nil
    }

    /// The station called `name` among the map's answers: one that `accepts`, nearest the
    /// `near` coordinates (the places of the trip around the ride, the day's city); with no such
    /// coordinates, the first in the map's order. When no answer passes, the listed pin of a
    /// known station, else nil (the station is left for the person to pick, never guessed).
    public static func pick(_ candidates: [JourneyStop], for name: String, near: [JourneyCoordinate] = []) -> JourneyStop? {
        let accepted = candidates.enumerated().filter { accepts($0.element, for: name) }
        func distance(_ stop: JourneyStop) -> Double {
            guard let at = stop.coordinate, !near.isEmpty else { return 0 }
            return near.map { at.distance(to: $0) }.min() ?? 0
        }
        if let best = accepted.min(by: { a, b in
            let da = distance(a.element), db = distance(b.element)
            return da != db ? da < db : a.offset < b.offset
        }) {
            var stop = best.element
            stop.isStation = true
            return stop
        }
        guard let pin = pin(for: name) else { return nil }
        return JourneyStop(name: pin.name, lat: pin.coordinate.lat, lon: pin.coordinate.lon, isStation: true)
    }
}

// MARK: - The stations of a trip's rides

extension EffectiveTrip {
    /// The places that are the boarding or arrival station of a booked ride.
    public var rideStationPlaceIds: Set<String> {
        var ids: Set<String> = []
        for booking in bookings.values {
            guard case .transport(let ride) = booking.details, ride.mode != .walk else { continue }
            if let from = ride.fromPlaceId { ids.insert(from) }
            if let to = ride.toPlaceId { ids.insert(to) }
        }
        return ids
    }

    /// What a ride's station is looked up by: its place, the station's name as the booking gave
    /// it, and the coordinates of the trip around it (the place before the ride for the boarding
    /// station, the place after it for the arrival station, and the day's city), nearest first.
    public struct RideStationNeed: Sendable, Hashable {
        public var placeId: String
        public var name: String
        public var near: [JourneyCoordinate]
        public var bookingId: String
        public var isDeparture: Bool
    }

    /// Every ride station of the trip, in day order, each once.
    public func rideStationNeeds() -> [RideStationNeed] {
        var result: [RideStationNeed] = []
        guard !rideStationPlaceIds.isEmpty else { return result }
        for day in days {
            // Only days with a booked ride are laid out.
            guard day.itemIds.contains(where: { id in
                items[id].flatMap { booking(for: $0) }.map { $0.type == .transport } ?? false
            }) else { continue }
            let plan = schedule(day, in: self)
            let cityCentre = TransitNames.area(in: [day.city])?.center
            for (index, entry) in plan.entries.enumerated() {
                guard let booking = booking(for: entry.item), case .transport(let ride) = booking.details,
                      ride.mode != .walk, entry.anchor != .transportArrival else { continue }
                // The places around the ride, for telling stations of the same name apart.
                let before: JourneyCoordinate? = {
                    if case .place(let id)? = entry.origin { return places[id]?.coordinate }
                    return nil
                }()
                let after: JourneyCoordinate? = plan.entries[(index + 1)...].lazy
                    .compactMap { self.destinationPlace(of: $0.item)?.coordinate }.first
                for (id, isDeparture) in [(ride.fromPlaceId, true), (ride.toPlaceId, false)] {
                    guard let id, let place = places[id], !result.contains(where: { $0.placeId == id }) else { continue }
                    let near = (isDeparture ? [before, cityCentre] : [after, cityCentre]).compactMap { $0 }
                    result.append(RideStationNeed(placeId: id, name: place.name, near: near, bookingId: booking.id,
                                                  isDeparture: isDeparture))
                }
            }
        }
        return result
    }
}

extension Place {
    /// The place's coordinates, when it has them.
    public var coordinate: JourneyCoordinate? {
        guard let lat, let lon else { return nil }
        return JourneyCoordinate(lat: lat, lon: lon)
    }
}
