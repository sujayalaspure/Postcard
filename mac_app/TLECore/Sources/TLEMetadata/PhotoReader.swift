import Foundation
import ImageIO
import TLEModels

/// Reads GPS and capture time from photos with ImageIO, without decoding pixels.
public struct PhotoReader: MetadataReader {
    public init() {}

    public func read(_ file: MediaFile) async -> ExtractedMetadata {
        Self.readSync(file)
    }

    static func readSync(_ file: MediaFile) -> ExtractedMetadata {
        var result = ExtractedMetadata()
        var props: [String: Any] = [:]
        let options = [kCGImageSourceShouldCache: false] as CFDictionary
        if let source = CGImageSourceCreateWithURL(file.url as CFURL, options),
           let raw = CGImageSourceCopyPropertiesAtIndex(source, 0, options) as? [String: Any] {
            props = raw
        }
        let gps = props[kCGImagePropertyGPSDictionary as String] as? [String: Any]
        let exif = props[kCGImagePropertyExifDictionary as String] as? [String: Any]
        let tiff = props[kCGImagePropertyTIFFDictionary as String] as? [String: Any]

        result.cameraModel = CameraModelFormatter.format(
            make: tiff?[kCGImagePropertyTIFFMake as String] as? String,
            model: tiff?[kCGImagePropertyTIFFModel as String] as? String
        )

        if let gps, let c = coordinate(fromGPS: gps) {
            result.coordinate = c
            result.gpsSource = .metadata
        }

        let offsetOriginal = DateParsing.parseOffsetMinutes(exif?["OffsetTimeOriginal"] as? String)
        let offsetDigitized = DateParsing.parseOffsetMinutes(exif?["OffsetTimeDigitized"] as? String)

        func set(_ p: ParsedDate, _ source: DateSource, fallbackOffset: Int? = nil) {
            result.captured = p.local
            result.utcOffsetMinutes = p.utcOffsetMinutes ?? fallbackOffset
            result.dateSource = source
        }

        if let p = DateParsing.parse(exif?[kCGImagePropertyExifDateTimeOriginal as String] as? String) {
            set(p, .exifOriginal, fallbackOffset: offsetOriginal)
        } else if let p = DateParsing.parse(exif?[kCGImagePropertyExifDateTimeDigitized as String] as? String) {
            set(p, .exifDigitized, fallbackOffset: offsetDigitized)
        } else if let f = DateParsing.fromFilename((file.path as NSString).lastPathComponent) {
            result.captured = f.local
            result.dateSource = .filename
        } else if let p = DateParsing.parse(tiff?[kCGImagePropertyTIFFDateTime as String] as? String) {
            set(p, .tiffDateTime)
        } else if file.mtime > 0 {
            result.captured = LocalDateTime(date: Date(timeIntervalSince1970: file.mtime))
            result.dateSource = .mtime
        }
        return result
    }

    static func coordinate(fromGPS gps: [String: Any]) -> Coordinate? {
        func number(_ key: CFString) -> Double? {
            let v = gps[key as String]
            if let d = v as? Double { return d }
            if let n = v as? NSNumber { return n.doubleValue }
            if let s = v as? String { return Double(s) }
            return nil
        }
        guard var lat = number(kCGImagePropertyGPSLatitude), var lon = number(kCGImagePropertyGPSLongitude),
              GPSValidator.isValid(latitude: lat, longitude: lon) else { return nil }
        let latRef = (gps[kCGImagePropertyGPSLatitudeRef as String] as? String)?.uppercased() ?? "N"
        let lonRef = (gps[kCGImagePropertyGPSLongitudeRef as String] as? String)?.uppercased() ?? "E"
        if latRef.hasPrefix("S") { lat = -abs(lat) }
        if lonRef.hasPrefix("W") { lon = -abs(lon) }
        return GPSValidator.validated(latitude: lat, longitude: lon)
    }
}
