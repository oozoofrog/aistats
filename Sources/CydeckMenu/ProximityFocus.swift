import AppKit
import CoreGraphics
import CydeckCore
import Foundation
import Swiftal
import simd

/// GPU-only optical proximity focus & Kiroshi targeting engine (0 layout passes, 0 main-thread timers).
///
/// Wraps interactive cards, rows, buttons, and compact HUD metric cells in named `Surface3D` planes (`focus.*`)
/// paired with culled-at-rest Kiroshi corner-bracket overlays (`reticle.*`) and `Z0` schematic preview layers
/// (`preview.metric.*` / `preview.implant.*`). Pointer motion updates only `Transform3D` values on the GPU:
/// - **Z-lift + subtle scale**: hovered target rises `+8 pt` toward the camera at `1.036×` apparent scale.
/// - **Proximity field**: neighbors within `120 pt` (`76 pt` on compact HUD) lift and brighten smoothly by distance.
/// - **Ambient spotlight dimming**: distant components ease down to `0.85` brightness (`-15%`) so digits stay crisp.
/// - **Kiroshi targeting**: directly hovered target activates crisp corner L-brackets (`opacity 0 → 1`) and, on
///   `Z0 SYS`, previews its matching silicon die & leader trace without changing the Inspector selection.
enum ProximityFocus {
    static let hudViewportID = "hud.spatial"
    static let focusPrefix = "focus."
    static let reticlePrefix = "reticle."
    static let previewMetricPrefix = "preview.metric."
    static let previewImplantPrefix = "preview.implant."

    // Restrained instrument tuning (legibility first, zero neighbor overlap).
    static let panelMaxScale: Float = 1.036
    static let panelMaxLiftZ: Float = 8.0
    static let panelRadius: Float = 120.0

    static let hudMaxScale: Float = 1.04
    static let hudMaxLiftZ: Float = 6.0
    static let hudRadius: Float = 76.0
    static let hudCameraDistance: Float = 520.0

    /// `-15%` ambient spotlight dimming for distant components while the pointer is inside the surface.
    static let ambientDim: Float = 0.85
    static let exitDuration: Double = 0.18

    static func focusLayerID(_ key: String) -> String { focusPrefix + key }
    static func reticleLayerID(_ key: String) -> String { reticlePrefix + key }
    static func previewMetricLayerID(_ id: MetricID) -> String { previewMetricPrefix + id.rawValue }
    static func previewImplantLayerID(_ id: ImplantSlotID) -> String { previewImplantPrefix + id.rawValue }

    /// Camera for the compact HUD's `Viewport3D`: fixed 520 pt eye distance keeps `+6 pt` Z-lift optically
    /// consistent with the Main Panel without wide-angle distortion on a short `88 pt` strip.
    static func hudCamera(_ size: Size2D) -> Camera3D {
        PanelSpatial.nestedCamera(size, distance: hudCameraDistance)
    }

    /// Euclidean distance from `point` to the nearest point inside `rect` (`0` when inside).
    static func rectDistance(from point: Point2D, to rect: Rect2D) -> Float {
        let dx = max(rect.x - point.x, max(0, point.x - rect.maxX))
        let dy = max(rect.y - point.y, max(0, point.y - rect.maxY))
        return hypot(dx, dy)
    }

    /// Smooth radial proximity weight in `[0, 1]` (`1` inside the rect, cubic smoothstep decay to `0` at `radius`).
    static func weight(distance: Float, radius: Float) -> Float {
        guard radius > 0 else { return distance <= 0 ? 1 : 0 }
        if distance <= 0 { return 1 }
        return 1 - SwiftalSharedComponents.smoothstep(0, radius, distance)
    }

    /// Perspective-compensated `Transform3D` for a focusable component at proximity `weight`.
    /// At rest (`!active`) or under `Reduce Motion`, returns `.identity` (zero motion).
    static func transform(weight: Float, active: Bool, options: DisplayOptions, eyeDistance: Float,
                          maxScale: Float, maxLiftZ: Float) -> Transform3D {
        guard active, !options.reduceMotion else { return .identity }
        let w = SwiftalSharedComponents.clamp01(weight)
        let z = maxLiftZ * w
        let d = max(1, eyeDistance)
        let perspectiveGain = d / max(1, d - z)
        let desiredScale = 1 + (maxScale - 1) * w
        let compensatedScale = desiredScale / perspectiveGain
        let floor: Float = options.increaseContrast ? 1.0 : ambientDim
        let brightness = floor + (1 - floor) * w
        return Transform3D(translation: SIMD3(0, 0, z),
                           scale: SIMD3(compensatedScale, compensatedScale, 1),
                           anchor: SIMD3(0.5, 0.5, 0),
                           opacity: 1,
                           depthBrightness: brightness)
    }

    /// Draws the crisp Kiroshi corner L-brackets + subtle hairline perimeter accent on a hovered target.
    static func drawReticle(_ out: inout PrimitiveEmitter, frame f: Rect2D, ink: ColorRGBA,
                            cut: Float, cornerRadius: Float, options: DisplayOptions) {
        guard f.width >= 10, f.height >= 10 else { return }
        let highContrast = options.increaseContrast
        let glow: Float = (!highContrast && options.gutterEffects) ? 2.5 : 0
        let borderWidth: Float = highContrast ? 2.0 : 1.0
        let borderColor = ink.opacity(highContrast ? 1.0 : 0.55)
        if cut > 0 {
            out.chamferRect(f, cut: cut, fill: .clear, border: borderColor, borderWidth: borderWidth, glow: glow)
        } else {
            out.roundedRect(f, fill: .clear, cornerRadius: cornerRadius, border: borderColor,
                            borderWidth: borderWidth, glow: glow)
        }

        // Four crisp Kiroshi corner L-brackets inset slightly inside the perimeter (never over digits).
        let arm = min(7.0, min(f.width, f.height) * 0.26)
        guard arm >= 3 else { return }
        let inset: Float = 0.75
        let x0 = f.x + inset, x1 = f.maxX - inset
        let y0 = f.y + inset, y1 = f.maxY - inset
        let stroke: Float = highContrast ? 2.0 : 1.6
        let bracketColor = ink.opacity(highContrast ? 1.0 : 0.95)
        let bracketGlow: Float = (!highContrast && options.gutterEffects) ? 3.0 : 0

        // Top-left (skip bevel corner slightly when chamfered)
        out.line(from: Point2D(x: x0, y: y0 + arm), to: Point2D(x: x0, y: y0), color: bracketColor, width: stroke, glow: bracketGlow)
        out.line(from: Point2D(x: x0, y: y0), to: Point2D(x: x0 + arm, y: y0), color: bracketColor, width: stroke, glow: bracketGlow)
        // Top-right (respect chamfer cut if present)
        let c = min(cut, arm * 0.6)
        if c > 0.5 {
            out.line(from: Point2D(x: x1 - arm, y: y0), to: Point2D(x: x1 - c, y: y0), color: bracketColor, width: stroke, glow: bracketGlow)
            out.line(from: Point2D(x: x1 - c, y: y0), to: Point2D(x: x1, y: y0 + c), color: bracketColor, width: stroke, glow: bracketGlow)
            out.line(from: Point2D(x: x1, y: y0 + c), to: Point2D(x: x1, y: y0 + arm), color: bracketColor, width: stroke, glow: bracketGlow)
        } else {
            out.line(from: Point2D(x: x1 - arm, y: y0), to: Point2D(x: x1, y: y0), color: bracketColor, width: stroke, glow: bracketGlow)
            out.line(from: Point2D(x: x1, y: y0), to: Point2D(x: x1, y: y0 + arm), color: bracketColor, width: stroke, glow: bracketGlow)
        }
        // Bottom-right
        out.line(from: Point2D(x: x1, y: y1 - arm), to: Point2D(x: x1, y: y1), color: bracketColor, width: stroke, glow: bracketGlow)
        out.line(from: Point2D(x: x1, y: y1), to: Point2D(x: x1 - arm, y: y1), color: bracketColor, width: stroke, glow: bracketGlow)
        // Bottom-left
        if c > 0.5 {
            out.line(from: Point2D(x: x0 + arm, y: y1), to: Point2D(x: x0 + c, y: y1), color: bracketColor, width: stroke, glow: bracketGlow)
            out.line(from: Point2D(x: x0 + c, y: y1), to: Point2D(x: x0, y: y1 - c), color: bracketColor, width: stroke, glow: bracketGlow)
            out.line(from: Point2D(x: x0, y: y1 - c), to: Point2D(x: x0, y: y1 - arm), color: bracketColor, width: stroke, glow: bracketGlow)
        } else {
            out.line(from: Point2D(x: x0 + arm, y: y1), to: Point2D(x: x0, y: y1), color: bracketColor, width: stroke, glow: bracketGlow)
            out.line(from: Point2D(x: x0, y: y1), to: Point2D(x: x0, y: y1 - arm), color: bracketColor, width: stroke, glow: bracketGlow)
        }
    }
}

/// Stateful per-host driver that updates `focus.*`, `reticle.*`, and `preview.*` GPU layers on pointer motion
/// without triggering any Swiftal layout pass.
@MainActor
final class ProximityFocusController {
    private var appliedFocus: [String: Transform3D] = [:]
    private var appliedReticle: [String: Float] = [:]
    private var appliedPreview: [String: Float] = [:]
    private(set) var hoveredFocusKey: String?
    private(set) var lastPointer: Point2D?

    /// Updates all proximity-focus GPU layers for `pointer` (in top-down host coordinates), or glides them back
    /// to rest when `pointer == nil`. Zero layout passes.
    func update(pointer: Point2D?, on host: SwiftalHostView, options: DisplayOptions,
                panelHeight: Float, compactHUD: Bool = false, animatedExit: Bool = true) {
        let wasTracking = lastPointer != nil
        lastPointer = pointer
        guard let scene = host.engine.latestScene else {
            if pointer == nil { resetState() }
            return
        }

        // Scroll offsets by group id so scrolled layers use their live viewport rect.
        var scrollByGroup: [UInt16: Point2D] = [:]
        var scrollParent: [UInt16: UInt16] = [:]
        for region in scene.scrollRegions {
            scrollByGroup[region.groupId] = host.engine.scrollOffset(forRegion: region.id)
            scrollParent[region.groupId] = region.parentGroup
        }
        var layerParent: [UInt16: UInt16] = [:]
        for layer in scene.spatialLayers {
            layerParent[layer.groupId] = layer.parentGroup
        }
        func liveFrame(of layer: SpatialLayerInfo) -> Rect2D {
            var dx: Float = 0, dy: Float = 0
            var group = layer.parentGroup
            var guardSteps = 0
            while group != 0 && guardSteps < 16 {
                guardSteps += 1
                if let offset = scrollByGroup[group] {
                    dx -= offset.x
                    dy -= offset.y
                    group = scrollParent[group] ?? 0
                } else if let parent = layerParent[group] {
                    group = parent
                } else {
                    break
                }
            }
            return Rect2D(x: layer.frame.x + dx, y: layer.frame.y + dy,
                          width: layer.frame.width, height: layer.frame.height)
        }

        if let board = scene.spatialLayers.first(where: {
            $0.viewportID == HistoryBoard.viewportID && $0.id == PanelSpatial.coreLayer
        }), let current = host.spatialTransform(forLayer: board.id) {
            let rest = board.declared
            let id = board.id
            if options.reduceMotion || (pointer == nil && !animatedExit) {
                if current != rest || wasTracking { host.setSpatialTransform(rest, forLayer: id) }
            } else if let pointer {
                // Measure from the fixed frame so the moving board never chases its own origin.
                let target = HistoryBoard.pulledPose(from: rest, toward: pointer, in: liveFrame(of: board))
                host.playSpatialTransition(SpatialTransition(id: id, from: current, to: target,
                    timeline: GPUTimeline(duration: 0.12, curve: .easeOut)))
            } else if wasTracking {
                // Swiftal cancels the completion if a new pointer event retargets this layer.
                var rebound = rest
                rebound.translation -= (current.translation - rest.translation) * 0.16
                rebound.rotationEuler -= (current.rotationEuler - rest.rotationEuler) * 0.08
                host.playSpatialTransition(SpatialTransition(id: id, from: current, to: rebound,
                    timeline: GPUTimeline(duration: Float(ProximityFocus.exitDuration), curve: .easeInOut))) { [weak host, rebound] in
                    host?.playSpatialTransition(SpatialTransition(id: id, from: rebound, to: rest,
                        timeline: GPUTimeline(duration: 0.14, curve: .easeInOut)))
                }
            }
        }

        let focusLayers = scene.spatialLayers.filter { $0.id.hasPrefix(ProximityFocus.focusPrefix) }
        let reticleLayers = scene.spatialLayers.filter { $0.id.hasPrefix(ProximityFocus.reticlePrefix) }
        let previewLayers = scene.spatialLayers.filter {
            $0.id.hasPrefix(ProximityFocus.previewMetricPrefix) || $0.id.hasPrefix(ProximityFocus.previewImplantPrefix)
        }

        guard let pointer else {
            hoveredFocusKey = nil
            let animate = animatedExit && !options.reduceMotion
            let timeline = GPUTimeline(duration: Float(ProximityFocus.exitDuration), curve: .easeOut)
            for layer in focusLayers {
                let current = host.spatialTransform(forLayer: layer.id) ?? appliedFocus[layer.id] ?? .identity
                guard current != .identity else { continue }
                if animate {
                    host.playSpatialTransition(SpatialTransition(id: layer.id, from: current, to: .identity, timeline: timeline))
                } else {
                    host.setSpatialTransform(.identity, forLayer: layer.id)
                }
            }
            for layer in reticleLayers {
                let prev = appliedReticle[layer.id] ?? 0
                guard prev > 0 else { continue }
                let target = Transform3D(opacity: 0, interactive: false)
                if animate {
                    let from = Transform3D(opacity: prev, interactive: false)
                    host.playSpatialTransition(SpatialTransition(id: layer.id, from: from, to: target, timeline: timeline))
                } else {
                    host.setSpatialTransform(target, forLayer: layer.id)
                }
            }
            for layer in previewLayers {
                let prev = appliedPreview[layer.id] ?? 0
                guard prev > 0 else { continue }
                let target = Transform3D(opacity: 0, interactive: false)
                if animate {
                    let from = Transform3D(opacity: prev, interactive: false)
                    host.playSpatialTransition(SpatialTransition(id: layer.id, from: from, to: target, timeline: timeline))
                } else {
                    host.setSpatialTransform(target, forLayer: layer.id)
                }
            }
            resetState()
            return
        }

        let radius = compactHUD ? ProximityFocus.hudRadius : ProximityFocus.panelRadius
        let maxScale = compactHUD ? ProximityFocus.hudMaxScale : ProximityFocus.panelMaxScale
        let maxLiftZ = compactHUD ? ProximityFocus.hudMaxLiftZ : ProximityFocus.panelMaxLiftZ
        let eyeDistance = compactHUD ? ProximityFocus.hudCameraDistance : PanelSpatial.distance(panelHeight: panelHeight)

        // Pick the smallest focus layer containing the pointer as the primary Kiroshi target.
        var bestKey: String?
        var bestArea = Float.greatestFiniteMagnitude
        var rects: [(layer: SpatialLayerInfo, key: String, frame: Rect2D)] = []
        rects.reserveCapacity(focusLayers.count)
        for layer in focusLayers {
            let key = String(layer.id.dropFirst(ProximityFocus.focusPrefix.count))
            let frame = liveFrame(of: layer)
            rects.append((layer, key, frame))
            if ProximityFocus.rectDistance(from: pointer, to: frame) <= 0 {
                let area = frame.width * frame.height
                if area < bestArea {
                    bestArea = area
                    bestKey = key
                }
            }
        }
        hoveredFocusKey = bestKey

        var nextFocus: [String: Transform3D] = [:]
        nextFocus.reserveCapacity(rects.count)
        for item in rects {
            let dist = ProximityFocus.rectDistance(from: pointer, to: item.frame)
            var w = ProximityFocus.weight(distance: dist, radius: radius)
            // If the pointer is on a smaller child inside a larger focus container (e.g. a chip inside the inspector),
            // let the child take full focus while the container holds a subtle supporting lift.
            if dist <= 0, let bestKey, item.key != bestKey {
                w = 0.35
            }
            let transform = ProximityFocus.transform(weight: w, active: true, options: options,
                                                     eyeDistance: eyeDistance, maxScale: maxScale, maxLiftZ: maxLiftZ)
            nextFocus[item.layer.id] = transform
            if appliedFocus[item.layer.id] != transform {
                host.setSpatialTransform(transform, forLayer: item.layer.id)
            }
        }
        appliedFocus = nextFocus

        var nextReticle: [String: Float] = [:]
        nextReticle.reserveCapacity(reticleLayers.count)
        for layer in reticleLayers {
            let key = String(layer.id.dropFirst(ProximityFocus.reticlePrefix.count))
            let opacity: Float = (bestKey == key) ? 1.0 : 0.0
            nextReticle[layer.id] = opacity
            if appliedReticle[layer.id] != opacity {
                host.setSpatialTransform(Transform3D(opacity: opacity, interactive: false), forLayer: layer.id)
            }
        }
        appliedReticle = nextReticle

        // Z0 schematic die / implant preview layers light up when hovering a matching metric/implant card.
        var nextPreview: [String: Float] = [:]
        nextPreview.reserveCapacity(previewLayers.count)
        for layer in previewLayers {
            let opacity: Float
            if layer.id.hasPrefix(ProximityFocus.previewMetricPrefix) {
                let raw = String(layer.id.dropFirst(ProximityFocus.previewMetricPrefix.count))
                opacity = (bestKey == "metric." + raw || bestKey == "hud.cell." + raw) ? 1.0 : 0.0
            } else if layer.id.hasPrefix(ProximityFocus.previewImplantPrefix) {
                let raw = String(layer.id.dropFirst(ProximityFocus.previewImplantPrefix.count))
                opacity = (bestKey == "implant." + raw) ? 1.0 : 0.0
            } else {
                opacity = 0
            }
            nextPreview[layer.id] = opacity
            if appliedPreview[layer.id] != opacity {
                host.setSpatialTransform(Transform3D(opacity: opacity, interactive: false), forLayer: layer.id)
            }
        }
        appliedPreview = nextPreview
    }

    func resetState() {
        appliedFocus.removeAll(keepingCapacity: true)
        appliedReticle.removeAll(keepingCapacity: true)
        appliedPreview.removeAll(keepingCapacity: true)
        hoveredFocusKey = nil
    }
}

extension SwiftalView {
    /// Wraps an interactive component in a GPU proximity-focus `Surface3D` paired with a culled-at-rest Kiroshi
    /// corner-bracket reticle (`0` layout passes on hover; type-erased to keep generic view stacks shallow).
    func proximityFocus(id: String, ink: ColorRGBA = Ink.cyan.rgba, cut: Float = 5, cornerRadius: Float = 0,
                        options: DisplayOptions, reticle: Bool = true) -> AnySwiftalView {
        if reticle {
            return AnySwiftalView(Surface3D(id: ProximityFocus.focusLayerID(id)) {
                self.overlay {
                    Surface3D(id: ProximityFocus.reticleLayerID(id), transform: Transform3D(opacity: 0, interactive: false)) {
                        Canvas { f, out in
                            ProximityFocus.drawReticle(&out, frame: f, ink: ink, cut: cut,
                                                       cornerRadius: cornerRadius, options: options)
                        }
                    }
                }
            })
        }
        return AnySwiftalView(Surface3D(id: ProximityFocus.focusLayerID(id)) { self })
    }
}
