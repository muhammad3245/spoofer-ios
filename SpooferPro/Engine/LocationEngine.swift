import Foundation
import idevice

enum LocationEngineError: LocalizedError {
    case invalidIP
    case pairingRead
    case tunnelCreate
    case remoteServer
    case simulationCreate
    case locationSet
    case locationClear
    case timedOut(String)
    case notActive

    var errorDescription: String? {
        switch self {
        case .invalidIP:
            return "Tunnel IP is invalid. Check Settings → Tunnel IP (usually 10.7.0.1)."
        case .pairingRead:
            return "Could not read the RPPairing file. Import or pair again in Settings."
        case .tunnelCreate:
            return "Could not open developer tunnel. Make sure StosVPN or LocalDevVPN is connected on Wi-Fi first."
        case .remoteServer:
            return "Connected to tunnel, but RemoteXPC handshake failed. Confirm Developer Mode is ON."
        case .simulationCreate:
            return "Could not open Apple LocationSimulation service (check Developer Mode / DDI mount)."
        case .locationSet:
            return "Failed to push simulated coordinates."
        case .locationClear:
            return "Failed to clear simulated location."
        case .timedOut(let step):
            return "\(step) timed out. Toggle StosVPN/LocalDevVPN or reconnect on Wi-Fi."
        case .notActive:
            return "No active simulation session."
        }
    }

    static func from(code: Int32) -> LocationEngineError {
        switch code {
        case 1: return .invalidIP
        case 2: return .pairingRead
        case 3: return .tunnelCreate
        case 9: return .remoteServer
        case 10: return .simulationCreate
        case 11: return .locationSet
        case 12: return .locationClear
        default: return .locationSet
        }
    }
}

private final class EngineGate: @unchecked Sendable {
    private let lock = NSLock()
    private var completed = false

    func claim() -> Bool {
        lock.withLock {
            if completed { return false }
            completed = true
            return true
        }
    }
}

/// Combines Locus's idevice DVT bridge with LocSim's deadline timeout protection
/// and Bonjour `_remotepairing._tcp` port auto-discovery.
enum LocationEngine {
    private static let queue = DispatchQueue(label: "com.spooferpro.location", qos: .userInitiated)
    private static let stateLock = NSLock()

    private static var adapter: OpaquePointer?
    private static var handshake: OpaquePointer?
    private static var remoteServer: OpaquePointer?
    private static var locationSimulation: OpaquePointer?

    private static let ok: Int32 = 0
    private static let invalidIP: Int32 = 1
    private static let pairingRead: Int32 = 2
    private static let tunnelCreate: Int32 = 3
    private static let remoteServerCode: Int32 = 9
    private static let simulationCreate: Int32 = 10
    private static let locationSet: Int32 = 11
    private static let locationClear: Int32 = 12

    static var isSessionActive: Bool {
        stateLock.withLock { locationSimulation != nil }
    }

    static func set(
        latitude: Double,
        longitude: Double,
        pairingPath: String,
        deviceIP: String
    ) async -> Result<Void, LocationEngineError> {
        let initialPort = TunnelConfig.resolvedPort
        let first = await runWithDeadline(timeout: 20, step: "Location update") {
            setLocked(latitude: latitude, longitude: longitude, pairingPath: pairingPath, deviceIP: deviceIP, port: initialPort)
        }
        if case .failure(.tunnelCreate) = first {
            let resolver = PortResolver()
            let discovered = await resolver.browse(timeout: 3.0)
            for candidate in discovered where candidate.port != initialPort {
                let retry = await runWithDeadline(timeout: 18, step: "Tunnel retry") {
                    setLocked(latitude: latitude, longitude: longitude, pairingPath: pairingPath, deviceIP: deviceIP, port: candidate.port)
                }
                if case .success = retry {
                    await MainActor.run { TunnelConfig.setResolvedPort(candidate.port) }
                    return .success(())
                }
            }
        }
        return first
    }

    static func clear() async -> Result<Void, LocationEngineError> {
        await runWithDeadline(timeout: 12, step: "Stop simulation") {
            clearLocked()
        }
    }

    private static func runWithDeadline(
        timeout: TimeInterval,
        step: String,
        operation: @escaping () -> Int32
    ) async -> Result<Void, LocationEngineError> {
        await withCheckedContinuation { cont in
            let gate = EngineGate()
            let timer = DispatchSource.makeTimerSource(queue: .global(qos: .utility))
            timer.schedule(deadline: .now() + timeout, leeway: .milliseconds(300))
            timer.setEventHandler {
                timer.cancel()
                guard gate.claim() else { return }
                cont.resume(returning: .failure(.timedOut(step)))
            }
            timer.resume()

            queue.async {
                let code = operation()
                if gate.claim() {
                    timer.cancel()
                    cont.resume(returning: code == ok ? .success(()) : .failure(.from(code: code)))
                }
            }
        }
    }

    private static func cleanup() {
        let (sim, srv, hs, adp) = stateLock.withLock {
            let vals = (locationSimulation, remoteServer, handshake, adapter)
            locationSimulation = nil
            remoteServer = nil
            handshake = nil
            adapter = nil
            return vals
        }
        DispatchQueue.global(qos: .utility).async {
            if let sim { location_simulation_free(sim) }
            if let srv { remote_server_free(srv) }
            if let hs { rsd_handshake_free(hs) }
            if let adp { adapter_free(adp) }
        }
    }

    private static func setLocked(
        latitude: Double,
        longitude: Double,
        pairingPath: String,
        deviceIP: String,
        port: UInt16
    ) -> Int32 {
        if let sim = stateLock.withLock({ locationSimulation }) {
            if let err = location_simulation_set(sim, latitude, longitude) {
                idevice_error_free(err)
                cleanup()
            } else {
                return ok
            }
        }

        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = in_port_t(port).bigEndian
        let inetResult = deviceIP.withCString { inet_pton(AF_INET, $0, &address.sin_addr) }
        guard inetResult == 1 else { return invalidIP }

        var pairingHandle: OpaquePointer?
        if let pairingError = pairingPath.withCString({ rp_pairing_file_read($0, &pairingHandle) }) {
            idevice_error_free(pairingError)
            return pairingRead
        }
        guard let pairingHandle else { return pairingRead }
        defer { rp_pairing_file_free(pairingHandle) }

        var newAdapter: OpaquePointer?
        var newHandshake: OpaquePointer?
        let providerError = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                tunnel_create_rppairing(
                    $0,
                    socklen_t(MemoryLayout<sockaddr_in>.stride),
                    "SpooferProTunnel",
                    pairingHandle,
                    nil,
                    nil,
                    &newAdapter,
                    &newHandshake
                )
            }
        }
        stateLock.withLock {
            adapter = newAdapter
            handshake = newHandshake
        }
        if let providerError {
            idevice_error_free(providerError)
            cleanup()
            return tunnelCreate
        }

        var newServer: OpaquePointer?
        if let remoteServerError = remote_server_connect_rsd(newAdapter, newHandshake, &newServer) {
            idevice_error_free(remoteServerError)
            cleanup()
            return remoteServerCode
        }
        stateLock.withLock { remoteServer = newServer }

        var newSim: OpaquePointer?
        if let simError = location_simulation_new(newServer, &newSim) {
            idevice_error_free(simError)
            cleanup()
            return simulationCreate
        }
        stateLock.withLock {
            remoteServer = nil
            locationSimulation = newSim
        }

        if let setError = location_simulation_set(newSim, latitude, longitude) {
            idevice_error_free(setError)
            cleanup()
            return locationSet
        }
        return ok
    }

    private static func clearLocked() -> Int32 {
        let sim = stateLock.withLock { locationSimulation }
        guard let sim else { return ok }
        let err = location_simulation_clear(sim)
        cleanup()
        if let err {
            idevice_error_free(err)
            return locationClear
        }
        return ok
    }
}
