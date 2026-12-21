import Foundation

/// The situation a word is used in.
public enum WordCategory: String, CaseIterable, Sendable, Identifiable {
    case basics, getting, signs, food, shopping, stays, help, numbers

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .basics: return "Basics and politeness"
        case .getting: return "Getting around"
        case .signs: return "Signs you will see"
        case .food: return "Food and restaurants"
        case .shopping: return "Shopping and money"
        case .stays: return "Stays and luggage"
        case .help: return "Help and emergencies"
        case .numbers: return "Numbers"
        }
    }

    public var symbol: String {
        switch self {
        case .basics: return "hand.wave.fill"
        case .getting: return "tram.fill"
        case .signs: return "signpost.right.fill"
        case .food: return "fork.knife"
        case .shopping: return "yensign.circle.fill"
        case .stays: return "suitcase.fill"
        case .help: return "cross.case.fill"
        case .numbers: return "number"
        }
    }
}

/// One common Japanese word or short phrase, with its meaning in English.
public struct JapaneseWord: Identifiable, Hashable, Sendable {
    public let id: String
    public let category: WordCategory
    /// As normally written (kanji and kana).
    public let japanese: String
    /// The reading in kana, only when it differs from `japanese` (that is, when it has kanji).
    public let reading: String?
    /// Hepburn romaji with macrons.
    public let romaji: String
    public let english: String
    /// A short usage note, where it helps.
    public let note: String?

    /// What to say aloud: the kana reading when there is one, which a voice reads more reliably than kanji.
    public var spoken: String { reading ?? japanese }

    /// The English meaning and the romaji, for VoiceOver.
    public var spokenSummary: String {
        let base = "\(english), said \(romaji)"
        return note.map { "\(base). \($0)" } ?? base
    }

    /// Jisho search for this word, for checking the meaning.
    public var jishoURL: URL? { JapaneseWords.jishoURL(for: japanese) }

    /// Folded once here, so a search while typing only compares strings.
    let searchKey: JapaneseWords.SearchKey

    init(id: String, category: WordCategory, japanese: String, reading: String?, romaji: String, english: String,
         note: String?) {
        self.id = id
        self.category = category
        self.japanese = japanese
        self.reading = reading
        self.romaji = romaji
        self.english = english
        self.note = note
        self.searchKey = JapaneseWords.SearchKey(japanese: japanese, reading: reading, romaji: romaji,
                                                 english: english, note: note)
    }
}

/// A place the list can be checked against.
public struct WordSource: Identifiable, Hashable, Sendable {
    public let id: String
    public let title: String
    public let detail: String
    public let url: URL
}

public enum JapaneseWords {
    // MARK: Sources (the one place for every link)

    public static let sources: [WordSource] = [
        WordSource(id: "jnto", title: "Japan National Tourism Organization: Japanese language",
                   detail: "Basic travel phrases from the official tourism board.",
                   url: URL(string: "https://www.japan.travel/en/plan/japanese-language/")!),
        WordSource(id: "jisho", title: "Jisho.org",
                   detail: "Free Japanese-English dictionary built on JMdict.",
                   url: URL(string: "https://jisho.org/")!)
    ]

    public static let sourceNote = "Our own list. Check meanings in these sources."

    static let jishoBase = "https://jisho.org/search/"

    /// `https://jisho.org/search/<percent-encoded term>`. Japanese punctuation and the tilde are left
    /// out. Nil when nothing is left to search for.
    public static func jishoURL(for japanese: String) -> URL? {
        let dropped = CharacterSet(charactersIn: "〜～？?！!。、 ")
        let term = String(japanese.unicodeScalars.filter { !dropped.contains($0) })
        guard !term.isEmpty else { return nil }
        let unreserved = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        guard let encoded = term.addingPercentEncoding(withAllowedCharacters: unreserved) else { return nil }
        return URL(string: jishoBase + encoded)
    }

    // MARK: Search

    /// Lowercase, no accents or macrons, katakana folded to hiragana, so "arigato" finds "arigatō".
    static func fold(_ text: String) -> String {
        let folded = text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive],
                                  locale: Locale(identifier: "en_US"))
        let hira = folded.applyingTransform(.hiraganaToKatakana, reverse: true) ?? folded
        let plain = hira.replacingOccurrences(of: "'", with: "").replacingOccurrences(of: "\u{2019}", with: "")
        return plain.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Long vowels written out ("arigatou", "toukyou") match the macron spelling.
    static func squash(_ text: String) -> String {
        var s = text
        for pair in ["ou", "oo", "uu"] { s = s.replacingOccurrences(of: pair, with: String(pair.first!)) }
        return s
    }

    /// Words matching `query` across Japanese, kana reading, romaji, English and the note. Every
    /// space-separated part of the query must match. An empty query returns everything.
    public static func search(_ query: String, in words: [JapaneseWord] = all) -> [JapaneseWord] {
        let tokens = fold(query).split(whereSeparator: { $0.isWhitespace }).map(String.init)
        guard !tokens.isEmpty else { return words }
        let squashedTokens = tokens.map(squash)
        return words.filter { word in
            let key = word.searchKey
            return zip(tokens, squashedTokens).allSatisfy { token, squashed in
                key.general.contains(token) || key.romaji.contains(token) || key.romajiSquashed.contains(squashed)
            }
        }
    }

    /// A word's text, folded for search.
    struct SearchKey: Hashable, Sendable {
        let general: String
        let romaji: String
        let romajiSquashed: String

        init(japanese: String, reading: String?, romaji: String, english: String, note: String?) {
            general = JapaneseWords.fold([japanese, reading ?? "", english, note ?? ""].joined(separator: " "))
            self.romaji = JapaneseWords.fold(romaji)
            romajiSquashed = JapaneseWords.squash(self.romaji)
        }
    }

    public static func words(in category: WordCategory, from words: [JapaneseWord] = all) -> [JapaneseWord] {
        words.filter { $0.category == category }
    }

    // MARK: The list

    private static func w(_ id: String, _ c: WordCategory, _ ja: String, _ reading: String? = nil, _ romaji: String,
                          _ en: String, _ note: String? = nil) -> JapaneseWord {
        JapaneseWord(id: id, category: c, japanese: ja, reading: reading, romaji: romaji, english: en, note: note)
    }

    public static let all: [JapaneseWord] = basics + getting + signs + food + shopping + stays + help + numbers

    static let basics: [JapaneseWord] = [
        w("hello", .basics, "こんにちは", nil, "konnichiwa", "Hello, good day", "Used from late morning to evening."),
        w("good-morning", .basics, "おはようございます", nil, "ohayō gozaimasu", "Good morning", "Drop \"gozaimasu\" with friends."),
        w("good-evening", .basics, "こんばんは", nil, "konbanwa", "Good evening"),
        w("thanks", .basics, "ありがとう", nil, "arigatō", "Thanks", "Casual."),
        w("thank-you", .basics, "ありがとうございます", nil, "arigatō gozaimasu", "Thank you", "The polite form, safe everywhere."),
        w("youre-welcome", .basics, "どういたしまして", nil, "dō itashimashite", "You're welcome"),
        w("please-request", .basics, "お願いします", "おねがいします", "onegai shimasu", "Please (I'd like this)", "Say it after pointing at something or naming what you want."),
        w("please-give", .basics, "ください", nil, "kudasai", "Please give me", "\"Kore o kudasai\" is \"this one, please\"."),
        w("excuse-me", .basics, "すみません", nil, "sumimasen", "Excuse me, sorry, thank you for the trouble", "Gets a waiter's attention, apologises for a bump, and thanks someone for a favour."),
        w("sorry", .basics, "ごめんなさい", nil, "gomen nasai", "I'm sorry", "A sincere apology; \"sumimasen\" is the lighter one."),
        w("yes", .basics, "はい", nil, "hai", "Yes", "Also \"I'm listening\" or \"understood\"."),
        w("no", .basics, "いいえ", nil, "iie", "No"),
        w("dont-understand", .basics, "わかりません", nil, "wakarimasen", "I don't understand"),
        w("english", .basics, "英語を話せますか", "えいごをはなせますか", "Eigo o hanasemasu ka?", "Do you speak English?"),
        w("im-ok", .basics, "大丈夫です", "だいじょうぶです", "daijōbu desu", "It's OK, I'm fine, no thank you", "A polite way to decline an offer."),
        w("goodbye", .basics, "さようなら", nil, "sayōnara", "Goodbye", "Fairly formal; shop staff more often say \"arigatō gozaimashita\".")
    ]

    static let getting: [JapaneseWord] = [
        w("station", .getting, "駅", "えき", "eki", "Station"),
        w("ticket", .getting, "切符", "きっぷ", "kippu", "Ticket"),
        w("platform", .getting, "ホーム", nil, "hōmu", "Platform", "On boards, a number plus 番線 (bansen) names the platform."),
        w("platform-number", .getting, "番線", "ばんせん", "bansen", "Platform or track number", "3番線 (sanbansen) is platform 3."),
        w("transfer", .getting, "乗り換え", "のりかえ", "norikae", "Transfer, change trains"),
        w("which-line", .getting, "何線ですか", "なんせんですか", "Nan-sen desu ka?", "Which line is it?"),
        w("where-is", .getting, "〜はどこですか", nil, "~ wa doko desu ka?", "Where is ~?", "Put the place before \"wa\", for example \"Eki wa doko desu ka?\"."),
        w("how-to-get", .getting, "〜にはどう行けばいいですか", "〜にはどういけばいいですか", "~ ni wa dō ikeba ii desu ka?", "How do I get to ~?"),
        w("left", .getting, "左", "ひだり", "hidari", "Left"),
        w("right", .getting, "右", "みぎ", "migi", "Right"),
        w("straight", .getting, "まっすぐ", nil, "massugu", "Straight ahead"),
        w("last-train", .getting, "終電", "しゅうでん", "shūden", "Last train"),
        w("subway", .getting, "地下鉄", "ちかてつ", "chikatetsu", "Subway"),
        w("shinkansen", .getting, "新幹線", "しんかんせん", "shinkansen", "Bullet train"),
        w("bus-stop", .getting, "バス停", "バスてい", "basutei", "Bus stop"),
        w("taxi", .getting, "タクシー", nil, "takushī", "Taxi"),
        w("ic-card", .getting, "ICカード", "アイシーカード", "aishī kādo", "IC card", "Suica, Pasmo and similar rechargeable travel cards.")
    ]

    static let signs: [JapaneseWord] = [
        w("exit", .signs, "出口", "でぐち", "deguchi", "Exit"),
        w("entrance", .signs, "入口", "いりぐち", "iriguchi", "Entrance"),
        w("no-smoking", .signs, "禁煙", "きんえん", "kin'en", "No smoking"),
        w("smoking-area", .signs, "喫煙所", "きつえんじょ", "kitsuenjo", "Smoking area"),
        w("toilet", .signs, "トイレ", nil, "toire", "Toilet, restroom", "Also お手洗い (otearai) on signs."),
        w("men", .signs, "男", "おとこ", "otoko", "Men", "Often written 男性 (dansei) or 男子."),
        w("women", .signs, "女", "おんな", "onna", "Women", "Often written 女性 (josei) or 女子."),
        w("push", .signs, "押す", "おす", "osu", "Push", "On a door."),
        w("pull", .signs, "引く", "ひく", "hiku", "Pull", "On a door."),
        w("open-now", .signs, "営業中", "えいぎょうちゅう", "eigyō-chū", "Open for business"),
        w("preparing", .signs, "準備中", "じゅんびちゅう", "junbi-chū", "Preparing, not open yet", "Hung on a restaurant door between service hours."),
        w("keep-out", .signs, "立入禁止", "たちいりきんし", "tachiiri kinshi", "No entry"),
        w("emergency-exit", .signs, "非常口", "ひじょうぐち", "hijōguchi", "Emergency exit"),
        w("ticket-gate", .signs, "改札", "かいさつ", "kaisatsu", "Ticket gate", "改札口 (kaisatsuguchi) is the gate area in a station."),
        w("closed-day", .signs, "定休日", "ていきゅうび", "teikyūbi", "Regular closing day"),
        w("free", .signs, "無料", "むりょう", "muryō", "Free of charge"),
        w("bound-for", .signs, "行き", "ゆき", "yuki", "Bound for", "On trains and buses: 新宿行き is \"for Shinjuku\".")
    ]

    static let food: [JapaneseWord] = [
        w("menu", .food, "メニュー", nil, "menyū", "Menu"),
        w("water", .food, "水", "みず", "mizu", "Water", "Restaurants usually bring お水 (o-mizu) free."),
        w("check", .food, "お会計お願いします", "おかいけいおねがいします", "o-kaikei onegai shimasu", "The check, please", "Often paid at the till on the way out."),
        w("recommend", .food, "おすすめは何ですか", "おすすめはなんですか", "osusume wa nan desu ka?", "What do you recommend?"),
        w("vegetarian", .food, "ベジタリアンです", nil, "bejitarian desu", "I'm vegetarian", "Dashi stock often contains fish, so ask about it too."),
        w("allergy", .food, "アレルギー", nil, "arerugī", "Allergy"),
        w("have-allergy", .food, "〜アレルギーがあります", nil, "~ arerugī ga arimasu", "I'm allergic to ~"),
        w("delicious", .food, "美味しい", "おいしい", "oishii", "Delicious"),
        w("itadakimasu", .food, "いただきます", nil, "itadakimasu", "Said before eating", "A thankful \"let's eat\"."),
        w("gochisosama", .food, "ごちそうさまでした", nil, "gochisōsama deshita", "Said after eating", "Thanks for the meal."),
        w("chopsticks", .food, "お箸", "おはし", "o-hashi", "Chopsticks"),
        w("reservation", .food, "予約", "よやく", "yoyaku", "Reservation"),
        w("takeaway", .food, "持ち帰り", "もちかえり", "mochikaeri", "Takeaway"),
        w("cheers", .food, "乾杯", "かんぱい", "kanpai", "Cheers"),
        w("spicy", .food, "辛い", "からい", "karai", "Spicy, hot")
    ]

    static let shopping: [JapaneseWord] = [
        w("how-much", .shopping, "いくらですか", nil, "ikura desu ka?", "How much is it?"),
        w("tax-free", .shopping, "免税", "めんぜい", "menzei", "Tax-free", "Ask \"Menzei wa dekimasu ka?\" (can I buy tax-free?). Bring your passport."),
        w("card-ok", .shopping, "カードは使えますか", "カードはつかえますか", "kādo wa tsukaemasu ka?", "Can I use a card?"),
        w("cash", .shopping, "現金", "げんきん", "genkin", "Cash"),
        w("bag", .shopping, "袋", "ふくろ", "fukuro", "Bag", "Many shops charge a few yen for one."),
        w("receipt", .shopping, "レシート", nil, "reshīto", "Receipt"),
        w("formal-receipt", .shopping, "領収書", "りょうしゅうしょ", "ryōshūsho", "Official receipt", "A named receipt, for expenses."),
        w("try-on", .shopping, "試着してもいいですか", "しちゃくしてもいいですか", "shichaku shite mo ii desu ka?", "May I try this on?"),
        w("yen", .shopping, "円", "えん", "en", "Yen"),
        w("cheap", .shopping, "安い", "やすい", "yasui", "Cheap")
    ]

    static let stays: [JapaneseWord] = [
        w("check-in", .stays, "チェックイン", nil, "chekku-in", "Check-in"),
        w("check-out", .stays, "チェックアウト", nil, "chekku-auto", "Check-out"),
        w("luggage", .stays, "荷物", "にもつ", "nimotsu", "Luggage, baggage"),
        w("leave-luggage", .stays, "荷物を預けてもいいですか", "にもつをあずけてもいいですか", "nimotsu o azukete mo ii desu ka?", "May I leave my luggage here?"),
        w("takkyubin", .stays, "宅急便", "たっきゅうびん", "takkyūbin", "Luggage and parcel delivery", "Yamato's brand name; 宅配便 (takuhaibin) is the general word. Send bags ahead to the next hotel."),
        w("konbini", .stays, "コンビニ", nil, "konbini", "Convenience store", "Open all hours; ATMs, tickets and parcel sending too."),
        w("coin-locker", .stays, "コインロッカー", nil, "koin rokkā", "Coin locker", "Found at stations."),
        w("key", .stays, "鍵", "かぎ", "kagi", "Key"),
        w("room", .stays, "部屋", "へや", "heya", "Room"),
        w("wifi", .stays, "Wi-Fi", "ワイファイ", "wai-fai", "Wi-Fi"),
        w("trash", .stays, "ゴミ", nil, "gomi", "Rubbish, trash", "Bins are scarce, so many people carry rubbish with them.")
    ]

    static let help: [JapaneseWord] = [
        w("help", .help, "助けて", "たすけて", "tasukete", "Help!", "\"Tasukete kudasai\" is the polite form."),
        w("police", .help, "警察", "けいさつ", "keisatsu", "Police"),
        w("koban", .help, "交番", "こうばん", "kōban", "Police box", "Small local police post; the place to go when lost or after losing something."),
        w("police-number", .help, "110", "ひゃくとおばん", "hyakutōban", "110: police emergency number", "Free from any phone."),
        w("ambulance-number", .help, "119", "ひゃくじゅうきゅうばん", "hyakujūkyū-ban", "119: ambulance and fire", "Free from any phone. Say \"kyūkyū\" (ambulance) or \"kaji\" (fire)."),
        w("hospital", .help, "病院", "びょういん", "byōin", "Hospital"),
        w("pharmacy", .help, "薬局", "やっきょく", "yakkyoku", "Pharmacy", "Drugstores are also called ドラッグストア (doraggu sutoa)."),
        w("lost", .help, "道に迷いました", "みちにまよいました", "michi ni mayoimashita", "I'm lost"),
        w("call-ambulance", .help, "救急車を呼んでください", "きゅうきゅうしゃをよんでください", "kyūkyūsha o yonde kudasai", "Please call an ambulance"),
        w("unwell", .help, "具合が悪いです", "ぐあいがわるいです", "guai ga warui desu", "I feel unwell"),
        w("fire", .help, "火事です", "かじです", "kaji desu", "There's a fire"),
        w("earthquake", .help, "地震", "じしん", "jishin", "Earthquake")
    ]

    static let numbers: [JapaneseWord] = [
        w("n0", .numbers, "ゼロ", nil, "zero", "0", "零 (rei) is the other reading."),
        w("n1", .numbers, "一", "いち", "ichi", "1"),
        w("n2", .numbers, "二", "に", "ni", "2"),
        w("n3", .numbers, "三", "さん", "san", "3"),
        w("n4", .numbers, "四", "よん", "yon", "4", "Also \"shi\", but \"yon\" is more common."),
        w("n5", .numbers, "五", "ご", "go", "5"),
        w("n6", .numbers, "六", "ろく", "roku", "6"),
        w("n7", .numbers, "七", "なな", "nana", "7", "Also \"shichi\"."),
        w("n8", .numbers, "八", "はち", "hachi", "8"),
        w("n9", .numbers, "九", "きゅう", "kyū", "9", "Also \"ku\"."),
        w("n10", .numbers, "十", "じゅう", "jū", "10"),
        w("n100", .numbers, "百", "ひゃく", "hyaku", "100", "300 is sanbyaku, 600 roppyaku, 800 happyaku."),
        w("n1000", .numbers, "千", "せん", "sen", "1,000", "3,000 is sanzen, 8,000 hassen."),
        w("n10000", .numbers, "万", "まん", "man", "10,000", "Japanese counts in ten-thousands: 一万円 (ichiman en) is ¥10,000, the largest note.")
    ]
}
