# Cydeck — Agent Working Guide

Cydeck (`Cydeck.app`, `CydeckMenu`, `cydeck`, `CydeckCore`) is a pure-Swift macOS hardware monitor, X-Ray Metal HUD, and `<4 KiB` local MCP server for AI coding agents.

## Graphics & UI Context (Read Before UI/Graphics Work)

- **Architecture & component map**: `docs/design/GRAPHICS_CONTEXT.md`
- **Machine-readable design tokens**: `docs/design/tokens.json` (canonical source: `Sources/CydeckMenu/Theme.swift`)
- **Authoritative rendering ADR**: `docs/adr/0014-swiftal-pure-metal-and-gpu-motion.md` (supersedes ADR 0002 and ADR 0003)
- **Visual mockups & icon reference**: `docs/design/mockups/cydeck-seamless-flow.html` (selected Concept B full-flow interactive prototype), `docs/design/mockups/cydeck-seamless-flow.png`, `docs/design/mockups/implants-concepts.html`, `docs/design/mockups/cyberpsychosis-vfx-studio.html`, `docs/design/CYBERPSYCHOSIS_VFX_CATALOG.md`, `Resources/AppIcon.png`, `scripts/make-icon.swift`

## Non-Negotiable UI/Graphics Invariants

1. **Pure Swiftal 0.6.0 Metal**: All Main Panel and Overlay HUD UI renders inside `SwiftalHostView` with `SwiftalMetalContext.shared()`. Do not reintroduce SwiftUI panels or offscreen widget image caches.
2. **Zero-layout GPU motion**: Fan rotors, CRT effects, procedural loops, scrolling, and sparkline streams run on the GPU with `0` animation-induced layout passes and `0` main-thread animation timers.
3. **No animation shedding at 100% CPU**: `HighLoadPolicy` throttles only process-table scans; never disable or degrade animations for CPU load. Respect visibility/occlusion, sleep, and `Reduce Motion`.
4. **0-byte hidden-host GPU retention**: Closing or hiding any host must detach its `SwiftalHostView` and release recreatable Metal resources to `0 bytes`.
5. **Single shared-component implementation**: Keep HUD, Main Panel, and hover morph visuals unified in `Sources/CydeckMenu/SwiftalSharedComponents.swift`, `OverlayHost.swift`, and `SwiftalMorphOverlay.swift`.
6. **EN/KO parity**: Keep `Sources/CydeckMenu/Resources/en.lproj/Localizable.strings` and `ko.lproj/Localizable.strings` key-identical and non-clipping at both `320pt` and `380pt`.

## Build & Verification

- Submit videos that need user review to the RemoteDebug review inbox with `remotedebug_review_request`. Reuse the same `source_bot` and `item_id` for revisions of the same video.
- For each Paseo review, including every revision, run `python3 scripts/review-notify.py` and pass its JSON object as `notify` to `remotedebug_review_request`. The MCP server can lack the shell's session environment. Confirm Paseo push in `deliveryGuidance`. If a review has no push target, use its revision-specific `rd review-wait` and forward the decision once to the originating session with `paseo send --behavior queue --no-wait`. Never poll or resubmit just to register a listener.
- Use `eyebuild` and `/Volumes/InternalFast/build/cydeck/...` for builds and tests.
- Run graphics/UI regression suite:
  `eyebuild lock "unit" -- swift test --build-path /Volumes/InternalFast/build/cydeck/unit --filter 'CydeckMenuTests\.(CRTTransitionTests|CyberStrainTests|HighLoadResponsivenessTests|LocalizationTests|MacAnatomyAndCRTHostTests|MenuBarPresentationTests|OverlayHUDTests|PanelLifecycleTests|PanelTests|ProcessModuleTests)'`

## Release Trigger (`ship`)

When the user says **`ship`** (optionally with a version like `ship v0.12.0`), execute the full release pipeline end-to-end without re-asking:

1. **Pre-flight**: Verify clean target diff (leave pre-existing unrelated untracked/dirty files untouched) and pass Core (`ToolCatalogTests|ExternalDevicesTests|ResponseBudgetTests`) + Menu regression tests.
2. **Version bump**: Increment version (default next patch for fixes, next minor for features) and `CFBundleVersion` (+1) across `Resources/Info.plist`, `Sources/CydeckCore/MCPServer.swift` (`CydeckVersion.current`), `README.md`, `docs/index.html`, and `server.json`, then commit locally.
3. **Push & tag**: `git push origin main`, create annotated tag `v<ver>`, and `git push origin v<ver>`.
4. **Universal signed & double-notarized DMG**: Run `scripts/release-dmg.sh v<ver> /Volumes/InternalFast/build/cydeck/release-v<ver>` (arm64 + x86_64 Universal build, Developer ID inside-out sign, notarize+staple `.app`, package/sign/notarize+staple `.dmg`, `spctl` + `syspolicy_check` verification, record SHA-256).
5. **GitHub Release**: Run `scripts/publish-release.sh v<ver> /Volumes/InternalFast/build/cydeck/release-v<ver> <notes-file>` to publish the DMG, MCPB and `cydeck-update.json` together and notify the local release server.
6. **Homebrew Tap & local verify**: Update `oozoofrog/homebrew-tap` `Casks/cydeck.rb` (`version` + `sha256`), push tap, run `brew update && brew upgrade --cask oozoofrog/tap/cydeck` (or `reinstall`), launch `/Applications/Cydeck.app`, and verify running PID + `cydeck version`.
