#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// Module boundary for the future Floating System (jinsb-style
/// Inject / Pump / Hook / Bridge / RLTweak integration).
///
/// The v3 clean app links this boundary only. The backend that injects into
/// SpringBoard and creates overlay windows / HUD renderers is not installed
/// yet: every entry point below is a stub that logs and reports "not ready".
/// See Floating/README.md and Floating/KRWAdapter.md for the integration plan.
///
/// Names follow the agreed contract:
///   FloatingSystemStart / FloatingSystemStop / FloatingSystemStatus
///   OverlayShow / OverlayHide / OverlayUpdate
///   HUDSetData
/// A future backend (jinsb Inject/Pump/Hook/Bridge + RLTweak + overlay/HUD)
/// implements these functions without changing callers (JSC brain, MCP, UI).

/// Starts the Floating System backend. The stub logs the request and returns
/// NO with an explanatory error; a future backend returns YES when Inject,
/// Pump, Hook, Bridge and the overlay/HUD renderer are ready.
FOUNDATION_EXPORT BOOL FloatingSystemStart(NSString * _Nullable * _Nullable error);

/// Stops the Floating System backend and clears overlay / HUD state. Safe to
/// call when the system was never started.
FOUNDATION_EXPORT void FloatingSystemStop(void);

/// YES only when a real renderer/injection backend is linked and ready.
FOUNDATION_EXPORT BOOL FloatingSystemIsReady(void);

/// Short human-readable status ("Not installed (stub)") for the SwiftUI UI.
FOUNDATION_EXPORT NSString *FloatingSystemStatusText(void);

/// Machine-readable status for MCP overlay_status / engine_status.
FOUNDATION_EXPORT NSDictionary<NSString *, id> *FloatingSystemStatus(void);

/// Overlay window operations (future: SpringBoard-window proxy through jinsb
/// Bridge/RLTweak, or a self-app floating scene). The stub logs and returns NO.
FOUNDATION_EXPORT BOOL OverlayShow(NSString * _Nullable identifier,
                                   NSString * _Nullable jsonConfig,
                                   NSString * _Nullable * _Nullable error);
FOUNDATION_EXPORT BOOL OverlayHide(NSString * _Nullable identifier,
                                   NSString * _Nullable * _Nullable error);
FOUNDATION_EXPORT BOOL OverlayUpdate(NSString * _Nullable identifier,
                                     NSString * _Nullable jsonPayload,
                                     NSString * _Nullable * _Nullable error);

/// HUD renderer data sink (future: transparent touch-through overlay window).
/// Accepts a JSON payload describing one frame's primitives. The stub logs
/// and returns NO. JS `hud.*` stages primitives in FloatingHUD and calls this
/// on `hud.commit()`.
FOUNDATION_EXPORT BOOL HUDSetData(NSString * _Nullable jsonPayload,
                                  NSString * _Nullable * _Nullable error);

NS_ASSUME_NONNULL_END
