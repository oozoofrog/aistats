# Cydeck

Cydeck (formerly AIStats) is a native Swift macOS menu bar hardware monitor. Its local MCP server limits each tool call response to 4 KiB.

Free · MIT License · `macOS 14+` · Apple Silicon & Intel Universal · Local monitoring · No analytics or account required · 11 app languages · English CLI and MCP server

[For humans](#for-humans) | [For coding agents](#for-coding-agents) | [Performance](#performance) | [Build from source](#build-from-source)

<p align="center">
  <img src="docs/assets/cydeck-demo.gif" alt="Cydeck demo at 2x Retina: CRT ignition and launch glitch, Mac mini Internal telemetry, Ripperdoc Implants Bay with I/O Matrix, MacBook Pro and Mac Studio cutaways, 3-tier Cyberpsychosis VFX with forked plasma arcs, perimeter embers, and EMP shockwave, GPU-scrolled Process module, and CRT beam collapse" width="380">
  <br>
  <sub>Rendered with Swiftal 0.6.1 Metal (2× Retina <code>760×1520</code>, 30 fps): CRT ignition → <code>INTERNAL</code> ↔ <code>IMPLANTS (6)</code> → multi-Mac cutaways → 3-tier Cyberpsychosis overload cascade → GPU-scrolled Process &amp; Orphan module → CRT collapse. <a href="docs/assets/cydeck-demo.mp4">Watch the 2× Retina MP4 with Lo-Fi Synth SFX</a></sub>
</p>

## For humans

### Install

```sh
# Homebrew Cask (installs Cydeck.app + puts `cydeck` CLI on PATH)
brew install --cask oozoofrog/tap/cydeck && open -a Cydeck
```

| Get it | Link |
|---|---|
| Apple-notarized Universal DMG (Developer ID signed + double-notarized + stapled) | [Cydeck-1.14.0-universal.dmg](https://github.com/oozoofrog/cydeck/releases/download/v1.14.0/Cydeck-1.14.0-universal.dmg) |
| Landing page | [oozoofrog.dev/cydeck](https://oozoofrog.dev/cydeck/) |
| Swiftal, the open-source background-layout Metal UI DSL that draws the HUD and charts | [github.com/oozoofrog/Swiftal](https://github.com/oozoofrog/Swiftal) |

Requires macOS 14 or later. Only the current user's processes are readable (others need root).

The app follows the macOS language setting. It supports English, Korean, Japanese, Simplified and Traditional Chinese, German, French, Spanish, Polish, Brazilian Portuguese and Italian. The `cydeck` CLI and MCP server are English only.

If you downloaded the DMG, drag Cydeck into Applications and open it there. Click the menu bar icon, select **AGT**, then press **Connect** (**연결**) next to your agent. See [connection options](https://oozoofrog.dev/cydeck/#connect) for VS Code, Claude Desktop and other clients.

### History theme

Choose **Deus Ex** in Settings to see readings directly on the internal hardware layout. Select a point in the timeline to compare memory pressure, CPU peaks, processes and agent activity. Return to live readings when you finish. On percentage tracks, the small brass wheels show the previous peak (t−1), the change in whole percentage points (Δ) and the selected peak (t). A gap in either interval hides the calculation. Collapsing the panel leaves the hardware view on the HUD.

### Updating Cydeck

Cydeck checks for updates, downloads them and verifies them in the background by default. In the default Cyberpunk theme, **select the cube** to install and relaunch. In Deus Ex, **select the brass core** in the center of the hardware view. Both controls support keyboard and VoiceOver activation. The verified update waits for your choice, even after sleep or a restart.

Versions 1.12.0 through 1.12.2 can still install a newer release automatically using their previous 12-second timer. Cydeck preserves your preference if you disabled automatic checks.

While running, Cydeck listens for public version announcements at `cydeck-updates.oozoofrog.dev`. The stream carries only a version number. The client sends no device token or project data. As with any HTTPS request, network providers can see connection metadata such as the IP address. The app checks the small update file hosted on GitHub when a newer version is announced. If GitHub is unreachable, the client can retrieve the same public metadata from the announcement server for up to 30 minutes after its last successful refresh. The image still comes from the fixed GitHub release URL. Checks at launch, on wake and roughly every six hours cover missed announcements. Recent checks and an up-to-date signal suppress redundant requests.

Cydeck downloads the official disk image in the background. It checks the SHA-256 digest, Developer ID signatures, bundle identifiers, version and macOS assessment. A Mac must be able to write to the app location to install an update.

Both themes show download progress and retry controls in the HUD or main panel. If the deck is hidden, Cydeck shows the configured HUD or opens the main panel under the menu bar item.

**Deus Ex update effect**

The board opens as Cydeck downloads the disk image. On panels at least 640 pt tall, nine decimal columns show bytes received, bytes left and their sum. A red tab marks a carry to the next column. Dashes indicate an unknown count. At halfway, the brass core starts to rise from its socket. If the transfer pauses, the parts hold their positions. The panel shows which check is running. Select the core when the install prompt appears. Other controls stay locked during the exchange. After relaunch, the board closes in the same window position when both versions support the effect. Reduce Motion shows each stage without the moving parts.

**Cyberpunk update effect**

When a newer version is announced, the live panel or HUD bends toward the spot where the cube will appear. For manual or scheduled checks, this starts when Cydeck finds a newer release. As the download advances, pixels collect into a blue cube. Around halfway through, the cube begins to rotate and red fingertips emerge through the text. Both palms reach forward. On the main panel, Alt’s shoulders and face follow. The compact HUD shows only the hands and cube.

The effect follows the download and waits for verification. If the release is withdrawn or preparation fails, Cydeck returns to the normal screen. Once verification and assembly finish, hover over the cube to see it brighten and grow. The pointer changes to a hand and the click target stays fixed.

Cydeck waits for you to activate the cube. Time alone never starts installation. While the effect is active, the underlying controls ignore clicks, drags, scrolling and navigation shortcuts.

When both versions support the transition, the old app stays visible until the new one can draw. Alt retreats through the panel, fingertips last. Rays from the shrinking cube reveal the new interface in 4 × 4 pixel tiles. The last light contracts to a line and disappears. Reduce Motion keeps the image still. Reduce Transparency and Increase Contrast keep the panel intact.

With sound effects on, a low rushing sound narrows toward the center as the screen dissolves. The orbit is silent. The new app plays a short stereo burst as the panel reappears.

If you quit, force quit or restart your Mac, Cydeck restores the panel or HUD and counts the time away. A finished dissolve stays in orbit around the cube. A finished burst opens directly on the updated app. Closing the panel and opening it again yourself starts a new transition.

Cydeck keeps partial downloads and verified updates in your Application Support folder. Downloads resume from the bytes on disk when the server supports range requests. Cydeck verifies the staged app again before replacing it. An interrupted replacement can resume only if Cydeck recorded your selection for that exact staged release. If the new app fails to launch, the installer attempts to restore the previous copy.

In the compact HUD, selecting the cube or the Deus Ex brass core installs the update in place. Cydeck relaunches directly into the HUD at its saved corner and offset. After the transition, clicking the HUD opens the panel as usual.

On v1.9.0, select **Install & Relaunch** in the alert or panel header. On v1.8.0, select **Update** to start the download and installation.

Cydeck rechecks the signed app and the installed version before replacing any files. The running copy stays alive until the new app confirms startup. If startup fails, Cydeck attempts to restore the previous bundle.

Install Cydeck in a writable Applications folder. An app running from the mounted DMG or a read-only location cannot replace itself. For older releases, upgrade once with Homebrew or install the signed DMG.

Hardware readings, process names and agent activity stay on the Mac. To disable automatic requests, right-click the menu bar item and uncheck **Check for and Download Updates Automatically**. **Check for Updates…** in the same menu prepares the latest release on demand. You still choose when to install it.

### Surfaces and controls

| Goal | Surface | Visible control | Result | Safety and accessibility |
|---|---|---|---|---|
| Watch load at a glance | Menu bar HUD | Toggle any of 5 metrics: `CPU`, `GPU`, `MEM`, `DISK`, `NET` | Turning all 5 off shows a live 16×16 Cyberdeck chip icon | Monochrome template when normal; alerts switch to inverted badges with pixel sparks, so the shape changes as well as the color |
| Check load without opening the panel | Liquid Glass X-Ray Overlay HUD | Hover the card | Card blooms in place (`0.5s`) and morphs into the Main Panel | `Increase Contrast` switches card and button borders to a full-opacity focus outline |
| See inside the Mac | Main Panel, `INTERNAL` | `INTERNAL` ↔ `IMPLANTS` toggle | Hardware cutaway of this Mac with live telemetry | |
| Check connected hardware | Main Panel, `IMPLANTS` (Ripperdoc Implants Bay) | `IMPLANTS` toggle, or click the chassis rear port bar | `0pt`-shift crossfade into the same 6 chamfered slots, plus `I / O MATRIX` and a shared hardware inspector | Zero-TCC detection: no privacy prompts |
| Find the process behind an overload | Process module, `SCAN` | `SCAN` tab | `#1` CPU/MEM culprit linked to the hardware overload badge | Badge carries a text label: `⚡ Culprit` / `⚡원인` |
| Follow an agent's processes | Process module, `TRACE` | `TRACE` tab, node inspector, `ThresholdStepper` | Per-agent process tree in a single-axis vertical view | Alert thresholds are clamped |
| Clean up leftovers from ended agent sessions | Process module, `ORPHAN` | `ORPHAN` tab, danger card | Orphaned background processes stay visible in a dedicated card | SIGTERM is sent only after explicit confirmation |
| Turn effects on or off | Full-panel CRT shader and Lo-Fi Synth SFX | CRT shader (optional), SFX on/off | CRT beam ignition and collapse, launch tearing burst, procedural stereo audio | `Reduce Motion` bypasses beam ignition/collapse and the launch tearing burst |
| Free GPU memory when idle | Every surface | Close or hide the surface | `SwiftalHostView` detaches and recreatable Metal resources drop to `0 bytes` | Verified across 100 open/close cycles |

#### Menu bar HUD

<p align="center">
  <img src="docs/assets/menubar-modes.png" alt="Cydeck menu bar HUD in Dark and Light mode, drawn with 1px pixel-art glyphs" width="760">
  <br>
  <sub>1px pixel-art menu bar HUD in Dark and Light mode.</sub>
</p>

- Integer-grid bitmap glyphs and a mini vertical strain gauge.
- Normal states use a monochrome template image. Pressure or overload adds a selective color break: cyan agent pulse, amber or crimson inverted alert badges with pixel sparks.

#### Overlay HUD

<p align="center">
  <img src="docs/assets/cydeck-overlay-en.png" alt="Cydeck Liquid Glass Overlay HUD states in English: X-Ray Card variants, Overdrive, Move Mode, High Contrast, and Minimal Strip" width="760">
  <br>
  <sub>Overlay HUD states: X-Ray Card variants, Overdrive, Move Mode, High Contrast, Minimal Strip.</sub>
</p>

- The Minimal HUD, the Liquid Glass X-Ray Overlay HUD, and the Bezelless Main Panel share one [Swiftal](https://github.com/oozoofrog/Swiftal) 0.22.0 pure-Metal component tree (`SwiftalMetalContext.shared()`).
- One transparent Swiftal `WindowGlass(.clear)` lens follows the bezel through CRT and HUD transitions. The desktop shows through the tint. Refraction samples only Cydeck’s own scene, without screen capture. Reduce Transparency and Increase Contrast restore an opaque background.
- On hover, the Mac schematic, spinning GPU fan, strain gauge, and metric cells move directly into their Main Panel slots with zero double-draw.

#### Main Panel: Internal and Implants Bay

<p align="center">
  <img src="docs/assets/cydeck-panel-en.png" alt="Cydeck v1.0.0 Internal mode: Mac mini M4 Pro hardware cutaway, live P/E-core telemetry, and process scanner" width="370">
  &nbsp;
  <img src="docs/assets/cydeck-implants-en.png" alt="Cydeck v1.0.0 Ripperdoc Implants Bay: 6 zero-TCC external hardware slots and I/O Matrix" width="370">
  <br>
  <sub>Left: <code>INTERNAL</code> on a Mac mini M4 Pro. Right: <code>IMPLANTS</code> in the same 6 slots.</sub>
</p>

- `INTERNAL` detects the form factor (`Mac mini`, `Mac Studio`, `MacBook Pro`, `MacBook Air`, `iMac`, `Mac Pro`) and draws the P-Core / E-Core CPU split, GPU + ANE, Unified Memory with a MEM↔SSD Swap trace, NVMe SSD MB/s, live AppleSMC Fan RPM, temperatures (°C), System Power (W), and active I/O port LEDs.
- `IMPLANTS` fills the slots `TB5 DOCK`, `OPTICS`, `AUDIO`, `STORAGE`, `LINK`, `UPLINK`.

#### Process module: `SCAN`, `TRACE`, `ORPHAN`

<p align="center">
  <img src="docs/assets/cydeck-processes.png" alt="Cydeck 3-tab Process module: SCAN top culprits, TRACE agent process tree and inspector, and ORPHAN danger card" width="760">
  <br>
  <sub><code>SCAN</code> top culprits, <code>TRACE</code> agent tree with inspector, <code>ORPHAN</code> danger card.</sub>
</p>

#### CRT, SFX, and GPU lifecycle

- The CRT shader is a Sony PVM-style staggered RGB phosphor slot mask. Beam ignition and collapse run on an interruptible GPU timeline.
- The SFX are synthesized asynchronously in stereo: 4-pole ladder filter, detuned analog saw/sub, tape saturation, dark dub chamber.
- Fan rotors, CRT effects, procedural loops, scrolling, and sparkline streams run on the GPU on a dedicated `.userInteractive` display-link thread: `0` animation layout passes and `0` main-thread animation timers.
- Animation is not shed at 100% CPU. `HighLoadPolicy` throttles only process-table scans, at 2s/4s/6s.

### Performance

`Cydeck` vs `Stats v3.1.4`. Standalone mutually-isolated 15-second measurements (`top`, `ps`, `footprint` at 1s intervals after warmup, Apple M4 Pro 12-core, macOS 27.2.1; measured on the Swiftal 0.6.0 engine immediately prior to the `AIStats → Cydeck` rename):

| Metric (15s standalone) | **Cydeck (Menu Bar Only, HUD OFF)** | **Stats v3.1.4 (Menu Bar Only)** | **Cydeck (X-Ray Metal HUD 30 FPS ON)** |
|---|---:|---:|---:|
| **CPU avg** *(1 core = 100%)* | **0.73%** | 4.21% | 5.05% |
| **CPU median** | **0.70%** | 3.80% | 5.00% |
| **Physical Footprint (`footprint`)** | **46 MB** | 74 MB | 160 MB *(~102 MB Metal surfaces)* |
| **Malloc Heap (Large + Small)** | **40 MB** | 60 MB | 46 MB |
| **Context Switches (CSW/s)** | **47.8 /s** | 286.5 /s | 900.9 /s |

*Scope limits: open-panel / open-popover peak comparison was not measured; post-rename `v1.0.0` was not re-benchmarked against `Stats` (the `v1.0.0` external device probe runs only while the Main Panel is exposed).*

## For coding agents

### Register

Choose one connection method per client. Your client can read local hardware metrics and information about your processes.

- **VS Code** — Install Cydeck in `/Applications`, then select **Add to VS Code** on the [setup page](https://oozoofrog.dev/cydeck/#connect). Review the local command before accepting.
- **Claude Desktop without the menu bar app** — Open the [Universal MCP bundle for macOS 14+](https://github.com/oozoofrog/cydeck/releases/download/v1.14.0/Cydeck-1.14.0-universal.mcpb) in Claude Desktop. The bundle contains the same Developer ID signed CLI as the DMG. The extension archive itself is unsigned. Install a new bundle to update this standalone copy. History requires the menu bar app.
- **Other stdio clients** — Set the command to `/Applications/Cydeck.app/Contents/MacOS/cydeck` and the arguments to `["mcp"]`. Adjust the path if you moved the app.

Homebrew also installs the CLI on your PATH. To register it from Terminal, run one of the following commands.

```sh
cydeck status                    # registration state for every agent
cydeck install claude-code       # or codex, antigravity, claude-desktop, cursor, all
cydeck uninstall codex
```

| Config edit | Behavior |
|---|---|
| Scope | Adds, updates, or removes only the `cydeck` entry in the agent's configuration |
| Claude Code, Codex | Through the agent's own registration command |
| Antigravity, Claude Desktop, Cursor | Byte-exact patch: only the bytes of the `cydeck` member in the JSON file change |
| Existing `cydeck` entry that Cydeck did not create | Never replaced unless you confirm that exact entry: `cydeck install <agent> --replace <fingerprint>` |
| Backup | A byte-exact backup of the configuration is written before every change |
| Data location | `$CYDECK_HOME`, or `~/Library/Application Support/Cydeck` by default (includes backups) |

Restart your client if needed and ask which process is using the most CPU. See the [tool list](#mcp-tools), [official MCP Registry](https://registry.modelcontextprotocol.io/v0.1/servers/io.github.oozoofrog%2Fcydeck/versions/latest) and [Glama listing](https://glama.ai/mcp/servers/oozoofrog/cydeck).

### Runtime and token budget

| Contract | Value |
|---|---|
| Response size | Each `tools/call` response is at most 4 KiB. The tool catalog is larger. |
| Repeated reads | Pass a returned cursor as `since` to get only the changes |
| Process scope | Current user's processes only (others need root) |
| Orphans | `get_orphan_processes` is read-only and never signals; termination happens in the app UI after explicit confirmation |
| External devices | `get_external_devices` uses zero-TCC APIs, so no privacy prompt |
| Waiting | `wait_for` replaces shell `sleep` loops, up to 55 s per call |
| History | `get_stats_history` needs the menu bar app running, since the app records it |

### MCP tools

| Tool | Parameters | Goal → output |
|---|---|---|
| `diagnose_system` | `purpose` (`slowdown`, `heavy_work`) | The Mac feels slow, or before a build/test/heavy job → likely cause (CPU, load average, memory pressure, thermal throttling, low disk, battery) and the busiest processes |
| `get_system_stats` | `since` | Current readings → CPU, GPU (utilization, renderer, tiler, GPU memory), memory with pressure and swap, disk, network, battery, thermal state; with `since`, delta changes |
| `get_top_processes` | `sort` (`cpu`, `memory`), `limit` | Rank processes → top processes by CPU or memory footprint, with PID, start token and readable parent PID |
| `find_processes` | `port`, `pid`, `name`, `path`, `match` (`exact`, `glob`), `argsContain`, `includeBaseline`, `probeFree`, `limit` | Look up by TCP listening port, pid, executable name or path → matches with a `startToken` that guards against pid reuse; `includeBaseline: true` adds the duration baseline of each row's job (up to 3) |
| `track_processes` | `action` (`start`, `status`, `stop`, `list`), `trackId`, `since`, `includeChildren`, `durationSeconds`, `intervalSeconds`, `spikeCpuPercent`, `sampleOnSpike` | Watch in the background for up to 2 hours → CPU and memory min/avg/max/last, lifetime peak footprint, restarts, child spawns per minute and per executable, CPU spikes with busiest threads and an optional `sample` capture; `baseline` gives the median, p90 and suggested timeout of past runs of the same job |
| `wait_for` | `condition`, `timeoutSeconds`, plus condition fields (`port`, `aboveGiB`, `belowPercent`, `trackId`, ...) | Wait (up to 55 s per call) for `cpu_idle`, `process_exit`, `memory_pressure_normal`, `process_started`, `disk_free_above` or `port_listening` instead of sleeping → on timeout, what is still busy |
| `get_environment` | `includeToolchain` | Describe the machine → macOS version, chip, RAM, cores, Xcode and Swift versions |
| `get_process_tree` | `sort` (`cpu`, `mem`, `disk`), `limit`, `format` | Rank agent subtrees, shared hosts and unattributed processes by CPU, footprint or disk I/O → ranked tree. Terminal equivalent: `cydeck tree --sort mem` |
| `get_simulator_usage` | none | Per booted simulator device → CPU (percent of one core), summed footprint and process count, keyed by its `launchd_sim` root PID, start token and boot time |
| `get_developer_storage` | none | Disk headroom → capacity and free space of the boot data volume and Finder-visible volumes, cached sizes of Xcode, SwiftPM and simulator folders, recent disk drain rate |
| `get_agent_sessions` | `origin`, `sort` (`cpu`, `memory`, `disk`), `calls`, `attribute`, `limit` | Live sessions → recent calls and CPU leaders by nearest agent process; `origin: true` adds CPU, memory or disk rankings and launch chains |
| `get_orphan_processes` | none | Leftovers → live processes an ended agent session left behind, such as a dev server started by a tool call. Never signals; terminate from the app UI after explicit confirmation |
| `get_stats_history` | `minutes`, `maxPoints` | Recent trend → last hour, recording state and recovery hints (recorded by the menu bar app) |
| `get_external_devices` | none | Connected hardware → 6 canonical implant slots (`dock`, `optics`, `audio`, `storage`, `link`, `uplink`) via zero-TCC IOKit, CoreGraphics, CoreAudio, and FileManager APIs |

### CLI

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
swift test --no-parallel          # unit tests and subprocess integration tests
scripts/bundle.sh                 # builds and installs /Applications/Cydeck.app
scripts/bundle.sh /tmp            # stages an independent /tmp/Cydeck.app
CYDECK_SIGN_IDENTITY=<SHA-1> scripts/bundle.sh
scripts/smoke-mcp.sh /Applications/Cydeck.app/Contents/MacOS/cydeck
```

Open `Package.swift` in Xcode to work with the macOS targets. The Swift smoke driver uses a private temporary directory to exercise the CLI and MCP server. With Accessibility access and a running app, `scripts/check-popover.swift com.oozoofrog.cydeck` checks the menu bar button and panel transition.

### Release assets

`scripts/release-dmg.sh` produces both the notarized DMG and a macOS MCPB containing the same signed Universal CLI. Attach both files when creating the GitHub release. The registry workflow checks the MCPB digest against GitHub and adds the corresponding package to the published metadata. A GitHub-only release can be registered later by running the workflow on its tag.

## License

MIT. See [LICENSE](LICENSE).
