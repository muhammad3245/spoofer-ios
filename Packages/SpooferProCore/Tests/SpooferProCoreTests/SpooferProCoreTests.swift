import XCTest
@testable import SpooferProCore

final class SpooferProCoreTests: XCTestCase {
    func testLocationLinkParserHandlesAllFormats() {
        let gmaps = LocationLinkParser.parse("https://www.google.com/maps/place/Test/@51.0447,-114.0719,17z/data=!3d51.0451!4d-114.0722")
        XCTAssertNotNil(gmaps)
        XCTAssertEqual(gmaps!.latitude, 51.0451, accuracy: 0.0001)
        XCTAssertEqual(gmaps!.longitude, -114.0722, accuracy: 0.0001)

        let apple = LocationLinkParser.parse("https://maps.apple.com/?ll=40.7128,-74.0060&q=NYC")
        XCTAssertNotNil(apple)
        XCTAssertEqual(apple!.latitude, 40.7128, accuracy: 0.0001)

        let raw = LocationLinkParser.parse("35.6762, 139.6503")
        XCTAssertNotNil(raw)
        XCTAssertEqual(raw!.longitude, 139.6503, accuracy: 0.0001)

        let dms = LocationLinkParser.parse(#"48°51'23.8"N 2°21'07.9"E"#)
        XCTAssertNotNil(dms)
        XCTAssertEqual(dms!.latitude, 48.8566, accuracy: 0.001)
    }

    func testSidewalkOffsetMovesLaterallyWithEndTaper() {
        let straight = [
            GeoPoint(latitude: 40.0000, longitude: -74.0000),
            GeoPoint(latitude: 40.0005, longitude: -74.0000),
            GeoPoint(latitude: 40.0010, longitude: -74.0000),
        ]
        let rightCurb = PolylineSmoother.offsetToSidewalk(straight, lateralMeters: 3.8)
        XCTAssertEqual(rightCurb[0].longitude, straight[0].longitude, accuracy: 1e-7)
        XCTAssertGreaterThan(rightCurb[1].longitude, straight[1].longitude)
        XCTAssertEqual(rightCurb[2].longitude, straight[2].longitude, accuracy: 1e-7)
    }

    func testTransitWaitForScheduleHoldsUntilDepartureThenRides() {
        let busStop = TransitStop(
            name: "Downtown Terminal",
            location: GeoPoint(latitude: 40.7500, longitude: -73.9900),
            departureEpochSec: 1_000_060
        )
        let destStop = TransitStop(
            name: "Midtown",
            location: GeoPoint(latitude: 40.7580, longitude: -73.9850),
            arrivalEpochSec: 1_000_360
        )
        let busLeg = TransitLeg(
            mode: .bus,
            lineShortName: "M7",
            durationSeconds: 300,
            startEpochSec: 1_000_060,
            endEpochSec: 1_000_360,
            boardingStop: busStop,
            alightingStop: destStop,
            polyline: [busStop.location, destStop.location]
        )
        let itinerary = TransitItinerary(
            id: "t1",
            source: "Transitous",
            durationSeconds: 300,
            distanceMeters: 950,
            transfers: 0,
            startEpochSec: 1_000_060,
            endEpochSec: 1_000_360,
            legs: [busLeg]
        )

        let engine = TransitSimulationEngine()
        engine.initialize(selectedItinerary: itinerary, mode: .waitForSchedule, currentEpochSec: 1_000_000)

        // First ticks simulate entering Downtown Terminal stairs while departure wait is armed
        let entryTick = engine.tick(deltaMs: 1000)
        XCTAssertNotNil(entryTick)
        XCTAssertEqual(entryTick?.playbackState.stairPhase, .ascending)
        XCTAssertTrue(entryTick?.playbackState.isWaitingForDeparture == true)

        // Once on the platform, it holds at 0 m/s counting down until scheduled departure
        var waitingTick = entryTick
        for _ in 0..<8 {
            waitingTick = engine.tick(deltaMs: 1000)
        }
        XCTAssertNotNil(waitingTick)
        XCTAssertTrue(waitingTick!.playbackState.isWaitingForDeparture)
        XCTAssertGreaterThan(waitingTick!.playbackState.waitRemainingSeconds, 40)
        XCTAssertEqual(waitingTick!.speedMps, 0.0)
    }

    func testTransitStartEarlyBoardTriggersTransferAdapt() {
        let stopA = TransitStop(name: "A", location: GeoPoint(latitude: 40.70, longitude: -74.00), departureEpochSec: 2_000_120)
        let stopB = TransitStop(name: "B", location: GeoPoint(latitude: 40.71, longitude: -74.00), arrivalEpochSec: 2_000_240)
        let stopC = TransitStop(name: "C", location: GeoPoint(latitude: 40.72, longitude: -74.00), arrivalEpochSec: 2_000_400)

        let leg1 = TransitLeg(mode: .bus, lineShortName: "1", durationSeconds: 120, boardingStop: stopA, alightingStop: stopB, polyline: [stopA.location, stopB.location])
        let leg2 = TransitLeg(mode: .rail, lineShortName: "R", durationSeconds: 160, boardingStop: stopB, alightingStop: stopC, polyline: [stopB.location, stopC.location])
        let itinerary = TransitItinerary(id: "t2", source: "Catenary", durationSeconds: 280, distanceMeters: 2200, transfers: 1, startEpochSec: 2_000_120, endEpochSec: 2_000_400, legs: [leg1, leg2])

        let engine = TransitSimulationEngine()
        engine.initialize(selectedItinerary: itinerary, mode: .startEarlyAdapt, currentEpochSec: 2_000_000)

        let holdTick = engine.tick(deltaMs: 500)
        XCTAssertTrue(holdTick?.playbackState.isAwaitingBoardTap == true)

        engine.confirmBoardVehicle()
        let adapt = engine.consumeTransferAdaptRequest()
        XCTAssertNotNil(adapt)
        XCTAssertEqual(adapt?.afterLegIndex, 0)
    }

    func testVersionComparatorForTestBuilds() {
        XCTAssertTrue(UpdateVersionComparator.isNewer(localVersion: "1.0.0-test.1", remoteTag: "v1.0.0-test.2"))
        XCTAssertTrue(UpdateVersionComparator.isNewer(localVersion: "1.0.0-test.2", remoteTag: "v1.0.0"))
        XCTAssertFalse(UpdateVersionComparator.isNewer(localVersion: "1.0.0", remoteTag: "v1.0.0-test.3"))
        XCTAssertTrue(UpdateVersionComparator.isNewer(localVersion: "1.0.0", remoteTag: "v1.0.1"))
    }
}
