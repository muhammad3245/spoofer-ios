import Foundation

public enum StaticSpoofDrift {
    public static func jitteredPoint(
        target: GeoPoint,
        enabled: Bool = true,
        radiusMeters: Double = 2.0
    ) -> GeoPoint {
        guard enabled else { return target }
        let clampedRadius = min(10.0, max(0.5, radiusMeters))
        let angle = Double.random(in: 0..<(2.0 * .pi))
        let distance = Double.random(in: 0.2...clampedRadius)
        let east = distance * sin(angle)
        let north = distance * cos(angle)
        return GeoMath.offsetPoint(target, eastMeters: east, northMeters: north)
    }
}

public enum UpdateVersionComparator {
    /// Returns true if `remoteTag` is strictly newer than `localVersion`.
    /// Supports both release tags like `v1.5.1` and test tags like `v1.0.0-test.2`.
    public static func isNewer(localVersion: String, remoteTag: String) -> Bool {
        let local = parse(localVersion)
        let remote = parse(remoteTag)
        let maxLen = max(local.core.count, remote.core.count)
        for i in 0..<maxLen {
            let l = i < local.core.count ? local.core[i] : 0
            let r = i < remote.core.count ? remote.core[i] : 0
            if r != l { return r > l }
        }
        // Same core version: stable release > prerelease, or higher prerelease number > lower
        switch (local.preNumber, remote.preNumber) {
        case (.some, nil):
            return true
        case (nil, .some):
            return false
        case (.some(let lp), .some(let rp)):
            return rp > lp
        case (nil, nil):
            return false
        }
    }

    private struct ParsedVersion {
        let core: [Int]
        let preNumber: Int?
    }

    private static func parse(_ raw: String) -> ParsedVersion {
        let trimmed = raw
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "^[vV]", with: "", options: .regularExpression)
        let parts = trimmed.split(separator: "-", maxSplits: 1).map(String.init)
        let core = parts[0].split(separator: ".").map { Int($0) ?? 0 }
        var preNum: Int?
        if parts.count > 1 {
            let digits = parts[1].components(separatedBy: CharacterSet.decimalDigits.inverted).joined()
            if !digits.isEmpty {
                preNum = Int(digits)
            } else {
                preNum = 0
            }
        }
        return ParsedVersion(core: core, preNumber: preNum)
    }
}
