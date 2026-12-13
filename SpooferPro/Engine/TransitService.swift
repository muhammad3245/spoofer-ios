import CoreLocation
import Foundation
import SpooferProCore

actor TransitService {
    static let shared = TransitService()

    func getTransitRoutes(
        origin: CLLocationCoordinate2D,
        destination: CLLocationCoordinate2D,
        departureEpochSec: Int64? = nil,
        arrivalEpochSec: Int64? = nil,
        googleApiKey: String = "",
        sidewalkSide: SidewalkSide = .right,
        sidewalkOffsetMeters: Double = 3.8
    ) async throws -> [TransitItinerary] {
        let startPt = GeoPoint(latitude: origin.latitude, longitude: origin.longitude)
        let endPt = GeoPoint(latitude: destination.latitude, longitude: destination.longitude)
        guard GeoMath.distanceMeters(from: startPt, to: endPt) >= 20.0 else {
            throw NSError(domain: "SpooferPro", code: 10, userInfo: [NSLocalizedDescriptionKey: "Origin and destination are too close for transit."])
        }

        async let googleRoutesTask: [TransitItinerary] = googleApiKey.isEmpty
            ? []
            : ((try? await fetchGoogleDirectionsApiTransit(origin: startPt, destination: endPt, apiKey: googleApiKey, departureEpochSec: departureEpochSec, arrivalEpochSec: arrivalEpochSec, sidewalkSide: sidewalkSide, sidewalkOffsetMeters: sidewalkOffsetMeters)) ?? [])
        async let googleWebTask: [TransitItinerary] = (departureEpochSec == nil && arrivalEpochSec == nil)
            ? ((try? await fetchGoogleMapsLiveTransit(origin: startPt, destination: endPt, sidewalkSide: sidewalkSide, sidewalkOffsetMeters: sidewalkOffsetMeters)) ?? [])
            : []
        async let catenaryTask: [TransitItinerary] = (try? await fetchCatenaryEdelweiss(origin: startPt, destination: endPt, departureEpochSec: arrivalEpochSec.map { max(Int64(Date().timeIntervalSince1970), $0 - 2400) } ?? departureEpochSec, sidewalkSide: sidewalkSide, sidewalkOffsetMeters: sidewalkOffsetMeters)) ?? []

        let googleApiRoutes = await googleRoutesTask
        let googleWebRoutes = await googleWebTask
        let catenaryRoutes = await catenaryTask
        let googleRoutes = googleApiRoutes.isEmpty ? googleWebRoutes : googleApiRoutes

        var rawResult: [TransitItinerary]
        if !googleRoutes.isEmpty {
            let extra = catenaryRoutes.filter { cat in !googleRoutes.contains { sameSummary($0, cat) } }.prefix(2)
            rawResult = googleRoutes + extra
        } else if !catenaryRoutes.isEmpty {
            rawResult = catenaryRoutes
        } else {
            rawResult = (try? await fetchTransitous(origin: startPt, destination: endPt, departureEpochSec: departureEpochSec, arrivalEpochSec: arrivalEpochSec, sidewalkSide: sidewalkSide, sidewalkOffsetMeters: sidewalkOffsetMeters)) ?? []
        }

        if let target = arrivalEpochSec {
            rawResult = rawResult.sorted { lhs, rhs in
                let la = lhs.endEpochSec <= target
                let ra = rhs.endEpochSec <= target
                if la != ra { return la && !ra }
                return lhs.endEpochSec > rhs.endEpochSec
            }
        }

        var enriched: [TransitItinerary] = []
        for (idx, it) in rawResult.enumerated() {
            if idx < 4 {
                enriched.append(await attachElevations(to: it))
            } else {
                enriched.append(it)
            }
        }
        return enriched
    }

    func getNearbyStops(center: CLLocationCoordinate2D, radiusMeters: Double = 750.0) async throws -> [NearbyTransitStop] {
        let dLat = radiusMeters / 111_320.0
        let cosLat = max(0.1, cos(center.latitude * .pi / 180.0))
        let dLon = radiusMeters / (111_320.0 * cosLat)
        let urlStr = "https://api.transitous.org/api/v1/map/stops?min=\(center.latitude - dLat),\(center.longitude - dLon)&max=\(center.latitude + dLat),\(center.longitude + dLon)"
        guard let url = URL(string: urlStr) else { return [] }
        var req = URLRequest(url: url, timeoutInterval: 8)
        req.setValue("SpooferProiOS/1.0", forHTTPHeaderField: "User-Agent")
        let (data, resp) = try await URLSession.shared.data(for: req)
        guard let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode),
              let arr = try JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
            return []
        }
        let centerPt = GeoPoint(latitude: center.latitude, longitude: center.longitude)
        var out: [NearbyTransitStop] = []
        for obj in arr {
            guard let id = obj["stopId"] as? String,
                  let name = obj["name"] as? String,
                  let lat = (obj["lat"] as? NSNumber)?.doubleValue,
                  let lon = (obj["lon"] as? NSNumber)?.doubleValue else { continue }
            let code = obj["stopCode"] as? String
            let rawModes = (obj["modes"] as? [String]) ?? []
            let modes = rawModes.map(mapGtfsMode)
            let loc = GeoPoint(latitude: lat, longitude: lon)
            out.append(NearbyTransitStop(
                stopId: id,
                name: name,
                code: code,
                location: loc,
                distanceMeters: Int(GeoMath.distanceMeters(from: centerPt, to: loc)),
                modes: modes
            ))
        }
        return Array(out.sorted { $0.distanceMeters < $1.distanceMeters }.prefix(24))
    }

    func getStopDepartures(stopId: String) async -> [NearbyDeparture] {
        let encoded = stopId.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? stopId
        guard let url = URL(string: "https://api.transitous.org/api/v1/stoptimes?stopId=\(encoded)&n=12") else { return [] }
        var req = URLRequest(url: url, timeoutInterval: 8)
        req.setValue("SpooferProiOS/1.0", forHTTPHeaderField: "User-Agent")
        guard let (data, _) = try? await URLSession.shared.data(for: req),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let list = root["stopTimes"] as? [[String: Any]] else {
            return []
        }
        return list.compactMap { obj in
            guard let route = obj["routeShortName"] as? String else { return nil }
            let headsign = (obj["headsign"] as? String) ?? "Transit"
            let place = obj["place"] as? [String: Any]
            let depIso = (place?["departure"] as? String) ?? (place?["arrival"] as? String)
            guard let depIso, let depEpoch = parseIsoEpoch(depIso) else { return nil }
            let schedIso = (place?["scheduledDeparture"] as? String) ?? (place?["scheduledArrival"] as? String)
            let schedEpoch = schedIso.flatMap(parseIsoEpoch) ?? depEpoch
            let delayMin = Int((depEpoch - schedEpoch) / 60)
            let rt = (obj["realTime"] as? Bool) == true
            let tripId = obj["tripId"] as? String
            return NearbyDeparture(routeShortName: route, headsign: headsign, departureEpochSec: depEpoch, isRealTime: rt, delayMinutes: delayMin, tripId: tripId)
        }
    }

    func getLiveVehicles(center: CLLocationCoordinate2D, radiusMeters: Double = 2200.0) async throws -> [LiveTransitVehicle] {
        let dLat = radiusMeters / 111_320.0
        let cosLat = max(0.1, cos(center.latitude * .pi / 180.0))
        let dLon = radiusMeters / (111_320.0 * cosLat)
        let now = Date()
        let iso = ISO8601DateFormatter()
        let startIso = iso.string(from: now.addingTimeInterval(-120)).addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? ""
        let endIso = iso.string(from: now.addingTimeInterval(300)).addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? ""
        let urlStr = "https://api.transitous.org/api/v1/map/trips?min=\(center.latitude - dLat),\(center.longitude - dLon)&max=\(center.latitude + dLat),\(center.longitude + dLon)&zoom=17&startTime=\(startIso)&endTime=\(endIso)"
        guard let url = URL(string: urlStr) else { return [] }
        var req = URLRequest(url: url, timeoutInterval: 8)
        req.setValue("SpooferProiOS/1.0", forHTTPHeaderField: "User-Agent")
        let (data, resp) = try await URLSession.shared.data(for: req)
        guard let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode),
              let arr = try JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
            return []
        }

        let centerPt = GeoPoint(latitude: center.latitude, longitude: center.longitude)
        let nowEpoch = Int64(now.timeIntervalSince1970)
        var seenTrips = Set<String>()
        var vehicles: [LiveTransitVehicle] = []

        for obj in arr {
            let mode = mapGtfsMode((obj["mode"] as? String) ?? "BUS")
            guard mode.isTransit,
                  let trips = obj["trips"] as? [[String: Any]],
                  let tripObj = trips.first,
                  let tripId = tripObj["tripId"] as? String else { continue }
            let routeShort = (tripObj["routeShortName"] as? String) ?? mode.label
            guard let fromObj = obj["from"] as? [String: Any],
                  let toObj = obj["to"] as? [String: Any],
                  let fLat = (fromObj["lat"] as? NSNumber)?.doubleValue,
                  let fLon = (fromObj["lon"] as? NSNumber)?.doubleValue,
                  let tLat = (toObj["lat"] as? NSNumber)?.doubleValue,
                  let tLon = (toObj["lon"] as? NSNumber)?.doubleValue else { continue }
            let fromName = (fromObj["name"] as? String) ?? "Stop"
            let toName = (toObj["name"] as? String) ?? "Next Stop"
            let depEpoch = (obj["departure"] as? String).flatMap(parseIsoEpoch) ?? nowEpoch
            let arrEpoch = (obj["arrival"] as? String).flatMap(parseIsoEpoch) ?? (depEpoch + 120)
            let span = Double(max(1, arrEpoch - depEpoch))
            let frac = min(1.0, max(0.0, Double(nowEpoch - depEpoch) / span))
            let curPt = GeoPoint(latitude: fLat + (tLat - fLat) * frac, longitude: fLon + (tLon - fLon) * frac)
            guard GeoMath.distanceMeters(from: centerPt, to: curPt) <= radiusMeters * 1.4,
                  seenTrips.insert(tripId).inserted else { continue }

            let bearing = GeoMath.bearingDegrees(
                from: GeoPoint(latitude: fLat, longitude: fLon),
                to: GeoPoint(latitude: tLat, longitude: tLon)
            )
            vehicles.append(LiveTransitVehicle(
                tripId: tripId,
                routeShortName: routeShort,
                mode: mode,
                fromStopName: fromName,
                toStopName: toName,
                currentPosition: curPt,
                bearing: bearing,
                colorHex: obj["routeColor"] as? String,
                departureEpochSec: depEpoch,
                arrivalEpochSec: arrEpoch
            ))
        }
        return Array(vehicles.sorted {
            GeoMath.distanceMeters(from: centerPt, to: $0.currentPosition) < GeoMath.distanceMeters(from: centerPt, to: $1.currentPosition)
        }.prefix(30))
    }

    func getTripAsItinerary(
        tripId: String,
        walkOrigin: CLLocationCoordinate2D? = nil,
        boardAtPosition: CLLocationCoordinate2D? = nil,
        sidewalkSide: SidewalkSide = .right,
        sidewalkOffsetMeters: Double = 3.8
    ) async -> TransitItinerary? {
        let encoded = tripId.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? tripId
        guard let url = URL(string: "https://api.transitous.org/api/v1/trip?tripId=\(encoded)") else { return nil }
        var req = URLRequest(url: url, timeoutInterval: 8)
        req.setValue("SpooferProiOS/1.0", forHTTPHeaderField: "User-Agent")
        guard let (data, _) = try? await URLSession.shared.data(for: req),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let parsed = parseEdelweissItinerary(id: "live-\(tripId)", source: "Transitous Live", obj: root, sidewalkSide: sidewalkSide, sidewalkOffsetMeters: sidewalkOffsetMeters),
              let mainLeg = parsed.legs.first(where: { $0.mode.isTransit }) ?? parsed.legs.first else {
            return nil
        }

        var trimmedLeg = mainLeg
        if let boardAtPosition, mainLeg.polyline.count >= 4 {
            let boardPt = GeoPoint(latitude: boardAtPosition.latitude, longitude: boardAtPosition.longitude)
            var bestIdx = 0
            var bestDist = Double.greatestFiniteMagnitude
            for (idx, pt) in mainLeg.polyline.enumerated() {
                let d = GeoMath.distanceMeters(from: boardPt, to: pt)
                if d < bestDist {
                    bestDist = d
                    bestIdx = idx
                }
            }
            if bestIdx >= 1 && bestIdx < mainLeg.polyline.count - 2 {
                let sub = Array(mainLeg.polyline[bestIdx...])
                trimmedLeg.polyline = sub
                if var bs = trimmedLeg.boardingStop, let first = sub.first {
                    bs.location = first
                    trimmedLeg.boardingStop = bs
                }
                trimmedLeg.distanceMeters = max(50, Int(GeoMath.totalDistance(sub)))
            }
        }

        var legsOut: [TransitLeg] = []
        if let walkOrigin,
           let firstBoard = trimmedLeg.boardingStop?.location ?? trimmedLeg.polyline.first,
           GeoMath.distanceMeters(from: GeoPoint(latitude: walkOrigin.latitude, longitude: walkOrigin.longitude), to: firstBoard) > 25.0 {
            let destCoord = CLLocationCoordinate2D(latitude: firstBoard.latitude, longitude: firstBoard.longitude)
            if let walkRoute = try? await DirectionsService.shared.getRoute(
                from: walkOrigin,
                to: destCoord,
                mode: .walk,
                sidewalkSide: sidewalkSide,
                sidewalkOffsetMeters: sidewalkOffsetMeters
            ), walkRoute.polyline.count >= 2 {
                legsOut.append(TransitLeg(
                    mode: .walk,
                    durationSeconds: walkRoute.durationSeconds,
                    distanceMeters: Int(walkRoute.distanceMeters),
                    polyline: walkRoute.polyline,
                    elevations: walkRoute.elevations
                ))
            }
        }
        legsOut.append(trimmedLeg)
        var result = parsed
        result.legs = legsOut
        result.distanceMeters = legsOut.reduce(0) { $0 + $1.distanceMeters }
        result.durationSeconds = max(60, legsOut.reduce(0) { $0 + $1.durationSeconds })
        return await attachElevations(to: result)
    }

    func getLegLiveDepartureUpdate(tripId: String?, stopId: String?, lineShortName: String?) async -> (Int64, Int)? {
        if let tripId, !tripId.isEmpty {
            let encoded = tripId.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? tripId
            if let url = URL(string: "https://api.transitous.org/api/v1/trip?tripId=\(encoded)") {
                var req = URLRequest(url: url, timeoutInterval: 6)
                req.setValue("SpooferProiOS/1.0", forHTTPHeaderField: "User-Agent")
                if let (data, _) = try? await URLSession.shared.data(for: req),
                   let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                   let legs = root["legs"] as? [[String: Any]],
                   let first = legs.first,
                   let depIso = first["startTime"] as? String,
                   let depEpoch = parseIsoEpoch(depIso) {
                    let schedEpoch = (first["scheduledStartTime"] as? String).flatMap(parseIsoEpoch)
                    let delayMin = schedEpoch.map { Int((depEpoch - $0) / 60) } ?? 0
                    return (depEpoch, delayMin)
                }
            }
        }
        if let stopId, !stopId.isEmpty {
            let deps = await getStopDepartures(stopId: stopId)
            let match = lineShortName.flatMap { line in
                deps.first { $0.routeShortName.caseInsensitiveCompare(line) == .orderedSame }
            } ?? deps.first
            if let match {
                return (match.departureEpochSec, match.delayMinutes)
            }
        }
        return nil
    }

    // MARK: - Providers

    private func fetchCatenaryEdelweiss(
        origin: GeoPoint,
        destination: GeoPoint,
        departureEpochSec: Int64?,
        sidewalkSide: SidewalkSide,
        sidewalkOffsetMeters: Double
    ) async throws -> [TransitItinerary] {
        guard let url = URL(string: "https://edelweiss.catenarymaps.org/v2/route") else { return [] }
        let depSec = departureEpochSec ?? Int64(Date().timeIntervalSince1970)
        let payload: [String: Any] = [
            "from": ["lat": origin.latitude, "lon": origin.longitude],
            "to": ["lat": destination.latitude, "lon": destination.longitude],
            "departure_unix_seconds": depSec,
            "detailed_legs": true,
        ]
        var req = URLRequest(url: url, timeoutInterval: 9)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("SpooferProiOS/1.0", forHTTPHeaderField: "User-Agent")
        req.httpBody = try JSONSerialization.data(withJSONObject: payload)
        let (data, resp) = try await URLSession.shared.data(for: req)
        guard let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode),
              let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let itineraries = json["itineraries"] as? [[String: Any]] else {
            return []
        }
        return itineraries.enumerated().compactMap { idx, obj in
            parseEdelweissItinerary(id: "cat-\(idx)", source: "Catenary GTFS-RT", obj: obj, sidewalkSide: sidewalkSide, sidewalkOffsetMeters: sidewalkOffsetMeters)
        }
    }

    private func fetchTransitous(
        origin: GeoPoint,
        destination: GeoPoint,
        departureEpochSec: Int64?,
        arrivalEpochSec: Int64?,
        sidewalkSide: SidewalkSide,
        sidewalkOffsetMeters: Double
    ) async throws -> [TransitItinerary] {
        var urlStr = "https://api.transitous.org/api/v1/plan?fromPlace=\(origin.latitude),\(origin.longitude)&toPlace=\(destination.latitude),\(destination.longitude)"
        if let target = arrivalEpochSec ?? departureEpochSec {
            let iso = ISO8601DateFormatter().string(from: Date(timeIntervalSince1970: TimeInterval(target)))
            let enc = iso.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? ""
            urlStr += "&time=\(enc)"
            if arrivalEpochSec != nil { urlStr += "&arriveBy=true" }
        }
        guard let url = URL(string: urlStr) else { return [] }
        var req = URLRequest(url: url, timeoutInterval: 9)
        req.setValue("SpooferProiOS/1.0", forHTTPHeaderField: "User-Agent")
        let (data, resp) = try await URLSession.shared.data(for: req)
        guard let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode),
              let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let itineraries = json["itineraries"] as? [[String: Any]] else {
            return []
        }
        return itineraries.enumerated().compactMap { idx, obj in
            parseEdelweissItinerary(id: "tr-\(idx)", source: "Transitous GTFS-RT", obj: obj, sidewalkSide: sidewalkSide, sidewalkOffsetMeters: sidewalkOffsetMeters)
        }
    }

    private func fetchGoogleDirectionsApiTransit(
        origin: GeoPoint,
        destination: GeoPoint,
        apiKey: String,
        departureEpochSec: Int64?,
        arrivalEpochSec: Int64?,
        sidewalkSide: SidewalkSide,
        sidewalkOffsetMeters: Double
    ) async throws -> [TransitItinerary] {
        let timeClause = arrivalEpochSec.map { "arrival_time=\($0)" } ?? "departure_time=\(departureEpochSec.map(String.init) ?? "now")"
        let urlStr = "https://maps.googleapis.com/maps/api/directions/json?origin=\(origin.latitude),\(origin.longitude)&destination=\(destination.latitude),\(destination.longitude)&mode=transit&\(timeClause)&alternatives=true&key=\(apiKey)"
        guard let url = URL(string: urlStr) else { return [] }
        let (data, _) = try await URLSession.shared.data(for: URLRequest(url: url, timeoutInterval: 8))
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              (json["status"] as? String) == "OK",
              let routes = json["routes"] as? [[String: Any]] else {
            return []
        }
        return routes.enumerated().compactMap { idx, routeObj in
            parseGoogleRoute(index: idx, routeObj: routeObj, sidewalkSide: sidewalkSide, sidewalkOffsetMeters: sidewalkOffsetMeters)
        }
    }

    private func parseGoogleRoute(index: Int, routeObj: [String: Any], sidewalkSide: SidewalkSide, sidewalkOffsetMeters: Double) -> TransitItinerary? {
        guard let legsArr = routeObj["legs"] as? [[String: Any]], let legObj = legsArr.first,
              let steps = legObj["steps"] as? [[String: Any]] else { return nil }
        let durSec = ((legObj["duration"] as? [String: Any])?["value"] as? NSNumber)?.intValue ?? 0
        let distM = ((legObj["distance"] as? [String: Any])?["value"] as? NSNumber)?.intValue ?? 0
        let startSec = ((legObj["departure_time"] as? [String: Any])?["value"] as? NSNumber)?.int64Value ?? Int64(Date().timeIntervalSince1970)
        let endSec = ((legObj["arrival_time"] as? [String: Any])?["value"] as? NSNumber)?.int64Value ?? (startSec + Int64(durSec))
        let fare = (routeObj["fare"] as? [String: Any])?["text"] as? String

        let signedOffset = sidewalkSide.signedOffset(meters: sidewalkOffsetMeters)
        let parsedLegs: [TransitLeg] = steps.compactMap { step in
            let travelMode = (step["travel_mode"] as? String) ?? "WALKING"
            let polyStr = ((step["polyline"] as? [String: Any])?["points"] as? String) ?? ""
            var decoded = PolylineDecoder.decode(polyStr, precision: 5)
            let sDist = ((step["distance"] as? [String: Any])?["value"] as? NSNumber)?.intValue ?? 0
            let sDur = ((step["duration"] as? [String: Any])?["value"] as? NSNumber)?.intValue ?? 60

            if travelMode == "TRANSIT", let td = step["transit_details"] as? [String: Any] {
                let line = td["line"] as? [String: Any]
                let vType = ((line?["vehicle"] as? [String: Any])?["type"] as? String) ?? ""
                let depStop = td["departure_stop"] as? [String: Any]
                let arrStop = td["arrival_stop"] as? [String: Any]
                let depEpoch = ((td["departure_time"] as? [String: Any])?["value"] as? NSNumber)?.int64Value ?? startSec
                let arrEpoch = ((td["arrival_time"] as? [String: Any])?["value"] as? NSNumber)?.int64Value ?? (depEpoch + Int64(sDur))
                return TransitLeg(
                    mode: mapGoogleVehicle(vType),
                    lineShortName: (line?["short_name"] as? String) ?? (line?["name"] as? String),
                    lineName: line?["name"] as? String,
                    headsign: td["headsign"] as? String,
                    colorHex: line?["color"] as? String,
                    textColorHex: line?["text_color"] as? String,
                    durationSeconds: sDur,
                    distanceMeters: sDist,
                    startEpochSec: depEpoch,
                    endEpochSec: arrEpoch,
                    isRealTime: true,
                    boardingStop: extractGoogleStop(depStop, depEpoch: depEpoch),
                    alightingStop: extractGoogleStop(arrStop, arrEpoch: arrEpoch),
                    polyline: PolylineSmoother.roundCorners(decoded)
                )
            } else {
                decoded = PolylineSmoother.roundCorners(decoded)
                if abs(signedOffset) > 0.1 {
                    decoded = PolylineSmoother.offsetToSidewalk(decoded, lateralMeters: signedOffset)
                }
                return TransitLeg(mode: .walk, durationSeconds: sDur, distanceMeters: sDist, polyline: decoded)
            }
        }
        guard !parsedLegs.isEmpty else { return nil }
        let transfers = max(0, parsedLegs.filter { $0.mode.isTransit }.count - 1)
        return TransitItinerary(
            id: "gapi-\(index)",
            source: "Google Directions",
            durationSeconds: durSec,
            distanceMeters: distM,
            transfers: transfers,
            startEpochSec: startSec,
            endEpochSec: endSec,
            fareText: fare,
            isRealTime: true,
            legs: parsedLegs
        )
    }

    private func parseEdelweissItinerary(
        id: String,
        source: String,
        obj: [String: Any],
        sidewalkSide: SidewalkSide,
        sidewalkOffsetMeters: Double
    ) -> TransitItinerary? {
        guard let startIso = obj["startTime"] as? String,
              let endIso = obj["endTime"] as? String,
              let startEpoch = parseIsoEpoch(startIso),
              let endEpoch = parseIsoEpoch(endIso),
              let legsJson = obj["legs"] as? [[String: Any]] else {
            return nil
        }
        let duration = (obj["duration"] as? NSNumber)?.intValue ?? max(60, Int(endEpoch - startEpoch))
        let transfers = (obj["transfers"] as? NSNumber)?.intValue ?? 0
        let signedOffset = sidewalkSide.signedOffset(meters: sidewalkOffsetMeters)

        let legs: [TransitLeg] = legsJson.compactMap { l in
            let mode = mapGtfsMode((l["mode"] as? String) ?? "WALK")
            let lStart = (l["startTime"] as? String).flatMap(parseIsoEpoch) ?? startEpoch
            let lEnd = (l["endTime"] as? String).flatMap(parseIsoEpoch) ?? endEpoch
            let lDur = (l["duration"] as? NSNumber)?.intValue ?? max(30, Int(lEnd - lStart))

            let geom = l["legGeometry"] as? [String: Any]
            let ptsStr = (geom?["points"] as? String) ?? ""
            let precision = (geom?["precision"] as? NSNumber)?.intValue ?? 6
            let decoded = PolylineDecoder.decode(ptsStr, precision: precision)

            let boarding = parseGtfsStop(l["from"] as? [String: Any], isDeparture: true)
            let alighting = parseGtfsStop(l["to"] as? [String: Any], isDeparture: false)
            let inter = ((l["intermediateStops"] as? [[String: Any]]) ?? []).compactMap { parseGtfsStop($0, isDeparture: false) }

            let serviceDep = l["ServiceDeparture"] as? [String: Any]
            let estDep = serviceDep?["EstimatedTime"] as? String
            let schedDep = serviceDep?["TimetabledTime"] as? String
            var delayMin: Int?
            if let estDep, let schedDep, let e = parseIsoEpoch(estDep), let s = parseIsoEpoch(schedDep) {
                delayMin = Int((e - s) / 60)
            }
            let isRt = ((l["realTime"] as? Bool) == true) || estDep != nil
            let dist = (l["distance"] as? NSNumber)?.intValue ?? Int(GeoMath.totalDistance(decoded))

            var poly: [GeoPoint]
            if decoded.count >= 2 {
                poly = PolylineSmoother.roundCorners(decoded)
                if mode == .walk && abs(signedOffset) > 0.1 {
                    poly = PolylineSmoother.offsetToSidewalk(poly, lateralMeters: signedOffset)
                }
            } else {
                poly = [boarding?.location, alighting?.location].compactMap { $0 }
            }

            return TransitLeg(
                mode: mode,
                lineShortName: l["routeShortName"] as? String,
                lineName: (l["routeLongName"] as? String) ?? (l["routeShortName"] as? String),
                headsign: l["headsign"] as? String,
                agencyName: l["agencyName"] as? String,
                colorHex: l["routeColor"] as? String,
                textColorHex: l["routeTextColor"] as? String,
                durationSeconds: lDur,
                distanceMeters: dist,
                startEpochSec: lStart,
                endEpochSec: lEnd,
                isRealTime: isRt,
                delayMinutes: delayMin,
                boardingStop: boarding,
                alightingStop: alighting,
                intermediateStops: inter,
                polyline: poly,
                tripId: l["tripId"] as? String
            )
        }
        guard !legs.isEmpty else { return nil }
        return TransitItinerary(
            id: id,
            source: source,
            durationSeconds: duration,
            distanceMeters: legs.reduce(0) { $0 + $1.distanceMeters },
            transfers: transfers,
            startEpochSec: startEpoch,
            endEpochSec: endEpoch,
            isRealTime: legs.contains { $0.isRealTime },
            legs: legs
        )
    }

    private func attachElevations(to itinerary: TransitItinerary) async -> TransitItinerary {
        var copy = itinerary
        var updatedLegs: [TransitLeg] = []
        for var leg in itinerary.legs {
            if leg.mode == .walk && leg.polyline.count >= 2 && leg.elevations.isEmpty {
                let elev = await ElevationService.shared.getPolylineElevations(leg.polyline)
                leg.elevations = elev
            }
            updatedLegs.append(leg)
        }
        copy.legs = updatedLegs
        return copy
    }

    private func parseGtfsStop(_ obj: [String: Any]?, isDeparture: Bool) -> TransitStop? {
        guard let obj,
              let lat = (obj["lat"] as? NSNumber)?.doubleValue,
              let lon = (obj["lon"] as? NSNumber)?.doubleValue else { return nil }
        let name = (obj["name"] as? String) ?? "Stop"
        let code = obj["stopCode"] as? String
        let stopId = obj["stopId"] as? String
        let arr = (obj["arrival"] as? String).flatMap(parseIsoEpoch)
        let dep = (obj["departure"] as? String).flatMap(parseIsoEpoch)
        let isRt = (obj["departureTimestampReason"] as? String) == "REALTIME"
        return TransitStop(
            name: name,
            code: code,
            location: GeoPoint(latitude: lat, longitude: lon),
            arrivalEpochSec: arr,
            departureEpochSec: isDeparture ? (dep ?? arr) : dep,
            isRealTime: isRt,
            stopId: stopId
        )
    }

    private func extractGoogleStop(_ obj: [String: Any]?, depEpoch: Int64? = nil, arrEpoch: Int64? = nil) -> TransitStop? {
        guard let obj,
              let loc = obj["location"] as? [String: Any],
              let lat = (loc["lat"] as? NSNumber)?.doubleValue,
              let lon = (loc["lng"] as? NSNumber)?.doubleValue else { return nil }
        return TransitStop(
            name: (obj["name"] as? String) ?? "Stop",
            location: GeoPoint(latitude: lat, longitude: lon),
            arrivalEpochSec: arrEpoch,
            departureEpochSec: depEpoch,
            isRealTime: true
        )
    }

    private func mapGtfsMode(_ raw: String) -> TransitLegMode {
        switch raw.uppercased() {
        case "BUS", "COACH": return .bus
        case "TRAM", "LIGHT_RAIL": return .tram
        case "SUBWAY", "METRO": return .subway
        case "RAIL", "REGIONAL_RAIL", "REGIONAL_FAST_RAIL", "LONG_DISTANCE_RAIL", "HIGH_SPEED_RAIL": return .rail
        case "FERRY": return .ferry
        default: return .walk
        }
    }

    private func mapGoogleVehicle(_ raw: String) -> TransitLegMode {
        switch raw.uppercased() {
        case "TRAM", "MONORAIL": return .tram
        case "SUBWAY", "METRO_RAIL": return .subway
        case "HEAVY_RAIL", "COMMUTER_TRAIN", "HIGH_SPEED_TRAIN", "RAIL": return .rail
        case "FERRY": return .ferry
        default: return .bus
        }
    }

    private func sameSummary(_ a: TransitItinerary, _ b: TransitItinerary) -> Bool {
        let al = a.legs.compactMap(\.lineShortName).joined(separator: ",")
        let bl = b.legs.compactMap(\.lineShortName).joined(separator: ",")
        return !al.isEmpty && al == bl && abs(a.startEpochSec - b.startEpochSec) < 300
    }

    private func parseIsoEpoch(_ iso: String) -> Int64? {
        let f1 = ISO8601DateFormatter()
        f1.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = f1.date(from: iso) { return Int64(d.timeIntervalSince1970) }
        let f2 = ISO8601DateFormatter()
        f2.formatOptions = [.withInternetDateTime]
        if let d = f2.date(from: iso) { return Int64(d.timeIntervalSince1970) }
        return nil
    }

    // MARK: - Zero-Key Google Maps Live Web Fallback

    private func fetchGoogleMapsLiveTransit(
        origin: GeoPoint,
        destination: GeoPoint,
        sidewalkSide: SidewalkSide,
        sidewalkOffsetMeters: Double
    ) async throws -> [TransitItinerary] {
        let dirUrlStr = "https://www.google.com/maps/dir/?api=1&origin=\(origin.latitude),\(origin.longitude)&destination=\(destination.latitude),\(destination.longitude)&travelmode=transit"
        guard let dirUrl = URL(string: dirUrlStr) else { return [] }
        let desktopUA = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/125.0.0.0 Safari/537.36"
        var dirReq = URLRequest(url: dirUrl, timeoutInterval: 8)
        dirReq.setValue(desktopUA, forHTTPHeaderField: "User-Agent")
        dirReq.setValue("en-US,en;q=0.9", forHTTPHeaderField: "Accept-Language")
        let (htmlData, dirResp) = try await URLSession.shared.data(for: dirReq)
        guard let http = dirResp as? HTTPURLResponse, (200..<300).contains(http.statusCode),
              let html = String(data: htmlData, encoding: .utf8) else { return [] }

        guard let regex = try? NSRegularExpression(pattern: #"(/maps/preview/directions\?[^"\\]+)"#),
              let match = regex.firstMatch(in: html, range: NSRange(html.startIndex..<html.endIndex, in: html)),
              let pathRange = Range(match.range(at: 1), in: html) else {
            return []
        }
        let previewPath = String(html[pathRange])
            .replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "\\u003d", with: "=")
            .replacingOccurrences(of: "\\u0026", with: "&")
        guard let previewUrl = URL(string: "https://www.google.com\(previewPath)") else { return [] }
        var preReq = URLRequest(url: previewUrl, timeoutInterval: 8)
        preReq.setValue(desktopUA, forHTTPHeaderField: "User-Agent")
        preReq.setValue("en-US,en;q=0.9", forHTTPHeaderField: "Accept-Language")
        let (rawData, preResp) = try await URLSession.shared.data(for: preReq)
        guard let preHttp = preResp as? HTTPURLResponse, (200..<300).contains(preHttp.statusCode),
              var rawStr = String(data: rawData, encoding: .utf8) else { return [] }
        if rawStr.hasPrefix(")]}'") { rawStr = String(rawStr.dropFirst(4)) }
        guard let cleanData = rawStr.data(using: .utf8),
              let root = try? JSONSerialization.jsonObject(with: cleanData) as? [Any],
              let routesWrapper = root[safeIndex: 0] as? [Any],
              let routes = routesWrapper[safeIndex: 1] as? [Any] else { return [] }

        return routes.enumerated().compactMap { idx, elem in
            parseGooglePreviewRoute(index: idx, routeArr: elem as? [Any], origin: origin, destination: destination, sidewalkSide: sidewalkSide, sidewalkOffsetMeters: sidewalkOffsetMeters)
        }
    }

    private func parseGooglePreviewRoute(
        index: Int,
        routeArr: [Any]?,
        origin: GeoPoint,
        destination: GeoPoint,
        sidewalkSide: SidewalkSide,
        sidewalkOffsetMeters: Double
    ) -> TransitItinerary? {
        guard let routeArr, let summary = routeArr[safeIndex: 0] as? [Any] else { return nil }
        let durSec = ((summary[safeIndex: 3] as? [Any])?[safeIndex: 0] as? NSNumber)?.intValue ?? 0
        let distM = ((summary[safeIndex: 2] as? [Any])?[safeIndex: 0] as? NSNumber)?.intValue ?? 0
        let freqText = summary[safeIndex: 1] as? String
        let fareText = (summary[safeIndex: 11] as? [Any])?[safeIndex: 1] as? String
        let timesArr = summary[safeIndex: 5] as? [Any]
        let startEpoch = ((timesArr?[safeIndex: 0] as? [Any])?[safeIndex: 0] as? NSNumber)?.int64Value ?? Int64(Date().timeIntervalSince1970)
        let endEpoch = ((timesArr?[safeIndex: 1] as? [Any])?[safeIndex: 0] as? NSNumber)?.int64Value ?? (startEpoch + Int64(durSec))

        guard let outer1 = routeArr[safeIndex: 1] as? [Any],
              let inner0 = outer1[safeIndex: 0] as? [Any],
              let rawLegs = inner0[safeIndex: 1] as? [Any] else { return nil }

        let signedOffset = sidewalkSide.signedOffset(meters: sidewalkOffsetMeters)
        var parsedLegs: [TransitLeg] = []
        for elem in rawLegs {
            guard let legArr = elem as? [Any],
                  let legMeta = legArr[safeIndex: 0] as? [Any] else { continue }
            let lDur = ((legMeta[safeIndex: 3] as? [Any])?[safeIndex: 0] as? NSNumber)?.intValue ?? 60
            let lDist = ((legMeta[safeIndex: 2] as? [Any])?[safeIndex: 0] as? NSNumber)?.intValue ?? 0
            let legTimes = legMeta[safeIndex: 5] as? [Any]
            let depEpoch = ((legTimes?[safeIndex: 0] as? [Any])?[safeIndex: 0] as? NSNumber)?.int64Value ?? startEpoch
            let schedDepEpoch = ((legTimes?[safeIndex: 4] as? [Any])?[safeIndex: 0] as? NSNumber)?.int64Value
            let arrEpoch = ((legTimes?[safeIndex: 1] as? [Any])?[safeIndex: 0] as? NSNumber)?.int64Value ?? (depEpoch + Int64(lDur))

            if let transitInfo = legArr[safeIndex: 5] as? [Any], transitInfo.count >= 2 {
                let depStopArr = transitInfo[safeIndex: 0] as? [Any]
                let arrStopArr = transitInfo[safeIndex: 1] as? [Any]
                let depCoord = extractGooglePreviewCoord(depStopArr?[safeIndex: 4])
                let arrCoord = extractGooglePreviewCoord(arrStopArr?[safeIndex: 4])
                var interStops: [TransitStop] = []
                if let rawInter = transitInfo[safeIndex: 7] as? [Any] {
                    for sElem in rawInter {
                        guard let sArr = sElem as? [Any],
                              let sCoord = extractGooglePreviewCoord(sArr[safeIndex: 4]) else { continue }
                        let sArrE = ((sArr[safeIndex: 2] as? [Any])?[safeIndex: 0] as? NSNumber)?.int64Value
                        let sDepE = ((sArr[safeIndex: 3] as? [Any])?[safeIndex: 0] as? NSNumber)?.int64Value
                        interStops.append(TransitStop(
                            name: (sArr[safeIndex: 0] as? String) ?? "Stop",
                            code: sArr[safeIndex: 1] as? String,
                            location: sCoord,
                            arrivalEpochSec: sArrE,
                            departureEpochSec: sDepE,
                            isRealTime: true
                        ))
                    }
                }
                let chips = legMeta[safeIndex: 14] as? [Any]
                let modeDesc = (((chips?[safeIndex: 0] as? [Any])?[safeIndex: 2] as? [Any])?[safeIndex: 3] as? String) ?? ""
                let lineShort = ((chips?[safeIndex: 1] as? [Any])?[safeIndex: 1] as? [Any])?[safeIndex: 0] as? String
                let colorHex = ((chips?[safeIndex: 1] as? [Any])?[safeIndex: 1] as? [Any])?[safeIndex: 2] as? String
                let textHex = ((chips?[safeIndex: 1] as? [Any])?[safeIndex: 1] as? [Any])?[safeIndex: 3] as? String
                let headsign = ((chips?[safeIndex: 2] as? [Any])?[safeIndex: 1] as? [Any])?[safeIndex: 0] as? String
                let poly = [depCoord].compactMap { $0 } + interStops.map(\.location) + [arrCoord].compactMap { $0 }
                let delayMin = schedDepEpoch.flatMap { $0 > 0 ? Int((depEpoch - $0) / 60) : nil }
                parsedLegs.append(TransitLeg(
                    mode: mapGoogleModeDesc(modeDesc),
                    lineShortName: lineShort,
                    lineName: lineShort,
                    headsign: headsign,
                    colorHex: colorHex,
                    textColorHex: textHex,
                    durationSeconds: lDur,
                    distanceMeters: max(lDist, Int(GeoMath.totalDistance(poly))),
                    startEpochSec: depEpoch,
                    endEpochSec: arrEpoch,
                    isRealTime: true,
                    delayMinutes: delayMin,
                    boardingStop: depCoord.map { TransitStop(name: (depStopArr?[safeIndex: 0] as? String) ?? "Boarding Stop", code: depStopArr?[safeIndex: 1] as? String, location: $0, departureEpochSec: depEpoch, isRealTime: true) },
                    alightingStop: arrCoord.map { TransitStop(name: (arrStopArr?[safeIndex: 0] as? String) ?? "Alighting Stop", code: arrStopArr?[safeIndex: 1] as? String, location: $0, arrivalEpochSec: arrEpoch, isRealTime: true) },
                    intermediateStops: interStops,
                    polyline: poly
                ))
            } else {
                var walkPts: [GeoPoint] = []
                if let walkSteps = legArr[safeIndex: 1] as? [Any] {
                    for sElem in walkSteps {
                        let meta = (sElem as? [Any])?[safeIndex: 0] as? [Any]
                        let cc = meta?[safeIndex: 7] as? [Any]
                        let c = extractGooglePreviewCoord(cc?[safeIndex: 2])
                            ?? extractGooglePreviewCoord((cc?[safeIndex: 1] as? [Any])?[safeIndex: 1])
                        if let c {
                            if let prev = walkPts.last {
                                if GeoMath.distanceMeters(from: prev, to: c) > 3.0 { walkPts.append(c) }
                            } else {
                                walkPts.append(c)
                            }
                        }
                    }
                }
                if walkPts.count >= 2 {
                    walkPts = PolylineSmoother.roundCorners(walkPts)
                    if abs(signedOffset) > 0.1 {
                        walkPts = PolylineSmoother.offsetToSidewalk(walkPts, lateralMeters: signedOffset)
                    }
                }
                parsedLegs.append(TransitLeg(
                    mode: .walk,
                    durationSeconds: lDur,
                    distanceMeters: lDist > 0 ? lDist : Int(GeoMath.totalDistance(walkPts)),
                    startEpochSec: depEpoch,
                    endEpochSec: arrEpoch,
                    polyline: walkPts
                ))
            }
        }
        guard !parsedLegs.isEmpty else { return nil }
        for idx in parsedLegs.indices where parsedLegs[idx].mode == .walk {
            let prevEnd = idx > 0 ? (parsedLegs[idx - 1].alightingStop?.location ?? parsedLegs[idx - 1].polyline.last ?? origin) : origin
            let nextStart = idx < parsedLegs.count - 1 ? (parsedLegs[idx + 1].boardingStop?.location ?? parsedLegs[idx + 1].polyline.first ?? destination) : destination
            if parsedLegs[idx].polyline.isEmpty {
                parsedLegs[idx].polyline = [prevEnd, nextStart]
            } else {
                if let f = parsedLegs[idx].polyline.first, GeoMath.distanceMeters(from: f, to: prevEnd) > 20 {
                    parsedLegs[idx].polyline.insert(prevEnd, at: 0)
                }
                if let l = parsedLegs[idx].polyline.last, GeoMath.distanceMeters(from: l, to: nextStart) > 20 {
                    parsedLegs[idx].polyline.append(nextStart)
                }
            }
        }
        let transfers = max(0, parsedLegs.filter { $0.mode.isTransit }.count - 1)
        return TransitItinerary(
            id: "gmaps-\(index)",
            source: "Google Maps Live",
            durationSeconds: durSec > 0 ? durSec : parsedLegs.reduce(0) { $0 + $1.durationSeconds },
            distanceMeters: distM > 0 ? distM : parsedLegs.reduce(0) { $0 + $1.distanceMeters },
            transfers: transfers,
            startEpochSec: startEpoch,
            endEpochSec: endEpoch,
            fareText: fareText,
            frequencyText: freqText,
            isRealTime: parsedLegs.contains { $0.isRealTime },
            legs: parsedLegs
        )
    }

    private func extractGooglePreviewCoord(_ elem: Any?) -> GeoPoint? {
        guard let arr = elem as? [Any],
              let lat = (arr[safeIndex: 2] as? NSNumber)?.doubleValue,
              let lon = (arr[safeIndex: 3] as? NSNumber)?.doubleValue else { return nil }
        return GeoPoint(latitude: lat, longitude: lon)
    }

    private func mapGoogleModeDesc(_ desc: String) -> TransitLegMode {
        let lower = desc.lowercased()
        if lower.contains("light rail") || lower.contains("tram") || lower.contains("streetcar") { return .tram }
        if lower.contains("subway") || lower.contains("metro") || lower.contains("underground") { return .subway }
        if lower.contains("train") || lower.contains("rail") { return .rail }
        if lower.contains("ferry") { return .ferry }
        return .bus
    }
}

private extension Array {
    subscript(safeIndex index: Int) -> Element? {
        indices.contains(index) ? self[index] : nil
    }
}
