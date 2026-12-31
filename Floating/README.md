# Floating System — module boundary (v3 clean app)

This directory is the **integration boundary** for the future Floating System
(overlay window + HUD + SpringBoard/app injection), based on Worker J's
`shafuneko/jinsb` validation. **No injection, hook, SpringBoard window or
renderer is implemented or linked in this build**; everything here is a
crash-free stub that logs and reports `not-installed`.

The clean app keeps its own native SwiftUI UI. The H5GG HTML UI / GlobalView /
standalone H5GG app model is not used; only the JS brain (`h5gg.*` API in
`engine/h5gg_engine.m` + persistent JSC in `engine/engine_js.m`), the native
engine and the LAN MCP server remain.

## Files

| File | Purpose |
| --- | --- |
| `FloatingSystem.h/.m` | Lifecycle + overlay + HUD renderer sink contract (`FloatingSystemStart`, `FloatingSystemStop`, `FloatingSystemStatus`, `FloatingSystemIsReady`, `FloatingSystemStatusText`, `OverlayShow/Hide/Update`, `HUDSetData`). |
| `FloatingHUD.h/.m` | JS-facing `hud.*` / `h5gg.hud.*` staging layer. Validates/stages primitives with `engine/hud_stage.c`, logs (rate limited), and forwards commit summaries to `HUDSetData`. |
| `KRWAdapter.md` | Design memo: how `sources/krw` kernel R/W maps onto jinsb's `Kernel.h` primitives (`fc_kread`, `fc_kwrite64`, …) without mixing two Terminus instances. |

## API contract

```objc
BOOL FloatingSystemStart(NSString **error);        // stub: logs, returns NO
void FloatingSystemStop(void);                     // stub: clears staged HUD, logs
BOOL FloatingSystemIsReady(void);                  // stub: NO
NSString *FloatingSystemStatusText(void);          // stub: "Not installed (stub)"
NSDictionary *FloatingSystemStatus(void);          // JSON-ready status for MCP/UI
BOOL OverlayShow(NSString *id, NSString *jsonConfig, NSString **error);
BOOL OverlayHide(NSString *id, NSString **error);
BOOL OverlayUpdate(NSString *id, NSString *jsonPayload, NSString **error);
BOOL HUDSetData(NSString *jsonPayload, NSString **error);
```

`FloatingSystemStatus()` currently returns:

```json
{
  "available": false, "ready": false, "backend": "stub", "state": "not-installed",
  "started": false, "calls": 0,
  "pending": "Worker J jinsb Inject/Pump/Hook/Bridge/RLTweak validation",
  "lastError": "", "components": {"inject": false, "pump": false, "hook": false,
  "bridge": false, "rltweak": false, "overlay": false, "hud": false},
  "hud": {"staged": true, "boxes": 0, "texts": 0, "lines": 0,
          "accepted": 0, "dropped": 0, "renderer": "stub"}
}
```

## JS brain hook (`hud.*` / `h5gg.hud.*`)

The persistent JSC prelude defines one `hud` object and aliases it as
`h5gg.hud`:

```js
hud.clear();
hud.rect(x, y, w, h, "#FF3B30", 1.5);   // alias: hud.box(...)
hud.text(x, y, "Enemy", "#FFFFFF", 12);
hud.line(x1, y1, x2, y2, "#FFFFFFAA", 1.0);
hud.commit();                            // forwards counts to HUDSetData (stub -> false)
hud.ready();                             // false until a backend is installed
hud.enable();                            // false until a backend is installed
hud.startLoop(fn, ms); hud.stopLoop();   // no-op + log
hud.getSize();                           // {width, height} of the app scene
```

Calls dispatch through `KREH5GGDispatchCommand` (`h5gg_engine.m` commands
`hud.clear`, `hud.rect`/`hud.box`, `hud.text`, `hud.line`, `hud.commit`,
`hud.ready`, `hud.enable`, `hud.startLoop`, `hud.stopLoop`) into
`FloatingHUD.m`; `hud.commit` is the single place that will later talk to the
renderer via `HUDSetData`. Invalid colors/geometry are rejected by
`engine/hud_stage.c` without throwing; logs are rate limited so a render loop
cannot flood `Documents/krw-engine.log`.

## MCP surface (stub)

- `overlay_status` — returns `FloatingSystemStatus()` (includes `hud` counters).
- `overlay_show {id?, config?}` / `overlay_hide {id?}` — call `OverlayShow` /
  `OverlayHide`; currently return an error explaining the backend is a stub.
- `engine_status` includes `"overlay": FloatingSystemStatus()`.

## Next integration steps (after Worker J's jinsb result)

1. **Vendor the jinsb runtime, not its engine.** Bring in `Inject`, `Pump`,
   `Hook`, `Bridge`, `TweakRT`/`RLTweak`, `AppInject`/`AppEngine` from
   `shafuneko/jinsb` (with attribution, GPL-3.0 / upstream licenses preserved).
   Do **not** compile `jinsb/terminus` or jinsb's `Kernel.m`; use the adapter
   described in `KRWAdapter.md`.
2. **Implement `FloatingSystemStart`** behind the app's existing exploit
   session: require `KREExploitReady()`, gate on a new explicit
   "Floating System (opt-in, default OFF)" setting, then run
   `inject_bootstrap()` inside the open KRW session. Wire `FloatingSystemStop`
   into `KREStopExploit` / background cleanup before `krw_deinit()`.
3. **Overlay** — choose one path from Worker J's results:
   - SpringBoard-window proxy (jinsb `RLTweak`/`Bridge` path) for a
     system-wide floating icon/menu; or
   - a self-app floating scene (UIWindow on the app's own scene, touch-through
     HUD) when staying inside the app is preferred.
   Implement `OverlayShow/Hide/Update` on that path. `OverlayShow` owns window
   creation; no other module creates windows.
4. **HUD renderer** — implement `HUDSetData` to draw the frame described by
   `FloatingHUD`'s staged primitives (`hud_stage.c` has box/text/line geometry
   and tests). `hud.commit` then renders and returns `YES`.
5. **JS render loop** — replace the `hud.startLoop` stub with a real timer on
   the app's main run loop (JSC callback on the main thread), and make
   `hud.ready()`/`hud.enable()` report backend state.
6. **MCP** — turn `overlay_show`/`overlay_hide`/`overlay_update` and future
   `hud_*` tools from stubs into live calls; keep them token-authenticated and
   opt-in gated.
7. **Safety** — keep the write gate (`KRESetWriteAccess`) closed for target
   memory; add a separate Floating kernel-write opt-in and reject Floating
   operations while the exploit is not ready, while stopping, or on shutdown.
8. **UI** — Settings already persists floating icon/preferences; once a
   backend is ready, replace the "Not installed (stub)" status with live
   state. The SwiftUI Home stays the app's only main screen.
