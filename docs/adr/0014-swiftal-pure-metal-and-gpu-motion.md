# ADR 0014 · Pure Swiftal Metal Rendering, GPU Motion, and Shared-Element Morph

Status: Accepted
Supersedes: [ADR 0002](0002-rendering-technology.md), [ADR 0003](0003-animation-clock-and-pausing.md)

## Context

Under ADR 0002 and ADR 0003, Cydeck (formerly AIStats) hosted the Main Panel in SwiftUI (`NSHostingController`) with embedded offscreen widget caches, ran main-run-loop timers for continuous HUD motion, and shed ambient animations under high CPU saturation. Profiling showed that 60 Hz scene reconstruction and repeated CoreText glyph shaping dominated active CPU usage (~18–20% in X-Ray HUD), and offscreen widget rasterization broke continuous motion when CRT effects were enabled. Furthermore, shedding animations at 95–100% CPU directly conflicted with the requirement that all UI motion remain smooth even under full CPU saturation while minimizing steady-state CPU and memory footprint.

## Decision

1. **Pure Swiftal 0.6.0 Metal Rendering**:
   - Both the Main Panel (menu-bar dropdown and standalone window) and the Overlay HUD render directly inside `SwiftalHostView` using the single shared `SwiftalMetalContext.shared()` with precompiled `.metallib` shaders (`Sources/CydeckMenu/PanelHost.swift:334-345`, `Sources/CydeckMenu/OverlayHost.swift:582`).
   - SwiftUI panel shells and per-widget offscreen image caches (`SurfaceCache`) are removed.
2. **Off-MainActor GPU Frame Scheduling & Zero-Layout Motion**:
   - Continuous motion (fan rotors via `GPURotor`, CRT beams/glitches/scanlines, procedural grid/shimmer/hazard/spark effects, vertical scrolling, and sparkline `GPUDataStream` updates) executes on the GPU driven by Swiftal's dedicated `.userInteractive` `MetalFrameDriver`.
   - Animation frames incur **0 layout passes** and **0 main-thread animation timers**.
3. **No CPU-Saturation Animation Shedding**:
   - `HighLoadPolicy` throttles only heavy process-table scans (2s / 4s / 6s adaptive backoff) and holds a latency-critical `ActivityLease` while a host is exposed (`Sources/CydeckMenu/HighLoadPolicy.swift:53-65`).
   - Continuous animations pause only for visibility/occlusion, display sleep, inactive session, or `Reduce Motion`.
4. **Bezelless Windows & Unified Shared-Element Morph**:
   - Both the standalone panel and menu-bar dropdown use borderless, transparent, rounded (`cornerRadius = 12`) windows (`MainPanelWindow`, `PanelHost.swift:8,335-351`).
   - The Overlay HUD and Main Panel share identical drawing components (`Sources/CydeckMenu/SwiftalSharedComponents.swift`). Hovering the HUD triggers an in-place `0.5s` bloom (`OverlayHost.swift:60`) followed by a single-`SwiftalHostView` masked shared-element morph (`0.36s` expand / `0.28s` collapse, `SwiftalMorphOverlay.swift`, `main.swift:210-211,302-303`) with `setHideSharedElements(true)` preventing ghosting.
5. **Zero Retained GPU Memory When Hidden**:
   - Closing or hiding any panel or HUD host detaches its `SwiftalHostView`, asynchronously releases all recreatable Metal buffers/textures/atlases back to `0 bytes`, and discards snapshots (`PanelLifecycleTests.hundredCyclesReturnSharedResourcesToBaseline`).

## Consequences

- Isolated steady-state measurements on Apple Silicon: menu-bar-only ~0.73% avg CPU / ~46 MB footprint; X-Ray 30 FPS HUD ON ~5.05% avg CPU / ~160 MB footprint; 100 open/close panel cycles return tracked recreatable GPU bytes to `0`.
- All future UI additions (including external-device implant views in `docs/design/mockups/implants-concepts.html`) MUST be implemented natively in Swiftal using `SwiftalSharedComponents` and `docs/design/tokens.json`, keeping layout-free GPU animation and 0-byte hidden-host cleanup intact.
