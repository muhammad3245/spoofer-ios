import CoreLocation
import Foundation
import MapKit
import SpooferProCore

struct BuiltRoute: Sendable {
    let polyline: [GeoPoint]
    let elevations: [Double]
    let distanceMeters: Double
    let durationSeconds: Int

    var clCoordinates: [CLLocationCoordinate2D] {
        polyline.map { CLLocationCoordinate2D(latitude: $0.latitude, longitude: $0.longitude) }
    }
}

actor DirectionsService {
    static let shared = DirectionsService()
    private var cache: [String: BuiltRoute] = [:]

    func getRoute(
        from origin: CLLocationCoordinate2D,
        to destination: CLLocationCoordinate2D,
        mode: TravelMode,
        sidewalkSide: SidewalkSide,
        sidewalkOffsetMeters: Double
    ) async throws -> BuiltRoute {
        let start = GeoPoint(latitude: origin.latitude, longitude: origin.longitude)
        let end = GeoPoint(latitude: destination.latitude, longitude: destination.longitude)
        let straight = GeoMath.distanceMeters(from: start, to: end)
        guard straight >= 8.0 else {
            throw NSError(domain: "SpooferPro", code: 1, userInfo: [NSLocalizedDescriptionKey: "Origin and destination are the same location."])
        }

        let signedOffset: Double = (mode == .walk || mode == .run)
            ? sidewalkSide.signedOffset(meters: sidewalkOffsetMeters)
            : 0.0
        let key = String(format: "%@:%.1f:%.5f,%.5f-%.5f,%.5f", mode.rawValue, signedOffset, start.latitude, start.longitude, end.latitude, end.longitude)
        if let cached = cache[key] { return cached }

        let coordPair = "\(start.longitude),\(start.latitude);\(end.longitude),\(end.latitude)"
        let query = "?overview=full&geometries=polyline&alternatives=false"
        let urls: [String]
        switch mode {
        case .walk, .run:
            urls = [
                "https://routing.openstreetmap.de/routed-foot/route/v1/driving/\(coordPair)\(query)",
                "https://router.project-osrm.org/route/v1/foot/\(coordPair)\(query)",
            ]
        case .cycle:
            urls = [
                "https://routing.openstreetmap.de/routed-bike/route/v1/driving/\(coordPair)\(query)",
                "https://router.project-osrm.org/route/v1/cycling/\(coordPair)\(query)",
            ]
        case .drive:
            urls = [
                "https://router.project-osrm.org/route/v1/driving/\(coordPair)\(query)",
                "https://routing.openstreetmap.de/routed-car/route/v1/driving/\(coordPair)\(query)",
            ]
        }

        var rawRoute: BuiltRoute?
        for urlStr in urls {
            if let fetched = try? await fetchOSRM(urlString: urlStr, mode: mode, signedOffset: signedOffset) {
                rawRoute = fetched
                break
            }
        }

        if rawRoute == nil {
            rawRoute = try? await fetchMapKitRoute(from: origin, to: destination, mode: mode, signedOffset: signedOffset)
        }

        guard let baseRoute = rawRoute else {
            throw NSError(domain: "SpooferPro", code: 2, userInfo: [NSLocalizedDescriptionKey: "No route found between those points."])
        }

        let elev = await withTimeoutOrEmpty(seconds: 2.0) {
            await ElevationService.shared.getPolylineElevations(baseRoute.polyline)
        }
        let finalRoute = BuiltRoute(
            polyline: baseRoute.polyline,
            elevations: elev,
            distanceMeters: baseRoute.distanceMeters,
            durationSeconds: baseRoute.durationSeconds
        )
        if cache.count > 40 { cache.removeAll() }
        cache[key] = finalRoute
        return finalRoute
    }

    private func fetchOSRM(urlString: String, mode: TravelMode, signedOffset: Double) async throws -> BuiltRoute {
        guard let url = URL(string: urlString) else {
            throw URLError(.badURL)
        }
        var req = URLRequest(url: url, timeoutInterval: 8)
        req.setValue("SpooferProiOS/1.0", forHTTPHeaderField: "User-Agent")
        let (data, resp) = try await URLSession.shared.data(for: req)
        guard let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode),
              let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              (json["code"] as? String) == "Ok",
              let routes = json["routes"] as? [[String: Any]],
              let first = routes.first,
              let encoded = first["geometry"] as? String else {
            throw NSError(domain: "SpooferPro", code: 3, userInfo: [NSLocalizedDescriptionKey: "Invalid OSRM route"])
        }

        let decoded = PolylineDecoder.decode(encoded, precision: 5)
        guard decoded.count >= 2 else {
            throw NSError(domain: "SpooferPro", code: 4, userInfo: [NSLocalizedDescriptionKey: "Route had fewer than 2 points"])
        }
        let polished = polishPolyline(decoded, mode: mode, signedOffset: signedOffset)
        let dist = (first["distance"] as? NSNumber)?.doubleValue ?? GeoMath.totalDistance(polished)
        let dur = (first["duration"] as? NSNumber)?.intValue ?? max(30, Int(dist / mode.baseSpeed))
        return BuiltRoute(polyline: polished, elevations: [], distanceMeters: dist, durationSeconds: dur)
    }

    private func fetchMapKitRoute(
        from origin: CLLocationCoordinate2D,
        to destination: CLLocationCoordinate2D,
        mode: TravelMode,
        signedOffset: Double
    ) async throws -> BuiltRoute {
        let request = MKDirections.Request()
        request.source = MKMapItem(placemark: MKPlacemark(coordinate: origin))
        request.destination = MKMapItem(placemark: MKPlacemark(coordinate: destination))
        request.transportType = mode.mkTransportType
        request.requestsAlternateRoutes = false

        let response = try await MKDirections(request: request).calculate()
        guard let route = response.routes.first else {
            throw NSError(domain: "SpooferPro", code: 5, userInfo: [NSLocalizedDescriptionKey: "MapKit found no route"])
        }
        var coords = [CLLocationCoordinate2D](repeating: kCLLocationCoordinate2DInvalid, count: route.polyline.pointCount)
        route.polyline.getCoordinates(&coords, range: NSRange(location: 0, length: route.polyline.pointCount))
        let geoPts = coords.map { GeoPoint(latitude: $0.latitude, longitude: $0.longitude) }
        let polished = polishPolyline(geoPts, mode: mode, signedOffset: signedOffset)
        return BuiltRoute(
            polyline: polished,
            elevations: [],
            distanceMeters: route.distance,
            durationSeconds: max(30, Int(route.expectedTravelTime))
        )
    }

    private func polishPolyline(_ pts: [GeoPoint], mode: TravelMode, signedOffset: Double) -> [GeoPoint] {
        let rounded = PolylineSmoother.roundCorners(pts)
        if (mode == .walk || mode == .run), abs(signedOffset) > 0.1 {
            return PolylineSmoother.offsetToSidewalk(rounded, lateralMeters: signedOffset)
        }
        return rounded
    }

    private func withTimeoutOrEmpty(seconds: Double, block: @escaping @Sendable () async -> [Double]) async -> [Double] {
        await withTaskGroup(of: [Double].self) { group in
            group.addTask { await block() }
            group.addTask {
                try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
                return []
            }
            let first = await group.next() ?? []
            group.cancelAll()
            return first
        }
    }
}
