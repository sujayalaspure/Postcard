import Foundation
import TLEModels

/// Deterministic, order-independent density-seeded clustering (port of
/// `python_code/lib/clustering.py`). Points are snapped to ~100 m cells, cells are seeded from
/// the densest hotspot outward, then refined twice. Works across the date line and poles
/// because distances are measured on the unit sphere.
public struct DensityClusterer: Sendable {
    public let radiusKm: Double

    public init(radiusKm: Double) {
        self.radiusKm = radiusKm
    }

    /// Stable id derived from a centre: "cluster_14.09_74.49".
    public static func clusterID(for c: Coordinate) -> String {
        String(format: "cluster_%.2f_%.2f", c.latitude, c.longitude)
    }

    private struct CellKey: Hashable, Comparable {
        var lat: Int, lon: Int
        static func < (a: CellKey, b: CellKey) -> Bool { (a.lat, a.lon) < (b.lat, b.lon) }
    }
    private struct GridKey: Hashable { var x: Int32, y: Int32, z: Int32 }

    private static func xyz(_ c: Coordinate) -> SIMD3<Double> {
        let la = c.latitude * .pi / 180, lo = c.longitude * .pi / 180
        let cl = cos(la)
        return SIMD3(cl * cos(lo), cl * sin(lo), sin(la))
    }

    private static func toCoordinate(_ v: SIMD3<Double>) -> Coordinate {
        var n = (v * v).sum().squareRoot()
        if n == 0 { n = 1 }
        return Coordinate(latitude: asin(max(-1, min(1, v.z / n))) * 180 / .pi,
                          longitude: atan2(v.y, v.x) * 180 / .pi)
    }

    /// - Returns: `labels[i]` is the cluster id of `points[i]`; `centers` maps id -> weighted centre.
    public func cluster(_ points: [Coordinate]) -> (labels: [String], centers: [String: Coordinate]) {
        guard !points.isEmpty else { return ([], [:]) }

        // 1. snap + dedupe. Points are processed in sorted order so floating point sums do not
        //    depend on input order.
        let keyOf: [CellKey] = points.map {
            CellKey(lat: Int(($0.latitude * 1000).rounded()), lon: Int(($0.longitude * 1000).rounded()))
        }
        let order = points.indices.sorted { a, b in
            if keyOf[a] != keyOf[b] { return keyOf[a] < keyOf[b] }
            return (points[a].latitude, points[a].longitude) < (points[b].latitude, points[b].longitude)
        }
        var cellKeys: [CellKey] = []
        var weights: [Int] = []
        var sums: [SIMD3<Double>] = []
        var cellOfPoint = [Int](repeating: 0, count: points.count)
        for i in order {
            if cellKeys.last != keyOf[i] {
                cellKeys.append(keyOf[i]); weights.append(0); sums.append(.zero)
            }
            let c = cellKeys.count - 1
            weights[c] += 1
            sums[c] += Self.xyz(points[i])
            cellOfPoint[i] = c
        }
        let n = cellKeys.count
        let xyz: [SIMD3<Double>] = sums.map { s in
            var l = (s * s).sum().squareRoot()
            if l == 0 { l = 1 }
            return s / l
        }

        let chord = 2 * sin(min(.pi, max(radiusKm, 0.001) / Haversine.earthRadiusKm) / 2)
        let chord2 = chord * chord

        // 2. grid
        func gkey(_ p: SIMD3<Double>) -> GridKey {
            GridKey(x: Int32((p.x / chord).rounded(.down)), y: Int32((p.y / chord).rounded(.down)),
                    z: Int32((p.z / chord).rounded(.down)))
        }
        var grid: [GridKey: [Int]] = [:]
        for i in 0..<n { grid[gkey(xyz[i]), default: []].append(i) }

        func forEachNeighbor(of p: SIMD3<Double>, _ body: (Int) -> Void) {
            let g = gkey(p)
            for dx in Int32(-1)...1 { for dy in Int32(-1)...1 { for dz in Int32(-1)...1 {
                guard let bucket = grid[GridKey(x: g.x &+ dx, y: g.y &+ dy, z: g.z &+ dz)] else { continue }
                for j in bucket {
                    let d = p - xyz[j]
                    if (d * d).sum() <= chord2 { body(j) }
                }
            } } }
        }

        var density = [Int](repeating: 0, count: n)
        for i in 0..<n {
            var d = 0
            forEachNeighbor(of: xyz[i]) { d += weights[$0] }
            density[i] = d
        }

        // 3. greedy seeding from densest cell
        let seedOrder = (0..<n).sorted { a, b in
            if density[a] != density[b] { return density[a] > density[b] }
            if weights[a] != weights[b] { return weights[a] > weights[b] }
            return cellKeys[a] < cellKeys[b]
        }
        var assign = [Int](repeating: -1, count: n)
        var centers: [SIMD3<Double>] = []
        for i in seedOrder where assign[i] == -1 {
            let c = centers.count
            centers.append(xyz[i])
            forEachNeighbor(of: xyz[i]) { if assign[$0] == -1 { assign[$0] = c } }
        }

        // 4. refinement
        for _ in 0..<2 {
            var csum = [SIMD3<Double>](repeating: .zero, count: centers.count)
            for i in 0..<n { csum[assign[i]] += xyz[i] * Double(weights[i]) }
            centers = csum.map { s in
                let l = (s * s).sum().squareRoot()
                return l > 0 ? s / l : SIMD3(0, 0, 1)
            }
            var cgrid: [GridKey: [Int]] = [:]
            for (c, p) in centers.enumerated() { cgrid[gkey(p), default: []].append(c) }
            var changed = false
            for i in 0..<n {
                let p = xyz[i]
                let g = gkey(p)
                var best = assign[i]
                var bestD2: Double? = nil
                for dx in Int32(-1)...1 { for dy in Int32(-1)...1 { for dz in Int32(-1)...1 {
                    guard let bucket = cgrid[GridKey(x: g.x &+ dx, y: g.y &+ dy, z: g.z &+ dz)] else { continue }
                    for c in bucket {
                        let d = p - centers[c]
                        let d2 = (d * d).sum()
                        if d2 <= chord2, bestD2 == nil || d2 < bestD2! || (d2 == bestD2! && c < best) {
                            best = c; bestD2 = d2
                        }
                    }
                } } }
                if best != assign[i] { assign[i] = best; changed = true }
            }
            if !changed { break }
        }

        // final centres and ids
        var fsum = [Int: (SIMD3<Double>, Int)]()
        for i in 0..<n {
            let w = Double(weights[i])
            let cur = fsum[assign[i]] ?? (.zero, 0)
            fsum[assign[i]] = (cur.0 + xyz[i] * w, cur.1 + weights[i])
        }
        var ids: [Int: String] = [:]
        var result: [String: Coordinate] = [:]
        for c in fsum.keys.sorted() {
            let center = Self.toCoordinate(fsum[c]!.0)
            let base = Self.clusterID(for: center)
            var cid = base
            var suffix = 1
            while result[cid] != nil { suffix += 1; cid = "\(base)_\(suffix)" }
            ids[c] = cid
            result[cid] = center
        }
        let labels = cellOfPoint.map { ids[assign[$0]]! }
        return (labels, result)
    }
}
