import Foundation

public enum LocationLinkParser {
    private static let patterns: [String] = [
        // Google Maps canonical place coordinates (!3dLAT!4dLNG)
        #"!3d(-?\d+(?:\.\d+)?)!4d(-?\d+(?:\.\d+)?)"#,
        // @lat,lng in Google Maps URL path
        #"@(-?\d+(?:\.\d+)?),(-?\d+(?:\.\d+)?)"#,
        // geo:lat,lng URI
        #"geo:(-?\d+(?:\.\d+)?),(-?\d+(?:\.\d+)?)"#,
        // Apple Maps / OpenStreetMap / Google query params
        #"[?&](?:q|ll|query|mlat|destination|center|daddr|saddr)=(-?\d+(?:\.\d+)?)(?:,|%2[Cc])(-?\d+(?:\.\d+)?)"#,
        // OpenStreetMap #map=zoom/lat/lng
        #"#map=\d+/(-?\d+(?:\.\d+)?)/(-?\d+(?:\.\d+)?)"#,
        // Plain decimal coordinates: "51.0447, -114.0719" or "51.0447 -114.0719"
        #"^\s*(-?\d{1,2}(?:\.\d+)?)\s*[,;\s]\s*(-?\d{1,3}(?:\.\d+)?)\s*$"#,
    ]

    public static func parse(_ rawInput: String) -> GeoPoint? {
        let input = rawInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !input.isEmpty else { return nil }
        let fullRange = NSRange(input.startIndex..<input.endIndex, in: input)

        for pattern in patterns {
            guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else {
                continue
            }
            let matches = regex.matches(in: input, range: fullRange)
            for match in matches.reversed() {
                guard match.numberOfRanges >= 3,
                      let latRange = Range(match.range(at: 1), in: input),
                      let lonRange = Range(match.range(at: 2), in: input),
                      let lat = Double(input[latRange]),
                      let lon = Double(input[lonRange]),
                      isValid(latitude: lat, longitude: lon) else {
                    continue
                }
                return GeoPoint(latitude: lat, longitude: lon)
            }
        }
        return parseDMS(input)
    }

    public static func needsShortLinkResolution(_ input: String) -> Bool {
        let lower = input.lowercased()
        return lower.contains("maps.app.goo.gl/") || lower.contains("goo.gl/maps/")
    }

    private static func parseDMS(_ input: String) -> GeoPoint? {
        let pattern = #"(\d{1,3})°(\d{1,2})'(\d{1,2}(?:\.\d+)?)"?\s*([NSns])\s+(\d{1,3})°(\d{1,2})'(\d{1,2}(?:\.\d+)?)"?\s*([EWew])"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
        let range = NSRange(input.startIndex..<input.endIndex, in: input)
        guard let match = regex.firstMatch(in: input, range: range),
              match.numberOfRanges == 9,
              let latD = doubleSlice(match, 1, in: input),
              let latM = doubleSlice(match, 2, in: input),
              let latS = doubleSlice(match, 3, in: input),
              let latHem = stringSlice(match, 4, in: input),
              let lonD = doubleSlice(match, 5, in: input),
              let lonM = doubleSlice(match, 6, in: input),
              let lonS = doubleSlice(match, 7, in: input),
              let lonHem = stringSlice(match, 8, in: input) else {
            return nil
        }

        let latSign = latHem.uppercased() == "S" ? -1.0 : 1.0
        let lonSign = lonHem.uppercased() == "W" ? -1.0 : 1.0
        let lat = latSign * (latD + latM / 60.0 + latS / 3600.0)
        let lon = lonSign * (lonD + lonM / 60.0 + lonS / 3600.0)
        guard isValid(latitude: lat, longitude: lon) else { return nil }
        return GeoPoint(latitude: lat, longitude: lon)
    }

    private static func doubleSlice(_ match: NSTextCheckingResult, _ idx: Int, in text: String) -> Double? {
        guard let r = Range(match.range(at: idx), in: text) else { return nil }
        return Double(text[r])
    }

    private static func stringSlice(_ match: NSTextCheckingResult, _ idx: Int, in text: String) -> String? {
        guard let r = Range(match.range(at: idx), in: text) else { return nil }
        return String(text[r])
    }

    private static func isValid(latitude: Double, longitude: Double) -> Bool {
        (-90.0...90.0).contains(latitude) && (-180.0...180.0).contains(longitude)
    }
}
