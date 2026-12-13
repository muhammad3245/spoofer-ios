import Foundation

public enum SidewalkSide: String, CaseIterable, Codable, Identifiable, Sendable {
    case right = "RIGHT"
    case left = "LEFT"
    case center = "CENTER"

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .right: return "Right curb"
        case .left: return "Left curb"
        case .center: return "Road center"
        }
    }

    public func signedOffset(meters: Double) -> Double {
        switch self {
        case .right: return meters
        case .left: return -meters
        case .center: return 0
        }
    }
}

public enum StairPhase: String, Equatable, Sendable {
    case none = ""
    case ascending = "Climbing stairs"
    case descending = "Going down stairs"
}

public enum TransitLegMode: String, Codable, CaseIterable, Sendable {
    case walk = "WALK"
    case bus = "BUS"
    case tram = "TRAM"
    case subway = "SUBWAY"
    case rail = "RAIL"
    case ferry = "FERRY"

    public var label: String {
        switch self {
        case .walk: return "Walk"
        case .bus: return "Bus"
        case .tram: return "Light Rail"
        case .subway: return "Subway"
        case .rail: return "Train"
        case .ferry: return "Ferry"
        }
    }

    public var isTransit: Bool { self != .walk }

    public var sfSymbol: String {
        switch self {
        case .walk: return "figure.walk"
        case .bus: return "bus.fill"
        case .tram: return "tram.fill"
        case .subway: return "tram.fill.tunnel"
        case .rail: return "train.side.front.car"
        case .ferry: return "ferry.fill"
        }
    }
}

public enum TransitTimingMode: String, CaseIterable, Codable, Identifiable, Sendable {
    case waitAtOriginUntilLeave = "WAIT_AT_ORIGIN_UNTIL_LEAVE"
    case waitForSchedule = "WAIT_FOR_SCHEDULE"
    case startEarlyAdapt = "START_EARLY_ADAPT"

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .waitAtOriginUntilLeave: return "Hold Until Leave"
        case .waitForSchedule: return "Wait for Schedule"
        case .startEarlyAdapt: return "Start Early (Adapt)"
        }
    }

    public var descriptionText: String {
        switch self {
        case .waitAtOriginUntilLeave:
            return "Stay at your origin until it's time to walk out for the first bus/train."
        case .waitForSchedule:
            return "Walk out immediately, then hold at the stop/terminal until scheduled departure."
        case .startEarlyAdapt:
            return "Walk early and hold until you tap Start Bus/Train, then adapt transfers automatically."
        }
    }
}

public struct TransitStop: Codable, Equatable, Hashable, Sendable {
    public var name: String
    public var code: String?
    public var location: GeoPoint
    public var arrivalEpochSec: Int64?
    public var departureEpochSec: Int64?
    public var isRealTime: Bool
    public var stopId: String?

    public init(
        name: String,
        code: String? = nullOrEmpty(),
        location: GeoPoint,
        arrivalEpochSec: Int64? = nil,
        departureEpochSec: Int64? = nil,
        isRealTime: Bool = false,
        stopId: String? = nil
    ) {
        self.name = name
        self.code = code
        self.location = location
        self.arrivalEpochSec = arrivalEpochSec
        self.departureEpochSec = departureEpochSec
        self.isRealTime = isRealTime
        self.stopId = stopId
    }

    private static func nullOrEmpty() -> String? { nil }
}

public struct TransitLeg: Codable, Equatable, Sendable {
    public var mode: TransitLegMode
    public var lineShortName: String?
    public var lineName: String?
    public var headsign: String?
    public var agencyName: String?
    public var colorHex: String?
    public var textColorHex: String?
    public var durationSeconds: Int
    public var distanceMeters: Int
    public var startEpochSec: Int64
    public var endEpochSec: Int64
    public var isRealTime: Bool
    public var delayMinutes: Int?
    public var boardingStop: TransitStop?
    public var alightingStop: TransitStop?
    public var intermediateStops: [TransitStop]
    public var polyline: [GeoPoint]
    public var tripId: String?
    public var elevations: [Double]

    public init(
        mode: TransitLegMode,
        lineShortName: String? = nil,
        lineName: String? = nil,
        headsign: String? = nil,
        agencyName: String? = nil,
        colorHex: String? = nil,
        textColorHex: String? = nil,
        durationSeconds: Int,
        distanceMeters: Int = 0,
        startEpochSec: Int64 = 0,
        endEpochSec: Int64 = 0,
        isRealTime: Bool = false,
        delayMinutes: Int? = nil,
        boardingStop: TransitStop? = nil,
        alightingStop: TransitStop? = nil,
        intermediateStops: [TransitStop] = [],
        polyline: [GeoPoint] = [],
        tripId: String? = nil,
        elevations: [Double] = []
    ) {
        self.mode = mode
        self.lineShortName = lineShortName
        self.lineName = lineName
        self.headsign = headsign
        self.agencyName = agencyName
        self.colorHex = colorHex
        self.textColorHex = textColorHex
        self.durationSeconds = durationSeconds
        self.distanceMeters = distanceMeters
        self.startEpochSec = startEpochSec
        self.endEpochSec = endEpochSec
        self.isRealTime = isRealTime
        self.delayMinutes = delayMinutes
        self.boardingStop = boardingStop
        self.alightingStop = alightingStop
        self.intermediateStops = intermediateStops
        self.polyline = polyline
        self.tripId = tripId
        self.elevations = elevations
    }
}

public struct TransitItinerary: Identifiable, Codable, Equatable, Sendable {
    public var id: String
    public var source: String
    public var durationSeconds: Int
    public var distanceMeters: Int
    public var transfers: Int
    public var startEpochSec: Int64
    public var endEpochSec: Int64
    public var fareText: String?
    public var frequencyText: String?
    public var isRealTime: Bool
    public var legs: [TransitLeg]

    public init(
        id: String,
        source: String,
        durationSeconds: Int,
        distanceMeters: Int,
        transfers: Int,
        startEpochSec: Int64,
        endEpochSec: Int64,
        fareText: String? = nil,
        frequencyText: String? = nil,
        isRealTime: Bool = false,
        legs: [TransitLeg]
    ) {
        self.id = id
        self.source = source
        self.durationSeconds = durationSeconds
        self.distanceMeters = distanceMeters
        self.transfers = transfers
        self.startEpochSec = startEpochSec
        self.endEpochSec = endEpochSec
        self.fareText = fareText
        self.frequencyText = frequencyText
        self.isRealTime = isRealTime
        self.legs = legs
    }
}

public struct TransitPlaybackState: Equatable, Sendable {
    public var routeSummary: String = ""
    public var source: String = ""
    public var currentLegIndex: Int = 0
    public var totalLegs: Int = 0
    public var currentLegMode: TransitLegMode = .walk
    public var currentLine: String?
    public var currentHeadsign: String?
    public var nextStopName: String?
    public var isDwellingAtStop: Bool = false
    public var isRealTime: Bool = false
    public var speedMultiplier: Double = 1.0
    public var timingMode: TransitTimingMode = .waitForSchedule
    public var isHoldingAtOrigin: Bool = false
    public var isWaitingForDeparture: Bool = false
    public var isAwaitingBoardTap: Bool = false
    public var leaveOriginEpochSec: Int64?
    public var scheduledDepartureEpochSec: Int64?
    public var waitRemainingSeconds: Int64 = 0
    public var delayMinutes: Int?
    public var stairPhase: StairPhase = .none
    public var currentAltitudeMeters: Double = 350.0
    public var verticalOffsetMeters: Double = 0.0

    public init(
        routeSummary: String = "",
        source: String = "",
        currentLegIndex: Int = 0,
        totalLegs: Int = 0,
        currentLegMode: TransitLegMode = .walk,
        currentLine: String? = nil,
        currentHeadsign: String? = nil,
        nextStopName: String? = nil,
        isDwellingAtStop: Bool = false,
        isRealTime: Bool = false,
        speedMultiplier: Double = 1.0,
        timingMode: TransitTimingMode = .waitForSchedule,
        isHoldingAtOrigin: Bool = false,
        isWaitingForDeparture: Bool = false,
        isAwaitingBoardTap: Bool = false,
        leaveOriginEpochSec: Int64? = nil,
        scheduledDepartureEpochSec: Int64? = nil,
        waitRemainingSeconds: Int64 = 0,
        delayMinutes: Int? = nil,
        stairPhase: StairPhase = .none,
        currentAltitudeMeters: Double = 350.0,
        verticalOffsetMeters: Double = 0.0
    ) {
        self.routeSummary = routeSummary
        self.source = source
        self.currentLegIndex = currentLegIndex
        self.totalLegs = totalLegs
        self.currentLegMode = currentLegMode
        self.currentLine = currentLine
        self.currentHeadsign = currentHeadsign
        self.nextStopName = nextStopName
        self.isDwellingAtStop = isDwellingAtStop
        self.isRealTime = isRealTime
        self.speedMultiplier = speedMultiplier
        self.timingMode = timingMode
        self.isHoldingAtOrigin = isHoldingAtOrigin
        self.isWaitingForDeparture = isWaitingForDeparture
        self.isAwaitingBoardTap = isAwaitingBoardTap
        self.leaveOriginEpochSec = leaveOriginEpochSec
        self.scheduledDepartureEpochSec = scheduledDepartureEpochSec
        self.waitRemainingSeconds = waitRemainingSeconds
        self.delayMinutes = delayMinutes
        self.stairPhase = stairPhase
        self.currentAltitudeMeters = currentAltitudeMeters
        self.verticalOffsetMeters = verticalOffsetMeters
    }
}

public struct NearbyTransitStop: Identifiable, Codable, Equatable, Sendable {
    public var id: String { stopId }
    public var stopId: String
    public var name: String
    public var code: String?
    public var location: GeoPoint
    public var distanceMeters: Int
    public var modes: [TransitLegMode]

    public init(
        stopId: String,
        name: String,
        code: String? = nil,
        location: GeoPoint,
        distanceMeters: Int = 0,
        modes: [TransitLegMode] = []
    ) {
        self.stopId = stopId
        self.name = name
        self.code = code
        self.location = location
        self.distanceMeters = distanceMeters
        self.modes = modes
    }
}

public struct NearbyDeparture: Identifiable, Codable, Equatable, Sendable {
    public var id: String { "\(routeShortName)-\(headsign)-\(departureEpochSec)" }
    public var routeShortName: String
    public var headsign: String
    public var departureEpochSec: Int64
    public var isRealTime: Bool
    public var delayMinutes: Int
    public var tripId: String?

    public init(
        routeShortName: String,
        headsign: String,
        departureEpochSec: Int64,
        isRealTime: Bool,
        delayMinutes: Int = 0,
        tripId: String? = nil
    ) {
        self.routeShortName = routeShortName
        self.headsign = headsign
        self.departureEpochSec = departureEpochSec
        self.isRealTime = isRealTime
        self.delayMinutes = delayMinutes
        self.tripId = tripId
    }
}

public struct LiveTransitVehicle: Identifiable, Codable, Equatable, Sendable {
    public var id: String { tripId }
    public var tripId: String
    public var routeShortName: String
    public var mode: TransitLegMode
    public var fromStopName: String
    public var toStopName: String
    public var currentPosition: GeoPoint
    public var bearing: Double
    public var colorHex: String?
    public var departureEpochSec: Int64
    public var arrivalEpochSec: Int64

    public init(
        tripId: String,
        routeShortName: String,
        mode: TransitLegMode,
        fromStopName: String,
        toStopName: String,
        currentPosition: GeoPoint,
        bearing: Double,
        colorHex: String? = nil,
        departureEpochSec: Int64,
        arrivalEpochSec: Int64
    ) {
        self.tripId = tripId
        self.routeShortName = routeShortName
        self.mode = mode
        self.fromStopName = fromStopName
        self.toStopName = toStopName
        self.currentPosition = currentPosition
        self.bearing = bearing
        self.colorHex = colorHex
        self.departureEpochSec = departureEpochSec
        self.arrivalEpochSec = arrivalEpochSec
    }
}

public struct RoutineStop: Identifiable, Codable, Equatable, Sendable {
    public var id: UUID
    public var label: String
    public var latitude: Double
    public var longitude: Double
    public var dwellSeconds: Int

    public var point: GeoPoint {
        GeoPoint(latitude: latitude, longitude: longitude)
    }

    public init(
        id: UUID = UUID(),
        label: String,
        latitude: Double,
        longitude: Double,
        dwellSeconds: Int = 30
    ) {
        self.id = id
        self.label = label
        self.latitude = latitude
        self.longitude = longitude
        self.dwellSeconds = dwellSeconds
    }
}

public struct SpoofRoutine: Identifiable, Codable, Equatable, Sendable {
    public var id: UUID
    public var name: String
    public var stops: [RoutineStop]
    public var updatedAt: Date

    public init(id: UUID = UUID(), name: String, stops: [RoutineStop], updatedAt: Date = Date()) {
        self.id = id
        self.name = name
        self.stops = stops
        self.updatedAt = updatedAt
    }
}

public struct SpoofHistoryEntry: Identifiable, Codable, Equatable, Sendable {
    public var id: UUID
    public var label: String
    public var latitude: Double
    public var longitude: Double
    public var mode: String
    public var timestamp: Date

    public var point: GeoPoint { GeoPoint(latitude: latitude, longitude: longitude) }

    public init(
        id: UUID = UUID(),
        label: String,
        latitude: Double,
        longitude: Double,
        mode: String,
        timestamp: Date = Date()
    ) {
        self.id = id
        self.label = label
        self.latitude = latitude
        self.longitude = longitude
        self.mode = mode
        self.timestamp = timestamp
    }
}
