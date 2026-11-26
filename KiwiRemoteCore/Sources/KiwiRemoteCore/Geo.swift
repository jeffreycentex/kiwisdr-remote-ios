import Foundation

/// A point on the Earth in degrees.
public struct GeoPoint: Sendable, Equatable, Hashable, Codable {
    public var latitude: Double
    public var longitude: Double

    public init(latitude: Double, longitude: Double) {
        self.latitude = latitude
        self.longitude = longitude
    }
}

/// Distances and location parsing.
public enum Geo {
    /// Mean Earth radius used for distances.
    static let earthRadiusKm = 6371.0088

    /// Great-circle distance in km (haversine, radius 6371.0088 km).
    public static func distanceKm(_ a: GeoPoint, _ b: GeoPoint) -> Double {
        let lat1 = a.latitude * .pi / 180
        let lat2 = b.latitude * .pi / 180
        let dLat = (b.latitude - a.latitude) * .pi / 180
        let dLon = (b.longitude - a.longitude) * .pi / 180
        let sinLat = sin(dLat / 2)
        let sinLon = sin(dLon / 2)
        let h = sinLat * sinLat + cos(lat1) * cos(lat2) * sinLon * sinLon
        // Rounding can push h a hair outside 0...1 for antipodal points.
        let clamped = min(max(h, 0), 1)
        return 2 * earthRadiusKm * asin(clamped.squareRoot())
    }

    /// Center of a Maidenhead square: 2, 4, 6 or 8 characters
    /// (e.g. "EL09", "EL09rq", "EL09rq45"), case-insensitive; nil if invalid.
    /// Surrounding whitespace is ignored.
    public static func point(maidenhead: String) -> GeoPoint? {
        let text = maidenhead.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        let chars = Array(text.unicodeScalars)
        guard [2, 4, 6, 8].contains(chars.count) else {
            return nil
        }

        // Value of a letter in "A"...last, or of a digit, as 0-based index.
        func letter(_ scalar: Unicode.Scalar, last: Unicode.Scalar) -> Int? {
            guard scalar.value >= 65, scalar.value <= last.value else { return nil }
            return Int(scalar.value - 65)
        }
        func digit(_ scalar: Unicode.Scalar) -> Int? {
            guard scalar.value >= 48, scalar.value <= 57 else { return nil }
            return Int(scalar.value - 48)
        }

        guard let fieldLon = letter(chars[0], last: "R"),
              let fieldLat = letter(chars[1], last: "R") else {
            return nil
        }
        var longitude = -180 + Double(fieldLon) * 20
        var latitude = -90 + Double(fieldLat) * 10
        var cellLon = 20.0
        var cellLat = 10.0

        if chars.count >= 4 {
            guard let lon = digit(chars[2]), let lat = digit(chars[3]) else { return nil }
            cellLon = 2
            cellLat = 1
            longitude += Double(lon) * cellLon
            latitude += Double(lat) * cellLat
        }
        if chars.count >= 6 {
            guard let lon = letter(chars[4], last: "X"),
                  let lat = letter(chars[5], last: "X") else { return nil }
            cellLon = 2.0 / 24
            cellLat = 1.0 / 24
            longitude += Double(lon) * cellLon
            latitude += Double(lat) * cellLat
        }
        if chars.count >= 8 {
            guard let lon = digit(chars[6]), let lat = digit(chars[7]) else { return nil }
            cellLon = 2.0 / 240
            cellLat = 1.0 / 240
            longitude += Double(lon) * cellLon
            latitude += Double(lat) * cellLat
        }
        return GeoPoint(latitude: latitude + cellLat / 2, longitude: longitude + cellLon / 2)
    }

    /// "29.67, -98.12" or "(29.67, -98.12)" → GeoPoint, range-checked
    /// (latitude −90...90, longitude −180...180). Whitespace is tolerated.
    public static func point(latLon text: String) -> GeoPoint? {
        var body = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if body.hasPrefix("(") {
            guard body.hasSuffix(")"), body.count >= 2 else { return nil }
            body = String(body.dropFirst().dropLast())
        } else if body.hasSuffix(")") {
            return nil
        }
        let parts = body.split(separator: ",", omittingEmptySubsequences: false)
        guard parts.count == 2,
              let latitude = parseNumber(String(parts[0])),
              let longitude = parseNumber(String(parts[1])) else {
            return nil
        }
        guard (-90...90).contains(latitude), (-180...180).contains(longitude) else {
            return nil
        }
        return GeoPoint(latitude: latitude, longitude: longitude)
    }

    /// A plain decimal number ("-98.12", "29", "+1.5"), trimmed; no
    /// exponents, "inf" or "nan".
    static func parseNumber(_ text: String) -> Double? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              trimmed.unicodeScalars.allSatisfy({ "0123456789.+-".unicodeScalars.contains($0) }),
              let value = Double(trimmed), value.isFinite else {
            return nil
        }
        return value
    }
}
