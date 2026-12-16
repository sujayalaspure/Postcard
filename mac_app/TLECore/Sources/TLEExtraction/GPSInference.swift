import Foundation
import TLEModels

/// Borrows GPS from the closest-in-time geotagged file (port of `_infer_missing_gps`).
public enum GPSInference {
    /// - Returns: path -> borrowed coordinate, only for records that have no coordinate and are
    ///   not `locationOverridden`.
    public static func infer(records: [MediaRecord], windowMinutes: Int, radiusKm: Double) -> [String: Coordinate] {
        inferDetailed(records: records, windowMinutes: windowMinutes, radiusKm: radiusKm)
            .mapValues(\.coordinate)
    }

    /// - Returns: path -> `InferredLocation` (borrowed coordinate, anchor path, and signed delta
    ///   in seconds), skipping any record with `locationOverridden == true`.
    ///   Both the target and the anchor must have a reliable date source. When anchors exist
    ///   on both sides within the window they must be within `radiusKm` of each other
    ///   (otherwise the file was probably taken in transit).
    public static func inferDetailed(
        records: [MediaRecord],
        windowMinutes: Int,
        radiusKm: Double
    ) -> [String: InferredLocation] {
        guard windowMinutes > 0 else { return [:] }
        struct Anchor { var t: Int; var path: String; var c: Coordinate }
        var anchors: [Anchor] = []
        for r in records {
            guard !r.locationOverridden,
                  let c = r.metadata.coordinate,
                  let d = r.metadata.captured,
                  let s = r.metadata.dateSource, s.isReliableForInference else { continue }
            anchors.append(Anchor(t: d.naiveSecondsSince1970, path: r.file.path, c: c))
        }
        guard !anchors.isEmpty else { return [:] }
        anchors.sort { ($0.t, $0.path, $0.c.latitude, $0.c.longitude) < ($1.t, $1.path, $1.c.latitude, $1.c.longitude) }
        let window = windowMinutes * 60

        var result: [String: InferredLocation] = [:]
        for r in records {
            guard !r.locationOverridden,
                  r.metadata.coordinate == nil,
                  let d = r.metadata.captured,
                  let s = r.metadata.dateSource, s.isReliableForInference else { continue }
            let t = d.naiveSecondsSince1970
            // first anchor with time >= t
            var lo = 0, hi = anchors.count
            while lo < hi {
                let mid = (lo + hi) / 2
                if anchors[mid].t < t { lo = mid + 1 } else { hi = mid }
            }
            var cands: [Anchor] = []
            for j in [lo - 1, lo] where j >= 0 && j < anchors.count && abs(anchors[j].t - t) <= window {
                cands.append(anchors[j])
            }
            if cands.isEmpty { continue }
            if cands.count == 2, Haversine.distanceKm(cands[0].c, cands[1].c) > radiusKm { continue }
            // ties go to the earlier anchor, like Python's min()
            var best = cands[0]
            if cands.count == 2, abs(cands[1].t - t) < abs(cands[0].t - t) { best = cands[1] }
            result[r.file.path] = InferredLocation(
                coordinate: best.c,
                anchorPath: best.path,
                deltaSec: t - best.t
            )
        }
        return result
    }
}
