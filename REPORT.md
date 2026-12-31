# Worker E report — v3 clean app foundation (`v3-clean`)

## Scope delivered

1. **Cleanup of H5GG app/UI dependencies**
   - Removed bundled H5GG HTML UI assets: `third_party/H5GG/Index.html`,
     `Index-en.html`, `Index-ja.html`, `initial.js`, `jquery.min.js`.
   - Removed H5GG HTML/overlay loopback routes and helpers from
     `engine/mcp_server.m` (`/ui`, `/ui/*`, `/h5gg`, `/h5gg/toggleMenu`,
     `handleOverlayRequest`, `kKREOverlayShimScript`,
     `KREMCPOverlayIndexHTML`, `loopbackBaseURL`, `KREMCPQueryValue`,
     `KREMCPReadResourceFile`, `KREMCPReadOverlayScript`,
     `KREMCPPeerIsLoopback`), and `KREH5GGHandlePrompt` from
     `engine/h5gg_engine.*` / `engine/mcp_server.h`.
   - Kept `engine/h5gg_engine.m` (JS API), `engine/engine_js.m` (persistent
     JSC brain), and H5GG JS docs (`third_party/H5GG/h5gg-js-doc*.js`, MIT).
   - Native SwiftUI Home/Settings/ProcessPicker kept; removed all "Phase"
     wording, "Off — Phase 2" overlay placeholders, and H5GG HTML references.
     Display name stays the placeholder `KRW Engine`; bundle ID unchanged.
2. **Core features retained**
   - Terminus KRW, KASLR/layout, allproc process list, attach, vm_map regions,
     pm_read/pm_write, write gate + self-test, scanner (I8..F64, first/next/
     nearby, tolerance, budgets), `getResults`/`getValue`/`setValue`/`editAll`,
     H5GG-compatible `h5gg.*` API, persistent JSC context, LAN MCP server
     (token auth, URL/token UI, log fsync), silent-audio keep-alive,
     settings, lightweight picker, atomic lock-free write gate, serialized
     exploit operations.
   - Added MCP `run_exploit` / `stop_exploit` (serialized, blocking; UI
     resyncs through `KREExploitDidChangeNotification`), `overlay_status`,
     `overlay_show`, `overlay_hide`, `overlay_update` (stubs). All 19 v2 tools
     remain (25 total).
3. **arm64e build (direct install)**
   - Xcode project target settings: `ARCHS = arm64e`, `VALID_ARCHS = arm64e`,
     `ONLY_ACTIVE_ARCH = NO`, `MARKETING_VERSION = 3.0.0`.
   - CI builds Release unsigned with `ARCHS=arm64e ONLY_ACTIVE_ARCH=NO
     VALID_ARCHS=arm64e`, then packages a two-slice executable
     (`arm64e` + `arm64e.x1`, CPU subtype 12 patched by
     `_tools/make_x1_slice.py` and `lipo -create`d, mirroring
     `shafuneko/jinsb` `tools/make_fat.sh`).
   - CI verifies with `lipo -info`, `lipo -archs`, and `_tools/verify_fat.py`
     (fat header + per-slice Mach-O header check) both before and after IPA
     packaging. `lipo -archs` + SHA256 are written to the job summary and
     release notes.
   - Release: pushes to `v3-clean` publish/update `v3-clean-latest` with
     `KRWEngine.ipa` + `KRWEngine.ipa.sha256` (pushes to `main` keep updating
     `main-latest`). `workflow_dispatch` / PRs build without publishing.
   - Kotlin: not used in this repo. ObjC/C + Swift compile for arm64e in CI.
4. **Floating System integration foundation (no implementation)**
   - `Floating/FloatingSystem.h/.m`: `FloatingSystemStart/Stop/Status/IsReady/
     StatusText`, `OverlayShow/Hide/Update`, `HUDSetData` — logging stubs
     returning "not installed".
   - `Floating/FloatingHUD.h/.m`: JS `hud.*` staging using host-tested
     `engine/hud_stage.c`; rate-limited logs; commit forwards counts to
     `HUDSetData`.
   - `engine/engine_js.m`: prelude exposes `hud.*` and `h5gg.hud.*`
     (`clear/rect/box/text/line/commit/ready/enable/startLoop/stopLoop/getSize`).
   - `engine/h5gg_engine.m`: dispatches `hud.*` commands; `krw.status()` includes
     `floating`.
   - MCP: `overlay_status` (status JSON), `overlay_show/hide/update` (stubs),
     `engine_status.overlay`; Settings/Home show Floating System status.
   - Design memos: `Floating/README.md` (contract, JS mapping, next steps) and
     `Floating/KRWAdapter.md` (`sources/krw` function list ↔ jinsb `Kernel.h`
     mapping, `krw_ext`/`sandbox_token`/`kpf` gap, single-session mixing
     policy, write-gate separation, port order).
5. **Docs & CI**
   - `README.md` rewritten for v3 clean app (architecture diagram, cleaned
     feature list, 25-tool MCP table, arm64e/arm64e.x1 direct-install steps,
     Floating integration next steps, limitations, credits).
   - `REPORT.md` (this file).
   - `_tools/clean_app_test.py` replaces `_tools/h5gg_ja_test.py`; checks H5GG
     UI removal, JS API/docs retention, Floating stubs, SwiftUI cleanup,
     project/CI wiring.
   - `_tools/validate_project.py` updated (3.0.0, arm64e settings, Floating
     sources, JS docs, forbidden HTML assets).
   - `_tools/mcp_client.py` updated for the 25-tool set + `overlay_status`.
   - `_tools/make_x1_slice.py`, `_tools/verify_fat.py` added.

## Verification

- Local (Windows, no Xcode/clang): Python static checks pass —
  `python _tools/clean_app_test.py` (0 failures),
  `python _tools/validate_project.py` (no missing/forbidden),
  `python _tools/check_balance.py` on edited ObjC files, plus synthetic
  Mach-O self-test for `verify_fat.py` / `make_x1_slice.py`.
- GitHub Actions `macos-latest` (`Build KRW Engine v3 clean IPA (arm64e)`):
  pm_walk / hud_stage / proc_util host tests, static checks, xcodebuild
  Release arm64e, two-slice packaging, `lipo -archs` + `verify_fat.py`,
  SHA256, artifact upload, Release `v3-clean-latest`.
- The exact CI run URL, IPA SHA256, and `lipo -archs` output from the latest
  green run are reported in the Worker E completion message and stored in the
  `v3-clean-latest` release notes / workflow summary.

## Not implemented / next stage

- No SpringBoard/app injection, pump/hook runtime, overlay window, HUD
  renderer, JS render loop, or live overlay/HUD MCP tools: waiting on Worker J's
  `shafuneko/jinsb` validation (see `Floating/README.md` next steps).
- Kernel adapter for jinsb (`Kernel.h` over active `sources/krw` session) and
  the `krw_ext` / `sandbox_token` / `kpf` port are design-only
  (`Floating/KRWAdapter.md`).
- Real-device validation of exploit on arm64e / arm64e.x1 slices, MCP
  `run_exploit`/`stop_exploit`, JSC `hud.*`, and direct-install signing of the
  two-slice IPA remain with the owner/device testing.
- Final app/repo name is undecided (placeholder `KRW Engine`,
  `com.shafuneko.krwengine`, repo `krw-engine-v2`, branch `v3-clean`).
