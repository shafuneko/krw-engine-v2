#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// Evaluates `source` in the persistent engine JavaScriptCore context.
/// The context exposes the H5GG-compatible `h5gg.*` API (searchNumber/next/
/// searchNearby/getResults/clearResults/setFloatTolerance/getValue/setValue/
/// editAll/getRangesList/getProcList/setTargetProc/...), `krw.*` helpers,
/// `hud.*` / `h5gg.hud.*` (staged no-op renderer placeholders wired to
/// FloatingHUD/FloatingSystem), `log()`/`console.log()`, and UI compatibility
/// stubs.
///
/// `output` is the serialized result: strings are returned verbatim, other
/// values are JSON-encoded (up to 2M characters; larger results are truncated
/// with a marker). On failure `error` contains the JavaScript exception text
/// plus line/column/stack when available.
FOUNDATION_EXPORT BOOL KREEvalJS(NSString *source,
                                 NSString * _Nullable * _Nullable output,
                                 NSString * _Nullable * _Nullable error);

/// Drops the persistent JS context; the next evaluation starts a fresh one.
FOUNDATION_EXPORT void KREResetJSContext(void);

NS_ASSUME_NONNULL_END
