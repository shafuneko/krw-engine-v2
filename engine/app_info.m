#import "app_info.h"

#import "engine_log.h"

#import <objc/message.h>
#import <objc/runtime.h>
#import <dlfcn.h>

static const NSTimeInterval kKREAppInfoCacheSeconds = 15.0;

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

static id KREAppSend(id object, NSString *selectorName) {
    if (!object) return nil;
    SEL selector = NSSelectorFromString(selectorName);
    if (![object respondsToSelector:selector]) return nil;
    return ((id (*)(id, SEL))objc_msgSend)(object, selector);
}

static Class KREAppWorkspaceClass(void) {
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
    return Nil;
}

static NSString *KREAppNormalizePath(NSString *path) {
    if (![path isKindOfClass:NSString.class] || path.length == 0) return nil;
    NSString *normalized = [path stringByStandardizingPath];
    if ([normalized hasPrefix:@"//"]) {
        while ([normalized hasPrefix:@"//"]) {
            normalized = [normalized substringFromIndex:1];
        }
    }
    // Kernel vnode paths and libproc paths can differ by the /private prefix
    // (/var vs /private/var). Normalize both to the /var form for matching.
    if ([normalized hasPrefix:@"/private/"]) {
        normalized = [normalized substringFromIndex:@"/private".length];
    }
    return normalized.length ? normalized : nil;
}

static NSString *KREAppStringForSelector(id object, NSArray<NSString *> *names) {
    for (NSString *name in names) {
        id value = KREAppSend(object, name);
        if ([value isKindOfClass:NSString.class] && [(NSString *)value length]) {
            return value;
        }
    }
    return nil;
}

static NSString *KREAppPathForSelector(id object, NSArray<NSString *> *names) {
    for (NSString *name in names) {
        id value = KREAppSend(object, name);
        if ([value isKindOfClass:NSURL.class]) {
            NSString *path = [(NSURL *)value path];
            if (path.length) return path;
        } else if ([value isKindOfClass:NSString.class] && [(NSString *)value length]) {
            return value;
        }
    }
    return nil;
}

static void KREAppInfoBuildCacheLocked(void) {
    NSMutableDictionary<NSString *, NSDictionary<NSString *, NSString *> *> *byExec =
        [NSMutableDictionary dictionary];
    NSMutableArray<NSDictionary *> *containers = [NSMutableArray array];
    NSMutableDictionary<NSString *, NSMutableArray<NSDictionary *> *> *byName =
        [NSMutableDictionary dictionary];
    NSUInteger proxyCount = 0;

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
            for (id app in apps) {
                @autoreleasepool {
                    NSString *bundleID = KREAppStringForSelector(app,
                        @[@"bundleIdentifier"]);
                    if (!bundleID.length) continue;
                    NSString *displayName = KREAppStringForSelector(app,
                        @[@"localizedName", @"displayName", @"itemName"]);
                    NSDictionary<NSString *, NSString *> *info = @{
                        @"bundleIdentifier": bundleID,
                        @"displayName": displayName ?: @"",
                    };
                    NSString *execPath = KREAppPathForSelector(app,
                        @[@"executableURL", @"executablePath"]);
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
                    NSString *bundlePath = KREAppPathForSelector(app,
                        @[@"bundleURL"]);
                    NSString *containerPath = KREAppPathForSelector(app,
                        @[@"bundleContainerURL"]);
                    for (NSString *prefixPath in @[bundlePath ?: @"",
                                                    containerPath ?: @""]) {
                        NSString *normPrefix = KREAppNormalizePath(prefixPath);
                        BOOL specificPrefix =
                            [normPrefix containsString:@".app"] ||
                            [normPrefix containsString:@"Bundle/Application"] ||
                            [normPrefix containsString:@"/Containers/"];
                        if (normPrefix.length && specificPrefix) {
                            [containers addObject:@{
                                @"prefix": normPrefix,
                                @"info": info,
                            }];
                        }
                    }
                }
            }
        }
    } @catch (__unused NSException *exception) {
        KRELogWrite(@"[apps] LSApplicationWorkspace lookup failed");
    }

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
    gBuiltAt = [[NSDate date] timeIntervalSince1970];
    if (proxyCount != gLastProxyCount || byExec.count != gLastExecCount) {
        gLastProxyCount = proxyCount;
        gLastExecCount = byExec.count;
        KRELogFormat(@"[apps] LSApplicationWorkspace proxies=%lu mappedExec=%lu containers=%lu",
            (unsigned long)proxyCount, (unsigned long)byExec.count,
            (unsigned long)containers.count);
    }
}

static void KREAppInfoEnsureCacheLocked(void) {
    NSTimeInterval now = [[NSDate date] timeIntervalSince1970];
    if (gByExec != nil && (now - gBuiltAt) < kKREAppInfoCacheSeconds) return;
    KREAppInfoBuildCacheLocked();
}

static NSDictionary<NSString *, NSString *> *
KREAppInfoBundleFallbackLocked(NSString *normalizedPath) {
    NSRange appRange = [normalizedPath rangeOfString:@".app/"
                                             options:NSBackwardsSearch];
    NSString *appPath = nil;
    if (appRange.location != NSNotFound) {
        appPath = [normalizedPath substringToIndex:
            appRange.location + appRange.length - 1];
    } else if ([normalizedPath hasSuffix:@".app"]) {
        appPath = normalizedPath;
    }
    if (!appPath.length) return nil;
    if (gBundleFallback[appPath]) return gBundleFallback[appPath];
    NSDictionary<NSString *, NSString *> *info = nil;
    @try {
        NSArray<NSString *> *candidates = @[appPath,
            [@"/private" stringByAppendingString:appPath]];
        for (NSString *candidate in candidates) {
            NSBundle *bundle = [NSBundle bundleWithPath:candidate];
            if (!bundle) continue;
            NSString *bundleID = bundle.bundleIdentifier;
            NSString *displayName = [bundle objectForInfoDictionaryKey:
                @"CFBundleDisplayName"];
            if (![displayName isKindOfClass:NSString.class] || !displayName.length) {
                displayName = [bundle objectForInfoDictionaryKey:@"CFBundleName"];
            }
            if (![displayName isKindOfClass:NSString.class] || !displayName.length) {
                displayName = @"";
            }
            if (bundleID.length || displayName.length) {
                info = @{
                    @"bundleIdentifier": bundleID ?: @"",
                    @"displayName": displayName ?: @"",
                };
                break;
            }
        }
    } @catch (__unused NSException *exception) {
        info = nil;
    }
    if (info) gBundleFallback[appPath] = info;
    return info;
}

NSDictionary<NSString *, NSString *> *
KREAppInfoLookup(NSString *path, NSString *executableName) {
    NSString *normalized = KREAppNormalizePath(path);
    NSString *nameKey = executableName.length ?
        executableName.lastPathComponent.lowercaseString : nil;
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
                if ([normalized isEqualToString:prefix] ||
                    [normalized hasPrefix:[prefix stringByAppendingString:@"/"]]) {
                    return entry[@"info"];
                }
            }
        }
        for (NSString *candidate in @[(nameKey ?: @""),
                                     (normalized.lastPathComponent.lowercaseString ?: @"")]) {
            if (!candidate.length) continue;
            NSDictionary<NSString *, NSString *> *info = gUniqueByName[candidate];
            if (info) return info;
        }
        if (normalized.length) {
            NSDictionary<NSString *, NSString *> *info =
                KREAppInfoBundleFallbackLocked(normalized);
            if (info) return info;
        }
        return nil;
    } @finally {
        [lock unlock];
    }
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
    } @finally {
        [lock unlock];
    }
}
