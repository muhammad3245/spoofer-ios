import Foundation

public struct SpeedSimulationResult: Equatable, Sendable {
    public var position: GeoPoint
    public var bearing: Double
    public var totalDistance: Double
    public var arrived: Bool
    public var isPausedAtIntersection: Bool
    public var isRedLightPause: Bool
    public var speedScale: Double
    public var altitudeMeters: Double
    public var stairPhase: StairPhase

    public init(
        position: GeoPoint,
        bearing: Double,
        totalDistance: Double,
        arrived: Bool,
        isPausedAtIntersection: Bool = false,
        isRedLightPause: Bool = false,
        speedScale: Double = 1.0,
        altitudeMeters: Double = 350.0,
        stairPhase: StairPhase = .none
    ) {
        self.position = position
        self.bearing = bearing
        self.totalDistance = totalDistance
        self.arrived = arrived
        self.isPausedAtIntersection = isPausedAtIntersection
        self.isRedLightPause = isRedLightPause
        self.speedScale = speedScale
        self.altitudeMeters = altitudeMeters
        self.stairPhase = stairPhase
    }
}

public enum RouteVehicleKind: String, Sendable {
    case walk
    case run
    case cycle
    case drive
}

public final class SpeedSimulationEngine {
    public private(set) var polylinePoints: [GeoPoint] = []
    public private(set) var elevations: [Double] = []
    public private(set) var vehicleKind: RouteVehicleKind = .walk
    public private(set) var totalDistanceTraveled: Double = 0.0

    private var currentSegmentIndex = 0
    private var progressAlongSegment = 0.0
    private var lastBearing = 0.0
    private var stopAndGoActive = false
    private var pauseRemainingMs: Int = 0
    private var pausedAtVertex = Set<Int>()
    private var intersectionVertices = Set<Int>()
    private var turnDegreesByVertex: [Int: Double] = [:]
    private var smoothedSpeedScale = 0.45
    private var pauseIsRedLight = false
    private var stepPhaseAccumRad = 0.0
    private var walkWavePhaseRad = 0.0
    private var distSinceOrganicPause = 0.0
    private var nextOrganicPauseThreshold = 220.0

    private let defaultAltitudeMeters = 350.0

    public init() {}

    public var totalDistance: Double {
        GeoMath.totalDistance(polylinePoints)
    }

    public var remainingDistance: Double {
        max(0.0, totalDistance - totalDistanceTraveled)
    }

    public func initialize(
        polyline: [GeoPoint],
        kind: RouteVehicleKind,
        stopAndGoEnabled: Bool = true,
        routeElevations: [Double] = []
    ) {
        polylinePoints = polyline
        elevations = routeElevations.count == polyline.count ? routeElevations : []
        vehicleKind = kind
        currentSegmentIndex = 0
        progressAlongSegment = 0.0
        totalDistanceTraveled = 0.0
        stepPhaseAccumRad = 0.0
        walkWavePhaseRad = 0.0
        distSinceOrganicPause = 0.0
        nextOrganicPauseThreshold = Double.random(in: 180.0...320.0)
        stopAndGoActive = stopAndGoEnabled
        pauseRemainingMs = 0
        pauseIsRedLight = false
        smoothedSpeedScale = kind == .walk ? 0.55 : 0.30
        pausedAtVertex.removeAll()
        turnDegreesByVertex = detectTurns(polyline)
        intersectionVertices = detectIntersections(polyline, turns: turnDegreesByVertex)
        if polyline.count >= 2 {
            lastBearing = GeoMath.bearingDegrees(from: polyline[0], to: polyline[1])
        } else {
            lastBearing = 0.0
        }
    }

    public func reverseAndRestart() {
        guard polylinePoints.count >= 2 else { return }
        let revPts = Array(polylinePoints.reversed())
        let revElev = elevations.count == polylinePoints.count ? Array(elevations.reversed()) : []
        initialize(polyline: revPts, kind: vehicleKind, stopAndGoEnabled: stopAndGoActive, routeElevations: revElev)
    }

    public func tick(distanceThisTickMeters: Double, deltaMs: Int = 500) -> SpeedSimulationResult? {
        guard currentSegmentIndex < polylinePoints.count - 1 else { return nil }

        if stopAndGoActive && pauseRemainingMs > 0 {
            pauseRemainingMs = max(0, pauseRemainingMs - deltaMs)
            if pauseRemainingMs == 0 {
                smoothedSpeedScale = vehicleKind == .walk ? 0.45 : 0.22
            }
            let pos = polylinePoints[currentSegmentIndex]
            let alt = sampleElevation(index: currentSegmentIndex, fraction: 0.0)
            return SpeedSimulationResult(
                position: pos,
                bearing: lastBearing,
                totalDistance: totalDistanceTraveled,
                arrived: false,
                isPausedAtIntersection: true,
                isRedLightPause: pauseIsRedLight,
                speedScale: 0.0,
                altitudeMeters: alt,
                stairPhase: .none
            )
        }

        let targetScale = computeTargetSpeedScale()
        let smoothingAlpha = targetScale < smoothedSpeedScale ? 0.35 : 0.16
        smoothedSpeedScale += (targetScale - smoothedSpeedScale) * smoothingAlpha
        smoothedSpeedScale = min(1.08, max(0.15, smoothedSpeedScale))

        let dtSec = Double(max(50, deltaMs)) / 1000.0
        stepPhaseAccumRad += dtSec * (4.5 + 3.0 * smoothedSpeedScale)
        walkWavePhaseRad += dtSec * 0.42
        let walkOrganicWave = (vehicleKind == .walk) ? (1.0 + 0.09 * sin(walkWavePhaseRad) + 0.04 * sin(walkWavePhaseRad * 2.3)) : 1.0
        let (slopeScale, stairPhase) = computeSlopeInfo(segmentIndex: currentSegmentIndex)

        var remainingMove = distanceThisTickMeters * smoothedSpeedScale * slopeScale * walkOrganicWave

        while remainingMove > 0 && currentSegmentIndex < polylinePoints.count - 1 {
            let start = polylinePoints[currentSegmentIndex]
            let end = polylinePoints[currentSegmentIndex + 1]
            let segLen = GeoMath.distanceMeters(from: start, to: end)
            if segLen < 0.05 {
                currentSegmentIndex += 1
                progressAlongSegment = 0.0
                continue
            }

            let remInSeg = segLen - progressAlongSegment
            if remainingMove < remInSeg {
                progressAlongSegment += remainingMove
                totalDistanceTraveled += remainingMove
                distSinceOrganicPause += remainingMove
                let frac = min(1.0, max(0.0, progressAlongSegment / segLen))
                let pos = GeoMath.interpolate(from: start, to: end, fraction: frac)
                lastBearing = GeoMath.bearingDegrees(from: start, to: end)
                let alt = sampleElevationWithCadence(index: currentSegmentIndex, fraction: frac, phase: stairPhase)
                return SpeedSimulationResult(
                    position: pos,
                    bearing: lastBearing,
                    totalDistance: totalDistanceTraveled,
                    arrived: false,
                    speedScale: smoothedSpeedScale * slopeScale,
                    altitudeMeters: alt,
                    stairPhase: stairPhase
                )
            } else {
                remainingMove -= remInSeg
                totalDistanceTraveled += remInSeg
                distSinceOrganicPause += remInSeg
                lastBearing = GeoMath.bearingDegrees(from: start, to: end)
                currentSegmentIndex += 1
                progressAlongSegment = 0.0

                if stopAndGoActive && currentSegmentIndex < polylinePoints.count - 1 {
                    let isIntersection = intersectionVertices.contains(currentSegmentIndex)
                    let turnDeg = turnDegreesByVertex[currentSegmentIndex] ?? 0.0
                    let canPause = !pausedAtVertex.contains(currentSegmentIndex)

                    if isIntersection && canPause {
                        let stopProb: Double = turnDeg >= 45.0 ? 0.55 : 0.35
                        if Double.random(in: 0..<1) < stopProb {
                            pausedAtVertex.insert(currentSegmentIndex)
                            let isLongRed = vehicleKind != .walk && Double.random(in: 0..<1) < 0.35
                            pauseIsRedLight = isLongRed
                            pauseRemainingMs = isLongRed
                                ? Int.random(in: 6500...14000)
                                : (vehicleKind == .walk ? Int.random(in: 2200...6500) : Int.random(in: 2500...6000))
                            let pos = polylinePoints[currentSegmentIndex]
                            return SpeedSimulationResult(
                                position: pos,
                                bearing: lastBearing,
                                totalDistance: totalDistanceTraveled,
                                arrived: false,
                                isPausedAtIntersection: true,
                                isRedLightPause: pauseIsRedLight,
                                speedScale: 0.0,
                                altitudeMeters: sampleElevation(index: currentSegmentIndex, fraction: 0.0),
                                stairPhase: .none
                            )
                        }
                    } else if vehicleKind == .walk && canPause && distSinceOrganicPause >= nextOrganicPauseThreshold {
                        pausedAtVertex.insert(currentSegmentIndex)
                        distSinceOrganicPause = 0.0
                        nextOrganicPauseThreshold = Double.random(in: 180.0...320.0)
                        pauseIsRedLight = false
                        pauseRemainingMs = Int.random(in: 1800...4200)
                        let pos = polylinePoints[currentSegmentIndex]
                        return SpeedSimulationResult(
                            position: pos,
                            bearing: lastBearing,
                            totalDistance: totalDistanceTraveled,
                            arrived: false,
                            isPausedAtIntersection: true,
                            isRedLightPause: false,
                            speedScale: 0.0,
                            altitudeMeters: sampleElevation(index: currentSegmentIndex, fraction: 0.0),
                            stairPhase: .none
                        )
                    }
                }
            }
        }

        let endPoint = polylinePoints[polylinePoints.count - 1]
        let endAlt = sampleElevation(index: max(0, polylinePoints.count - 1), fraction: 0.0)
        return SpeedSimulationResult(
            position: endPoint,
            bearing: lastBearing,
            totalDistance: totalDistance,
            arrived: true,
            speedScale: 0.0,
            altitudeMeters: endAlt,
            stairPhase: .none
        )
    }

    private func computeTargetSpeedScale() -> Double {
        guard currentSegmentIndex < polylinePoints.count - 1 else { return 1.0 }
        let distToEnd = remainingDistance
        if distToEnd < 18.0 {
            return max(0.35, min(1.0, distToEnd / 18.0))
        }
        let lookaheadVertex = currentSegmentIndex + 1
        if lookaheadVertex < polylinePoints.count - 1 {
            let start = polylinePoints[currentSegmentIndex]
            let next = polylinePoints[lookaheadVertex]
            let segLen = GeoMath.distanceMeters(from: start, to: next)
            let remToVertex = max(0.0, segLen - progressAlongSegment)
            let turnDeg = turnDegreesByVertex[lookaheadVertex] ?? 0.0
            if remToVertex < 28.0 && turnDeg >= 30.0 {
                let cornerFloor = turnDeg >= 65.0 ? 0.42 : 0.62
                return max(cornerFloor, min(1.0, remToVertex / 28.0))
            }
        }
        return Double.random(in: 0.93...1.06)
    }

    private func detectTurns(_ pts: [GeoPoint]) -> [Int: Double] {
        guard pts.count >= 3 else { return [:] }
        var out: [Int: Double] = [:]
        for i in 1..<(pts.count - 1) {
            let b1 = GeoMath.bearingDegrees(from: pts[i - 1], to: pts[i])
            let b2 = GeoMath.bearingDegrees(from: pts[i], to: pts[i + 1])
            var diff = abs(b2 - b1)
            if diff > 180.0 { diff = 360.0 - diff }
            out[i] = diff
        }
        return out
    }

    private func detectIntersections(_ pts: [GeoPoint], turns: [Int: Double]) -> Set<Int> {
        var result = Set<Int>()
        for (idx, deg) in turns {
            if deg >= 28.0 {
                result.insert(idx)
            }
        }
        if pts.count > 10 {
            var acc = 0.0
            for i in 1..<(pts.count - 1) {
                acc += GeoMath.distanceMeters(from: pts[i - 1], to: pts[i])
                if acc >= 160.0 {
                    result.insert(i)
                    acc = 0.0
                }
            }
        }
        return result
    }

    private func computeSlopeInfo(segmentIndex: Int) -> (Double, StairPhase) {
        guard vehicleKind == .walk,
              elevations.count == polylinePoints.count,
              segmentIndex < polylinePoints.count - 1 else {
            return (1.0, .none)
        }
        let segLen = GeoMath.distanceMeters(from: polylinePoints[segmentIndex], to: polylinePoints[segmentIndex + 1])
        guard segLen >= 2.0 else { return (1.0, .none) }
        let elevDelta = elevations[segmentIndex + 1] - elevations[segmentIndex]
        let grade = elevDelta / segLen
        if grade >= 0.08 && elevDelta >= 1.0 {
            return (0.78, .ascending)
        } else if grade <= -0.08 && elevDelta <= -1.0 {
            return (0.85, .descending)
        }
        return (1.0, .none)
    }

    private func sampleElevation(index: Int, fraction: Double) -> Double {
        guard elevations.count == polylinePoints.count, !elevations.isEmpty else {
            return defaultAltitudeMeters
        }
        let idx = min(max(0, index), elevations.count - 1)
        let nextIdx = min(idx + 1, elevations.count - 1)
        return elevations[idx] + (elevations[nextIdx] - elevations[idx]) * fraction
    }

    private func sampleElevationWithCadence(index: Int, fraction: Double, phase: StairPhase) -> Double {
        let base = sampleElevation(index: index, fraction: fraction)
        let amp: Double
        if phase != .none {
            amp = 0.07
        } else if vehicleKind == .walk {
            amp = 0.025
        } else {
            amp = 0.0
        }
        return base + sin(stepPhaseAccumRad) * amp
    }
}
