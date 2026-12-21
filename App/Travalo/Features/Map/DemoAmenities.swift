#if DEBUG
import Foundation
import TripCore

/// Hand-made toilets, bins and konbini around Shibuya station for the `toiletMap`,
/// `toiletNearest` and `toiletDetail` screenshots: positions are approximate and invented, never
/// fetched, so the screenshots need no network. Not shipped in Release.
enum DemoAmenities {
    static let amenities: [Amenity] = [
        Amenity(id: "node/990001", lat: 35.6592, lon: 139.7008, tags: [
            "amenity": "toilets", "name:en": "Hachiko Square Toilets", "name": "ハチ公広場公衆トイレ", "fee": "no",
            "wheelchair": "yes", "opening_hours": "24/7", "unisex": "yes", "changing_table": "yes",
            "toilets:disposal": "flush", "operator": "Shibuya City", "check_date": "2026-09-14"]),
        Amenity(id: "node/990002", lat: 35.6601, lon: 139.7016, tags: [
            "amenity": "toilets", "fee": "no", "wheelchair": "limited", "opening_hours": "Mo-Su 06:00-23:00"]),
        Amenity(id: "node/990003", lat: 35.6578, lon: 139.6999, tags: [
            "amenity": "toilets", "name:en": "Shibuya Station East Exit Toilets", "fee": "yes", "charge": "100 JPY",
            "wheelchair": "yes", "indoor": "yes", "level": "-1"]),
        Amenity(id: "node/990004", lat: 35.6613, lon: 139.6994, tags: ["amenity": "toilets", "access": "customers"]),
        Amenity(id: "node/990005", lat: 35.6609, lon: 139.7031, tags: ["amenity": "toilets", "fee": "no", "wheelchair": "no"]),
        Amenity(id: "node/990006", lat: 35.6594, lon: 139.7012, tags: ["amenity": "waste_basket"]),
        Amenity(id: "node/990007", lat: 35.6589, lon: 139.7003, tags: ["amenity": "recycling", "recycling_type": "container"]),
        Amenity(id: "node/990008", lat: 35.6603, lon: 139.7002, tags: ["amenity": "waste_basket"]),
        Amenity(id: "node/990009", lat: 35.6597, lon: 139.7020, tags: ["amenity": "waste_basket"]),
    ]

    static let konbini: [KonbiniPlace] = [
        KonbiniPlace(id: "konbini|demo|1", name: "セブン-イレブン 渋谷駅前店", chain: .sevenEleven, lat: 35.6599, lon: 139.7003),
        KonbiniPlace(id: "konbini|demo|2", name: "ファミリーマート 道玄坂店", chain: .familyMart, lat: 35.6586, lon: 139.6989),
        KonbiniPlace(id: "konbini|demo|3", name: "ローソン 渋谷センター街店", chain: .lawson, lat: 35.6607, lon: 139.6999),
        KonbiniPlace(id: "konbini|demo|4", name: "ローソン 宇田川町店", chain: .lawson, lat: 35.6612, lon: 139.6978),
    ]
}
#endif
