import Foundation

// Reading a meeting point or an address the way a person would, so a place search can ask the
// right questions and tell a good answer from a bad one. Pure and approximate on purpose.
//
// "Shinjuku station - West exit (in front of Kogakuin University, Shinjuku Campus)" names a
// station (Shinjuku), an exit (West Exit) and a landmark (Kogakuin University, Shinjuku Campus).
// "1-24-2 Nishi-Shinjuku, Shinjuku-ku, Tokyo" is an address whose town is Nishi-Shinjuku: Apple's
// address search reads the hyphenated "Nishi-Shinjuku" as "Shinjuku" and answers 24-2 Shinjuku
// 1-chōme, 1.7 km east, so the address is asked again as "1-24-2 Nishishinjuku, Shinjuku, Tokyo"
// and an answer in another town is not trusted.

public enum PlaceText {
    // MARK: Station, exit, landmark

    /// Words that end a station name when read backwards from "Station" ("Meet at Shinjuku Station").
    private static let stopWords: Set<String> = [
        "at", "the", "to", "from", "of", "in", "near", "meet", "meeting", "point", "via", "and", "or", "for", "by",
        "jr", "keio", "odakyu", "tokyu", "seibu", "tobu", "keisei", "keikyu", "hankyu", "hanshin", "kintetsu",
        "nankai", "keihan", "metro", "toei", "subway", "line", "bus", "terminal", "front", "outside", "exit",
    ]

    /// The station a text names ("Shinjuku" in "Shinjuku station - West exit", "新宿" in "新宿駅西口").
    public static func stationName(in text: String) -> String? {
        let text = TransitNames.normalizeWidth(text)
        if let range = text.range(of: #"[^\s、。,()（）・]{1,8}?駅"#, options: .regularExpression) {
            let name = String(text[range].dropLast())
            if !name.isEmpty { return name }
        }
        let words = text.split(whereSeparator: { $0.isWhitespace || ",;:()[]".contains($0) }).map(String.init)
        guard let index = words.firstIndex(where: { $0.lowercased().trimmingCharacters(in: .punctuationCharacters) == "station" }),
              index > 0 else { return nil }
        var name: [String] = []
        var i = index - 1
        while i >= 0, name.count < 3 {
            let word = words[i].trimmingCharacters(in: CharacterSet(charactersIn: "-–—'\"."))
            guard let first = word.first, first.isLetter, !stopWords.contains(word.lowercased()) else { break }
            // A lower-case word is a name only right before "station" ("shinjuku station"), and alone.
            if first.isLowercase, !name.isEmpty { break }
            name.insert(word, at: 0)
            if first.isLowercase { break }
            i -= 1
        }
        let result = name.joined(separator: " ")
        return result.isEmpty ? nil : result.prefix(1).uppercased() + result.dropFirst()
    }

    private static let exitWords: [(String, String)] = [
        ("west", "West"), ("east", "East"), ("north", "North"), ("south", "South"), ("central", "Central"),
        ("new south", "New South"), ("southeast", "Southeast"), ("southwest", "Southwest"), ("northeast", "Northeast"),
        ("northwest", "Northwest"), ("yaesu", "Yaesu"), ("marunouchi", "Marunouchi"), ("hachiko", "Hachiko"),
    ]
    private static let japaneseExits: [(String, String)] = [
        ("西口", "West"), ("東口", "East"), ("北口", "North"), ("南口", "South"), ("中央口", "Central"),
        ("新南口", "New South"), ("八重洲口", "Yaesu"), ("丸の内口", "Marunouchi"), ("ハチ公口", "Hachiko"),
    ]

    /// The exit a text names, as people say it: "West Exit", "Exit A2".
    public static func exitName(in text: String) -> String? {
        let text = TransitNames.normalizeWidth(text)
        let lower = text.lowercased()
        if let range = lower.range(of: #"\bexit\s*([a-z]?\d{1,2}[a-z]?)\b"#, options: .regularExpression) {
            let code = lower[range].dropFirst(4).trimmingCharacters(in: .whitespaces).uppercased()
            return "Exit " + code
        }
        for (word, label) in exitWords.sorted(by: { $0.0.count > $1.0.count })
        where lower.range(of: "\\b" + word + "\\s+exit\\b", options: .regularExpression) != nil
            || lower.range(of: "\\bexit\\s*\\(?" + word + "\\b", options: .regularExpression) != nil {
            return label + " Exit"
        }
        for (word, label) in japaneseExits where text.contains(word) { return label + " Exit" }
        return nil
    }

    private static let landmarkMarkers = [
        "in front of", "opposite", "across from", "next to", "beside", "outside", "by the", "near",
    ]

    /// The landmark a meeting point is told by: "Kogakuin University, Shinjuku Campus" in
    /// "West exit (in front of Kogakuin University, Shinjuku Campus)".
    public static func landmark(in text: String) -> String? {
        let lower = text.lowercased()
        for marker in landmarkMarkers {
            guard let range = lower.range(of: "\\b" + marker + "\\b", options: .regularExpression) else { continue }
            let start = text.index(text.startIndex, offsetBy: lower.distance(from: lower.startIndex, to: range.upperBound))
            var rest = String(text[start...])
            // Up to the closing bracket, the end of the sentence, or an address that follows.
            if let end = rest.firstIndex(where: { ")）;。\n".contains($0) }) { rest = String(rest[..<end]) }
            if let end = rest.range(of: #"\.\s"#, options: .regularExpression) { rest = String(rest[..<end.lowerBound]) }
            if let digit = rest.firstIndex(where: \.isNumber) {
                // "…, 1-24-2 Nishi-Shinjuku": stop before the address.
                let head = rest[..<digit]
                if let comma = head.lastIndex(of: ",") { rest = String(rest[..<comma]) }
            }
            let landmark = rest.trimmingCharacters(in: CharacterSet.whitespaces.union(CharacterSet(charactersIn: ",.-–")))
            if landmark.count >= 3 { return landmark }
        }
        return nil
    }

    // MARK: Addresses

    /// Prefixes Japanese town names take, written with a hyphen in English ("Nishi-Shinjuku").
    private static let townPrefixes = [
        "nishi", "higashi", "kita", "minami", "naka", "shin", "kami", "shimo", "moto", "oku", "uchi", "soto",
        "hon",
    ]

    /// An address written the way Apple's search reads Japanese addresses: hyphenated towns
    /// joined ("Nishi-Shinjuku" to "Nishishinjuku"), "-ku", "-shi", "-ken", "-to", "-fu" dropped
    /// from wards and cities ("Shinjuku-ku" to "Shinjuku"), remarks in brackets removed. Nil when
    /// nothing changes.
    public static func searchableAddress(_ address: String) -> String? {
        var text = TransitNames.normalizeWidth(address)
        text = text.replacingOccurrences(of: #"\s*[\(（][^\)）]*[\)）]"#, with: "", options: .regularExpression)
        // "Shinjuku-ku", "Kyoto-shi", "Tokyo-to", "Osaka-fu", "Chiba-ken" → the name alone.
        text = text.replacingOccurrences(
            of: #"\b([A-Za-zōūŌŪ]+)-(ku|shi|to|fu|ken|gun)\b"#, with: "$1", options: [.regularExpression, .caseInsensitive])
        // "Nishi-Shinjuku" → "Nishishinjuku".
        let pattern = #"\b("# + townPrefixes.joined(separator: "|") + #")-([A-Za-zōūŌŪ]+)"#
        if let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) {
            var result = ""
            var last = text.startIndex
            for match in regex.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
                guard let whole = Range(match.range, in: text), let a = Range(match.range(at: 1), in: text),
                      let b = Range(match.range(at: 2), in: text) else { continue }
                result += text[last..<whole.lowerBound]
                result += text[a] + text[b].lowercased()
                last = whole.upperBound
            }
            result += text[last...]
            text = result
        }
        text = text.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .replacingOccurrences(of: #"\s+,"#, with: ",", options: .regularExpression)
            .trimmingCharacters(in: CharacterSet.whitespaces.union(CharacterSet(charactersIn: ",")))
        return text == address.trimmingCharacters(in: .whitespacesAndNewlines) || text.isEmpty ? nil : text
    }

    /// Letters only, folded: "Nishi-Shinjuku" and "Nishishinjuku" compare as `nishishinjuku`.
    static func letterKey(_ text: String) -> String {
        let folded = TransitNames.normalizeWidth(text).folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil)
        return String(folded.unicodeScalars.filter { CharacterSet.letters.contains($0) }.map(Character.init))
    }

    private static func isLatin(_ text: String) -> Bool {
        !text.unicodeScalars.contains { $0.value > 0x2E80 }
    }

    /// The town of an address: the words beside its block number ("Nishi-Shinjuku" in
    /// "1-24-2 Nishi-Shinjuku, Shinjuku-ku, Tokyo"; "西新宿" in "西新宿1-24-2"). Nil when the
    /// address has no block number.
    public static func town(of address: String) -> String? {
        let text = TransitNames.normalizeWidth(address)
            .replacingOccurrences(of: #"〒?\s*\d{3}-\d{4}"#, with: "", options: .regularExpression)
        for part in text.split(whereSeparator: { ",、".contains($0) }) where part.contains(where: \.isNumber) {
            var words = String(part)
                .replacingOccurrences(of: #"(?i)\bch[oō]me\b|丁目|番地?|号"#, with: " ", options: .regularExpression)
                .replacingOccurrences(of: #"[0-9\-–]+"#, with: " ", options: .regularExpression)
                .trimmingCharacters(in: .whitespaces)
            // A Japanese address in one piece: "東京都新宿区西新宿" → the part after the ward or city.
            if let end = words.range(of: #"^.*[区市町村]"#, options: .regularExpression), end.upperBound < words.endIndex {
                words = String(words[end.upperBound...])
            }
            if letterKey(words).count >= 3 { return words }
        }
        return nil
    }

    /// False when an address search answered in another town than the one asked for (asked
    /// "Nishi-Shinjuku", got "Shinjuku 1-chōme"). True when it cannot tell: no town in the
    /// question, or the two are in different scripts.
    public static func townAgrees(query: String, matched: String?) -> Bool {
        guard let town = town(of: query), let matched, !matched.isEmpty else { return true }
        guard isLatin(town) == isLatin(matched) else { return true }
        let key = letterKey(town)
        guard key.count >= 3 else { return true }
        return letterKey(matched).contains(key)
    }

    // MARK: Questions to ask

    /// What to search for, best first, for a place known by `name` (a meeting point, a venue)
    /// and maybe an `address`, on a day in `city`.
    public static func queries(name: String, address: String?, city: String?) -> [PlaceQuery] {
        var result: [PlaceQuery] = []
        func add(_ text: String?, _ kind: PlaceQuery.Kind) {
            guard let text = text?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty,
                  !result.contains(where: { $0.text.caseInsensitiveCompare(text) == .orderedSame }) else { return }
            result.append(PlaceQuery(text: text, kind: kind))
        }
        let cityName = city.flatMap(searchCity)
        let given = address?.trimmingCharacters(in: .whitespacesAndNewlines).nonBlank
        let embedded = embeddedAddress(in: name)
        // The address written in the meeting point first: the address field may be the
        // activity's own (the park the bus goes to).
        for address in [embedded, given].compactMap({ $0 }) {
            add(searchableAddress(address), .address)
            add(address, .address)
        }
        let address = given ?? embedded
        let all = [name, address ?? ""].joined(separator: " ")
        let station = stationName(in: all)
        if let station {
            if let exit = exitName(in: all) {
                add("\(station) Station \(exit)", .stationExit)
                add("\(exit) of \(station) Station", .stationExit)
            }
        }
        if let landmark = landmark(in: all) {
            add([landmark, cityName].compactMap { $0 }.joined(separator: " "), .landmark)
        }
        add([name, cityName].compactMap { $0 }.joined(separator: " "), .name)
        if let station { add("\(station) Station", .station) }
        return result
    }

    /// An address written inside a meeting point's text ("…), 1-24-2 Nishi-Shinjuku, Shinjuku-ku,
    /// Tokyo. Meet at 06:45"): from the block number to the end of the sentence.
    public static func embeddedAddress(in text: String) -> String? {
        guard let range = text.range(of: #"\b\d{1,2}-\d{1,3}(-\d{1,3})?,?\s+[A-Za-z][^()\n]*"#, options: .regularExpression)
        else { return nil }
        var address = String(text[range])
        if let end = address.range(of: #"\.(\s|$)"#, options: .regularExpression) { address = String(address[..<end.lowerBound]) }
        address = address.trimmingCharacters(in: CharacterSet.whitespaces.union(CharacterSet(charactersIn: ",.")))
        return address.count >= 8 ? address : nil
    }

    /// The city of a day as a search word: "Tokyo / Fuji-Q Highland" → "Tokyo".
    static func searchCity(_ city: String) -> String? {
        let first = city.split(whereSeparator: { "/,(".contains($0) }).first.map { $0.trimmingCharacters(in: .whitespaces) }
        return first?.isEmpty == false ? first : nil
    }
}

/// One question for a place search.
public struct PlaceQuery: Sendable, Hashable {
    public enum Kind: String, Sendable, Hashable {
        /// An address, searched as an address.
        case address
        /// "Shinjuku Station West Exit": a point of interest.
        case stationExit
        /// "Kogakuin University, Shinjuku Campus Tokyo": a point of interest near the station.
        case landmark
        /// The place's own name with the city.
        case name
        /// The station itself, when nothing better is found.
        case station
    }

    public var text: String
    public var kind: Kind

    public init(text: String, kind: Kind) {
        self.text = text
        self.kind = kind
    }
}

// MARK: - Choosing among answers

/// Picks the answer to trust among a place search's answers, by the rules a person would use:
/// an address answer in another town is wrong; when the text names a station, an answer far from
/// that station is wrong; an answer far from the day's city is wrong. The first answer (in the
/// order of the questions) that passes wins; the station itself is the last resort.
public enum PlacePick {
    public struct Candidate: Sendable, Hashable {
        public var query: PlaceQuery
        public var name: String
        public var formattedAddress: String?
        public var coordinate: JourneyCoordinate

        public init(query: PlaceQuery, name: String, formattedAddress: String?, coordinate: JourneyCoordinate) {
            self.query = query
            self.name = name
            self.formattedAddress = formattedAddress
            self.coordinate = coordinate
        }
    }

    /// Why a candidate was not taken, for tests and logs. Nil when it is fine.
    public static func rejection(
        _ candidate: Candidate, station: NamedStation?, expectedAreas: [String]
    ) -> String? {
        if candidate.query.kind == .address,
           !PlaceText.townAgrees(query: candidate.query.text, matched: candidate.formattedAddress ?? candidate.name) {
            return "another town"
        }
        if let station, candidate.query.kind != .station,
           candidate.coordinate.distance(to: station.coordinate) > RouteCheck.stationLimit(for: station.name) {
            return "far from the station"
        }
        if let area = TransitNames.area(in: expectedAreas) {
            let limit = area.radiusMeters + (area.isWard ? 0 : RouteCheck.placeToleranceMeters)
            let meters = candidate.coordinate.distance(to: area.center)
            if meters > limit, meters > RouteCheck.placeToleranceMeters { return "far from the area" }
        }
        // A campus or branch other than the one asked for.
        if candidate.query.kind != .address,
           RouteCheck.otherBranch(query: candidate.query.text, matched: candidate.name) != nil {
            return "another branch"
        }
        return nil
    }

    /// Words that make a search answer a shop or a hotel named after the exit, not the exit.
    static let businessWords = ["store", "shop", "club", "hotel", "branch", "office", "cafe", "bar", "店", "ビル"]

    /// How well an answer's name fits a question for a station exit: it names the station and
    /// the exit, and is not a business named after them ("BOOKOFF Shinjuku Station West Exit
    /// Store"). Higher is better; a search's answers are taken best first, keeping their order on ties.
    public static func exitScore(name: String, station: String, exit: String) -> Int {
        let key = PlaceText.letterKey(name)
        let exitWord = PlaceText.letterKey(exit.replacingOccurrences(of: "Exit", with: ""))
        var score = 0
        if key.contains(TransitNames.stationKey(station)) { score += 1 }
        if !exitWord.isEmpty, key.contains(exitWord + "exit") || key.contains("exit" + exitWord) { score += 1 }
        if businessWords.contains(where: { name.lowercased().contains($0) }) { score -= 2 }
        return score
    }

    /// The first candidate that passes, in the order given.
    public static func choose(_ candidates: [Candidate], station: NamedStation?, expectedAreas: [String]) -> Candidate? {
        candidates.first { rejection($0, station: station, expectedAreas: expectedAreas) == nil }
    }
}

/// A station a place's text names, where it is.
public struct NamedStation: Codable, Sendable, Hashable {
    public var name: String
    public var coordinate: JourneyCoordinate

    public init(name: String, coordinate: JourneyCoordinate) {
        self.name = name
        self.coordinate = coordinate
    }
}

// MARK: - Owner pins

extension Edits {
    /// Sets the owner's pin for a place ("Move pin", "This pin is right"), or removes it (nil),
    /// which lets looked-up coordinates show again.
    public mutating func setPlacePin(_ pin: PlacePin?, forPlace placeId: String, base: Pack) throws(EditError) {
        guard base.places.contains(where: { $0.id == placeId }) else { throw .placeNotFound(placeId) }
        placePins[placeId] = pin
    }
}

extension EffectiveTrip {
    /// Items whose journey starts or ends at the place: the journeys to plan again when its pin moves.
    public func journeyItemIds(touching placeId: String) -> [String] {
        journeys.filter { $0.value.origin.placeId == placeId || $0.value.destination.placeId == placeId }
            .map(\.key).sorted()
    }
}

// MARK: - Stored legs

extension Journey {
    /// The journey with headsigns written the current way: legs planned before the tidy-up
    /// ("(Local) Motoyawata") read "Motoyawata [Local]". The owner's own words are left alone.
    public var withTidyDirections: Journey {
        var copy = self
        copy.legs = legs.map(\.withTidyDirection)
        copy.otherRoutes = otherRoutes.map { $0.map(\.withTidyDirection) }
        return copy
    }
}

extension JourneyLeg {
    public var withTidyDirection: JourneyLeg {
        guard source != .owner, let direction, direction.hasPrefix("(") || direction.hasPrefix("（") else { return self }
        var copy = self
        copy.direction = TransitousPlan.tidyHeadsign(TransitNames.normalizeWidth(direction)) ?? direction
        return copy
    }
}
