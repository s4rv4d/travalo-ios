import Foundation

/// A travel phrase that ships inside the app, so it works with no network and no language pack.
struct Phrase: Identifiable, Hashable, Codable, Sendable {
    let id: String
    let category: PhraseCategory
    let english: String
    let japanese: String
    let romaji: String
}

enum PhraseCategory: String, CaseIterable, Codable, Sendable, Identifiable {
    case stations, food, allergies, stay, directions, shopping, emergency

    var id: String { rawValue }

    var title: String {
        switch self {
        case .stations: return "Stations and tickets"
        case .food: return "Restaurants"
        case .allergies: return "Allergies and diet"
        case .stay: return "Hotel and Airbnb"
        case .directions: return "Directions"
        case .shopping: return "Shopping and money"
        case .emergency: return "Emergencies"
        }
    }

    var symbol: String {
        switch self {
        case .stations: return "tram.fill"
        case .food: return "fork.knife"
        case .allergies: return "exclamationmark.shield.fill"
        case .stay: return "bed.double.fill"
        case .directions: return "location.north.line.fill"
        case .shopping: return "yensign.circle.fill"
        case .emergency: return "cross.case.fill"
        }
    }
}

/// The curated list. English, Japanese and romaji are written by hand, not machine translated.
enum PhraseBook {
    private static func p(_ id: String, _ c: PhraseCategory, _ en: String, _ ja: String, _ ro: String) -> Phrase {
        Phrase(id: id, category: c, english: en, japanese: ja, romaji: ro)
    }

    static let all: [Phrase] = [
        // Stations and tickets
        p("st1", .stations, "Where is the ticket machine?", "券売機はどこですか？", "Kenbaiki wa doko desu ka?"),
        p("st2", .stations, "One ticket to Kyoto, please.", "京都まで切符を一枚お願いします。", "Kyōto made kippu o ichimai onegai shimasu."),
        p("st3", .stations, "Which platform for the train to Shinjuku?", "新宿行きは何番線ですか？", "Shinjuku-iki wa nanban-sen desu ka?"),
        p("st4", .stations, "Does this train stop at Osaka?", "この電車は大阪に止まりますか？", "Kono densha wa Ōsaka ni tomarimasu ka?"),
        p("st5", .stations, "Is this the right train for Nara?", "この電車は奈良行きですか？", "Kono densha wa Nara-iki desu ka?"),
        p("st6", .stations, "Where is exit A9?", "A9出口はどこですか？", "A9 deguchi wa doko desu ka?"),
        p("st7", .stations, "I would like to charge my IC card.", "ICカードにチャージしたいです。", "IC kādo ni chāji shitai desu."),
        p("st8", .stations, "I would like to reserve a seat.", "指定席をお願いします。", "Shiteiseki o onegai shimasu."),
        p("st9", .stations, "I missed my train. What should I do?", "電車に乗り遅れました。どうすればいいですか？", "Densha ni noriokuremashita. Dō sureba ii desu ka?"),
        p("st10", .stations, "Where are the lockers?", "コインロッカーはどこですか？", "Koin rokkā wa doko desu ka?"),
        // Restaurants
        p("fd1", .food, "A table for two, please.", "二人です。", "Futari desu."),
        p("fd2", .food, "Is there a smoking area?", "喫煙席はありますか？", "Kitsuen-seki wa arimasu ka?"),
        p("fd3", .food, "Non-smoking, please.", "禁煙席でお願いします。", "Kin'en-seki de onegai shimasu."),
        p("fd4", .food, "Can I see the menu, please?", "メニューを見せてください。", "Menyū o misete kudasai."),
        p("fd5", .food, "Do you have an English menu?", "英語のメニューはありますか？", "Eigo no menyū wa arimasu ka?"),
        p("fd6", .food, "What do you recommend?", "おすすめは何ですか？", "Osusume wa nan desu ka?"),
        p("fd7", .food, "I will have this one.", "これをお願いします。", "Kore o onegai shimasu."),
        p("fd8", .food, "Excuse me, could I get some water?", "すみません、お水をください。", "Sumimasen, o-mizu o kudasai."),
        p("fd9", .food, "The check, please.", "お会計をお願いします。", "O-kaikei o onegai shimasu."),
        p("fd10", .food, "Can I pay by card?", "カードで払えますか？", "Kādo de haraemasu ka?"),
        p("fd11", .food, "Is it cash only?", "現金のみですか？", "Genkin nomi desu ka?"),
        p("fd12", .food, "That was delicious, thank you.", "ごちそうさまでした。美味しかったです。", "Gochisōsama deshita. Oishikatta desu."),
        // Allergies and diet
        p("al1", .allergies, "I have a food allergy.", "食物アレルギーがあります。", "Shokumotsu arerugī ga arimasu."),
        p("al2", .allergies, "I am allergic to nuts.", "ナッツアレルギーがあります。", "Nattsu arerugī ga arimasu."),
        p("al3", .allergies, "I am allergic to shellfish.", "甲殻類アレルギーがあります。", "Kōkakurui arerugī ga arimasu."),
        p("al4", .allergies, "Does this dish contain pork?", "この料理に豚肉は入っていますか？", "Kono ryōri ni butaniku wa haitte imasu ka?"),
        p("al5", .allergies, "Does this contain egg or dairy?", "卵や乳製品は入っていますか？", "Tamago ya nyūseihin wa haitte imasu ka?"),
        p("al6", .allergies, "I am vegetarian. No meat or fish, please.", "ベジタリアンです。肉と魚は食べません。", "Bejitarian desu. Niku to sakana wa tabemasen."),
        p("al7", .allergies, "Is the broth made with fish stock?", "出汁に魚は使っていますか？", "Dashi ni sakana wa tsukatte imasu ka?"),
        p("al8", .allergies, "Please make it without this ingredient.", "これを抜いてください。", "Kore o nuite kudasai."),
        // Hotel and Airbnb
        p("hs1", .stay, "I have a reservation under the name …", "…の名前で予約しています。", "… no namae de yoyaku shite imasu."),
        p("hs2", .stay, "I would like to check in, please.", "チェックインをお願いします。", "Chekkuin o onegai shimasu."),
        p("hs3", .stay, "Could I leave my luggage here?", "荷物を預かってもらえますか？", "Nimotsu o azukatte moraemasu ka?"),
        p("hs4", .stay, "What is the Wi-Fi password?", "Wi-Fiのパスワードを教えてください。", "Wai-fai no pasuwādo o oshiete kudasai."),
        p("hs5", .stay, "What time is check-out?", "チェックアウトは何時ですか？", "Chekkuauto wa nanji desu ka?"),
        p("hs6", .stay, "How do I separate the rubbish?", "ゴミの分別を教えてください。", "Gomi no bunbetsu o oshiete kudasai."),
        p("hs7", .stay, "The air conditioner is not working.", "エアコンが動きません。", "Eakon ga ugokimasen."),
        p("hs8", .stay, "Could I have extra towels, please?", "タオルをもう少しください。", "Taoru o mō sukoshi kudasai."),
        p("hs9", .stay, "Please call me a taxi.", "タクシーを呼んでください。", "Takushī o yonde kudasai."),
        // Directions
        p("dr1", .directions, "Excuse me, where is this place?", "すみません、ここはどこですか？", "Sumimasen, koko wa doko desu ka?"),
        p("dr2", .directions, "How do I get to this address?", "この住所にはどう行けばいいですか？", "Kono jūsho ni wa dō ikeba ii desu ka?"),
        p("dr3", .directions, "Is it far from here?", "ここから遠いですか？", "Koko kara tōi desu ka?"),
        p("dr4", .directions, "Where is the toilet?", "トイレはどこですか？", "Toire wa doko desu ka?"),
        p("dr5", .directions, "Where is the nearest station?", "一番近い駅はどこですか？", "Ichiban chikai eki wa doko desu ka?"),
        p("dr6", .directions, "Please take me to this address.", "この住所までお願いします。", "Kono jūsho made onegai shimasu."),
        p("dr7", .directions, "I am lost.", "道に迷いました。", "Michi ni mayoimashita."),
        // Shopping and money
        p("sh1", .shopping, "How much is this?", "これはいくらですか？", "Kore wa ikura desu ka?"),
        p("sh2", .shopping, "Is tax-free shopping available?", "免税はできますか？", "Menzei wa dekimasu ka?"),
        p("sh3", .shopping, "Do you have this in another size?", "他のサイズはありますか？", "Hoka no saizu wa arimasu ka?"),
        p("sh4", .shopping, "I will take this, please.", "これをください。", "Kore o kudasai."),
        p("sh5", .shopping, "A bag, please.", "袋をください。", "Fukuro o kudasai."),
        p("sh6", .shopping, "Where is the nearest ATM?", "一番近いATMはどこですか？", "Ichiban chikai ēchī-emu wa doko desu ka?"),
        // Emergencies
        p("em1", .emergency, "Help!", "助けてください！", "Tasukete kudasai!"),
        p("em2", .emergency, "Please call an ambulance.", "救急車を呼んでください。", "Kyūkyūsha o yonde kudasai."),
        p("em3", .emergency, "Please call the police.", "警察を呼んでください。", "Keisatsu o yonde kudasai."),
        p("em4", .emergency, "I need a doctor.", "医者が必要です。", "Isha ga hitsuyō desu."),
        p("em5", .emergency, "I feel sick.", "気分が悪いです。", "Kibun ga warui desu."),
        p("em6", .emergency, "My passport has been stolen.", "パスポートを盗まれました。", "Pasupōto o nusumaremashita."),
        p("em7", .emergency, "I lost my wallet.", "財布をなくしました。", "Saifu o nakushimashita."),
        p("em8", .emergency, "Where is the nearest hospital?", "一番近い病院はどこですか？", "Ichiban chikai byōin wa doko desu ka?"),
        p("em9", .emergency, "I do not speak Japanese. Does anyone speak English?", "日本語が話せません。英語を話せる人はいますか？", "Nihongo ga hanasemasen. Eigo o hanaseru hito wa imasu ka?")
    ]

    static func phrases(in category: PhraseCategory) -> [Phrase] { all.filter { $0.category == category } }
    static func phrase(id: String) -> Phrase? { all.first { $0.id == id } }
}
