# AIStats

**A pure-Swift native macOS menu bar hardware monitor + token-budgeted local MCP server for AI coding agents.**

Free · MIT License · **100% local** (zero network calls, zero telemetry, zero cloud accounts) · Apple Silicon & Intel Universal (`macOS 14+`)

> **Languages (`v0.9.0`):** Full **English** and **Korean** app UI selected automatically from macOS system language settings (281 localized keys across SwiftUI, Metal HUD, and AppKit menus). The CLI and MCP server (`aistats`) are 100% English.

<p align="center">
  <img src="docs/assets/aistats-demo.gif" alt="AIStats CRT power on/off, Mac internal hardware anatomy, and sequential CPU, GPU, MEM, DISK, and NET spark cascade" width="380">
</p>

## Quick install

```sh
# Homebrew Cask (installs AIStats.app + puts `aistats` CLI on PATH)
brew install --cask oozoofrog/tap/aistats

# Register the local MCP server with your coding agent (one line)
aistats install claude-code   # or codex, antigravity, claude-desktop, cursor, all
```

Or download the Apple-notarized Universal DMG directly:
- **[Download AIStats-0.9.0-universal.dmg](https://github.com/oozoofrog/aistats/releases/download/v0.9.0/AIStats-0.9.0-universal.dmg)** (Developer ID signed + double-notarized + stapled)
- **[Landing Page](https://oozoofrog.dev/aistats/)**
- **[Swiftal Metal UI Engine](https://github.com/oozoofrog/Swiftal)** — open-source background-layout Metal UI DSL powering the HUD & charts
- **[Glama MCP Directory](https://glama.ai/mcp/servers/oozoofrog/aistats)** — browse tools and quality score

## What makes AIStats different

- **Real Mac internal hardware cutaway + deep non-root Apple Silicon sensors (`AIStatsMenu`):** Detects your Mac form factor (`Mac mini`, `Mac Studio`, `MacBook Pro`, `MacBook Air`, `iMac`, `Mac Pro`), visualizes **P-Core / E-Core CPU split**, **GPU + ANE (Neural Engine)**, **Unified Memory + MEM↔SSD Swap bus trace**, **NVMe SSD read/write MB/s**, **live AppleSMC Fan RPM, CPU/GPU/SSD temperatures (°C), System Power (W)**, and **active I/O port LEDs** alongside a 20-segment vertical Cyberpsychosis gauge with electric overload sparks.
- **60Hz Liquid Glass X-Ray Overlay HUD (`Swiftal` Metal):** Floating always-on-top miniature transparent cutaway of your actual Mac powered by [Swiftal](https://github.com/oozoofrog/Swiftal) (background-layout Metal UI engine) and macOS 26+ native `NSGlassEffectView` (`NSVisualEffectView` fallback on macOS 14–15, plus opaque high-contrast mode). Visibility-gated 60Hz Metal animation (RPM-proportional fan blades, overheat sparks, CRT overdrive) and 1s fast-lane telemetry while visible, dropping to 0% CPU when hidden, occluded, or under Reduce Motion—with zero process-table overhead or TCC permissions.
- **1px pixel-art Cyberpunk menu bar HUD:** Integer-grid bitmap glyphs, mini vertical strain gauge, and 5 toggleable metrics (`CPU`, `GPU`, `MEM`, `DISK`, `NET`; turning all 5 off switches to a live 16×16 Cyberdeck chip icon). Monochrome template in normal states; selective color break (cyan agent pulse, amber/crimson inverted alert badges with pixel sparks) on pressure or overload.
- **Unified Kiroshi 3-tab Process module (`SCAN` / `TRACE` / `ORPHAN`):** Links `#1` CPU/MEM culprit processes directly to hardware overload badges (`⚡ Culprit` / `⚡원인`), traces per-agent process trees in a single-axis vertical view with a Kiroshi node inspector and clamped `ThresholdStepper` alerts, and keeps orphaned background processes always visible in a dedicated danger card with safe SIGTERM confirmation.
- **Full-panel GPU CRT shader, launch glitch & Lo-Fi Synth SFX:** Optional Sony PVM-style staggered RGB phosphor slot-mask CRT shader with interruptible beam ignition/collapse and launch tearing burst (bypassed under Reduce Motion), paired with zero-idle-CPU stereo procedural audio (4-pole ladder filter, detuned analog saw/sub, tape saturation, dark dub chamber; toggleable on/off).
- **Smooth even at 100% CPU saturation:** Exposed panels hold a latency-critical activity lease, decouple fast `CPU/GPU/MEM/DISK/NET` telemetry (`.userInitiated`) from heavy process-table scans (`HighLoadPolicy` adaptive 2s/4s/6s backoff with single-flight coalescing), and automatically shed non-essential ambient loops (`grid`, `shimmer`, `chartScan`) at `>= 95%` CPU (with `88%` exit hysteresis) while keeping CRT transitions, overload sparks, and interactive controls responsive.
- **MCP server built for agent token budgets (`aistats`):** Every MCP response stays under **4 KiB**, supports `since` delta cursors to avoid repeated payloads, tracks per-agent process trees and orphaned background processes, and replaces shell `sleep` loops with `wait_for`.

<p align="center">
  <img src="docs/assets/aistats-panel-en.png" alt="AIStats English main panel with Mac mini M4 Pro hardware cutaway, live P/E-core telemetry, and Kiroshi process scanner" width="380">
</p>

<p align="center">
  <img src="docs/assets/aistats-overlay-en.png" alt="AIStats Minimal Liquid Glass Overlay HUD states in English: X-Ray Card variants, Overdrive, Move Mode, High Contrast, and Compact Strip" width="760">
</p>

<p align="center">
  <img src="docs/assets/menubar-modes.png" alt="AIStats 1px pixel-art menu bar HUD in Dark and Light mode" width="760">
</p>

<p align="center">
  <img src="docs/assets/aistats-processes.png" alt="AIStats Kiroshi 3-tab Process module: SCAN top culprits, TRACE agent process tree and inspector, and ORPHAN danger card" width="760">
</p>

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
| `get_process_tree` | Rank agent subtrees, shared hosts and unattributed processes by CPU, footprint or disk I/O. Use `aistats tree --sort mem` for a terminal tree |
| `get_simulator_usage` | CPU (percent of one core), summed footprint and process count for each booted simulator device, keyed by its `launchd_sim` root PID, start token and boot time |
| `get_developer_storage` | Capacity and free space of the boot data volume and Finder-visible volumes, cached sizes of Xcode, SwiftPM and simulator folders, and recent disk drain rate |
| `get_agent_sessions` | List live sessions, recent calls, and CPU leaders by their nearest agent process. Set `origin: true` for CPU, memory or disk rankings and launch chains |
| `get_orphan_processes` | Live processes that an ended agent session left behind, such as a dev server started by a tool call. Never signals; terminate from the app UI after explicit confirmation |
| `get_stats_history` | Trend over the last hour, recording state and recovery hints (recorded by the menu bar app) |

## Register with an agent

From the menu bar panel, press **Connect** (**연결**) next to the agent. Or from a terminal:

```sh
aistats status                    # registration state for every agent
aistats install claude-code       # or codex, antigravity, claude-desktop, cursor, all
aistats uninstall codex
```

Registration only adds, updates or removes the `aistats` entry in the agent's configuration, through the agent's registration command (Claude Code, Codex) or by editing only that member's bytes in the JSON file (Antigravity, Claude Desktop, Cursor). An `aistats` entry that AIStats did not create is never replaced unless you confirm that exact entry (`aistats install <agent> --replace <fingerprint>`). A byte-exact backup of the configuration is written before every change.

Data (including backups) lives locally in `$AISTATS_HOME`, or `~/Library/Application Support/AIStats` by default.

## CLI

```sh
aistats stats                     # one-shot CPU, GPU, memory, disk, network, battery summary
aistats top --sort memory --limit 10
aistats find --name Xcode --json
aistats diagnose --purpose heavy_work
aistats env --no-toolchain
aistats wait disk_free_above --above-gib 10
aistats preflight --json          # fast readiness check before heavy work
aistats tree --sort mem           # process tree and agent subtree totals
aistats sims --json               # CPU and memory per booted simulator device
aistats storage --json            # volume free space, developer folder sizes, drain rate
aistats orphans --json            # live processes left by ended agent sessions (read-only)
aistats track --name Xcode --children --duration 60 --spike-cpu 200
aistats --help
```

## Build from source

```sh
swift build -c release            # builds `aistats` and `AIStatsMenu`
swift test                        # unit & integration tests
scripts/bundle.sh                 # builds and installs /Applications/AIStats.app
AISTATS_SIGN_IDENTITY=<SHA-1> scripts/bundle.sh
scripts/smoke-mcp.sh /Applications/AIStats.app/Contents/MacOS/aistats
```

## License

MIT. See [LICENSE](LICENSE).
