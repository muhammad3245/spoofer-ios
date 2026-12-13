import Foundation

public struct TransitTickResult: Equatable, Sendable {
    public var position: GeoPoint
    public var bearing: Double
    public var speedMps: Double
    public var totalDistanceTraveled: Double
    public var remainingDistance: Double
    public var arrived: Bool
    public var playbackState: TransitPlaybackState

    public init(
        position: GeoPoint,
        bearing: Double,
        speedMps: Double,
        totalDistanceTraveled: Double,
        remainingDistance: Double,
        arrived: Bool,
        playbackState: TransitPlaybackState
    ) {
        self.position = position
        self.bearing = bearing
        self.speedMps = speedMps
        self.totalDistanceTraveled = totalDistanceTraveled
        self.remainingDistance = remainingDistance
        self.arrived = arrived
        self.playbackState = playbackState
    }
}

public struct TransferAdaptRequest: Equatable, Sendable {
    public var afterLegIndex: Int
    public var transferPoint: GeoPoint
    public var finalDestination: GeoPoint
    public var estimatedArrivalEpochSec: Int64
}

public struct WaitPollingTarget: Equatable, Sendable {
    public var legIndex: Int
    public var tripId: String?
    public var stopIdOrCode: String?
    public var lineShortName: String?
}

public final class TransitSimulationEngine {
    private var itinerary: TransitItinerary?
    private var legs: [TransitLeg] = []
    private var legDistances: [Double] = []
    private var totalRouteDistance: Double = 0.0

    private var currentLegIdx = 0
    private var currentPointIdx = 0
    private var progressInSegment = 0.0
    private var dwellRemainingMs: Int = 0
    private var visitedIntermediateStops = Set<Int>()
    private var lastBearing: Double = 0.0
    private var distanceTraveled: Double = 0.0
    private var speedMultiplier: Double = 1.0

    private var timingMode: TransitTimingMode = .waitForSchedule
    private var simClockEpochSec: Double = 0.0
    private var holdingAtOriginUntilEpoch: Int64?
    private var waitingForDepartureEpoch: Int64?
    private var awaitingManualBoard = false
    private var pendingTransferAdaptFromLeg: Int?
    private var pendingLiveDelaySec: Int64 = 0
    private var adaptedDepartureByLeg: [Int: Int64] = [:]
    private var adaptedDelayMinByLeg: [Int: Int] = [:]

    private var baseAltitudeMeters: Double = 350.0
    private var currentVerticalOffsetMeters: Double = 0.0
    private var stairPhase: StairPhase = .none
    private var stairRemainingMs: Int = 0
    private var stairTotalMs: Int = 0
    private var stairStartOffsetMeters: Double = 0.0
    private var stairTargetOffsetMeters: Double = 0.0
    private var stepPhaseRad: Double = 0.0
    private var walkWavePhaseRad: Double = 0.0

    public init() {}

    public var totalDistance: Double { totalRouteDistance }
    public var remainingDistance: Double { max(0.0, totalRouteDistance - distanceTraveled) }

    public func initialize(
        selectedItinerary: TransitItinerary,
        multiplier: Double = 1.0,
        mode: TransitTimingMode = .waitForSchedule,
        currentEpochSec: Int64 = Int64(Date().timeIntervalSince1970),
        defaultAltitudeMeters: Double = 350.0
    ) {
        itinerary = selectedItinerary
        var filtered = selectedItinerary.legs.filter { $0.polyline.count >= 2 }
        if filtered.isEmpty {
            var fallbackPts = selectedItinerary.legs.flatMap { $0.polyline }
            if fallbackPts.count < 2 {
                fallbackPts = [
                    selectedItinerary.legs.first?.boardingStop?.location,
                    selectedItinerary.legs.last?.alightingStop?.location
                ].compactMap { $0 }
            }
            if fallbackPts.count >= 2 {
                filtered = [
                    TransitLeg(
                        mode: .bus,
                        durationSeconds: max(60, selectedItinerary.durationSeconds),
                        distanceMeters: selectedItinerary.distanceMeters,
                        polyline: fallbackPts
                    )
                ]
            }
        }

        legs = filtered
        legDistances = legs.map { GeoMath.totalDistance($0.polyline) }
        totalRouteDistance = legDistances.reduce(0.0, +)
        currentLegIdx = 0
        currentPointIdx = 0
        progressInSegment = 0.0
        dwellRemainingMs = 0
        visitedIntermediateStops.removeAll()
        lastBearing = 0.0
        distanceTraveled = 0.0
        speedMultiplier = min(20.0, max(1.0, multiplier))
        timingMode = mode
        simClockEpochSec = Double(currentEpochSec)
        holdingAtOriginUntilEpoch = nil
        waitingForDepartureEpoch = nil
        awaitingManualBoard = false
        pendingTransferAdaptFromLeg = nil
        pendingLiveDelaySec = 0
        adaptedDepartureByLeg.removeAll()
        adaptedDelayMinByLeg.removeAll()

        baseAltitudeMeters = legs.first?.elevations.first ?? defaultAltitudeMeters
        currentVerticalOffsetMeters = 0.0
        stairPhase = .none
        stairRemainingMs = 0
        stairTotalMs = 0
        stairStartOffsetMeters = 0.0
        stairTargetOffsetMeters = 0.0
        stepPhaseRad = 0.0
        walkWavePhaseRad = 0.0

        if mode == .waitAtOriginUntilLeave {
            let firstTransitIdx = legs.firstIndex(where: { $0.mode.isTransit })
            let walkBeforeSec: Int64 = if let firstTransitIdx, firstTransitIdx > 0 {
                legs.prefix(firstTransitIdx).reduce(0) { $0 + Int64(max(30, $1.durationSeconds)) }
            } else {
                0
            }
            let firstTransitDep = firstTransitIdx.flatMap { rawDepartureEpoch(legs[$0]) }
            let leaveTarget: Int64? = selectedItinerary.startEpochSec > 0
                ? selectedItinerary.startEpochSec
                : firstTransitDep.map { $0 - walkBeforeSec - 60 }
            if let leaveTarget, leaveTarget > currentEpochSec {
                holdingAtOriginUntilEpoch = leaveTarget
            }
        }

        if holdingAtOriginUntilEpoch == nil, let firstLeg = legs.first, firstLeg.mode.isTransit {
            prepareLegEntry(nextLegIndex: 0)
        }
    }

    public func updateSpeedMultiplier(_ multiplier: Double) {
        speedMultiplier = min(20.0, max(1.0, multiplier))
    }

    public func updateTimingMode(_ newMode: TransitTimingMode) {
        guard timingMode != newMode else { return }
        timingMode = newMode
        if newMode != .waitAtOriginUntilLeave {
            holdingAtOriginUntilEpoch = nil
        }
        guard currentLegIdx < legs.count else { return }
        let leg = legs[currentLegIdx]
        if newMode == .startEarlyAdapt {
            if waitingForDepartureEpoch != nil {
                waitingForDepartureEpoch = nil
                awaitingManualBoard = true
            }
        } else {
            let rawDep = adaptedDepartureByLeg[currentLegIdx] ?? rawDepartureEpoch(leg)
            if leg.mode.isTransit && currentPointIdx == 0 && progressInSegment == 0.0 {
                awaitingManualBoard = false
                if let rawDep, rawDep > Int64(simClockEpochSec) {
                    waitingForDepartureEpoch = rawDep
                }
            }
        }
    }

    public func confirmBoardVehicle() {
        if holdingAtOriginUntilEpoch != nil {
            holdingAtOriginUntilEpoch = nil
            return
        }
        guard currentLegIdx < legs.count else { return }
        awaitingManualBoard = false
        waitingForDepartureEpoch = nil
        pendingLiveDelaySec = 0
        dwellRemainingMs = 1500
        if legs.dropFirst(currentLegIdx + 1).contains(where: { $0.mode.isTransit }) {
            pendingTransferAdaptFromLeg = currentLegIdx
        }
    }

    public func consumeTransferAdaptRequest() -> TransferAdaptRequest? {
        guard let legIdx = pendingTransferAdaptFromLeg else { return nil }
        pendingTransferAdaptFromLeg = nil
        guard legIdx < legs.count else { return nil }
        let currentLeg = legs[legIdx]
        let remainingLegs = legs.dropFirst(legIdx + 1)
        guard remainingLegs.contains(where: { $0.mode.isTransit }) else { return nil }
        guard let transferLoc = currentLeg.alightingStop?.location ?? currentLeg.polyline.last,
              let finalDest = legs.last?.alightingStop?.location ?? legs.last?.polyline.last else {
            return nil
        }
        let eta = Int64(simClockEpochSec) + Int64(computeEffectiveDurationSeconds(currentLeg))
        return TransferAdaptRequest(
            afterLegIndex: legIdx,
            transferPoint: transferLoc,
            finalDestination: finalDest,
            estimatedArrivalEpochSec: eta
        )
    }

    public func replaceRemainingTransitLegs(afterLegIndex: Int, newTailLegs: [TransitLeg]) {
        guard afterLegIndex == currentLegIdx, !newTailLegs.isEmpty else { return }
        let kept = Array(legs.prefix(afterLegIndex + 1))
        let validTail = newTailLegs.filter { $0.polyline.count >= 2 }
        guard !validTail.isEmpty else { return }
        legs = kept + validTail
        legDistances = legs.map { GeoMath.totalDistance($0.polyline) }
        totalRouteDistance = legDistances.reduce(0.0, +)
        for key in adaptedDepartureByLeg.keys where key > afterLegIndex {
            adaptedDepartureByLeg.removeValue(forKey: key)
        }
        for key in adaptedDelayMinByLeg.keys where key > afterLegIndex {
            adaptedDelayMinByLeg.removeValue(forKey: key)
        }
    }

    public func applyScheduleUpdate(legIndex: Int, updatedDepartureEpochSec: Int64, delayMinutes: Int) {
        guard legIndex >= 0, legIndex < legs.count else { return }
        let leg = legs[legIndex]
        let prevDep = adaptedDepartureByLeg[legIndex] ?? rawDepartureEpoch(leg) ?? updatedDepartureEpochSec
        let delayDelta = max(0, updatedDepartureEpochSec - prevDep)
        adaptedDepartureByLeg[legIndex] = updatedDepartureEpochSec
        adaptedDelayMinByLeg[legIndex] = delayMinutes

        if legIndex == currentLegIdx {
            if timingMode == .waitForSchedule && waitingForDepartureEpoch != nil {
                waitingForDepartureEpoch = updatedDepartureEpochSec
            } else if timingMode == .startEarlyAdapt && delayDelta > 0 && currentPointIdx == 0 && progressInSegment < 1.0 {
                pendingLiveDelaySec += min(600, delayDelta)
            }
        }
    }

    public func currentWaitPollingTarget() -> WaitPollingTarget? {
        guard currentLegIdx < legs.count else { return nil }
        let leg = legs[currentLegIdx]
        guard leg.mode.isTransit else { return nil }
        guard waitingForDepartureEpoch != nil || pendingLiveDelaySec > 0 else { return nil }
        let stopLookup = leg.boardingStop?.stopId ?? leg.boardingStop?.code
        return WaitPollingTarget(
            legIndex: currentLegIdx,
            tripId: leg.tripId,
            stopIdOrCode: stopLookup,
            lineShortName: leg.lineShortName
        )
    }

    public func reverseAndRestart() {
        guard !legs.isEmpty else { return }
        legs = legs.reversed().map { leg in
            var copy = leg
            copy.polyline = Array(leg.polyline.reversed())
            copy.elevations = Array(leg.elevations.reversed())
            copy.boardingStop = leg.alightingStop
            copy.alightingStop = leg.boardingStop
            return copy
        }
        legDistances = legs.map { GeoMath.totalDistance($0.polyline) }
        currentLegIdx = 0
        currentPointIdx = 0
        progressInSegment = 0.0
        dwellRemainingMs = 0
        waitingForDepartureEpoch = nil
        awaitingManualBoard = false
        pendingTransferAdaptFromLeg = nil
        pendingLiveDelaySec = 0
        stairPhase = .none
        stairRemainingMs = 0
        currentVerticalOffsetMeters = 0.0
        visitedIntermediateStops.removeAll()
        distanceTraveled = 0.0
    }

    public func tick(deltaMs: Int = 500) -> TransitTickResult? {
        guard !legs.isEmpty, currentLegIdx < legs.count else { return nil }

        let simDeltaMs = max(deltaMs, Int(Double(deltaMs) * speedMultiplier))
        let simDeltaSec = Double(simDeltaMs) / 1000.0
        simClockEpochSec += simDeltaSec
        stepPhaseRad += simDeltaSec * 5.6
        walkWavePhaseRad += simDeltaSec * 0.42

        let leg = legs[currentLegIdx]
        let pts = leg.polyline
        guard pts.count >= 2 else {
            advanceToNextLeg()
            return tick(deltaMs: deltaMs)
        }

        if let originHoldTarget = holdingAtOriginUntilEpoch {
            let remHold = originHoldTarget - Int64(simClockEpochSec)
            if remHold > 0 {
                let startAlt = sampleElevation(leg: leg, pointIndex: 0, fraction: 0.0)
                return TransitTickResult(
                    position: pts[0],
                    bearing: lastBearing,
                    speedMps: 0.0,
                    totalDistanceTraveled: distanceTraveled,
                    remainingDistance: remainingDistance,
                    arrived: false,
                    playbackState: buildState(
                        leg: leg,
                        isDwelling: true,
                        waitRemainingSec: remHold,
                        isHoldingAtOriginOverride: true,
                        scheduledDepEpoch: originHoldTarget,
                        altitudeMeters: startAlt
                    )
                )
            } else {
                holdingAtOriginUntilEpoch = nil
                if leg.mode.isTransit {
                    prepareLegEntry(nextLegIndex: currentLegIdx)
                }
            }
        }

        let currentPos: GeoPoint
        if currentPointIdx < pts.count - 1 {
            let segLen = GeoMath.distanceMeters(from: pts[currentPointIdx], to: pts[currentPointIdx + 1])
            let frac = segLen > 0.01 ? min(1.0, max(0.0, progressInSegment / segLen)) : 0.0
            currentPos = GeoMath.interpolate(from: pts[currentPointIdx], to: pts[currentPointIdx + 1], fraction: frac)
        } else {
            currentPos = pts[pts.count - 1]
        }
        let groundAlt = sampleElevation(leg: leg, pointIndex: currentPointIdx, fraction: 0.0)

        // 1. Station/terminal stairs
        if stairRemainingMs > 0 {
            stairRemainingMs = max(0, stairRemainingMs - simDeltaMs)
            let progress = stairTotalMs > 0
                ? min(1.0, max(0.0, Double(stairTotalMs - stairRemainingMs) / Double(stairTotalMs)))
                : 1.0
            let stepOsc = stairRemainingMs > 0 ? sin(stepPhaseRad) * 0.08 : 0.0
            currentVerticalOffsetMeters = stairStartOffsetMeters + (stairTargetOffsetMeters - stairStartOffsetMeters) * progress + stepOsc
            let stairPos = computeStairCreepPosition(anchor: currentPos, pts: pts, progress: progress)
            let altNow = groundAlt + currentVerticalOffsetMeters
            let activeStairPhase = stairPhase
            if stairRemainingMs == 0 {
                currentVerticalOffsetMeters = stairTargetOffsetMeters
                stairPhase = .none
            }
            return TransitTickResult(
                position: stairPos,
                bearing: lastBearing,
                speedMps: 0.55 * speedMultiplier,
                totalDistanceTraveled: distanceTraveled,
                remainingDistance: remainingDistance,
                arrived: false,
                playbackState: buildState(
                    leg: leg,
                    isDwelling: false,
                    stairPhaseOverride: activeStairPhase,
                    altitudeMeters: altNow
                )
            )
        }

        // 2. Manual Start Bus/Train hold
        if awaitingManualBoard {
            return TransitTickResult(
                position: currentPos,
                bearing: lastBearing,
                speedMps: 0.0,
                totalDistanceTraveled: distanceTraveled,
                remainingDistance: remainingDistance,
                arrived: false,
                playbackState: buildState(
                    leg: leg,
                    isDwelling: true,
                    awaitingManualBoardOverride: true,
                    altitudeMeters: groundAlt + currentVerticalOffsetMeters
                )
            )
        }

        // 3. Wait for schedule
        if let activeWaitTarget = waitingForDepartureEpoch {
            let remWaitSec = activeWaitTarget - Int64(simClockEpochSec)
            if remWaitSec > 0 {
                return TransitTickResult(
                    position: currentPos,
                    bearing: lastBearing,
                    speedMps: 0.0,
                    totalDistanceTraveled: distanceTraveled,
                    remainingDistance: remainingDistance,
                    arrived: false,
                    playbackState: buildState(
                        leg: leg,
                        isDwelling: true,
                        waitRemainingSec: remWaitSec,
                        scheduledDepEpoch: activeWaitTarget,
                        altitudeMeters: groundAlt + currentVerticalOffsetMeters
                    )
                )
            } else {
                waitingForDepartureEpoch = nil
                dwellRemainingMs = max(dwellRemainingMs, 6000)
            }
        }

        if pendingLiveDelaySec > 0 {
            let delayMs = Int(pendingLiveDelaySec * 1000)
            let remaining = max(0, delayMs - simDeltaMs)
            pendingLiveDelaySec = Int64(remaining / 1000)
            if pendingLiveDelaySec > 0 {
                return TransitTickResult(
                    position: currentPos,
                    bearing: lastBearing,
                    speedMps: 0.0,
                    totalDistanceTraveled: distanceTraveled,
                    remainingDistance: remainingDistance,
                    arrived: false,
                    playbackState: buildState(
                        leg: leg,
                        isDwelling: true,
                        waitRemainingSec: pendingLiveDelaySec,
                        scheduledDepEpoch: Int64(simClockEpochSec) + pendingLiveDelaySec,
                        altitudeMeters: groundAlt + currentVerticalOffsetMeters
                    )
                )
            }
        }

        // 4. Dwell pause
        if dwellRemainingMs > 0 {
            dwellRemainingMs = max(0, dwellRemainingMs - simDeltaMs)
            return TransitTickResult(
                position: currentPos,
                bearing: lastBearing,
                speedMps: 0.0,
                totalDistanceTraveled: distanceTraveled,
                remainingDistance: remainingDistance,
                arrived: false,
                playbackState: buildState(
                    leg: leg,
                    isDwelling: true,
                    altitudeMeters: groundAlt + currentVerticalOffsetMeters
                )
            )
        }

        // 5. Advance along polyline
        let legDist = currentLegIdx < legDistances.count ? legDistances[currentLegIdx] : 0.0
        let legDurSec = Double(computeEffectiveDurationSeconds(leg))
        let (slopeScale, walkSlopePhase) = walkSlopeInfo(leg: leg, pointIndex: currentPointIdx)
        let baseSpeedMps: Double
        if leg.mode == .walk {
            let paceWave = 1.0 + 0.09 * sin(walkWavePhaseRad) + 0.04 * sin(walkWavePhaseRad * 2.3)
            baseSpeedMps = min(1.8, max(1.1, legDist / legDurSec)) * slopeScale * paceWave
        } else {
            baseSpeedMps = min(35.0, max(4.0, legDist / legDurSec))
        }

        let effectiveSpeedMps = baseSpeedMps * speedMultiplier
        var remainingMeters = effectiveSpeedMps * (Double(deltaMs) / 1000.0)

        while remainingMeters > 0 && currentPointIdx < pts.count - 1 {
            let segStart = pts[currentPointIdx]
            let segEnd = pts[currentPointIdx + 1]
            let segLen = GeoMath.distanceMeters(from: segStart, to: segEnd)
            if segLen < 0.05 {
                currentPointIdx += 1
                progressInSegment = 0.0
                continue
            }
            let remInSeg = segLen - progressInSegment
            if remainingMeters < remInSeg {
                progressInSegment += remainingMeters
                distanceTraveled += remainingMeters
                let frac = min(1.0, max(0.0, progressInSegment / segLen))
                let pos = GeoMath.interpolate(from: segStart, to: segEnd, fraction: frac)
                lastBearing = GeoMath.bearingDegrees(from: segStart, to: segEnd)
                let segAlt = sampleElevation(leg: leg, pointIndex: currentPointIdx, fraction: frac) + currentVerticalOffsetMeters
                let bob: Double = if walkSlopePhase != .none {
                    sin(stepPhaseRad) * 0.07
                } else if leg.mode == .walk {
                    sin(stepPhaseRad) * 0.025
                } else {
                    0.0
                }

                if leg.mode.isTransit && !leg.intermediateStops.isEmpty {
                    for (stopIdx, stop) in leg.intermediateStops.enumerated() {
                        if !visitedIntermediateStops.contains(stopIdx),
                           GeoMath.distanceMeters(from: pos, to: stop.location) <= 45.0 {
                            visitedIntermediateStops.insert(stopIdx)
                            let stopDwellSec: Int64
                            if let arr = stop.arrivalEpochSec, let dep = stop.departureEpochSec, dep > arr {
                                stopDwellSec = min(90, max(4, dep - arr))
                            } else {
                                stopDwellSec = (leg.mode == .rail || leg.mode == .subway) ? 8 : 4
                            }
                            dwellRemainingMs = Int(stopDwellSec * 1000)
                            return TransitTickResult(
                                position: stop.location,
                                bearing: lastBearing,
                                speedMps: 0.0,
                                totalDistanceTraveled: distanceTraveled,
                                remainingDistance: remainingDistance,
                                arrived: false,
                                playbackState: buildState(
                                    leg: leg,
                                    isDwelling: true,
                                    currentStopOverride: stop.name,
                                    altitudeMeters: segAlt
                                )
                            )
                        }
                    }
                }

                return TransitTickResult(
                    position: pos,
                    bearing: lastBearing,
                    speedMps: effectiveSpeedMps,
                    totalDistanceTraveled: distanceTraveled,
                    remainingDistance: remainingDistance,
                    arrived: false,
                    playbackState: buildState(
                        leg: leg,
                        isDwelling: false,
                        stairPhaseOverride: walkSlopePhase,
                        altitudeMeters: segAlt + bob
                    )
                )
            } else {
                remainingMeters -= remInSeg
                distanceTraveled += remInSeg
                currentPointIdx += 1
                progressInSegment = 0.0
            }
        }

        let endPos = pts[pts.count - 1]
        if currentLegIdx < legs.count - 1 {
            advanceToNextLeg()
            let nextLeg = legs[currentLegIdx]
            let remWait = waitingForDepartureEpoch.map { max(0, $0 - Int64(simClockEpochSec)) } ?? 0
            return TransitTickResult(
                position: endPos,
                bearing: lastBearing,
                speedMps: 0.0,
                totalDistanceTraveled: distanceTraveled,
                remainingDistance: remainingDistance,
                arrived: false,
                playbackState: buildState(
                    leg: nextLeg,
                    isDwelling: dwellRemainingMs > 0 || waitingForDepartureEpoch != nil,
                    waitRemainingSec: remWait,
                    scheduledDepEpoch: waitingForDepartureEpoch,
                    stairPhaseOverride: stairPhase,
                    altitudeMeters: sampleElevation(leg: leg, pointIndex: pts.count - 1, fraction: 0.0) + currentVerticalOffsetMeters
                )
            )
        }

        if abs(currentVerticalOffsetMeters) >= 1.0 && stairRemainingMs == 0 {
            triggerStairTransition(targetOffset: 0.0)
            if stairRemainingMs > 0 {
                return TransitTickResult(
                    position: endPos,
                    bearing: lastBearing,
                    speedMps: 0.5,
                    totalDistanceTraveled: totalRouteDistance,
                    remainingDistance: 0.0,
                    arrived: false,
                    playbackState: buildState(
                        leg: leg,
                        isDwelling: false,
                        stairPhaseOverride: stairPhase,
                        altitudeMeters: sampleElevation(leg: leg, pointIndex: pts.count - 1, fraction: 0.0) + currentVerticalOffsetMeters
                    )
                )
            }
        }

        return TransitTickResult(
            position: endPos,
            bearing: lastBearing,
            speedMps: 0.0,
            totalDistanceTraveled: totalRouteDistance,
            remainingDistance: 0.0,
            arrived: true,
            playbackState: buildState(
                leg: leg,
                isDwelling: false,
                altitudeMeters: sampleElevation(leg: leg, pointIndex: pts.count - 1, fraction: 0.0)
            )
        )
    }

    private func advanceToNextLeg() {
        currentLegIdx += 1
        currentPointIdx = 0
        progressInSegment = 0.0
        visitedIntermediateStops.removeAll()
        if currentLegIdx < legs.count {
            prepareLegEntry(nextLegIndex: currentLegIdx)
        }
    }

    private func prepareLegEntry(nextLegIndex: Int) {
        let nextLeg = legs[nextLegIndex]
        triggerStairTransition(targetOffset: stationPlatformOffsetMeters(nextLeg))

        if nextLeg.mode.isTransit {
            let rawDep = adaptedDepartureByLeg[nextLegIndex] ?? rawDepartureEpoch(nextLeg)
            if timingMode == .startEarlyAdapt {
                awaitingManualBoard = true
                waitingForDepartureEpoch = nil
                dwellRemainingMs = 0
            } else if let rawDep, rawDep > Int64(simClockEpochSec) {
                awaitingManualBoard = false
                waitingForDepartureEpoch = rawDep
                dwellRemainingMs = 6000
            } else {
                awaitingManualBoard = false
                waitingForDepartureEpoch = nil
                dwellRemainingMs = 8000
            }
        } else {
            awaitingManualBoard = false
            waitingForDepartureEpoch = nil
            dwellRemainingMs = 0
        }
    }

    private func triggerStairTransition(targetOffset: Double) {
        let delta = targetOffset - currentVerticalOffsetMeters
        if abs(delta) < 1.0 {
            currentVerticalOffsetMeters = targetOffset
            stairPhase = .none
            stairRemainingMs = 0
            return
        }
        stairStartOffsetMeters = currentVerticalOffsetMeters
        stairTargetOffsetMeters = targetOffset
        stairTotalMs = min(16000, max(5000, Int((abs(delta) / 0.6) * 1000.0)))
        stairRemainingMs = stairTotalMs
        stairPhase = delta > 0 ? .ascending : .descending
    }

    private func stationPlatformOffsetMeters(_ leg: TransitLeg) -> Double {
        guard leg.mode != .walk else { return 0.0 }
        let boardName = (leg.boardingStop?.name ?? "").lowercased()
        switch leg.mode {
        case .subway: return -8.0
        case .rail: return 4.8
        case .ferry: return -3.0
        case .tram:
            return (boardName.contains("station") || boardName.contains("platform") || boardName.contains("terminal")) ? 2.8 : 0.0
        case .bus:
            return (boardName.contains("terminal") || boardName.contains("station") || boardName.contains("bay") || boardName.contains("hub")) ? 3.5 : 0.0
        case .walk:
            return 0.0
        }
    }

    private func computeStairCreepPosition(anchor: GeoPoint, pts: [GeoPoint], progress: Double) -> GeoPoint {
        guard pts.count >= 2 else { return anchor }
        let next = pts[1]
        let segLen = GeoMath.distanceMeters(from: anchor, to: next)
        guard segLen >= 1.0 else { return anchor }
        let maxCreep = min(0.25, max(0.0, 5.0 / segLen))
        return GeoMath.interpolate(from: anchor, to: next, fraction: maxCreep * progress)
    }

    private func rawDepartureEpoch(_ leg: TransitLeg) -> Int64? {
        let dep = leg.boardingStop?.departureEpochSec ?? leg.startEpochSec
        return dep > 0 ? dep : nil
    }

    private func computeEffectiveDurationSeconds(_ leg: TransitLeg) -> Int {
        let rawDep = rawDepartureEpoch(leg)
        let rawArr = leg.alightingStop?.arrivalEpochSec ?? (leg.endEpochSec > 0 ? leg.endEpochSec : nil)
        if let rawDep, let rawArr, rawArr > rawDep {
            return max(15, Int(rawArr - rawDep))
        }
        return max(15, leg.durationSeconds)
    }

    private func walkSlopeInfo(leg: TransitLeg, pointIndex: Int) -> (Double, StairPhase) {
        guard leg.mode == .walk,
              leg.elevations.count == leg.polyline.count,
              pointIndex < leg.polyline.count - 1 else {
            return (1.0, .none)
        }
        let segLen = GeoMath.distanceMeters(from: leg.polyline[pointIndex], to: leg.polyline[pointIndex + 1])
        guard segLen >= 2.0 else { return (1.0, .none) }
        let elevDelta = leg.elevations[pointIndex + 1] - leg.elevations[pointIndex]
        let grade = elevDelta / segLen
        if grade >= 0.08 && elevDelta >= 1.0 {
            return (0.78, .ascending)
        } else if grade <= -0.08 && elevDelta <= -1.0 {
            return (0.85, .descending)
        }
        return (1.0, .none)
    }

    private func sampleElevation(leg: TransitLeg, pointIndex: Int, fraction: Double) -> Double {
        guard leg.elevations.count == leg.polyline.count, !leg.elevations.isEmpty else {
            return baseAltitudeMeters
        }
        let idx = min(max(0, pointIndex), leg.elevations.count - 1)
        let nextIdx = min(idx + 1, leg.elevations.count - 1)
        return leg.elevations[idx] + (leg.elevations[nextIdx] - leg.elevations[idx]) * fraction
    }

    private func buildState(
        leg: TransitLeg,
        isDwelling: Bool,
        currentStopOverride: String? = nil,
        waitRemainingSec: Int64 = 0,
        awaitingManualBoardOverride: Bool = false,
        isHoldingAtOriginOverride: Bool = false,
        scheduledDepEpoch: Int64? = nil,
        stairPhaseOverride: StairPhase = .none,
        altitudeMeters: Double
    ) -> TransitPlaybackState {
        let summaryParts = legs.filter { $0.mode.isTransit }.map { $0.lineShortName ?? $0.mode.label }
        let summary = summaryParts.isEmpty ? "Walking Route" : summaryParts.joined(separator: " → ")
        return TransitPlaybackState(
            routeSummary: summary,
            source: itinerary?.source ?? "",
            currentLegIndex: currentLegIdx,
            totalLegs: legs.count,
            currentLegMode: leg.mode,
            currentLine: leg.lineShortName,
            currentHeadsign: leg.headsign,
            nextStopName: currentStopOverride ?? leg.alightingStop?.name ?? leg.boardingStop?.name,
            isDwellingAtStop: isDwelling,
            isRealTime: leg.isRealTime,
            speedMultiplier: speedMultiplier,
            timingMode: timingMode,
            isHoldingAtOrigin: isHoldingAtOriginOverride,
            isWaitingForDeparture: waitingForDepartureEpoch != nil || pendingLiveDelaySec > 0,
            isAwaitingBoardTap: awaitingManualBoardOverride,
            leaveOriginEpochSec: isHoldingAtOriginOverride ? scheduledDepEpoch : nil,
            scheduledDepartureEpochSec: scheduledDepEpoch,
            waitRemainingSeconds: max(0, waitRemainingSec),
            delayMinutes: adaptedDelayMinByLeg[currentLegIdx] ?? leg.delayMinutes,
            stairPhase: stairPhaseOverride,
            currentAltitudeMeters: altitudeMeters,
            verticalOffsetMeters: currentVerticalOffsetMeters
        )
    }
}
