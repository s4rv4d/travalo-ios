#if DEBUG
import Foundation

/// Debug only: with the launch argument `-cannedExtraction YES`, every document "extracts" to this
/// made-up response, decoded through the real `ExtractResponse` path. Shape matches the server's
/// `/v1/extract` (fields map, wrapped day items, warning objects).
enum CannedExtraction {
    static var isOn: Bool { UserDefaults.standard.bool(forKey: "cannedExtraction") }

    static let json = """
    {
      "model": "canned-debug",
      "warnings": [{"code": "unknown_fields_dropped", "message": "1 value(s) for fields this app does not use were dropped."}],
      "bookings": [
        {"type": "flight", "matchId": null, "mergeKey": "flight|exampleair|ref:QX7K2P|2026-11-21",
         "fields": {
           "airline": {"value": "Example Air", "snippet": "Example Air", "review": false},
           "number": {"value": "EA 108", "snippet": "Flight EA 108", "review": false},
           "fromCity": {"value": "Delhi", "snippet": "Delhi", "review": false},
           "toCity": {"value": "Tokyo", "snippet": "Tokyo", "review": false},
           "scheduledDepart": {"value": {"local": "2026-11-21T01:20", "zone": null}, "snippet": "21 Nov 01:20", "review": true},
           "scheduledArrive": {"value": {"local": "2026-11-21T13:05", "zone": null}, "snippet": "21 Nov 13:05", "review": true},
           "status": {"value": "waitlisted", "snippet": "Waitlisted", "review": false},
           "reference": {"value": "QX7K2P", "snippet": "Booking ref QX7K2P", "review": false}
         }},
        {"type": "stay", "matchId": null, "mergeKey": "stay|airbnb|ref:HX9|",
         "fields": {
           "provider": {"value": "Airbnb", "snippet": "Airbnb", "review": false},
           "name": {"value": "Bright quiet room a five minute walk from the station with fast Wi-Fi and a washer", "snippet": "Bright quiet room a five minute walk from the station with fast Wi-Fi and a washer", "review": false},
           "address": {"value": "2-14-5 Example-cho, Shibuya City, Tokyo 150-0000, Japan", "snippet": "2-14-5 Example-cho, Shibuya City, Tokyo 150-0000", "review": false},
           "checkIn": {"value": {"local": "2026-11-21T15:00", "zone": "Asia/Tokyo"}, "snippet": "Check-in from 21 Nov 15:00", "review": false},
           "checkOut": {"value": {"local": "2026-11-26T11:00", "zone": "Asia/Tokyo"}, "snippet": "Check-out by 26 Nov 11:00", "review": false},
           "guests": {"value": 2, "snippet": "2 guests", "review": false},
           "reference": {"value": "HX9", "snippet": "Ref HX9", "review": false}
         }},
        {"type": "activity", "matchId": null, "mergeKey": "activity|sample|2026-11-24|",
         "fields": {
           "name": {"value": "Sample Mountain Day Trip", "snippet": "Sample Mountain Day Trip", "review": false},
           "provider": {"value": "Example Tours", "snippet": "Example Tours", "review": false},
           "meetAt": {"value": {"local": "2026-11-24T06:45", "zone": "Asia/Tokyo"}, "snippet": "24 Nov 06:45", "review": false},
           "meetingPlace": {"value": "Example Station, west exit", "snippet": "Meet at Example Station west exit", "review": false},
           "endsAt": {"value": {"local": "2026-11-24T20:00", "zone": "Asia/Tokyo"}, "snippet": "Ends 20:00", "review": false},
           "redemption": {"value": "Show e-ticket", "snippet": "Show e-ticket", "review": false}
         }}
      ],
      "days": [
        {"date": {"value": "2026-11-24", "snippet": "24 Nov", "review": false},
         "city": {"value": "Tokyo", "snippet": "Tokyo", "review": false},
         "items": [
           {"value": {"title": "Meet at Example Station (west exit)", "time": "06:45", "kind": "plan", "place": null}, "snippet": "06:45 Meet", "review": false},
           {"value": {"title": "Depart from Example Station", "time": "07:00", "kind": "plan", "place": null}, "snippet": "07:00 Depart", "review": false},
           {"value": {"title": "Arrive at Mountain Lake", "time": "08:45", "kind": "plan", "place": null}, "snippet": "08:45 Arrive", "review": false},
           {"value": {"title": "Depart from Mountain Lake", "time": "18:15", "kind": "plan", "place": null}, "snippet": "18:15 Depart", "review": false},
           {"value": {"title": "Arrive back at Example Station", "time": "20:00", "kind": "plan", "place": null}, "snippet": "20:00 Arrive back", "review": false},
           {"value": {"title": "Late ramen", "time": "21:30", "kind": "plan", "place": null}, "snippet": "21:30 Late ramen", "review": false},
           {"value": {"title": "Pack bags", "time": null, "kind": "plan", "place": null}, "snippet": "Pack bags", "review": true}
         ]}
      ]
    }
    """

    static func response() throws -> ExtractResponse {
        try JSONDecoder().decode(ExtractResponse.self, from: Data(json.utf8))
    }
}
#endif
