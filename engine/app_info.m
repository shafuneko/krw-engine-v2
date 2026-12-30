#import "app_info.h"

#import "engine_log.h"

#import <objc/message.h>
#import <objc/runtime.h>
#import <dlfcn.h>

static const NSTimeInterval kKREAppInfoCacheSeconds = 300.0;
static const NSUInteger kKREAppMaxProxies = 512;
static const NSUInteger kKREAppMaxMappedApps = 512;
static const NSUInteger kKREAppMaxStringBytes = 256 * 1024;
static const NSUInteger kKREAppMaxBundleLookups = 8;
static const NSUInteger kKREAppMaxStringLength = 512;
static const NSUInteger kKREAppMaxPathLength = 4096;

static NSRecursiveLock *KREAppInfoLock(void) {
    static NSRecursiveLock *lock;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        lock = [NSRecursiveLock new];
        lock.name = @"KRWEngine.app-info";
    });
    return lock;
}

static NSDictionary<NSString *, NSDictionary<NSString *, NSString *> *> *gByExec;
static NSArray<NSDictionary *> *gContainers;
static NSDictionary<NSString *, NSDictionary<NSString *, NSString *> *> *gUniqueByName;
static NSMutableDictionary<NSString *, NSDictionary<NSString *, NSString *> *> *gBundleFallback;
static NSTimeInterval gBuiltAt = 0;
static NSUInteger gLastProxyCount = NSIntegerMax;
static NSUInteger gLastExecCount = NSIntegerMax;
static NSUInteger gBundleLookupCount = 0;

/// Sends a selector returning an object. All failures (including ObjC
/// exceptions from private LaunchServices proxies) are swallowed as nil.
static id KREAppSend(id object, NSString *selectorName) {
    if (!object || !selectorName.length) return nil;
    @try {
        SEL selector = NSSelectorFromString(selectorName);
        if (!selector || ![object respondsToSelector:selector]) return nil;
        return ((id (*)(id, SEL))objc_msgSend)(object, selector);
    } @catch (__unused NSException *exception) {
        return nil;
    }
}

static NSString *KREAppBoundedString(id value) {
    if (![value isKindOfClass:NSString.class]) return nil;
    NSString *text = (NSString *)value;
    if (text.length == 0) return nil;
    if (text.length > kKREAppMaxStringLength) {
        text = [text substringToIndex:kKREAppMaxStringLength];
    }
    return text.length ? text : nil;
}

static Class KREAppWorkspaceClass(void) {
    @try {
        Class cls = NSClassFromString(@"LSApplicationWorkspace");
        if (cls) return cls;
        // LSApplicationWorkspace lives in MobileCoreServices on iOS. Load it
        // lazily if another framework has not already done so.
        static const char *paths[] = {
            "/System/Library/Frameworks/MobileCoreServices.framework/MobileCoreServices",
            "/System/Library/PrivateFrameworks/MobileCoreServices.framework/MobileCoreServices",
            "/System/Library/PrivateFrameworks/LaunchServices.framework/LaunchServices",
        };
        for (size_t i = 0; i < sizeof(paths) / sizeof(paths[0]); ++i) {
            dlopen(paths[i], RTLD_LAZY);
            cls = NSClassFromString(@"LSApplicationWorkspace");
            if (cls) return cls;
        }
    } @catch (__unused NSException *exception) {
    }
    return Nil;
}

static NSString *KREAppNormalizePath(NSString *path) {
    if (![path isKindOfClass:NSString.class] || path.length == 0) return nil;
    if (path.length > kKREAppMaxPathLength) return nil;
    @try {
        NSString *normalized = [path stringByStandardizingPath];
        if (![normalized isKindOfClass:NSString.class] || !normalized.length) {
            return nil;
        }
        while ([normalized hasPrefix:@"//"]) {
            normalized = [normalized substringFromIndex:1];
        }
        // Kernel vnode paths and libproc paths can differ by the /private
        // prefix (/var vs /private/var). Normalize both for matching.
        if ([normalized hasPrefix:@"/private/"]) {
            normalized = [normalized substringFromIndex:@"/private".length];
        }
        if (!normalized.length || normalized.length > kKREAppMaxPathLength) {
            return nil;
        }
        return normalized;
    } @catch (__unused NSException *exception) {
        return nil;
    }
}

static NSString *KREAppStringForSelector(id object, NSArray<NSString *> *names) {
    for (NSString *name in names) {
        NSString *value = KREAppBoundedString(KREAppSend(object, name));
        if (value.length) return value;
    }
    return nil;
}

static NSString *KREAppPathForSelector(id object, NSArray<NSString *> *names) {
    for (NSString *name in names) {
        id value = KREAppSend(object, name);
        @try {
            if ([value isKindOfClass:NSURL.class]) {
                NSString *path = [(NSURL *)value path];
                if ([path isKindOfClass:NSString.class] && path.length &&
                    path.length <= kKREAppMaxPathLength) {
                    return path;
                }
            } else if ([value isKindOfClass:NSString.class] &&
                       [(NSString *)value length] &&
                       [(NSString *)value length] <= kKREAppMaxPathLength) {
                return value;
            }
        } @catch (__unused NSException *exception) {
        }
    }
    return nil;
}

/// Must run on the main thread.
static void KREAppInfoBuildCacheLocked(void) {
    if (![NSThread isMainThread]) return;
    NSMutableDictionary<NSString *, NSDictionary<NSString *, NSString *> *> *byExec =
        [NSMutableDictionary dictionary];
    NSMutableArray<NSDictionary *> *containers = [NSMutableArray array];
    NSMutableDictionary<NSString *, NSMutableArray<NSDictionary *> *> *byName =
        [NSMutableDictionary dictionary];
    NSUInteger proxyCount = 0;
    NSUInteger stringBytes = 0;

    @try {
        Class workspaceClass = KREAppWorkspaceClass();
        id workspace = workspaceClass ?
            KREAppSend((id)workspaceClass, @"defaultWorkspace") : nil;
        NSArray *apps = KREAppSend(workspace, @"allApplications");
        if (![apps isKindOfClass:NSArray.class] || apps.count == 0) {
            apps = KREAppSend(workspace, @"installedApplications");
        }
        if ([apps isKindOfClass:NSArray.class]) {
            proxyCount = apps.count;
            NSUInteger limit = MIN(apps.count, kKREAppMaxProxies);
            for (NSUInteger index = 0; index < limit; ++index) {
                @autoreleasepool {
                    @try {
                        id app = apps[index];
                        if (!app) continue;
                        NSString *bundleID = KREAppStringForSelector(app,
                            @[@"bundleIdentifier"]);
                        if (!bundleID.length) continue;
                        NSString *displayName = KREAppStringForSelector(app,
                            @[@"localizedName", @"displayName", @"itemName"]);
                        NSString *execPath = KREAppPathForSelector(app,
                            @[@"executableURL", @"executablePath"]);
                        NSString *bundlePath = KREAppPathForSelector(app,
                            @[@"bundleURL"]);
                        NSString *containerPath = KREAppPathForSelector(app,
                            @[@"bundleContainerURL"]);
                        NSUInteger cost = bundleID.length +
                            (displayName ?: @"").length +
                            (execPath ?: @"").length +
                            (bundlePath ?: @"").length +
                            (containerPath ?: @"").length;
                        if (byExec.count >= kKREAppMaxMappedApps ||
                            stringBytes + cost > kKREAppMaxStringBytes) {
                            break;
                        }
                        stringBytes += cost;
                        NSDictionary<NSString *, NSString *> *info = @{
                            @"bundleIdentifier": bundleID,
                            @"displayName": displayName ?: @"",
                        };
                        NSString *normExec = KREAppNormalizePath(execPath);
                        if (normExec.length) {
                            byExec[normExec] = info;
                            NSString *base = normExec.lastPathComponent.lowercaseString;
                            if (base.length) {
                                NSMutableArray<NSDictionary *> *bucket = byName[base];
                                if (!bucket) {
                                    bucket = [NSMutableArray array];
                                    byName[base] = bucket;
                                }
                                [bucket addObject:info];
                            }
                        }
                        NSArray<NSString *> *prefixPaths = @[
                            bundlePath ?: @"", containerPath ?: @"",
                        ];
                        for (NSString *prefixPath in prefixPaths) {
                            NSString *normPrefix = KREAppNormalizePath(prefixPath);
                            BOOL specificPrefix =
                                [normPrefix containsString:@".app"] ||
                                [normPrefix containsString:@"Bundle/Application"] ||
                                [normPrefix containsString:@"/Containers/"];
                            if (normPrefix.length && specificPrefix &&
                                containers.count < kKREAppMaxMappedApps * 4) {
                                [containers addObject:@{
                                    @"prefix": normPrefix,
                                    @"info": info,
                                }];
                            }
                        }
                    } @catch (__unused NSException *exception) {
                        // Skip a malformed LaunchServices proxy.
                    }
                }
            }
        }
    } @catch (__unused NSException *exception) {
        KRELogWrite(@"[apps] LSApplicationWorkspace lookup failed");
    }

    @try {
        [containers sortUsingComparator:^NSComparisonResult(id left, id right) {
            NSUInteger l = [((NSDictionary *)left)[@"prefix"] length];
            NSUInteger r = [((NSDictionary *)right)[@"prefix"] length];
            if (l > r) return NSOrderedAscending;
            if (l < r) return NSOrderedDescending;
            return NSOrderedSame;
        }];
        NSMutableDictionary<NSString *, NSDictionary<NSString *, NSString *> *> *uniqueByName =
            [NSMutableDictionary dictionary];
        for (NSString *name in byName) {
            NSArray<NSDictionary *> *bucket = byName[name];
            if (bucket.count == 1) uniqueByName[name] = bucket.firstObject;
        }
        gByExec = [byExec copy];
        gContainers = [containers copy];
        gUniqueByName = [uniqueByName copy];
        gBundleFallback = [NSMutableDictionary dictionary];
    } @catch (__unused NSException *exception) {
        gByExec = @{};
        gContainers = @[];
        gUniqueByName = @{};
        gBundleFallback = [NSMutableDictionary dictionary];
    }
    gBuiltAt = [[NSDate date] timeIntervalSince1970];
    if (proxyCount != gLastProxyCount || byExec.count != gLastExecCount) {
        gLastProxyCount = proxyCount;
        gLastExecCount = byExec.count;
        KRELogFormat(@"[apps] LSApplicationWorkspace proxies=%lu mappedExec=%lu containers=%lu",
            (unsigned long)proxyCount, (unsigned long)byExec.count,
            (unsigned long)containers.count);
    }
}

/// Must run on the main thread. Only existing cache is used off-main.
static void KREAppInfoEnsureCacheLocked(void) {
    if (![NSThread isMainThread]) return;
    NSTimeInterval now = [[NSDate date] timeIntervalSince1970];
    if (gByExec != nil && (now - gBuiltAt) < kKREAppInfoCacheSeconds) return;
    KREAppInfoBuildCacheLocked();
}

/// Must run on the main thread.
static NSDictionary<NSString *, NSString *> *
KREAppInfoBundleFallbackLocked(NSString *normalizedPath) {
    if (![NSThread isMainThread] || !normalizedPath.length) return nil;
    @try {
        NSRange appRange = [normalizedPath rangeOfString:@".app/"
                                                 options:NSBackwardsSearch];
        NSString *appPath = nil;
        if (appRange.location != NSNotFound) {
            appPath = [normalizedPath substringToIndex:
                appRange.location + appRange.length - 1];
        } else if ([normalizedPath hasSuffix:@".app"]) {
            appPath = normalizedPath;
        }
        if (!appPath.length || appPath.length > kKREAppMaxPathLength) return nil;
        NSDictionary<NSString *, NSString *> *cached = gBundleFallback[appPath];
        if (cached) return cached;
        if (gBundleLookupCount >= kKREAppMaxBundleLookups) return nil;
        gBundleLookupCount++;
        NSDictionary<NSString *, NSString *> *info = nil;
        NSArray<NSString *> *candidates = @[appPath,
            [@"/private" stringByAppendingString:appPath]];
        for (NSString *candidate in candidates) {
            NSBundle *bundle = [NSBundle bundleWithPath:candidate];
            if (!bundle) continue;
            NSString *bundleID = KREAppBoundedString(bundle.bundleIdentifier);
            NSString *displayName = KREAppBoundedString(
                [bundle objectForInfoDictionaryKey:@"CFBundleDisplayName"]);
            if (!displayName.length) {
                displayName = KREAppBoundedString(
                    [bundle objectForInfoDictionaryKey:@"CFBundleName"]);
            }
            if (bundleID.length || displayName.length) {
                info = @{
                    @"bundleIdentifier": bundleID ?: @"",
                    @"displayName": displayName ?: @"",
                };
                break;
            }
        }
        if (info) gBundleFallback[appPath] = info;
        return info;
    } @catch (__unused NSException *exception) {
        return nil;
    }
}

/// Must run on the main thread.
static NSDictionary<NSString *, NSString *> *
KREAppInfoLookupOnMain(NSString *path, NSString *executableName) {
    NSString *normalized = KREAppNormalizePath(path);
    NSString *nameKey = nil;
    @try {
        if ([executableName isKindOfClass:NSString.class] &&
            executableName.length && executableName.length <= kKREAppMaxStringLength) {
            nameKey = executableName.lastPathComponent.lowercaseString;
        }
    } @catch (__unused NSException *exception) {
        nameKey = nil;
    }
    if (!normalized.length && !nameKey.length) return nil;

    NSRecursiveLock *lock = KREAppInfoLock();
    [lock lock];
    @try {
        KREAppInfoEnsureCacheLocked();
        if (normalized.length) {
            NSDictionary<NSString *, NSString *> *info = gByExec[normalized];
            if (info) return info;
            for (NSDictionary *entry in gContainers) {
                NSString *prefix = entry[@"prefix"];
                if (![prefix isKindOfClass:NSString.class] || !prefix.length) {
                    continue;
                }
                if ([normalized isEqualToString:prefix] ||
                    [normalized hasPrefix:[prefix stringByAppendingString:@"/"]]) {
                    NSDictionary *matched = entry[@"info"];
                    if ([matched isKindOfClass:NSDictionary.class]) return matched;
                }
            }
        }
        NSString *pathBase = nil;
        if (normalized.length) {
            pathBase = normalized.lastPathComponent.lowercaseString;
        }
        NSArray<NSString *> *nameCandidates = @[
            nameKey ?: @"", pathBase ?: @"",
        ];
        for (NSString *candidate in nameCandidates) {
            if (!candidate.length) continue;
            NSDictionary<NSString *, NSString *> *info = gUniqueByName[candidate];
            if ([info isKindOfClass:NSDictionary.class]) return info;
        }
        if (normalized.length) {
            NSDictionary<NSString *, NSString *> *info =
                KREAppInfoBundleFallbackLocked(normalized);
            if ([info isKindOfClass:NSDictionary.class]) return info;
        }
        return nil;
    } @catch (__unused NSException *exception) {
        return nil;
    } @finally {
        [lock unlock];
    }
}

NSDictionary<NSString *, NSString *> *
KREAppInfoLookup(NSString *path, NSString *executableName) {
    @try {
        if ([NSThread isMainThread]) {
            return KREAppInfoLookupOnMain(path, executableName);
        }
        // Never touch LSApplicationWorkspace/NSBundle off the main thread.
        // Hand off to main with a bounded wait so a busy/blocked main thread
        // can only degrade metadata to nil, never crash or deadlock the caller.
        dispatch_semaphore_t semaphore = dispatch_semaphore_create(0);
        __block NSDictionary<NSString *, NSString *> *result = nil;
        dispatch_async(dispatch_get_main_queue(), ^{
            @try {
                result = KREAppInfoLookupOnMain(path, executableName);
            } @catch (__unused NSException *exception) {
                result = nil;
            } @finally {
                dispatch_semaphore_signal(semaphore);
            }
        });
        if (dispatch_semaphore_wait(semaphore,
                dispatch_time(DISPATCH_TIME_NOW, 1500 * NSEC_PER_MSEC)) != 0) {
            return nil;
        }
        return result;
    } @catch (__unused NSException *exception) {
        return nil;
    }
}

void KREAppInfoPrefetch(void) {
    if ([NSThread isMainThread]) {
        NSRecursiveLock *lock = KREAppInfoLock();
        [lock lock];
        @try {
            KREAppInfoEnsureCacheLocked();
        } @catch (__unused NSException *exception) {
        } @finally {
            [lock unlock];
        }
        return;
    }
    dispatch_async(dispatch_get_main_queue(), ^{
        KREAppInfoPrefetch();
    });
}

void KREAppInfoResetCache(void) {
    NSRecursiveLock *lock = KREAppInfoLock();
    [lock lock];
    @try {
        gByExec = nil;
        gContainers = nil;
        gUniqueByName = nil;
        gBundleFallback = nil;
        gBuiltAt = 0;
        gLastProxyCount = NSIntegerMax;
        gLastExecCount = NSIntegerMax;
        gBundleLookupCount = 0;
    } @finally {
        [lock unlock];
    }
}
