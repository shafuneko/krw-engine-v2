#import "engine_process.h"

#import "app_info.h"
#import "demo_target.h"
#import "engine_log.h"
#import "krw.h"
#import "krw_private.h"
#import "proc_util.h"

#import <limits.h>
#import <stdlib.h>
#import <string.h>
#import <unistd.h>

extern int proc_pidpath(pid_t pid, void *buffer, uint32_t buffersize);

// Process credentials on the supported iOS 27 / 24B156 kernels.
// proc_ro + 0x30 -> ucred; ucred cr_posix starts at +0x18 (cr_uid), with
// cr_gid == cr_groups[0] at +0x28 (cr_label at +0x78 matches the verified
// 24B156 profile). If proc_ro/ucred cannot be resolved (e.g. SMR pointer
// format difference), fall back to struct proc p_uid/p_gid.
static const uint64_t kKREProcROUcredOffset = 0x30;
static const uint64_t kKREUcredUIDOffset = 0x18;
static const uint64_t kKREUcredGIDOffset = 0x28;
static const uint64_t kKREProcPUIDOffset = 0x28;
static const uint64_t kKREProcPGIDOffset = 0x2c;
static const uint64_t kKREProcPPIDFallbackOffset = 0x20;
// iOS 27 / 24B156 verified offsets (iPhone18,3 profile):
// proc.p_textvp = 0x538, vnode.v_name = 0xb8 (char *), vnode.v_parent = 0xc0.
static const uint64_t kKREProcTextvpOffset = 0x538;
static const uint64_t kKREVnodeNameOffset = 0xB8;
static const NSUInteger kKREVnodeMaxDepth = 16;
static const NSUInteger kKREVnodeNameCapacity = 256;
static const NSUInteger kKREPathMaxBytes = 1024;
static const NSUInteger kKREProcMetaCacheMaxEntries = 256;

static const NSUInteger kKREProcessMaxResults = 2048;
static const uint32_t kKREProcessMaxWalk = 16384;
static const uint32_t kKREProcessMaxPid = 99999;
static const NSTimeInterval kKREProcMetaCacheSeconds = 60.0;

static NSString *gKREProcessSource = @"none";
static NSRecursiveLock *gKREProcMetaLock = nil;
static NSMutableDictionary<NSString *, NSDictionary *> *gKREProcMetaCache = nil;

static NSRecursiveLock *KREProcMetaLock(void) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        gKREProcMetaLock = [NSRecursiveLock new];
        gKREProcMetaLock.name = @"KRWEngine.proc-meta";
        gKREProcMetaCache = [NSMutableDictionary dictionary];
    });
    return gKREProcMetaLock;
}

static uint64_t KREProcCanonicalize(uint64_t raw, uint32_t bits) {
    if (bits != 39 && bits != 42) return 0;
    const uint64_t mask = (UINT64_C(1) << bits) - 1;
    uint64_t value = raw & mask;
    if (value & (UINT64_C(1) << (bits - 1))) value |= ~mask;
    return value;
}

static uint64_t KREProcPointerForAccess(uint64_t raw, uint32_t bits) {
    const uint64_t canonical = KREProcCanonicalize(raw, bits);
    const uint64_t tagMask = UINT64_C(0x0f00000000000000);
    return bits == 42 ?
        (canonical & ~tagMask) | (raw & tagMask) : canonical;
}

static BOOL KREProcIsKernelPointer(uint64_t value, uint32_t bits) {
    const uint64_t canonical = KREProcCanonicalize(value, bits);
    if (!canonical) return NO;
    const uint64_t top = canonical >> 32;
    return bits == 39 ?
        (top >= UINT64_C(0xffffffc0) && top <= UINT64_C(0xfffffff0)) :
        (top >= UINT64_C(0xfffffc00) && top <= UINT64_C(0xfffffeff));
}

static BOOL KREProcRead64(uint64_t address, uint64_t *value) {
    return krw_kreadbuf(address, value, sizeof(*value)) == KRWStatusOK;
}

static BOOL KREProcReadPointer(uint64_t address, uint32_t bits,
                               uint64_t *value) {
    uint64_t raw = 0;
    if (!KREProcRead64(address, &raw)) return NO;
    uint64_t resolved = KREProcPointerForAccess(raw, bits);
    if (!KREProcIsKernelPointer(resolved, bits)) return NO;
    *value = resolved;
    return YES;
}

static BOOL KREProcIsMappingPointerValue(uint64_t value, uint32_t bits) {
    if (!value || value == UINT64_MAX) return NO;
    if (bits == 42 && (value >> 40) == 0xfffffdULL) return YES;
    return KREProcIsKernelPointer(value, bits);
}

/// Resolves a raw pointer field that may be PAC-signed, MTE-tagged, or an
/// aperture alias (0xfffffd...) into an address usable with krw_kreadbuf.
static BOOL KREProcMappingPointerForRaw(uint64_t raw, uint32_t bits,
                                        uint64_t *resolved) {
    if (!raw || raw == UINT64_MAX) return NO;
    uint64_t value = raw;
    if (bits == 42 && (raw >> 40) == 0xfffffdULL) {
        value = raw;
    } else {
        value = KREProcPointerForAccess(raw, bits);
    }
    if (!KREProcIsMappingPointerValue(value, bits)) return NO;
    if (resolved) *resolved = value;
    return YES;
}

static BOOL KREProcReadKernelCString(uint64_t pointer, uint32_t bits,
                                     char *output, size_t capacity) {
    if (!output || capacity < 2) return NO;
    uint64_t resolved = 0;
    if (!KREProcMappingPointerForRaw(pointer, bits, &resolved)) return NO;
    uint8_t buffer[64];
    size_t done = 0;
    while (done < capacity) {
        size_t chunk = MIN(sizeof(buffer), capacity - done);
        if (krw_kreadbuf(resolved + done, buffer, chunk) != KRWStatusOK) {
            return NO;
        }
        for (size_t i = 0; i < chunk; ++i) {
            if (buffer[i] == 0) {
                output[done + i] = '\0';
                return (done + i) > 0;
            }
            output[done + i] = (char)buffer[i];
        }
        done += chunk;
    }
    output[capacity - 1] = '\0';
    return NO;
}

/// Walks proc.p_textvp -> vnode.v_parent and joins vnode.v_name components.
/// Used when libproc proc_pidpath is unavailable (other apps/daemons).
static NSString *KREProcPathFromVnodeChain(const RCDemoLayout *layout,
                                           uint64_t proc) {
    const uint32_t bits = layout->kernel_va_bits;
    uint64_t rawText = 0;
    if (!KREProcRead64(proc + kKREProcTextvpOffset, &rawText)) return nil;
    uint64_t vnode = 0;
    if (!KREProcMappingPointerForRaw(rawText, bits, &vnode)) return nil;

    NSMutableArray<NSString *> *components = [NSMutableArray array];
    uint64_t visited[kKREVnodeMaxDepth] = {0};
    NSUInteger visitedCount = 0;
    NSUInteger pathBytes = 1;
    BOOL reachedRoot = NO;
    for (NSUInteger depth = 0; depth < kKREVnodeMaxDepth; ++depth) {
        if (!KREProcIsMappingPointerValue(vnode, bits)) return nil;
        if ((vnode & 7ULL) != 0) return nil;
        for (NSUInteger i = 0; i < visitedCount; ++i) {
            if (visited[i] == vnode) return nil;
        }
        if (visitedCount < kKREVnodeMaxDepth) visited[visitedCount++] = vnode;

        // v_name (+0xb8) and v_parent (+0xc0) are adjacent; read both in one
        // kernel transfer to halve the number of round trips on socket carrier.
        uint64_t nodeFields[2] = {0};
        if (krw_kreadbuf(vnode + kKREVnodeNameOffset, nodeFields,
                         sizeof(nodeFields)) != KRWStatusOK) {
            return nil;
        }
        uint64_t rawName = nodeFields[0];
        uint64_t rawParent = nodeFields[1];
        if (rawParent == 0) {
            reachedRoot = YES;
            break;
        }
        uint64_t parent = 0;
        if (!KREProcMappingPointerForRaw(rawParent, bits, &parent)) return nil;
        if ((parent & 7ULL) != 0) return nil;
        if (parent == vnode) {
            reachedRoot = YES;
            break;
        }

        char nameBuffer[kKREVnodeNameCapacity];
        if (!KREProcReadKernelCString(rawName, bits, nameBuffer,
                                      sizeof(nameBuffer))) {
            return nil;
        }
        NSString *component = [NSString stringWithUTF8String:nameBuffer];
        if (!component.length || [component containsString:@"/"]) return nil;
        if (![component isEqualToString:@"."] && ![component isEqualToString:@"/"]) {
            NSUInteger bytes = [component lengthOfBytesUsingEncoding:NSUTF8StringEncoding];
            if (pathBytes + bytes + 1 > kKREPathMaxBytes) return nil;
            pathBytes += bytes + 1;
            [components addObject:component];
        }
        vnode = parent;
    }
    if (!reachedRoot || components.count == 0) return nil;
    NSArray<NSString *> *reversed =
        [[components reverseObjectEnumerator] allObjects];
    NSString *path = [@"/" stringByAppendingString:
        [reversed componentsJoinedByString:@"/"]];
    return path.length > 1 ? path : nil;
}

static uint32_t KREProcReadPPID(const RCDemoLayout *layout, uint64_t proc) {
    uint32_t ppid = 0;
    if (layout->proc_ppid_offset != 0 &&
        krw_kreadbuf(proc + layout->proc_ppid_offset, &ppid, sizeof(ppid)) ==
            KRWStatusOK) {
        return ppid <= kKREProcessMaxPid ? ppid : 0;
    }
    if (krw_kreadbuf(proc + kKREProcPPIDFallbackOffset, &ppid,
                     sizeof(ppid)) == KRWStatusOK) {
        return ppid <= kKREProcessMaxPid ? ppid : 0;
    }
    return 0;
}

// Reads and validates one candidate name field. p_comm is a 17-byte
// MAXCOMLEN+1 buffer (max 16 chars); p_name is a 33-byte buffer (max 32
// chars). Reading 33 bytes from a p_comm offset is safe: validation stops at
// the first NUL, before adjacent p_name/padding bytes.
static NSString *KREProcNameAtOffset(const RCDemoLayout *layout, uint64_t proc,
                                     uint32_t offset, size_t maxLen,
                                     NSString *source, NSString **sourceOut) {
    if (offset == 0) return nil;
    uint8_t raw[33] = {0};
    if (krw_kreadbuf(proc + offset, raw, sizeof(raw)) != KRWStatusOK) return nil;
    size_t length = kreproc_name_valid_length(raw, sizeof(raw), maxLen);
    if (length == 0) return nil;
    NSString *name = [[NSString alloc] initWithBytes:raw
                                              length:length
                                            encoding:NSUTF8StringEncoding];
    if (!name.length) return nil;
    if (sourceOut) *sourceOut = source;
    return name;
}

/// p_comm is the always-populated executable name and is the primary source
/// on iPhone18,3 / 24B156 (p_comm 0x55c, p_name 0x56d). If p_comm is empty or
/// non-printable, fall back to p_name and then any other resolved candidates.
static NSString *KREProcReadName(const RCDemoLayout *layout, uint64_t proc,
                                 NSString **sourceOut) {
    NSString *name = KREProcNameAtOffset(layout, proc, layout->proc_comm_offset,
                                         16, @"p_comm", sourceOut);
    if (name) return name;
    name = KREProcNameAtOffset(layout, proc, layout->proc_name_offset,
                               32, @"p_name", sourceOut);
    if (name) return name;
    for (uint32_t index = 0; index < layout->proc_name_count && index < 4;
         ++index) {
        uint32_t offset = layout->proc_name[index];
        if (offset == layout->proc_comm_offset ||
            offset == layout->proc_name_offset) {
            continue;
        }
        name = KREProcNameAtOffset(layout, proc, offset, 32, @"resolved",
                                   sourceOut);
        if (name) return name;
    }
    if (sourceOut) *sourceOut = @"unknown";
    return nil;
}

static BOOL KREProcReadCredentials(const RCDemoLayout *layout, uint64_t proc,
                                   uint32_t *uidOut, uint32_t *gidOut) {
    const uint32_t bits = layout->kernel_va_bits;
    uint32_t uid = 0, gid = 0;
    BOOL haveCredentials = NO;
    // 1. Direct calibrated struct proc p_uid/p_gid fields (self-calibrated
    // against getuid()/getgid() during layout resolution).
    if (layout->proc_uid_offset != 0 && layout->proc_gid_offset != 0 &&
        krw_kreadbuf(proc + layout->proc_uid_offset, &uid, sizeof(uid)) ==
            KRWStatusOK &&
        krw_kreadbuf(proc + layout->proc_gid_offset, &gid, sizeof(gid)) ==
            KRWStatusOK) {
        haveCredentials = YES;
    }
    // 2. Credential chain: proc_ro -> p_ucred -> cr_posix (cr_uid/cr_groups[0]).
    uint64_t procRO = 0, ucred = 0;
    if (!haveCredentials && layout->proc_ro != 0 &&
        KREProcReadPointer(proc + layout->proc_ro, bits, &procRO) &&
        KREProcReadPointer(procRO + kKREProcROUcredOffset, bits, &ucred) &&
        krw_kreadbuf(ucred + kKREUcredUIDOffset, &uid, sizeof(uid)) ==
            KRWStatusOK &&
        krw_kreadbuf(ucred + kKREUcredGIDOffset, &gid, sizeof(gid)) ==
            KRWStatusOK) {
        haveCredentials = YES;
    }
    // 3. Last-resort XNU struct proc layout offsets for 24B156.
    if (!haveCredentials) {
        if (krw_kreadbuf(proc + kKREProcPUIDOffset, &uid, sizeof(uid)) ==
                KRWStatusOK &&
            krw_kreadbuf(proc + kKREProcPGIDOffset, &gid, sizeof(gid)) ==
                KRWStatusOK) {
            haveCredentials = YES;
        }
    }
    if (!haveCredentials) return NO;
    if (uidOut) *uidOut = uid;
    if (gidOut) *gidOut = gid;
    return YES;
}

static NSDictionary<NSString *, id> *KREProcEntry(const RCDemoLayout *layout,
                                                  uint64_t proc) {
    uint32_t pid = UINT32_MAX;
    if (krw_kreadbuf(proc + layout->proc_pid, &pid, sizeof(pid)) !=
        KRWStatusOK) {
        return nil;
    }
    // kernel_task (pid 0) has no user pmap and is never a valid target.
    if (pid == 0 || pid > kKREProcessMaxPid) return nil;
    NSString *nameSource = nil;
    NSString *name = KREProcReadName(layout, proc, &nameSource);
    // Invalid/empty name fields must never become empty picker rows.
    if (!name.length) return nil;
    uint32_t uid = 0, gid = 0;
    KREProcReadCredentials(layout, proc, &uid, &gid);
    // Lightweight picker entry: no ppid/path/app lookup here. Those are
    // resolved lazily for one tapped row by KREProcessDetailsForProcess.
    return @{
        @"pid": @(pid),
        @"name": name,
        @"uid": @(uid),
        @"gid": @(gid),
        @"ppid": @0,
        @"proc": [NSString stringWithFormat:@"0x%llx", proc],
        @"path": @"",
        @"pathSource": @"",
        @"bundleIdentifier": @"",
        @"displayName": @"",
        @"nameSource": nameSource ?: @"unknown",
    };
}

static NSArray<NSDictionary<NSString *, id> *> *
KREWalkAllProc(const RCDemoLayout *layout, NSUInteger *invalidOut) {
    uint64_t selfProc = 0;
    NSString *resolveError = nil;
    if (!RCDemoResolveProcByPID(getpid(), &selfProc, &resolveError)) {
        return nil;
    }
    const uint32_t bits = layout->kernel_va_bits;

    // struct proc starts with LIST_ENTRY(proc) p_list: le_next at +0,
    // le_prev at +8. Walk le_prev towards the list head, validating the
    // back-link on every step so the &allproc head pointer is not mistaken
    // for a proc.
    uint64_t head = selfProc;
    uint64_t listHead = 0;
    for (unsigned step = 0; step < 8192; ++step) {
        uint64_t rawPrev = 0;
        if (!KREProcRead64(head + 8, &rawPrev)) break;
        uint64_t prev = KREProcPointerForAccess(rawPrev, bits);
        if (!KREProcIsKernelPointer(prev, bits)) break;
        uint64_t prevNext = 0;
        if (!KREProcRead64(prev, &prevNext)) break;
        if (KREProcPointerForAccess(prevNext, bits) != head) break;
        // The list head's le_prev points at &allproc, whose following bytes
        // can look like a plausible PID. Require a valid printable proc name
        // (p_comm or p_name fallback) so the sentinel is never accepted.
        // Retry once so a transient socket/ANE read does not truncate the
        // list walk early.
        uint32_t prevPid = UINT32_MAX;
        NSString *prevName = nil;
        BOOL validPrev = NO;
        for (int attempt = 0; attempt < 2; ++attempt) {
            if (krw_kreadbuf(prev + layout->proc_pid, &prevPid,
                             sizeof(prevPid)) == KRWStatusOK &&
                prevPid <= kKREProcessMaxPid) {
                prevName = KREProcReadName(layout, prev, NULL);
                if (prevName.length) {
                    validPrev = YES;
                    break;
                }
            }
        }
        if (!validPrev) {
            listHead = prev;
            break;
        }
        head = prev;
    }

    NSMutableArray<NSDictionary<NSString *, id> *> *out =
        [NSMutableArray array];
    NSMutableSet<NSString *> *seen = [NSMutableSet set];
    uint64_t proc = head;
    for (uint32_t step = 0; step < kKREProcessMaxWalk && proc; ++step) {
        if (proc == listHead) break;
        NSString *key = [NSString stringWithFormat:@"%llu", proc];
        if ([seen containsObject:key]) break;
        [seen addObject:key];
        NSDictionary *entry = KREProcEntry(layout, proc);
        if (entry) {
            [out addObject:entry];
        } else if (invalidOut) {
            (*invalidOut)++;
        }
        uint64_t next = 0;
        if (!KREProcReadPointer(proc, bits, &next) || !next ||
            next == listHead) {
            break;
        }
        proc = next;
    }
    if (out.count < 2) return nil;
    return out;
}

static NSArray<NSDictionary<NSString *, id> *> *
KREWalkPIDHash(const RCDemoLayout *layout, NSUInteger *invalidOut) {
    const uint32_t bits = layout->kernel_va_bits;
    uint64_t descriptor = 0;
    if (!KREProcRead64(layout->pid_hash_descriptor, &descriptor)) return nil;
    unsigned shift = (unsigned)((descriptor >> 48) & 0xff);
    if (shift < 32 || shift > 63) return nil;
    uint64_t mask = UINT64_MAX >> shift;
    if (mask < 7 || mask > UINT32_MAX || (mask & (mask + 1)) != 0) return nil;
    // Bound the scan so a malformed descriptor cannot stall the UI thread.
    if (mask + 1 > 65536) return nil;
    uint64_t table = KREProcPointerForAccess(descriptor, bits);
    if (!KREProcIsKernelPointer(table, bits) || (table & 7)) return nil;

    NSMutableArray<NSDictionary<NSString *, id> *> *out =
        [NSMutableArray array];
    NSMutableSet<NSString *> *seenProc = [NSMutableSet set];
    NSMutableSet<NSString *> *seenPid = [NSMutableSet set];
    for (uint64_t bucket = 0; bucket <= mask; ++bucket) {
        uint64_t rawLink = 0;
        if (!KREProcRead64(table + bucket * 8, &rawLink)) return nil;
        for (unsigned depth = 0; depth < 64 && rawLink; ++depth) {
            uint64_t link = KREProcPointerForAccess(rawLink, bits);
            if (!KREProcIsKernelPointer(link, bits) ||
                link < layout->proc_pid_hash_link) {
                break;
            }
            uint64_t proc = link - layout->proc_pid_hash_link;
            NSString *procKey = [NSString stringWithFormat:@"%llu", proc];
            if (![seenProc containsObject:procKey]) {
                [seenProc addObject:procKey];
                NSDictionary *entry = KREProcEntry(layout, proc);
                if (entry) {
                    NSString *pidKey = [NSString stringWithFormat:@"%@",
                        entry[@"pid"]];
                    if (![seenPid containsObject:pidKey]) {
                        [seenPid addObject:pidKey];
                        [out addObject:entry];
                    }
                } else if (invalidOut) {
                    (*invalidOut)++;
                }
            }
            uint64_t nextRaw = 0;
            if (!KREProcRead64(link, &nextRaw)) break;
            rawLink = nextRaw;
        }
    }
    return out.count ? out : nil;
}

static uint64_t KREProcEntryKaddr(NSDictionary<NSString *, id> *entry) {
    NSString *hex = entry[@"proc"];
    if (![hex isKindOfClass:NSString.class] || hex.length == 0) return 0;
    return strtoull(hex.UTF8String, NULL, 0);
}

static NSArray<NSDictionary<NSString *, id> *> *
KREFilterAndSortProcesses(NSArray<NSDictionary<NSString *, id> *> *list,
                          NSString *search) {
    NSString *trimmed = @"";
    if ([search isKindOfClass:NSString.class]) {
        trimmed = [search stringByTrimmingCharactersInSet:
            [NSCharacterSet whitespaceAndNewlineCharacterSet]] ?: @"";
    }
    const char *searchText = trimmed.length ? trimmed.UTF8String : NULL;
    NSMutableArray<NSDictionary<NSString *, id> *> *out =
        [NSMutableArray arrayWithCapacity:MIN(list.count,
                                             kKREProcessMaxResults)];
    for (NSDictionary<NSString *, id> *entry in list) {
        NSString *name = entry[@"name"] ?: @"?";
        uint32_t pid = [entry[@"pid"] unsignedIntValue];
        uint32_t uid = [entry[@"uid"] unsignedIntValue];
        uint32_t gid = [entry[@"gid"] unsignedIntValue];
        uint64_t kaddr = KREProcEntryKaddr(entry);
        BOOL matches = kreproc_matches_search(name.UTF8String, pid, uid, gid,
                                              kaddr, searchText) != 0;
        if (!matches && trimmed.length) {
            for (NSString *key in @[@"path", @"pathSource", @"bundleIdentifier",
                                    @"displayName", @"ppid"]) {
                id value = entry[key];
                if ([value isKindOfClass:NSNumber.class]) {
                    value = [value stringValue];
                }
                if ([value isKindOfClass:NSString.class] &&
                    [(NSString *)value length] &&
                    [(NSString *)value localizedCaseInsensitiveContainsString:trimmed]) {
                    matches = YES;
                    break;
                }
            }
        }
        if (!matches) {
            continue;
        }
        [out addObject:entry];
        if (out.count >= kKREProcessMaxResults) break;
    }
    return [out sortedArrayUsingComparator:^NSComparisonResult(id leftObj,
                                                                id rightObj) {
        NSDictionary<NSString *, id> *left = leftObj;
        NSDictionary<NSString *, id> *right = rightObj;
        uint32_t lp = [left[@"pid"] unsignedIntValue];
        uint32_t rp = [right[@"pid"] unsignedIntValue];
        if (lp < rp) return NSOrderedAscending;
        if (lp > rp) return NSOrderedDescending;
        return NSOrderedSame;
    }];
}

NSArray<NSDictionary<NSString *, id> *> *
KRESnapshotProcessesMatching(NSString *search, NSString **error) {
    gKREProcessSource = @"none";
    if (error) *error = nil;
    if (!krw_is_ready()) {
        if (error) *error = @"KRW is not initialized";
        return nil;
    }
    const RCDemoLayout *layout = RCDemoCurrentLayout();
    if (!layout || RCDemoCurrentTarget() == RCDemoTargetUnsupported) {
        if (error) *error = @"target layout is not resolved";
        return nil;
    }

    NSTimeInterval startedAt = [[NSDate date] timeIntervalSince1970];
    NSString *searchLog = ([search isKindOfClass:NSString.class] && search.length) ?
        search : @"-";
    KRELogFormat(@"[process] phase=snapshot start mode=lightweight search=%@",
        searchLog);
    KRELogFootprint(@"process-snapshot-start");
    NSUInteger invalid = 0;
    NSArray<NSDictionary<NSString *, id> *> *raw = KREWalkAllProc(layout, &invalid);
    if (raw.count) {
        gKREProcessSource = @"allproc";
    } else {
        invalid = 0;
        raw = KREWalkPIDHash(layout, &invalid);
        if (raw.count) gKREProcessSource = @"pidhash";
    }
    if (!raw.count) {
        if (error) {
            *error = [NSString stringWithFormat:
                @"process enumeration failed (allproc and pid hash): %@",
                krw_last_error()];
        }
        return nil;
    }
    // Deduplicate by PID (allproc/PID-hash walks can observe a process twice
    // while it is being torn down); the first valid entry wins.
    NSMutableArray<NSDictionary<NSString *, id> *> *unique =
        [NSMutableArray arrayWithCapacity:raw.count];
    NSMutableSet<NSString *> *seenPids = [NSMutableSet set];
    NSUInteger duplicates = 0;
    for (NSDictionary<NSString *, id> *entry in raw) {
        NSString *pidKey = [NSString stringWithFormat:@"%@", entry[@"pid"]];
        if ([seenPids containsObject:pidKey]) {
            duplicates++;
            continue;
        }
        [seenPids addObject:pidKey];
        [unique addObject:entry];
    }
    NSArray<NSDictionary<NSString *, id> *> *result =
        KREFilterAndSortProcesses(unique, search) ?: @[];
    double elapsedMs = ([[NSDate date] timeIntervalSince1970] - startedAt) * 1000.0;
    KRELogFormat(@"[process] phase=snapshot done mode=lightweight ms=%.1f source=%@ raw=%lu unique=%lu duplicates=%lu invalid=%lu shown=%lu search=%@",
        elapsedMs, gKREProcessSource, (unsigned long)raw.count,
        (unsigned long)unique.count, (unsigned long)duplicates,
        (unsigned long)invalid, (unsigned long)result.count, searchLog);
    KRELogFootprint(@"process-snapshot-done");
    return result;
}

NSArray<NSDictionary<NSString *, id> *> *
KRESnapshotProcesses(NSString **error) {
    return KRESnapshotProcessesMatching(nil, error);
}

NSString *KREProcessSnapshotSource(void) {
    return gKREProcessSource;
}

NSDictionary<NSString *, id> *
KREProcessDetailsForProcess(pid_t pid, uint64_t proc, NSString *name,
                            BOOL includeAppInfo, NSString **error) {
    if (error) *error = nil;
    @autoreleasepool {
        @try {
            if (pid <= 0 || proc == 0) {
                if (error) *error = @"invalid process row";
                return nil;
            }
            if (!krw_is_ready()) {
                if (error) *error = @"KRW is not initialized";
                return nil;
            }
            const RCDemoLayout *layout = RCDemoCurrentLayout();
            if (!layout || RCDemoCurrentTarget() == RCDemoTargetUnsupported) {
                if (error) *error = @"target layout is not resolved";
                return nil;
            }
            const uint32_t bits = layout->kernel_va_bits;
            if (!KREProcIsKernelPointer(proc, bits)) {
                if (error) *error = @"invalid proc address";
                return nil;
            }

            NSString *metaKey = [NSString stringWithFormat:@"%llu:%d",
                                 proc, (int)pid];
            NSRecursiveLock *metaLock = KREProcMetaLock();
            [metaLock lock];
            NSDictionary *cached = gKREProcMetaCache[metaKey];
            BOOL cacheHit = cached &&
                ([[NSDate date] timeIntervalSince1970] -
                    [cached[@"stamp"] doubleValue] < kKREProcMetaCacheSeconds);
            if (cacheHit) {
                [metaLock unlock];
                KRELogFormat(@"[detail] pid=%d cache=hit pathSource=%@",
                    pid, cached[@"pathSource"] ?: @"");
                return cached;
            }
            [metaLock unlock];

            NSTimeInterval detailStart = [[NSDate date] timeIntervalSince1970];
            KRELogFormat(@"[detail] phase=detail start pid=%d kaddr=0x%llx includeApp=%d",
                pid, proc, includeAppInfo ? 1 : 0);
            KRELogFootprint(@"process-detail-start");

            uint32_t ppid = 0;
            @try {
                ppid = KREProcReadPPID(layout, proc);
            } @catch (__unused NSException *exception) {
                ppid = 0;
            }

            NSString *path = @"";
            NSString *pathSource = @"";
            @try {
                char pathBuffer[4096] = {0};
                if (proc_pidpath(pid, pathBuffer, sizeof(pathBuffer)) > 0) {
                    pathBuffer[sizeof(pathBuffer) - 1] = 0;
                    NSString *resolved = [NSString stringWithUTF8String:pathBuffer];
                    if (resolved.length > kKREPathMaxBytes) {
                        resolved = [resolved substringToIndex:kKREPathMaxBytes];
                    }
                    if (resolved.length) {
                        path = resolved;
                        pathSource = @"libproc";
                    }
                }
                if (!path.length) {
                    NSTimeInterval vnodeStart = [[NSDate date] timeIntervalSince1970];
                    NSString *vnodePath = nil;
                    @try {
                        vnodePath = KREProcPathFromVnodeChain(layout, proc);
                    } @catch (__unused NSException *exception) {
                        vnodePath = nil;
                    }
                    double vnodeMs = ([[NSDate date] timeIntervalSince1970] -
                                      vnodeStart) * 1000.0;
                    KRELogFormat(@"[detail] pid=%d phase=vnode ms=%.1f result=%@",
                        pid, vnodeMs, vnodePath.length ? @"ok" : @"empty");
                    if (vnodePath.length) {
                        path = vnodePath;
                        pathSource = @"vnode";
                    }
                }
            } @catch (__unused NSException *exception) {
                path = @"";
                pathSource = @"";
            }

            NSString *bundleIdentifier = @"";
            NSString *displayName = @"";
            if (includeAppInfo) {
                NSTimeInterval appStart = [[NSDate date] timeIntervalSince1970];
                NSDictionary<NSString *, NSString *> *appInfo = nil;
                @try {
                    appInfo = KREAppInfoLookup(path.length ? path : nil, name);
                } @catch (__unused NSException *exception) {
                    appInfo = nil;
                }
                if ([appInfo isKindOfClass:NSDictionary.class]) {
                    id bundle = appInfo[@"bundleIdentifier"];
                    id display = appInfo[@"displayName"];
                    bundleIdentifier = [bundle isKindOfClass:NSString.class] ?
                        (NSString *)bundle : @"";
                    displayName = [display isKindOfClass:NSString.class] ?
                        (NSString *)display : @"";
                }
                double appMs = ([[NSDate date] timeIntervalSince1970] -
                                appStart) * 1000.0;
                KRELogFormat(@"[detail] pid=%d phase=app ms=%.1f bundle=%@",
                    pid, appMs, bundleIdentifier.length ? bundleIdentifier : @"-");
            }

            NSMutableDictionary<NSString *, id> *details =
                [NSMutableDictionary dictionaryWithDictionary:@{
                    @"ppid": @(ppid),
                    @"path": path ?: @"",
                    @"pathSource": pathSource ?: @"",
                    @"bundleIdentifier": bundleIdentifier ?: @"",
                    @"displayName": displayName ?: @"",
                    @"stamp": @([[NSDate date] timeIntervalSince1970]),
                }];
            [metaLock lock];
            if (gKREProcMetaCache.count >= kKREProcMetaCacheMaxEntries) {
                [gKREProcMetaCache removeAllObjects];
            }
            gKREProcMetaCache[metaKey] = [details copy];
            [metaLock unlock];

            double elapsedMs = ([[NSDate date] timeIntervalSince1970] -
                                detailStart) * 1000.0;
            KRELogFormat(@"[detail] phase=detail done pid=%d ms=%.1f ppid=%u pathSource=%@ pathLen=%lu bundle=%@",
                pid, elapsedMs, ppid, pathSource.length ? pathSource : @"-",
                (unsigned long)path.length,
                bundleIdentifier.length ? bundleIdentifier : @"-");
            KRELogFootprint(@"process-detail-done");
            return [details copy];
        } @catch (__unused NSException *exception) {
            if (error) *error = @"process detail lookup failed";
            return nil;
        }
    }
}
