import Foundation
import Testing
@testable import TripCore

/// AR waypoint geometry around a made-up point near Tokyo.
@Suite struct WalkWaypointsTests {
    let origin = JourneyCoordinate(lat: 35.6812, lon: 139.7671)

    func at(_ east: Double, _ north: Double) -> JourneyCoordinate {
        WalkWaypoints.coordinate(at: LocalOffset(east: east, north: north), from: origin)
    }

    @Test func bearingsPointTheRightWay() {
        #expect(abs(WalkWaypoints.bearing(from: origin, to: at(0, 100)) - 0) < 0.5)
        #expect(abs(WalkWaypoints.bearing(from: origin, to: at(100, 0)) - 90) < 0.5)
        #expect(abs(WalkWaypoints.bearing(from: origin, to: at(0, -100)) - 180) < 0.5)
        #expect(abs(WalkWaypoints.bearing(from: origin, to: at(-100, 0)) - 270) < 0.5)
        #expect(abs(WalkWaypoints.bearing(from: origin, to: at(100, 100)) - 45) < 0.5)
    }

    @Test func turnAnglesAreSignedAndWrapped() {
        #expect(WalkWaypoints.turnAngle(from: 0, to: 90) == 90)
        #expect(WalkWaypoints.turnAngle(from: 350, to: 10) == 20)
        #expect(WalkWaypoints.turnAngle(from: 10, to: 350) == -20)
        #expect(WalkWaypoints.turnAngle(from: 90, to: 0) == -90)
    }

    @Test func offsetsRoundTripAndAgreeWithDistance() {
        for (e, n) in [(120.0, -45.0), (-800.0, 600.0), (0.0, 1500.0)] {
            let c = at(e, n)
            let back = WalkWaypoints.offset(of: c, from: origin)
            #expect(abs(back.east - e) < 0.01)
            #expect(abs(back.north - n) < 0.01)
            // The flat offset and the great-circle distance agree to within 0.5 %.
            #expect(abs(back.length - origin.distance(to: c)) < max(0.5, 0.005 * back.length))
        }
    }

    @Test func simplifyKeepsCornersAndDropsJitter() {
        // A straight 100 m east with 1 m jitter, then 100 m north.
        var route: [JourneyCoordinate] = []
        for i in 0...10 { route.append(at(Double(i) * 10, i % 2 == 0 ? 0 : 1)) }
        for i in 1...10 { route.append(at(100, Double(i) * 10)) }
        let simple = WalkWaypoints.simplify(route)
        #expect(simple.count == 3)
        #expect(simple[1].distance(to: at(100, 0)) < 1.5)
    }

    @Test func waypointsAreSpacedAndMarkTurnsAndTheEnd() {
        let route = [at(0, 0), at(100, 0), at(100, 50)]
        let points = WalkWaypoints.waypoints(along: route, spacing: 20)
        // 0, 20, 40, 60, 80, turn at 100, then 120, 140 and the end at 150.
        #expect(points.map(\.kind) == [.path, .path, .path, .path, .path, .turn, .path, .path, .destination])
        #expect(abs(points[5].metersAlong - 100) < 0.5)
        #expect(points[5].coordinate.distance(to: at(100, 0)) < 0.5)
        #expect(abs(points.last!.metersAlong - 150) < 0.5)
        for (a, b) in zip(points, points.dropFirst()) {
            let gap = b.metersAlong - a.metersAlong
            #expect(gap > 7.9 && gap <= 20.5)
        }
    }

    @Test func crowdedPointsBeforeATurnAreDropped() {
        // The turn comes 5 m after a spaced point: that point goes.
        let points = WalkWaypoints.waypoints(along: [at(0, 0), at(45, 0), at(45, 40)], spacing: 20)
        #expect(points.map(\.kind) == [.path, .path, .turn, .path, .destination])
        #expect(abs(points[1].metersAlong - 20) < 0.5)
    }

    @Test func gentleBendsAreNotTurns() {
        let points = WalkWaypoints.waypoints(along: [at(0, 0), at(50, 0), at(100, 10)], spacing: 20)
        #expect(!points.contains { $0.kind == .turn })
        #expect(points.last?.kind == .destination)
    }

    @Test func shortAndEmptyRoutes() {
        #expect(WalkWaypoints.waypoints(along: []).isEmpty)
        #expect(WalkWaypoints.waypoints(along: [origin]).map(\.kind) == [.destination])
        #expect(WalkWaypoints.waypoints(along: [origin, at(5, 0)], spacing: 20).map(\.kind) == [.path, .destination])
    }

    @Test func nextWaypointAdvancesAndNeverGoesBack() {
        let points = WalkWaypoints.waypoints(along: [at(0, 0), at(100, 0)], spacing: 20)
        #expect(points.count == 6)
        // Standing at the start, 3 m to the side: the start is passed, 20 m is next.
        #expect(WalkWaypoints.nextIndex(at: at(0, 3), waypoints: points, current: 0) == 1)
        // Halfway between 40 and 60.
        #expect(WalkWaypoints.nextIndex(at: at(50, 2), waypoints: points, current: 1) == 3)
        // GPS jumps back: the index stays.
        #expect(WalkWaypoints.nextIndex(at: at(10, 0), waypoints: points, current: 3) == 3)
        // At the end, the destination stays the target.
        #expect(WalkWaypoints.nextIndex(at: at(100, 0), waypoints: points, current: 3) == 5)
    }

    @Test func farFromTheRouteOnlyTheRadiusCounts() {
        let points = WalkWaypoints.waypoints(along: [at(0, 0), at(100, 0)], spacing: 20)
        // 200 m south of the start, level with it: nothing is passed yet.
        #expect(WalkWaypoints.nextIndex(at: at(0, -200), waypoints: points, current: 0) == 0)
        #expect(WalkWaypoints.nextIndex(at: at(1, 1), waypoints: points, current: 0) == 1)
    }

    @Test func smootherWeighsFixesByAccuracy() {
        var smoother = PositionSmoother(speedAllowance: 0)
        let t = Date(timeIntervalSince1970: 1_000)
        smoother.add(origin, accuracy: 10, at: t)
        // An equally good fix 10 m east: halfway.
        let mid = smoother.add(at(10, 0), accuracy: 10, at: t.addingTimeInterval(1))
        #expect(abs(WalkWaypoints.offset(of: mid, from: origin).east - 5) < 0.1)
        // A poor fix far away barely moves it.
        let after = smoother.add(at(100, 0), accuracy: 200, at: t.addingTimeInterval(2))
        #expect(WalkWaypoints.offset(of: after, from: origin).east < 7)
        #expect((smoother.accuracy ?? 99) < 10)
    }

    @Test func smootherFollowsAWalker() {
        var smoother = PositionSmoother(speedAllowance: 1.5)
        let t = Date(timeIntervalSince1970: 1_000)
        var last = origin
        for i in 0...30 {
            last = smoother.add(at(Double(i) * 1.4, 0), accuracy: 8, at: t.addingTimeInterval(Double(i)))
        }
        // Walking 1.4 m/s east for 30 s: the estimate lags a little but keeps up.
        let east = WalkWaypoints.offset(of: last, from: origin).east
        #expect(east > 30 && east <= 42.1)
    }
}
