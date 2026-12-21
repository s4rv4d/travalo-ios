import Foundation

// Small tables used when reading router data for Japan: operator names in English, the big
// stations where a change is hard to judge, and the centres of the cities and wards a place is
// expected to be in. Approximate on purpose: they only have to tell "right area" from "30 km away".

public enum TransitNames {
    // MARK: Operators

    /// Japanese operator names (as a router's feed may write them) to the English name people use.
    /// Tokyo, Kansai (Osaka, Kobe, Nara), Kyoto, and a few others met on a first trip.
    public static let operators: [(japanese: String, english: String)] = [
        // JR
        ("東日本旅客鉄道", "JR East"), ("JR東日本", "JR East"), ("東海旅客鉄道", "JR Central"), ("JR東海", "JR Central"),
        ("西日本旅客鉄道", "JR West"), ("JR西日本", "JR West"), ("北海道旅客鉄道", "JR Hokkaido"),
        ("九州旅客鉄道", "JR Kyushu"), ("四国旅客鉄道", "JR Shikoku"),
        // Tokyo
        ("東京地下鉄", "Tokyo Metro"), ("東京メトロ", "Tokyo Metro"), ("東京都交通局", "Toei"), ("都営地下鉄", "Toei"),
        ("京王電鉄", "Keio"), ("小田急電鉄", "Odakyu"), ("東急電鉄", "Tokyu"), ("東京急行電鉄", "Tokyu"),
        ("西武鉄道", "Seibu"), ("東武鉄道", "Tobu"), ("京成電鉄", "Keisei"), ("京浜急行電鉄", "Keikyu"),
        ("相模鉄道", "Sotetsu"), ("東京モノレール", "Tokyo Monorail"), ("ゆりかもめ", "Yurikamome"),
        ("東京臨海高速鉄道", "Rinkai Line"), ("首都圏新都市鉄道", "Tsukuba Express"),
        ("北総鉄道", "Hokuso Railway"), ("横浜市交通局", "Yokohama Municipal Subway"),
        ("横浜高速鉄道", "Minatomirai Line"), ("江ノ島電鉄", "Enoden"), ("箱根登山鉄道", "Hakone Tozan"),
        ("富士急行", "Fujikyu"), ("舞浜リゾートライン", "Disney Resort Line"),
        // Kansai and Kyoto
        ("阪急電鉄", "Hankyu"), ("阪神電気鉄道", "Hanshin"), ("近畿日本鉄道", "Kintetsu"),
        ("南海電気鉄道", "Nankai"), ("京阪電気鉄道", "Keihan"), ("京阪電鉄", "Keihan"),
        ("大阪市高速電気軌道", "Osaka Metro"), ("大阪メトロ", "Osaka Metro"), ("大阪市交通局", "Osaka Metro"),
        ("京都市交通局", "Kyoto Municipal Subway"), ("京都市営地下鉄", "Kyoto Municipal Subway"),
        ("京都市バス", "Kyoto City Bus"), ("京都バス", "Kyoto Bus"), ("京阪バス", "Keihan Bus"),
        ("京福電気鉄道", "Keifuku (Randen)"), ("叡山電鉄", "Eizan Electric Railway"),
        ("嵯峨野観光鉄道", "Sagano Scenic Railway"), ("嵐山電車", "Keifuku (Randen)"),
        ("神戸市交通局", "Kobe Municipal Subway"), ("神戸電鉄", "Kobe Electric Railway"),
        ("山陽電気鉄道", "Sanyo Electric Railway"), ("阪堺電気軌道", "Hankai Tramway"),
        ("奈良交通", "Nara Kotsu Bus"), ("泉北高速鉄道", "Semboku Rapid Railway"),
        ("近鉄バス", "Kintetsu Bus"), ("阪急バス", "Hankyu Bus"), ("大阪シティバス", "Osaka City Bus"),
        ("名古屋鉄道", "Meitetsu"), ("名古屋市交通局", "Nagoya Municipal Subway"),
    ]

    /// The English name of an operator written in Japanese; the name unchanged when it is not in
    /// the table (or is already in English). Matches the whole name first, then a part of it.
    public static func englishOperator(_ name: String) -> String {
        let key = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard key.unicodeScalars.contains(where: { $0.value > 0x2E80 }) else { return name }
        if let exact = operators.first(where: { $0.japanese == key }) { return exact.english }
        if let part = operators.first(where: { key.contains($0.japanese) }) { return part.english }
        return name
    }

    // MARK: Width

    /// Full-width digits, letters and punctuation (`宿４１`, `ＪＲ`) to ordinary ones (`宿41`, `JR`);
    /// the ideographic space becomes a space. Kana and kanji are left alone.
    public static func normalizeWidth(_ text: String) -> String {
        var scalars = String.UnicodeScalarView()
        for scalar in text.unicodeScalars {
            switch scalar.value {
            case 0xFF01...0xFF5E: scalars.append(Unicode.Scalar(scalar.value - 0xFEE0) ?? scalar)
            case 0x3000: scalars.append(" ")
            default: scalars.append(scalar)
            }
        }
        return String(scalars)
    }

    // MARK: Station names

    /// A name reduced for comparing spellings: width normalised, accents and case folded, text in
    /// brackets, "station" and punctuation dropped. "TŌKYŌ", "Tokyo Station" and "東京駅" (not
    /// translated) compare as `tokyo`, `tokyo`, `東京`.
    public static func stationKey(_ name: String) -> String {
        var text = normalizeWidth(name)
        text = text.replacingOccurrences(of: #"[\(\[（【][^\)\]）】]*[\)\]）】]"#, with: " ", options: .regularExpression)
        text = text.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil)
        text = text.replacingOccurrences(of: "station", with: "").replacingOccurrences(of: "駅", with: "")
        return String(text.unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }.map(Character.init))
    }

    /// Stations big enough that a quick change between two spellings of the name is a worry:
    /// many exits and levels, often far apart.
    static let bigStations: [String] = [
        "tokyo", "shinjuku", "shibuya", "ikebukuro", "ueno", "shinagawa", "yokohama", "osaka", "umeda", "namba",
        "tennoji", "kyoto", "nagoya", "sannomiya", "hakata", "sapporo", "akihabara", "otemachi", "nippori", "kanda",
        "shinosaka", "shinyokohama", "shinkobe", "nishinippori", "iidabashi",
    ]

    public static func isBigStation(_ name: String) -> Bool {
        let key = stationKey(name)
        return bigStations.contains { key == $0 || key.hasPrefix($0) }
    }

    // MARK: Areas

    public struct Area: Sendable {
        public var names: [String]
        public var center: JourneyCoordinate
        /// How far from the centre a place can be and still count as "in" the area.
        public var radiusMeters: Double
        public var isWard: Bool
    }

    private static func ward(_ names: String, _ lat: Double, _ lon: Double, _ radius: Double = 2000) -> Area {
        Area(names: names.split(separator: "|").map(String.init), center: JourneyCoordinate(lat: lat, lon: lon),
             radiusMeters: radius, isWard: true)
    }

    private static func city(_ names: String, _ lat: Double, _ lon: Double, _ radius: Double) -> Area {
        Area(names: names.split(separator: "|").map(String.init), center: JourneyCoordinate(lat: lat, lon: lon),
             radiusMeters: radius, isWard: false)
    }

    /// Wards and districts first (they are more exact), then cities. Names a ward shares with a
    /// ward of another city ("Kita", "Chuo", "Minami") are left out.
    public static let areas: [Area] = [
        ward("chiyoda", 35.694, 139.754), ward("minato", 35.658, 139.752), ward("shinjuku", 35.694, 139.703),
        ward("bunkyo", 35.708, 139.752), ward("taito|asakusa", 35.713, 139.791), ward("sumida", 35.711, 139.801),
        ward("koto", 35.673, 139.817, 3000), ward("shinagawa", 35.609, 139.730), ward("meguro", 35.641, 139.698),
        ward("ota", 35.561, 139.716, 3500), ward("setagaya", 35.646, 139.653, 3500), ward("shibuya", 35.664, 139.698),
        ward("nakano", 35.707, 139.664), ward("suginami", 35.699, 139.636), ward("toshima|ikebukuro", 35.732, 139.716),
        ward("arakawa", 35.736, 139.783), ward("itabashi", 35.751, 139.709), ward("nerima", 35.736, 139.652, 3000),
        ward("adachi", 35.775, 139.805, 3000), ward("katsushika", 35.743, 139.847), ward("edogawa", 35.707, 139.868, 3500),
        ward("ginza|akihabara|marunouchi", 35.680, 139.766), ward("roppongi|akasaka|azabu", 35.664, 139.731),
        ward("harajuku|omotesando", 35.668, 139.705), ward("ueno", 35.713, 139.777),
        ward("shimogyo", 34.987, 135.759), ward("kamigyo", 35.030, 135.755), ward("nakagyo", 35.012, 135.748),
        ward("higashiyama|gion|kiyomizu", 35.003, 135.778), ward("sakyo|demachiyanagi", 35.043, 135.788, 3000),
        ward("ukyo|arashiyama|saga", 35.015, 135.690, 4000), ward("fushimi", 34.930, 135.760, 4000),
        ward("yamashina", 34.995, 135.815, 3000), ward("naniwa|namba|dotonbori|shinsekai", 34.665, 135.500),
        ward("tennoji|abeno", 34.646, 135.514), ward("yodogawa|shin-osaka|shinosaka", 34.733, 135.500),
        ward("umeda", 34.703, 135.497), ward("sannomiya|chuo-ku kobe", 34.695, 135.195),
        city("tokyo", 35.676, 139.650, 14_000), city("yokohama", 35.444, 139.638, 9000),
        city("kawasaki", 35.531, 139.703, 6000), city("kamakura", 35.319, 139.547, 5000),
        city("hakone", 35.233, 139.107, 9000), city("nikko", 36.750, 139.599, 10_000),
        city("kawaguchiko|fujiyoshida|fuji", 35.500, 138.760, 12_000),
        city("kyoto", 35.012, 135.768, 7000), city("osaka", 34.694, 135.502, 8000), city("kobe", 34.690, 135.196, 8000),
        city("nara", 34.685, 135.805, 5000), city("uji", 34.884, 135.800, 4000), city("himeji", 34.815, 134.686, 5000),
        city("nagoya", 35.181, 136.906, 9000), city("kanazawa", 36.561, 136.657, 6000),
        city("hiroshima", 34.385, 132.455, 8000), city("fukuoka", 33.590, 130.402, 8000),
        city("sapporo", 43.062, 141.354, 9000), city("sendai", 38.268, 140.872, 8000),
        city("narita", 35.776, 140.318, 8000), city("takayama", 36.146, 137.252, 5000),
    ]

    /// The first area named in any of `texts` (searched in order), looking at wards before cities.
    public static func area(in texts: [String]) -> Area? {
        for text in texts {
            let lower = text.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil)
            let words = Set(lower.split(whereSeparator: { !$0.isLetter && $0 != "-" }).map(String.init))
            if let found = areas.first(where: { $0.names.contains { words.contains($0) || ($0.contains(" ") && lower.contains($0)) } }) {
                return found
            }
        }
        return nil
    }
}
