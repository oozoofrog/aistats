# Cydeck

**A pure-Swift native macOS menu bar hardware monitor + token-budgeted local MCP server for AI coding agents.**

Free · MIT License · **100% local** (zero network calls, zero telemetry, zero cloud accounts) · Apple Silicon & Intel Universal (`macOS 14+`)

> **Languages (`v1.0.0`):** Full **English** and **Korean** app UI selected automatically from macOS system language settings (306 localized keys across Swiftal Metal UI and AppKit menus). The CLI and MCP server (`cydeck`) are 100% English.

<p align="center">
  <img src="docs/assets/cydeck-demo.gif" alt="Cydeck v1.0.0 2x Retina Metal showcase: CRT ignition and launch glitch, Mac mini Internal telemetry, zero-shift Ripperdoc Implants Bay (I/O Matrix), MacBook Pro and Mac Studio cutaways, 5-stage blazing Cyberpsychosis overheat and electric spark cascade, GPU-scrolled Process Module, and CRT beam collapse" width="380">
  <br>
  <sub>Rendered directly via Swiftal 0.6.0 Metal (2× Retina <code>760×1520</code>, 30 fps): CRT ignition → <code>INTERNAL</code> ↔ <code>IMPLANTS (6)</code> → multi-Mac cutaways → 5-stage blazing overload spark cascade → GPU-scrolled Process &amp; Orphan module → CRT collapse. <a href="docs/assets/cydeck-demo.mp4">Watch full 2× Retina MP4 with Lo-Fi Synth SFX</a></sub>
</p>

## Quick install

```sh
# Homebrew Cask (installs Cydeck.app + puts `cydeck` CLI on PATH)
brew install --cask oozoofrog/tap/cydeck && open -a Cydeck

# Register the local MCP server with your coding agent (one line)
cydeck install claude-code   # or codex, antigravity, claude-desktop, cursor, all
```

Or download the Apple-notarized Universal DMG directly:
- **[Download Cydeck-1.0.0-universal.dmg](https://github.com/oozoofrog/cydeck/releases/download/v1.0.0/Cydeck-1.0.0-universal.dmg)** (Developer ID signed + double-notarized + stapled)
- **[Landing Page](https://oozoofrog.dev/cydeck/)**
- **[Swiftal Metal UI Engine](https://github.com/oozoofrog/Swiftal)** — open-source background-layout Metal UI DSL powering the HUD & charts
- **[Glama MCP Directory](https://glama.ai/mcp/servers/oozoofrog/cydeck)** — browse tools and quality score

## What makes Cydeck different

- **Real Mac internal hardware cutaway + Ripperdoc Implants Bay (`CydeckMenu`):** Detects your Mac form factor (`Mac mini`, `Mac Studio`, `MacBook Pro`, `MacBook Air`, `iMac`, `Mac Pro`) and renders **P-Core / E-Core CPU split**, **GPU + ANE**, **Unified Memory + MEM↔SSD Swap trace**, **NVMe SSD MB/s**, **live AppleSMC Fan RPM, temperatures (°C), System Power (W)**, and **active I/O port LEDs**. Toggle **`INTERNAL` ↔ `IMPLANTS`** (or click the chassis rear port bar) for a `0pt`-shift crossfade inside the exact same 6 chamfered slots into **zero-TCC external hardware detection** (`TB5 DOCK`, `OPTICS`, `AUDIO`, `STORAGE`, `LINK`, `UPLINK`) with an `I / O MATRIX` and shared hardware inspector.
- **Unified Seamless Flow & Pure Swiftal 0.6.0 Metal:** Minimal HUD, Liquid Glass X-Ray Overlay HUD, and Bezelless Main Panel share one unified [Swiftal](https://github.com/oozoofrog/Swiftal) 0.6.0 pure-Metal component tree (`SwiftalMetalContext.shared()`). Hovering the X-Ray HUD blooms in-place (`0.5s`) and morphs every shared element (Mac schematic, spinning GPU fan, strain gauge, and metric cells) directly into the Main Panel slots with zero double-draw.
- **1px pixel-art Cyberpunk menu bar HUD:** Integer-grid bitmap glyphs, mini vertical strain gauge, and 5 toggleable metrics (`CPU`, `GPU`, `MEM`, `DISK`, `NET`; turning all 5 off switches to a live 16×16 Cyberdeck chip icon). Monochrome template in normal states; selective color break (cyan agent pulse, amber/crimson inverted alert badges with pixel sparks) on pressure or overload.
- **Unified 3-tab Process module (`SCAN` / `TRACE` / `ORPHAN`):** Links `#1` CPU/MEM culprit processes directly to hardware overload badges (`⚡ Culprit` / `⚡원인`), traces per-agent process trees in a single-axis vertical view with a node inspector and clamped `ThresholdStepper` alerts, and keeps orphaned background processes always visible in a dedicated danger card with safe SIGTERM confirmation.
- **Full-panel GPU CRT shader, launch glitch & Lo-Fi Synth SFX:** Optional Sony PVM-style staggered RGB phosphor slot-mask CRT shader with interruptible GPU timeline beam ignition/collapse and launch tearing burst (bypassed under Reduce Motion), paired with async-synthesized stereo procedural audio (4-pole ladder filter, detuned analog saw/sub, tape saturation, dark dub chamber; toggleable on/off).
- **Zero-layout GPU motion & `0 bytes` hidden-host GPU retention:** Fan rotors, CRT effects, procedural loops, scrolling, and sparkline streams run on the GPU on a dedicated `.userInteractive` display-link thread (`0` animation layout passes, `0` main-thread animation timers, and **no animation shedding at 100% CPU** — `HighLoadPolicy` throttles only process-table scans at 2s/4s/6s). Closing or hiding any surface detaches its `SwiftalHostView` and purges recreatable Metal resources back to **`0 bytes`** (verified across 100 open/close cycles).
- **MCP server built for agent token budgets (`cydeck`):** Every MCP response stays under **4 KiB**, supports `since` delta cursors to avoid repeated payloads, tracks per-agent process trees, orphaned background processes, and zero-TCC external devices (`get_external_devices`), and replaces shell `sleep` loops with `wait_for`.

<p align="center">
  <img src="docs/assets/cydeck-panel-en.png" alt="Cydeck v1.0.0 Internal mode: Mac mini M4 Pro hardware cutaway, live P/E-core telemetry, and process scanner" width="370">
  &nbsp;
  <img src="docs/assets/cydeck-implants-en.png" alt="Cydeck v1.0.0 Ripperdoc Implants Bay: zero-shift crossfade into 6 zero-TCC external hardware slots and I/O Matrix" width="370">
</p>

<p align="center">
  <img src="docs/assets/cydeck-overlay-en.png" alt="Cydeck Liquid Glass Overlay HUD states in English: X-Ray Card variants, Overdrive, Move Mode, High Contrast, and Minimal Strip" width="760">
</p>

<p align="center">
  <img src="docs/assets/menubar-modes.png" alt="Cydeck 1px pixel-art menu bar HUD in Dark and Light mode" width="760">
</p>

<p align="center">
  <img src="docs/assets/cydeck-processes.png" alt="Cydeck 3-tab Process module: SCAN top culprits, TRACE agent process tree and inspector, and ORPHAN danger card" width="760">
</p>

## Measured Performance (`Cydeck` vs `Stats v3.1.4`)

Standalone mutually-isolated 15-second measurements (`top`, `ps`, `footprint` at 1s intervals after warmup, Apple M4 Pro 12-core, macOS 27.2.1; measured on the Swiftal 0.6.0 engine immediately prior to the `AIStats → Cydeck` rename):

| Metric (15s standalone) | **Cydeck (Menu Bar Only, HUD OFF)** | **Stats v3.1.4 (Menu Bar Only)** | **Cydeck (X-Ray Metal HUD 30 FPS ON)** |
|---|---:|---:|---:|
| **CPU avg** *(1 core = 100%)* | **0.73%** | 4.21% | 5.05% |
| **CPU median** | **0.70%** | 3.80% | 5.00% |
| **Physical Footprint (`footprint`)** | **46 MB** | 74 MB | 160 MB *(~102 MB Metal surfaces)* |
| **Malloc Heap (Large + Small)** | **40 MB** | 60 MB | 46 MB |
| **Context Switches (CSW/s)** | **47.8 /s** | 286.5 /s | 900.9 /s |

*Scope limits: open-panel / open-popover peak comparison was not measured; post-rename `v1.0.0` was not re-benchmarked against `Stats` (the `v1.0.0` external device probe runs only while the Main Panel is exposed).*

Requires macOS 14 or later. Only the current user's processes are readable (others need root).

## MCP tools

| Tool | Use it for |
|---|---|
| `diagnose_system` | The Mac feels slow, or before a build/test/heavy job: returns the likely cause (CPU, load average, memory pressure, thermal throttling, low disk, battery) and the busiest processes |
| `get_system_stats` | CPU, GPU (utilization, renderer, tiler, GPU memory), memory with pressure and swap, disk, network, battery, thermal state. Pass a returned cursor as `since` for delta changes |
| `get_top_processes` | Top processes by CPU or memory footprint, with PID, start token and readable parent PID |
| `find_processes` | Look up processes by TCP listening port, pid, executable name or path (exact or glob, optional `argsContain`); returns a `startToken` that guards against pid reuse. Set `includeBaseline: true` for the duration baseline of each row's job (up to 3) |
| `track_processes` | Watch processes in the background for up to 2 hours: CPU and memory min/avg/max/last, lifetime peak footprint, restarts, child spawns per minute and per executable, CPU spikes with busiest threads and an optional `sample` capture. Gives `baseline`, the median, p90 and suggested timeout of past runs of the same job |
| `wait_for` | Wait (up to 55 s per call) for `cpu_idle`, `process_exit`, `memory_pressure_normal`, `process_started`, `disk_free_above` or `port_listening` instead of sleeping; on timeout it says what is still busy |
| `get_environment` | macOS version, chip, RAM, cores, Xcode and Swift versions |
| `get_process_tree` | Rank agent subtrees, shared hosts and unattributed processes by CPU, footprint or disk I/O. Use `cydeck tree --sort mem` for a terminal tree |
| `get_simulator_usage` | CPU (percent of one core), summed footprint and process count for each booted simulator device, keyed by its `launchd_sim` root PID, start token and boot time |
| `get_developer_storage` | Capacity and free space of the boot data volume and Finder-visible volumes, cached sizes of Xcode, SwiftPM and simulator folders, and recent disk drain rate |
| `get_agent_sessions` | List live sessions, recent calls, and CPU leaders by their nearest agent process. Set `origin: true` for CPU, memory or disk rankings and launch chains |
| `get_orphan_processes` | Live processes that an ended agent session left behind, such as a dev server started by a tool call. Never signals; terminate from the app UI after explicit confirmation |
| `get_stats_history` | Trend over the last hour, recording state and recovery hints (recorded by the menu bar app) |
| `get_external_devices` | Connected external hardware across 6 canonical implant slots (`dock`, `optics`, `audio`, `storage`, `link`, `uplink`) using zero-TCC IOKit, CoreGraphics, CoreAudio, and FileManager APIs |

## Register with an agent

From the menu bar panel, press **Connect** (**연결**) next to the agent. Or from a terminal:

```sh
cydeck status                    # registration state for every agent
cydeck install claude-code       # or codex, antigravity, claude-desktop, cursor, all
cydeck uninstall codex
```

Registration only adds, updates or removes the `cydeck` entry in the agent's configuration, through the agent's registration command (Claude Code, Codex) or by editing only that member's bytes in the JSON file (Antigravity, Claude Desktop, Cursor). An `cydeck` entry that Cydeck did not create is never replaced unless you confirm that exact entry (`cydeck install <agent> --replace <fingerprint>`). A byte-exact backup of the configuration is written before every change.

Data (including backups) lives locally in `$CYDECK_HOME`, or `~/Library/Application Support/Cydeck` by default.

## CLI

```sh
cydeck stats                     # one-shot CPU, GPU, memory, disk, network, battery summary
cydeck devices --json            # connected external hardware across 6 implant slots (0 TCC)
cydeck top --sort memory --limit 10
cydeck find --name Xcode --json
cydeck diagnose --purpose heavy_work
cydeck env --no-toolchain
cydeck wait disk_free_above --above-gib 10
cydeck preflight --json          # fast readiness check before heavy work
cydeck tree --sort mem           # process tree and agent subtree totals
cydeck sims --json               # CPU and memory per booted simulator device
cydeck storage --json            # volume free space, developer folder sizes, drain rate
cydeck orphans --json            # live processes left by ended agent sessions (read-only)
cydeck track --name Xcode --children --duration 60 --spike-cpu 200
cydeck --help
```

## Build from source

```sh
swift build -c release            # builds `cydeck` and `CydeckMenu`
swift test                        # unit & integration tests
scripts/bundle.sh                 # builds and installs /Applications/Cydeck.app
CYDECK_SIGN_IDENTITY=<SHA-1> scripts/bundle.sh
scripts/smoke-mcp.sh /Applications/Cydeck.app/Contents/MacOS/cydeck
```

## License

MIT. See [LICENSE](LICENSE).
