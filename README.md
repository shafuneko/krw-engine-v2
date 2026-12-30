# KRW Engine v2

Non-jailbreak iOS 27 external cheat engine (Phase 1 clean rebuild).

- **App name**: KRW Engine (`KRWEngine.app`)
- **Bundle ID**: `com.shafuneko.krwengine`
- **Version**: 2.0.0
- **Target**: iPhone 17 (iPhone18,3) / iOS 27.2.1 (24B156), arm64e, iOS 16.0+ deployment target
- **Approach**: [Terminus](https://github.com/Revealer-team/Terminus) kernel R/W. Target apps are **never injected**; all target access is external `pm_read`/`pm_write` through the 42-bit page-table walk and physical aperture.

> Phase 1 ships the native app, engine core, JS engine context, LAN MCP server, and build pipeline.
> The SpringBoard overlay (H5GG GlobalView-style icon + floating HTML menu + HUD) is **Phase 2** and is not installed in this build. Its settings are already present and persisted.

## What changed from v0.1–v0.6

The old app grew into a WKWebView-in-app shell with duplicated settings and debug buttons. v2 is a clean rebuild:

- **Native SwiftUI Home** is the only main screen. No in-app H5GG WKWebView page.
- **State-driven Home**: Idle → Running (KASLR → ANE → carrier → layout/self-test → ready) → Ready / Failed, with error text copy, re-exploit, stop/cleanup, and a collapsible log (copy/share/clear, `Documents/krw-engine.log`).
- **Settings contains engine settings only**: target process (manual picker only; no auto-attach), read-only/write opt-in, keep-alive, overlay Phase 2 preferences, LAN MCP, scripts, log saving, danger zone.
- **Engine core** reuses the proven Terminus/KRW sources, `pm_walk`, 42-bit pmap root candidates/tags, allproc process enumeration, `h5gg_engine` (I8..F64, search/next/nearby, tolerance, budgets), and adds a **persistent JavaScriptCore engine context** exposing `h5gg.*`.
- **MCP server** is JSON-RPC 2.0 over Streamable HTTP with per-launch token auth and the Phase 1 tool set. `eval_js`/`load_js` run in the JSC engine context (not a WebView).
- **Old overlay/HUD/WebView native code was removed from the Phase 1 build** (`ContentView.swift`, `EngineModel` old shell, `web_shell`, `hud_engine`, RemoteCall overlay actions). `hud_stage.c` is kept and host-tested for Phase 2.

## Safety model

- **Read-only is the default.** The global write gate starts closed on every launch, after every exploit run, after stop, and after background cleanup. `setValue`, `editAll`, `write_memory`, `set_value`, and any JS write are refused while closed.
- **Writes require explicit opt-in** in Settings → Memory → *Allow memory writes (opt-in)*. Enabling runs a write/readback self-test on KRW Engine's own marker through `pm_write`; if it fails, the gate stays closed. Every user-memory write also verifies by readback.
- **No injection into target processes.** The engine does not load dylibs, create threads, or install hooks in the target app. It only reads/writes through kernel R/W. (Phase 2's SpringBoard overlay uses RemoteCall only in SpringBoard, never in the game.)
- **MCP is authenticated** with a random 128-bit token each launch (`Authorization: Bearer <token>` or `X-API-Key: <token>`). Default ON (owner request; turn OFF in Settings); default port 8765. Tokens are shown/copied in Settings and are not written to the log file.
- **Loopback-only UI routes**: `/ui/*` and `/h5gg` are rejected unless the peer is 127.0.0.1/::1. They are a Phase 2 WebView foundation; Phase 1 content is static H5GG HTML + `h5gg.*` dispatch.

## Home

- **Idle**: big **Run Exploit** button. Exploit runs KASLR recovery (exact kernelcache via libgrabkernel2, cached after first run; network may be required on first run), ANE primitive, carrier setup, Mach-O kernel header check, live 42-bit layout resolution, and a `pm_read` self-test. Failures restore kernel state and show the error with Copy Error / Retry.
- **Running**: four-step stage list (KASLR, ANE, Carrier, Ready) with the current log detail. Keep the app in the foreground until it finishes.
- **Ready**: kernel slide/base, carrier (`socket` or `kernel R/W`), target process (manual selection result, with uid/gid/kaddr), keep-alive ON/OFF, overlay status (`Off — Phase 2`), MCP URL, **[Re-Exploit]** and **[Stop / Cleanup]**. Target process is chosen manually inline or in Settings.
- **Log**: latest 60 lines shown (800 lines kept in memory), Copy / Share / Clear, stored at `Documents/krw-engine.log` when logging is enabled.

## Settings (engine settings only)

1. **Target Process (manual only, lightweight picker)** — **auto-attach is removed**. Run Exploit and app launch never select or attach a process; there is no auto-attach toggle/logic and the last selection is never auto-attached. The picker opens with a **lightweight list only** (`pid/name/uid/gid/kaddr`, no bulk metadata, no vnode walk, no LSApplicationWorkspace/NSBundle calls). With **Fetch details on row tap (experimental)** ON (default), tapping one row opens a detail sheet that lazily resolves metadata for **that single process only** (ppid, executable path, app display name, bundle ID) and offers **Attach This Process**; if lookup fails/empty, Attach is still available. Turning that setting OFF gives a metadata-free fallback where tapping a row attaches directly. Cached details (max 256 rows) are shown inline and searchable; the last selection is only highlighted.
2. **Memory** — read-only default ON; write opt-in toggle runs the readback self-test.
3. **Background** — keep-alive (default ON): after a successful exploit, plays a silent `AVAudioSession` `.playback` + `.mixWithOthers` loop with `UIBackgroundModes audio`. When OFF, backgrounding stops the MCP server and deinitializes KRW.
4. **Overlay (Phase 2)** — floating icon ON/OFF, icon position, menu initial size. Stored now; no overlay code runs in Phase 1.
5. **MCP Server (LAN)** — ON/OFF (default ON; saved preference can turn it OFF), port (1024–65535, default 8765), connection URL, token display/copy. Home and logs show live MCP state.
6. **Scripts** — list / delete / import `.js` and `.html` in `Documents/scripts`.
7. **Logging** — save log ON/OFF (default ON), file path.
8. **Danger Zone** — Re-Exploit (stop → run), Stop / Cleanup.

## Engine core

- **Terminus/KRW** (`sources/kaslr`, `sources/krw`, `third_party/libgrabkernel2`, `third_party/partial`): unchanged from v0.6, including the **Xcode 26.6 / iOS 26.5 SDK `HOST_VM_INFO64` workaround**. Upstream Terminus asserts the iOS 27 SDK constants (`HOST_VM_INFO64_COUNT == 0x68`, `sizeof(vm_statistics64_data_t) == 0x1a0`); this repo's `krw_ane_read.m` / `krw_bulk.m` pass an explicit `0x1a0`-byte buffer and `0x68` count to `host_statistics64` instead of using SDK constants. Builds on `macos-latest` (Xcode 26.6 / iOS 26.5 SDK) against an iOS 27 kernel target.
- **Process memory** (`engine/engine_mem.m`): `proc → proc_ro → task → task->map (+0x28) → vm_map->pmap (+0x58) → pmap root (+0/+8)`, 16 KiB 3-level walk; 42-bit supports L1 masks `0x3f`/`0x07`, L2 32 MiB blocks, and 4-bit MTE tag preservation. Physical aperture ranges map target pages to kernel VA. pmap root candidates: stored root VA normalized for 42-bit tags (preserving low offset), raw root PA aperture alias (low offset kept), and 16 KiB-aligned root PA alias. Fails closed on invalid descriptors. `engine/pm_walk.c` hosts tests for these paths.
  - **vm_map regions** use the iOS 27 (xnu-13432) layout verified in the iPhone18,3 / 24B156 profile: `vm_map` header at `+0`, first-entry link at `+0`, `nentries` at `+0x28`, `pmap` at `+0x58`; `vm_map_entry` has `links.next` at `+0x8`, `start` at `+0x10`, `end` at `+0x18`, tagged object word at `+0x28` (low 2 bits: `3` = submap), and compacted flags at `+0x38` with protection bits `4..6`. This fixes the real-device `vm_map first entry pointer is invalid` failure from the old xnu-12377 offsets.
- **Process listing** (`engine/engine_process.m`, helpers in `engine/proc_util.c`, app metadata in `engine/app_info.m`): **lightweight snapshot** uses only allproc/PID-hash reads for pid, p_comm/p_name, uid/gid, kaddr. It excludes kernel_task (pid 0), invalid/empty names, and duplicate PIDs, caps at 2048, and logs phase start/done with elapsed ms, raw/unique/duplicates/invalid/shown counts plus `phys_footprint` via `KRELogFootprint`. No path, ppid, LSApplicationWorkspace, NSBundle, or proc_pidpath work happens when the picker opens.
  - **Lazy single-process details** (`KREProcessDetailsForProcess`): only a tapped row resolves ppid (calibrated `p_ppid`), executable path, and app info, cached for 60s with a 256-entry cap (failures cached too). Logs `[detail]` phase timings and footprint before/after.
  - **Executable path**: `proc_pidpath` is tried first (fast, canonical); when it fails (ZContainer/sandbox), `p_textvp` (`proc+0x538`) → `vnode.v_parent` (`+0xc0`) → `vnode.v_name` (`+0xb8`) is walked via kernel R/W by the host-tested `engine/vnode_walk.c` module: visited-set cycle detection, depth max 16 components, cumulative path max 1024 bytes, name max 256 bytes with NUL requirement, 8-byte pointer alignment checks, combined name+parent reads, and fail-closed empty-path fallback. App metadata is skipped when app-info is disabled.
  - **App metadata**: `LSApplicationWorkspace.defaultWorkspace.allApplications` runs **on the main thread only** (background callers hand off asynchronously with a 1.5 s bounded wait and nil fallback), at most once per 300s, capped at 512 proxies/512 mapped apps and ~256 KB of strings. Matching uses normalized paths (`/private` stripped), `.app`/Bundle/Application container prefixes, and unique executable basename. `NSBundle` Info.plist fallback is main-thread only, capped at 8 lookups. All calls are wrapped in `@try/@catch` with safe string bounds and nil fallback; app icons are not implemented.
  - **Name fields**: `p_comm` (17-byte executable name) is primary on iPhone18,3 / 24B156; `p_name` (33-byte mutable name) is fallback. Both fields are calibrated against the app's own libproc name at layout resolution (`p_comm = 0x55c`, `p_name = 0x56d` on this kernel; dynamic `self` name discovery remains as fallback). Name validation rejects empty leading bytes, non-printable ASCII, unterminated fields, and overlong fields before falling back (`engine/proc_util.c` host-tested).
  - **Credentials**: layout resolution calibrates `struct proc` `p_uid`/`p_gid` offsets by matching this process's own `getuid()`/`getgid()` pair; per-process reads use those direct fields first. If calibration was inconclusive, the reader falls back to `proc_ro (+0x18) → p_ucred (+0x30) → cr_uid (+0x18)` and `cr_gid = cr_groups[0] (+0x28)` (`cr_label` at ucred `+0x78` matches the verified 24B156 profile), then to the XNU `p_uid`/`p_gid` (`+0x28`/`+0x2c`) layout.
- **Layout** (`engine/demo_target.m`): resolves the live 42-bit Duo layout from the kernel's PID hash descriptor; no machine/build hardcoding.
- **H5GG engine** (`engine/h5gg_engine.m`): types I8/U8/I16/U16/I32/U32/I64/U64/F32/F64, exact or range `a~b`/`a～b`, float tolerance, `searchNumber` (first scan then refine), explicit `next`, `searchNearby`, `getValue`, `setValue`, `editAll`, `getResults`, `getResultsCount`, `clearResults`, `setFloatTolerance`, `getRangesList` (Mach-O header scan → segments/LC_ID_DYLIB), `getProcList`, `setTargetProc`, `getLocalScripts`. Scan budget default 16 MiB, max 256 MiB, 90 s limit, 200k candidate cap, 10k `getResults` page limit. Only writable regions are scanned; offsets are aligned to the value size.

## JavaScript engine context (`engine/engine_js.m`)

`eval_js` / `load_js` execute in a persistent `JSContext` serialized by a lock. Globals:

- `h5gg.*` — H5GG-compatible API (see above). `h5gg.require(7.9)` is satisfied (engine reports 7.9).
- `krw.status()`, `krw.lastError()`, `krw.call(cmd, args)`, `krw.setScanBudget(bytes)`, `krw.scanBudget()`, `krw.log(msg)`.
- `log(...)` / `console.log(...)` write to the app log. `alert/confirm/prompt` are non-blocking (logged).
- UI compatibility stubs (`setWindowRect`, `setWindowVisible`, etc.) are no-ops in Phase 1; `h5gg.hud.*` is Phase 2.
- Results: strings returned verbatim; other values JSON-serialized. Output limit is 2M characters (larger results are truncated with a marker). Errors include the JS exception message, line/column, and stack up to 64 KiB. The context persists across calls until Stop/Cleanup or a new exploit run resets it.

## LAN MCP server

- Enabled by default and can be toggled in Settings. Endpoint: `POST http://<LAN-IP>:<port>/mcp` (default 8765). `GET /` returns usage text; `GET /mcp` returns 405 (JSON responses only; no SSE stream required).
- Auth: `Authorization: Bearer <token>` or `X-API-Key: <token>`. Missing/wrong token → 401. Random token per launch.
- JSON-RPC 2.0: `initialize` (negotiates the client's `protocolVersion`, reports tools capability and server info), `notifications/*` → 204, `ping`, `tools/list`, `tools/call`. Errors: `-32700` parse, `-32600` invalid request, `-32601` method not found, `-32602` invalid params.
- Requests are handled sequentially on the accept thread. Max request body 8 MiB; max headers 64 KiB; read memory max 64 KiB; `get_logs` max 2000 lines; `get_results` max 10000 rows.
- In background with keep-alive ON the server remains alive. With keep-alive OFF, backgrounding stops the server and deinitializes KRW; returning to foreground restarts the server if the saved preference is ON.

### Tools (19)

| Tool | Arguments | Description |
| --- | --- | --- |
| `engine_status` | — | Phase/stage, KRW ready, kernel base/slide, carrier, attached pid/name/uid/gid/kaddr, write mode, scan budget/count, MCP state, summary/failure |
| `list_processes` | `{search?, pid?}` | Lightweight `[{pid, name, uid, gid, ppid, kaddr, path, pathSource, bundleIdentifier, displayName, nameSource}]` from allproc (kernel_task and invalid/duplicate PIDs excluded). Optional search filters lightweight fields; optional `pid` lazily resolves details for that ONE process only |
| `attach` | `{pid?, name?}` | Attach by pid or name (exact then case-insensitive; duplicate name requires pid). Records uid/gid/ppid/kaddr/path/bundle/display and clears scan results |
| `list_regions` | `{pid?}` | vm_map regions + Mach-O modules `{pid, regions:[...], modules:[...]}` |
| `read_memory` | `{addr, length, pid?}` | Hex + ASCII dump (1..65536 bytes) |
| `write_memory` | `{addr, hexdata, pid?}` | Write bytes with readback verification; refused while read-only |
| `get_value` | `{addr, type, pid?}` | Typed value read (I8..F64) |
| `set_value` | `{addr, type, value, pid?}` | Typed write with readback; refused while read-only |
| `scan_number` | `{value, type, start?, end?, maxBytes?, mode?}` | H5GG search. `mode=auto` (default): first call scans, later calls refine; `new` clears then scans; `next` forces a refine. Returns `{count, truncated, firstScan, bytesScanned, pagesRead, pagesSkipped, regions, type, value, ...}` |
| `get_results` | `{count?, offset?}` | Current candidates `[{address, value, type}]` |
| `clear_results` | — | Clear candidates (next `scan_number` starts fresh) |
| `eval_js` | `{code}` | Run JS in the JSC engine context (`h5gg.*`, `krw.*`); returns large results/full errors |
| `load_js` | `{code?, url?, name?}` | Fetch (http/https/file, up to 8 MiB) and evaluate JS; optional save to `Documents/scripts` |
| `load_html` | `{html?, url?, name?}` | Store HTML (default `modmenu.html`) in `Documents/scripts` for the Phase 2 overlay; returns saved path and loopback `/ui/script?name=...` URL when the server is running |
| `save_script` | `{name, code}` | Save `.js`/`.html` to `Documents/scripts` |
| `list_scripts` | — | `[{name, size, modified}]` (`.js`/`.html`) |
| `read_script` | `{name}` | Return script text |
| `delete_script` | `{name}` | Delete script |
| `get_logs` | `{tail?}` | Recent log lines (default 200, max 2000) |

Example:

```sh
URL="http://<iphone-ip>:8765/mcp"
TOKEN="<token shown in Settings>"
curl -sS -H "Authorization: Bearer $TOKEN" -H 'Content-Type: application/json' \
  -d '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-06-18","capabilities":{},"clientInfo":{"name":"curl","version":"1"}}}' \
  "$URL"
curl -sS -H "Authorization: Bearer $TOKEN" -H 'Content-Type: application/json' \
  -d '{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"eval_js","arguments":{"code":"h5gg.require(7.9) + \" \" + JSON.stringify(h5gg.getProcList(\"\"))"}}}' \
  "$URL"
```

### Phase 2 foundation routes (loopback only)

- `GET /ui`, `/ui/index.html` — bundled H5GG `Index.html` with inlined jQuery and a synchronous-XHR `h5gg` shim.
- `GET /ui/assets/<name>` — whitelisted bundled/Documents/www static files.
- `GET /ui/script?name=<file>` — `Documents/scripts` (or www/Documents) `.js`/`.html`.
- `POST /h5gg` — JSON `{cmd, args}` dispatched through `KREH5GGDispatchCommand` (`h5gg.*`, `krw.status`).
- `GET /h5gg/toggleMenu` — 501 until Phase 2.
- No overlay window, WebView, SpringBoard window, or HUD is created in Phase 1.

## Scripts and files

- `Documents/scripts` — imported/saved `.js` / `.html`; also managed from Settings and MCP.
- `Documents/krw-engine.log` — log file (when saving is ON).
- `Documents/www` — optional overrides for `/ui/assets`.
- App sandbox has `UIFileSharingEnabled` + `LSSupportsOpeningDocumentsInPlace` so Files can inspect scripts/logs.

## Project layout

```
app/                     SwiftUI app (KRWEngineApp, EngineModel, HomeView, SettingsView, ProcessPickerView, Theme), Info.plist, assets, bridging header
engine/                  ObjC/C engine: bridge, log, pm read/write, process list, h5gg, JSC context, MCP server, pm_walk, hud_stage, demo_target
sources/kaslr/           Terminus KASLR/kernel layout resolution
sources/krw/             Terminus kernel R/W + ANE/socket carriers
third_party/H5GG/        H5GG HTML/JS assets + JS docs + MIT license (not native-compiled)
third_party/libgrabkernel2/  exact kernelcache fetch/cache (MIT)
third_party/partial/     kernelcache partial parsing (MIT)
resources/               12 HWX templates bundled into the app
_tools/                  Xcode project generator, static checks, host tests, MCP client
```

## Build & CI

Workflow: `.github/workflows/build.yml` — on push to `main`, pull requests, and manual dispatch.

1. `macos-latest`, Xcode 26.6 / iOS 26.5 SDK. Shows Xcode/SDK versions and project schemes.
2. Host tests **before** the Xcode build:
   - `clang -std=c11 -Wall -Wextra -Iengine engine/pm_walk.c _tools/pm_walk_test.c`
   - `clang -std=c11 -Wall -Wextra -Iengine engine/hud_stage.c _tools/hud_stage_test.c`
   - `clang -std=c11 -Wall -Wextra -Iengine engine/proc_util.c _tools/proc_util_test.c` (name validation + search filter)
   - `clang -std=c11 -Wall -Wextra -Iengine engine/vnode_walk.c _tools/vnode_walk_test.c` (vnode cycle/depth/path/name bounds, invalid pointers/reads, boundary paths)
3. `xcodebuild` Release, `iphoneos`, generic iOS device, code signing disabled, `ARCHS=arm64e`.
4. Packages unsigned `KRWEngine.ipa`, verifies `com.shafuneko.krwengine` / version `2.0.0` / `KRW Engine`, checks 12 `.hwx` templates and H5GG assets, computes SHA256, uploads artifact `KRWEngine-ipa`, and on `main` publishes/updates GitHub Release `main-latest` with `KRWEngine.ipa` + `KRWEngine.ipa.sha256`.
5. Run URL, Release URL, and SHA256 are reported in the workflow summary and release notes.

Local project generation (if you change file lists): `python _tools/gen_xcodeproj.py` then `python _tools/validate_project.py`.

## Known limitations / unverified on real hardware

- **No real-device test was possible in this build environment** (Windows, no Xcode/iOS device). Compilation and host unit tests are verified in GitHub Actions; all on-device behavior below remains unverified.
- Terminus exploit on iPhone 18,3 / 24B156: upstream supports iOS 27 ANE/socket primitives and v0.6 logs showed success on the target device family, but the v2 rebuild's actual runtime must be validated by the owner. First run may need network for the exact kernelcache; a reboot is recommended between failed exploit attempts.
- Process-memory walk, allproc listing, region/module listing, scanner timing/budgets, and 42-bit MTE/tag paths on the real kernel: host mocks pass; real-device results were not checked in Phase 1.
- The vm_map region layout fix follows the verified 24B156 xnu-13432 layout and reference live dumps; it compiled and passed host checks, but the real-device `list_regions`/`read_memory` re-test still needs to be run by the owner.
- Process-list uid/gid/kaddr and p_comm/p_name fallback: both the `p_comm 0x55c`/`p_name 0x56d` calibration and the ucred offsets (`p_ucred 0x30`, `cr_uid 0x18`, `cr_gid 0x28`) are from the iPhone18,3 / 24B156 profile and XNU layout; the host tests cover validation/search logic only, so live-device verification is still required.
- Auto-attach is intentionally absent; do not reintroduce automatic selection. Process selection is manual only.
- The picker was redesigned after a real-device respring when opening the old bulk-metadata picker: default is now a lightweight list with per-row lazy details, main-thread-only bounded LSApplicationWorkspace/NSBundle, vnode depth 16/path 1024, bounded caches, and phase/footprint logs. Real-device verification of this OOM/jetsam-focused redesign is still pending; app icons are not shown.
- Keep-alive silent audio in background, MCP server continuity over Wi-Fi, iOS Local Network permission prompt, background watchdog/thermal/battery behavior: unverified.
- MCP defaults to ON after the owner's real-device request; the token is random per launch and required for all `/mcp` requests. The Home Ready card/Settings/keepalive logs show the live MCP state (`mcp=1` / URL or OFF).
- Real MCP client connectivity (curl/Python/Claude etc.) over LAN: the JSON-RPC handler is compiled, but no live device run was performed. `_tools/mcp_client.py` is provided for owner validation.
- `eval_js` JSC bridging, result limits, and exception formatting: unverified on device. Persistent context is serialized by a lock; scripts that loop forever will block MCP calls.
- H5GG overlay/HTML menu, HUD, SpringBoard injection, RemoteCall layout resolution, Phase 2 routes `/ui` content rendering: intentionally not shipped/implemented in Phase 1. `load_html` only stores HTML for Phase 2; it does not run HTML/DOM.
- The H5GG module list reads Mach-O headers from vm_map regions; images that exist only inside the dyld shared cache may not appear as separate modules.
- `load_html` is storage-only in Phase 1; use `load_js`/`eval_js` for engine JavaScript.
- `hud_stage` is host-tested only and not wired to any renderer in Phase 1.

## Phase 2 (not in this build)

- SpringBoard injected GlobalView-style overlay (pending `krw-tweak-poc` results): 56×56 right-center floating icon, tap opens/closes floating H5GG HTML mod menu, long-press confirm (Respring / End overlay / Cancel), touch-through HUD/ESP, `h5gg.*` / `h5gg.hud.*`, `hud_*` MCP tools.
- Overlay status and Phase 2 preference application.
- RemoteCall (`duo_milestone.m`, `duo_worker_io.m`, `hud_stage.c`) is intentionally not compiled in Phase 1; the old verified implementations remain in the `shafuneko/krw-engine` history and will be ported after the PoC decides the injection method.

### Backlog after Phase 1 core (not implemented)

- **MCP computer-use tools** (owner proposal): `screenshot` (base64 PNG image content via a SpringBoard RemoteCall/private capture path or self-app+overlay composition), `tap(x,y)` / `swipe(x1,y1,x2,y2,ms)` / `long_press` (HID event injection, e.g. IOHIDEventSystemClientDispatchEvent from the app or SpringBoard RemoteCall; entitlement considerations), `type_text`, `press_home`, `launch_app(bundle_id)`, and `screen_size`. These require the Phase 2 RemoteCall/SpringBoard infrastructure, should be gated by an MCP setting default OFF under token auth, and are intentionally left for the next stage.
- **Overlay autoclicker + tap-injection validation** (owner proposal): movable small overlay button on the SpringBoard overlay; long-press starts/stops clicking; while running the button window becomes touch-through (`userInteractionEnabled=NO` / ignores hit-testing) so HID taps reach the app underneath; stop handle and MCP tools `autoclicker_start {x,y,w,h,rate_ms,jitter_ms?,hold_ms?}`, `autoclicker_stop`, `autoclicker_status`. Randomize coordinates within the button rect, jitter the average rate by ±10–20%, randomize hold time 30–60 ms, and insert occasional short pauses; keep it a generic engine feature (no per-game code). Candidate injection paths: device-local `IOHIDEventCreateDigitizerEvent` + `IOHIDEventSystemClientDispatchEvent` from the app (with HID/backboard entitlements such as `com.apple.private.hid.client.event-dispatch`, `com.apple.private.hid.client.event-filter`, `com.apple.backboard.client`, etc., potentially added to the app's cs_blob via kernel R/W or executed through SpringBoard RemoteCall), or PC-dependent USB/XCUITest/WDA/pymobiledevice3. Reference designs: `xuan32546/IOS13-SimulateTouch` (ZXTouch), `miaoxu35-sudo/iOS-AutoClicker-Pro`, `DYY-Studio/iOS-SimpleAutoClicker`, `Gladimore/TouchSynth`.

## Licenses / credits

- KRW Engine v2: GPL-3.0 (see `LICENSE.txt`), derived from Terminus and the KRW Engine v0.x codebase.
- [Terminus](https://github.com/Revealer-team/Terminus) / KRW: GPL-3.0 upstream credits retained in `sources/`.
- [libgrabkernel2](https://github.com/alfiecg24/libgrabkernel2) (MIT), [partial](https://github.com/dhinakg/partial) (MIT): see `third_party/`.
- [H5GG](https://github.com/H5GG/H5GG) HTML/JS assets and JS API docs: MIT, Copyright (c) 2023 RootHide; see `third_party/H5GG/LICENSE`.
