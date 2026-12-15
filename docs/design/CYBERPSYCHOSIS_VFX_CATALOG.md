# Cydeck — Cyberpsychosis VFX & Transition Animation Catalog

Agent-agnostic visual, shader, and motion specification combining **Cyberpunk 2077** and **Cyberpunk: Edgerunners** cyberpsychosis motifs with **Swiftal 0.6.0** pure-Metal GPU constraints (`0` layout passes, `0` main-thread timers, `0 bytes` hidden-host GPU retention, no animation shedding at 100% CPU).

**Evidence labels**
- `[C]` **Canon**: Observed qualitative VFX in *Cyberpunk 2077* (incl. Patch 2.0 / *Phantom Liberty*) or *Cyberpunk: Edgerunners* (Studio Trigger). Neither CDPR nor Trigger has published shader constants.
- `[V]` **Verified code**: Inspected directly in `Swiftal` (`v0.6.0`) or `Cydeck` (`v1.0.0`) source files with 1-based `path:line` citations.
- `[X]` **Proposed Cydeck design**: Quantitative specs (Hz, ms, pt, hex, shader math) proposed for implementation.

---

## 1. Canon VFX Catalog (Cyberpunk 2077 + Edgerunners)

### 1.1 Source Anchors `[C]`

| Source | Signature Cyberpsychosis Motifs |
|---|---|
| **CP2077 2.0 `Edgerunner` perk → `Fury`** (Technical Ability capstone) | Exceeding cyberware capacity triggers Fury: yellow/orange-to-crimson peripheral vignette & tint, pulsing edge heartbeat, low-health red border flashes, EMP/shock procs. |
| **CP2077 `Relic Malfunction`** | Cyan/teal **block-displacement datamosh** tiles, horizontal scan-slip tearing, 2–4 frame stutter/freeze, radial RGB chromatic split, translucent ghost apparition. |
| **CP2077 Quickhacks & EMP** | *Overheat*: orange-yellow thermal bloom & heat haze. *Short Circuit / EMP*: jagged blue-white branching electric arcs, radial flash, brief HUD static. *Cyberware Malfunction*: localized implant spark bursts. |
| **CP2077 `Blackwall`** (*Phantom Liberty*) | Living deep-crimson/black static crawling inward from edges, red code/particle sheets, stark black-crimson contrast. |
| **CP2077 `Kiroshi` Optics / HUD** | Misregistered scan brackets with ghost duplicates, glyph scrambling during breach/malfunction, bold diagonal hazard warning stamps. |
| **Edgerunners Ep. 1 / 6 ("Girl on Fire")** | Maine's breakdown: hand & UI micro-tremor, corrupted UI/code bleeding into vision, hallucination ghost duplicates, harsh RGB split, red-glazed optics. |
| **Edgerunners Ep. 9–10 ("Humanity" / "My Moon My Man")** | David's immunoblocker collapse: tunnel vision, desaturated cold backgrounds vs violent crimson bleed, **Studio Trigger 1–3 frame black/crimson/white impact frames**, **Sandevistan stepped neon/rainbow afterimages**, polarity inversion cuts. |

### 1.2 Six Effect Categories (`[C]` Canon → `[X]` Cydeck Design)

| Category | Motif | Canon `[C]` | Cydeck Metal Design `[X]` |
|---|---|---|---|
| **Screen / Post** | **Fury Heartbeat Vignette** | Outer yellow/orange→crimson pulsing edge tint | Outer 15% only (`smoothstep(0.55, 1.0, |c|_∞)`), `0.6 Hz` double-bump sine (`env = 0.18 + 0.10*s`), center telemetry untouched. |
| **Screen / Post** | **Localized RGB Split & Tear** | Relic horizontal scan-slip & chromatic split | Confined to `tearRect` (union of overloaded dies) with feathered edge; outside `tearRect` capped `<= 0.05` so numeric readouts never shear. |
| **Screen / Post** | **Relic Block Datamosh** | Rectangular shifted/frozen tiles | `8×4 pt` tile grid (`p = 0.08` Tier 2 / `0.20` Tier 3), **numeric readout rects strictly masked out**. |
| **Screen / Post** | **Blackwall Edge Crawl** | Living crimson/black edge static | Domain-warped noise (`#3A0008 → #FF1E3C`) creeping along outer border only at Tier 3. |
| **Sparks / Energy** | **Forked Plasma Arc (`arc`)** | Short Circuit blue-white branching bolts | 6-segment midpoint-displacement polyline + 1–2 forks from die edge to slot rim; white-hot additive core (`0.35 pt`) + cyan `#35F6FF` corona + crimson outer glow (`12–18` shape steps/s, constant luminance). |
| **Sparks / Energy** | **Molten Embers (`ember`)** | Overheat flame & Cyberware sparks | 16–28 ballistic embers spawned on **die perimeter** (never over center labels), re-hashed per cycle, temperature ramp `white → #FFB000 → #FF2A3D`, gravity + motion trail, emitter padded `-12 / -14 pt`. |
| **Sparks / Energy** | **EMP Shockwave Ring (`shockwave`)** | Radial EMP burst | One-shot `0.6s` expanding ring (`ease-out-expo`) with per-channel RGB split (`r ± 1.5 pt`) and optional subtle UV refraction (`0.004`). |
| **HUD / Type** | **Label-Only Glyph Scramble** | Hack/Relic text scrambling | Scramble **section/slot labels only** (`40–80 ms`/glyph L→R on tier entry); **numeric digits are never scrambled**. |
| **HUD / Type** | **Kiroshi Bracket Ghosts** | Misregistered optical scan boxes | Duplicate chamfer corners offset `±1–3 pt` in magenta (`alpha 0.35`) + GPU `jitterOutline` (`0.6 pt`, 8 Hz) on overloaded dies only. |
| **Motion / Impact** | **Trigger Impact Flash (`impact`)** | 1–3 frame black/crimson/white high-contrast cut | Smooth Gaussian pulse (`0.25s`, peak `0.30`) or 2-frame 3-tone posterized flash **strictly on threshold crossings**, rate-limited `<= 1 / 2s`. |
| **Motion / Impact** | **Sandevistan Afterimage Trail** | Stepped hue-shifted ghost copies | Spatial 3-tap hue-rotated trail (`cyan → green → magenta`, weights `.35/.20/.10`) active **only during morph/scroll/spike transitions** (zero extra history texture). |
| **Audio Sync** | **Event-Locked CyberSynth** | Relic crackle / EMP zap (silent default, opt-in) | Sync existing procedural `CyberSynth` cues (`.warning`, `.toggle`, `.select`) to threshold crossings; **never** add voices, laughter, or looping drones. |

### 1.3 Three-Tier Escalation Matrix `[X]`

Composite strain score `s ∈ [0, 1]` with `±0.05` hysteresis and `2s` minimum dwell:

| Layer | **Tier 1: Early Strain** (`s ≥ 0.60`) | **Tier 2: Critical / Fury** (`s ≥ 0.80`) | **Tier 3: Cyberpsychosis / OVR** (`s ≥ 0.95` or `thermal=critical`) |
|---|---|---|---|
| **Color** | Affected slot accent → `amber #FFB000` | Accent → `fury #FF2A3D`; Fury outer vignette | Fury crimson + Blackwall outer edge crawl + 3-tone impact pulse |
| **Sparks** | Perimeter molten embers on hot die | Molten bloom + 16+ embers + forked plasma arcs to slot rim | 5-component plasma storm + EMP shockwave ring on entry |
| **Post-FX** | Radial chroma `0.5 pt` | Localized `tearRect` RGB split + GPU `jitterOutline` | `tearRect` tear + masked Relic block-mosh + Sandevistan transition trail |
| **HUD / Type** | Label-only scramble on entry | Bracket ghost + hazard stripe wave + warning stamp | Background corrupted-code hex (`alpha <= 0.12` behind cards); **digits 100% clean** |
| **Auto-Decay** | `0.5s` ease-out on drop | `0.8s` cool-down trail | Entry burst decays into sustained Tier 2 after `~10s` to prevent visual fatigue |

---

## 2. Swiftal 0.6.0 Metal Audit & Zero-Allocation Implementation Blueprint

### 2.1 Verified Current Gaps `[V]`
1. **Tight emitter clip & center spawn**: `Sources/CydeckMenu/SwiftalMacSchematic.swift:429-430` insets `.sparks` bounds by only `dx: -3, dy: -4` and passes zero parameters, causing sparks to spawn over die stencil labels (`P`/`E`/`GPU`) and clip 3–4 pt outside the die.
2. **Repeated angles, flat color, no bloom**: `Swiftal/Sources/SwiftalMetal/Resources/SwiftalShaders.metal:250-263` (`pattern` case 5) hashes only `(i+1, seed)` (same 10 rays every cycle), accumulates with `max()` in one flat color, and `Canvas.effect()` (`Canvas.swift:39-43`) passes `glow = 0`.
3. **No additive white-hot saturation**: `SwiftalShaders.metal:74-76` (`phosphor()`) clamps `rgb <= alpha` in `bgra8Unorm`, preventing additive white-hot cores.
4. **Desaturated danger token**: `docs/design/tokens.json:22` defines `danger` as `#FF858A` (reads salmon/pink instead of crimson).
5. **Global unmasked glitch & 24 Hz row tint**: `Sources/CydeckMenu/CRTTransition.swift:126-128` sets flat `glitch = 0.22` globally; `SwiftalShaders.metal:152-162` shears numeric text along with decoration and re-rolls sparse tinted rows at 24 Hz (must be quantized/capped for WCAG 2.3.1 safety).
6. **One-shot freeze**: `SwiftalShaders.metal:231-237` freezes `motion.w > 0` effects at end instead of fading to `0`.

### 2.2 Zero-Allocation Struct Budget `[V]` → `[X]`

| Struct | Verified Layout `[V]` | Free Capacity `[V]` | Proposed Use `[X]` |
|---|---|---|---|
| `Instance` (`128 B`) | `SwiftalShaders.metal:3-8` | `border` (`float4`, unused when `borderWidth == 0`), `style.z` (`glow`), `info.z` bits 16–31 | Secondary color, analytic halo glow, intensity + flags (`core`, `fork`, `reduceMotionStatic`) — **stride unchanged** |
| `Uniforms` (`64 B`) | `SwiftalShaders.metal:9-18` | 4-byte tail padding at offset `60` | Global `strain: Float` (`0..1`) — **stride unchanged** |
| `Presentation` (`64 B`) | `SwiftalShaders.metal:19-23` | `crt.w` (always `0`) | Impact / shockwave seed |
| `CRTControls` (`32 B → 64 B`) | `MetalBackgroundRenderer.swift:527-530` | Inline `setFragmentBytes` (no `MTLBuffer`) | `tearRect` (UV), `strain`, `shock` (`center.xy`, `t0`) |
| `Glyph` (`80 B`) | `SwiftalShaders.metal:334-335` | 12 B trailing padding (`68 B` used) | `corruptSeed`, `corruptAmount` (labels only) |

**Result**: **0** new textures, **0** new buffers, **0** main-thread timers, **0** layout passes during motion, **0 bytes** retained when hidden.

---

## 3. Complete Screen Transition Animation Map (11 Elements) `[X]`

All transitions honor `Reduce Motion` (instant/opacity-only) and cancel cleanly on hide/close.

| # | UI Element | Source `[V]` | Proposed Transition `[X]` |
|---|---|---|---|
| 1 | Warning Banner (`panel.warnings`) | `SwiftalMainPanelView.swift:185` | `0.22s` height slide-in/out + hazard stripe wave expansion |
| 2 | `INTERNAL \| IMPLANTS` Mode Bar Pill | `SwiftalMacAnatomySection.swift:45-83` | `0.26s` sliding chamfer pill + cyan↔magenta lerp (synced to `implantBlend`) |
| 3 | 6 Slot Selection & Cutaway Traces | `SwiftalMacAnatomySection.swift:115-198` | `0.18s` border/glow crossfade + traveling energy pulse packet along selected trace |
| 4 | Shared Inspector Card (`metric.inspector`) | `SwiftalMacAnatomySection.swift:204-280` | `0.20s` border color morph + content crossfade/micro-slide (`+6pt → 0`) + height lerp |
| 5 | HeatBar & 7-Seg `PSY` Strain Gauge | `SwiftalSharedComponents.swift:42-187` | `0.28s` damped fill interpolation + segment ignite/decay fade |
| 6 | Process Tabs (`SCAN`/`TRACE`/`ORPHAN`) & Sort | `SwiftalProcessModuleView.swift:165-199` | `0.18s` active chip glide + horizontal micro-slide crossfade + bar rescale |
| 7 | `TRACE` Tree Expand/Collapse & Inspector | `SwiftalProcessModuleView.swift:380-485` | `0.20s` accordion height transition + staggered row fade-in |
| 8 | `ORPHAN` Danger Card & Result Banner | `SwiftalProcessModuleView.swift:180,520` | `0.24s` slide-down reveal + crimson warning border pulse |
| 9 | Settings Drawer & Overlay Sub-options | `SwiftalPanelSections.swift:154-237` | `0.22s` drawer expand/collapse + GPU `ScrollTransition` follow |
| 10 | Agent Connect/Disconnect & `★ Star` Button | `SwiftalPanelSections.swift:67-107,246-266` | `0.24s` color/border morph + completion neon sweep flash |
| 11 | Overlay HUD Style (`Minimal↔X-Ray`), Lock, Badge | `OverlayHost.swift`, `SwiftalOverlayHUDView.swift` | `0.24s` window size lerp + schematic fade-scale + agent badge slide-in/out |

---

## 4. Accessibility & Photosensitivity Guardrails `[X]`
- **WCAG 2.3.1 Flash Safety**: Never strobe full-screen; impact flashes capped at `<= 1 / 2s` (`<= 0.5 Hz`, Gaussian peak `0.30`); Fury vignette is a smooth `0.6 Hz` sine (`±0.10` amplitude); existing 24 Hz CRT row tint capped `<= 0.05` outside transitions.
- **Telemetry Readability**: Numeric readouts sit on the top unmasked layer — **0 jitter, 0 scramble, 0 tear, 0 ember overlap**.
- **Reduce Motion**: Static `restingPhase` sparks, constant subtle vignette tint, zero shake/mosh/impact/trails, instant transitions.
- **Increase Contrast**: Disable RGB split, bloom, and vignette tint; render crisp `2pt` solid fault outlines and text badges.

## 5. Visual Mockups
- Interactive 3-concept Overheat Spark comparison: `docs/design/mockups/overheat-spark-concepts.html` / `.png`
- Interactive CP2077 + Edgerunners Cyberpsychosis VFX Studio: `docs/design/mockups/cyberpsychosis-vfx-studio.html` / `.png`
