import Foundation

public struct GeoPoint: Codable, Equatable, Hashable, Sendable {
    public var latitude: Double
    public var longitude: Double

    public init(latitude: Double, longitude: Double) {
        self.latitude = latitude
        self.longitude = longitude
    }
}

public enum GeoMath {
    public static let earthRadiusMeters: Double = 6_371_000.0
    public static let metersPerDegreeLat: Double = 111_320.0

    public static func distanceMeters(from a: GeoPoint, to b: GeoPoint) -> Double {
        let dLat = (b.latitude - a.latitude) * .pi / 180.0
        let dLon = (b.longitude - a.longitude) * .pi / 180.0
        let lat1 = a.latitude * .pi / 180.0
        let lat2 = b.latitude * .pi / 180.0
        let sinLat = sin(dLat * 0.5)
        let sinLon = sin(dLon * 0.5)
        let val = sinLat * sinLat + cos(lat1) * cos(lat2) * sinLon * sinLon
        let clamped = min(1.0, max(0.0, val))
        return earthRadiusMeters * 2.0 * atan2(sqrt(clamped), sqrt(max(0.0, 1.0 - clamped)))
    }

    public static func bearingDegrees(from a: GeoPoint, to b: GeoPoint) -> Double {
        let fromLat = a.latitude * .pi / 180.0
        let toLat = b.latitude * .pi / 180.0
        let dLon = (b.longitude - a.longitude) * .pi / 180.0
        let x = sin(dLon) * cos(toLat)
        let y = cos(fromLat) * sin(toLat) - sin(fromLat) * cos(toLat) * cos(dLon)
        let deg = atan2(x, y) * 180.0 / .pi
        return normalizeBearing(deg)
    }

    public static func normalizeBearing(_ bearing: Double) -> Double {
        let mod = bearing.truncatingRemainder(dividingBy: 360.0)
        return mod < 0 ? mod + 360.0 : mod
    }

    public static func interpolate(from a: GeoPoint, to b: GeoPoint, fraction: Double) -> GeoPoint {
        let t = min(1.0, max(0.0, fraction))
        return GeoPoint(
            latitude: a.latitude + (b.latitude - a.latitude) * t,
            longitude: a.longitude + (b.longitude - a.longitude) * t
        )
    }

    public static func totalDistance(_ points: [GeoPoint]) -> Double {
        guard points.count > 1 else { return 0 }
        var total = 0.0
        for idx in 0..<(points.count - 1) {
            total += distanceMeters(from: points[idx], to: points[idx + 1])
        }
        return total
    }

    public static func offsetPoint(_ origin: GeoPoint, eastMeters: Double, northMeters: Double) -> GeoPoint {
        let cosLat = max(0.01, cos(origin.latitude * .pi / 180.0))
        let dLat = northMeters / metersPerDegreeLat
        let dLon = eastMeters / (metersPerDegreeLat * cosLat)
        return GeoPoint(latitude: origin.latitude + dLat, longitude: origin.longitude + dLon)
    }
}
