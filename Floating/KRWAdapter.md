# Kernel R/W adaptation memo: `sources/krw` → jinsb `Kernel.h`

Status: design only. Nothing in this memo is compiled into the app yet.
Goal: when Worker J's `shafuneko/jinsb` Inject/Pump/Hook/Bridge/RLTweak code is
integrated, its kernel primitives must run on **this repo's single Terminus
session** (`sources/krw`, driven by `engine/engine_bridge.m`) without mixing in
a second copy of Terminus/KRW or a second session lifecycle.

> In this repo the kernel layer lives in `sources/krw/` (upstream README calls
> it `engine/krw`; there is no `engine/krw/` directory here). The v2 sources are
> the same Terminus family as jinsb's `jinsb/terminus/krw`, but jinsb carries a
> fork with extra files (`krw_ext.*`, `sandbox_token.*`, `../kpf/kpf.c`) that
> this repo does not have.

## 1. Existing engine kernel functions (`sources/krw`)

### Public API — `sources/krw/krw.h`

| Function | Meaning |
| --- | --- |
| `int krw_init(krw_log_block_t logger)` | Opens the one process-wide Terminus session (KASLR → ANE → carrier). Serialized; repeated calls return success while the session is ready. |
| `int krw_deinit(void)` | Restores kernel state and tears down the session. Must be called before process exit; on the socket carrier the app-backed receive-queue header must be restored. |
| `int krw_kreadbuf(uint64_t kaddr, void *output, size_t size)` | Copies `size` bytes from a mapped kernel VA (unaligned, page-crossing allowed). |
| `int krw_kwritebuf(uint64_t kaddr, const void *input, size_t size)` | Copies `size` bytes to a mapped kernel VA (unaligned, page-crossing allowed; bytes outside the range preserved). |
| `BOOL krw_is_ready(void)` | Session readiness (lock-free fast check used by status paths). |
| `KRWInfo krw_info(void)` | `{kernelSlide, kernelBase}` of the active session. |
| `NSString *krw_last_error(void)` | Last error text. |
| `KRWStatus` | `OK=0`, `NotReady=-1`, `InvalidArgument=-2`, `OutOfRange=-3`, `PrimitiveFailed=-4`. |

### Internal/private helpers — `sources/krw/krw_private.h`

| Function | Meaning |
| --- | --- |
| `krw_kread_bulk_session_begin/end()` | Paired fast bulk-read session (on ANE; temporarily switches socket↔ANE on socket targets). Must be paired. |
| `krw_kwrite64_observed(kaddr, value)` | Observed 8-byte store (returns readback result). |
| `krw_kmax64(kaddr, value)` | Unsigned-max 64-bit store. **Requires an open bulk session on the stable socket carrier**; on ANE uses the max model. |
| `krw_kwrite64_exact(kaddr, value)` | Exact 8-byte store (socket carrier: direct `krw_kwritebuf` copy). |
| `krw_kwrite64_exact_noreadback(kaddr, value)` | Aligned socket-carrier store without readback (AST-style fields). |
| `krw_transport_quiesce(timeout_ms)` | Drains/waits for the ANE transport. |
| `krw_uses_socket_carrier()` | Carrier query (`YES` = direct socket copies). |
| `krw_pid_hash_descriptor(&addr)` | Runtime PID-hash descriptor (layout resolution). |
| `krw_physical_aperture_globals(&countPtr, &tablePtr)` | 42-bit physical aperture globals used by `engine_mem`. |
| `krw_remotecall_stack_layout(&layout)` | RemoteCall stack/thread offsets (reserved). |

### Engine-side process/layout helpers the adapter can reuse

- `engine/engine_mem.h`: `KREPMRead`, `KREPMWrite` (write-gate checked),
  `KREPMReadBatch`, `KRERegions`, `KREPMSelfTest`, `KREPMWriteSelfTest`,
  `KRESetWriteAccess`, `KREWriteAccessEnabled` (atomic `_Atomic BOOL` gate,
  default closed).
- `engine/demo_target.h`: `RCDemoCurrentLayout()` exposes `self_proc`,
  `self_task`, `proc_list_next`, `proc_pid`, `proc_ro`, `proc_name_count`, …
  for the running boot; `RCDemoResolveProcByPID`, `RCDemoResolveTaskForProc`,
  `RCDemoPIDForName` resolve processes. `RCDemoCurrentTarget()` returns
  `Duo`/`Legacy`/`Unsupported`.
- `engine/engine_process.h`: `KRESnapshotProcesses*` (allproc walk, proc kaddr
  per pid) — already contains the allproc head/offset knowledge the adapter
  needs for `fc_proc()` if `RCDemoCurrentLayout()->self_proc` is not used.

## 2. jinsb `Kernel.h` API to provide

From `shafuneko/jinsb/jinsb/Kernel.h`:

| jinsb function | Semantics in jinsb |
| --- | --- |
| `int kernel_run(void (*hook)(void))` | Opens kernel R/W, takes sandbox extensions for `/private/var` + `/`, runs `hook` with fast I/O open, closes everything. `0` = hook ran. |
| `int fc_kread(uint64_t address, void *out, uint32_t size)` | Bounds-checked kernel read; `0` = success, `-1` = refused/failed. |
| `int fc_kernel_39bit(void)` | `1` if kernel addresses are 39-bit (`(kernelBase >> 40) == 0xffffff`), else 47-bit. |
| `uint64_t fc_strip(uint64_t pointer)` | Strips a ptrauth signature (`xpacd x0`, `0xdac147e0`). |
| `uint64_t fc_proc(void)` | This process's `struct proc *`. |
| `int64_t fc_task(void)` | This process's `struct task *`. |
| `int fc_kwrite64(const char *what, uint64_t address, uint64_t value, int live)` | Aligned 64-bit store with readback loop (`live` skips readback): `0` = stored. Uses socket direct copy, zero model, or max/exact model. |
| `int kernel_selftest(void)` | Self-test of the session (launch arg `ktest`). |

jinsb's `Kernel.m` depends on its extended fork:

- `krw_ext.h`: `KRWProcessLayout` / `krw_process_layout()`,
  `krw_kzero64()`, `krw_ext_socket_carrier()`, `krw_ext_bulk_useful()`,
  `krw_ext_clean_exact_write()`, `krw_ext_last_error()`, `gKRWExtGenericS9`,
  `KRWExtSettleAsyncStores`, `KRWExtCalibrateStores`, `KRWExtEmbeddedTemplate`,
  `KRWExtKernelBuild`.
- `sandbox_token.h`: `krw_sandbox_issue_tokens(paths, logger, &failure)` (plus
  `krw_apfs_take_ownership`, `krw_bundle_window*` for the bundle window).
- `../kpf/kpf.c`: patchfinder used by `krw_process_layout` to derive
  `allproc`, `procPidOffset`, `procROOffset`, `procROCredOffset`,
  `credLabelOffset`, `labelSandboxOffset` from the running kernelcache.
- `Kernel.m` also calls `sandbox_extension_consume()` with tokens for
  `/private/var` and `/` (the pump files live in `/private/var/tmp`).

None of `krw_ext.*`, `sandbox_token.*`, or `kpf/` exists in this repo today.

## 3. Mapping (adapter over the active session)

Recommended target: a new `Floating/KRWAdapter.m` (future) that implements the
jinsb `Kernel.h` functions on top of `sources/krw` + `demo_target`. jinsb code
(`Inject.m`, `Pump.m`, `Hook.m`, `Bridge.m`, `TweakRT.m`) keeps calling the
same `Kernel.h`/`krw_ext.h`/`sandbox_token.h` symbols, so only the
implementation changes.

| jinsb API | Adapter implementation on this repo | Notes |
| --- | --- | --- |
| `kernel_run(hook)` | Require `KREExploitReady()` (session already open). Optionally `krw_kread_bulk_session_begin()` around `hook()`, then `krw_kread_bulk_session_end()`; return `hook` ran. Never call `krw_init`/`krw_deinit`. | The app owns the session so JSC and MCP stay alive after `kernel_run` returns; jinsb's open/close-inside-hook lifecycle must not close our session. |
| `fc_kread(addr, out, size)` | Address guard like jinsb `addr_ok` (kernel base/heap bounds derived from `krw_info().kernelBase`, 39-bit rule), then `krw_kreadbuf(addr, out, size) == KRWStatusOK ? 0 : -1`. | Refuse reads outside kernel memory before touching the primitive (a bad kernel read panics). |
| `fc_kernel_39bit()` | `(krw_info().kernelBase >> 40) == 0xffffff`. | Same formula as jinsb. |
| `fc_strip(ptr)` | `xpacd` inline asm (`register uint64_t x0 __asm__("x0"); __asm__(".long 0xdac147e0" : "+r"(x0))`). | Same as jinsb; ptrauth instruction is fine in an arm64e app. |
| `fc_proc()` | `RCDemoCurrentLayout()->self_proc` (or resolve own pid via `RCDemoResolveProcByPID` / allproc walk). | No extra kernel session. |
| `fc_task()` | `RCDemoCurrentLayout()->self_task` (or `RCDemoResolveTaskForProc`). | `demo_target.m` already proves task/thread relationships at exploit time. |
| `fc_kwrite64(what, addr, value, live)` | Mirror jinsb: read old value via `fc_kread`; if equal return 0; loop ≤3 attempts: socket carrier → `krw_kwritebuf(addr, &value, 8)`; value 0 → zero primitive; value > old → `krw_kmax64`; else `krw_kwrite64_exact`. On ANE/socket differences follow §4. Verify by `fc_kread` unless `live`. | Needs `krw_kzero64` equivalent and the bulk-session rule noted in §4. |
| `kernel_selftest()` | Run jinsb's self-test hook on the active session (read own task twice, compare, time). | No new session; no launch-arg plumbing required. |
| `krw_process_layout(layout)` | Build `KRWProcessLayout` from `RCDemoCurrentLayout()` (`self_proc`, `proc_list_next`, `proc_pid`, `proc_ro`; compute `allproc` slot via existing layout/pid-hash code) **or** port `kpf` + `krw_ext` layout finder into `sources/krw` if Inject needs the sandbox/cred offsets. | `credLabelOffset` / `labelSandboxOffset` are only in jinsb's patchfinder; port if `krw_sandbox_issue_tokens` is needed. |
| `krw_ext_last_error()` | Map to `krw_last_error()` (or shared error string). | — |
| `krw_kzero64(addr)` | Port jinsb's zero primitive (Terminus ANE zero model) or use `krw_kwritebuf(addr, zero8, 8)` / `krw_kwrite64_exact(addr, 0)`; pick one and document carrier behavior. | `krw_kwritebuf` on socket is a direct 8-byte copy; on ANE goes through the generic write path. |
| `krw_ext_socket_carrier()` | `krw_uses_socket_carrier()`. | Already exists in `krw_private.h`. |
| `krw_ext_bulk_useful()` / `krw_ext_clean_exact_write()` | Derive from `krw_uses_socket_carrier()` and your store implementation; port jinsb's rules if identical behavior is required. | — |
| `krw_ext_settle/calibrate/unload_delay` | Port only if jinsb's Inject timing depends on them. | — |
| `krw_sandbox_issue_tokens(paths, logger, &failure)` | Required for jinsb pumps (`/private/var/tmp` files). Needs `allproc → proc → proc_ro → ucred → label → sandbox` offsets: port `sandbox_token.m` + `krw_ext` layout support from jinsb into this repo. | Without it `inject_bootstrap` fails at the sandbox-extension step. Plan a dedicated port commit. |
| `krw_apfs_take_ownership` / `krw_bundle_window*` | Only if the Floating integration uses these jinsb features; compile conditionally. | — |

## 4. Hazards and rules to avoid mixing

1. **One Terminus session per process.** Never link/jinsb compile
   `jinsb/terminus/*` alongside `sources/krw/*`: duplicate symbols, two sets
   of kernel patches, and one `krw_deinit` tearing down the other session
   (socket carrier receive-queue restore can panic the kernel if mismatched).
   Do not call jinsb's `kernel_run` implementation as-is: it opens **and
   closes** the session around a hook, while this app keeps the session open
   for JSC/MCP until Stop/Cleanup.
2. **Write helpers have carrier preconditions.** In this repo
   `krw_kmax64()` returns `KRWStatusInvalidArgument` (“atomic kmax64 requires
   an open Demo bulk session”) on the stable socket carrier unless
   `krw_kread_bulk_session_begin()` is active, while `krw_kwrite64_exact()`
   falls back to a direct socket `krw_kwritebuf` copy. jinsb's fork handles
   these internally in `krw_ext`/`Kernel.m`. The adapter must either keep a
   bulk session open around `fc_kwrite64` or port jinsb's zero/max/exact
   helpers and their carrier rules verbatim; verify each carrier (ANE vs
   socket) on device.
3. **Target write gate vs kernel write.** `KRESetWriteAccess` protects
   target-process user memory (MCP `write_memory`/`set_value`, JS
   `setValue`/`editAll`) and defaults closed. Floating/injector kernel writes
   are a separate capability: gate `FloatingSystemStart` on a new explicit
   opt-in setting, default OFF, and refuse writes when `KREExploitReady()` is
   false or teardown has started. Do not let JS/MCP toggle the kernel gate.
4. **Address validation before kernel reads.** Keep jinsb's `addr_ok`
   discipline (kernel image/heap window, 39-bit short-window rule) inside the
   adapter; Terminus panics on reads of non-kernel addresses.
5. **Lifecycle ordering.** `KREStopExploit`/background cleanup must call
   `FloatingSystemStop()` (hook removal, pumps shut down, overlay windows
   hidden) **before** `krw_deinit()`, and must not restart KRW while jinsb
   hooks are active. App termination (`applicationWillTerminate`) must remove
   hooks first, as jinsb's `AppDelegate` does.
6. **arm64e / x1.** The jinsb README notes that on arm64e.x1 systems
   (iPhone Duo / iPhone 18) the kernel layer and bridge need the `arm64e.x1`
   slice to run with system addresses. The v3 clean IPA already carries both
   slices (see README §arm64e); keep that when adding the backend.
7. **Attribution/licenses.** jinsb/Terminus are GPL-3.0; keep upstream notices
   when porting files (`krw_ext.*`, `sandbox_token.*`, `kpf`, Inject/Pump/…).

## 5. Suggested port order (after Worker J)

1. Land adapter (`Kernel.h` subset: `fc_kernel_39bit`, `fc_strip`,
   `fc_proc`, `fc_task`, `kernel_run`, `fc_kread`, `fc_kwrite64`,
   `kernel_selftest`) over the active session; host-test pure helpers.
2. Port jinsb's `krw_ext` store helpers + `krw_kzero64` rules into
   `sources/krw` (single tree) and reconcile carrier/bulk-session behavior.
3. Port `kpf` + `krw_process_layout` + `sandbox_token` (needed by pumps).
4. Vendor `Pump`, `Inject`, `Hook`, `Bridge`, `TweakRT`/`RLTweak`,
   `AppInject`/`AppEngine`; wire `FloatingSystemStart/Stop`.
5. Implement `OverlayShow/Hide/Update` + `HUDSetData` on the chosen window
   strategy; flip MCP overlay tools from stub to live.
6. Validate on device: inject → overlay icon → HUD frame → stop/cleanup →
   no kernel panic, no leaked hooks.
