# Cydeck Graphics & Visual Architecture Context

This document preserves Cydeck's graphics architecture, visual language, shared-element morphing, app icon system, and verification gates so any coding agent can extend UI/graphics without regressing performance or visual consistency.

- **Machine-readable tokens**: `docs/design/tokens.json` (mirrored from `Sources/CydeckMenu/Theme.swift`)
- **Authoritative ADR**: `docs/adr/0014-swiftal-pure-metal-and-gpu-motion.md` (supersedes ADR 0002 & ADR 0003)
- **Deus Ex Visual Language Specs**:
  - Main ↔ HUD Transformer v2 (`S2` approved): `docs/design/DEUS_EX_TRANSFORMER_VISUAL_LANGUAGE.md`
  - Numeric Change Physics v1 (approved): `docs/design/DEUS_EX_NUMERIC_VISUAL_LANGUAGE.md`
  - Update Service Bay Transition v1 (design locked): `docs/design/DEUS_EX_UPDATE_VISUAL_LANGUAGE.md`

---

## 1. Non-Negotiable Graphics Invariants

1. **Pure Swiftal 0.22.0 Metal UI**: Both the Main Panel (menu bar dropdown & standalone window) and the X-Ray Overlay HUD render inside `SwiftalHostView` backed by the single shared `SwiftalMetalContext.shared()`. Do not reintroduce SwiftUI panels, `NSHostingController` panel shells, or per-widget offscreen image caches (`PanelHost.swift:334-345`, `OverlayHost.swift:582`).
2. **Zero-Layout GPU Motion**: Continuous motion (fan rotors, CRT scanlines/glitches/transitions, grid/shimmer/hazard/spark procedural effects, vertical scroll, sparkline GPU streams) MUST execute on the GPU via `Swiftal` primitives without triggering layout passes or main-run-loop animation timers.
3. **Never Shed Animations at 100% CPU**: `HighLoadPolicy` throttles heavy process-table scans (2s/4s/6s backoff) and acquires a latency-critical `ActivityLease` (`HighLoadPolicy.swift:53-65`), but MUST NOT pause or drop UI animations under CPU saturation. Motion pauses only for visibility/occlusion, sleep, or `Reduce Motion`.
4. **Zero Retained GPU Resources When Hidden**: Closing or hiding a panel/HUD host MUST detach its `SwiftalHostView`, release recreatable Metal resources back to `0 bytes`, and discard snapshots. Guarded by the 100-cycle regression test (`PanelLifecycleTests.swift`).
5. **Panel and HUD backgrounds**. Swiftal draws the bezel inside the Metal scene so the CRT shader can transform it together with the controls. See the [archived window glass comparison](experiments/crt-window-glass/README.md).
6. **Alt belongs to the default Cyberpunk theme** (`.cydeck`). Gate the update projection, sound and assembly delay with `PanelAppearance.usesAltUpdates`. Both themes use `UpdateNotice.ownsInput` to reserve the deck for the update. In Cyberpunk, render one update layer above every surface, including HUD transitions. Keep progress, retry and installation inside the existing deck window. Start gathering screen fragments at the first eligible newer-version hint, or when a lookup without a hint returns a new release. Preserve that time across transfers and retries. Limit formation to the latest confirmed transfer milestone. At 50% begin rotation and reveal the fingertips. Hold the extended hands through verification. Finish lighting the prism before enabling input. Clear the effect and input capture if the release disappears or preparation fails. Each incoming fragment settles into a tile of the depth-resolved glyph mesh. Keep shadows transparent. For the full ready pose, use a thin crimson surface between glyphs on exposed planes only. See [pose and light checks](../../Tests/CydeckMenuTests/OfferingReachTests.swift). Center the assembly in the viewport, with only the two hands and cube in narrow HUDs. The cube becomes interactive at the end of assembly. Use the same clock for its pulse and the blue reflection on orbiting particles and the cube-facing surfaces of both hands. Hovering over the verified cube shows a pointing hand and transforms only its artwork and glow on the GPU. Keep the hit target fixed. Use `holdsScreen` for Cyberpunk visual effects. Only a fresh activation of the verified cube can install. Check `UpdateNotice.canInstall` and the verification deadline when accepting input. Block underlying controls, scrolling, hover expansion, dragging and dismissal until the transition ends or preparation fails. A HUD install must relaunch directly into the HUD. Keep this behavior with Reduce Motion, Reduce Transparency and Increase Contrast.

   **Deus Ex hardware exchange.** Both surfaces reuse `HistoryParts` from the live board. Each package, pin, fan and CPU cluster has its own stable ID. Attach the reading and rotor to the part’s local frame. `HistoryPlacement` maps confirmed transfer progress to each mount. `HistoryDrive` submits spatial transitions on scene changes and resumes from the last displayed pose. The wheels turn independently of the engraving. Keep the persisted key `his` and use `PanelAppearance.title` for the display name. Keep both surfaces open to the desktop throughout the fold, without an enclosing bezel. The four gear trains share a 36-tooth driver. The recorder rack, exposed screw shafts and the memory press use the same elapsed drive time, one tooth every 0.34 seconds. The 10-tooth input, 10-tooth idler and 22-tooth wheel operate a Scotch yoke. See HistoryTooth for the sampled 25-degree involute. These are visual kinematics. Fabrication tolerances and loading are outside the model. Numeric readouts use independently hinged leaves, and the arithmetic units keep their decimal drums. Only an actual reading change indexes a digit. Each uses different gears and a different crank throw. Solve the final mesh on the common cross shaft. Keep the axle and wrist of each HistoryLinkage on their own pivots. The seven unequal leaves of HistoryShutter open in sequence around the socket. Each pawl seats after its check finishes. The final pawl waits for the ready state. `HistoryRegister` adds the observed file offset and remaining bytes in base ten. Do not synthesize offsets from rounded percentages. The historical difference uses adjacent whole percentage peaks only. Only the verified core exposes `update.install`. Failures return to inline recovery. During handoff the receiving process restores the board, presents a transparent frame and acknowledges its first visible frame. See [Metal and motion tests](../../Tests/CydeckMenuTests/HistoryExchangeTests.swift).

---

### Restoring motion after process exit

The app opts into `GPUMotionClock.usePersistentTimeline()` before creating any hosts. The launch epoch comes from the system date. A continuous clock advances it across sleep. Swiftal maps display-link timestamps into that timebase and splits absolute times into 256-second epochs and offsets for the GPU.

`MotionJournal` stores visual state under Application Support, separately for each installed app path. Save the input and start time when an action starts. On restore, evaluate active tracks at the current time, settle expired tracks and skip completed CRT, decode, flash and burst effects. Keep pointer input live. The journal coalesces pending writes and retains no textures or window references.

`UpdateStorage` records the release identity, optional signal time, capped motion clock, first verification, install action, arrival geometry and deadlines. Transfer progress comes from the file length. Only a matching staging record and an explicit install action may resume an interrupted exchange. The installer validates the signed candidate and the installed version at exchange time. The receiving app owns the unfolding screen once it schedules the handoff.

### CRT pointer coordinates

Swiftal maps native pointer locations through the CRT shader's sampling equation before hit testing. Cydeck's tracking area and deck window handle raw events separately, so each uses `renderer.scenePoint(fromDisplay:)` at its input boundary. The engine, scrolling and 3D hit testing already use scene coordinates. Never apply the barrel correction again to a stored scene point.

### Update particles and sound

Review the update artwork against a dark background. Composite previews over #020307 and use dark charcoal behind matte model studies. Keep the actual app and alpha-test inputs transparent.

`UpdateProjection.swift` configures the same Swiftal `ParticleAttraction.PrismTransition` for the default theme’s main panel and both HUD sizes. Through tab changes and restart, keep the 39° forward lean and both palms open below the cube. Solve the elbows separately from the turned shoulders. The hairline and jaw define the silhouette. Soft light catches the upper orbital ridges and nose. Leave the eyes and mouth in shadow. Use `UpdateModel.swift` to sample the body, cupped hands and articulated fingers on `Resources/Alt.glb`. Keep the front of the suit plain and matte. Use particle density to pick out the left temple and shoulder. Keep the face and chin crimson without prism reflections. Let the fabric fade into shadow below the hands. Use the same model-space lighting in every inspection view. For the full ready pose, UpdateLightField adds broken cyan rows and asymmetric hair filaments to the glyph mesh. Depth hides the rear rows even between strokes. Measure the exposure height before adding these rows. Keep both hands clear of the field in compact mode. Use `ReliefInk.anchoredGlyphs` for the entire figure, including the hands in the narrow HUD. Only a minority of deposited marks tremble within their own cells. The GLB contains the lifted crown and both long curls. Use its geometry directly for the glyphs and the handoff. Reduce Motion freezes the highlights. Pulse the emitter independently of the mesh. See [Alt model checks](../../Tests/CydeckMenuTests/UpdateModelTests.swift) for the geometry tolerances. Compact hand poses preserve the same cube center. The first contact offsets come from the projected fingertip vertices.

`UpdateMotion` rebases the eight-second assembly clock at each update milestone. The initial indentation stops after 0.5 seconds. While the download is below 50%, the nearest corner of the prism comes into focus first. Its rear edges resolve through the running interface. The prism keeps turning during a stall. Verification unlocks the last 20% of the timeline. Only a completed offer exposes the install action. Reuse the receipt and authorization checks on every restore.

`UpdateOffering` solves both arm poses on the same rig and curls the fingers in the palm frame. `UpdateRelief` projects both poses and sends two displacement tracks to Swiftal 0.22.0. Both wrists advance from 45% to 76.5% of assembly. Fingers open from 54.5% to 80%. The two motions together last 2.8 seconds on the active clock. A download pause extends wall time. The final pose holds through verification and hover.

Use `PrismTransition.depthCrossing` for the outgoing scene. Scale the near and far values by the projected relief size, including the compact HUD scale. The window begins between the 49% and 50% download limits and finishes before the verification hold. Live text remains legible over the recessed wrists while the fingertips cross in front of it. The head and its illuminated strands share a depth delay on the second track. Screen-space glints belong to the settled pose. Leave `contactWake` off. During withdrawal the mesh itself supplies the last visible fingers. `OfferingReachTests` samples the crown and hands on entry, checks the final pose, compares both sides against a cube-only frame and checks for zero alpha at release.

`UpdateEcho.arrival` draws just the glass and the new live raster. The departing process withdraws the relief during the 1.55 seconds following the receiving process’s first presentation. Both processes project the same glass at the handoff focus and use a common clock. Starting at the shared release instant the new renderer straightens the folded raster over 3.2 seconds. The normal interface regains input after that interval. Reduced motion, reduced transparency and increased contrast retain the existing inline or stationary paths.

`SoftwareUpdate` owns a single `UpdateSoundPlayer` across surfaces. The signal starts the intake track. Only the receiving process schedules the stereo cue at the shared release timestamp. Restoration seeks to the current offset and skips expired audio. Sound follows the app's sound effects setting and the visibility of the animation.

Run `UpdateSignalTests` with `CYDECK_SIGNAL_SHOTS` set to an existing directory to export transparent frames. `CYDECK_FOLD_FILM` optionally records 18 seconds per host in BGRA at 30 fps, composited on #020307. The test supplies transfer events and draws the outgoing and incoming app scenes with independent Metal renderers. It never replaces the installed app.

## 2. File & Component Map

| Layer | File | Responsibility |
|---|---|---|
| **Design tokens & fonts** | `Sources/CydeckMenu/Theme.swift` | `Theme.Ink` (11 sRGB hex colors), `Theme.TypeRole`, `Theme.Size`, `Theme.Effect`, `Theme.Motion`, `PanelFonts` (`Orbitron`, `JetBrainsMono` from `Cydeck_CydeckMenu.bundle/Fonts`). |
| **Shared visual primitives** | `Sources/CydeckMenu/SwiftalSharedComponents.swift` | Single source of truth for components shared across Overlay HUD, Main Panel, and the Morph layer (`SwiftalStrainGauge`, `SwiftalMetricCell`, `SwiftalMacSchematic`, `lerp` helpers). Any visual change to anatomy/cells/gauge MUST live here so HUD↔Panel morph endpoints match pixel-for-pixel. |
| **Main Panel root & state** | `Sources/CydeckMenu/SwiftalMainPanelView.swift` | `SwiftalPanelState` (custom `==` skips history-only revisions so sparklines stream directly to GPU), `SwiftalPanelActions`, root layout composition. |
| **Deus Ex theme** | `Sources/CydeckMenu/SwiftalHistoryScreen.swift`, `HistoryBoard.swift`, `SwiftalMemoryView.swift` | Full-panel recorder, projected sensor targets and live memory controls. `SwiftalHistoryView.swift` defines the shared plot. `SwiftalHistoryActivity.swift` renders the process scans and agent calls. `SwiftalHistorySettings.swift` draws the settings sheet and shared paper controls. |
| **Mac Anatomy section** | `Sources/CydeckMenu/SwiftalMacAnatomySection.swift` | 3-column Mac cutaway (`CPU/GPU/NET \| Chassis \| MEM/DISK/PWR`), GPU fan rotors, interactive metric selection, and inspector panel. |
| **Process module** | `Sources/CydeckMenu/SwiftalProcessModuleView.swift` | Kiroshi 3-tab module (`SCAN`, `TRACE`, `ORPHAN`), expandable process tree with GPU scroll, and persistent orphan danger card. |
| **Panel sections & footer** | `Sources/CydeckMenu/SwiftalPanelSections.swift` | Registrations, active agents, recent calls, settings drawer, and footer (`Cydeck v…`, `★ Star` / `★ Starred` button `panel.githubStar`, `Quit ⌘Q`). |
| **Panel host lifecycle** | `Sources/CydeckMenu/PanelHost.swift` | `MainPanelWindow`, `PanelHost` (single `SwiftalHostView` containing `ZStack` of `SwiftalMainPanelView` + `SwiftalMorphView`), `extractMorphTargets()`, `setHideSharedElements(_:)`, hidden-host GPU purge. |
| **Overlay HUD host** | `Sources/CydeckMenu/OverlayHost.swift` | Floating X-Ray / Minimal HUD, transparent Metal host, 0.5s in-place hover bloom (`bloomDuration = 0.5`, compensated for `CAMetalLayer.anchorPoint`), GPU rotor bank. |
| **Shared-element morph** | `Sources/CydeckMenu/SwiftalMorphOverlay.swift` | `MorphTargets`, `HUDElementGeometry`, `SwiftalMorphState`, `SwiftalMorphView`, `SwiftalMorphController`. Drives masked single-surface morph (`0.36s` expand / `0.28s` collapse in `main.swift:210-211,302-303`) with `setHideSharedElements(true)` preventing double-draw ghosting. |
| **Menu bar pixel HUD** | `Sources/CydeckMenu/PixelMenuBarRenderer.swift`, `StatusItem.swift` | 1px integer-grid bitmap glyphs, monochrome template in normal state, selective color break on agent pulse or fault badges. |
| **CRT & procedural SFX** | `Sources/CydeckMenu/CRTTransition.swift`, `CyberSound.swift` | GPU CRT beam/glitch controller and off-MainActor procedural WAV cues (`crtOn`, `crtOff`, `select`, `toggle`, `success`, `warning`). |
| **App icon generator** | `scripts/make-icon.swift` | CoreGraphics generator for the Cyberdeck armored-chassis icon (`Resources/AppIcon.icns`, `Resources/AppIcon.png`). Regenerate via `swift scripts/make-icon.swift <tmp> && iconutil -c icns <tmp>/AppIcon.iconset -o Resources/AppIcon.icns`. |

---

## 3. Visual Language & Styling Rules

### Deus Ex design constraints

Deus Ex owns the entire content area of the existing host. Keep the yellow brand bar, depth tabs, standard footer, strain gauge, grid, decorative glow, card grid and device silhouette out of this screen. Reject designs that add a chart to SYS or just recolor its chrome.

- Use the paper, ink, teal and cursor colors in `HistorySheet`. A vertical strip maps each of 30 consecutive intervals to a fixed position. A missing measurement breaks the trace. A measured zero still gets a mark.
- A component selects the metric. Its face always shows the latest reading. A line joins the selected tick to the time range below the hardware. Pinning holds that interval while the live timestamp, hardware and memory actions continue updating.
- Use the shared anatomy renderer and GPU rotors. Project the metric hit areas on the same plane as the readings. Preserve the SYS peripheral selection across a visit to Deus Ex.
- Only Settings displays the theme choices and changes the persisted theme. The active theme applies immediately to Settings, the whole panel, live memory reviews and the HUD. Never store a theme in a navigation breadcrumb or motion snapshot.
- Both themes have the same three sections. ⌘1–3 and Control-Tab change sections. In Deus Ex the heading shows measured values for the same selected interval across all three. Selection keeps the time cursor. Live TRACE and ORPHAN reviews use the paper controls and return to memory details.
- Swiftal uses downward screen Y. Apply negative rotor rates for counterclockwise fan motion in both themes, including the compact HUD, flights and static fixture steps. Keep the RPM magnitude and continuous phase when speed changes.
- The process strip measures the busiest sampled process in each interval, using 100% per CPU core. The agent strip counts recorded MCP calls. The agent view shows verified ownership from the peak scan separately from calls. A timestamp alone cannot identify an owner.
- On collapse, keep only `HistoryDeviceSurface` on a transparent HUD with the same sensor layout, orthographic camera and rotor bank. Deus Ex owns its HUD regardless of the saved CYDECK X-Ray or Minimal style. A compact HUD does not acquire a process sampling lease.
- Run `HistoryViewTests`, `MemoryPanelTests`, `OverlayHUDTests` and `StrataNavigationTests` with the graphics suite. Set `CYDECK_HISTORY_SNAPSHOTS` to an existing output directory to review 320 and 380 pt renders in Korean and English.

### Standard panel and HUD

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


## Archived design studies

These are interactive prototypes and comparison captures. The production flow is described above.

- [Archived update alert and installation](mockups/cydeck-update-flow.html)
- [Spatial desk](mockups/cydeck-3d-spatial-desk.html), [layered navigation](mockups/cydeck-3d-strata-layers.html) and [implant depth](mockups/spatial-implants-studio.html)
- [Menu bar matrix](menubar/a-dot-matrix.html), [chip](menubar/b-live-chip.html) and [ticker](menubar/c-tactical-ticker.html)
- [Process tabs](processes/a-kiroshi-tabs.html), [split view](processes/b-breach-split.html) and [inline console](processes/c-cyberdeck-console.html)
