"""Deterministic, order-independent location clustering.

Algorithm (density-seeded leader clustering):
  1. Snap points to ~100 m cells and merge duplicates (weights = photo count).
     A year of travel typically collapses from tens of thousands of photos to
     a few thousand cells, so everything after this is cheap.
  2. For each cell, count photos within ``radius_km`` (spatial grid on the
     unit sphere, so it works across the date line and near the poles).
  3. Repeatedly seed a cluster at the densest unassigned cell and take every
     unassigned cell within ``radius_km`` of it. Centers land on real hotspots
     (your hotel, the old town) instead of on whichever file was read first.
  4. Two refinement passes: move each center to its members' weighted mean
     and re-assign cells to the nearest center within the radius.

The same input always gives the same clusters, regardless of file order or
caching, and cluster ids are derived from the center so they stay stable
between runs.
"""

import math
from collections import defaultdict

EARTH_RADIUS_KM = 6371.0088
SNAP_DECIMALS = 3  # ~110 m


def haversine_km(lat1, lon1, lat2, lon2):
    p1, p2 = math.radians(lat1), math.radians(lat2)
    dp = p2 - p1
    dl = math.radians(lon2 - lon1)
    a = math.sin(dp / 2) ** 2 + math.cos(p1) * math.cos(p2) * math.sin(dl / 2) ** 2
    return 2 * EARTH_RADIUS_KM * math.asin(min(1.0, math.sqrt(a)))


def _xyz(lat, lon):
    la, lo = math.radians(lat), math.radians(lon)
    c = math.cos(la)
    return (c * math.cos(lo), c * math.sin(lo), math.sin(la))


def _chord(radius_km):
    """Straight-line distance on the unit sphere for a great-circle distance."""
    return 2 * math.sin(min(math.pi, radius_km / EARTH_RADIUS_KM) / 2)


def _to_latlon(x, y, z):
    norm = math.sqrt(x * x + y * y + z * z) or 1.0
    return (math.degrees(math.asin(max(-1.0, min(1.0, z / norm)))),
            math.degrees(math.atan2(y, x)))


def cluster_id_for(lat, lon):
    """Stable, human-readable id derived from a cluster center."""
    return f"cluster_{lat:.2f}_{lon:.2f}"


def cluster_points(points, radius_km=10.0):
    """Cluster (lat, lon) points.

    Args:
        points: list of (lat, lon)
        radius_km: maximum distance from a point to its cluster center

    Returns:
        (labels, clusters)
        labels: list of cluster ids, one per input point
        clusters: dict id -> {'center': (lat, lon), 'count': int}
    """
    if not points:
        return [], {}

    # 1. snap + dedupe
    cell_of_point = []
    cells = {}
    for lat, lon in points:
        key = (round(lat, SNAP_DECIMALS), round(lon, SNAP_DECIMALS))
        cell = cells.get(key)
        if cell is None:
            cell = cells[key] = [0, 0.0, 0.0, 0.0]  # weight, sum xyz
        x, y, z = _xyz(lat, lon)
        cell[0] += 1
        cell[1] += x
        cell[2] += y
        cell[3] += z
        cell_of_point.append(key)

    keys = sorted(cells)  # deterministic order
    index = {k: i for i, k in enumerate(keys)}
    weights = [cells[k][0] for k in keys]
    xyz = []
    for k in keys:
        w, sx, sy, sz = cells[k]
        n = math.sqrt(sx * sx + sy * sy + sz * sz) or 1.0
        xyz.append((sx / n, sy / n, sz / n))

    chord = _chord(radius_km)
    chord2 = chord * chord

    # 2. grid index on the unit sphere
    grid = defaultdict(list)
    def gkey(p):
        return (math.floor(p[0] / chord), math.floor(p[1] / chord), math.floor(p[2] / chord))
    for i, p in enumerate(xyz):
        grid[gkey(p)].append(i)

    def neighbors(p):
        gx, gy, gz = gkey(p)
        for dx in (-1, 0, 1):
            for dy in (-1, 0, 1):
                for dz in (-1, 0, 1):
                    for j in grid.get((gx + dx, gy + dy, gz + dz), ()):
                        q = xyz[j]
                        d2 = (p[0] - q[0]) ** 2 + (p[1] - q[1]) ** 2 + (p[2] - q[2]) ** 2
                        if d2 <= chord2:
                            yield j, d2

    density = [sum(weights[j] for j, _ in neighbors(p)) for p in xyz]

    # 3. greedy seeding from densest cell
    order = sorted(range(len(keys)), key=lambda i: (-density[i], -weights[i], keys[i]))
    assign = [-1] * len(keys)
    centers = []
    for i in order:
        if assign[i] != -1:
            continue
        c = len(centers)
        centers.append(xyz[i])
        for j, _ in neighbors(xyz[i]):
            if assign[j] == -1:
                assign[j] = c

    # 4. refinement (weighted mean center, nearest-center reassignment)
    for _ in range(2):
        sums = [[0.0, 0.0, 0.0] for _ in centers]
        for i, c in enumerate(assign):
            w = weights[i]
            sums[c][0] += xyz[i][0] * w
            sums[c][1] += xyz[i][1] * w
            sums[c][2] += xyz[i][2] * w
        new_centers = []
        for s in sums:
            n = math.sqrt(s[0] ** 2 + s[1] ** 2 + s[2] ** 2)
            new_centers.append((s[0] / n, s[1] / n, s[2] / n) if n else (0.0, 0.0, 1.0))
        centers = new_centers

        cgrid = defaultdict(list)
        for c, p in enumerate(centers):
            cgrid[gkey(p)].append(c)
        changed = False
        for i, p in enumerate(xyz):
            gx, gy, gz = gkey(p)
            best, best_d2 = assign[i], None
            for dx in (-1, 0, 1):
                for dy in (-1, 0, 1):
                    for dz in (-1, 0, 1):
                        for c in cgrid.get((gx + dx, gy + dy, gz + dz), ()):
                            q = centers[c]
                            d2 = (p[0] - q[0]) ** 2 + (p[1] - q[1]) ** 2 + (p[2] - q[2]) ** 2
                            if d2 <= chord2 and (best_d2 is None or d2 < best_d2 or (d2 == best_d2 and c < best)):
                                best, best_d2 = c, d2
            if best != assign[i]:
                assign[i] = best
                changed = True
        if not changed:
            break

    # final centers from members; drop empty clusters; build stable ids
    sums = defaultdict(lambda: [0.0, 0.0, 0.0, 0])
    for i, c in enumerate(assign):
        s = sums[c]
        w = weights[i]
        s[0] += xyz[i][0] * w
        s[1] += xyz[i][1] * w
        s[2] += xyz[i][2] * w
        s[3] += w

    ids = {}
    clusters = {}
    for c in sorted(sums):
        sx, sy, sz, count = sums[c]
        lat, lon = _to_latlon(sx, sy, sz)
        cid = cluster_id_for(lat, lon)
        suffix = 1
        while cid in clusters:  # practically impossible (centers are >= radius apart)
            suffix += 1
            cid = f"{cluster_id_for(lat, lon)}_{suffix}"
        ids[c] = cid
        clusters[cid] = {'center': (lat, lon), 'count': count}

    labels = [ids[assign[index[k]]] for k in cell_of_point]
    return labels, clusters
