# jinsb fork へのポータブルエンジンポート手順（engine-port）

対象ブランチ: `engine-port`（`v3-clean` 06ba32a から分岐）
対象リポジトリ: `shafuneko/krw-engine-v2` → 移植先 `shafuneko/jinsb` fork（GPL-3.0）

このブランチでは v3-clean のメモリエンジン（allproc / attach / vm_map regions /
pm_read / pm_write / scan / getResults / getValue / setValue(gate)）を
**カーネルバックエンド抽象化**し、jinsb の `Kernel.h` / terminus KRW に接続する
**バックエンド B アダプタ**と、jinsb 側 MCP サーバからそのまま呼べる
**MCP エンジンツールハンドラ**（`KREEngineMCPDispatch`）を切り出した。

> 2026-xx のオーナー方針更新により、H5GG/JSC 脳（`h5gg.*` ネイティブ JS
> ブレイン / `eval_js` / `hud.*` スタブ）は今回の完了条件から外れている。
> `engine/h5gg_engine.m` の**スキャンコア**（`searchNumber`/`next`/`searchNearby`/
> `getResults`/`getValue`/`setValue`/`editAll`/`getRangesList`）はメモリエンジンの
> 一部として残し、バックエンド経由にリファクタ済み。`engine/engine_js.m` と
> JSC 関連は v3-clean アプリ用にそのまま残してある（jinsb へは**持っていかない**）。

---

## 1. v3-clean 側の構成（このブランチで追加・変更したもの）

| ファイル | 役割 | jinsb へ持っていく |
| --- | --- | --- |
| `engine/kre_kernel_backend.h/.m` | バックエンド function table（`KREKernelBackend`）、`KREKernelOffsets`、PID hash / allproc の汎用解決、39/42bit ポインタ helper、24B156 デフォルト offsets | **Yes** |
| `engine/kre_backend_terminus.h/.m` | バックエンド A（v3-clean の `sources/krw` + `engine/demo_target.m`）。v3-clean アプリ専用 | **No**（jinsb ではコンパイルしない） |
| `engine/kre_backend_jinsb.h/.m` | バックエンド B（jinsb `Kernel.h` / terminus KRW アダプタ）。`Kernel.h` が見えないビルドでは空スタブにコンパイルされる | **Yes** |
| `engine/kre_engine_runtime.h/.m` | ポータブルな実行時状態: attach 先（`KREAttached*` / `KRESetAttachedProcessInfo`）、`KREEngineReady()`、`engine_status` extras provider、version | **Yes** |
| `engine/kre_engine_util.h/.m` | 16進パース/ダンプ（`KREParseHexUInt64`/`KREParseHexBytes`/`KREHexDump`） | **Yes** |
| `engine/engine_mem.h/.m` | 書き込みゲート、`KREPMRead`/`KREPMWrite`/`KREPMReadBatch`/`KRERegions`/`KRESelfTest` 類、`KREListRegions`/`KREReadMemory`/`KREWriteMemory` | **Yes** |
| `engine/engine_process.h/.m` | allproc snapshot（PID hash fallback）、`KREListProcesses*` | **Yes** |
| `engine/pm_walk.h/.c`, `engine/proc_util.h/.c` | 42bit ページテーブル walk、プロセス名検証・検索フィルタ | **Yes** |
| `engine/h5gg_engine.h/.m` | H5GG 互換スキャンコア（`hud.*` / `krw.status` コマンドはバックエンド＋Floating スタブ経由） | **Yes**（スキャンコアとして） |
| `engine/hud_stage.h/.c`, `Floating/FloatingHUD.h/.m`, `Floating/FloatingSystem.h/.m` | `hud.*` のステージングと no-op レンダラ境界。実オーバーレイに差し替え可能 | **Yes**（または実体に差し替え） |
| `engine/engine_mcp_dispatch.h/.m` | MCP エンジンツール処理層（HTTP/JSON-RPC 非依存）、`KREEngineMCPDispatch` / `KREEngineMCPToolDefinitions` / `KREEngineMCPManifestJSON` | **Yes** |
| `engine/engine_mcp_manifest.json` | 上記 12 ツールのマニフェスト（name/description/inputSchema/resultEnvelope） | **Yes** |
| `engine/engine_bridge.h/.m` | v3-clean アプリの exploit flow（KASLR→ANE→carrier→layout→self-test）と UI 状態 | **No** |
| `engine/engine_js.h/.m`, `engine/mcp_server.h/.m` | v3-clean の JSC ブレイン＋LAN MCP サーバ（HTTP/JSON-RPC/auth）。`mcp_server.m` は共通ツールを `KREEngineMCPDispatch` に委譲するよう変更済み | **No**（jinsb 側 MCP サーバは別ワーカー実装） |
| `engine/demo_target.h/.m`, `sources/krw`, `sources/kaslr`, `third_party/*` | v3-clean の Terminus 本体 | **No**（後述の共存ルール参照） |
| `engine/engine_log.h` | ログ API | 宣言のみ。jinsb 側で `KRELogWrite`/`KRELogFormat`/`KRELogFootprint` を `app_log` 等へ実装（§5） |
| `engine/engine_mcp_manifest` 関連テスト | `_tools/engine_host_test.m`, `_tools/host_stubs.m`, `_tools/jinsb_mock/*`, `_tools/mcp_manifest_test.py`, `_tools/gen_mcp_manifest.py` | テストとして持っていける |

v3-clean アプリ（バックエンド A）は従来どおり `KRWEngine.xcodeproj` でビルド・動作する。
`kre_backend_terminus.m` は C コンストラクタで自動インストールし、`engine_bridge.m`
は `KREEngineRuntimeSetReadyProvider` に `KREBackendTerminusExploitReady()` を登録する
ので、`KREExploitReady()` の意味（KRW ready + layout 解決済み）は変わらない。

---

## 2. バックエンド抽象化の概要

`engine/kre_kernel_backend.h` の function table は最小関数群:

| op | 意味 |
| --- | --- |
| `isReady(ctx)` | カーネル R/W セッションが開いているか |
| `kread(ctx, kaddr, out, size)` / `kwrite(...)` | カーネル R/W（0 = 成功） |
| `kernelBase(ctx)` / `kernelSlide(ctx)` | 実行時カーネルベース / スライド |
| `lastError(ctx)` | 直近エラー文字列 |
| `getOffsets(ctx, &offsets)` | 実行中カーネルの `KREKernelOffsets`（レイアウト未解決なら NO） |
| `pidHashDescriptor(ctx, &runtimeAddr)` | 実行時 PID-hash descriptor（任意） |
| `physicalApertureGlobals(ctx, &countPtr, &tablePtr)` | 物理アパーチャ globals の実行時アドレス（任意。`mapPhysical` を実装する場合は不要） |
| `mapPhysical(ctx, physical, &alias)` | 物理→カーネル別名の直接変換（任意。NULL なら engine 側が aperture globals + kread で行う） |
| `resolveProc(ctx, pid, &proc, &err)` | プロセス解決フック（任意。NULL なら汎用 PID-hash → allproc フォールバック） |
| `carrierName(ctx)` | status 用キャリア名（任意） |

`KREKernelOffsets` は task→map、map→pmap、pmap root offsets、vm_map / vm_map_entry
レイアウト、proc/name/ucred offsets を保持する。24B156（iOS 27）のデフォルト値は
`KREKernelOffsetsDefault24B156()` にある。

- バックエンド A: `kre_backend_terminus.m` が `RCDemoCurrentLayout()` から offsets を埋め、
  `RCDemoResolveProcByPID` を `resolveProc` に、`krw_pid_hash_descriptor` /
  `krw_physical_aperture_globals` をそのまま供給する。
- バックエンド B: `kre_backend_jinsb.m` が `krw_process_layout()` + 自己校正で offsets を埋める。

エンジン側（`engine_mem` / `engine_process` / `h5gg_engine` / `engine_mcp_dispatch`）は
`KREKernelBackendCurrent()` のみを参照し、`krw_*` や `demo_target` を直接呼ばない。

---

## 3. jinsb 側に足すべき関数・変更

`engine/kre_backend_jinsb.m` は jinsb の既存 API に加えて、以下 2 関数を呼ぶ。
不足するとリンクエラーになるので、jinsb の `jinsb/terminus/krw/krw_ext.h` と
`krw_ext.m` に追加する（`krw_ext.h` は `krw.h` を import 済み）。

### 3.1 `krw_pid_hash_descriptor`

```objc
// krw_ext.h
/// 実行時（スライド済み）PID-hash descriptor のアドレス。
/// 解決できなければ KRWStatusNotReady を返す。
int krw_pid_hash_descriptor(uint64_t *address);
```

```objc
// krw_ext.m（v3-clean sources/krw/krw_private.m と同じ実装）
int krw_pid_hash_descriptor(uint64_t *address) {
    NSRecursiveLock *lock = KRWAPILock();
    [lock lock];
    @try {
        KRWContext *context = KRWAPIContext();
        uint64_t runtime = 0;
        if (!address) {
            return KRWAPISetError(KRWStatusInvalidArgument,
                                  @"missing PID-hash output");
        }
        if (!context.primitiveActive ||
            context->_target.socketPIDHashDescriptor == 0 ||
            __builtin_add_overflow(context->_target.socketPIDHashDescriptor,
                                   context.slide, &runtime)) {
            return KRWAPISetError(KRWStatusNotReady,
                @"resolved PID-hash descriptor is unavailable");
        }
        *address = runtime;
        KRWAPIClearError();
        return KRWStatusOK;
    } @finally {
        [lock unlock];
    }
}
```

### 3.2 `krw_physical_aperture_globals`

```objc
// krw_ext.h
/// 実行時（スライド済み）物理アパーチャ globals のアドレス。
/// countPointerAddress は「ライブ range 数」を保持するワードへのポインタ、
/// tablePointerAddress は range テーブル（24 バイト × rangeCount）へのポインタ。
int krw_physical_aperture_globals(uint64_t *countPointerAddress,
                                  uint64_t *tablePointerAddress);
```

```objc
// krw_ext.m（v3-clean sources/krw/krw_private.m と同じ実装）
int krw_physical_aperture_globals(uint64_t *countPointerAddress,
                                  uint64_t *tablePointerAddress) {
    NSRecursiveLock *lock = KRWAPILock();
    [lock lock];
    @try {
        KRWContext *context = KRWAPIContext();
        uint64_t countRuntime = 0;
        uint64_t tableRuntime = 0;
        if (!countPointerAddress || !tablePointerAddress) {
            return KRWAPISetError(KRWStatusInvalidArgument,
                                  @"missing physical-aperture outputs");
        }
        if (!context.primitiveActive ||
            context->_target.socketApertureCountPointer == 0 ||
            context->_target.socketApertureTablePointer == 0 ||
            __builtin_add_overflow(
                context->_target.socketApertureCountPointer,
                context.slide, &countRuntime) ||
            __builtin_add_overflow(
                context->_target.socketApertureTablePointer,
                context.slide, &tableRuntime)) {
            return KRWAPISetError(KRWStatusNotReady,
                @"resolved physical-aperture globals are unavailable");
        }
        *countPointerAddress = countRuntime;
        *tablePointerAddress = tableRuntime;
        KRWAPIClearError();
        return KRWStatusOK;
    } @finally {
        [lock unlock];
    }
}
```

jinsb の `KRWContext` は `@package` ivar を持つので `krw_ext.m` から
`context->_target` にアクセスできる（既存 `krw_ext.m` も `_target` を参照している）。
`krw_ext.m` が `krw_internal.h` を import していない場合は追加する。

### 3.3 任意: キャリア名 / ネイティブ pm walk

- `kre_backend_jinsb.m` は carrier 名に既存の `krw_ext_socket_carrier()` を使う。
  v3-clean と同じ `BOOL krw_uses_socket_carrier(void)` を足すなら
  `return krw_ext_socket_carrier();` でよい（必須ではない）。
- エンジン側の `KREKernelOffsets` は以下を要求する:
  - `krw_process_layout()` から: `allproc`（**unslid**）, `procPidOffset`, `procROOffset`, `procROCredOffset`
  - 24B156 デフォルト: `procROTask=0x8`, `taskMap=0x28`, `vmMapPmap=0x58`,
    `pmapRootVA=0`, `pmapRootPA=8`,
    `vmMapHdr=0`, `vmMapHdrNext=0`, `vmMapHdrNEntries=0x28`,
    `vmEntryNext=0x8`, `vmEntryStart=0x10`, `vmEntryEnd=0x18`,
    `vmEntryObject=0x28`, `vmEntryFlags=0x38`, `vmEntryProtShift=4`, `vmEntryProtMask=7`,
    `ucredUid=0x18`, `ucredGid=0x28`, `procPidHashLink=0xa0`
  - 自己校正: `fc_proc()` の自プロセスから `p_comm`/`p_name`（0x55c/0x56d と
    0x500〜0x600 スキャン）と `p_uid`/`p_gid`（0x20〜0x60 の getuid()/getgid() 一致）
    を求める。見つからなければ ucred チェーンまたは 24B156 デフォルトへフォールバック。
  - `KREJinsbValidateLayout()` が `selfProc -> proc_ro -> task -> map -> pmap ->
    rootVA/rootPA` の読み出しを検証し、失敗時は **fail closed**（オフセット未解決）にする。
- 対応カーネルが 24B156 以外なら、`KREKernelOffsets` を返す jinsb 側関数
  （例: `BOOL krw_engine_offsets(KREKernelOffsets *out)`）を `krw_ext.*` に追加し、
  `KREJinsbResolveOffsets()` から呼ぶのが確実。KPF にフィールドを足すか、KPF とは
  別に 24B156 検証済み定数 + 自己校正を使う。
- ネイティブ pm walk を jinsb 側で持つ場合も、`kread`/`kwrite`/`getOffsets`/
  `physicalApertureGlobals` の 4 点は同じ契約で実装すればエンジン側の
  `engine_mem` walk をそのまま使える（必須の追加は 3.1 と 3.2 のみ）。

### 3.4 重要な既知ギャップ: jinsb terminus のバージョン差（42bit カーネル）

- v3-clean の `sources/krw` は **42bit カーネル + 物理アパーチャ pm walk** 対応済み
  （`target.m` の `socketCompatible` が `addressPrefix == 0xffffff || 0xfffffe`、
  `krw_socket.m` が 42bit MTE tag を扱う）。
- jinsb の `jinsb/terminus/{krw,kaslr}` はそれより**古い fork** で、
  `socketCompatible` は 39bit のみ（`(layout->staticKernelBase >> 40) == 0xffffff`）、
  `SocketPreflightPointer()` も 39bit 固定。`krw_pid_hash_descriptor` /
  `krw_physical_aperture_globals` も未公開（`_target` には値がある）。
- `engine/engine_mem.m` の pm_read/vm_map walk は `offsets.kernelVaBits == 42` を要求する
  （iPhone18,3 / iOS 27.2.1 24B156 は 42bit）。したがって jinsb で pm_read を動かすには:

**推奨（A）: jinsb の terminus を v3-clean の `sources/{krw,kaslr}` に同期する**
  1. `jinsb/terminus/krw` と `jinsb/terminus/kaslr` を v3-clean の
     `sources/krw` / `sources/kaslr` で置き換える（`terminus/resources/*.hwx` や
     `third_party` も対応する v3-clean 版に合わせる）。
  2. jinsb 独自の `krw_ext.h/.m`, `sandbox_token.h/.m`, `../kpf/*` と
     `[ext]` マーカー箇所（`krw_socket.m`, `krw.m`, `target.m`, `transport.m` 等）を
     新しい terminus に再適用する。
  3. v3-clean 版 `krw_private.h/.m` には `krw_pid_hash_descriptor` /
     `krw_physical_aperture_globals` が最初からあるので、`kre_backend_jinsb.m` は
     `krw_ext.h` から見えるように re-export するだけでよい（`jinsb` 側の既存コードは
     `krw_ext_*` を使い続ける）。
  4. 同期後は `jinsb/terminus/krw/krw.h` の API と `Kernel.m` の呼び出し
     （`krw_init`, `krw_process_layout`, `krw_kread_bulk_session_begin`, `krw_deinit`）が
     互換であることを確認する。

**代替（B）: jinsb の terminus を維持する**
  - 3.1 / 3.2 を追加し、42bit カーネルで `KRWFindSocketGlobals()` が
    `socketPIDHashDescriptor` / `socketAperture*` を導出できるか実機で確認する。
    古い `KRWFindSocketGlobals` / `KRWFindAperture` は 42bit アドレス帯を前提に
    していないため、導出できない場合は v3-clean の `kaslr/kernel_layout.c` の
    該当差分（`KRWFindAperture` / `KRWFindSocketGlobals` / `addressPrefix` 周り）と
    `krw_socket.m` の 42bit 対応をバックポートする。
  - それでも 42bit socket carrier が使えない場合、ANE carrier のまま
    `krw_kreadbuf` で物理アパーチャ別名（`0xfffffd...`）を読むことになる。
    実機で速度・安定性・panic 有無を必ず検証する（未検証の想定パス）。

---

## 4. jinsb の Xcode プロジェクトへの追加

`jinsb.xcodeproj` のアプリターゲットに以下を追加する（`Sources` ビルドフェーズに `.m`/`.c`、
ヘッダはグループのみ）。**バックエンド A と v3-clean の Terminus は追加しない**。

- `engine/`:
  `kre_kernel_backend.h/.m`, `kre_backend_jinsb.h/.m`,
  `kre_engine_runtime.h/.m`, `kre_engine_util.h/.m`,
  `engine_mem.h/.m`, `engine_process.h/.m`,
  `pm_walk.h/.c`, `proc_util.h/.c`,
  `h5gg_engine.h/.m`,
  `engine_mcp_dispatch.h/.m`,
  `hud_stage.h/.c`, `engine_log.h`（実装は §5）
- `Floating/`:
  `FloatingHUD.h/.m`, `FloatingSystem.h/.m`（実オーバーレイ実装がある場合は
  その実装を `FloatingSystem.h`/`FloatingHUD.h` の契約に合わせる）
- Header Search Paths に `$(SRCROOT)/engine`, `$(SRCROOT)/Floating`,
  jinsb の `Kernel.h` がある `$(SRCROOT)/jinsb` と terminus の
  `jinsb/terminus/krw`（`krw_ext.h` 用）を追加。
- 追加フレームワーク: `Foundation`（既存で足りる）。`JavaScriptCore` は
  スキャンコアには不要（`engine_js.m` を持ち込む場合のみ）。
- `kre_backend_jinsb.m` は `Kernel.h` と `krw_ext.h` が見えると自動で有効になり、
  C コンストラクタでバックエンド B をインストールする。jinsb のセッション開始時に
  `KREBackendJinsbResetLayout()`（または `KREBackendJinsbInstall()`）を呼ぶ。
- `jinsb.xcodeproj` の既存の arm64e / arm64e.x1 2 スライス構成は維持する。

---

## 5. jinsb 側の接着コード（初期化・ログ・状態）

jinsb の `kernel_run()` フック内で KRW 初期化・`krw_process_layout()` 成功後、
MCP サーバを動かす前に以下を行う（MCP をフック外で常駐させる場合は、セッションを
開いたままにするか、リクエストごとに開いて `KREBackendJinsbResetLayout()` する）。

```objc
// 1. バックエンド B を有効化（レイアウトキャッシュもクリア）
KREBackendJinsbInstall();  // = KREBackendJinsbResetLayout() + 現在の backend に設定

// 2. アプリ固有の version を通知（任意）
KREEngineRuntimeSetVersion(@"jinsb-engine-port-1");

// 3. exploit ready の判定を jinsb 側に合わせる（任意）
//    未設定なら KREEngineReady() == krw_is_ready()。
//    layout 解決まで ready にしたくない場合は provider を登録する。
KREEngineRuntimeSetReadyProvider(my_ready_provider, NULL);

// 4. engine_status に jinsb の MCP / overlay 情報を追加（任意）
KREEngineRuntimeSetStatusExtrasProvider(my_status_extras_provider, NULL);

// 5. 初期状態: 書き込みゲートは閉じる / attach は未設定
KRESetWriteAccess(NO);
KRESetAttachedProcessInfo(0, nil, 0, 0, 0);
```

- `KRELogWrite` / `KRELogFormat` / `KRELogFootprint` / `KREDeviceSummary` は
  jinsb の `app_log()` などへ薄く実装する（`engine/engine_log.h` の宣言を満たす）。
  ホストテストでは `_tools/host_stubs.m` が同じ役割。
- `KRESetAttachedProcessInfo(pid, name, uid, gid, kaddr)` は
  ・jinsb のプロセス一覧 UI で選択したとき
  ・MCP `attach` ツール
  の両方から呼ばれる。`KREListProcesses*`（`KREEngineMCPDispatch` の `attach` が使用）が
  pid→proc(kaddr) を返すので、MCP の `attach` だけで完結する。
- stop / background cleanup では `KRESetWriteAccess(NO)`、`KREH5GGClearResults()`、
  `KRESetAttachedProcessInfo(0, nil, 0, 0, 0)`、`KREEngineRuntimeReset()` を
  **`krw_deinit()` より前**に呼び、jinsb のフック・ポンプを止める。

---

## 6. MCP サーバへの接続

### 6.1 ツール一覧・マニフェスト

- マニフェスト: `engine/engine_mcp_manifest.json`（12 ツール）
  - `engine_status`, `list_processes`, `attach`, `list_regions`,
    `read_memory`, `write_memory`, `get_value`, `set_value`,
    `scan_number`, `get_results`, `clear_results`, `write_gate`
- 実行時にも `KREEngineMCPToolDefinitions()`（`name`/`description`/`inputSchema` の
  NSArray）と `KREEngineMCPManifestJSON()` を取得できる。jinsb の MCP サーバは
  どちらかを `tools/list` に使えば schema が一致する。
- ツール名・引数 schema は v3-clean の既存 MCP クライアント
  （`_tools/mcp_client.py` 等）と互換。v3-clean の `mcp_server.m` も
  コア 12 ツールを `KREEngineMCPDispatch` に委譲している（重複なし）。

### 6.2 `tools/call` の呼び出し方

```objc
NSString *argumentsJSON = /* JSON-RPC params.arguments を JSON 文字列化（無ければ @"{}"） */;
NSString *resultJSON = KREEngineMCPDispatch(toolName, argumentsJSON);
```

`resultJSON` は次のエンベロープ:

```json
{
  "ok": true,
  "tool": "get_value",
  "isError": false,
  "content": [{"type": "text", "text": "123"}],
  "structured": {"pid": 501, "addr": "0x...", "type": "I32", "value": "123"}
}
```

jinsb の MCP サーバは JSON をパースし、`content` と `isError` をそのまま MCP の
`tools/call` result として返せばよい（`structured` はログ/内部利用向け）。
`structured` は JSON を返すツール（`engine_status`, `list_processes`, `attach`,
`list_regions`, `read_memory`, `write_memory`, `get_value`, `set_value`,
`scan_number`, `get_results`, `write_gate`）に付く。テキストだけの
`clear_results` には無い。

- 引数 JSON が不正 / オブジェクトでない場合は `isError:true` のエンベロープを返す。
- 未知のツール名は `isError:true`, `text="unknown tool: ..."`。
- `engine_status` は jinsb が登録した `KREEngineRuntimeSetStatusExtrasProvider` の
  値をコアフィールドに上書きマージする。jinsb 側で `mcpRunning`/`mcpPort`/
  `mcpEndpoint`/`overlay`/`exploitStage` などを返す provider を登録すると
  v3-clean と同等の status になる。
- `write_gate` はグローバル書き込みゲートを開閉する（既定は read-only）。
  `enabled=true` は KRW セッションが ready なときだけ成功する。MCP の Bearer トークン
  認証は jinsb 側サーバの責務。**MCP 経由で書き込みを許可するポリシーは jinsb 側で
  明示 opt-in にし、既定で `write_gate` を拒否/非公開にしてもよい**。閉じる操作
  （`enabled=false`）は常に許可される。
- 各ツールの挙動は v3-clean と同一:
  - `attach`: pid または name（完全一致優先、大文字小文字無視、複数一致はエラー）。
    `kernel_task (pid 0)` は拒否。成功時はスキャン結果をクリアし attach 状態を更新。
  - `read_memory`: 最大 65536 バイト。hex + ASCII ダンプを text に返す。
  - `write_memory` / `set_value`: 書き込みゲート閉時は拒否。書き込み後 readback 検証。
  - `scan_number`: `mode=auto|new|next`、`value`/`type` 必須。`start`/`end`/`maxBytes` 任意。
  - `get_results`: `count`（既定 100、最大 10000）、`offset`。
  - `list_regions`: `pid` 省略時は attach 中プロセス。regions と Mach-O modules。
  - `get_value`: I8/U8/I16/U16/I32/U32/I64/U64/F32/F64。

### 6.3 エラー文字列の互換

v3-clean クライアントが期待する主なエラー文字列は維持している:
`KRW is not ready; run Run Exploit first.`、`no process attached (pass pid or call attach)`、
`read-only mode: enable memory writes (opt-in) in KRW Engine Settings first.`、
`kernel_task (pid 0) ...`、`scan_number requires value and type` など。
jinsb 側で文言を変えたい場合は `engine_mcp_dispatch.m` の該当箇所を調整する。

---

## 7. 共存（Coexistence）と panic 回避の注意

1. **1 プロセス 1 Terminus セッション**。jinsb の `jinsb/terminus/*` と v3-clean の
   `sources/krw` / `sources/kaslr` を**同時にリンクしない**。バックエンド A
   （`kre_backend_terminus.m`, `demo_target.m`）も jinsb には入れない。
   `krw_kreadbuf`/`krw_kwritebuf` 等のシンボル重複、パッチの二重適用、
   片方の `krw_deinit` によるソケット receive queue 復元ミスはカーネル panic に直結する。
2. **セッション寿命**: jinsb の `kernel_run(hook)` はセッションを開いて hook 後に閉じる。
   エンジンの pm_read / scan / MCP は**セッションが開いている間**に実行する必要がある。
   - 常駐 MCP サーバを動かすなら、jinsb 側で KRW セッションを保持する設計にする
     （`kernel_run` の hook 内で MCP を走らせる、またはセッションを開いたままにする）。
   - リクエストごとに開閉するなら、閉じる前にすべてのエンジン操作を完了させ、
     再オープン時に `KREBackendJinsbResetLayout()` を呼ぶ。
   - エンジン側から `krw_init` / `krw_deinit` を**絶対に呼ばない**（`kre_backend_jinsb.m` は
     呼ばない）。`krw_kread_bulk_session_begin()` と `end()` は jinsb 側で必ずペアにし、
     スレッドをまたいで保持しない。
3. **書き込みゲートの分離**: `KRESetWriteAccess` は**ターゲットプロセスのユーザメモリ**
   （MCP `write_memory`/`set_value`、JS `setValue`/`editAll`）だけを守る。
   jinsb の `fc_kwrite64` / Inject / Hook によるカーネル書き込みは別権限であり、
   Floating System 開始は別の明示 opt-in にする。エンジン API / MCP `write_gate` で
   jinsb のカーネル書き込みを許可してはならない。停止・バックグラウンド移行・
   `krw_deinit` 前に必ずゲートを閉じる。
4. **カーネル読み出しアドレス検証（panic 回避）**:
   - `krw_kreadbuf` は canonical kernel address チェックしかしない。マップされていない
     カーネルアドレスを読むと panic し得る。jinsb の `fc_kread` は `addr_ok` で
     カーネルイメージ/ヒープ窓を検査するので、jinsb 側の追加経路では `fc_kread` を使う。
     エンジン側は `KREKernelIsKernelPointer` / `KREKernelIsAperturePointer` と
     `KREKernelPointerForAccess` で 39/42bit + MTE tag を検証し、aperture range の
     境界・16KiB アライン・ページ数を検査してから別名を読む。
   - レイアウト offsets は必ず検証する: `KREJinsbValidateLayout()` が
     `selfProc -> proc_ro -> task -> map -> pmap -> root` を読み、失敗したら
     pm_read を実行しない（fail closed）。KPF の `krw_process_layout()` が NO なら
     オフセット未解決としてエラーを返す。
   - **42bit 要件**: `engine_mem.m` は `offsets.kernelVaBits == 42` 以外を拒否する。
     39bit カーネルで動かしても pm read は失敗する（jinsb の対応カーネルを確認）。
   - `KREPMRead` は 1 回最大 1 MiB、書き込みは readback 検証付き。スキャンは
     書み込み可能領域のみ・予算/時間/件数上限あり（16 MiB 既定、最大 256 MiB、90 秒、20 万件）。
5. **ソケットキャリアのライフサイクル**: jinsb の `krw_deinit` はアプリ所有の
   receive-queue ソケットを閉じる前にカーネルの 6 ワードを復元する。ソケットを先に
   close すると panic する。`FloatingSystemStop` → エンジン停止/ゲート close →
   `krw_deinit` の順を守る。MCP の `stop_exploit` 相当を jinsb に実装する場合も同じ順。
6. **スレッド直列化**: ANE/ソケットキャリアの読み書きは重い。jinsb の MCP サーバは
   リクエストを直列処理し（v3-clean の HTTP サーバも accept スレッドで直列）、
   エンジン API は複数スレッドから同時に呼ばない。`KREKernelBackendSetCurrent` は
   サーバ起動前に 1 回だけ行う。
7. **arm64e / arm64e.x1**: jinsb の 2 スライス構成を維持する。x1 システムでは
   `arm64e.x1` スライスでカーネル層とブリッジを動かす必要がある。
8. **ライセンス**: jinsb / Terminus は GPL-3.0。`engine/` から持ち込むファイルと
   H5GG 互換スキャン API の由来（MIT ドキュメント等）の表記を維持する。
   `kre_backend_jinsb.m` は jinsb の `Kernel.h` を呼ぶ薄い層で、Terminus 本体は
   jinsb 側のものをそのまま使う。

---

## 8. テストと検証

v3-clean 側 CI（`.github/workflows/build.yml`）で以下を実行する:

1. 既存ホストテスト: `pm_walk_test`, `hud_stage_test`, `proc_util_test`
2. 新規 MCP マニフェスト静的テスト: `python3 _tools/mcp_manifest_test.py`
3. 新規ホスト単体テスト（macOS / clang / Foundation）:
   `_tools/engine_host_test.m` + `_tools/jinsb_mock/*` + `_tools/host_stubs.m`
   - モックカーネルメモリ上の `KREKernelBackend` で
     `KREPMRead`/`KREPMWrite`（ゲート開閉）/`KRERegions`/`KRESnapshotProcessesMatching`
     （allproc / PID hash、フィルタ、uid/gid、nameSource）を検証
   - `h5gg_engine` スキャンコア（first/next/results/getValue/setValue/editAll 相当）を検証
   - `KREEngineMCPDispatch` の全 12 ツール、エラー系、`resultEnvelope`、status extras マージ、
     ランタイムマニフェストと `engine_mcp_manifest.json` の一致を検証
   - `KRE_JINSB_PORT` + `_tools/jinsb_mock/*` でバックエンド B アダプタを実コンパイルし、
     offsets 解決・自己校正・`KREPMRead`/`KRERegions`/スナップショット・
     PID hash 不能時の allproc フォールバック・layout キャッシュリセットを検証
4. 既存の静的チェック `clean_app_test.py`, `validate_project.py`
5. Xcode `KRWEngine` Release arm64e ビルド＋ 2 スライス IPA パッケージ（v3-clean 既存動作）

jinsb へ持ち込んだ後は、jinsb 側で同じホストテストを回し、実機では
「attach → list_regions → read_memory → get_value → scan_number → write_gate 有効化 →
set_value → write_gate 無効化 → 停止」を MCP クライアント（`_tools/mcp_client.py` 相当）
で確認する。実機検証はこのタスクの範囲外。

---

## 9. 未解決の設計論点

1. **jinsb terminus の 42bit 対応**: §3.4 の推奨 A（v3-clean terminus 同期）か代替 B
   （42bit 差分バックポート）をどちらにするかは jinsb fork 側の判断。42bit カーネルで
   物理アパーチャが導出できない場合、pm_read は動かない（未検証）。
2. **常駐 MCP と `kernel_run` の寿命**: jinsb は `kernel_run` で開閉する設計のため、
   MCP を常駐させるならセッション保持の設計変更が必要。セッションを開いたまま
   MCP スレッドを動かすのが最も単純だが、jinsb の Inject/Pump と排他・バックグラウンド
   時間切れ・`krw_deinit` 順序を実機で確認する必要がある。
3. **offsets の一般化**: 現在のバックエンド B は 24B156 の task/map/pmap/vm_map
   オフセットをデフォルトにしている（KPF は allproc/proc/cred/sandbox のみ導出）。
   将来カーネルや別機種に広げるなら、jinsb の KPF に task/pmap/vm_map/proc name
   オフセットを追加し、`KREKernelOffsets` を返す関数を jinsb 側に設けるのが望ましい。
4. **jinsb の kernel write とエンジンの write gate**: MCP `write_gate` はターゲット
   メモリ用。jinsb の Inject/Hook 用カーネル書き込みの opt-in と UI は別設計。
5. **H5GG/JSC 脳**: 今回のスコープ外。`engine/engine_js.m` と `h5gg_engine.m` の
   `h5gg.*`/`hud.*` コマンドディスパッチは v3-clean 用に残しているが、jinsb へは
   スキャンコア（`KREH5GGSearchNumber` 等）のみ持ち込む想定。将来必要になれば
   `engine_js.m` をポータブル化（`KREBrainEvalJS` 等）して追加する。
6. **マニフェストのバージョン**: `engine_mcp_manifest.json` の `version` は現在
   `3.0.0` 固定。jinsb 側で `KREEngineRuntimeSetVersion` を変えた場合、
   ランタイムの `KREEngineMCPManifestJSON()` とファイルの version がずれるため、
   必要なら生成スクリプト `_tools/gen_mcp_manifest.py` の version も更新する。
