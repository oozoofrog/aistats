import Foundation
import Swiftal
import simd

/// Deterministic 64-bit SplitMix64 generator used to assemble non-uniform,
/// collision-free clockwork layouts from a single seed.
struct HistoryRNG: Sendable {
    private var state: UInt64

    init(seed: UInt64) {
        state = seed == 0 ? 0x9E3779B97F4A7C15 : seed
    }

    mutating func nextUInt64() -> UInt64 {
        state &+= 0x9E3779B97F4A7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        return z ^ (z >> 31)
    }

    mutating func nextFloat() -> Float {
        Float(nextUInt64() >> 40) / Float(1 << 24)
    }

    mutating func float(in range: ClosedRange<Float>) -> Float {
        range.lowerBound + (range.upperBound - range.lowerBound) * nextFloat()
    }

    mutating func int(in range: ClosedRange<Int>) -> Int {
        let span = UInt64(range.upperBound - range.lowerBound + 1)
        return range.lowerBound + Int(nextUInt64() % span)
    }

    mutating func bool(probability: Float = 0.5) -> Bool {
        nextFloat() < probability
    }

    mutating func pick<T>(_ items: [T]) -> T {
        items[int(in: 0...(items.count - 1))]
    }

    mutating func shuffled<T>(_ items: [T]) -> [T] {
        var copy = items
        guard copy.count > 1 else { return copy }
        for i in stride(from: copy.count - 1, through: 1, by: -1) {
            let j = int(in: 0...i)
            copy.swapAt(i, j)
        }
        return copy
    }
}

/// Distinct metallic surface treatments that stay legible on transparent dark/light desktops.
enum HistoryMetalPalette: Int, CaseIterable, Sendable, Equatable {
    case brass, verdigris, copper, bluedSteel, pewterBronze

    var dark: RGB {
        switch self {
        case .brass: RGB(hex: 0x683513)
        case .verdigris: RGB(hex: 0x10292B)
        case .copper: RGB(hex: 0x5B2314)
        case .bluedSteel: RGB(hex: 0x162233)
        case .pewterBronze: RGB(hex: 0x352B23)
        }
    }

    var mid: RGB {
        switch self {
        case .brass: RGB(hex: 0xAC6B28)
        case .verdigris: RGB(hex: 0x294545)
        case .copper: RGB(hex: 0x9C4E2C)
        case .bluedSteel: RGB(hex: 0x2F4963)
        case .pewterBronze: RGB(hex: 0x725C43)
        }
    }

    var bright: RGB {
        switch self {
        case .brass: RGB(hex: 0xFFD789)
        case .verdigris: RGB(hex: 0x92ACA1)
        case .copper: RGB(hex: 0xF7B07B)
        case .bluedSteel: RGB(hex: 0xA8C8DE)
        case .pewterBronze: RGB(hex: 0xDFC79C)
        }
    }

    var accent: ColorRGBA {
        switch self {
        case .brass: HistoryMechanism.ivory
        case .verdigris: RGB(hex: 0x94E0BF).rgba
        case .copper: HistoryMechanism.ivory
        case .bluedSteel: HistoryMechanism.brass
        case .pewterBronze: HistorySheet.cursor
        }
    }
}

/// Distinct machined gear-wheel architectures sharing the exact same involute rim.
enum HistoryWheelStyle: Equatable, Sendable {
    case spoked(count: Int)
    case curvedSpokes(count: Int)
    case drilledDisc(holes: Int)
    case compoundPinion(innerTeeth: Int)
    case ratchetCore(teeth: Int)
    case genevaHub(slots: Int)
    case camLobe(eccentricity: Float)

    var familyTag: Int {
        switch self {
        case .spoked: 0
        case .curvedSpokes: 1
        case .drilledDisc: 2
        case .compoundPinion: 3
        case .ratchetCore: 4
        case .genevaHub: 5
        case .camLobe: 6
        }
    }
}

/// Non-gear kinematic mechanisms mounted on the board and driven by the shared GPU clock.
struct HistoryBoardMechanism: Sendable, Equatable {
    enum Kind: Sendable, Equatable {
        /// Reciprocating Scotch-yoke micro-piston driven by `hostWheel` along `angle`.
        case piston(hostID: String, hostTeeth: Int, direction: Float, origin: SIMD2<Float>,
                    angle: Float, crank: Float, rodLength: Float, palette: HistoryMetalPalette)
        /// Epicyclic satellite carrier orbiting `hostWheel` with a co-rotating pinion/bob.
        case planetary(hostID: String, hostTeeth: Int, direction: Float, origin: SIMD2<Float>,
                       orbitRadius: Float, arms: Int, satelliteTeeth: Int, palette: HistoryMetalPalette)
        /// Balance-wheel / timing escapement oscillator ring coaxial with a fast wheel.
        case balanceRing(hostID: String, hostTeeth: Int, direction: Float, origin: SIMD2<Float>,
                         radius: Float, screws: Int, palette: HistoryMetalPalette)
        /// Exposed helical worm / leadscrew mounted between two bearings in an open cavity.
        case worm(start: SIMD2<Float>, length: Float, vertical: Bool, turns: Int, teeth: Int,
                  direction: Float, palette: HistoryMetalPalette)
    }

    let id: String
    let kind: Kind
}

/// Asymmetric watchmaker bridge or diagonal truss strut supporting the randomized train.
struct HistoryBridgeStrut: Sendable, Equatable {
    enum Style: Int, Sendable, Equatable {
        case strut, chamferPlate, arcRail, jewelBridge
    }
    let from: SIMD2<Float>
    let to: SIMD2<Float>
    let style: Style
    let gauge: Float
    let hasOilCup: Bool
}

/// Procedural blueprint for a single station along the vertical rack spine (`HistoryCase`).
struct HistoryRackStation: Sendable, Equatable {
    enum Attachment: Sendable, Equatable {
        case rod(length: Float, angle: Float)
        case idler(id: String, teeth: Int, angle: Float, style: HistoryWheelStyle, palette: HistoryMetalPalette)
        case yoke(prefix: String, angle: Float, crank: Float, rodLength: Float, palette: HistoryMetalPalette)
        case bracket(length: Float, hasJewel: Bool)
    }

    let index: Int
    let id: String
    let y: Float
    let teeth: Int
    let style: HistoryWheelStyle
    let palette: HistoryMetalPalette
    let attachment: Attachment
}

/// Procedural inline coupling style for gaps between readout labels in `HistoryCounter`.
enum HistoryCouplerKind: Sendable, Equatable {
    case helicalScrew(pitch: Float, leftHanded: Bool, palette: HistoryMetalPalette)
    case reciprocatingPiston(stroke: Float, teeth: Int, direction: Float, palette: HistoryMetalPalette)
    case bevelTorsion(collarFraction: Float, teeth: Int, palette: HistoryMetalPalette)
    case twinShuttle(stroke: Float, teeth: Int, direction: Float, palette: HistoryMetalPalette)
}

/// Procedural beam architecture for the four update linkage arms (`HistoryLinkage`).
enum HistoryBeamStyle: Int, CaseIterable, Sendable, Equatable {
    case ribbedChannel, trussCutout, twinRails, rivetedGirder
}

/// Complete procedural mechanical layout generated from one 64-bit seed.
/// Every wheel, auxiliary mechanism, bridge, shutter leaf and rack profile is
/// collision-checked and kinematically locked to the shared tooth clock.
struct HistoryWorksPlan: Sendable, Equatable {
    static func == (lhs: Self, rhs: Self) -> Bool { lhs.seed == rhs.seed }
    let seed: UInt64
    let wheels: [HistoryGearTrain.Wheel]
    let branchIndices: [Int]
    let auxiliaries: [HistoryBoardMechanism]
    let bridges: [HistoryBridgeStrut]
    let shutterSeams: [Float]
    let shutterPalettes: [HistoryMetalPalette]
    let linkageBeams: [HistoryBeamStyle]
    let linkageForearms: [Int]
    let guideAsymmetry: SIMD4<Float>
    let shuttleOffset: SIMD2<Float>

    static let defaultSeed: UInt64 = {
        if let raw = ProcessInfo.processInfo.environment["CYDECK_HIS_SEED"],
           let parsed = UInt64(raw) {
            return parsed
        }
        return UInt64.random(in: 1...UInt64.max)
    }()

    static let current = HistoryWorksPlan(seed: defaultSeed)

    /// Board half-extents in half-module units (safe margin inside both panel, HUD and update exchange).
    static let maxExtentX: Float = 94
    static let maxExtentY: Float = 100
    static let clearance: Float = 3.8

    init(seed: UInt64) {
        self.seed = seed
        var rng = HistoryRNG(seed: seed)

        let driveStyle = Self.pickStyle(&rng, teeth: 36, avoiding: nil, allowCompound: false)
        let drive = HistoryGearTrain.Wheel(
            id: "his.train.drive", teeth: 36, direction: 1,
            center: .zero, phase: rng.float(in: 0...(2 * .pi / 36)), parent: nil,
            style: driveStyle, palette: .brass, zOffset: 0
        )
        var chain: [HistoryGearTrain.Wheel] = [drive]

        func fits(_ center: SIMD2<Float>, teeth: Int, parentID: String) -> Bool {
            let r = Float(teeth) + HistoryTooth.tip
            guard abs(center.x) + r <= Self.maxExtentX,
                  abs(center.y) + r <= Self.maxExtentY else { return false }
            for other in chain {
                let d = simd_length(center - other.center)
                if other.id == parentID {
                    if abs(d - Float(teeth + other.teeth)) > 0.01 { return false }
                } else if d <= Float(teeth + other.teeth) + Self.clearance {
                    return false
                }
            }
            return true
        }

        // 1. Place 4 primary branches in broad asymmetric sectors (preserving 4 distinct
        // pinion tooth counts for the 4 update linkage hubs, never mirrored).
        let primaryPool = rng.shuffled([11, 12, 13, 14, 15, 16, 17, 18, 19, 20, 21, 22])
        var usedPrimaryTeeth: Set<Int> = []
        let sectors: [(String, Float, Float)] = [
            ("nw", -1, -1), ("ne", 1, -1), ("sw", -1, 1), ("se", 1, 1)
        ]
        var primaryIndices: [Int] = []
        for (idx, (tag, sx, sy)) in sectors.enumerated() {
            var placed: HistoryGearTrain.Wheel?
            let candidates = primaryPool.filter { !usedPrimaryTeeth.contains($0) }
            for teeth in candidates {
                for _ in 0..<24 {
                    let deg = rng.float(in: 22...72)
                    let rad = deg * .pi / 180
                    let angle = atan2(sy * sin(rad), sx * cos(rad))
                    let candidate = drive.meshing(
                        tag + ".pinion", teeth: teeth, along: angle,
                        style: Self.pickStyle(&rng, teeth: teeth, avoiding: drive.style.familyTag),
                        palette: Self.pickPalette(&rng, avoiding: drive.palette, direction: -drive.direction),
                        zOffset: rng.float(in: -1.5...1.5)
                    )
                    if fits(candidate.center, teeth: teeth, parentID: drive.id) {
                        placed = candidate
                        break
                    }
                }
                if placed != nil { break }
            }
            // Guaranteed fallback with known-safe sector angles if dense packing rejected candidates.
            let finalPinion: HistoryGearTrain.Wheel
            if let placed {
                finalPinion = placed
            } else {
                let fallbackTeeth = [14, 20, 17, 12][idx]
                let fallbackDeg: Float = [39, 52, 49, 37][idx] * .pi / 180
                let angle = atan2(sy * sin(fallbackDeg), sx * cos(fallbackDeg))
                finalPinion = drive.meshing(
                    tag + ".pinion", teeth: fallbackTeeth, along: angle,
                    style: Self.pickStyle(&rng, teeth: fallbackTeeth, avoiding: drive.style.familyTag),
                    palette: Self.pickPalette(&rng, avoiding: drive.palette, direction: -drive.direction),
                    zOffset: 0
                )
            }
            usedPrimaryTeeth.insert(finalPinion.teeth)
            primaryIndices.append(chain.count)
            chain.append(finalPinion)
        }
        self.branchIndices = primaryIndices

        // 2. Optionally attach 1-2 extra irregular hub spurs directly off the central drive
        // in the left/right/top/bottom gaps to break 4-fold visual symmetry.
        let extraSpurAngles: [Float] = rng.shuffled([0, .pi, .pi / 2, -.pi / 2])
        var extraCount = 0
        for baseAngle in extraSpurAngles where extraCount < 2 {
            let jitter = rng.float(in: -0.22...0.22)
            let teeth = rng.int(in: 10...15)
            let candidate = drive.meshing(
                "spur.\(extraCount)", teeth: teeth, along: baseAngle + jitter,
                style: Self.pickStyle(&rng, teeth: teeth, avoiding: drive.style.familyTag),
                palette: Self.pickPalette(&rng, avoiding: drive.palette, direction: -drive.direction),
                zOffset: rng.float(in: -1.5...1.5)
            )
            if fits(candidate.center, teeth: teeth, parentID: drive.id) {
                chain.append(candidate)
                extraCount += 1
            }
        }

        // 3. Stochastically grow multi-depth chains & side-forks from existing wheels until
        // reaching a randomized target density (16..22 wheels).
        let targetWheels = rng.int(in: 16...21)
        var childCounts: [String: Int] = [:]
        var serial = 0
        // Seed each primary branch with at least one outward idler first so all sectors have reach.
        for pIdx in primaryIndices {
            let parent = chain[pIdx]
            let outward = atan2(parent.center.y, parent.center.x)
            for _ in 0..<28 {
                let teeth = rng.int(in: 11...26)
                let angle = outward + rng.float(in: -1.15...1.15)
                let candidate = parent.meshing(
                    "g\(serial)", teeth: teeth, along: angle,
                    style: Self.pickStyle(&rng, teeth: teeth, avoiding: parent.style.familyTag),
                    palette: Self.pickPalette(&rng, avoiding: parent.palette, direction: -parent.direction),
                    zOffset: rng.float(in: -1.6...1.6)
                )
                if fits(candidate.center, teeth: teeth, parentID: parent.id) {
                    chain.append(candidate)
                    childCounts[parent.id, default: 0] += 1
                    serial += 1
                    break
                }
            }
        }

        // Free stochastic branching & side-forks across the board.
        var attempts = 0
        while chain.count < targetWheels && attempts < 420 {
            attempts += 1
            // Bias toward non-drive wheels with fewer children to create organic branching trees.
            let pool = chain.dropFirst().filter { childCounts[$0.id, default: 0] < 2 }
            guard !pool.isEmpty else { break }
            let parent = rng.pick(Array(pool))
            let teeth = rng.int(in: 10...24)
            let angle = rng.float(in: -Float.pi...Float.pi)
            let candidate = parent.meshing(
                "g\(serial)", teeth: teeth, along: angle,
                style: Self.pickStyle(&rng, teeth: teeth, avoiding: parent.style.familyTag),
                palette: Self.pickPalette(&rng, avoiding: parent.palette, direction: -parent.direction),
                zOffset: rng.float(in: -1.6...1.6)
            )
            if fits(candidate.center, teeth: teeth, parentID: parent.id) {
                chain.append(candidate)
                childCounts[parent.id, default: 0] += 1
                serial += 1
            }
        }
        self.wheels = chain

        // 4. Attach diverse non-gear kinematic mechanisms (pistons, planetary carriers,
        // balance oscillators, and helical worms) onto randomized shafts and open pockets.
        var aux: [HistoryBoardMechanism] = []
        var usedHosts: Set<String> = [drive.id]

        // 4a. 2-3 reciprocating Scotch-yoke micro-pistons at arbitrary randomized angles.
        let pistonCount = rng.int(in: 2...3)
        let pistonHosts = rng.shuffled(Array(chain.dropFirst().filter { $0.teeth >= 12 }))
        var placedPistons = 0
        for host in pistonHosts where placedPistons < pistonCount && !usedHosts.contains(host.id) {
            let crank = min(Float(host.teeth) * 0.56, rng.float(in: 5.5...9.5))
            let rodLength = rng.float(in: 22...36)
            var chosenAngle: Float?
            for _ in 0..<24 {
                let phi = rng.float(in: -Float.pi...Float.pi)
                let tip = host.center + SIMD2(cos(phi), sin(phi)) * (crank + rodLength)
                let mid = host.center + SIMD2(cos(phi), sin(phi)) * (crank + rodLength * 0.55)
                if abs(tip.x) <= Self.maxExtentX - 4 && abs(tip.y) <= Self.maxExtentY - 4
                    && simd_length(mid) > 36 {
                    chosenAngle = phi
                    break
                }
            }
            if let phi = chosenAngle {
                usedHosts.insert(host.id)
                let palette = Self.pickPalette(&rng, avoiding: host.palette, direction: -host.direction)
                aux.append(HistoryBoardMechanism(
                    id: "his.aux.piston.\(placedPistons)",
                    kind: .piston(hostID: host.id, hostTeeth: host.teeth, direction: host.direction,
                                  origin: host.center, angle: phi, crank: crank, rodLength: rodLength,
                                  palette: palette)
                ))
                placedPistons += 1
            }
        }

        // 4b. 1-2 epicyclic / planetary satellite carriers mounted coaxially on large wheels.
        let planetaryHosts = rng.shuffled(Array(chain.dropFirst().filter { $0.teeth >= 16 && !usedHosts.contains($0.id) }))
        let planetaryCount = min(rng.int(in: 1...2), planetaryHosts.count)
        for i in 0..<planetaryCount {
            let host = planetaryHosts[i]
            usedHosts.insert(host.id)
            let arms = rng.pick([2, 3])
            let orbit = Float(host.teeth) * rng.float(in: 0.46...0.58)
            let satTeeth = rng.int(in: 8...11)
            let palette = Self.pickPalette(&rng, avoiding: host.palette, direction: -host.direction)
            aux.append(HistoryBoardMechanism(
                id: "his.aux.planet.\(i)",
                kind: .planetary(hostID: host.id, hostTeeth: host.teeth, direction: host.direction,
                                 origin: host.center, orbitRadius: orbit, arms: arms,
                                 satelliteTeeth: satTeeth, palette: palette)
            ))
        }

        // 4c. 1-2 horological balance / escapement timing rings on fast small wheels.
        let balanceHosts = rng.shuffled(Array(chain.dropFirst().filter { $0.teeth <= 16 && !usedHosts.contains($0.id) }))
        let balanceCount = min(rng.int(in: 1...2), balanceHosts.count)
        for i in 0..<balanceCount {
            let host = balanceHosts[i]
            usedHosts.insert(host.id)
            let radius = Float(host.teeth) * rng.float(in: 0.72...0.88)
            let screws = rng.pick([6, 8, 10])
            let palette = Self.pickPalette(&rng, avoiding: host.palette, direction: host.direction)
            aux.append(HistoryBoardMechanism(
                id: "his.aux.balance.\(i)",
                kind: .balanceRing(hostID: host.id, hostTeeth: host.teeth, direction: host.direction,
                                   origin: host.center, radius: radius, screws: screws, palette: palette)
            ))
        }

        // 4d. 1-2 exposed helical worm shafts tucked inside the mechanism envelope,
        // each anchored via a mounting bracket to its nearest wheel arbor.
        let wormCandidates: [(SIMD2<Float>, Float, Bool)] = rng.shuffled([
            (SIMD2(-64, -78), rng.float(in: 30...46), false),
            (SIMD2(18, -78), rng.float(in: 30...46), false),
            (SIMD2(-62, 78), rng.float(in: 32...48), false),
            (SIMD2(16, 78), rng.float(in: 30...46), false),
            (SIMD2(-74, -26), rng.float(in: 34...52), true),
            (SIMD2(74, -24), rng.float(in: 34...52), true)
        ])
        var wormIndex = 0
        for (start, length, vertical) in wormCandidates where wormIndex < 2 {
            let end = start + (vertical ? SIMD2(0, length) : SIMD2(length, 0))
            guard abs(start.x) <= Self.maxExtentX - 4, abs(end.x) <= Self.maxExtentX - 4,
                  abs(start.y) <= Self.maxExtentY - 4, abs(end.y) <= Self.maxExtentY - 4 else { continue }
            let palette = rng.pick(HistoryMetalPalette.allCases)
            let teeth = rng.pick([10, 12, 14])
            aux.append(HistoryBoardMechanism(
                id: "his.aux.worm.\(wormIndex)",
                kind: .worm(start: start, length: length, vertical: vertical,
                            turns: max(3, Int(length / 7)), teeth: teeth,
                            direction: rng.bool() ? 1 : -1, palette: palette)
            ))
            wormIndex += 1
        }
        self.auxiliaries = aux

        // 5. Build asymmetric structural bridges & diagonal truss struts linking actual arbors.
        var bridgeList: [HistoryBridgeStrut] = []
        let byID = Dictionary(uniqueKeysWithValues: chain.map { ($0.id, $0) })
        for wheel in chain.dropFirst() {
            guard let pid = wheel.parent, let parent = byID[pid] else { continue }
            let style: HistoryBridgeStrut.Style
            if pid == drive.id {
                style = rng.bool(probability: 0.55) ? .jewelBridge : .chamferPlate
            } else {
                style = rng.pick([.strut, .strut, .chamferPlate, .jewelBridge])
            }
            bridgeList.append(HistoryBridgeStrut(
                from: parent.center, to: wheel.center, style: style,
                gauge: rng.float(in: 2.1...3.4), hasOilCup: rng.bool(probability: 0.45)
            ))
        }
        // Add 3-5 asymmetric diagonal cross-ties between nearby non-parent arbors so the
        // frame reads as an intricate watchmaker's movement plate rather than a rectangle.
        let leafWheels = rng.shuffled(Array(chain.dropFirst()))
        var tieCount = 0
        for i in 0..<leafWheels.count where tieCount < 4 {
            let a = leafWheels[i]
            if let b = leafWheels.dropFirst(i + 1).first(where: { other in
                let d = simd_length(a.center - other.center)
                return d > 34 && d < 115 && a.parent != other.id && other.parent != a.id
            }) {
                bridgeList.append(HistoryBridgeStrut(
                    from: a.center, to: b.center,
                    style: rng.bool(probability: 0.4) ? .arcRail : .strut,
                    gauge: rng.float(in: 1.8...2.8), hasOilCup: rng.bool(probability: 0.35)
                ))
                tieCount += 1
            }
        }
        self.bridges = bridgeList

        // 6. Procedurally generate 7 unequal shutter leaf seams summing to 2π.
        let rawWeights = (0..<7).map { i -> Float in
            // Guarantee strictly distinct spans by mixing jittered strata.
            0.55 + Float(i) * 0.13 + rng.float(in: 0.01...0.09)
        }
        let shuffledWeights = rng.shuffled(rawWeights)
        let totalWeight = shuffledWeights.reduce(0, +)
        let startAngle = rng.float(in: -Float.pi...Float.pi)
        var seams: [Float] = [startAngle]
        var cursor = startAngle
        for w in shuffledWeights.dropLast() {
            cursor += (w / totalWeight) * 2 * .pi
            seams.append(cursor)
        }
        seams.append(startAngle + 2 * .pi)
        self.shutterSeams = seams
        self.shutterPalettes = (0..<7).map { idx in
            idx == 0 || rng.bool(probability: 0.32) ? rng.pick([.brass, .copper]) : rng.pick([.verdigris, .bluedSteel])
        }

        // 7. Randomize update linkage beams, forearm permutation & guide asymmetry.
        self.linkageBeams = rng.shuffled(HistoryBeamStyle.allCases)
        self.linkageForearms = rng.shuffled([0, 1, 2, 3])
        self.guideAsymmetry = SIMD4(
            rng.float(in: 0.21...0.31),
            rng.float(in: 0.21...0.31),
            rng.float(in: -7...7),
            rng.float(in: -7...7)
        )
        self.shuttleOffset = SIMD2(rng.float(in: 28...38), rng.float(in: 28...38))
    }

    static func pickStyle(_ rng: inout HistoryRNG, teeth: Int, avoiding family: Int?,
                          allowCompound: Bool = true) -> HistoryWheelStyle {
        var candidates: [HistoryWheelStyle] = [
            .spoked(count: rng.pick([3, 4, 5, 6, 7])),
            .curvedSpokes(count: rng.pick([3, 4, 5])),
            .drilledDisc(holes: rng.pick([5, 6, 7]))
        ]
        if teeth >= 12 {
            candidates.append(.ratchetCore(teeth: rng.pick([10, 12, 15, 18])))
            candidates.append(.genevaHub(slots: rng.pick([4, 5])))
            candidates.append(.camLobe(eccentricity: rng.float(in: 0.22...0.34)))
        }
        if allowCompound && teeth >= 14 {
            candidates.append(.compoundPinion(innerTeeth: max(8, teeth / 2)))
        }
        let filtered = candidates.filter { $0.familyTag != family }
        return rng.pick(filtered.isEmpty ? candidates : filtered)
    }

    static func pickPalette(_ rng: inout HistoryRNG, avoiding previous: HistoryMetalPalette?,
                            direction: Float) -> HistoryMetalPalette {
        let warm: [HistoryMetalPalette] = [.brass, .copper, .pewterBronze]
        let cool: [HistoryMetalPalette] = [.verdigris, .bluedSteel, .pewterBronze]
        let pool = (direction > 0 ? warm : cool).filter { $0 != previous }
        return rng.pick(pool.isEmpty ? HistoryMetalPalette.allCases : pool)
    }

    /// Outermost anchor wheel in a given horizontal side (`<0` left, `>0` right) and vertical half.
    func anchorWheel(side: Float, row: Float) -> HistoryGearTrain.Wheel {
        let candidates = wheels.dropFirst().filter {
            ($0.center.x * side >= -6) && ($0.center.y * row > 0)
        }
        return candidates.max {
            ($0.center.y * row + abs($0.center.x) * 0.35) < ($1.center.y * row + abs($1.center.x) * 0.35)
        } ?? wheels[branchIndices[(row < 0 ? 0 : 2) + (side < 0 ? 0 : 1)]]
    }

    /// Deterministic per-station blueprint for the vertical rack spine in `HistoryCase`.
    func rackStations(ys: [Float], exchange: Bool, auxiliary: Bool, width: Float) -> [HistoryRackStation] {
        var rng = HistoryRNG(seed: seed ^ (exchange ? 0xA51F31D9 : 0x5EEDCAFE) ^ (auxiliary ? 0x1357 : 0))
        var result: [HistoryRackStation] = []
        var lastFamily: Int?
        var lastPalette: HistoryMetalPalette?
        var yokeCount = 0
        var idlerCount = 0
        let fixedTenIndices: Set<Int> = exchange ? [0] : [0, 5] // Preserve pin.0.0 pitch check & HistoryPress input (pin.0.5)
        for (i, rawY) in ys.enumerated() {
            let locked = fixedTenIndices.contains(i)
            let y: Float = locked ? rawY : rawY + rng.float(in: -3.2...3.2)
            let teeth = locked ? HistoryCase.toothCount : rng.pick([10, 11, 12, 13, 14, 15, 16])
            let style = Self.pickStyle(&rng, teeth: teeth, avoiding: lastFamily, allowCompound: teeth >= 14)
            let palette = Self.pickPalette(&rng, avoiding: lastPalette, direction: i.isMultiple(of: 2) ? 1 : -1)
            lastFamily = style.familyTag
            lastPalette = palette

            let attachment: HistoryRackStation.Attachment
            if exchange {
                if i == 1 && !locked {
                    let idlerTeeth = rng.pick([11, 13, 15])
                    let idlerStyle = Self.pickStyle(&rng, teeth: idlerTeeth, avoiding: style.familyTag)
                    let idlerPalette = Self.pickPalette(&rng, avoiding: palette, direction: -1)
                    attachment = .idler(id: "his.case.aux.\(i)", teeth: idlerTeeth,
                                        angle: rng.float(in: -0.45...0.45), style: idlerStyle, palette: idlerPalette)
                } else {
                    attachment = .rod(length: width * rng.float(in: 0.22...0.34), angle: rng.float(in: -0.09...0.09))
                }
            } else if locked || auxiliary {
                attachment = .rod(length: rng.float(in: 10...16), angle: 0)
            } else {
                let gapAbove = i > 0 ? y - ys[i - 1] : 40
                let gapBelow = i + 1 < ys.count ? ys[i + 1] - y : 40
                let openVertical = min(gapAbove, gapBelow) >= 24
                let boardZone = y < 380
                let roll = rng.nextFloat()
                if openVertical && boardZone && roll < 0.34 && idlerCount < 3 {
                    let idlerTeeth = rng.pick([10, 11, 12, 13])
                    let idlerStyle = Self.pickStyle(&rng, teeth: idlerTeeth, avoiding: style.familyTag)
                    let idlerPalette = Self.pickPalette(&rng, avoiding: palette, direction: -1)
                    attachment = .idler(id: "his.case.aux.\(i)", teeth: idlerTeeth,
                                        angle: rng.float(in: -0.35...0.35), style: idlerStyle, palette: idlerPalette)
                    idlerCount += 1
                } else if openVertical && roll < 0.48 && yokeCount < 2 {
                    // Point along the vertical gutter outside boardZone so text is never crossed.
                    let yokeAngle: Float = boardZone ? rng.float(in: -0.18...0.18) : (rng.bool() ? .pi * 0.46 : -.pi * 0.46)
                    attachment = .yoke(prefix: "his.case.yoke.\(i).", angle: yokeAngle,
                                       crank: rng.float(in: 2.4...3.2), rodLength: rng.float(in: 11...15),
                                       palette: Self.pickPalette(&rng, avoiding: palette, direction: -1))
                    yokeCount += 1
                } else if roll < 0.72 {
                    attachment = .bracket(length: rng.float(in: 8...13), hasJewel: rng.bool(probability: 0.5))
                } else {
                    attachment = .rod(length: rng.float(in: 8...13), angle: rng.float(in: -0.22...0.22))
                }
            }
            result.append(HistoryRackStation(index: i, id: "his.case.pin.0.\(i)", y: y,
                                             teeth: teeth, style: style, palette: palette, attachment: attachment))
        }
        return result
    }

    /// Deterministic inline row coupling selector for `HistoryCounter` gaps.
    func couplerKind(readoutID: String, rowIndex: Int, span: Float) -> HistoryCouplerKind {
        // Keep the primary record spindle so existing phase-recovery tests always find a screw on `record`.
        if readoutID == "record" && rowIndex == 0 {
            return .helicalScrew(pitch: 5.0, leftHanded: false, palette: .copper)
        }
        var hash: UInt64 = seed ^ 0xD1B54A32D192ED03
        for byte in readoutID.utf8 {
            hash = (hash ^ UInt64(byte)) &* 0x100000001B3
        }
        hash ^= UInt64(rowIndex) &* 0x9E3779B97F4A7C15
        var rng = HistoryRNG(seed: hash)
        let palette = rng.pick(HistoryMetalPalette.allCases)
        if span < 26 {
            return .helicalScrew(pitch: rng.float(in: 4.2...6.2), leftHanded: rng.bool(), palette: palette)
        }
        switch rng.int(in: 0...3) {
        case 0:
            return .helicalScrew(pitch: rng.float(in: 4.0...6.8), leftHanded: rng.bool(), palette: palette)
        case 1:
            return .reciprocatingPiston(stroke: min(span * 0.16, rng.float(in: 3.5...6.5)),
                                        teeth: rng.pick([10, 12, 14, 16]),
                                        direction: rng.bool() ? 1 : -1, palette: palette)
        case 2:
            return .bevelTorsion(collarFraction: rng.float(in: 0.30...0.70),
                                 teeth: rng.pick([10, 12, 14]), palette: palette)
        default:
            return .twinShuttle(stroke: min(span * 0.18, rng.float(in: 4.0...7.5)),
                                teeth: rng.pick([12, 14, 18]),
                                direction: rng.bool() ? 1 : -1, palette: palette)
        }
    }
}
