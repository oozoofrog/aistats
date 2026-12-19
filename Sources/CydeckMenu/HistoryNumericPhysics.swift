import Foundation
import os
import Swiftal

/// Physical kinematics, magnitude scaling, Geneva carry causality, and digit-transition
/// memory for Deus Ex Numeric Change Visual Language v1.0
/// (`docs/design/DEUS_EX_NUMERIC_VISUAL_LANGUAGE.md`).
enum HistoryNumericPhysics {
    /// Magnitude-coupled dynamic profile derived from `|Δ|` of the enclosing numeric reading.
    struct Profile: Equatable, Sendable {
        enum Band: String, Sendable { case fine, medium, surge, transfer }
        let band: Band
        let duration: Float
        let burstLeaves: Int
        /// Stopper micro-recoil bounce angle (radians, `1.5°..2.5°`) on split-flap impact.
        let flapRecoilRadians: Float
        /// Geneva detent snap-back overshoot angle (radians, `~1.8°..2.3°`) on drum seating.
        let drumDetentRadians: Float
        /// Adjacent inline spindle angular velocity surge (radians added over `duration`, `+35%..+60%`).
        let spindlePulseRadians: Float
    }

    /// Fraction of split-flap stroke spent in ballistic gravity acceleration (`0.00..0.84`);
    /// remaining `0.16` performs damped stopper micro-recoil.
    static let flapDropFraction: Float = 0.84
    /// Fraction of preceding burst leaf drop at which the next leaf releases (`55%`).
    static let flapBurstOverlap: Float = 0.55
    /// Fraction of drum stroke spent in Geneva engagement + pitch sweep (`0.00..0.82`);
    /// remaining `0.18` snaps back from the detent overshoot into the notch.
    static let drumSweepFraction: Float = 0.82
    /// Exact fraction of lower-place drum stroke at which its carry tooth strikes the upper star pinion (`75%`).
    static let genevaCarryStrikeFraction: Double = 0.75
    /// Brass detent pawl kick lift angle (`~14°`).
    static let pawlLiftRadians: Float = 14 * .pi / 180
    /// Red carry lever strike rock angle (`~18°`).
    static let carryLeverStrikeRadians: Float = 18 * .pi / 180

    /// Strips shared unchanged trailing zero/decimal places (e.g. `82.0% -> 83.0%` => `820 -> 830` => `|Δ| = 1`)
    /// so decimal formatting never inflates a 1-unit tick into a surge burst.
    static func effectiveMagnitude(oldValue: Int, newValue: Int) -> Int {
        var a = oldValue, b = newValue
        while a != b && a % 10 == b % 10 {
            a /= 10
            b /= 10
        }
        return abs(b - a)
    }

    static func profile(magnitude: Int, isTransfer: Bool = false) -> Profile {
        if isTransfer {
            return Profile(
                band: .transfer,
                duration: 0.085,
                burstLeaves: 1,
                flapRecoilRadians: 1.5 * .pi / 180,
                drumDetentRadians: 1.8 * .pi / 180,
                spindlePulseRadians: 0.38
            )
        }
        let mag = abs(magnitude)
        if mag <= 1 {
            return Profile(
                band: .fine,
                duration: 0.12,
                burstLeaves: 1,
                flapRecoilRadians: 1.5 * .pi / 180,
                drumDetentRadians: 1.8 * .pi / 180,
                spindlePulseRadians: 0.42
            )
        } else if mag <= 9 {
            return Profile(
                band: .medium,
                duration: 0.18,
                burstLeaves: 2,
                flapRecoilRadians: 2.0 * .pi / 180,
                drumDetentRadians: 2.0 * .pi / 180,
                spindlePulseRadians: 0.64
            )
        } else {
            return Profile(
                band: .surge,
                duration: 0.24,
                burstLeaves: 3,
                flapRecoilRadians: 2.5 * .pi / 180,
                drumDetentRadians: 2.3 * .pi / 180,
                spindlePulseRadians: 0.90
            )
        }
    }

    /// Evaluates the exact composite GPU ballistic gravity drop angle `θ ∈ [0, π + recoil]`
    /// produced by our 3 nested Swiftal `SpatialTransition`s (`drop` linear + `accel` easeOut + `recoil` easeOut).
    /// - `u = 0`: `0` (exact start, zero initial velocity `f'(0) = 0`)
    /// - `u = 0.84`: `-(π + recoil)` (peak-velocity hard impact against the bottom brass stopper)
    /// - `u = 1.00`: `-π` (exact settled landing after damped recoil bounce)
    static func ballisticFlapAngle(normalizedTime u: Float, recoil: Float) -> Float {
        let t = min(1, max(0, u))
        let dropEnd = flapDropFraction
        let span = Float.pi + recoil
        let pDrop = min(1, t / dropEnd)
        let easeOutDrop = 1 - pow(1 - pDrop, 3)
        // Layer 1 (linear) + Layer 2 (easeOut) = -(span) * (1.5 * p^2 - 0.5 * p^3)
        let dropContribution = -span * (1.5 * pDrop - 0.5 * easeOutDrop)
        let recoilContribution: Float
        if t <= dropEnd {
            recoilContribution = 0
        } else {
            let pRec = min(1, (t - dropEnd) / max(0.001, 1 - dropEnd))
            let easeOutRec = 1 - pow(1 - pRec, 3)
            recoilContribution = recoil * easeOutRec
        }
        return dropContribution + recoilContribution
    }

    /// Builds `1...3` forward-falling split-flap leaf pairs `(front: oldTop, back: newBottom)`
    /// stepping authentically from `oldDigit` to `newDigit`.
    static func burstSequence(from oldDigit: Int, to newDigit: Int, count: Int) -> [(front: Int, back: Int)] {
        let clampedCount = max(1, min(3, count))
        guard oldDigit != newDigit else { return [] }
        if clampedCount == 1 {
            return [(oldDigit, newDigit)]
        }
        let forwardDist = (newDigit - oldDigit + 10) % 10
        if clampedCount == 2 {
            let step = max(1, forwardDist / 2)
            let mid = (oldDigit + step) % 10
            let safeMid = mid == newDigit ? (oldDigit + 1) % 10 : mid
            return [(oldDigit, safeMid), (safeMid, newDigit)]
        }
        let s1 = max(1, forwardDist / 3)
        let s2 = max(s1 + 1, (forwardDist * 2) / 3)
        let m1 = (oldDigit + s1) % 10
        let m2 = (oldDigit + s2) % 10
        let safeM1 = m1 == newDigit ? (oldDigit + 1) % 10 : m1
        let safeM2 = (m2 == newDigit || m2 == safeM1) ? (safeM1 + 1) % 10 : m2
        return [(oldDigit, safeM1), (safeM1, safeM2), (safeM2, newDigit)]
    }

    /// Signed mechanical drum step count from `oldDigit` to `newDigit` honoring mathematical sign `rowSign`:
    /// - `rowSign > 0`: strictly forward (`+1...+9`, e.g., `2 → 8` is `+6`, `9 → 0` is `+1`).
    /// - `rowSign < 0`: strictly reverse (`-1...-9`, e.g., `8 → 2` is `-6`, `0 → 9` is `-1`).
    /// - `rowSign == 0`: shortest signed step fallback.
    static func drumSignedSteps(from oldDigit: Int, to newDigit: Int, rowSign: Int) -> Int {
        guard oldDigit != newDigit else { return 0 }
        let fwd = (newDigit - oldDigit + 10) % 10
        let rev = (oldDigit - newDigit + 10) % 10
        if rowSign > 0 { return fwd }
        if rowSign < 0 { return -rev }
        return fwd <= rev ? fwd : -rev
    }

    /// Computes exact Geneva carry delays (`0.75 × stepDuration` per carry stage) and the set of
    /// columns whose carry lever physically strikes its left neighbor when `oldValue → newValue`.
    /// Column indices follow `HistoryFigureBank` order: `0` = leftmost (most significant), `columnCount - 1` = units.
    static func genevaCarryDelays(
        oldValue: Int64,
        newValue: Int64,
        columnCount: Int,
        stepDuration: Double
    ) -> (delays: [Double], carriedColumns: Set<Int>) {
        guard columnCount > 0 else { return ([], []) }
        var delays = Array(repeating: 0.0, count: columnCount)
        var carried: Set<Int> = []
        guard oldValue != newValue else { return (delays, carried) }

        let increasing = newValue > oldValue
        let totalDelta = abs(newValue - oldValue)
        var place: Int64 = 1
        var lowerCarryChainDelay = 0.0
        // Cap extra carry cascade stride on 9-digit byte rollovers so multi-digit transitions stay crisp.
        let strikeStride = min(0.095, stepDuration * genevaCarryStrikeFraction)

        for col in stride(from: columnCount - 1, through: 0, by: -1) {
            let oldDigit = Int((oldValue / place) % 10)
            let newDigit = Int((newValue / place) % 10)
            let nextPlace = place * 10
            let upperChanged = col > 0 && ((oldValue / nextPlace) != (newValue / nextPlace))
            // True single-decade rollover (`79 → 80`, `99 → 100`, `80 → 79`, `79 → 85`) delays the
            // upper drum until the exact 75% Geneva carry strike instant. Direct multi-decade surges
            // (`23 → 89`, `|Δ| >= nextPlace`) drive the upper drum with a tight `0.03s` engagement
            // cascade so the entire surge completes within its `0.24s` budget while still rocking the lever.
            let wrappedDigit = increasing ? (newDigit < oldDigit) : (newDigit > oldDigit)
            let isGenuineRollover = upperChanged && totalDelta < nextPlace && wrappedDigit
            let isMultiDecadeJump = upperChanged && totalDelta >= nextPlace

            if col < columnCount - 1 && carried.contains(col + 1) {
                delays[col] = lowerCarryChainDelay
            }
            if isGenuineRollover && oldDigit != newDigit {
                carried.insert(col)
                lowerCarryChainDelay = delays[col] + (col == columnCount - 1 ? stepDuration * genevaCarryStrikeFraction : strikeStride)
            } else if isMultiDecadeJump {
                carried.insert(col)
                lowerCarryChainDelay = delays[col] + 0.03
            } else {
                lowerCarryChainDelay = 0
            }
            place = nextPlace
        }
        return (delays, carried)
    }
}

/// Thread-safe, deterministic digit & register-row history allowing `HistoryCounter` and
/// `HistoryFigureBank` to render true 3-layer old→new split-flaps and carry metadata while
/// keeping unit tests completely isolated via `@TaskLocal` overrides.
enum HistoryNumericMemory {
    struct FlapChange: Equatable, Sendable {
        let oldDigit: Int
        let newDigit: Int
        let magnitude: Int
        let isTransfer: Bool
        var changed: Bool { oldDigit != newDigit }
    }

    struct RegisterRowState: Equatable, Sendable {
        let oldValue: Int64?
        let newValue: Int64?
        let columnCount: Int
    }

    /// Optional deterministic override for unit tests and offline Metal movie captures.
    @TaskLocal static var flapOverrides: [String: FlapChange]? = nil
    /// Optional deterministic override for `HistoryFigureBank` row values `(row -> RegisterRowState)`.
    @TaskLocal static var registerOverrides: [Int: RegisterRowState]? = nil
    /// Optional deterministic clock override for cache expiry checks.
    @TaskLocal static var clockOverride: Double? = nil

    private struct StoredFlap: Sendable {
        var prev: Int
        var curr: Int
        var magnitude: Int
        var rowValue: Int?
        var changedAt: Double
    }

    private struct StoredRow: Sendable {
        var prev: Int64?
        var curr: Int64?
        var changedAt: Double
    }

    private struct State: Sendable {
        var flaps: [String: StoredFlap] = [:]
        var rows: [String: StoredRow] = [:]
    }

    private static let store = OSAllocatedUnfairLock(initialState: State())

    /// Clears live runtime caches (used by tests when verifying cold-start behavior).
    static func reset() {
        store.withLock {
            $0.flaps.removeAll()
            $0.rows.removeAll()
        }
    }

    /// Resolves `(oldDigit, newDigit, magnitude)` for a split-flap slot `id`.
    static func resolveFlap(id: String, newDigit: Int, rowValue: Int?, isTransfer: Bool) -> FlapChange {
        if let forced = flapOverrides?[id] {
            return forced
        }
        let now = clockOverride ?? GPUMotionClock.now()
        return store.withLock { state in
            guard var entry = state.flaps[id] else {
                state.flaps[id] = StoredFlap(prev: newDigit, curr: newDigit, magnitude: 0,
                                             rowValue: rowValue, changedAt: now)
                return FlapChange(oldDigit: newDigit, newDigit: newDigit, magnitude: 0, isTransfer: isTransfer)
            }
            if entry.curr == newDigit {
                // Keep the recent transition alive during mid-flight redraws, then settle cleanly.
                if now - entry.changedAt <= 0.45 && entry.prev != entry.curr {
                    return FlapChange(oldDigit: entry.prev, newDigit: entry.curr,
                                      magnitude: entry.magnitude, isTransfer: isTransfer)
                }
                entry.prev = newDigit
                entry.magnitude = 0
                entry.rowValue = rowValue
                state.flaps[id] = entry
                return FlapChange(oldDigit: newDigit, newDigit: newDigit, magnitude: 0, isTransfer: isTransfer)
            }
            let mag: Int
            if let rNew = rowValue, let rOld = entry.rowValue {
                mag = max(1, HistoryNumericPhysics.effectiveMagnitude(oldValue: rOld, newValue: rNew))
            } else {
                mag = max(1, abs(newDigit - entry.curr))
            }
            let updated = StoredFlap(prev: entry.curr, curr: newDigit, magnitude: mag,
                                     rowValue: rowValue, changedAt: now)
            state.flaps[id] = updated
            return FlapChange(oldDigit: updated.prev, newDigit: updated.curr,
                              magnitude: updated.magnitude, isTransfer: isTransfer)
        }
    }

    /// Resolves `(oldValue, newValue)` for a `HistoryFigureBank` row (`scope + row`) so `HistoryDrive`
    /// knows exact signed direction and Geneva carry strike timing.
    static func resolveRegisterRow(scope: String, row: Int, newValue: Int64?, columnCount: Int) -> RegisterRowState {
        if let forced = registerOverrides?[row] {
            return forced
        }
        let key = "\(scope).\(row)"
        let now = clockOverride ?? GPUMotionClock.now()
        return store.withLock { state in
            guard var entry = state.rows[key] else {
                state.rows[key] = StoredRow(prev: newValue, curr: newValue, changedAt: now)
                return RegisterRowState(oldValue: newValue, newValue: newValue, columnCount: columnCount)
            }
            if entry.curr == newValue {
                if now - entry.changedAt <= 0.60 && entry.prev != entry.curr {
                    return RegisterRowState(oldValue: entry.prev, newValue: entry.curr, columnCount: columnCount)
                }
                entry.prev = newValue
                state.rows[key] = entry
                return RegisterRowState(oldValue: newValue, newValue: newValue, columnCount: columnCount)
            }
            let updated = StoredRow(prev: entry.curr, curr: newValue, changedAt: now)
            state.rows[key] = updated
            return RegisterRowState(oldValue: updated.prev, newValue: updated.curr, columnCount: columnCount)
        }
    }

    /// Extracts an integer magnitude key from a text run (e.g., `"82.0%"` -> `820`, `"09:07:30"` -> `90730`).
    static func parsedIntegerValue(from text: String) -> Int? {
        var value = 0
        var found = false
        for ch in text where ch.isASCII {
            if let d = ch.wholeNumberValue {
                if value > 100_000_000 { break }
                value = value * 10 + d
                found = true
            }
        }
        return found ? value : nil
    }
}
