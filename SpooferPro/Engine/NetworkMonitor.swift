import Foundation
import Network

enum ConnectionTransport: Equatable {
    case wifi
    case cellular
    case wired
    case offline
    case other

    var label: String {
        switch self {
        case .wifi: return "Wi-Fi"
        case .cellular: return "Cellular"
        case .wired: return "Ethernet"
        case .offline: return "Offline"
        case .other: return "Network"
        }
    }
}

/// Live network monitor using Apple's Network framework so users know
/// when the DVT tunnel is warmed on Wi-Fi and safe to hand off to Cellular.
@MainActor
final class NetworkMonitor: ObservableObject {
    static let shared = NetworkMonitor()

    @Published private(set) var transport: ConnectionTransport = .other
    private let monitor = NWPathMonitor()
    private let queue = DispatchQueue(label: "com.spooferpro.nwmonitor")

    private init() {
        monitor.pathUpdateHandler = { [weak self] path in
            let detected: ConnectionTransport
            if path.status != .satisfied {
                detected = .offline
            } else if path.usesInterfaceType(.wifi) {
                detected = .wifi
            } else if path.usesInterfaceType(.cellular) {
                detected = .cellular
            } else if path.usesInterfaceType(.wiredEthernet) {
                detected = .wired
            } else {
                detected = .other
            }
            Task { @MainActor in
                self?.transport = detected
            }
        }
        monitor.start(queue: queue)
    }
}
