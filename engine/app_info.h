#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// Best-effort installed-app metadata lookup for process rows. All
/// LSApplicationWorkspace / NSBundle work is executed on the main thread
/// (callers on other threads hand off asynchronously with a 1.5 s bounded wait
/// and fall back to nil on timeout). Result:
///   @"bundleIdentifier" NSString
///   @"displayName" NSString (may be empty)
/// Returns nil when nothing could be matched or any lookup fails.
FOUNDATION_EXPORT NSDictionary<NSString *, NSString *> * _Nullable
KREAppInfoLookup(NSString * _Nullable path, NSString * _Nullable executableName);

/// Builds/refreshes the LSApplicationWorkspace cache on the main thread
/// (synchronously when already on main, otherwise asynchronously scheduled).
FOUNDATION_EXPORT void KREAppInfoPrefetch(void);

/// Drops cached LSApplicationWorkspace / NSBundle lookups (e.g. tests).
FOUNDATION_EXPORT void KREAppInfoResetCache(void);

NS_ASSUME_NONNULL_END
