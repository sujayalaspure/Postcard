import Foundation
import TLEModels

/// Turns located records into per-month places.
public enum PlaceBuilder {
    /// Clusters every located record (metadata coordinate, else inferred), then groups by
    /// (cluster, capture month). A place's centre is the mean of that month's member coordinates
    /// (computed on the unit sphere so groups straddling the date line average correctly).
    /// Records without a capture date are skipped. Output is sorted by month, then cluster id;
    /// `mediaPaths` are sorted.
    public static func build(records: [MediaRecord], inferred: [String: Coordinate], radiusKm: Double) -> [PlaceRecord] {
        var located: [(record: MediaRecord, coord: Coordinate)] = []
        for r in records {
            if let c = r.effectiveCoordinate ?? (r.locationOverridden ? nil : inferred[r.file.path]) {
                located.append((r, c))
            }
        }
        guard !located.isEmpty else { return [] }
        let (labels, _) = DensityClusterer(radiusKm: radiusKm).cluster(located.map(\.coord))

        struct Key: Hashable { var cluster: String; var month: String }
        struct Acc {
            var sum = SIMD3<Double>.zero
            var paths: [String] = []
            var first: LocalDateTime?
            var last: LocalDateTime?

            mutating func append(path: String, coord: Coordinate, date: LocalDateTime) {
                let la = coord.latitude * .pi / 180, lo = coord.longitude * .pi / 180
                sum += SIMD3(cos(la) * cos(lo), cos(la) * sin(lo), sin(la))
                paths.append(path)
                if first == nil || date < first! { first = date }
                if last == nil || date > last! { last = date }
            }
        }
        var groups: [Key: Acc] = [:]
        for (i, item) in located.enumerated() {
            guard let date = item.record.metadata.captured else { continue }
            let key = Key(cluster: labels[i], month: date.monthKey)
            groups[key, default: Acc()].append(path: item.record.file.path, coord: item.coord, date: date)
        }
        return groups.keys.sorted { ($0.month, $0.cluster) < ($1.month, $1.cluster) }.map { key in
            let a = groups[key]!
            let s = a.sum
            let center = Coordinate(latitude: asin(max(-1, min(1, s.z / (s * s).sum().squareRoot()))) * 180 / .pi,
                                    longitude: atan2(s.y, s.x) * 180 / .pi)
            return PlaceRecord(clusterID: key.cluster, month: key.month, center: center,
                               mediaPaths: a.paths.sorted(), firstCaptured: a.first, lastCaptured: a.last)
        }
    }
}
