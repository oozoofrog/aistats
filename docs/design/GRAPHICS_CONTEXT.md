# Cydeck Graphics & Visual Architecture Context

This document preserves Cydeck's graphics architecture, visual language, shared-element morphing, app icon system, and verification gates so any coding agent can extend UI/graphics without regressing performance or visual consistency.

- **Machine-readable tokens**: `docs/design/tokens.json` (mirrored from `Sources/CydeckMenu/Theme.swift`)
- **Authoritative ADR**: `docs/adr/0014-swiftal-pure-metal-and-gpu-motion.md` (supersedes ADR 0002 & ADR 0003)

---

## 1. Non-Negotiable Graphics Invariants

1. **Pure Swiftal 0.6.0 Metal UI**: Both the Main Panel (menu bar dropdown & standalone window) and the X-Ray Overlay HUD render inside `SwiftalHostView` backed by the single shared `SwiftalMetalContext.shared()`. Do not reintroduce SwiftUI panels, `NSHostingController` panel shells, or per-widget offscreen image caches (`PanelHost.swift:334-345`, `OverlayHost.swift:582`).
2. **Zero-Layout GPU Motion**: Continuous motion (fan rotors, CRT scanlines/glitches/transitions, grid/shimmer/hazard/spark procedural effects, vertical scroll, sparkline GPU streams) MUST execute on the GPU via `Swiftal` primitives without triggering layout passes or main-run-loop animation timers.
3. **Never Shed Animations at 100% CPU**: `HighLoadPolicy` throttles heavy process-table scans (2s/4s/6s backoff) and acquires a latency-critical `ActivityLease` (`HighLoadPolicy.swift:53-65`), but MUST NOT pause or drop UI animations under CPU saturation. Motion pauses only for visibility/occlusion, sleep, or `Reduce Motion`.
4. **Zero Retained GPU Resources When Hidden**: Closing or hiding a panel/HUD host MUST detach its `SwiftalHostView`, release recreatable Metal resources back to `0 bytes`, and discard snapshots. Guarded by the 100-cycle regression test (`PanelLifecycleTests.swift`).
5. **Bezelless Surfaces**: Both the standalone Main Panel (`MainPanelWindow`) and the menu-bar dropdown (`popoverWindow`) are borderless, transparent, rounded (`cornerRadius = 12`), and shadow-cast (`PanelHost.swift:8,335-351`).

---

## 2. File & Component Map

| Layer | File | Responsibility |
|---|---|---|
| **Design tokens & fonts** | `Sources/CydeckMenu/Theme.swift` | `Theme.Ink` (11 sRGB hex colors), `Theme.TypeRole`, `Theme.Size`, `Theme.Effect`, `Theme.Motion`, `PanelFonts` (`Orbitron`, `JetBrainsMono` from `Cydeck_CydeckMenu.bundle/Fonts`). |
| **Shared visual primitives** | `Sources/CydeckMenu/SwiftalSharedComponents.swift` | Single source of truth for components shared across Overlay HUD, Main Panel, and the Morph layer (`SwiftalStrainGauge`, `SwiftalMetricCell`, `SwiftalMacSchematic`, `lerp` helpers). Any visual change to anatomy/cells/gauge MUST live here so HUD↔Panel morph endpoints match pixel-for-pixel. |
| **Main Panel root & state** | `Sources/CydeckMenu/SwiftalMainPanelView.swift` | `SwiftalPanelState` (custom `==` skips history-only revisions so sparklines stream directly to GPU), `SwiftalPanelActions`, root layout composition. |
| **Mac Anatomy section** | `Sources/CydeckMenu/SwiftalMacAnatomySection.swift` | 3-column Mac cutaway (`CPU/GPU/NET \| Chassis \| MEM/DISK/PWR`), GPU fan rotors, interactive metric selection, and inspector panel. |
| **Process module** | `Sources/CydeckMenu/SwiftalProcessModuleView.swift` | Kiroshi 3-tab module (`SCAN`, `TRACE`, `ORPHAN`), expandable process tree with GPU scroll, and persistent orphan danger card. |
| **Panel sections & footer** | `Sources/CydeckMenu/SwiftalPanelSections.swift` | Registrations, active agents, recent calls, settings drawer, and footer (`Cydeck v…`, `★ Star` / `★ Starred` button `panel.githubStar`, `Quit ⌘Q`). |
| **Panel host lifecycle** | `Sources/CydeckMenu/PanelHost.swift` | `MainPanelWindow`, `PanelHost` (single `SwiftalHostView` containing `ZStack` of `SwiftalMainPanelView` + `SwiftalMorphView`), `extractMorphTargets()`, `setHideSharedElements(_:)`, hidden-host GPU purge. |
| **Overlay HUD host** | `Sources/CydeckMenu/OverlayHost.swift` | Floating click-through X-Ray / Minimal HUD, Liquid Glass / vibrancy backdrop, 0.5s in-place hover bloom (`bloomDuration = 0.5`, compensated for `CAMetalLayer.anchorPoint`), GPU rotor bank. |
| **Shared-element morph** | `Sources/CydeckMenu/SwiftalMorphOverlay.swift` | `MorphTargets`, `HUDElementGeometry`, `SwiftalMorphState`, `SwiftalMorphView`, `SwiftalMorphController`. Drives masked single-surface morph (`0.36s` expand / `0.28s` collapse in `main.swift:210-211,302-303`) with `setHideSharedElements(true)` preventing double-draw ghosting. |
| **Menu bar pixel HUD** | `Sources/CydeckMenu/PixelMenuBarRenderer.swift`, `StatusItem.swift` | 1px integer-grid bitmap glyphs, monochrome template in normal state, selective color break on agent pulse or fault badges. |
| **CRT & procedural SFX** | `Sources/CydeckMenu/CRTTransition.swift`, `CyberSound.swift` | GPU CRT beam/glitch controller and off-MainActor procedural WAV cues (`crtOn`, `crtOff`, `select`, `toggle`, `success`, `warning`). |
| **App icon generator** | `scripts/make-icon.swift` | CoreGraphics generator for the Cyberdeck armored-chassis icon (`Resources/AppIcon.icns`, `Resources/AppIcon.png`). Regenerate via `swift scripts/make-icon.swift <tmp> && iconutil -c icns <tmp>/AppIcon.iconset -o Resources/AppIcon.icns`. |

---

## 3. Visual Language & Styling Rules

- **Ground & Elevation**: `#090A15` deep midnight ground, `#111631` chamfered card surface, `#353761` neutral hairline stroke (`1pt`, `2pt` under Increase Contrast).
- **Semantic Color Assignment**:
  - `#FCEE09` (`yellow`): Brand header bar, primary CTA / selected tab, CPU accent, tactical Cyberdeck trim.
  - `#35F6FF` (`cyan`): Primary technical accent, X-Ray turbine rotor, memory/power telemetry, active CRT glow & corner brackets.
  - `#FF63BF` (`magenta`): Section eyebrows (`// SYSTEM`, `// PROCESSES`), GPU accent, high-load / overload peak.
  - `#39FFAA` (`green`): Healthy / connected / starred confirmation, network uplink, live sparkline baseline.
  - `#FFB000` (`amber`) & `#FF858A` (`danger`): Warning states, destructive actions (`Quit`, orphan SIGTERM).
- **Geometry**: Chamfered cards (`12pt` main, `7pt` compact, `16pt` dialog) with crisp `9pt × 2pt` corner HUD brackets and orthogonal 90°/45° PCB circuit traces linking the central Mac cutaway to peripheral slots.
- **Localization Fit**: Every UI control MUST fit cleanly in both **English** and **Korean** at **`320pt`** and **`380pt`** panel widths (enforced by `LocalizationTests.expandedControlsFitInPanel` and `englishPanelAndHUD`).

---

## 4. Selected Seamless Flow & External Device Implants (Concept B)

Cydeck already probes connected external hardware without root or TCC prompts in `Sources/CydeckCore/HardwareSensors.swift:87-108` (`ExternalPortProbe`: `IOThunderboltSwitch`, `IOUSBHostDevice`, external `mountedVolumeURLs`).

**Selected direction — Concept B (`Ripperdoc Chassis Bay`) with 100% shared-element continuity across all 4 responsive layout states (`S0 Minimal Strip → S1 X-Ray HUD → S2 Full Panel Internal → S3 Full Panel Implants B`):**
- **Interactive full-flow prototype** (continuous `0.00–3.00` morph scrubber, `320pt–440pt` responsive width slider, `0.5s` hover bloom, `100% CPU` overdrive & `Reduce Motion` toggles): `docs/design/mockups/cydeck-seamless-flow.html`
- **4-stage static contact sheet (1520×920 PNG)**: `docs/design/mockups/cydeck-seamless-flow.png`
- **Core continuity contract**:
  - Every primary element (`#chassis + #rotor`, `#strain`, `#slot[0..5]`, `#pcb-traces`, `#inspector`) keeps a single persistent identity across all 4 layouts (zero unmount/remount pops).
  - Switching `INTERNAL ↔ IMPLANTS (6)` adds `0pt` vertical height: the same 6 slot containers crossfade from `CPU/GPU/NET | MEM/SSD/PWR` to `TB5 DOCK/OPTICS/AUDIO | STORAGE/LINK/UPLINK` while PCB traces reroute from internal dies to the Mac's bottom I/O port LEDs and the shared inspector transitions from GPU sparkline to implant bus telemetry.
- **Earlier 3-concept comparison**: `docs/design/mockups/implants-concepts.html`, `docs/design/mockups/implants-concepts.png`.
- **Visual reference assets**: `Resources/AppIcon.png`, `docs/assets/cydeck-panel-en.png`, `docs/assets/cydeck-overlay-en.png`.

---

## 5. Verification Gates for Graphics Changes

Always run builds and tests with `eyebuild` into `/Volumes/InternalFast/build/cydeck/...`:

```sh
# 1. Core graphics, layout, localization (320pt & 380pt EN/KO), morph, and 100-cycle 0-byte GPU retention
eyebuild lock "unit" -- swift test --build-path /Volumes/InternalFast/build/cydeck/unit \
  --filter 'CydeckMenuTests\.(CRTTransitionTests|CyberStrainTests|HighLoadResponsivenessTests|LocalizationTests|MacAnatomyAndCRTHostTests|MenuBarPresentationTests|OverlayHUDTests|PanelLifecycleTests|PanelTests|ProcessModuleTests)'

# 2. Regenerate & verify Cyberdeck app icon (when editing scripts/make-icon.swift)
swift scripts/make-icon.swift /Volumes/InternalFast/tmp/cydeck-icon \
  && iconutil -c icns /Volumes/InternalFast/tmp/cydeck-icon/AppIcon.iconset -o Resources/AppIcon.icns \
  && cp /Volumes/InternalFast/tmp/cydeck-icon/AppIcon.png Resources/AppIcon.png
```

When modifying visual layouts or icons, inspect rendered PNG snapshots (from `SwiftalSnapshot` or `AppIcon.png`) directly before finalizing.
