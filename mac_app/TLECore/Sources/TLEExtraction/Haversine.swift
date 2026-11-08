import Foundation
import TLEModels

/// Great-circle distance helpers.
public enum Haversine {
    /// Mean Earth radius in km (same constant as the Python implementation).
    public static let earthRadiusKm = 6371.0088

    /// Great-circle distance in kilometres between two coordinates.
    public static func distanceKm(_ a: Coordinate, _ b: Coordinate) -> Double {
        let p1 = a.latitude * .pi / 180, p2 = b.latitude * .pi / 180
        let dp = p2 - p1
        let dl = (b.longitude - a.longitude) * .pi / 180
        let h = sin(dp / 2) * sin(dp / 2) + cos(p1) * cos(p2) * sin(dl / 2) * sin(dl / 2)
        return 2 * earthRadiusKm * asin(min(1.0, h.squareRoot()))
    }
}
