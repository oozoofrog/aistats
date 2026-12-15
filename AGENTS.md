# Cydeck — Agent Working Guide

Cydeck (`Cydeck.app`, `CydeckMenu`, `cydeck`, `CydeckCore`) is a pure-Swift macOS hardware monitor, X-Ray Metal HUD, and `<4 KiB` local MCP server for AI coding agents.

## Graphics & UI Context (Read Before UI/Graphics Work)

- **Architecture & component map**: `docs/design/GRAPHICS_CONTEXT.md`
- **Machine-readable design tokens**: `docs/design/tokens.json` (canonical source: `Sources/CydeckMenu/Theme.swift`)
- **Authoritative rendering ADR**: `docs/adr/0014-swiftal-pure-metal-and-gpu-motion.md` (supersedes ADR 0002 and ADR 0003)
- **Visual mockups & icon reference**: `docs/design/mockups/cydeck-seamless-flow.html` (selected Concept B full-flow interactive prototype), `docs/design/mockups/cydeck-seamless-flow.png`, `docs/design/mockups/implants-concepts.html`, `Resources/AppIcon.png`, `scripts/make-icon.swift`

## Non-Negotiable UI/Graphics Invariants

1. **Pure Swiftal 0.6.0 Metal**: All Main Panel and Overlay HUD UI renders inside `SwiftalHostView` with `SwiftalMetalContext.shared()`. Do not reintroduce SwiftUI panels or offscreen widget image caches.
2. **Zero-layout GPU motion**: Fan rotors, CRT effects, procedural loops, scrolling, and sparkline streams run on the GPU with `0` animation-induced layout passes and `0` main-thread animation timers.
3. **No animation shedding at 100% CPU**: `HighLoadPolicy` throttles only process-table scans; never disable or degrade animations for CPU load. Respect visibility/occlusion, sleep, and `Reduce Motion`.
4. **0-byte hidden-host GPU retention**: Closing or hiding any host must detach its `SwiftalHostView` and release recreatable Metal resources to `0 bytes`.
5. **Single shared-component implementation**: Keep HUD, Main Panel, and hover morph visuals unified in `Sources/CydeckMenu/SwiftalSharedComponents.swift`, `OverlayHost.swift`, and `SwiftalMorphOverlay.swift`.
6. **EN/KO parity**: Keep `Sources/CydeckMenu/Resources/en.lproj/Localizable.strings` and `ko.lproj/Localizable.strings` key-identical and non-clipping at both `320pt` and `380pt`.

## Build & Verification

- Use `eyebuild` and `/Volumes/InternalFast/build/cydeck/...` for builds and tests.
- Run graphics/UI regression suite:
  `eyebuild lock "unit" -- swift test --build-path /Volumes/InternalFast/build/cydeck/unit --filter 'CydeckMenuTests\.(CRTTransitionTests|CyberStrainTests|HighLoadResponsivenessTests|LocalizationTests|MacAnatomyAndCRTHostTests|MenuBarPresentationTests|OverlayHUDTests|PanelLifecycleTests|PanelTests|ProcessModuleTests)'`
