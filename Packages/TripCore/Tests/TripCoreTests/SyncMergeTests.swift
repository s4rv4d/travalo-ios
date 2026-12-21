import Foundation
import Testing
@testable import TripCore

@Suite struct SyncMergeTests {
    let pack: Pack

    init() throws {
        pack = try loadFixture()
    }

    private func note(_ id: String, _ title: String) -> PlanItem {
        PlanItem(id: id, kind: .note, title: title, timing: .flexible(minutes: 30, preferredStart: nil))
    }

    @Test func piecesSplitItemOverridesByField() throws {
        var edits = Edits()
        try edits.setTitle("Ueno park", ofItem: "i-ueno", base: pack)
        try edits.setNotes("Bring water", ofItem: "i-ueno", base: pack)
        let keys = Set(OverlayMerge.pieces(of: edits).keys)
        #expect(keys.contains(EditKey("items", "i-ueno", "title")))
        #expect(keys.contains(EditKey("items", "i-ueno", "notes")))
    }

    @Test func changesOnDifferentSidesBothSurvive() throws {
        let base = Edits()
        var local = base
        try local.setTitle("Local title", ofItem: "i-ueno", base: pack)
        var remote = base
        try remote.setNotes("Remote note", ofItem: "i-akihabara", base: pack)
        let merged = try OverlayMerge.merge(base: base, local: local, remote: remote)
        let trip = apply(merged, to: pack)
        #expect(trip.items["i-ueno"]?.title == "Local title")
        #expect(trip.items["i-akihabara"]?.notes == "Remote note")
    }

    @Test func differentFieldsOfTheSameItemBothSurvive() throws {
        let base = Edits()
        var local = base
        try local.setTitle("Local title", ofItem: "i-ueno", base: pack)
        var remote = base
        try remote.setNotes("Remote note", ofItem: "i-ueno", base: pack)
        let merged = try OverlayMerge.merge(base: base, local: local, remote: remote)
        let item = apply(merged, to: pack).items["i-ueno"]
        #expect(item?.title == "Local title")
        #expect(item?.notes == "Remote note")
    }

    @Test func sameFieldNewerEditWins() throws {
        let base = Edits()
        var local = base
        try local.setTitle("Local title", ofItem: "i-ueno", base: pack)
        var remote = base
        try remote.setTitle("Remote title", ofItem: "i-ueno", base: pack)
        let key = EditKey("items", "i-ueno", "title").description
        let early = Date(timeIntervalSince1970: 1_000), late = Date(timeIntervalSince1970: 2_000)

        let remoteNewer = try OverlayMerge.merge(base: base, local: local, remote: remote,
                                                 localStamps: [key: early], remoteStamps: [key: late])
        #expect(apply(remoteNewer, to: pack).items["i-ueno"]?.title == "Remote title")

        let localNewer = try OverlayMerge.merge(base: base, local: local, remote: remote,
                                                localStamps: [key: late], remoteStamps: [key: early])
        #expect(apply(localNewer, to: pack).items["i-ueno"]?.title == "Local title")

        // No stamps at all: the local edit is kept.
        let unstamped = try OverlayMerge.merge(base: base, local: local, remote: remote)
        #expect(apply(unstamped, to: pack).items["i-ueno"]?.title == "Local title")
    }

    @Test func additionsOnBothSidesAreKeptInOneDay() throws {
        let base = Edits()
        var local = base
        try local.addItem(note("owner-local", "Local note"), toDay: "d-0313", base: pack)
        var remote = base
        try remote.addItem(note("owner-remote", "Remote note"), toDay: "d-0313", base: pack)
        let key = EditKey("dayOrder", "d-0313").description
        let merged = try OverlayMerge.merge(
            base: base, local: local, remote: remote,
            localStamps: [key: Date(timeIntervalSince1970: 1)], remoteStamps: [key: Date(timeIntervalSince1970: 2)])
        #expect(merged.addedItems.map(\.item.id) == ["owner-local", "owner-remote"])
        let order = apply(merged, to: pack).day(id: "d-0313")?.itemIds ?? []
        #expect(order.contains("owner-local"))
        #expect(order.contains("owner-remote"))
        #expect(order.firstIndex(of: "owner-remote")! < order.firstIndex(of: "owner-local")!)
    }

    @Test func aDeletionOnOneSideIsKept() throws {
        var base = Edits()
        try base.addItem(note("owner-a", "A"), toDay: "d-0313", base: pack)
        var local = base
        try local.deleteItem("owner-a", base: pack)
        var remote = base
        try remote.setTitle("Ueno", ofItem: "i-ueno", base: pack)
        let merged = try OverlayMerge.merge(base: base, local: local, remote: remote)
        let trip = apply(merged, to: pack)
        #expect(trip.items["owner-a"] == nil)
        #expect(trip.items["i-ueno"]?.title == "Ueno")
    }

    @Test func mergeOfIdenticalSidesIsUnchanged() throws {
        var edits = Edits()
        try edits.setTitle("Same", ofItem: "i-ueno", base: pack)
        try edits.addItem(note("owner-x", "X"), toDay: "d-0312", base: pack)
        let merged = try OverlayMerge.merge(base: Edits(), local: edits, remote: edits)
        #expect(merged == edits)
    }

    @Test func stampsRecordOnlyChangedPieces() throws {
        let old = Edits()
        var new = old
        try new.setTitle("T", ofItem: "i-ueno", base: pack)
        var stamps: [String: Date] = [:]
        OverlayMerge.stamp(&stamps, from: old, to: new, at: Date(timeIntervalSince1970: 5))
        #expect(stamps[EditKey("items", "i-ueno", "title").description] == Date(timeIntervalSince1970: 5))
        #expect(stamps.keys.allSatisfy { $0.hasPrefix("items|i-ueno|") })
        let key = EditKey("items", "i-ueno", "title").description
        let combined = OverlayMerge.combine(stamps, [key: Date(timeIntervalSince1970: 9), "x": Date(timeIntervalSince1970: 1)])
        #expect(combined[key] == Date(timeIntervalSince1970: 9))
        #expect(combined.count == stamps.count + 1)
    }

    @Test func packMergeKeepsDocumentsAndPlacesFromBothSides() {
        var local = pack
        local.documents.append(Document(id: "doc-local", kind: .pdf, title: "Local", file: "doc-local.pdf"))
        var remote = pack
        remote.documents.append(Document(id: "doc-remote", kind: .pdf, title: "Remote", file: "doc-remote.pdf"))
        if let index = remote.places.firstIndex(where: { $0.lat == nil }) {
            remote.places[index].lat = 35.0; remote.places[index].lon = 139.0
        }
        let merged = PackMerge.merge(base: pack, local: local, remote: remote)
        #expect(merged.documents.contains { $0.id == "doc-local" })
        #expect(merged.documents.contains { $0.id == "doc-remote" })
        #expect(merged.places.count == pack.places.count)
        #expect(merged.trip.days.map(\.date) == merged.trip.days.map(\.date).sorted())
    }

    @Test func packMergeTakesTheOnlyChangedSide() {
        var remote = pack
        remote.trip.title = "Renamed elsewhere"
        #expect(PackMerge.merge(base: pack, local: pack, remote: remote).trip.title == "Renamed elsewhere")
        #expect(PackMerge.merge(base: pack, local: remote, remote: pack).trip.title == "Renamed elsewhere")
    }
}
