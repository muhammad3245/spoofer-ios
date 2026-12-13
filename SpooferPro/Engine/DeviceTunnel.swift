import Foundation

enum TunnelConfig {
    /// LocalDevVPN / StosVPN loopback tunnel endpoint.
    static let defaultIP = "10.7.0.1"
    static let defaultPort: UInt16 = 49152
    static let defaultsKey = "spooferpro.targetDeviceIP"
    static let portKey = "spooferpro.targetDevicePort"

    static var targetIP: String {
        let defaults = UserDefaults.standard
        let stored = (defaults.string(forKey: defaultsKey) ?? defaults.string(forKey: "locus.targetDeviceIP"))?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard let stored, !stored.isEmpty else { return defaultIP }
        let host = stored.split(separator: "/").first.map(String.init) ?? stored
        return host.isEmpty ? defaultIP : host
    }

    static func setTargetIP(_ value: String) {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        UserDefaults.standard.set(trimmed, forKey: defaultsKey)
    }

    static var resolvedPort: UInt16 {
        let raw = UserDefaults.standard.integer(forKey: portKey)
        return (1...65535).contains(raw) ? UInt16(raw) : defaultPort
    }

    static func setResolvedPort(_ port: UInt16) {
        UserDefaults.standard.set(Int(port), forKey: portKey)
    }
}
