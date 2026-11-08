import Foundation
import TLEModels

/// Plausibility rules for GPS coordinates, shared by every reader.
public enum GPSValidator {
    /// Finite, in range, and not the (0, 0) "no fix" placeholder some cameras write.
    public static func isValid(latitude: Double, longitude: Double) -> Bool {
        guard latitude.isFinite, longitude.isFinite else { return false }
        guard abs(latitude) <= 90, abs(longitude) <= 180 else { return false }
        if abs(latitude) < 1e-6 && abs(longitude) < 1e-6 { return false }
        return true
    }

    /// Returns a coordinate only when it passes `isValid`.
    public static func validated(latitude: Double, longitude: Double) -> Coordinate? {
        isValid(latitude: latitude, longitude: longitude)
            ? Coordinate(latitude: latitude, longitude: longitude) : nil
    }
}
