import Foundation

public enum PolylineDecoder {
    public static func decode(_ encoded: String, precision: Int = 5) -> [GeoPoint] {
        guard !encoded.isEmpty else { return [] }
        let scalars = Array(encoded.unicodeScalars)
        var index = 0
        var lat = 0
        var lng = 0
        let factor = pow(10.0, Double(precision))
        var result: [GeoPoint] = []

        while index < scalars.count {
            var shift = 0
            var acc = 0
            while index < scalars.count {
                let b = Int(scalars[index].value) - 63
                index += 1
                acc |= (b & 0x1F) << shift
                shift += 5
                if b < 0x20 { break }
            }
            let dLat = (acc & 1) != 0 ? ~(acc >> 1) : (acc >> 1)
            lat += dLat

            guard index <= scalars.count else { break }
            shift = 0
            acc = 0
            while index < scalars.count {
                let b = Int(scalars[index].value) - 63
                index += 1
                acc |= (b & 0x1F) << shift
                shift += 5
                if b < 0x20 { break }
            }
            let dLng = (acc & 1) != 0 ? ~(acc >> 1) : (acc >> 1)
            lng += dLng

            result.append(GeoPoint(latitude: Double(lat) / factor, longitude: Double(lng) / factor))
        }
        return result
    }
}

public enum PolylineSmoother {
    /// Rounds sharp corners (> ~18 deg turn) with a quadratic Bezier transition so
    /// movement glides cleanly around intersections instead of snapping.
    public static func roundCorners(
        _ points: [GeoPoint],
        cornerCutFraction: Double = 0.28,
        maxCutMeters: Double = 7.0
    ) -> [GeoPoint] {
        guard points.count >= 3 else { return points }
        var out: [GeoPoint] = []
        out.reserveCapacity(points.count * 2)
        out.append(points[0])

        for i in 1..<(points.count - 1) {
            let prev = points[i - 1]
            let curr = points[i]
            let next = points[i + 1]

            let cosLat = max(0.1, cos(curr.latitude * .pi / 180.0))
            let mPerDegLon = GeoMath.metersPerDegreeLat * cosLat

            let ax = (prev.longitude - curr.longitude) * mPerDegLon
            let ay = (prev.latitude - curr.latitude) * GeoMath.metersPerDegreeLat
            let lenA = hypot(ax, ay)

            let cx = (next.longitude - curr.longitude) * mPerDegLon
            let cy = (next.latitude - curr.latitude) * GeoMath.metersPerDegreeLat
            let lenC = hypot(cx, cy)

            if lenA < 4.0 || lenC < 4.0 {
                out.append(curr)
                continue
            }

            let dot = ((-ax / lenA) * (cx / lenC)) + ((-ay / lenA) * (cy / lenC))
            if dot > 0.95 {
                out.append(curr)
                continue
            }

            let cutDistA = min(lenA * cornerCutFraction, maxCutMeters)
            let cutDistC = min(lenC * cornerCutFraction, maxCutMeters)
            let fracA = min(0.45, max(0.05, cutDistA / lenA))
            let fracC = min(0.45, max(0.05, cutDistC / lenC))

            let pBefore = GeoPoint(
                latitude: curr.latitude + (prev.latitude - curr.latitude) * fracA,
                longitude: curr.longitude + (prev.longitude - curr.longitude) * fracA
            )
            let pAfter = GeoPoint(
                latitude: curr.latitude + (next.latitude - curr.latitude) * fracC,
                longitude: curr.longitude + (next.longitude - curr.longitude) * fracC
            )
            let bezierMid = GeoPoint(
                latitude: 0.25 * pBefore.latitude + 0.5 * curr.latitude + 0.25 * pAfter.latitude,
                longitude: 0.25 * pBefore.longitude + 0.5 * curr.longitude + 0.25 * pAfter.longitude
            )

            out.append(pBefore)
            out.append(bezierMid)
            out.append(pAfter)
        }

        out.append(points[points.count - 1])
        return out
    }

    /// Offsets walking routes laterally to the sidewalk curb (positive = right,
    /// negative = left, 0 = centerline) with smooth entry/exit taper.
    public static func offsetToSidewalk(
        _ points: [GeoPoint],
        lateralMeters: Double = 3.8,
        taperMeters: Double = 12.0
    ) -> [GeoPoint] {
        guard points.count >= 3, lateralMeters != 0 else { return points }

        var cumDist = [Double](repeating: 0.0, count: points.count)
        for i in 1..<points.count {
            cumDist[i] = cumDist[i - 1] + approxMeters(points[i - 1], points[i])
        }
        let totalLen = cumDist.last ?? 0
        guard totalLen >= 20.0 else { return points }

        var result: [GeoPoint] = []
        result.reserveCapacity(points.count)
        result.append(points[0])

        for i in 1..<(points.count - 1) {
            let prev = points[i - 1]
            let curr = points[i]
            let next = points[i + 1]

            let cosLat = max(0.1, cos(curr.latitude * .pi / 180.0))
            let mPerDegLon = GeoMath.metersPerDegreeLat * cosLat

            let tx = (next.longitude - prev.longitude) * mPerDegLon
            let ty = (next.latitude - prev.latitude) * GeoMath.metersPerDegreeLat
            let len = hypot(tx, ty)
            if len < 0.5 {
                result.append(curr)
                continue
            }

            let nx = ty / len
            let ny = -tx / len

            let rampIn = min(1.0, max(0.0, cumDist[i] / taperMeters))
            let rampOut = min(1.0, max(0.0, (totalLen - cumDist[i]) / taperMeters))
            let offset = lateralMeters * min(rampIn, rampOut)

            let newLat = curr.latitude + (ny * offset) / GeoMath.metersPerDegreeLat
            let newLon = curr.longitude + (nx * offset) / mPerDegLon
            result.append(GeoPoint(latitude: newLat, longitude: newLon))
        }

        result.append(points[points.count - 1])
        return result
    }

    private static func approxMeters(_ a: GeoPoint, _ b: GeoPoint) -> Double {
        let midLat = ((a.latitude + b.latitude) * 0.5) * .pi / 180.0
        let dx = (b.longitude - a.longitude) * GeoMath.metersPerDegreeLat * max(0.1, cos(midLat))
        let dy = (b.latitude - a.latitude) * GeoMath.metersPerDegreeLat
        return hypot(dx, dy)
    }
}
