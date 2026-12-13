import CoreLocation
import Foundation
import SpooferProCore

struct SearchSuggestion: Identifiable, Equatable, Sendable {
    var id: String { "\(title)-\(latitude)-\(longitude)" }
    let title: String
    let subtitle: String
    let coordinate: CLLocationCoordinate2D

    var latitude: Double { coordinate.latitude }
    var longitude: Double { coordinate.longitude }

    static func == (lhs: SearchSuggestion, rhs: SearchSuggestion) -> Bool {
        lhs.title == rhs.title &&
        abs(lhs.latitude - rhs.latitude) < 1e-6 &&
        abs(lhs.longitude - rhs.longitude) < 1e-6
    }
}

actor GeocodingService {
    static let shared = GeocodingService()
    private var reverseCache: [String: String] = [:]

    func resolveInputOrSearch(query: String, bias: CLLocationCoordinate2D?) async -> [SearchSuggestion] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 2 else { return [] }

        var candidateText = trimmed
        if LocationLinkParser.needsShortLinkResolution(trimmed), let expanded = await resolveShortURL(trimmed) {
            candidateText = expanded
        }

        if let parsed = LocationLinkParser.parse(candidateText) {
            let coord = CLLocationCoordinate2D(latitude: parsed.latitude, longitude: parsed.longitude)
            let name = await reverseGeocode(coord)
            return [SearchSuggestion(title: name, subtitle: "Resolved from pasted link/coordinates", coordinate: coord)]
        }

        if let arc = try? await searchArcGIS(query: trimmed, bias: bias), !arc.isEmpty {
            return deduplicate(arc)
        }
        if let nom = try? await searchNominatim(query: trimmed, bias: bias), !nom.isEmpty {
            return deduplicate(nom)
        }
        if let pho = try? await searchPhoton(query: trimmed, bias: bias), !pho.isEmpty {
            return deduplicate(pho)
        }
        return []
    }

    func reverseGeocode(_ coord: CLLocationCoordinate2D) async -> String {
        let key = String(format: "%.4f,%.4f", coord.latitude, coord.longitude)
        if let cached = reverseCache[key] { return cached }

        let urlStr = "https://nominatim.openstreetmap.org/reverse?format=jsonv2&lat=\(coord.latitude)&lon=\(coord.longitude)"
        if let url = URL(string: urlStr) {
            var req = URLRequest(url: url, timeoutInterval: 4)
            req.setValue("SpooferProiOS/1.0", forHTTPHeaderField: "User-Agent")
            if let (data, _) = try? await URLSession.shared.data(for: req),
               let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let display = obj["display_name"] as? String,
               !display.isEmpty {
                let short = display.split(separator: ",").prefix(3).joined(separator: ",")
                reverseCache[key] = short
                return short
            }
        }
        return String(format: "%.5f, %.5f", coord.latitude, coord.longitude)
    }

    private func resolveShortURL(_ raw: String) async -> String? {
        guard let url = URL(string: raw) else { return nil }
        var req = URLRequest(url: url, timeoutInterval: 5)
        req.httpMethod = "HEAD"
        if let (_, resp) = try? await URLSession.shared.data(for: req), let finalUrl = resp.url?.absoluteString {
            return finalUrl
        }
        return nil
    }

    private func searchArcGIS(query: String, bias: CLLocationCoordinate2D?) async throws -> [SearchSuggestion] {
        var urlStr = "https://geocode.arcgis.com/arcgis/rest/services/World/GeocodeServer/findAddressCandidates?f=json&maxLocations=8&outFields=PlaceName,Place_addr&SingleLine=\(query.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? "")"
        if let bias {
            urlStr += "&location=\(bias.longitude),\(bias.latitude)"
        }
        guard let url = URL(string: urlStr) else { return [] }
        let (data, _) = try await URLSession.shared.data(for: URLRequest(url: url, timeoutInterval: 4.5))
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let candidates = json["candidates"] as? [[String: Any]] else { return [] }
        return candidates.compactMap { item in
            guard let loc = item["location"] as? [String: Any],
                  let x = (loc["x"] as? NSNumber)?.doubleValue,
                  let y = (loc["y"] as? NSNumber)?.doubleValue else { return nil }
            let attrs = item["attributes"] as? [String: Any]
            let title = (attrs?["PlaceName"] as? String).flatMap { $0.isEmpty ? nil : $0 }
                ?? (item["address"] as? String)
                ?? String(format: "%.5f, %.5f", y, x)
            let subtitle = (attrs?["Place_addr"] as? String).flatMap { $0.isEmpty ? nil : $0 }
                ?? (item["address"] as? String)
                ?? ""
            return SearchSuggestion(title: title, subtitle: subtitle, coordinate: CLLocationCoordinate2D(latitude: y, longitude: x))
        }
    }

    private func searchNominatim(query: String, bias: CLLocationCoordinate2D?) async throws -> [SearchSuggestion] {
        let encoded = query.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? ""
        var urlStr = "https://nominatim.openstreetmap.org/search?format=jsonv2&limit=8&q=\(encoded)"
        if let bias {
            let vb = "\(bias.longitude - 0.6),\(bias.latitude + 0.6),\(bias.longitude + 0.6),\(bias.latitude - 0.6)"
            urlStr += "&viewbox=\(vb)"
        }
        guard let url = URL(string: urlStr) else { return [] }
        var req = URLRequest(url: url, timeoutInterval: 4.5)
        req.setValue("SpooferProiOS/1.0", forHTTPHeaderField: "User-Agent")
        let (data, _) = try await URLSession.shared.data(for: req)
        guard let arr = try JSONSerialization.jsonObject(with: data) as? [[String: Any]] else { return [] }
        return arr.compactMap { item in
            guard let latStr = item["lat"] as? String, let lonStr = item["lon"] as? String,
                  let lat = Double(latStr), let lon = Double(lonStr) else { return nil }
            let display = (item["display_name"] as? String) ?? ""
            let parts = display.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
            let title = (item["name"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? parts.first ?? display
            let subtitle = parts.dropFirst().prefix(3).joined(separator: ", ")
            return SearchSuggestion(title: title, subtitle: subtitle, coordinate: CLLocationCoordinate2D(latitude: lat, longitude: lon))
        }
    }

    private func searchPhoton(query: String, bias: CLLocationCoordinate2D?) async throws -> [SearchSuggestion] {
        let encoded = query.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? ""
        var urlStr = "https://photon.komoot.io/api/?limit=8&q=\(encoded)"
        if let bias {
            urlStr += "&lat=\(bias.latitude)&lon=\(bias.longitude)"
        }
        guard let url = URL(string: urlStr) else { return [] }
        let (data, _) = try await URLSession.shared.data(for: URLRequest(url: url, timeoutInterval: 4.0))
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let features = json["features"] as? [[String: Any]] else { return [] }
        return features.compactMap { feat in
            guard let geom = feat["geometry"] as? [String: Any],
                  let coords = geom["coordinates"] as? [NSNumber],
                  coords.count >= 2 else { return nil }
            let props = feat["properties"] as? [String: Any]
            let title = (props?["name"] as? String) ?? (props?["street"] as? String) ?? "Place"
            let city = [props?["city"] as? String, props?["country"] as? String].compactMap { $0 }.joined(separator: ", ")
            return SearchSuggestion(
                title: title,
                subtitle: city,
                coordinate: CLLocationCoordinate2D(latitude: coords[1].doubleValue, longitude: coords[0].doubleValue)
            )
        }
    }

    private func deduplicate(_ list: [SearchSuggestion]) -> [SearchSuggestion] {
        var unique: [SearchSuggestion] = []
        for item in list {
            let exists = unique.contains { existing in
                abs(existing.latitude - item.latitude) < 0.0004 &&
                abs(existing.longitude - item.longitude) < 0.0004
            }
            if !exists { unique.append(item) }
        }
        return unique
    }
}
