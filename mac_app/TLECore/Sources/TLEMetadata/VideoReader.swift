import AVFoundation
import Foundation
import TLEModels

/// Parser for ISO 6709 location strings as written by QuickTime ("+14.0927+074.4877+095.000/").
public enum ISO6709 {
    private static let re = try! NSRegularExpression(
        pattern: #"^\s*([+\-]\d+(?:\.\d+)?)([+\-]\d+(?:\.\d+)?)(?:[+\-]\d+(?:\.\d+)?)?(?:CRS\w+)?/?\s*$"#)

    public static func parse(_ value: String) -> Coordinate? {
        let ns = value as NSString
        guard let m = re.firstMatch(in: value, range: NSRange(location: 0, length: ns.length)),
              let lat = Double(ns.substring(with: m.range(at: 1))),
              let lon = Double(ns.substring(with: m.range(at: 2))) else { return nil }
        return GPSValidator.validated(latitude: lat, longitude: lon)
    }
}

/// Reads GPS and capture time from videos via AVFoundation metadata plus DJI sidecars.
public struct VideoReader: MetadataReader {
    public init() {}

    public func read(_ file: MediaFile) async -> ExtractedMetadata {
        var result = ExtractedMetadata()
        let url = file.url
        let name = (file.path as NSString).lastPathComponent
        let asset = AVURLAsset(url: url)

        var items: [AVMetadataItem] = (try? await asset.load(.metadata)) ?? []
        func find(_ ids: [AVMetadataIdentifier]) -> AVMetadataItem? {
            items.first { item in item.identifier.map(ids.contains) ?? false }
        }
        let locIDs: [AVMetadataIdentifier] = [.quickTimeMetadataLocationISO6709]
        let dateIDs: [AVMetadataIdentifier] = [.quickTimeMetadataCreationDate]
        let modelIDs: [AVMetadataIdentifier] = [.quickTimeMetadataModel, .commonIdentifierModel]
        let makeIDs: [AVMetadataIdentifier] = [.quickTimeMetadataMake, .commonIdentifierMake]
        if find(locIDs) == nil || find(dateIDs) == nil || find(modelIDs) == nil,
           let formats = try? await asset.load(.availableMetadataFormats) {
            for format in formats {
                if let more = try? await asset.loadMetadata(for: format) { items += more }
            }
        }

        if let cmDuration = try? await asset.load(.duration) {
            let sec = CMTimeGetSeconds(cmDuration)
            if sec.isFinite && sec > 0 {
                result.durationSec = sec
            }
        }

        let qtMake = await Self.firstString(in: items, matching: makeIDs)
        let qtModel = await Self.firstString(in: items, matching: modelIDs)
        result.cameraModel = CameraModelFormatter.format(make: qtMake, model: qtModel)

        // GPS
        if let item = find(locIDs), let s = try? await item.load(.stringValue), let c = ISO6709.parse(s) {
            result.coordinate = c
            result.gpsSource = .metadata
        } else if let item = find([.commonIdentifierLocation]), let s = try? await item.load(.stringValue),
                  let c = ISO6709.parse(s) {
            result.coordinate = c
            result.gpsSource = .metadata
        }

        let filenameDate = DateParsing.fromFilename(name)
        var quicktimeDate: ParsedDate?
        if let item = find(dateIDs), let s = try? await item.load(.stringValue), let p = DateParsing.parse(s) {
            quicktimeDate = p
        }

        // Only probe/read the .SRT sidecar if QuickTime metadata lacked GPS or capture date.
        let srt: DJISRTParser.Result?
        if result.coordinate == nil || quicktimeDate == nil {
            srt = DJISRTParser.sidecarURL(forVideoAt: url).map { DJISRTParser.read(url: $0) }
        } else {
            srt = nil
        }
        if result.coordinate == nil, let c = srt?.coordinate {
            result.coordinate = c
            result.gpsSource = .srt
        }

        func set(_ local: LocalDateTime, _ offset: Int?, _ source: DateSource) {
            result.captured = local
            result.utcOffsetMinutes = offset
            result.dateSource = source
        }

        if let p = quicktimeDate {
            set(p.local, p.utcOffsetMinutes, .quicktimeCreation)
        } else if let t = srt?.captured {
            set(t, nil, .srt)
        } else if let f = filenameDate, f.hasTimeComponent {
            set(f.local, nil, .filename)
        } else if let p = await Self.assetCreationDate(asset) {
            set(p.local, p.utcOffsetMinutes, .quicktimeUTC)
        } else if let f = filenameDate {
            set(f.local, nil, .filename)
        } else if file.mtime > 0 {
            set(LocalDateTime(date: Date(timeIntervalSince1970: file.mtime)), nil, .mtime)
        }
        return result
    }

    private static func firstString(in items: [AVMetadataItem], matching ids: [AVMetadataIdentifier]) async -> String? {
        for id in ids {
            if let item = items.first(where: { $0.identifier == id }),
               let value = try? await item.load(.stringValue) {
                let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty { return trimmed }
            }
        }
        return nil
    }

    private static func assetCreationDate(_ asset: AVURLAsset) async -> ParsedDate? {
        guard let item = try? await asset.load(.creationDate) else { return nil }
        if let date = try? await item.load(.dateValue) {
            return DateParsing.localFromInstant(date)
        }
        if let s = try? await item.load(.stringValue) {
            return DateParsing.parse(s, assumeUTC: true)
        }
        return nil
    }
}
