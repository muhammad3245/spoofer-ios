import Foundation

public enum GPXCodecError: LocalizedError {
    case emptyTrack

    public var errorDescription: String? {
        switch self {
        case .emptyTrack: return "No track points (<trkpt>, <rtept>, or <wpt>) found in GPX."
        }
    }
}

public enum GPXCodec {
    public static func parse(_ data: Data) throws -> [GeoPoint] {
        let text = String(decoding: data, as: UTF8.self)
        var coords: [GeoPoint] = []
        let range = NSRange(text.startIndex..<text.endIndex, in: text)

        let latFirst = #"lat\s*=\s*"([^"]+)"[^>]*lon\s*=\s*"([^"]+)""#
        if let regex = try? NSRegularExpression(pattern: latFirst) {
            regex.enumerateMatches(in: text, range: range) { match, _, _ in
                guard let match,
                      let latR = Range(match.range(at: 1), in: text),
                      let lonR = Range(match.range(at: 2), in: text),
                      let lat = Double(text[latR]),
                      let lon = Double(text[lonR]) else { return }
                coords.append(GeoPoint(latitude: lat, longitude: lon))
            }
        }

        if coords.isEmpty {
            let lonFirst = #"lon\s*=\s*"([^"]+)"[^>]*lat\s*=\s*"([^"]+)""#
            if let alt = try? NSRegularExpression(pattern: lonFirst) {
                alt.enumerateMatches(in: text, range: range) { match, _, _ in
                    guard let match,
                          let lonR = Range(match.range(at: 1), in: text),
                          let latR = Range(match.range(at: 2), in: text),
                          let lon = Double(text[lonR]),
                          let lat = Double(text[latR]) else { return }
                    coords.append(GeoPoint(latitude: lat, longitude: lon))
                }
            }
        }

        guard !coords.isEmpty else {
            throw GPXCodecError.emptyTrack
        }
        return coords
    }

    public static func export(_ coordinates: [GeoPoint], name: String = "SpooferPro Route") -> String {
        let escapedName = name
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
        var body = """
        <?xml version="1.0" encoding="UTF-8"?>
        <gpx version="1.1" creator="SpooferPro iOS" xmlns="http://www.topografix.com/GPX/1/1">
          <trk>
            <name>\(escapedName)</name>
            <trkseg>

        """
        for c in coordinates {
            body += String(format: "      <trkpt lat=\"%.6f\" lon=\"%.6f\"></trkpt>\n", c.latitude, c.longitude)
        }
        body += """
            </trkseg>
          </trk>
        </gpx>
        """
        return body
    }
}
