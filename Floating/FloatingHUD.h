#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// Staging/validation layer for the H5GG-compatible `hud.*` / `h5gg.hud.*`
/// API (the JS brain calls these through the native JSC bridge).
///
/// Primitives are validated and staged in memory (engine/hud_stage.c) and
/// logged; nothing is rendered in this build. FloatingHUDCommit() forwards a
/// summary to FloatingSystem's future renderer sink (HUDSetData), which is a
/// stub. When the Floating System backend lands, HUDSetData/OverlayUpdate
/// become the only render connection points; callers (JS/MCP/UI) do not
/// change.
FOUNDATION_EXPORT void FloatingHUDClear(void);

/// Stages a rectangle. `color` defaults to "#FFFFFF" when nil/empty;
/// out-of-range geometry or an invalid "#RRGGBB[AA]" color is rejected.
FOUNDATION_EXPORT BOOL FloatingHUDRect(double x, double y,
                                       double width, double height,
                                       NSString * _Nullable color,
                                       double thickness, BOOL hasThickness);

/// Stages one line of text. `color` defaults to "#FFFFFF"; `size` defaults to
/// 12 when `hasSize` is NO.
FOUNDATION_EXPORT BOOL FloatingHUDText(double x, double y, NSString *text,
                                       NSString * _Nullable color,
                                       double size, BOOL hasSize);

/// Stages a line. `color` defaults to "#FFFFFF"; `thickness` defaults to 1.5
/// when `hasThickness` is NO.
FOUNDATION_EXPORT BOOL FloatingHUDLine(double x1, double y1,
                                       double x2, double y2,
                                       NSString * _Nullable color,
                                       double thickness, BOOL hasThickness);

/// Forwards the staged counts to the Floating System renderer sink
/// (HUDSetData). Returns NO while the backend is a stub.
FOUNDATION_EXPORT BOOL FloatingHUDCommit(void);

/// Staging counters for status/MCP: boxes, texts, lines, accepted, dropped.
FOUNDATION_EXPORT NSDictionary<NSString *, id> *FloatingHUDStatus(void);

NS_ASSUME_NONNULL_END
