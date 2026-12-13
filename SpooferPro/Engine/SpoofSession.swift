import CoreLocation
import Foundation
import MapKit
import SpooferProCore
import UIKit
import UserNotifications

enum TravelMode: String, CaseIterable, Identifiable, Codable {
    case walk, run, cycle, drive

    var id: String { rawValue }

    var title: String {
        switch self {
        case .walk: return "Walk"
        case .run: return "Run"
        case .cycle: return "Cycle"
        case .drive: return "Drive"
        }
    }

    var icon: String {
        switch self {
        case .walk: return "figure.walk"
        case .run: return "figure.run"
        case .cycle: return "bicycle"
        case .drive: return "car.fill"
        }
    }

    var baseSpeed: CLLocationSpeed {
        switch self {
        case .walk: return 1.4
        case .run: return 3.3
        case .cycle: return 6.5
        case .drive: return 13.4
        }
    }

    var mkTransportType: MKDirectionsTransportType {
        switch self {
        case .walk, .run: return .walking
        case .cycle, .drive: return .automobile
        }
    }

    var coreKind: RouteVehicleKind {
        switch self {
        case .walk: return .walk
        case .run: return .run
        case .cycle: return .cycle
        case .drive: return .drive
        }
    }
}

enum SpoofStatus: Equatable {
    case idle
    case connecting
    case active
    case reconnecting
    case dropped(String)

    var label: String {
        switch self {
        case .idle: return "Not Spoofing"
        case .connecting: return "Starting..."
        case .active: return "Spoofing"
        case .reconnecting: return "Reconnecting..."
        case .dropped: return "Interrupted"
        }
    }

    var isDropped: Bool {
        if case .dropped = statusValue { return true }
        return false
    }

    private var statusValue: SpoofStatus { self }
}

enum ActivePlaybackKind: Equatable {
    case none
    case staticHold
    case joystick
    case route
    case transit
    case routine
}

enum AuditLevel: Equatable {
    case good
    case warning
    case critical
}

struct SecurityAuditItem: Identifiable, Equatable {
    let id = UUID()
    let title: String
    let detail: String
    let level: AuditLevel
}

struct SecurityAuditReport: Equatable {
    let items: [SecurityAuditItem]
    var goodCount: Int { items.filter { $0.level == .good }.count }
    var isSecured: Bool { !items.contains { $0.level == .critical } }
    var hasWarnings: Bool { items.contains { $0.level == .warning } }
}

@MainActor
final class SpoofSession: ObservableObject {
    // MARK: - Core Status & Map State
    @Published var status: SpoofStatus = .idle
    @Published var playbackKind: ActivePlaybackKind = .none
    @Published var pin: CLLocationCoordinate2D?
    @Published var simulated: CLLocationCoordinate2D?
    @Published var anchorCoordinate: CLLocationCoordinate2D?
    @Published var travelMode: TravelMode = .walk {
        didSet { saveSettings() }
    }
    @Published var mapStyleIndex: Int = 0
    @Published var lastError: String?
    @Published var isBusy = false
    @Published var isPaused = false
    @Published var joystickActive = false
    @Published var arrivedAtDestination = false
    @Published var resetRecoveryCount = 0

    // MARK: - Route & Telemetry HUD
    @Published var routePreviewCoords: [CLLocationCoordinate2D] = []
    @Published var routeETAEndDate: Date?
    @Published var remainingDistanceMeters: Double = 0
    @Published var currentSpeedMps: Double = 0
    @Published var currentAltitudeMeters: Double = 350
    @Published var currentStairPhase: StairPhase = .none
    @Published var isTrafficLightPause: Bool = false

    // MARK: - Transit State
    @Published var transitItineraries: [TransitItinerary] = []
    @Published var selectedItineraryIndex: Int = 0
    @Published var transitPlaybackState: TransitPlaybackState?
    @Published var nearbyStops: [NearbyTransitStop] = []
    @Published var selectedNearbyStop: NearbyTransitStop?
    @Published var selectedStopDepartures: [NearbyDeparture] = []
    @Published var liveVehicles: [LiveTransitVehicle] = []
    @Published var showLiveVehiclesOnMap = false

    // MARK: - Saved Places, Routines & History
    @Published var favorites: [SavedPlace] = []
    @Published var recents: [SavedPlace] = []
    @Published var history: [SpoofHistoryEntry] = []
    @Published var routines: [SpoofRoutine] = []
    @Published var homePlace: SavedPlace?
    @Published var workPlace: SavedPlace?

    // MARK: - SpooferPro Settings
    @Published var jitterEnabled: Bool = true { didSet { saveSettings() } }
    @Published var jitterRadiusMeters: Double = 2.0 { didSet { saveSettings() } }
    @Published var sidewalkSide: SidewalkSide = .right { didSet { saveSettings() } }
    @Published var sidewalkOffsetMeters: Double = 3.8 { didSet { saveSettings() } }
    @Published var stopAndGoEnabled: Bool = true { didSet { saveSettings() } }
    @Published var speedMultiplier: Double = 1.0 {
        didSet {
            transitEngine.updateSpeedMultiplier(speedMultiplier)
            saveSettings()
        }
    }
    @Published var transitTimingMode: TransitTimingMode = .waitForSchedule {
        didSet {
            transitEngine.updateTimingMode(transitTimingMode)
            saveSettings()
        }
    }
    @Published var googleMapsApiKey: String = "" { didSet { saveSettings() } }
    @Published var lowBatteryGuardEnabled: Bool = true { didSet { saveSettings() } }
    @Published var autoUpdateOnLaunch: Bool = true { didSet { saveSettings() } }
    @Published var availableUpdate: UpdateCheckResult?
    @Published var updateCheckInProgress = false
    @Published var lowBatteryTriggered = false

    private var resendTimer: Timer?
    private var healthTimer: Timer?
    private var joystickTimer: Timer?
    private var movementTask: Task<Void, Never>?
    private var livePollTask: Task<Void, Never>?
    private var batteryObserver: NSObjectProtocol?
    private var backgroundTask = UIBackgroundTaskIdentifier.invalid
    private var joystickVector: CGVector = .zero
    private let locationKeeper = BackgroundKeepAlive()
    private let audioKeepAlive = SilentAudioKeepAlive()
    private let speedEngine = SpeedSimulationEngine()
    private let transitEngine = TransitSimulationEngine()
    private var lastAppliedCoord: CLLocationCoordinate2D?
    private var activePairing: PairingStore?
    private var activeRouteElevations: [Double] = []
    private var lastRealTimeZoneCheckAt: Date = .distantPast

    private let favoritesKey = "spooferpro.favorites"
    private let recentsKey = "spooferpro.recents"
    private let historyKey = "spooferpro.history"
    private let routinesKey = "spooferpro.routines"
    private let homeKey = "spooferpro.homePlace"
    private let workKey = "spooferpro.workPlace"
    private let settingsKey = "spooferpro.settings"

    init() {
        loadPersistedState()
        configureKeepAliveCallbacks()
        configureBatteryMonitor()
        if autoUpdateOnLaunch {
            Task { await checkForUpdatesIfNeeded() }
        }
    }

    var isSpoofing: Bool {
        switch status {
        case .active, .reconnecting: return true
        default: return false
        }
    }

    var realCoordinate: CLLocationCoordinate2D? {
        locationKeeper.lastKnownCoordinate
    }

    var originForNextHop: CLLocationCoordinate2D? {
        simulated ?? pin ?? realCoordinate
    }

    // MARK: - Setup & KeepAlive Anti-Reset Guard

    func startLocationUpdates() {
        locationKeeper.start()
    }

    private func configureKeepAliveCallbacks() {
        locationKeeper.onFix = { [weak self] fix in
            Task { @MainActor in
                self?.handleRealLocationFix(fix.coordinate)
            }
        }
    }

    private func handleRealLocationFix(_ realFix: CLLocationCoordinate2D) {
        guard isSpoofing, let sim = simulated, let pairing = activePairing else { return }
        let simPt = GeoPoint(latitude: sim.latitude, longitude: sim.longitude)
        let fixPt = GeoPoint(latitude: realFix.latitude, longitude: realFix.longitude)
        let jump = GeoMath.distanceMeters(from: simPt, to: fixPt)
        let threshold = playbackKind == .staticHold ? BackgroundKeepAlive.resetJumpThresholdMeters : 450.0
        if jump > threshold {
            resetRecoveryCount += 1
            Task {
                await pushCoordinateToEngine(sim, pairing: pairing, markRecent: false, label: nil)
            }
        }
    }

    func warmTunnelOnWiFi(pairing: PairingStore) {
        guard pairing.hasPairingFile else {
            lastError = "Pair or import an RPPairing file in Settings first."
            return
        }
        guard let anchor = pin ?? locationKeeper.lastKnownCoordinate ?? simulated else {
            lastError = "Drop a pin or allow location so SpooferPro can anchor your tunnel."
            return
        }
        teleport(to: anchor, pairing: pairing, label: "Tunnel Warm Anchor")
    }

    private func configureBatteryMonitor() {
        UIDevice.current.isBatteryMonitoringEnabled = true
        batteryObserver = NotificationCenter.default.addObserver(
            forName: UIDevice.batteryLevelDidChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.evaluateLowBatteryGuard() }
        }
    }

    private func evaluateLowBatteryGuard() {
        guard lowBatteryGuardEnabled, isSpoofing else {
            lowBatteryTriggered = false
            return
        }
        let level = UIDevice.current.batteryLevel
        let state = UIDevice.current.batteryState
        guard level > 0, level <= 0.10, state == .unplugged else {
            lowBatteryTriggered = false
            return
        }
        if !lowBatteryTriggered && (playbackKind == .route || playbackKind == .transit || playbackKind == .routine) {
            lowBatteryTriggered = true
            isPaused = true
            postNotification(
                title: "Low Battery Guard Active (10%)",
                body: "Paused movement to protect your static anchor and keep the spoofed GPS alive."
            )
        }
    }

    // MARK: - Core Teleport & Stop

    func teleport(to coordinate: CLLocationCoordinate2D, pairing: PairingStore, label: String? = nil) {
        guard pairing.hasPairingFile else {
            lastError = "Pair on-device or import an RPPairing file in Settings first."
            return
        }
        cancelMovementTasks()
        stopJoystick()
        pin = coordinate
        anchorCoordinate = coordinate
        arrivedAtDestination = false
        playbackKind = .staticHold
        routePreviewCoords = []
        transitPlaybackState = nil
        activePairing = pairing
        isPaused = false
        Task {
            await pushCoordinateToEngine(coordinate, pairing: pairing, markRecent: true, label: label)
        }
    }

    func stop(pairing: PairingStore) {
        cancelMovementTasks()
        stopJoystick()
        stopResend()
        stopHealth()
        playbackKind = .none
        isPaused = false
        arrivedAtDestination = false
        anchorCoordinate = nil
        transitPlaybackState = nil
        routePreviewCoords = []
        remainingDistanceMeters = 0
        currentSpeedMps = 0
        currentStairPhase = .none
        isTrafficLightPause = false
        isBusy = true
        Task {
            let result = await LocationEngine.clear()
            isBusy = false
            switch result {
            case .success:
                simulated = nil
                lastAppliedCoord = nil
                status = .idle
                TimeZoneWatch.shared.stopped()
                endBackground()
                locationKeeper.start()
            case .failure(let error):
                lastError = error.localizedDescription
                status = .dropped(error.localizedDescription)
                postNotification(title: "SpooferPro Alert", body: error.localizedDescription)
            }
        }
    }

    func togglePause() {
        isPaused.toggle()
        if isPaused {
            currentSpeedMps = 0
        }
    }

    // MARK: - Joystick

    func startJoystick(pairing: PairingStore) {
        guard pairing.hasPairingFile else {
            lastError = "Pair or import an RPPairing file in Settings first."
            return
        }
        guard let start = simulated ?? pin ?? locationKeeper.lastKnownCoordinate else {
            lastError = "Drop a pin or teleport somewhere before starting Joystick."
            return
        }
        cancelMovementTasks()
        activePairing = pairing
        playbackKind = .joystick
        joystickActive = true
        arrivedAtDestination = false
        if simulated == nil {
            Task { await pushCoordinateToEngine(start, pairing: pairing, markRecent: false, label: nil) }
        }
        joystickTimer?.invalidate()
        joystickTimer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tickJoystick(pairing: pairing) }
        }
    }

    func updateJoystick(vector: CGVector) {
        joystickVector = vector
    }

    func stopJoystick() {
        joystickActive = false
        joystickVector = .zero
        joystickTimer?.invalidate()
        joystickTimer = nil
        if playbackKind == .joystick {
            playbackKind = simulated != nil ? .staticHold : .none
        }
    }

    private func tickJoystick(pairing: PairingStore) {
        guard joystickActive, let current = simulated else { return }
        let mag = hypot(joystickVector.dx, joystickVector.dy)
        guard mag > 0.08 else {
            currentSpeedMps = 0
            return
        }
        let nx = joystickVector.dx / mag
        let ny = -joystickVector.dy / mag
        let speed = travelMode.baseSpeed * min(1.0, mag) * Double.random(in: 0.90...1.10)
        currentSpeedMps = speed
        let dt = 0.25
        let meters = speed * dt
        let curPt = GeoPoint(latitude: current.latitude, longitude: current.longitude)
        let nextPt = GeoMath.offsetPoint(curPt, eastMeters: nx * meters, northMeters: ny * meters)
        let nextCoord = CLLocationCoordinate2D(latitude: nextPt.latitude, longitude: nextPt.longitude)
        anchorCoordinate = nextCoord
        Task { await pushCoordinateToEngine(nextCoord, pairing: pairing, markRecent: false, label: nil) }
    }

    // MARK: - Road / Sidewalk Route Playback

    func followRoute(
        _ coordinates: [CLLocationCoordinate2D],
        elevations: [Double] = [],
        mode: TravelMode? = nil,
        pairing: PairingStore,
        label: String? = nil
    ) {
        guard pairing.hasPairingFile else {
            lastError = "Import or pair an RPPairing file in Settings first."
            return
        }
        guard coordinates.count >= 2 else {
            lastError = "Need at least 2 points for a route."
            return
        }
        cancelMovementTasks()
        stopJoystick()
        activePairing = pairing
        let chosenMode = mode ?? travelMode
        let geoPts = coordinates.map { GeoPoint(latitude: $0.latitude, longitude: $0.longitude) }
        activeRouteElevations = elevations
        routePreviewCoords = coordinates
        speedEngine.initialize(
            polyline: geoPts,
            kind: chosenMode.coreKind,
            stopAndGoEnabled: stopAndGoEnabled,
            routeElevations: elevations
        )
        playbackKind = .route
        isPaused = false
        arrivedAtDestination = false
        remainingDistanceMeters = speedEngine.totalDistance
        pin = coordinates.last

        if let first = coordinates.first {
            recordHistory(label: label ?? "\(chosenMode.title) Route", coordinate: coordinates.last ?? first, mode: chosenMode.title)
        }

        movementTask = Task { [weak self] in
            guard let self else { return }
            let startCoord = coordinates[0]
            self.anchorCoordinate = startCoord
            await self.pushCoordinateToEngine(startCoord, pairing: pairing, markRecent: true, label: label)

            let deltaMs = 500
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: UInt64(deltaMs) * 1_000_000)
                if Task.isCancelled { break }
                if self.isPaused { continue }

                let tickSpeed = chosenMode.baseSpeed * max(0.5, self.speedMultiplier)
                let stepMeters = tickSpeed * (Double(deltaMs) / 1000.0)
                guard let result = self.speedEngine.tick(distanceThisTickMeters: stepMeters, deltaMs: deltaMs) else {
                    self.handleArrivalAtDestination(coordinates.last ?? startCoord, label: label)
                    break
                }

                let nextCoord = CLLocationCoordinate2D(latitude: result.position.latitude, longitude: result.position.longitude)
                self.anchorCoordinate = nextCoord
                self.remainingDistanceMeters = max(0, self.speedEngine.remainingDistance)
                self.currentSpeedMps = tickSpeed * result.speedScale
                self.currentAltitudeMeters = result.altitudeMeters
                self.currentStairPhase = result.stairPhase
                self.isTrafficLightPause = result.isRedLightPause
                if self.currentSpeedMps > 0.2 {
                    self.routeETAEndDate = Date().addingTimeInterval(self.remainingDistanceMeters / self.currentSpeedMps)
                }

                await self.pushCoordinateToEngine(nextCoord, pairing: pairing, markRecent: false, label: nil)

                if result.arrived {
                    self.handleArrivalAtDestination(nextCoord, label: label)
                    break
                }
            }
        }
    }

    func reverseActivePlayback(pairing: PairingStore) {
        if playbackKind == .transit {
            transitEngine.reverseAndRestart()
            arrivedAtDestination = false
            isPaused = false
            if let reversedLast = transitItineraries[safe: selectedItineraryIndex]?.legs.first?.boardingStop?.location {
                pin = CLLocationCoordinate2D(latitude: reversedLast.latitude, longitude: reversedLast.longitude)
            }
            return
        }
        guard routePreviewCoords.count >= 2 else { return }
        let revCoords = Array(routePreviewCoords.reversed())
        let revElev = Array(activeRouteElevations.reversed())
        followRoute(revCoords, elevations: revElev, pairing: pairing, label: "Return Route")
    }

    // MARK: - Transit Route Playback (Wait Schedule, Start Early & Adapt, Polling)

    func fetchTransitRoutes(from origin: CLLocationCoordinate2D, to destination: CLLocationCoordinate2D, departureEpochSec: Int64? = nil, arrivalEpochSec: Int64? = nil) async {
        isBusy = true
        defer { isBusy = false }
        do {
            let list = try await TransitService.shared.getTransitRoutes(
                origin: origin,
                destination: destination,
                departureEpochSec: departureEpochSec,
                arrivalEpochSec: arrivalEpochSec,
                googleApiKey: googleMapsApiKey,
                sidewalkSide: sidewalkSide,
                sidewalkOffsetMeters: sidewalkOffsetMeters
            )
            transitItineraries = list
            selectedItineraryIndex = 0
            if let first = list.first {
                routePreviewCoords = first.legs.flatMap(\.polyline).map {
                    CLLocationCoordinate2D(latitude: $0.latitude, longitude: $0.longitude)
                }
            } else {
                lastError = "No transit routes found between these locations."
            }
        } catch {
            lastError = error.localizedDescription
        }
    }

    func startTransitSpoof(itinerary: TransitItinerary, pairing: PairingStore, timingOverride: TransitTimingMode? = nil) {
        guard pairing.hasPairingFile else {
            lastError = "Pair or import an RPPairing file in Settings first."
            return
        }
        cancelMovementTasks()
        stopJoystick()
        activePairing = pairing
        if let override = timingOverride {
            transitTimingMode = override
        }
        transitEngine.initialize(
            selectedItinerary: itinerary,
            multiplier: speedMultiplier,
            mode: transitTimingMode
        )
        playbackKind = .transit
        isPaused = false
        arrivedAtDestination = false

        let allPts = itinerary.legs.flatMap(\.polyline).map {
            CLLocationCoordinate2D(latitude: $0.latitude, longitude: $0.longitude)
        }
        routePreviewCoords = allPts
        if let dest = allPts.last {
            pin = dest
            recordHistory(label: "Transit: \(itinerary.legs.compactMap(\.lineShortName).joined(separator: " → "))", coordinate: dest, mode: "Transit")
        }

        let startPt = allPts.first ?? originForNextHop
        movementTask = Task { [weak self] in
            guard let self else { return }
            if let startPt {
                self.anchorCoordinate = startPt
                await self.pushCoordinateToEngine(startPt, pairing: pairing, markRecent: true, label: nil)
            }
            self.startTransitSchedulePoller()

            let deltaMs = 500
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: UInt64(deltaMs) * 1_000_000)
                if Task.isCancelled { break }
                if self.isPaused { continue }

                guard let tick = self.transitEngine.tick(deltaMs: deltaMs) else {
                    if let last = allPts.last {
                        self.handleArrivalAtDestination(last, label: "Transit Arrival")
                    }
                    break
                }

                let nextCoord = CLLocationCoordinate2D(latitude: tick.position.latitude, longitude: tick.position.longitude)
                self.anchorCoordinate = nextCoord
                self.transitPlaybackState = tick.playbackState
                self.remainingDistanceMeters = tick.remainingDistance
                self.currentSpeedMps = tick.speedMps
                self.currentAltitudeMeters = tick.playbackState.currentAltitudeMeters
                self.currentStairPhase = tick.playbackState.stairPhase

                await self.pushCoordinateToEngine(nextCoord, pairing: pairing, markRecent: false, label: nil)

                if tick.arrived {
                    self.handleArrivalAtDestination(nextCoord, label: "Transit Arrival")
                    break
                }
            }
        }
    }

    func confirmBoardTransitVehicle() {
        transitEngine.confirmBoardVehicle()
        guard let req = transitEngine.consumeTransferAdaptRequest() else { return }
        let origin = CLLocationCoordinate2D(latitude: req.transferPoint.latitude, longitude: req.transferPoint.longitude)
        let dest = CLLocationCoordinate2D(latitude: req.finalDestination.latitude, longitude: req.finalDestination.longitude)
        let afterIdx = req.afterLegIndex
        let estArr = req.estimatedArrivalEpochSec
        let key = googleMapsApiKey
        let side = sidewalkSide
        let offset = sidewalkOffsetMeters
        Task {
            if let adapted = try? await TransitService.shared.getTransitRoutes(
                origin: origin,
                destination: dest,
                departureEpochSec: estArr + 60,
                googleApiKey: key,
                sidewalkSide: side,
                sidewalkOffsetMeters: offset
            ), let first = adapted.first {
                transitEngine.replaceRemainingTransitLegs(afterLegIndex: afterIdx, newTailLegs: first.legs)
            }
        }
    }

    private func startTransitSchedulePoller() {
        livePollTask?.cancel()
        livePollTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 20_000_000_000)
                guard let self, !Task.isCancelled, self.playbackKind == .transit else { break }
                if let target = self.transitEngine.currentWaitPollingTarget(),
                   let (updatedDep, delayMin) = await TransitService.shared.getLegLiveDepartureUpdate(
                    tripId: target.tripId,
                    stopId: target.stopIdOrCode,
                    lineShortName: target.lineShortName
                   ) {
                    self.transitEngine.applyScheduleUpdate(
                        legIndex: target.legIndex,
                        updatedDepartureEpochSec: updatedDep,
                        delayMinutes: delayMin
                    )
                }
            }
        }
    }

    // MARK: - Nearby Stops, Spoof Departure Now & Live Vehicles

    func fetchNearbyStops(near center: CLLocationCoordinate2D) async {
        isBusy = true
        defer { isBusy = false }
        if let stops = try? await TransitService.shared.getNearbyStops(center: center) {
            nearbyStops = stops
            if let first = stops.first {
                await selectNearbyStop(first)
            }
        }
    }

    func selectNearbyStop(_ stop: NearbyTransitStop) async {
        selectedNearbyStop = stop
        selectedStopDepartures = await TransitService.shared.getStopDepartures(stopId: stop.stopId)
    }

    func spoofDepartureNow(stop: NearbyTransitStop, departure: NearbyDeparture, pairing: PairingStore) async {
        guard let tripId = departure.tripId, !tripId.isEmpty else {
            let stopCoord = CLLocationCoordinate2D(latitude: stop.location.latitude, longitude: stop.location.longitude)
            teleport(to: stopCoord, pairing: pairing, label: stop.name)
            return
        }
        isBusy = true
        let itinerary = await TransitService.shared.getTripAsItinerary(
            tripId: tripId,
            walkOrigin: originForNextHop,
            boardAtPosition: CLLocationCoordinate2D(latitude: stop.location.latitude, longitude: stop.location.longitude),
            sidewalkSide: sidewalkSide,
            sidewalkOffsetMeters: sidewalkOffsetMeters
        )
        isBusy = false
        if let itinerary {
            startTransitSpoof(itinerary: itinerary, pairing: pairing, timingOverride: .startEarlyAdapt)
        } else {
            lastError = "Could not load route geometry for \(departure.routeShortName)."
        }
    }

    func refreshLiveVehicles(near center: CLLocationCoordinate2D) async {
        if let list = try? await TransitService.shared.getLiveVehicles(center: center) {
            liveVehicles = list
        }
    }

    func boardLiveVehicle(_ vehicle: LiveTransitVehicle, pairing: PairingStore) async {
        isBusy = true
        let boardPos = CLLocationCoordinate2D(latitude: vehicle.currentPosition.latitude, longitude: vehicle.currentPosition.longitude)
        let itinerary = await TransitService.shared.getTripAsItinerary(
            tripId: vehicle.tripId,
            walkOrigin: originForNextHop,
            boardAtPosition: boardPos,
            sidewalkSide: sidewalkSide,
            sidewalkOffsetMeters: sidewalkOffsetMeters
        )
        isBusy = false
        if let itinerary {
            startTransitSpoof(itinerary: itinerary, pairing: pairing, timingOverride: .startEarlyAdapt)
        } else {
            lastError = "Could not board live \(vehicle.routeShortName) vehicle."
        }
    }

    // MARK: - Multi-Stop Routines

    func runRoutine(_ routine: SpoofRoutine, pairing: PairingStore) {
        guard pairing.hasPairingFile, !routine.stops.isEmpty else {
            lastError = "Need an RPPairing file and at least 1 stop to run a routine."
            return
        }
        cancelMovementTasks()
        stopJoystick()
        activePairing = pairing
        playbackKind = .routine
        isPaused = false
        arrivedAtDestination = false

        movementTask = Task { [weak self] in
            guard let self else { return }
            var prev: CLLocationCoordinate2D? = self.originForNextHop
            for stop in routine.stops {
                if Task.isCancelled { break }
                let target = CLLocationCoordinate2D(latitude: stop.latitude, longitude: stop.longitude)
                if let prevCoord = prev,
                   GeoMath.distanceMeters(
                    from: GeoPoint(latitude: prevCoord.latitude, longitude: prevCoord.longitude),
                    to: GeoPoint(latitude: target.latitude, longitude: target.longitude)
                   ) > 25.0,
                   let route = try? await DirectionsService.shared.getRoute(
                    from: prevCoord,
                    to: target,
                    mode: self.travelMode,
                    sidewalkSide: self.sidewalkSide,
                    sidewalkOffsetMeters: self.sidewalkOffsetMeters
                   ),
                   route.polyline.count >= 2 {
                    self.speedEngine.initialize(polyline: route.polyline, kind: self.travelMode.coreKind, stopAndGoEnabled: self.stopAndGoEnabled, routeElevations: route.elevations)
                    let stepMeters = self.travelMode.baseSpeed * max(0.5, self.speedMultiplier) * 0.5
                    while !Task.isCancelled {
                        try? await Task.sleep(nanoseconds: 500_000_000)
                        if self.isPaused { continue }
                        guard let tick = self.speedEngine.tick(distanceThisTickMeters: stepMeters, deltaMs: 500) else { break }
                        let c = CLLocationCoordinate2D(latitude: tick.position.latitude, longitude: tick.position.longitude)
                        self.anchorCoordinate = c
                        await self.pushCoordinateToEngine(c, pairing: pairing, markRecent: false, label: nil)
                        if tick.arrived { break }
                    }
                }
                self.anchorCoordinate = target
                await self.pushCoordinateToEngine(target, pairing: pairing, markRecent: true, label: stop.label)
                let dwell = max(5, stop.dwellSeconds)
                for _ in 0..<(dwell * 2) {
                    if Task.isCancelled { break }
                    try? await Task.sleep(nanoseconds: 500_000_000)
                }
                prev = target
            }
            if let finalStop = routine.stops.last {
                self.handleArrivalAtDestination(
                    CLLocationCoordinate2D(latitude: finalStop.latitude, longitude: finalStop.longitude),
                    label: routine.name
                )
            }
        }
    }

    // MARK: - Arrival & Anchoring (Prevents Real GPS Leak)

    private func handleArrivalAtDestination(_ destination: CLLocationCoordinate2D, label: String?) {
        livePollTask?.cancel()
        livePollTask = nil
        anchorCoordinate = destination
        simulated = destination
        pin = destination
        playbackKind = .staticHold
        arrivedAtDestination = true
        remainingDistanceMeters = 0
        currentSpeedMps = 0
        routeETAEndDate = nil
        currentStairPhase = .none
        isTrafficLightPause = false
        if let label {
            pushNamedRecent(name: label, coordinate: destination)
        }
        postNotification(
            title: "Arrived at Destination",
            body: "Location remains safely anchored here. Pick a Next Destination (From Here) whenever ready."
        )
    }

    // MARK: - Low-Level Engine Push & Background Timers

    private func pushCoordinateToEngine(
        _ coordinate: CLLocationCoordinate2D,
        pairing: PairingStore,
        markRecent: Bool,
        label: String?
    ) async {
        activePairing = pairing
        if case .idle = status {
            status = .connecting
        }
        let targetPt = GeoPoint(latitude: coordinate.latitude, longitude: coordinate.longitude)
        let shouldApplyDrift = (playbackKind == .staticHold)
        let finalPt = shouldApplyDrift
            ? StaticSpoofDrift.jitteredPoint(target: targetPt, enabled: jitterEnabled, radiusMeters: jitterRadiusMeters)
            : targetPt

        let result = await LocationEngine.set(
            latitude: finalPt.latitude,
            longitude: finalPt.longitude,
            pairingPath: pairing.pairingPath,
            deviceIP: TunnelConfig.targetIP
        )

        switch result {
        case .success:
            simulated = coordinate
            lastAppliedCoord = CLLocationCoordinate2D(latitude: finalPt.latitude, longitude: finalPt.longitude)
            status = .active
            lastError = nil
            beginBackground()
            locationKeeper.start()
            audioKeepAlive.start()
            TimeZoneWatch.shared.started()
            if Date().timeIntervalSince(lastRealTimeZoneCheckAt) > 10 {
                TimeZoneWatch.shared.check()
                lastRealTimeZoneCheckAt = Date()
            }
            ensureResendTimer(pairing: pairing)
            ensureHealthTimer(pairing: pairing)
            if markRecent {
                let finalLabel = label ?? Self.coordinateLabel(coordinate)
                pushNamedRecent(name: finalLabel, coordinate: coordinate)
                if playbackKind == .staticHold {
                    recordHistory(label: finalLabel, coordinate: coordinate, mode: "Static")
                }
            }
        case .failure(let error):
            lastError = error.localizedDescription
            if simulated != nil {
                status = .dropped(error.localizedDescription)
                postNotification(title: "SpooferPro Tunnel Dropped", body: error.localizedDescription)
            } else {
                status = .idle
                playbackKind = .none
            }
        }
    }

    private func ensureResendTimer(pairing: PairingStore) {
        guard resendTimer == nil else { return }
        resendTimer = Timer.scheduledTimer(withTimeInterval: 8.0, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self, let anchor = self.anchorCoordinate ?? self.simulated else { return }
                guard self.playbackKind == .staticHold else { return }
                await self.pushCoordinateToEngine(anchor, pairing: pairing, markRecent: false, label: nil)
            }
        }
    }

    private func stopResend() {
        resendTimer?.invalidate()
        resendTimer = nil
    }

    private func ensureHealthTimer(pairing: PairingStore) {
        guard healthTimer == nil else { return }
        healthTimer = Timer.scheduledTimer(withTimeInterval: 12.0, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self, let sim = self.anchorCoordinate ?? self.simulated else { return }
                if case .dropped = self.status {
                    self.status = .reconnecting
                    await self.pushCoordinateToEngine(sim, pairing: pairing, markRecent: false, label: nil)
                } else if !LocationEngine.isSessionActive, self.isSpoofing {
                    self.status = .reconnecting
                    await self.pushCoordinateToEngine(sim, pairing: pairing, markRecent: false, label: nil)
                }
            }
        }
    }

    private func stopHealth() {
        healthTimer?.invalidate()
        healthTimer = nil
    }

    private func cancelMovementTasks() {
        movementTask?.cancel()
        movementTask = nil
        livePollTask?.cancel()
        livePollTask = nil
    }

    private func beginBackground() {
        guard backgroundTask == .invalid else { return }
        backgroundTask = UIApplication.shared.beginBackgroundTask(withName: "spooferpro.keepalive") { [weak self] in
            self?.endBackground()
        }
    }

    private func endBackground() {
        audioKeepAlive.stop()
        locationKeeper.stop()
        guard backgroundTask != .invalid else { return }
        UIApplication.shared.endBackgroundTask(backgroundTask)
        backgroundTask = .invalid
    }

    private func postNotification(title: String, body: String) {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        let req = UNNotificationRequest(identifier: "spooferpro.\(UUID().uuidString)", content: content, trigger: nil)
        UNUserNotificationCenter.current().add(req)
    }

    // MARK: - Saved Places, History & Routines

    func addFavorite(name: String, coordinate: CLLocationCoordinate2D) {
        let place = SavedPlace(name: name, latitude: coordinate.latitude, longitude: coordinate.longitude)
        if !favorites.contains(where: { abs($0.latitude - place.latitude) < 0.0001 && abs($0.longitude - place.longitude) < 0.0001 }) {
            favorites.insert(place, at: 0)
            SavedPlace.save(favorites, key: favoritesKey)
        }
    }

    func removeFavorite(_ place: SavedPlace) {
        favorites.removeAll { $0.id == place.id }
        SavedPlace.save(favorites, key: favoritesKey)
    }

    func renameFavorite(_ place: SavedPlace, to newName: String) {
        let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let idx = favorites.firstIndex(where: { $0.id == place.id }) else { return }
        favorites[idx].name = trimmed
        SavedPlace.save(favorites, key: favoritesKey)
    }

    func removeRecent(_ place: SavedPlace) {
        recents.removeAll { $0.id == place.id }
        SavedPlace.save(recents, key: recentsKey)
    }

    func suggestedFavoriteName(for coord: CLLocationCoordinate2D, fallback: String?) -> String {
        if let fallback, !fallback.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return fallback
        }
        return Self.coordinateLabel(coord)
    }

    func pushNamedRecent(name: String, coordinate: CLLocationCoordinate2D) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let place = SavedPlace(
            name: trimmed.isEmpty ? Self.coordinateLabel(coordinate) : trimmed,
            latitude: coordinate.latitude,
            longitude: coordinate.longitude
        )
        recents.removeAll { abs($0.latitude - place.latitude) < 0.00015 && abs($0.longitude - place.longitude) < 0.00015 }
        recents.insert(place, at: 0)
        if recents.count > 25 { recents = Array(recents.prefix(25)) }
        SavedPlace.save(recents, key: recentsKey)
    }

    func setHomePlace(_ coordinate: CLLocationCoordinate2D, label: String = "Home") {
        homePlace = SavedPlace(name: label, latitude: coordinate.latitude, longitude: coordinate.longitude)
        if let homePlace, let data = try? JSONEncoder().encode(homePlace) {
            UserDefaults.standard.set(data, forKey: homeKey)
        }
    }

    func setWorkPlace(_ coordinate: CLLocationCoordinate2D, label: String = "School / Work") {
        workPlace = SavedPlace(name: label, latitude: coordinate.latitude, longitude: coordinate.longitude)
        if let workPlace, let data = try? JSONEncoder().encode(workPlace) {
            UserDefaults.standard.set(data, forKey: workKey)
        }
    }

    func saveRoutine(name: String, stops: [RoutineStop]) {
        let clean = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty, !stops.isEmpty else { return }
        routines.insert(SpoofRoutine(name: clean, stops: stops), at: 0)
        persistRoutines()
    }

    func deleteRoutine(_ routine: SpoofRoutine) {
        routines.removeAll { $0.id == routine.id }
        persistRoutines()
    }

    func clearHistory() {
        history.removeAll()
        UserDefaults.standard.removeObject(forKey: historyKey)
    }

    private func recordHistory(label: String, coordinate: CLLocationCoordinate2D, mode: String) {
        let entry = SpoofHistoryEntry(label: label, latitude: coordinate.latitude, longitude: coordinate.longitude, mode: mode)
        history.insert(entry, at: 0)
        if history.count > 60 { history = Array(history.prefix(60)) }
        if let data = try? JSONEncoder().encode(history) {
            UserDefaults.standard.set(data, forKey: historyKey)
        }
    }

    // MARK: - Security & Setup Audit + Auto-Update

    func runSecurityAudit(pairing: PairingStore) -> SecurityAuditReport {
        var items: [SecurityAuditItem] = []

        items.append(SecurityAuditItem(
            title: "Developer Pairing (RPPairing)",
            detail: pairing.hasPairingFile
                ? "Good: RPPairing file installed"
                : "Required: Pair on-device (iOS 27+) or import an RPPairing file",
            level: pairing.hasPairingFile ? .good : .critical
        ))

        let vpnConnected = LocalDevVPN.isConnected
        let vpnInstalled = LocalDevVPN.isInstalled
        items.append(SecurityAuditItem(
            title: "Loopback VPN Tunnel (\(LocalDevVPN.installedName ?? "StosVPN / LocalDevVPN"))",
            detail: vpnConnected
                ? "Good: Tunnel interface active toward \(TunnelConfig.targetIP)"
                : (vpnInstalled ? "Warning: Connect StosVPN / LocalDevVPN before spoofing" : "Required: Install StosVPN or LocalDevVPN"),
            level: vpnConnected ? .good : (vpnInstalled ? .warning : .critical)
        ))

        let auth = locationKeeper.authorizationStatus
        let authDetail: String
        let authLevel: AuditLevel
        switch auth {
        case .authorizedAlways:
            authDetail = "Good: Always allowed — background keep-alive & anti-reset guard active"
            authLevel = .good
        case .authorizedWhenInUse:
            authDetail = "Risk: 'While Using' only — grant 'Always' in iOS Settings for 3h+ static holds"
            authLevel = .warning
        default:
            authDetail = "Risk: Location permission off — iOS may sleep or reset background spoof"
            authLevel = .warning
        }
        items.append(SecurityAuditItem(title: "Background Anti-Reset Guard", detail: authDetail, level: authLevel))

        items.append(SecurityAuditItem(
            title: "Static Hold Natural Drift",
            detail: jitterEnabled ? "Good: Micro-jitter enabled (±\(String(format: "%.1f", jitterRadiusMeters)) m)" : "Risk: Exact frozen coordinates without drift",
            level: jitterEnabled ? .good : .warning
        ))

        items.append(SecurityAuditItem(
            title: "Sidewalk Snapping (Walking)",
            detail: sidewalkSide == .center ? "Notice: Walking centered on road line" : "Good: Snapped \(String(format: "%.1f", sidewalkOffsetMeters)) m to \(sidewalkSide.label.lowercased())",
            level: sidewalkSide == .center ? .warning : .good
        ))

        items.append(SecurityAuditItem(
            title: "Low Battery Protection",
            detail: lowBatteryGuardEnabled ? "Good: Pauses routes at ≤10% battery to preserve static anchor" : "Notice: Off — high-speed movement will continue on low battery",
            level: lowBatteryGuardEnabled ? .good : .warning
        ))

        return SecurityAuditReport(items: items)
    }

    func checkForUpdatesIfNeeded(force: Bool = false) async {
        guard force || autoUpdateOnLaunch else { return }
        updateCheckInProgress = true
        let res = await UpdateManager.checkForUpdate()
        updateCheckInProgress = false
        availableUpdate = res
    }

    // MARK: - Persistence

    private struct StoredSettings: Codable {
        var travelMode: TravelMode = .walk
        var jitterEnabled: Bool = true
        var jitterRadiusMeters: Double = 2.0
        var sidewalkSide: SidewalkSide = .right
        var sidewalkOffsetMeters: Double = 3.8
        var stopAndGoEnabled: Bool = true
        var speedMultiplier: Double = 1.0
        var transitTimingMode: TransitTimingMode = .waitForSchedule
        var googleMapsApiKey: String = ""
        var lowBatteryGuardEnabled: Bool = true
        var autoUpdateOnLaunch: Bool = true
    }

    private func saveSettings() {
        let s = StoredSettings(
            travelMode: travelMode,
            jitterEnabled: jitterEnabled,
            jitterRadiusMeters: jitterRadiusMeters,
            sidewalkSide: sidewalkSide,
            sidewalkOffsetMeters: sidewalkOffsetMeters,
            stopAndGoEnabled: stopAndGoEnabled,
            speedMultiplier: speedMultiplier,
            transitTimingMode: transitTimingMode,
            googleMapsApiKey: googleMapsApiKey,
            lowBatteryGuardEnabled: lowBatteryGuardEnabled,
            autoUpdateOnLaunch: autoUpdateOnLaunch
        )
        if let data = try? JSONEncoder().encode(s) {
            UserDefaults.standard.set(data, forKey: settingsKey)
        }
    }

    private func loadPersistedState() {
        favorites = SavedPlace.load(key: favoritesKey)
        recents = SavedPlace.load(key: recentsKey)
        if favorites.isEmpty { favorites = SavedPlace.load(key: "locus.favorites") }
        if recents.isEmpty { recents = SavedPlace.load(key: "locus.recents") }

        if let data = UserDefaults.standard.data(forKey: historyKey),
           let h = try? JSONDecoder().decode([SpoofHistoryEntry].self, from: data) {
            history = h
        }
        if let data = UserDefaults.standard.data(forKey: routinesKey),
           let r = try? JSONDecoder().decode([SpoofRoutine].self, from: data) {
            routines = r
        }
        if let data = UserDefaults.standard.data(forKey: homeKey),
           let hp = try? JSONDecoder().decode(SavedPlace.self, from: data) {
            homePlace = hp
        }
        if let data = UserDefaults.standard.data(forKey: workKey),
           let wp = try? JSONDecoder().decode(SavedPlace.self, from: data) {
            workPlace = wp
        }
        if let data = UserDefaults.standard.data(forKey: settingsKey),
           let s = try? JSONDecoder().decode(StoredSettings.self, from: data) {
            travelMode = s.travelMode
            jitterEnabled = s.jitterEnabled
            jitterRadiusMeters = s.jitterRadiusMeters
            sidewalkSide = s.sidewalkSide
            sidewalkOffsetMeters = s.sidewalkOffsetMeters
            stopAndGoEnabled = s.stopAndGoEnabled
            speedMultiplier = s.speedMultiplier
            transitTimingMode = s.transitTimingMode
            googleMapsApiKey = s.googleMapsApiKey
            lowBatteryGuardEnabled = s.lowBatteryGuardEnabled
            autoUpdateOnLaunch = s.autoUpdateOnLaunch
        }
    }

    private func persistRoutines() {
        if let data = try? JSONEncoder().encode(routines) {
            UserDefaults.standard.set(data, forKey: routinesKey)
        }
    }

    static func coordinateLabel(_ c: CLLocationCoordinate2D) -> String {
        String(format: "%.5f, %.5f", c.latitude, c.longitude)
    }
}

private extension Array {
    subscript(safe index: Int) -> Element? {
        indices.contains(index) ? self[index] : nil
    }
}
