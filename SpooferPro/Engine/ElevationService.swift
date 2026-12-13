import Foundation
import SpooferProCore

actor ElevationService {
    static let shared = ElevationService()
    private var cache: [String: Double] = [:]

    func getSingleElevation(for point: GeoPoint) async -> Double? {
        let key = cacheKey(point)
        if let hit = cache[key] { return hit }
        guard let vals = await fetchBatch([point]), let first = vals.first else { return nil }
        cache[key] = first
        return first
    }

    func getPolylineElevations(_ polyline: [GeoPoint]) async -> [Double] {
        guard !polyline.isEmpty else { return [] }
        if polyline.count == 1 {
            if let s = await getSingleElevation(for: polyline[0]) { return [s] }
            return []
        }
        let indices = sampleIndices(count: polyline.count, maxSamples: 35)
        let sampled = indices.map { polyline[$0] }
        guard let sampledElev = await fetchBatch(sampled), sampledElev.count == sampled.count else {
            return []
        }
        for (idx, pt) in sampled.enumerated() {
            cache[cacheKey(pt)] = sampledElev[idx]
        }
        return interpolatePolyline(totalCount: polyline.count, indices: indices, elevations: sampledElev)
    }

    private func fetchBatch(_ points: [GeoPoint]) async -> [Double]? {
        guard !points.isEmpty else { return [] }
        let lats = points.map { String(format: "%.5f", $0.latitude) }.joined(separator: ",")
        let lons = points.map { String(format: "%.5f", $0.longitude) }.joined(separator: ",")
        guard let url = URL(string: "https://api.open-meteo.com/v1/elevation?latitude=\(lats)&longitude=\(lons)") else {
            return nil
        }
        var req = URLRequest(url: url, timeoutInterval: 4)
        req.setValue("SpooferProiOS/1.0", forHTTPHeaderField: "User-Agent")
        guard let (data, resp) = try? await URLSession.shared.data(for: req),
              let http = resp as? HTTPURLResponse,
              (200..<300).contains(http.statusCode),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let arr = json["elevation"] as? [NSNumber],
              arr.count == points.count else {
            return nil
        }
        return arr.map { $0.doubleValue }
    }

    private func sampleIndices(count: Int, maxSamples: Int) -> [Int] {
        if count <= maxSamples { return Array(0..<count) }
        var set = Set<Int>()
        for i in 0..<maxSamples {
            let idx = Int(((Double(i) / Double(maxSamples - 1)) * Double(count - 1)).rounded())
            set.insert(min(count - 1, max(0, idx)))
        }
        set.insert(0)
        set.insert(count - 1)
        return set.sorted()
    }

    private func interpolatePolyline(totalCount: Int, indices: [Int], elevations: [Double]) -> [Double] {
        var result = [Double](repeating: 350.0, count: totalCount)
        guard indices.count >= 2 else { return result }
        for i in 0..<(indices.count - 1) {
            let sIdx = indices[i]
            let eIdx = indices[i + 1]
            let sElev = elevations[i]
            let eElev = elevations[i + 1]
            let span = max(1, eIdx - sIdx)
            for j in sIdx...eIdx {
                let frac = Double(j - sIdx) / Double(span)
                result[j] = sElev + (eElev - sElev) * frac
            }
        }
        return result
    }

    private func cacheKey(_ point: GeoPoint) -> String {
        String(format: "%.4f,%.4f", point.latitude, point.longitude)
    }
}
