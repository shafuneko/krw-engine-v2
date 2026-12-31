# KRW Engine v3 — clean app foundation

Non-jailbreak iOS 27 cheat-engine app and LAN MCP server. This is the
**v3 clean-app** iteration: one native app with its own SwiftUI UI, an in-app
JavaScriptCore brain exposing the H5GG-compatible JS API, Terminus kernel R/W,
the proven process-memory/scanning engine, and the LAN MCP server. The H5GG
HTML UI / standalone-app / GlobalView model is removed; the **Floating
System** (jinsb-style overlay/HUD/injection) is a documented module boundary
with no-op stubs until Worker J's `shafuneko/jinsb` validation is integrated.

- **App name (placeholder until the final name is chosen)**: KRW Engine (`KRWEngine.app`)
- **Bundle ID**: `com.shafuneko.krwengine`
- **Version**: 3.0.0 (build label `v3-clean`)
- **Target**: iPhone 17 (iPhone18,3) / iOS 27.2.1 (24B156), non-jailbroken, iOS 16.0+ deployment target
- **Architectures**: `arm64e` + `arm64e.x1` (two-slice executable for direct install; see [arm64e](#arm64e--arm64ex1-build-and-direct-install))
- **Approach**: [Terminus](https://github.com/Revealer-team/Terminus) kernel R/W. Target apps are **never injected**; all target access is external `pm_read`/`pm_write` through the 42-bit page-table walk and physical aperture. (The future Floating System injection is a separate, opt-in backend; nothing is injected today.)
- **Install**: direct IPA install with a signing tool that preserves arm64e / arm64e.x1. **LiveContainer is not supported** (it strips arm64e / does not support the jinsb path).
- **Branch / Release**: `v3-clean` → Release `v3-clean-latest` (IPA + SHA256)

## Architecture

```
┌──────────────────────────── KRWEngine.app (self UI, arm64e + arm64e.x1) ────────────────────────────┐
│  SwiftUI: HomeView · SettingsView · ProcessPickerView · Theme          (no WebView, no H5GG HTML)   │
│  EngineModel: exploit state, write gate, silent-audio keep-alive, MCP UI, Floating status/prefs     │
│                                                                                                      │
│  ┌──────────────────────── engine/ (ObjC/C) ─────────────────────────┐   ┌── Floating/ (stub) ───┐  │
│  │ engine_bridge   exploit flow, session state, attach, hex helpers  │   │ FloatingSystem.h/.m   │  │
│  │ engine_mem      pm_read / pm_write / regions / write gate         │   │  FloatingSystemStart  │  │
│  │ engine_process  allproc snapshot (lightweight picker)             │   │  FloatingSystemStatus │  │
│  │ demo_target     live 42-bit layout + PID-hash proc resolution     │   │  OverlayShow/Hide/    │  │
│  │ h5gg_engine     H5GG-compatible h5gg.* + hud.* API                │   │  Update, HUDSetData   │  │
│  │ engine_js       persistent JSC context (h5gg.*, krw.*, hud.*)     │   │ FloatingHUD.h/.m      │  │
│  │ mcp_server      LAN MCP (JSON-RPC 2.0, Bearer token)              │   │  hud.* staging/log    │  │
│  │ pm_walk         host-tested 42-bit page-table walk                │   │ (no injection/window) │  │
│  │ hud_stage       host-tested HUD primitive staging                 │   └───────────────────────┘  │
│  └───────────────────────────────────────────────────────────────────┘                              │
│  sources/kaslr · sources/krw (Terminus: KASLR, ANE/socket carriers) · third_party/libgrabkernel2 · partial │
│  resources/*.hwx (12 templates) · third_party/H5GG/h5gg-js-doc*.js (JS API docs only)               │
└──────────────────────────────────────────────────────────────────────────────────────────────────────┘
            ▲ LAN MCP (HTTP :8765, Bearer token)                      ▲ future: jinsb Inject/Pump/Hook/
            │  agents / scripts (eval_js, scan, read/write, …)         │ Bridge/RLTweak → real overlay/HUD
```

## What changed from v2

- **H5GG HTML UI / standalone-app model removed**: `Index.html`, `Index-en.html`,
  `Index-ja.html`, `initial.js`, `jquery.min.js` are no longer vendored or
  bundled. The loopback `/ui`, `/ui/*`, `/h5gg`, `/h5gg/toggleMenu` routes,
  the H5GG HTML injection shim (`kKREOverlayShimScript`), the overlay index
  builder, the `handleOverlayRequest` handler, `loopbackBaseURL`, and
  `KREH5GGHandlePrompt` were deleted from `engine/mcp_server.m` /
  `engine/h5gg_engine.*`. `_tools/h5gg_ja_test.py` was replaced by
  `_tools/clean_app_test.py`.
- **JS brain kept**: `engine/h5gg_engine.m` (H5GG-compatible JS API),
  `engine/engine_js.m` (persistent JSC context with `h5gg.*`, `krw.*`, and now
  `hud.*` / `h5gg.hud.*`), and the H5GG JavaScript API docs
  (`third_party/H5GG/h5gg-js-doc*.js`, MIT) remain.
- **Own SwiftUI UI kept**: native Home/Settings/ProcessPicker, same state-driven
  Home; no WebView, no standalone H5GG UI, no debug/verification buttons, no
  "Phase" wording in the UI.
- **Floating System boundary added** (`Floating/`): `FloatingSystemStart/Stop/Status`,
  `OverlayShow/Hide/Update`, `HUDSetData` stubs + `hud.*` JS staging API +
  design memos (`Floating/README.md`, `Floating/KRWAdapter.md`). No SpringBoard
  injection or overlay window is implemented in this build.
- **MCP**: all v2 tools retained, plus `run_exploit`, `stop_exploit`,
  `overlay_status`, `overlay_show`, `overlay_hide`, `overlay_update`. `engine_status`
  now reports `"overlay": FloatingSystemStatus()`. `load_html` is storage-only
  (no loopback URL). `_tools/mcp_client.py` updated for the 26-tool set
  (`write_gate` added with the portable MCP dispatch; see `PORTING.md`).
- **arm64e + arm64e.x1 unsigned IPA**: Xcode project sets `ARCHS=arm64e`,
  `VALID_ARCHS=arm64e`, `ONLY_ACTIVE_ARCH=NO`; CI builds thin `arm64e`, derives
  the `arm64e.x1` slice (Mach-O CPU subtype 12) like jinsb's `tools/make_fat.sh`,
  `lipo -create`s both, and verifies with `lipo -archs` + `_tools/verify_fat.py`.
  CI publishes Release `v3-clean-latest` on pushes to `v3-clean`
  (`main-latest` on `main`).
- **Version bump**: 2.0.0 → 3.0.0 (bundle ID and display-name placeholder unchanged).

## Core features retained from v2

- **Terminus KRW** kernel R/W (`sources/kaslr`, `sources/krw`,
  `third_party/libgrabkernel2`, `third_party/partial`), KASLR recovery, ANE /
  socket carriers, live 42-bit layout resolution, `pm_read` self-test.
- **Process list**: allproc snapshot (PID-hash fallback), lightweight fields
  only (`pid`, `name`, `uid`, `gid`, `kaddr`, `nameSource`), no auto-attach,
  no metadata enrichment, tap-to-attach picker, 2048 cap, validation/dedupe.
- **Memory**: `pm_read` / `pm_write` (write gate, readback verified), vm_map
  regions and Mach-O modules.
- **Scanner / H5GG engine**: types I8/U8/I16/U16/I32/U32/I64/U64/F32/F64, exact
  or range `a~b` / `a～b`, float tolerance, first scan / next / nearby,
  `getResults` / `getResultsCount` / `clearResults`, `getValue` / `setValue` /
  `editAll` (write gate), `getRangesList`, `getProcList`, `setTargetProc`,
  `getLocalScripts`, scan budgets (16 MiB default, 256 MiB max), 90 s limit,
  200k candidate cap, 10k page limit.
- **In-app JSC brain**: persistent `JSContext` serialized by a lock; `h5gg.*`
  (H5GG-compatible, `h5gg.require(7.9)`), `krw.*`, `hud.*` / `h5gg.hud.*`,
  `log`/`console.*`, non-blocking `alert/confirm/prompt`; 2M-char output cap,
  full JS errors with line/column/stack up to 64 KiB; context reset on
  Stop/Cleanup and new exploit run.
- **LAN MCP server**: JSON-RPC 2.0 over Streamable HTTP, per-launch random
  Bearer token (`Authorization: Bearer` or `X-API-Key`), default ON, port 8765
  (1024–65535), shown in Home/Settings (token never logged), 8 MiB body limit,
  sequential request handling on the accept thread.
- **Keep-alive**: silent `AVAudioSession` playback loop + `UIBackgroundModes
  audio`; when OFF, backgrounding stops MCP and deinitializes KRW.
- **Settings**: keep-alive, MCP (on/off/port/URL/token), logging, scripts,
  Floating System preferences (stored for later), danger zone.
- **Logging**: in-memory tail (800 lines) + `Documents/krw-engine.log` with
  fsync, live updates to the UI, copy/share/clear.
- **Safety internals**: global write gate is an atomic `_Atomic BOOL` (closed
  by default, after every exploit run, after stop, after background cleanup);
  the write opt-in runs a pm write/readback self-test on the app's own marker;
  `KRESetWriteAccess`/`KREWriteAccessEnabled` are lock-free; exploit run/stop
  operations are serialized with an atomic compare-exchange guard so the kernel
  session cannot be opened/closed concurrently (UI vs MCP).

## Safety model

- **Read-only is the default.** `setValue`, `editAll`, `write_memory`,
  `set_value`, and any JS write are refused while the write gate is closed.
- **Writes require explicit opt-in** in Settings → Memory → *Allow memory writes
  (opt-in)*. Enabling runs a write/readback self-test on KRW Engine's own
  marker through `pm_write`; if it fails, the gate stays closed. Every
  user-memory write also verifies by readback.
- **No injection into target processes.** The engine does not load dylibs,
  create threads, or install hooks in the target app. It only reads/writes
  through kernel R/W. The Floating System stub does not inject into
  SpringBoard either (future backend will be separately opt-in).
- **MCP is authenticated** with a random 128-bit token each launch
  (`Authorization: Bearer <token>` or `X-API-Key: <token>`). Default ON; tokens
  are shown/copied in Settings and are not written to the log file.
- **No unauthenticated HTTP content routes.** The old loopback `/ui/*` and
  `/h5gg` endpoints are gone; only `POST /mcp` (token), `GET /` (plain usage
  text, token required), `GET /mcp` (405), and `OPTIONS` exist.
- **Exploit operations are serialized**: `KRERunExploit` / `KREStopExploit`
  refuse a second concurrent call (UI or MCP); `EngineModel` re-syncs from
  `KREExploitDidChangeNotification` after MCP-triggered runs/stops.

## Home

- **Idle**: big **Run Exploit** button. Exploit runs KASLR recovery (exact
  kernelcache via libgrabkernel2, cached after first run; network may be
  required on first run), ANE primitive, carrier setup, Mach-O kernel header
  check, live 42-bit layout resolution, and a `pm_read` self-test. Failures
  restore kernel state and show the error with Copy Error / Retry.
- **Running**: four-step stage list (KASLR, ANE, Carrier, Ready) with the
  current log detail. Keep the app in the foreground until it finishes.
- **Ready**: kernel slide/base, carrier (`socket` or `kernel R/W`), target
  process (manual selection result with uid/gid/kaddr; picker is a
  NavigationLink), keep-alive ON/OFF, Floating System status
  (`Not installed (stub)`), MCP URL, **[Re-Exploit]** and **[Stop / Cleanup]**.
- **Log**: latest 60 lines shown (800 lines kept in memory), Copy / Share /
  Clear, stored at `Documents/krw-engine.log` when logging is enabled.

## Settings

1. **Target Process (manual only, lightweight picker)** — auto-attach removed.
   The picker lists `pid`, `name`, `uid`, `gid`, kernel `kaddr`, and
   `nameSource`; search covers those fields and tapping a row attaches
   immediately. Path/app metadata enrichment remains removed (OOM-safe).
2. **Memory** — read-only default ON; write opt-in toggle runs the readback
   self-test.
3. **Background** — keep-alive (default ON): silent `AVAudioSession` playback
   loop with `UIBackgroundModes audio`. When OFF, backgrounding stops the MCP
   server and deinitializes KRW.
4. **Floating System** — stored preferences for the future backend: show
   floating icon, icon position, menu initial size, backend status
   (`Not installed (stub)`). No injection/overlay/HUD rendering runs.
5. **MCP Server (LAN)** — ON/OFF (default ON), port (1024–65535, default 8765),
   connection URL, token display/copy, live server status.
6. **Scripts** — list / delete / import `.js` and `.html` in
   `Documents/scripts` (JS runs in the JSC brain; HTML is storage only).
7. **Logging** — save log ON/OFF (default ON), file path.
8. **Danger Zone** — Re-Exploit (stop → run), Stop / Cleanup.
9. **About** — app version, engine version, build label `v3-clean`.

## Engine core

- **Terminus/KRW** (`sources/kaslr`, `sources/krw`, `third_party/libgrabkernel2`,
  `third_party/partial`): same sources as v2, including the **Xcode 26.6 /
  iOS 26.5 SDK `HOST_VM_INFO64` workaround** (explicit `0x1a0`-byte buffer and
  `0x68` count in `krw_ane_read.m` / `krw_bulk.m`). Verified compiling for
  arm64e in CI against an iOS 27 kernel target.
- **Process memory** (`engine/engine_mem.m`): `proc → proc_ro → task →
  task->map (+0x28) → vm_map->pmap (+0x58) → pmap root (+0/+8)`, 16 KiB 3-level
  walk; 42-bit supports L1 masks `0x3f`/`0x07`, L2 32 MiB blocks, and 4-bit MTE
  tag preservation. Physical aperture ranges map target pages to kernel VA.
  pmap root candidates: stored root VA normalized for 42-bit tags (preserving
  low offset), raw root PA aperture alias (low offset kept), and 16 KiB-aligned
  root PA alias. Fails closed on invalid descriptors. `engine/pm_walk.c` is
  host-tested.
  - **vm_map regions** use the iOS 27 (xnu-13432) layout verified in the
    iPhone18,3 / 24B156 profile: `vm_map` header at `+0`, first-entry link at
    `+0`, `nentries` at `+0x28`, `pmap` at `+0x58`; `vm_map_entry` has
    `links.next` at `+0x8`, `start` at `+0x10`, `end` at `+0x18`, tagged object
    word at `+0x28` (low 2 bits: `3` = submap), and compacted flags at `+0x38`
    with protection bits `4..6`.
- **Process listing** (`engine/engine_process.m`, `engine/proc_util.c`):
  lightweight allproc/PID-hash snapshot for pid, p_comm/p_name, uid/gid, and
  kernel proc kaddr; excludes `kernel_task` (pid 0), invalid/empty names, and
  duplicates; caps at 2048; logs phase timings and `phys_footprint` via
  `KRELogFootprint`. No vnode walk, `proc_pidpath`, LSApplicationWorkspace,
  NSBundle, or ppid lookup (removed after a real-device OOM/respring).
  - **Name fields**: p_comm primary, p_name fallback, both validated and
    calibrated against the app's own libproc name at layout resolution.
  - **Credentials**: layout resolution calibrates `p_uid`/`p_gid` against
    `getuid()`/`getgid()`; fallback `proc_ro → p_ucred → cr_uid/cr_gid`, then
    XNU `p_uid`/`p_gid` (+0x28/+0x2c).
- **Layout** (`engine/demo_target.m`): resolves the live 42-bit Duo layout from
  the kernel's PID hash descriptor; no machine/build hardcoding.
- **H5GG engine** (`engine/h5gg_engine.m`): see features above. The bundled
  H5GG HTML UI is gone; `getLocalScripts` still lists `Documents/scripts`.
- **HUD staging** (`engine/hud_stage.c`): host-tested validation/geometry for
  boxes, text, and lines (`#RRGGBB[AA]` parsing, UTF-8 truncation, limits).
  Used by `Floating/FloatingHUD.m` for the `hud.*` JS placeholders.

## JavaScript engine context (`engine/engine_js.m`)

`eval_js` / `load_js` execute in a persistent `JSContext` serialized by a lock.
Globals:

- `h5gg.*` — H5GG-compatible API (see above). `h5gg.require(7.9)` is satisfied.
- `krw.status()`, `krw.lastError()`, `krw.call(cmd, args)`,
  `krw.setScanBudget(bytes)`, `krw.scanBudget()`, `krw.log(msg)`.
- `hud.*` and `h5gg.hud.*` (same object): `clear()`, `rect(x,y,w,h,color?,thickness?)`,
  `box(...)` alias, `text(x,y,text,color?,size?)`,
  `line(x1,y1,x2,y2,color?,thickness?)`, `commit()`, `ready()`, `enable()`,
  `startLoop(fn, ms)`, `stopLoop()`, `getSize()`. Primitives are validated and
  staged by `FloatingHUD` (rate-limited logs); nothing renders in this build
  (`hud.ready()`/`hud.enable()`/`hud.commit()` return `false`).
- `log(...)` / `console.log(...)` write to the app log. `alert/confirm/prompt`
  are non-blocking (logged).
- UI compatibility stubs (`setWindowRect`, `setWindowVisible`, etc.) are
  no-ops/logged.
- Results: strings returned verbatim; other values JSON-serialized. Output
  limit is 2M characters (larger results are truncated with a marker). Errors
  include the JS exception message, line/column, and stack up to 64 KiB. The
  context persists across calls until Stop/Cleanup or a new exploit run resets
  it.

## LAN MCP server

- Enabled by default and can be toggled in Settings. Endpoint:
  `POST http://<LAN-IP>:<port>/mcp` (default 8765). `GET /` returns usage text;
  `GET /mcp` returns 405 (JSON responses only; no SSE stream required).
- Auth: `Authorization: Bearer <token>` or `X-API-Key: <token>`. Missing/wrong
  token → 401. Random token per launch.
- JSON-RPC 2.0: `initialize` (negotiates the client's `protocolVersion`, reports
  tools capability and server info), `notifications/*` → 204, `ping`,
  `tools/list`, `tools/call`. Errors: `-32700` parse, `-32600` invalid request,
  `-32601` method not found, `-32602` invalid params.
- Requests are handled sequentially on the accept thread. Max request body
  8 MiB; max headers 64 KiB; read memory max 64 KiB; `get_logs` max 2000 lines;
  `get_results` max 10000 rows. `run_exploit`/`stop_exploit` block the accept
  thread until the operation finishes (client timeout: allow several minutes on
  the first kernelcache download).
- In background with keep-alive ON the server remains alive. With keep-alive
  OFF, backgrounding stops the server and deinitializes KRW; returning to
  foreground restarts the server if the saved preference is ON.
- Loopback HTML/UI routes (`/ui*`, `/h5gg*`) are **removed**.

### Tools (26)

| Tool | Arguments | Description |
| --- | --- | --- |
| `engine_status` | — | Build/version, exploit stage, KRW ready, kernel base/slide, carrier, attached pid/name/uid/gid/kaddr, exploitOperationBusy, write mode, scan budget/count, MCP state, summary/failure, `overlay` (Floating System status + HUD counters) |
| `run_exploit` | — | Run the full KRW exploit flow from MCP (blocking; refused if another exploit op is running). Write gate stays closed; UI resyncs via `KREExploitDidChangeNotification` |
| `stop_exploit` | — | Stop KRW / restore kernel state / clear results, JS context, attached target / close write gate (blocking; refused if busy) |
| `list_processes` | `{search?}` | Lightweight `[{pid, name, uid, gid, kaddr, nameSource}]` from allproc (kernel_task and invalid/duplicate PIDs excluded). Optional case-insensitive substring search |
| `attach` | `{pid?, name?}` | Attach by pid or name (exact then case-insensitive; duplicate name requires pid). Records uid/gid/kaddr and clears scan results |
| `list_regions` | `{pid?}` | vm_map regions + Mach-O modules `{pid, regions:[...], modules:[...]}` |
| `read_memory` | `{addr, length, pid?}` | Hex + ASCII dump (1..65536 bytes) |
| `write_memory` | `{addr, hexdata, pid?}` | Write bytes with readback verification; refused while read-only (gate) |
| `get_value` | `{addr, type, pid?}` | Typed value read (I8..F64) |
| `set_value` | `{addr, type, value, pid?}` | Typed write with readback; refused while read-only (gate) |
| `scan_number` | `{value, type, start?, end?, maxBytes?, mode?}` | H5GG searchNumber. `mode=auto` (default): first call scans, later calls refine; `new` clears then scans; `next` forces a refine |
| `get_results` | `{count?, offset?}` | Current candidates `[{address, value, type}]` |
| `clear_results` | — | Clear candidates (next `scan_number` starts fresh) |
| `write_gate` | `{enabled}` | Open/close the global memory write gate (read-only by default; enabling requires an active KRW session; closing is always allowed) |
| `eval_js` | `{code}` | Run JS in the JSC brain (`h5gg.*`, `krw.*`, `hud.*`); returns large results/full errors |
| `load_js` | `{code?, url?, name?}` | Fetch (http/https/file, up to 8 MiB) and evaluate JS; optional save to `Documents/scripts` |
| `load_html` | `{html?, url?, name?}` | Store HTML (default `modmenu.html`) in `Documents/scripts`; **storage only** (no WebView/HTML renderer, no loopback URL) |
| `save_script` | `{name, code}` | Save `.js`/`.html` to `Documents/scripts` |
| `list_scripts` | — | `[{name, size, modified}]` (`.js`/`.html`) |
| `read_script` | `{name}` | Return script text |
| `delete_script` | `{name}` | Delete script |
| `get_logs` | `{tail?}` | Recent log lines (default 200, max 2000) |
| `overlay_status` | — | Floating System status JSON (`available=false`, `backend=stub`, `state=not-installed`, `components`, `hud` staging counters) |
| `overlay_show` | `{id?, config?}` | Calls `OverlayShow`; stub returns an error (backend not installed) |
| `overlay_hide` | `{id?}` | Calls `OverlayHide`; stub returns an error |
| `overlay_update` | `{id?, payload?}` | Calls `OverlayUpdate`; stub returns an error |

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
curl -sS -H "Authorization: Bearer $TOKEN" -H 'Content-Type: application/json' \
  -d '{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"overlay_status","arguments":{}}}' \
  "$URL"
```

`_tools/mcp_client.py` is a smoke-test client covering the 26-tool set
(read-only unless `--write` is passed; write tools still require the app's
write opt-in).

## Portable engine core and jinsb port

The memory engine (`engine_mem`, `engine_process`, the `h5gg_engine` scan core,
and `engine_mcp_dispatch`) runs on a `KREKernelBackend` function table
(`engine/kre_kernel_backend.h`). Backend A (`kre_backend_terminus.m`) wraps the
existing Terminus KRW session for this app; backend B (`kre_backend_jinsb.m`)
adapts the `shafuneko/jinsb` `Kernel.h` / terminus KRW layer. The 12 core MCP
engine tools are implemented in `engine_mcp_dispatch.m` and described by
`engine/engine_mcp_manifest.json`; `mcp_server.m` delegates to them. See
[PORTING.md](PORTING.md) for the jinsb integration steps, required jinsb
additions, coexistence rules, and unresolved design points.

## Floating System integration foundation (stub only)

The **Floating System** is the future jinsb-style backend (Inject / Pump / Hook /
Bridge / RLTweak) providing the overlay window and HUD renderer. This build only
ships the module boundary; see `Floating/README.md` for the full contract and
`Floating/KRWAdapter.md` for the kernel R/W adaptation design.

- `Floating/FloatingSystem.h/.m`: `FloatingSystemStart` (stub: logs, returns NO
  with an explanatory error), `FloatingSystemStop`, `FloatingSystemIsReady`
  (NO), `FloatingSystemStatus` (JSON-ready status), `FloatingSystemStatusText`
  (`"Not installed (stub)"`), `OverlayShow`, `OverlayHide`, `OverlayUpdate`,
  `HUDSetData` (all log + return NO).
- `Floating/FloatingHUD.h/.m`: validates/stages `hud.*` primitives through
  `engine/hud_stage.c`, logs (rate limited first + every 512th / 256th call),
  forwards commit counts to `HUDSetData`. `hud.clear` resets the stage.
- `Floating/KRWAdapter.md`: maps this repo's `sources/krw` API
  (`krw_init`/`krw_deinit`/`krw_kreadbuf`/`krw_kwritebuf`/`krw_is_ready`/`krw_info`,
  private `krw_kmax64`/`krw_kwrite64_exact`/`krw_kwrite64_exact_noreadback`/…)
  onto jinsb's `Kernel.h` (`kernel_run`, `fc_kread`, `fc_kernel_39bit`,
  `fc_strip`, `fc_proc`, `fc_task`, `fc_kwrite64`, `kernel_selftest`), lists
  the jinsb-only dependencies not present here (`krw_ext.*`, `sandbox_token.*`,
  `kpf`), and mandates **one Terminus session per process** (adapter over the
  active app session; never compile `jinsb/terminus` alongside `sources/krw`).
- `engine_bridge.m` resets the HUD stage on exploit run / stop, calls
  `FloatingSystemStop()` on cleanup when a real backend reports ready.
- MCP: `overlay_status`, `overlay_show`, `overlay_hide`, `overlay_update`;
  `engine_status.overlay`; `krw.status().floating`; `hud.enable()` routes to
  `FloatingSystemStart`.

**Not implemented in this worker** (waiting on Worker J's jinsb validation):
actual SpringBoard/app injection, pump/hook runtime, overlay window creation,
HUD rendering, JS render loop, live MCP overlay/hud tools, Floating kernel-write
opt-in. The next steps are enumerated in `Floating/README.md`.

## arm64e / arm64e.x1 build and direct install

- **Xcode project** (`KRWEngine.xcodeproj`, generated by `_tools/gen_xcodeproj.py`):
  target build settings `ARCHS = arm64e`, `VALID_ARCHS = arm64e`,
  `ONLY_ACTIVE_ARCH = NO`, `SUPPORTED_PLATFORMS = iphoneos`,
  `IPHONEOS_DEPLOYMENT_TARGET = 16.0`, `MARKETING_VERSION = 3.0.0`.
- **CI build**: `xcodebuild ... ARCHS=arm64e ONLY_ACTIVE_ARCH=NO
  VALID_ARCHS=arm64e CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO
  CODE_SIGN_IDENTITY="" clean build` produces a thin `arm64e` executable.
- **Two-slice packaging** (mirrors `shafuneko/jinsb` `build.sh` +
  `tools/make_fat.sh`): after the build, CI copies the executable, patches the
  copy's Mach-O CPU subtype from 2 (`arm64e`) to 12 (`arm64e.x1`) with
  `_tools/make_x1_slice.py`, and runs `lipo -create` to produce a fat binary
  with both slices. Why: on systems whose binaries are `arm64e.x1` (iPhone Duo /
  iPhone 18), a plain arm64e app runs in its own shared region at a different
  address than every system process, while the jinsb kernel layer and bridge
  need the system's addresses — so the x1 slice must run there. Other arm64e
  devices run the plain arm64e slice.
- **Verification in CI**: `lipo -info`, `lipo -archs`, `_tools/verify_fat.py`
  (parses the fat header and each slice's Mach-O header, requires `arm64e` +
  `arm64e.x1`), re-verified after unzipping the final IPA. Note that Xcode 26.6's
  `lipo -archs` prints the second slice as `unknown(16777228,12)`; the verified
  slice list is `arm64e arm64e.x1`. Results are printed
  in the log and in the workflow job summary. The IPA is unsigned and contains
  `KRWEngine.ipa` + `KRWEngine.ipa.sha256` in the `KRWEngine-ipa` artifact and
  in Release `v3-clean-latest`.
- **Direct install (no LiveContainer)**:
  1. Download `KRWEngine.ipa` and `KRWEngine.ipa.sha256` from Release
     `v3-clean-latest` (or the run artifact); verify
     `shasum -a 256 KRWEngine.ipa`.
  2. Sign the IPA with a signing tool / service that **keeps arm64e (and the
     arm64e.x1 slice)** — e.g. a tool that re-signs the fat executable without
     thinning, or a developer certificate with a matching provisioning profile
     installed directly on the device.
  3. Install the signed IPA directly on the device (do **not** route it through
     LiveContainer, which converts the app to arm64 and breaks the jinsb path).
  4. Launch **KRW Engine**; the native SwiftUI Home appears.
- Kotlin is not used in this repository; ObjC/C and Swift all compile for
  arm64e in CI (any arm64e compile errors are fixed in the same workflow run).

## Scripts and files

- `Documents/scripts` — imported/saved `.js` / `.html`; managed from Settings
  and MCP. JS runs through `eval_js`/`load_js` in the JSC brain; HTML is stored
  only.
- `Documents/krw-engine.log` — log file (when saving is ON).
- App sandbox has `UIFileSharingEnabled` + `LSSupportsOpeningDocumentsInPlace`
  so Files can inspect scripts/logs. (`Documents/www` overrides are no longer
  served — the `/ui/assets` route was removed.)

## Project layout

```
app/                     SwiftUI app (KRWEngineApp, EngineModel, HomeView, SettingsView, ProcessPickerView, Theme), Info.plist, assets, bridging header
engine/                  ObjC/C engine: bridge, log, pm read/write, process list, h5gg, JSC context, MCP server, pm_walk, hud_stage, demo_target
Floating/                Floating System module boundary: FloatingSystem.h/.m, FloatingHUD.h/.m, README.md (design), KRWAdapter.md (kernel R/W memo)
sources/kaslr/           Terminus KASLR/kernel layout resolution
sources/krw/             Terminus kernel R/W + ANE/socket carriers
third_party/H5GG/        H5GG JS API docs only (h5gg-js-doc*.js, MIT) + license + note (no HTML UI assets)
third_party/libgrabkernel2/  exact kernelcache fetch/cache (MIT)
third_party/partial/     kernelcache partial parsing (MIT)
resources/               12 HWX templates bundled into the app
_tools/                  Xcode project generator, static checks (validate_project.py, clean_app_test.py),
                         arm64e helpers (make_x1_slice.py, verify_fat.py), host tests, MCP client
```

## Build & CI

Workflow: `.github/workflows/build.yml` — on push to `main` and `v3-clean`,
pull requests, and manual dispatch.

1. `macos-latest` (Xcode 26.6 / iOS 26.5 SDK). Shows Xcode/SDK versions and
   project schemes.
2. Host tests **before** the Xcode build:
   - `clang -std=c11 -Wall -Wextra -Iengine engine/pm_walk.c _tools/pm_walk_test.c`
   - `clang -std=c11 -Wall -Wextra -Iengine engine/hud_stage.c _tools/hud_stage_test.c`
   - `clang -std=c11 -Wall -Wextra -Iengine engine/proc_util.c _tools/proc_util_test.c`
   - `python3 _tools/validate_project.py` (static Xcode project checks)
   - `python3 _tools/clean_app_test.py` (JS brain/H5GG removal/Floating
     stubs/SwiftUI cleanup/project & CI wiring)
3. `xcodebuild` Release, `iphoneos`, generic iOS device, code signing disabled,
   `ARCHS=arm64e ONLY_ACTIVE_ARCH=NO VALID_ARCHS=arm64e`.
4. Packages the unsigned IPA with `arm64e` + `arm64e.x1` slices, verifies
   metadata (`com.shafuneko.krwengine`, version `3.0.0`, display `KRW Engine`),
   12 `.hwx` templates, H5GG JS docs present, H5GG HTML assets absent,
   architectures via `lipo` + `verify_fat.py`, computes SHA256, uploads
   artifact `KRWEngine-ipa`.
5. On push to `v3-clean` publishes/updates Release `v3-clean-latest`
   (`KRWEngine.ipa`, `KRWEngine.ipa.sha256`); on push to `main` updates
   `main-latest`. Run URL, Release URL, architecture list, and SHA256 are in
   the workflow summary and release notes.

Local project generation (if you change file lists):
`python _tools/gen_xcodeproj.py` then `python _tools/validate_project.py`
and `python _tools/clean_app_test.py`.

## Known limitations / unverified on real hardware

- **No real-device test was possible in this build environment** (Windows, no
  Xcode/iOS device). Compilation, host unit tests, arm64e verification, and IPA
  packaging are verified in GitHub Actions; on-device behavior remains
  unverified.
- Terminus exploit on iPhone 18,3 / 24B156: upstream supports iOS 27 ANE/socket
  primitives and v0.6 logs showed success on the target device family, but the
  v3 clean build's runtime (including running the arm64e.x1 slice on an
  arm64e.x1 system and plain arm64e on other devices) must be validated by the
  owner. First run may need network for the exact kernelcache; a reboot is
  recommended between failed exploit attempts.
- Process-memory walk, allproc listing, region/module listing, scanner
  timing/budgets, and 42-bit MTE/tag paths on the real kernel: host mocks pass;
  real-device re-test still needed.
- Process-list uid/gid/kaddr and p_comm/p_name calibration/fallbacks: from the
  iPhone18,3 / 24B156 profile; host tests cover validation/search logic only.
- Auto-attach is intentionally absent; do not reintroduce automatic selection.
- Process path/app metadata enrichment is intentionally removed (OOM
  mitigation); the picker stays lightweight.
- Keep-alive silent audio in background, MCP continuity over Wi-Fi, iOS Local
  Network permission prompt, background watchdog/thermal/battery behavior:
  unverified.
- MCP default ON, random token per launch; real LAN connectivity of the v3
  server with `run_exploit`/`stop_exploit` blocking calls and UI resync:
  compiled but not run on a device. `_tools/mcp_client.py` is provided for
  owner validation.
- `eval_js` JSC bridging, `run_exploit`/`stop_exploit` MCP sync, result limits,
  and exception formatting: unverified on device. Persistent context is
  serialized by a lock; scripts that loop forever block MCP calls.
- `hud.*` / `h5gg.hud.*` are staging placeholders (no renderer, `commit()`
  returns `false`); `FloatingSystem*`/`Overlay*`/`HUDSetData` are stubs.
- `load_html` is storage-only; there is no WebView, HTML renderer, overlay
  window, SpringBoard injection, or GlobalView-style icon/menu.
- The H5GG module list reads Mach-O headers from vm_map regions; images that
  exist only inside the dyld shared cache may not appear as separate modules.
- `hud_stage` is host-tested only and not wired to any renderer yet.
- Signing/installing the two-slice arm64e + arm64e.x1 IPA with a particular
  signing tool is not verified here; it must preserve both slices.

## Next steps: Floating System integration

1. Wait for Worker J's `shafuneko/jinsb` Inject/Pump/Hook/Bridge/RLTweak
   validation result and pick the overlay strategy (SpringBoard-window proxy
   via jinsb vs. self-app floating scene).
2. Port the kernel adapter per `Floating/KRWAdapter.md`: implement jinsb
   `Kernel.h` (`fc_kread`, `fc_kwrite64`, `kernel_run`, …) over the active
   `sources/krw` session; port jinsb's `krw_ext`/`sandbox_token`/`kpf`
   helpers into this single KRW tree (needed for pumps), never link
   `jinsb/terminus`.
3. Vendor jinsb Inject/Pump/Hook/Bridge/RLTweak runtime; implement
   `FloatingSystemStart/Stop` behind an explicit opt-in setting (default OFF)
   and a separate kernel-write gate.
4. Implement `OverlayShow/Hide/Update` + `HUDSetData` renderer, real
   `hud.startLoop` timer, and live MCP `overlay_*`/`hud_*` tools.
5. Validate on device: inject → floating icon/overlay → HUD frame → cleanup
   (hooks removed before `krw_deinit`) → no kernel panic.
6. Rename the project/app/bundle when the final product name is decided.

### Backlog after the core (not implemented)

- **MCP computer-use tools** (owner proposal): `screenshot`, `tap(x,y)`,
  `swipe`, `long_press`, `type_text`, `press_home`, `launch_app(bundle_id)`,
  `screen_size` — require the Floating/SpringBoard infrastructure or HID
  entitlements, gated by an MCP setting default OFF under token auth.
- **Overlay autoclicker + tap-injection validation** (owner proposal):
  movable overlay button, long-press start/stop, touch-through while running,
  jittered coordinates/rate/hold, generic engine feature, MCP
  `autoclicker_start/stop/status`. Candidate paths: device-local
  `IOHIDEventCreateDigitizerEvent` + `IOHIDEventSystemClientDispatchEvent`
  with HID/backboard entitlements, or SpringBoard RemoteCall, or PC-dependent
  USB/XCUITest/WDA. References: `xuan32546/IOS13-SimulateTouch` (ZXTouch),
  `miaoxu35-sudo/iOS-AutoClicker-Pro`, `DYY-Studio/iOS-SimpleAutoClicker`,
  `Gladimore/TouchSynth`.

## Licenses / credits

- KRW Engine v3 clean app: GPL-3.0 (see `LICENSE.txt`), derived from Terminus
  and the KRW Engine v0.x/v2 codebase.
- [Terminus](https://github.com/Revealer-team/Terminus) / KRW: GPL-3.0
  upstream credits retained in `sources/`.
- [libgrabkernel2](https://github.com/alfiecg24/libgrabkernel2) (MIT),
  [partial](https://github.com/dhinakg/partial) (MIT): see `third_party/`.
- [H5GG](https://github.com/H5GG/H5GG) JavaScript API documents
  (`h5gg-js-doc*.js`): MIT, Copyright (c) 2023 RootHide; see
  `third_party/H5GG/LICENSE`. H5GG HTML UI assets are not included.
- `shafuneko/jinsb` (referenced for the arm64e.x1 packaging approach and the
  future Floating System integration; not compiled in this build): GPL-3.0,
  see https://github.com/shafuneko/jinsb.
