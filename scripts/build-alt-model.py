#!/usr/bin/env python3
"""Build Cydeck's posed GLB from the MakeHuman Community CC0 data.
Use the files listed in scripts/hand-lint/sources.sha256 from MakeHuman
revision a8bc2d54ff0ac92e78ff71431b1023eda42bf482 in a flat directory.
Pass that directory and the output GLB path as positional arguments."""

import json
import struct
import sys
from pathlib import Path

import numpy as np
from scipy.interpolate import CubicSpline, PchipInterpolator
from scipy.sparse import coo_matrix
from scipy.spatial.transform import Rotation

source = Path(sys.argv[1])
output = Path(sys.argv[2])
s = json.loads((source / "default.mhskel").read_text())
weights = json.loads((source / "default_weights.mhw").read_text())["weights"]


def base_mesh():
    xyz, quads = [], []
    group = None
    for line in (source / "base.obj").read_text().splitlines():
        a = line.split()
        if not a:
            continue
        if a[0] == "v":
            xyz.append([float(x) for x in a[1:]])
        if a[0] == "g":
            group = a[1]
        if a[0] == "f" and group == "body":
            quads.append([int(x.split("/")[0]) - 1 for x in a[1:]])
    v = np.array(xyz)
    for target in ["african", "asian", "caucasian"]:
        t = np.loadtxt(source / (target + "-female-young.target"))
        v[t[:, 0].astype(int)] += t[:, 1:] / 3
    return v * [11.72, -11.1, 11.1] + [0, 93.56, -0.8], np.asarray(quads)


def unit(v):
    return v / np.maximum(1e-12, np.linalg.norm(v, axis=-1, keepdims=True))


def basis(forward, down):
    f = unit(forward)
    a = unit(np.cross(f, down))
    return np.stack([f, np.cross(a, f), a], axis=1)


def ease(t):
    t = np.clip(t, 0, 1)
    return t * t * (3 - 2 * t)


def alignment(a, b):
    u, v = unit(a), unit(b)
    axis = np.cross(u, v)
    return Rotation.from_rotvec(unit(axis) * np.arctan2(np.linalg.norm(axis), u @ v)).as_matrix()


def span(p, a, b, start, end):
    u = unit(b - a)
    stretch = np.linalg.norm(end - start) / np.linalg.norm(b - a)
    return start + (p - a) @ (np.eye(3) + (stretch - 1) * np.outer(u, u)) @ alignment(b - a, end - start).T


base, quads = base_mesh()
n = quads.max() + 1
skin = base[:n].copy()
body = skin.copy()
# _POSE bytes: segment, wrist influence, fingertip, apparel finish.
TORSO, HAIR, MASK, SLEEVE, HAND = range(5)
SUIT, GARNET, WINE, RUBY, CARBON, EMBER, PIPING, COPPER, CURL = range(9)
tags = np.zeros((n, 4), np.uint8)
shoulder, elbow, wrist = np.array([[-18, 44.5, 1.5], [-24, 75, 1.5], [-14.8, 68.5, 23]])
hand = basis([0.80, -0.33, 0.50], [0.15, 0.8, 0.68])
# Direction guides in palm coordinates, from the thumb to the little finger.
finger_guides = np.array(
    [
        [[4.183, -1.827, 3.62], [6.535, -3.139, 4.12], [8.897, -3.603, 4.042]],
        [[10.75, -0.469, 2.438], [12.795, -0.944, 2.653], [14.441, -1.611, 2.769]],
        [[11.307, 0.108, 0.054], [13.47, -0.234, 0.092], [15.209, -0.833, 0.122]],
        [[10.555, 0.542, -1.657], [12.574, 0.577, -1.727], [14.217, 0.228, -1.756]],
        [[8.963, 0.173, -3.458], [10.301, 0.221, -3.791], [11.594, -0.04, -4.162]],
    ]
)

palm_scale = np.array([1.15, 1, 1])
# Proximal, middle and distal lengths in centimetres, from index to little finger.
phalanges = np.array([
    [2.56, 2.27, 2.37],
    [3.32, 2.59, 2.31],
    [2.95, 2.39, 2.12],
    [2.10, 1.54, 1.77],
])


def hand_frame(side, sign):
    def joint(name, end="head"):
        return base[s["joints"][s["bones"][name + "." + side][end]]].mean(axis=0) * [sign, 1, 1]

    origin = joint("wrist")
    f = joint("finger3-1") - origin
    across = joint("finger2-1") - joint("finger5-1")
    palm = basis(f, np.cross(across, f))

    def local(q):
        return (q - origin) @ palm * 0.795

    return joint, palm, local


def released_fingers():
    # Both hands use the same mirrored guide. Stretch the palm first, then
    # advance along the authored directions without scaling finger widths.
    joint, _, local = hand_frame("R", 1)
    targets = finger_guides.copy()
    targets[0] *= palm_scale
    for i, lengths in enumerate(phalanges, start=1):
        root = local(joint(f"finger{i + 1}-1"))
        directions = unit(np.diff(np.vstack([root, finger_guides[i]]), axis=0))
        targets[i] = root * palm_scale + np.cumsum(directions * lengths[:, None], axis=0)
    return targets


fingers = released_fingers()


def arm(side, sign):
    mirror = np.array([sign, 1, 1])
    joint, palm, unscaled = hand_frame(side, sign)
    S, E, W = map(joint, ["upperarm01", "lowerarm01", "wrist"])

    def local(q):
        return unscaled(q) * palm_scale

    def place(q):
        return wrist + q @ hand.T

    # Match the forearm twist to the wrist rather than collapsing the two
    # cross sections together at the cuff.
    rest = basis(W - E, palm[:, 1])
    bent = basis(wrist - elbow, hand[:, 1])
    armWeight = np.zeros((n, 3))
    for bone, links in weights.items():
        if not bone.endswith("." + side) or not bone.startswith(
            ("upperarm", "lowerarm", "finger", "wrist", "metacarpal")
        ):
            continue
        name = bone[:-2]
        links = np.array(links)
        links = links[links[:, 0] < n]
        idx = links[:, 0].astype(int)
        p = skin[idx] * mirror
        if name.startswith("upperarm"):
            moved = span(p, S, E, shoulder, elbow)
            slot = 0
        elif name.startswith("lowerarm"):
            scaled = (p - E) @ rest
            scaled[:, 0] *= np.linalg.norm(wrist - elbow) / np.linalg.norm(W - E)
            moved = elbow + scaled @ bent.T
            slot = 1
        else:
            slot = 2
            q = local(p)
            if name.startswith("finger"):
                digit, link = map(int, name[6:].split("-"))
                chain = [local(joint(f"finger{digit}-1")), *fingers[digit - 1]]
                q = span(q, local(joint(name)), local(joint(name, "tail")), chain[link - 1], chain[link])
            moved = place(q)
        body[idx] += (moved * mirror - skin[idx]) * links[:, 1, None]
        armWeight[idx, slot] += links[:, 1]
    upper, lower, palmWeight = armWeight.T
    tags[upper > 0.45, 0] = SLEEVE
    tags[(lower + palmWeight) > 0.5, 0] = HAND
    tags[palmWeight > 0.55, 3] = GARNET
    tags[lower > 0.56, 3] = CARBON
    tags[:, 1] = np.maximum(tags[:, 1], np.rint(np.clip(palmWeight, 0, 1) * 255).astype("u1"))
    return upper + lower + palmWeight


arms = arm("R", 1) + arm("L", -1)
# Welded anatomical topology extends from scalp to feet. Relax high-curvature
# transitions under the unitard, and form a featureless lower faceplate.
edges = np.vstack([quads[:, [i, (i + 1) % 4]] for i in range(4)])
adj = coo_matrix((np.ones(len(edges)), edges.T), shape=(n, n)).tocsr()
adj = adj.multiply(1 / adj.sum(1)).tocsr()
x, y, z = skin.T
suit = (y > 35) & (y < 109) & (arms < 0.25)
tags[y > 171, 3] = GARNET
for i in range(14):
    smooth = adj @ body
    body[suit] += 0.38 * (smooth[suit] - body[suit])
    if i < 4:
        limbs = (arms > 0.25) & (tags[:, 1] < 225)
        body[limbs] += 0.38 * (smooth[limbs] - body[limbs])
    if i < 2:
        body[tags[:, 1] >= 225] += 0.18 * (smooth - body)[tags[:, 1] >= 225]


def bow(p):
    return (p - [0, 21, 2]) @ Rotation.from_euler("x", -0.43).as_matrix().T + [0, 21, 2]


X, Y, Z = body.T
# Shadow-free smooth fabric panels from collar to ankles. Soften relief
# under the textile in front and at the seat, keeping the waist and legs.
body[:, 0] -= np.sign(x) * ease((y - 94) / 85) * 10.8
front = (arms < 0.55) & (y > 42) & (y < 108) & (z > 1)
height = np.array([42, 47, 52, 56, 60, 65, 72, 80, 89, 97, 104, 108])
depth = CubicSpline(height, [8, 10.1, 11.95, 12.65, 12.75, 12.15, 11.5, 12, 12.7, 13.3, 13.6, 13.2])(Y)
shell = depth - 0.029 * X**2
# Retain the sternum, lower costal arch and lateral curve under the suit.
lateral = np.sqrt(X**2 + 1)
cage = ease((Y - 41) / 6) * (1 - ease((Y - 65) / 10))
sternum = np.exp(-((X / 3.8) ** 2))
arch = np.exp(-((Y - 62.3 - lateral * 0.35) / 3.2) ** 2)
shell += cage * (0.58 * arch - 0.40 * sternum)
shell += 0.24 * cage * ease(lateral / 10) * (Z - shell)

blend = ease((z - 1) / 6) * ease((y - 42) / 8) * ease((108 - y) / 12)
blend *= 1 - ease((arms - 0.1) / 0.45)
Z[front] += ((shell - Z) * blend)[front]
# Blend the cloth across the shoulder joint instead of leaving a crease
# where the arm weights start to influence the front panel.
transition = ease((Y - 38) / 6) * ease((57 - Y) / 5) * ease((Z - 2) / 5)
transition *= ease((abs(X) - 5) / 5) * ease((18 - abs(X)) / 4)
for _ in range(12):
    Z += 0.58 * transition * (adj @ Z - Z)
# Subtle clavicular planes and hollow above them, with a soft notch at centre.
ridge = Y - (43.4 - 0.16 * lateral + 0.4 * np.sin(0.55 * lateral))
neckline = ease((Z - 3) / 4) * ease(lateral / 3) * (1 - ease((lateral - 10) / 5))
Z += neckline * (0.61 * np.exp(-(ridge / 1.55)**2) - 0.27 * np.exp(-((ridge + 2) / 1.8)**2))
back = (arms < 0.1) & (y > 75) & (y < 105) & (z < 0)
Z[back] -= (2 * np.exp(-((X / 6) ** 2 + ((Y - 94) / 8) ** 2)))[back]


# Relax the pinch at the axilla on the original connected quad rings.
# Keep the anterior pectoral fold distinct from the posterior lat fold.
pit = ease((abs(X) - 11) / 3) * ease((19 - abs(X)) / 3)
pit *= ease((Y - 45) / 4) * ease((57 - Y) / 4) * ease((9 - abs(Z - 1.5)) / 4)
for _ in range(9):
    body += (adj @ body - body) * (0.43 * pit[:, None])

# Wrap the anterior, lateral and posterior deltoid over the humerus.
length = np.linalg.norm(elbow - shoulder)
axis = (elbow - shoulder) / length
distance = (abs(X) - 18) * -axis[0] + (Y - 44.5) * axis[1]
out = (abs(X) - 18) * axis[1] + (Y - 44.5) * axis[0]
frontward = Z - 1.5
radius = np.hypot(out, frontward)
cap = ease((distance + 6) / 6) * ease((17 - distance) / 11) * ease((arms - 0.15) / 0.6)
lateral = ease((out + 3) / 7)
anterior = ease((frontward + 2) / 5)
rounding = cap * (0.42 * lateral + 0.66 * anterior) * ease((8 - radius) / 2)
X += np.sign(X) * rounding * out / np.maximum(radius, 1) * axis[1]
Y += rounding * out / np.maximum(radius, 1) * axis[0]
Z += rounding * frontward / np.maximum(radius, 1)

# A shallow deltopectoral interval widens toward the clavicle.
groove = np.exp(-((abs(X) - 12.6 - 0.35 * (Y - 42)) / 1.45) ** 2)
Z -= 0.48 * groove * ease((Z - 2) / 4) * ease((Y - 38) / 5) * ease((52 - Y) / 5)


# Fit the garment to the approved front and side sections in sheet 01.
# Each station describes one cross section in stage units. Preserve the
# actual connectivity and surface relief, including the patella and ankle.
def fit_legs():
    guide = np.array(
        [
            # height, inner leg, outer leg, back, front
            [76, 0, 14.1, -3.9, 11.65],
            [83, 0, 15.5, -6.3, 14.1],
            [90, 0, 16.4, -8.3, 16.65],
            [95, 0, 16.1, -6.3, 17.1],
            [101, 0, 15.3, -3.35, 16.77],
            [105, 1.46, 14.65, -0.4, 16.01],
            [110, 1.85, 13.82, 0.71, 15.15],
            [117, 2.3, 12.68, 1.66, 13.56],
            [124, 2.55, 12.08, 1.55, 12.45],
            [128, 2.82, 12.2, 0.95, 11.95],
            [133, 3.6, 13.05, -0.55, 10.48],
            [139, 3.48, 13.7, -1.83, 9.44],
            [143, 3.35, 13.61, -1.98, 9.04],
            [149, 3.88, 12.78, -1.41, 8.58],
            [154, 4.28, 11.87, -0.67, 8.17],
            [162, 4.89, 10.73, 0.42, 7.47],
            [168, 4.96, 9.91, 0.71, 7.42],
            [172, 4.87, 9.92, 0.61, 7.6],
            [176, 4.28, 10.48, 0.22, 8.8],
            [181, 3.24, 11.32, 0.03, 13.99],
            [187, 3.24, 11.32, 0.03, 13.99],
        ]
    )
    # Sample the original cage along horizontal edges. Keep the same
    # continuous transform on both sides of every shared edge.
    start, end = body[edges[:, 0]], body[edges[:, 1]]
    stations = np.arange(75, 180.5, 0.5)
    sections = []
    for h in stations:
        hit = (start[:, 1] <= h) & (end[:, 1] > h) & (arms[edges[:, 0]] < 0.1)
        a, b = start[hit], end[hit]
        ring = a + (b - a) * ((h - a[:, 1]) / (b[:, 1] - a[:, 1]))[:, None]
        radius = abs(ring[:, 0])
        sections.append([radius.min(), radius.max(), ring[:, 2].min(), ring[:, 2].max()])
    m = (Y > 76) & (arms < 0.1)
    h = Y[m].clip(max=180)
    inside, outside, rear, front = PchipInterpolator(stations, sections)(h).T
    inner, outer, back, tip = PchipInterpolator(guide[:, 0], guide[:, 1:])(h).T
    t = (abs(X[m]) - inside) / (outside - inside)
    depth = (Z[m] - rear) / (front - rear)
    blend = ease((h - 76) / 12)
    targetX = np.sign(X[m]) * (inner + t * (outer - inner))
    targetZ = back + depth * (tip - back)
    # After the ankle keep the original shape of the bare foot.
    foot = ease((h - 170) / 8)
    targetX += (X[m] - 1.6 * np.sign(X[m]) - targetX) * foot
    targetZ += (Z[m] + 2 - targetZ) * foot
    X[m] += (targetX - X[m]) * blend
    Z[m] += (targetZ - Z[m]) * blend
    # Relax the transitions under the fabric without altering the toes.
    relax = ease((Y - 85) / 9) * (1 - ease((Y - 153) / 15))
    for _ in range(2):
        body[:] += (adj @ body - body) * (0.14 * relax[:, None])


fit_legs()
body[:, 1] += ease((Y - 164) / 16) * (186.3 - body[:, 1].max())
for side in [-1, 1]:
    for digit, goal in enumerate(fingers[:, -1, :], 1):
        target = (wrist + goal @ hand.T) * [-side, 1, 1]
        tags[np.argmin(np.linalg.norm(body - target, axis=1)), 2] = digit

# Cut a single continuous loop at the collar; omit the entire source
# skull (including the socket and mouth interiors). Close the collar at
# the inside of the new head. No internal face overlay or duplicate skin.
cloth = quads[y[quads].min(axis=1) > 32]
edges = np.vstack([cloth[:, [i, (i + 1) % 4]] for i in range(4)])
_, start, count = np.unique(np.sort(edges, axis=1), axis=0, return_counts=True, return_index=True)
rim = edges[start[count == 1]]
top = np.unique(rim)
phi = np.arctan2(Z[top] - 2, X[top])
body[top] = np.stack([4.95 * np.cos(phi), np.full_like(phi, 30.5), 2 + 4.68 * np.sin(phi)], axis=1)
idx, inverse = np.unique(cloth.ravel(), return_inverse=True)
q = inverse.reshape(-1, 4)
cap = np.column_stack([np.searchsorted(idx, rim[:, ::-1]), np.full(len(rim), len(idx))])
vertices = [np.vstack([body[idx], [0, 30.5, 2]])]
attributes = [np.vstack([tags[idx], np.zeros(4, "u1")])]
triangles = [np.vstack((q[:, [0, 1, 2]], q[:, [0, 2, 3]], cap))]


def refine_cloth(points, meta, faces):
    """Split the bodice and shoulder caps, sharing new vertices with neighbouring faces."""
    x, y, z = points.T
    inside = (meta[:, 0] == TORSO) & (abs(x) < 15) & (y > 42) & (y < 69) & (z > 6)
    inside |= (abs(x) > 14) & (y > 36) & ((y < 51) | ((abs(x) > 19) & (y < 62))) & (meta[:, 0] != HAND)
    # Split long edges first. On the boundary split the neighbour as well,
    # without introducing T junctions or separate floating surfaces.
    for _ in range(2):
        edges = np.vstack([faces[:, [i, (i + 1) % 3]] for i in range(3)])
        edges = np.unique(np.sort(edges[inside[edges].all(axis=1)], axis=1), axis=0)
        lengths = np.linalg.norm(points[edges[:, 0]] - points[edges[:, 1]], axis=1)
        order = np.argsort(-lengths)
        edges = edges[order[lengths[order] > 0.93]]
        if not len(edges):
            break
        start = len(points)
        points = np.vstack([points, points[edges].mean(axis=1)])
        midpoints = meta[edges[:, 0]].copy()
        midpoints[:, 0] = np.min(meta[edges, 0], axis=1)
        meta = np.vstack([meta, midpoints])
        inside = np.r_[inside, np.ones(len(edges), bool)]
        mid = {tuple(e): start + i for i, e in enumerate(edges)}
        active = inside[faces].sum(axis=1) >= 2
        refined = []
        for a, b, c in faces[active]:
            candidates = [(mid.get((min(i, j), max(i, j))), i, j) for i, j in ((a, b), (b, c), (c, a))]
            parts = [(a, b, c)]
            for m, i, j in sorted(e for e in candidates if e[0] is not None):
                k = next(k for k, f in enumerate(parts) if i in f and j in f)
                w = next(v for v in parts.pop(k) if v != i and v != j)
                parts.extend([(i, m, w), (m, j, w)])
            refined.extend(parts)
        faces = np.vstack([faces[~active], refined])
    # Round the outer shoulder while preserving the axillary folds.
    x, y, z = points.T
    cap = (meta[:, 0] != HAND) * ease((abs(x) - 14) / 5) * ease((y - 34) / 5) * ease((62 - y) / 9)
    links = np.vstack([faces[:, [i, (i + 1) % 3]] for i in range(3)])
    graph = coo_matrix((np.ones(len(links)), links.T), shape=(len(points),) * 2).tocsr()
    graph = graph.multiply(1 / graph.sum(1)).tocsr()
    for _ in range(3):
        points += 0.46 * cap[:, None] * (graph @ points - points)
    return points, meta, faces


def fit_bodice(points, meta):
    # Follow the direction of the pectoral into the axilla. A longer upper
    # plane rolls over a broad front into a shorter, rounded lower return.
    x, y, z = points.T
    dy = y - 55.9
    axis = 7.05 - 0.11 * dy
    vertical = np.where(dy < 0, 10.8, 6.75)
    r2 = ((np.abs(x) - axis) / 6.85)**2 + (dy / vertical)**2
    form = 16.25 - (3.2 + 2.9 * r2) * r2
    # Soft union with the actual rib cage, including the hollow at centre.
    mask = (meta[:, 0] == TORSO) * ease((z - 3) / 5)
    mask *= 0.24 + 0.76 * ease((y - 43) / 12)
    z += mask * np.logaddexp(0, 1.5 * (form - z)) / 1.5


vertices[0], attributes[0], triangles[0] = refine_cloth(vertices[0], attributes[0], triangles[0])
fit_bodice(vertices[0], attributes[0])


def shell(rows, finish, segment=TORSO, weight=0):
    """Join successive elliptical sections, close both ends and orient outwards."""
    rows = np.array(rows)
    m, k, _ = rows.shape
    p = np.concatenate([rows.reshape(-1, 3), rows[[0, -1]].mean(axis=1)])
    j = np.arange((m - 1) * k)
    h = j // k * k + (j + 1) % k
    a, b = np.arange(k), (np.arange(k) + 1) % k
    cap = np.full(k, m * k)
    f = np.vstack(
        [
            np.stack([j, h, j + k], axis=1),
            np.stack([h, h + k, j + k], axis=1),
            np.stack([b, a, cap], axis=1),
            np.stack([a + (m - 1) * k, b + (m - 1) * k, cap + 1], axis=1),
        ]
    )
    # Input coordinates are y-down. GLB conversion below reflects that axis.
    a, b, c = p[f].transpose(1, 0, 2)
    if np.sum(np.cross(b - a, c - a) * a) > 0:
        f = f[:, ::-1]
    triangles.append(f + sum(map(len, vertices)))
    vertices.append(p)
    meta = np.tile([segment, weight, 0, 0], (len(p), 1)).astype("u1")
    meta[:, 3] = finish
    attributes.append(meta)


# One unbroken facial surface. Vary width and the front/back planes
# independently so the jaw recedes under the cheeks. The bridge is a pair
# of soft inclined planes merging into the brow, with no engraved outline.
def sculpt_face():
    sections = np.array(
        [
            # height, half-width, front, back
            [7.6, 0.46, 4.9, 4],
            [8.5, 4, 8.9, 0.1],
            [11, 6.45, 12.2, -3.4],
            [14.5, 7.55, 13.7, -5.6],
            [17.5, 7.82, 13.5, -6.15],
            [19.7, 7.83, 13.16, -5.9],
            [21.6, 7.66, 13.19, -5.0],
            [23, 7.29, 13.43, -3.6],
            [25, 6.42, 13.31, -1.4],
            [27.6, 5.23, 12.77, 1.1],
            [29.4, 4.07, 12.32, 3.65],
            [30.9, 2.56, 11.92, 7],
            [31.45, 1.52, 11.53, 9.45],
            [31.66, 0.12, 11.24, 10.95],
        ]
    )
    h = np.linspace(7.6, 31.66, 122)[:, None]
    width, front, back = CubicSpline(sections[:, 0], sections[:, 1:])(h).transpose(2, 0, 1)
    a = np.arange(136) * (2 * np.pi / 136)
    x = width * np.sin(a)
    z = (front + back) * 0.5 + (front - back) * 0.5 * np.cos(a)
    u = abs(x)

    def mound(center, span):
        return np.exp(-(((u - center) / span) ** 2))

    def band(center, span):
        return np.exp(-(((h - center) / span) ** 2))

    brow = 0.32 * mound(3.2, 2.35) * band(17.87 - 0.15 * mound(4, 1.6), 1.07)
    orbit = -0.39 * mound(3.22, 2.06) * band(19.87 - 0.12 * u, 0.98)
    lid_y = 20.2 - 0.09 * (u - 3.12) ** 2
    lid = mound(3.14, 1.95) * (0.34 * band(lid_y - 0.42, 0.65) - 0.088 * band(lid_y, 0.215))
    cheek = 0.38 * mound(4.12, 2.12) * band(22 - 0.1 * u, 2.4)
    bridge = PchipInterpolator(
        [7, 16, 18.3, 19.6, 21.8, 22.9, 23.65, 24.9, 26.5, 32],
        [0, 0, 0.12, 0.26, 0.91, 1.14, 0.86, 0.24, 0, 0],
    )(h)
    radius = 1.15 + 0.85 * band(17.4, 2.05) + 0.20 * band(23.68, 1.35)
    relief = brow + orbit + lid + cheek + bridge / (1 + (u / radius) ** 2.4)
    z += relief * ease(np.cos(a))
    p = np.stack([x, h + np.zeros_like(x), z], axis=2)
    shell(bow(p), GARNET, MASK)


sculpt_face()


# Sweep a flattened elliptical section along a centerline using parallel
# transport. This keeps the thin edge of each lock continuous around bends.
def sweep(centers, radii, finish, segment=TORSO, width=1, steps=8):
    tangent = unit(np.gradient(centers, axis=0))
    u = unit(np.cross(tangent[0], [0, 0, 1]))
    if np.linalg.norm(u) < 0.5:
        u = unit(np.cross(tangent[0], [1, 0, 0]))
    a = np.arange(steps)[:, None] * (2 * np.pi / steps)
    rows = []
    for c, d, r in zip(centers, tangent, np.broadcast_to(radii, len(centers))):
        u = unit(u - (d @ u) * d)
        rows.append(c + r * (np.cos(a) * u * width + np.sin(a) * np.cross(d, u)))
    shell(rows, finish, segment)


# Cut the piping to the actual front / back faces of the fabric. Exclude
# the hands and arms in front of the chest when projecting the stitch.
fabric = np.vstack([cloth[:, [0, 1, 2]], cloth[:, [0, 2, 3]]])
fabric = fabric[(arms[fabric] < 0.65).all(axis=1)]
a, b, c = body[fabric].transpose(1, 0, 2)
ab, ac = b - a, c - a
det = ab[:, 0] * ac[:, 1] - ab[:, 1] * ac[:, 0]


def seam(path, radius=0.19, direction=1):
    path = np.array(path)
    steps = max(10, int(np.linalg.norm(np.diff(path, axis=0), axis=1).sum() * 1.4))
    route = CubicSpline(np.arange(len(path)), path)(np.linspace(0, len(path) - 1, steps))
    centers = []
    for px, py in route:
        dx, dy = px - a[:, 0], py - a[:, 1]
        with np.errstate(divide="ignore", invalid="ignore"):
            u = (dx * ac[:, 1] - dy * ac[:, 0]) / det
            v = (ab[:, 0] * dy - ab[:, 1] * dx) / det
            hit = (u >= 0) & (v >= 0) & (u + v <= 1)
        if hit.any():
            depth = a[hit, 2] + u[hit] * ab[hit, 2] + v[hit] * ac[hit, 2]
            centers.append([px, py, direction * ((direction * depth).max() + 0.025)])
    # Taper each raised seam like a brushstroke, with its swell displaced
    # from the midpoint. The curve is part of the mesh, not a texture.
    t = np.linspace(0, 1, len(centers))
    pressure = np.interp(t, [0, 0.16, 0.38, 0.74, 0.93, 1], [0.28, 0.8, 1.26, 0.73, 0.47, 0.09])
    sweep(np.array(centers), radius * pressure, PIPING, steps=7)


for side in [-1, 1]:

    def mirrored(points, side=side):
        return np.asarray(points) * [side, 1]

    # The upper front is one plain fabric surface. Keep the bands on the back.
    for band in range(3):
        seam(
            mirrored(
                [
                    [0, 53 + band * 0.9],
                    [5, 46 + 2 * band],
                    [10, 43 + 2.35 * band],
                    [14, 42.25 + 2.5 * band],
                    [16, 41.3 + 2.6 * band],
                ]
            ),
            0.135,
            -1,
        )
    seam(
        mirrored(
            [
                [8.6, 67.6],
                [9.0, 76.4],
                [12.6, 87.3],
                [11.75, 98.7],
                [8.25, 112.6],
                [7.98, 126],
                [10.76, 142],
                [8.33, 159],
                [8.72, 171],
            ]
        ),
        0.182,
    )
    seam(
        mirrored(
            [
                [5.33, 73.35],
                [8.6, 80.7],
                [10.1, 88.66],
                [9.95, 97.3],
                [6.32, 111],
                [6.89, 122],
                [8.56, 130.3],
                [10.7, 133.65],
                [10.27, 130.29],
                [9.35, 130.1],
            ]
        ),
        0.112,
    )
    seam(mirrored([[11.75, 98.7], [12.33, 103.71], [10.55, 114.78], [8.25, 121.23]]), 0.09)
    seam(mirrored([[10.3, 141], [10.8, 149.5], [9.75, 155.2], [7.12, 163.4], [7.02, 170.6]]), 0.105)


# For flyaways use thin tapered ribbons. The edge follows the tangent,
# so each strand can be smoother at the same vertex budget.
def ribbon(centers, radii, finish):
    length = len(centers)
    u = unit(np.cross(np.gradient(centers, axis=0), [0, 0, 1])) * radii[:, None]
    j = 2 * np.arange(length - 1)
    f = np.vstack([np.stack([j, j + 1, j + 2], axis=1), np.stack([j + 2, j + 1, j + 3], axis=1)])
    triangles.append(f + sum(map(len, vertices)))
    vertices.append(np.stack([centers - u, centers + u], axis=1).reshape(-1, 3))
    attributes.append(np.tile([HAIR, 0, 0, finish], (2 * length, 1)).astype("u1"))


# Part the hair on the right. Give each bundle a shared flow but vary its
# curl, length and taper across the finer strands that break the silhouette.
rng = np.random.default_rng(517)
azimuth = np.arange(52) * (2 * np.pi / 52)
rows = []
for t in np.linspace(0.006, 1, 18):
    phi = t * (1.93 - 1.19 * np.sin(azimuth))
    rows.append(
        bow(
            np.stack(
                [
                    8.52 * np.cos(azimuth) * np.sin(phi),
                    19.5 - 12.4 * np.cos(phi),
                    4.2 + 10.85 * np.sin(azimuth) * np.sin(phi),
                ],
                axis=1,
            )
        )
    )
shell(rows, WINE, HAIR)


def lock(anchors, phase, finish, thickness, steps, detail=40):
    t = np.linspace(0, 1, detail)
    centers = CubicSpline(np.linspace(0, 1, len(anchors)), anchors)(t)
    y = centers[:, 1]
    wave = phase + y * rng.uniform(0.188, 0.236) + 0.28 * np.sin(y * 0.13 + phase)
    gain = ease((y - 10) / 19) * rng.uniform(1.64, 2.65)
    gain += ease((y - 7) / 7) * (0.65 if thickness < 0.3 else 0.27)
    centers[:, 0] += gain * (np.sin(wave) + 0.07 * np.cos(2 * wave))
    centers[:, 2] += gain * (np.cos(wave * 0.93) + 0.05 * np.sin(wave * 2.1))
    centers += (bow(centers) - centers) * ease((35 - y[:, None]) / 19)
    radii = np.interp(t, [0, 0.13, 0.28, 0.52, 0.71, 0.9, 1], [0.075, 0.92, 1, 0.91, 0.68, 0.28, 0.012])
    # Relax control points without straightening the natural wave.
    for _ in range(3):
        centers[1:-1] = 0.5 * centers[1:-1] + 0.25 * (centers[:-2] + centers[2:])
    if thickness < 1:
        ribbon(centers, radii * thickness, finish)
    else:
        sweep(centers, radii * thickness * 0.42, finish, HAIR, 3.7, steps)


for side in [-1, 1]:
    for i in range(19):
        t = i / 18
        angle = t * 1.96 - 0.375
        dx = side * np.cos(angle)
        dz = -np.sin(angle)
        end = rng.uniform(86, 104) + 7 * t
        lift = 2.7 * (1 - t) if side < 0 else -0.15
        spread = rng.uniform(0.84, 1.18)
        anchors = np.array(
            [
                [2.42 - 0.88 * t, 12.6 - 1.8 * np.sin(t * 3.14), 11.6 - 14 * t],
                [6.65 * dx + 0.64, 10.28 - lift, 5.5 + 8.55 * dz + 3 * (1 - t) ** 7],
                [12.9 * dx, 15.35, 4.5 + 11.9 * dz],
                [16.6 * dx, 23.5, 1.3 + 14 * dz],
                [20 * dx, 33, -0.8 + 15 * dz],
                [25.6 * dx * spread, 44, -6.9 + 16 * dz],
                [25.2 * dx * spread, 56, -8 + 14 * dz],
                [25.7 * dx, 73, -11 + 12 * dz],
                [20.4 * dx, end - 12, -12 + 7 * dz],
                [16 * dx, end, -14 + 7 * dz],
            ]
        )
        anchors[1:] += rng.normal(0, 0.63, size=anchors[1:].shape)
        # A broad, shared wave sets the silhouette; the loose hair
        # moves around it rather than forming a uniformly tapered mass.
        anchors[:, 0] += side * np.interp(
            anchors[:, 1], [7, 20, 33, 49, 67, 86, 108], [0, 1.65, -1.95, 2.6, -1.85, 2.34, -2.4]
        )
        phase = i * 0.67 + side
        lock(anchors, phase, [WINE, RUBY, WINE, COPPER][i % 4], rng.uniform(1.4, 2.3), 7, 60)
        for j in range(15):
            fine = anchors.copy()
            edge = rng.uniform(-1.8, 3.18)
            fine[1:] += np.array([edge * dx, -rng.uniform(-1.7, 1.4), edge * dz + rng.uniform(-1.2, 2.1)])
            fine[1:] += rng.normal(0, 0.68, size=fine[1:].shape)
            lock(
                fine,
                phase + rng.uniform(-0.24, 0.24),
                [RUBY, COPPER, EMBER, WINE, COPPER][j % 5],
                rng.uniform(0.026, 0.116),
                4,
                70,
            )
    for j in range(12):
        # A few baby hairs trace the temples, leaving the cheekbones clear.
        z = rng.uniform(-1.4, 0.75)
        x = rng.uniform(-0.7, 1.1)
        anchors = np.array(
            [
                [2.4, 10, 11.7],
                [side * 4 + 1, 10.6, 13.55 + z],
                [side * (7.6 + x), 16, 12 + z],
                [side * (8.6 + x), 24, 9 + z],
                [side * 10, 31, 8 + z],
                [side * 10.5, 36, 7.2 + z],
                [side * 16, 41 + j * 0.65, 8 + z],
            ]
        )
        lock(anchors, j * 0.37, RUBY if j % 3 != 1 else EMBER, 0.18 if j % 4 == 0 else 0.057, 4, 44)


# Fill the space behind the jaw with short offset waves, leaving the face
# in front. The higher side of the part sweeps in an arch over the brow.
for sign in (-1, 1):
    for i in range(11):
        t = i / 10
        crest = 4.8 if sign < 0 else 1
        path = np.array(
            [
                [2.1, 12.9, 10 - 6 * t],
                [2.2 + sign * 3.4, 10.8 - crest, 11.3 - 7 * t],
                [sign * 8.4, 12.74 - crest, 10.75 - 6 * t],
                [sign * (9.1 + 3 * t), 19.25, 7 - 6 * t],
                [sign * (9.6 + 3.8 * t), 24.9, 5.25 - 6 * t],
                [sign * (8.2 + 4.2 * t), 34, 2.9 - 6 * t],
                [sign * (10.1 + 5.6 * t), 42, -4 - 4 * t],
                [sign * (13 + 3.7 * t), 53, -8 - 4 * t],
                [sign * (11.5 + 3.2 * t), 68 + 10 * t, -10 - 2 * t],
            ]
        )
        path[1:] += rng.normal(0, 0.48, size=path[1:].shape)
        lock(path, sign + 0.38 * i, [WINE, RUBY, WINE, COPPER][i % 4], 1.3, 7, 54)
        for j in range(4):
            wiggle = rng.normal(0, 0.76, size=path.shape)
            lock(path + wiggle, sign + 0.38 * i + 0.04 * j, EMBER if j == 2 else RUBY, 0.055, 4, 56)

# Two longer locks turn back on themselves below the shoulder. Use
# arc-length parametrization so the tight reverse curves stay rounded.
for sign in (-1, 1):
    control = np.array(
        [
            [2.1, 13.8, 13],
            [9, 17.75, 11],
            [10.9, 26.6, 9],
            [10.6, 34, 8.6],
            [17.2, 39.3, 8.2],
            [25.1, 45.6, 7.8],
            [27.7, 56.6, 8.2],
            [32.6, 64.9, 10.1],
            [32.3, 73.2, 11.5],
            [28.7, 75.4, 11.7],
            [26.38, 72.87, 11.42],
            [27.8, 70.51, 11.1],
            [29.6, 71.9, 10.8],
        ]
    )
    control[:, 0] *= sign
    control[0, 0] = 2.1
    if sign > 0:
        control[:, 1] += np.linspace(0, -7.4, len(control))
        control[:, 0] += np.linspace(0, 1.7, len(control))
    knots = np.r_[0, np.cumsum(np.linalg.norm(np.diff(control, axis=0), axis=1))]
    t = np.linspace(0, 1, 112)
    arc = CubicSpline(knots, control)(t * knots[-1])
    radius = np.interp(t, [0, 0.19, 0.47, 0.7, 0.87, 1], [0.1, 0.5, 0.86, 0.58, 0.32, 0.018])
    sweep(arc, radius, CURL, HAIR, 1.34, 9)
    for i in range(9):
        curve = arc.copy()
        curve[:, 0] += np.sin(t * (6 + 0.48 * i) + i) * radius * 1.28
        curve[:, 2] += radius * (0.93 + 0.29 * np.cos(i + t * 7))
        ribbon(curve, 0.045 * radius, [WINE, CURL, COPPER][i % 3])


def silhouette(points, meta):
    """Pose the finished sculpture before computing normals and visible anchors."""
    x, y, _ = points.T.copy()
    hair = meta[:, 0] == HAIR
    # Sweep both curtains behind the shoulders. Keep the high part and
    # the ends of the two returning curls, but uncover the right clavicle.
    gather = ease((y - 13) / 22) * (1 - ease((y - 43) / 34))
    right = ease((x + 5) / 13)
    width = 1 - (0.47 + 0.095 * right) * gather
    fall = ease((y - 31) / 21)
    width -= (0.23 + 0.17 * right) * fall * (meta[:, 3] != CURL)
    # Fold the far temple around the skull in depth. The near side keeps
    # one generous bend from the part over the temple and down to the nape.
    temple = 1 - ease((y - 22) / 12)
    overhang = 0.74 * np.maximum(x - 7.1, 0) - 0.47 * np.maximum(-x - 11, 0)
    points[hair, 0] = (x * width - 1.9 * gather - overhang * temple)[hair]
    points[hair, 2] -= ((9 + 5 * right) * gather + 5 * fall + 0.9 * overhang * temple)[hair]
    # Roll the broad roots over the skull. A soft ellipsoidal limit keeps
    # their cross sections from forming a comb in profile. Fine tips escape.
    cap = hair & (y < 22)
    offset = points[cap] - [0, 21, 4.5]
    radius = np.linalg.norm(offset / [13.3, 17.4, 12.7], axis=1)
    excess = np.maximum(0, radius - 0.9)
    correction = (excess - 0.1 * np.tanh(10 * excess)) / np.maximum(radius, 1e-6)
    correction *= ease((22 - y[cap]) / 8)
    correction *= np.where(meta[cap, 3] == EMBER, 0.73, 0.95)
    points[cap] -= offset * correction[:, None]
    # A slight counterturn through the collar. Both the cloth and sleeve
    # follow the shoulder, fading to the rest rig well before the elbow.
    trunk = (meta[:, 0] == TORSO) | (meta[:, 0] == SLEEVE)
    turn = ease((y - 30) / 12) * (1 - ease((y - 44) / 20))
    points[trunk, 1] += ((1.22 - 0.108 * x) * turn)[trunk]
    points[trunk, 2] += ((0.145 * x - 0.48) * turn)[trunk]
    points[trunk, 0] -= (0.92 * turn + x * 0.045 * turn)[trunk]
    # Pivot at the bridge to leave the bowed gaze on the package. The
    # hair roots and the collar share the turn, the fingers stay fixed.
    head = ((meta[:, 0] == MASK) | hair | trunk) & (y < 42)
    pivot = np.array([0, 21, 12])
    rotation = Rotation.from_euler("y", 0.105)
    local = points[head] - pivot
    points[head] += (rotation.apply(local) - local) * ease((42 - y[head, None]) / 10)
    return points


# Several continuous arcs cross the crown from a high part and turn
# behind the left temple. A few finer fibres lift clear of the main lock.
for i in range(12):
    t = i / 11
    arc = np.array([
        [4.2, 13, 9], [4.1, 8.5, 10], [-1.7, 6.4, 10.4],
        [-8.8, 10.6, 9], [-12, 21, 5], [-12, 30, 2],
        [-16, 41, -2], [-20, 52, -6], [-18, 69, -8],
    ], dtype=float)
    arc[:, 2] -= 10.5 * t
    arc[1:5, 0] += (t - 0.5) * 3.3
    arc[1:4, 1] += 1.4 * t
    lock(arc, 0.32 * i, RUBY if i % 2 else WINE, 1.55, 8, 64)
    for j in range(5):
        fibre = arc + rng.normal(0, 0.43, size=arc.shape)
        fibre[1:4, 1] -= (j / 4) ** 3 * (0.8 + 1.8 * t)
        lock(fibre, 0.32 * i + 0.04 * j, EMBER, 0.072, 4, 68)


# A loose, narrow wave drops from the far temple behind the jaw. This
# leaves air between the crown and shoulder even when the hair is backlit.
for i in range(6):
    arc = np.array([
        [4.5, 12, 11], [8.1, 15, 9], [10.6, 21, 6], [15.1, 28, 5],
        [20, 34, 4], [25, 39, 1], [24, 47, -5], [17, 61, -9],
    ], dtype=float)
    arc[1:] += rng.normal(0, 0.38, size=arc[1:].shape)
    arc[:, 2] -= 0.8 * i
    lock(arc, 0.25 * i, COPPER if i % 2 else EMBER, 0.16, 4, 60)


def surface_samples(vertices, faces, meta):
    """Bake visibility once. Store triangle IDs and barycentric weights, never pixels."""
    rng = np.random.default_rng(904)
    a, b, c = vertices[faces].transpose(1, 0, 2)
    cross = np.cross(b - a, c - a)
    area = np.linalg.norm(cross, axis=1) * 0.5
    # Fine fingers must still read in the 48pt HUD.
    hand = meta[faces[:, 0], 1] > 0.1 * 255
    count = np.floor(area * np.where(hand, 56, 13) + rng.random(len(area))).astype(int)
    tri = np.repeat(np.arange(len(faces)), count)
    u, v = rng.random((2, len(tri)))
    flip = u + v > 1
    u[flip], v[flip] = 1 - u[flip], 1 - v[flip]
    points = a[tri] + (b[tri] - a[tri]) * u[:, None] + (c[tri] - a[tri]) * v[:, None]
    proj = (points[:, :2] - [0, 52]) * 260 / (260 - points[:, 2:])
    # Keep upper limbs as an independent layer during the fold and reach.
    part = meta[faces[tri, 0], 0]
    limb = (part == HAND) | (part == SLEEVE)
    resolution = np.where(limb, 4.8, 2.4)
    cells = np.floor(proj * resolution[:, None]).astype(int)
    bins = cells[:, 0] + 2048 * cells[:, 1] + 2000000 * limb
    order = np.argsort(-points[:, 2])
    keep = order[np.unique(bins[order], return_index=True)[1]]
    # Samples from hair or the collar can fall into gaps
    # between stochastic face samples. Reject them in the shadow of
    # the head using the actual projected contour at that height.
    face = vertices[meta[:, 0] == MASK]
    profile = (face[:, :2] - [0, 52]) * 260 / (260 - face[:, 2:])
    edge = np.linspace(profile[:, 1].min(), profile[:, 1].max(), 61)
    sections = [profile[abs(profile[:, 1] - h) < 0.45, 0] for h in edge]
    left = [section.min(initial=0) for section in sections]
    right = [section.max(initial=0) for section in sections]
    x, y = proj[keep].T
    occluded = (
        ((part[keep] == HAIR) | (part[keep] == TORSO))
        & (points[keep, 2] < 12.7)
        & (x > np.interp(y, edge, left, left=0, right=0))
        & (x < np.interp(y, edge, right, left=0, right=0))
    )
    keep = keep[~occluded]
    # Scatter fine grains across the fabric. The runtime shades these
    # points from the right using interpolated surface normals.
    mesh = meta[faces[tri[keep], 0]]
    density = np.choose(mesh[:, 0], [0.57, 0.19, 0.94, 0.28, 0.23])
    density[mesh[:, 1] > 80] = 0.42
    # Do not turn raised fabric details or the rear yoke into glowing lines.
    density[mesh[:, 3] == PIPING] = 0
    density[mesh[:, 3] == EMBER] = 0.59
    density[mesh[:, 3] == CURL] = 0.60
    density *= 1 - 0.82 * ease((points[keep, 1] - 72) / 42)
    take = keep[rng.random(len(keep)) < density]
    take = take[np.argsort(points[take, 2])]
    print("Visible samples by part:", np.bincount(part[take]))
    uv = np.floor(np.stack([u[take], v[take]], axis=1) * 65535).astype("<u2")
    return np.column_stack([tri[take].astype("<u4"), uv.view("<u4")]).astype("<u4")


# One indexed mesh in meters, including colors, normals and per-vertex
# metadata. Standard glTF viewers can inspect it without the Swift runtime.
def write_glb():
    f = np.vstack(triangles)
    m = np.vstack(attributes)
    posed = silhouette(np.vstack(vertices), m)
    p = ((posed - [0, 186.3, 0]) * [0.01, -0.01, 0.01]).astype("<f4")
    assert np.isfinite(p).all() and f.max() < len(p)
    a, b, c = p[f].transpose(1, 0, 2)
    face = np.cross(b - a, c - a)
    normals = np.zeros_like(p)
    for i in range(3):
        np.add.at(normals, f[:, i], face)
    # Average adjacent normals only inside the newly fitted cloth.
    cloth = posed[:len(vertices[0])]
    marks = attributes[0]
    front_ids = np.flatnonzero(
        ((marks[:, 0] == TORSO) | (marks[:, 0] == SLEEVE)) & (marks[:, 3] == SUIT)
        & (cloth[:, 1] > 38) & (cloth[:, 1] < 73) & ((cloth[:, 2] > 4) | (abs(cloth[:, 0]) > 12))
    )
    links = np.vstack([triangles[0][:, [i, (i + 1) % 3]] for i in range(3)])
    graph = coo_matrix((np.ones(len(links)), links.T), shape=(len(vertices[0]),) * 2).tocsr()
    rows = graph[front_ids]
    surface = unit(normals[:len(vertices[0])])
    for _ in range(4):
        surface[front_ids] = unit(surface[front_ids] + unit(rows @ surface))
    normals[front_ids] = surface[front_ids]
    palette = np.array(
        [
            [44, 35, 44],
            [143, 62, 70],
            [75, 11, 27],
            [158, 19, 44],
            [37, 28, 36],
            [245, 46, 75],
            [202, 32, 54],
            [105, 14, 29],
            [188, 26, 48],
        ]
    )
    rgb = np.rint((palette[m[:, 3]] / 255) ** 2.2 * 255).astype("u1")
    color = np.column_stack([rgb, np.full(len(rgb), 255, "u1")])
    blob = bytearray()
    views, accessors = [], []

    def append(array, component, kind, normalized=False):
        # GL_ELEMENT_ARRAY_BUFFER for the index stream, GL_ARRAY_BUFFER for attributes.
        target = 34963 if kind == "SCALAR" else 34962
        views.append({"buffer": 0, "byteOffset": len(blob), "byteLength": array.nbytes, "target": target})
        info = {"bufferView": len(views) - 1, "componentType": component, "count": len(array), "type": kind}
        if not accessors:
            info.update(min=array.min(0).tolist(), max=array.max(0).tolist())
        if normalized:
            info["normalized"] = True
        accessors.append(info)
        blob.extend(array.tobytes())
        blob.extend(b"\0" * (-len(blob) % 4))

    append(p, 5126, "VEC3")
    append(unit(normals).astype("<f4"), 5126, "VEC3")
    append(color, 5121, "VEC4", True)
    append(m, 5121, "VEC4")
    append(f.astype("<u4").ravel(), 5125, "SCALAR")
    samples = surface_samples(posed, f, m)
    views.append({"buffer": 0, "byteOffset": len(blob), "byteLength": samples.nbytes})
    blob.extend(samples.tobytes())
    model = {
        "extras": {"cydeckSamples": len(views) - 1},
        "extensionsUsed": ["KHR_materials_specular"],
        "asset": {
            "version": "2.0",
            "generator": "Cydeck Alt 1",
            "copyright": "Cydeck. Base topology and joint weights from MakeHuman Community (CC0).",
        },
        "scene": 0,
        "scenes": [{"nodes": [0]}],
        "nodes": [{"name": "Alt", "mesh": 0}],
        "meshes": [
            {
                "name": "Alt",
                "primitives": [
                    {
                        "attributes": {"POSITION": 0, "NORMAL": 1, "COLOR_0": 2, "_POSE": 3},
                        "indices": 4,
                        "material": 0,
                    }
                ],
            }
        ],
        "materials": [
            {
                "name": "Matte weave",
                "extensions": {"KHR_materials_specular": {"specularFactor": 0}},
                "doubleSided": True,
                "pbrMetallicRoughness": {"metallicFactor": 0, "roughnessFactor": 1},
            }
        ],
        "buffers": [{"byteLength": len(blob)}],
        "bufferViews": views,
        "accessors": accessors,
    }
    meta = json.dumps(model, separators=(",", ":")).encode()
    meta += b" " * (-len(meta) % 4)
    output.write_bytes(
        struct.pack("<4sIII4s", b"glTF", 2, 28 + len(meta) + len(blob), len(meta), b"JSON")
        + meta
        + struct.pack("<I4s", len(blob), b"BIN\0")
        + blob
    )
    print(len(p), "vertices,", len(f), "triangles,", output.stat().st_size, "bytes")


write_glb()
