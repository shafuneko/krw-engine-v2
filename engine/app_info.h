#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// Best-effort installed-app metadata lookup for process rows. Uses
/// LSApplicationWorkspace (allApplications: bundleIdentifier, localizedName,
/// executableURL, bundleURL, bundleContainerURL) and falls back to reading
/// Info.plist through NSBundle when the process path contains a .app bundle.
///
/// Returns a dictionary with @"bundleIdentifier" and @"displayName" (both
/// NSString), or nil when no app metadata could be matched. Matching is done
/// against normalized paths (the /private prefix is ignored), bundle container
/// prefixes, a unique executable basename, or the .app path.
FOUNDATION_EXPORT NSDictionary<NSString *, NSString *> * _Nullable
KREAppInfoLookup(NSString * _Nullable path, NSString * _Nullable executableName);

/// Drops cached LSApplicationWorkspace / NSBundle lookups (e.g. tests).
FOUNDATION_EXPORT void KREAppInfoResetCache(void);

NS_ASSUME_NONNULL_END
