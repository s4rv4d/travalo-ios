import Foundation
import Testing
@testable import TripCore

@Suite struct LuggageCouriersTests {
    func c(_ name: String, _ kind: CourierKind, _ meters: Double, lat: Double = 35.0) -> CourierCounter {
        CourierCounter(name: name, kind: kind, lat: lat, lon: 139.0, meters: meters)
    }

    @Test func classifiesByName() {
        #expect(LuggageCouriers.classify(name: "ヤマト運輸 サンプル営業所") == .yamato)
        #expect(LuggageCouriers.classify(name: "Yamato Transport Sample") == .yamato)
        #expect(LuggageCouriers.classify(name: "クロネコヤマト") == .yamato)
        #expect(LuggageCouriers.classify(name: "佐川急便 サンプル") == .sagawa)
        #expect(LuggageCouriers.classify(name: "7-Eleven Sample") == .konbini)
        #expect(LuggageCouriers.classify(name: "ファミリーマート サンプル店") == .konbini)
        #expect(LuggageCouriers.classify(name: "Sample Ramen") == nil)
    }

    @Test func dedupeKeyRoundsCoordinates() {
        let a = LuggageCouriers.dedupeKey(name: "Yamato A", lat: 35.65901, lon: 139.70001)
        let b = LuggageCouriers.dedupeKey(name: "yamato a", lat: 35.65902, lon: 139.70003)
        #expect(a == b)
        #expect(a != LuggageCouriers.dedupeKey(name: "Yamato A", lat: 35.6600, lon: 139.7000))
    }

    @Test func radiusWidensWhenFewFound() {
        #expect(LuggageCouriers.radius(foundCount: 0) == 6000)
        #expect(LuggageCouriers.radius(foundCount: 1) == 6000)
        #expect(LuggageCouriers.radius(foundCount: 2) == 3000)
    }

    @Test func selectDedupesSortsAndCaps() {
        var list = (1...7).map { c("Yamato \($0)", .yamato, Double($0) * 100, lat: 35 + Double($0) / 100) }
        list.append(list[0]) // duplicate
        list.append(c("Far Sagawa", .sagawa, 9000, lat: 36))
        list.append(c("Near Konbini A", .konbini, 50, lat: 37))
        list.append(c("Konbini B", .konbini, 60, lat: 38))
        list.append(c("Konbini C", .konbini, 70, lat: 39))
        let out = LuggageCouriers.select(list.shuffled(), includeKonbini: true, radius: 6000)
        #expect(out.prefix(5).map(\.name) == ["Yamato 1", "Yamato 2", "Yamato 3", "Yamato 4", "Yamato 5"])
        #expect(out.dropFirst(5).map(\.kind) == [.konbini, .konbini])
        #expect(!out.contains { $0.name == "Far Sagawa" })
        #expect(LuggageCouriers.select(list, includeKonbini: false, radius: 6000).allSatisfy { $0.kind.isCourier })
    }

    @Test func addressLineJapaneseStyle() {
        #expect(LuggageCouriers.addressLine(postalCode: "150-0001", region: "東京都", city: "渋谷区", ward: nil,
                                            street: "神宮前1-2-3", formatted: nil) == "〒150-0001 東京都渋谷区神宮前1-2-3")
        #expect(LuggageCouriers.addressLine(postalCode: nil, region: "東京都", city: "東京都", ward: "渋谷区",
                                            street: "1-2-3", formatted: nil) == "東京都渋谷区1-2-3")
        #expect(LuggageCouriers.addressLine(postalCode: nil, region: nil, city: nil, ward: nil, street: nil,
                                            formatted: "1-2-3 Sample\nTokyo") == "1-2-3 Sample Tokyo")
        #expect(LuggageCouriers.addressLine(postalCode: nil, region: nil, city: nil, ward: nil, street: nil, formatted: nil) == nil)
    }

    @Test func copyTextAndDistance() {
        var x = c("Yamato A", .yamato, 650)
        x.address = "〒100-0000 東京都サンプル"
        #expect(LuggageCouriers.copyText(x) == "Yamato A\n〒100-0000 東京都サンプル")
        #expect(x.distanceText == "650 m")
        #expect(LuggageCouriers.distanceText(1400) == "1.4 km")
    }

    @Test func mergesEnglishAndJapaneseNamesOfOneOffice() {
        let ja = CourierCounter(name: "ヤマト運輸 サンプル営業所", kind: .yamato, lat: 35.6600, lon: 139.7000,
                                meters: 170, address: "〒100-0000 東京都サンプル")
        let en = CourierCounter(name: "Yamato Transport Sample office", kind: .yamato, lat: 35.6601, lon: 139.7001,
                                meters: 175)
        let far = CourierCounter(name: "ヤマト運輸 別営業所", kind: .yamato, lat: 35.6650, lon: 139.7000, meters: 700)
        let picked = LuggageCouriers.select([ja, en, far], includeKonbini: false)
        #expect(picked.count == 2)
        #expect(picked[0].name == "Yamato Transport Sample office")
        #expect(picked[0].address == "〒100-0000 東京都サンプル")
    }
}
