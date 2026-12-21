import Foundation
import Testing
@testable import TripCore

/// AR walk geometry and decisions, around a point in central Mumbai (where Geo AR is not
/// offered, so compass mode is what runs).
@Suite struct ARWalkPlanTests {
    let origin = JourneyCoordinate(lat: 18.9402, lon: 72.8356)

    func at(_ east: Double, _ north: Double) -> JourneyCoordinate {
        WalkWaypoints.coordinate(at: LocalOffset(east: east, north: north), from: origin)
    }

    // MARK: World coordinates

    @Test func worldPointsAreEastAndSouth() {
        let north = ARWalkPlan.worldPoint(of: at(0, 100), origin: origin)
        #expect(abs(north.x) < 0.01 && abs(north.z + 100) < 0.01)
        let east = ARWalkPlan.worldPoint(of: at(50, 0), origin: origin)
        #expect(abs(east.x - 50) < 0.01 && abs(east.z) < 0.01)
        let southWest = ARWalkPlan.worldPoint(of: at(-30, -40), origin: origin)
        #expect(abs(southWest.x + 30) < 0.01 && abs(southWest.z - 40) < 0.01)
    }

    @Test func worldOriginUndoesTheCameraOffset() {
        // The camera walked 20 m east and 10 m north of the origin; the person's fix is there.
        let camera = ARGroundPoint(x: 20, z: -10)
        let person = at(20, 10)
        let found = ARWalkPlan.worldOrigin(person: person, camera: camera)
        #expect(found.distance(to: origin) < 0.05)
        // And a waypoint then lands where it should relative to the camera.
        let waypoint = ARWalkPlan.worldPoint(of: at(20, 60), origin: found)
        #expect(abs(waypoint.x - 20) < 0.05)
        #expect(abs(waypoint.z + 60) < 0.05)
    }

    @Test func clampingKeepsTheDirection() {
        let camera = ARGroundPoint(x: 5, z: 5)
        let far = ARGroundPoint(x: 5 + 300, z: 5 - 400)
        let clamped = ARWalkPlan.clamped(far, from: camera, maxDistance: 120)
        #expect(abs(ARGroundPoint(x: clamped.x - camera.x, z: clamped.z - camera.z).length - 120) < 0.001)
        #expect(abs((clamped.x - camera.x) / (clamped.z - camera.z) - (300.0 / -400.0)) < 1e-9)
        let near = ARGroundPoint(x: 10, z: 10)
        #expect(ARWalkPlan.clamped(near, from: camera, maxDistance: 120) == near)
    }

    @Test func bearingsOfWorldDirections() {
        #expect(ARWalkPlan.bearing(ofDirectionX: 0, z: -1) == 0)
        #expect(ARWalkPlan.bearing(ofDirectionX: 1, z: 0) == 90)
        #expect(ARWalkPlan.bearing(ofDirectionX: 0, z: 1) == 180)
        #expect(ARWalkPlan.bearing(ofDirectionX: -1, z: 0) == 270)
        #expect(ARWalkPlan.bearing(ofDirectionX: 0, z: 0) == nil)
        #expect(ARWalkPlan.compassPoint(0) == "N")
        #expect(ARWalkPlan.compassPoint(44) == "NE")
        #expect(ARWalkPlan.compassPoint(359) == "N")
        #expect(ARWalkPlan.compassPoint(-90) == "W")
        #expect(ARWalkPlan.compassPoint(200) == "S")
    }

    // MARK: Route plan

    @Test func onTheRouteKeepsIt() {
        let base = [at(0, 0), at(0, 200), at(150, 200)]
        let route = ARWalkPlan.plan(base: base, destination: at(150, 200), here: at(5, 30), hereAccuracy: 8)
        #expect(route.points == base)
        #expect(route.joinedMeters == nil)
    }

    @Test func offTheRouteStartsFromThePerson() {
        // 300 m west of the north-going first stretch, level with its 120 m mark.
        let base = [at(0, 0), at(0, 200), at(150, 200)]
        let here = at(-300, 120)
        let route = ARWalkPlan.plan(base: base, destination: at(150, 200), here: here, hereAccuracy: 10)
        #expect(route.points.first == here)
        #expect(abs((route.joinedMeters ?? 0) - 300) < 1)
        #expect(route.points[1].distance(to: at(0, 120)) < 1)
        #expect(route.points.last == at(150, 200))
        #expect(route.points.count == 4)
    }

    @Test func aVagueFixDoesNotReshapeTheRoute() {
        let base = [at(0, 0), at(0, 200)]
        let route = ARWalkPlan.plan(base: base, destination: at(0, 200), here: at(-500, 0), hereAccuracy: 1500)
        #expect(route.points == base)
        #expect(route.joinedMeters == nil)
    }

    @Test func noStartBecomesAStraightLineFromThePerson() {
        let destination = at(400, 300)
        let here = at(0, 0)
        #expect(ARWalkPlan.plan(base: [destination], destination: destination, here: here, hereAccuracy: 12).points
                == [here, destination])
        #expect(ARWalkPlan.plan(base: [destination], destination: destination, here: nil, hereAccuracy: nil).points
                == [destination])
    }

    @Test func joinPastTheEndGoesStraightToTheDestination() {
        let base = [at(0, 0), at(0, 100)]
        let here = at(0, 400)
        let route = ARWalkPlan.join(base, from: here)
        #expect(route.points == [here, at(0, 100)])
        #expect(abs((route.joinedMeters ?? 0) - 300) < 1)
        // And the joined route cuts into waypoints that start at the person.
        let waypoints = WalkWaypoints.waypoints(along: route.points)
        #expect(waypoints.first?.coordinate == here)
        #expect(waypoints.last?.kind == .destination)
    }

    // MARK: Tracking mode

    @Test func trackingChoiceFallsBackToCompass() {
        #expect(ARWalkPlan.trackingChoice(deviceSupportsGeo: false, hasFix: true, availableHere: true) == .compass(.deviceUnsupported))
        #expect(ARWalkPlan.trackingChoice(deviceSupportsGeo: true, hasFix: false, availableHere: nil) == .compass(.noLocation))
        #expect(ARWalkPlan.trackingChoice(deviceSupportsGeo: true, hasFix: true, availableHere: nil) == .compass(.checking))
        // Mumbai: ARKit answers "not available here".
        #expect(ARWalkPlan.trackingChoice(deviceSupportsGeo: true, hasFix: true, availableHere: false) == .compass(.unavailableHere))
        #expect(ARWalkPlan.trackingChoice(deviceSupportsGeo: true, hasFix: true, availableHere: true) == .geo)
    }

    // MARK: Status stages

    @Test func freshStartWaitsOnEveryStage() {
        let status = ARWalkStatus()
        #expect(status.stages.map(\.kind) == ARWalkStage.Kind.allCases)
        #expect(status.firstProblem?.kind == .location)
    }

    @Test func compassWalkWithoutGeoARReportsEachStage() {
        var status = ARWalkStatus()
        status.location = .precise
        status.fixAccuracy = 6
        status.headingAccuracy = 12
        status.cameraBearing = 92
        status.route = .straightLine
        status.routeMeters = 850
        status.mode = .compass(.unavailableHere)
        status.tracking = .normal
        status.waypointCount = 40
        status.placed = 6
        status.nextDistance = 18
        status.nextBearing = 80
        let byKind = Dictionary(uniqueKeysWithValues: status.stages.map { ($0.kind, $0) })
        #expect(byKind[.position]?.text == "GPS ±6 m")
        #expect(byKind[.heading]?.text == "Compass ±12° · facing E 92°")
        #expect(byKind[.route]?.state == .warning)
        #expect(byKind[.mode]?.text == "Compass AR (Apple offers no Geo AR here)")
        #expect(byKind[.arrows]?.text == "6 arrows placed · next 20 m E")
        #expect(status.firstProblem?.kind == .route)
    }

    @Test func stagesNameWhereItStopped() {
        var status = ARWalkStatus()
        status.location = .approximate
        #expect(status.firstProblem?.state == .warning)
        #expect(status.firstProblem?.kind == .location)

        status.location = .precise
        status.elapsed = 20
        #expect(status.firstProblem?.text == "No GPS fix after 20 s: go outside")

        status.fixAccuracy = 9
        status.headingAccuracy = -1
        #expect(status.firstProblem?.kind == .heading)

        status.headingAccuracy = 10
        status.route = .appleMaps
        status.mode = .compass(.unavailableHere)
        status.tracking = .failed("Camera unavailable")
        #expect(status.firstProblem?.state == .failed)
        #expect(status.firstProblem?.kind == .tracking)

        status.tracking = .limited("too dark")
        status.waypointCount = 10
        let arrows = status.stages.first { $0.kind == .arrows }
        #expect(arrows?.text == "Arrows wait for camera tracking")
    }
}
