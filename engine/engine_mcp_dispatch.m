#import "engine_mcp_dispatch.h"

#import "engine_log.h"
#import "engine_mem.h"
#import "engine_process.h"
#import "h5gg_engine.h"
#import "kre_engine_runtime.h"
#import "kre_engine_util.h"
#import "kre_kernel_backend.h"

#import <errno.h>
#import <stdlib.h>
#import <string.h>

static const NSUInteger kKREMDMaxReadLength = 65536;

#pragma mark - Small JSON/argument helpers

static NSString *KREMDJSONString(id object) {
    if (!object) return nil;
    NSError *error = nil;
    NSData *data = [NSJSONSerialization dataWithJSONObject:object
                                                   options:NSJSONWritingFragmentsAllowed
                                                     error:&error];
    if (!data) return nil;
    return [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
}

static NSString *KREMDJSONStringPretty(id object) {
    if (!object) return nil;
    NSError *error = nil;
    NSData *data = [NSJSONSerialization dataWithJSONObject:object
                                                   options:NSJSONWritingPrettyPrinted | NSJSONWritingSortedKeys
                                                     error:&error];
    if (!data) return nil;
    return [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
}

static NSString *KREMDStringArg(NSDictionary *arguments, NSString *key) {
    id value = arguments[key];
    if ([value isKindOfClass:NSString.class]) return value;
    if ([value isKindOfClass:NSNumber.class]) return [value stringValue];
    return nil;
}

static NSInteger KREMDIntegerArg(NSDictionary *arguments, NSString *key,
                                 NSInteger fallback) {
    id value = arguments[key];
    if ([value isKindOfClass:NSNumber.class]) return [value integerValue];
    if ([value isKindOfClass:NSString.class]) return [value integerValue];
    return fallback;
}

static uint64_t KREMDUInt64Arg(NSDictionary *arguments, NSString *key,
                               uint64_t fallback) {
    id value = arguments[key];
    if ([value isKindOfClass:NSNumber.class]) {
        return [value unsignedLongLongValue];
    }
    if ([value isKindOfClass:NSString.class]) {
        NSString *trimmed = [value stringByTrimmingCharactersInSet:
            [NSCharacterSet whitespaceAndNewlineCharacterSet]];
        if ([trimmed hasPrefix:@"0x"] || [trimmed hasPrefix:@"0X"]) {
            uint64_t parsed = 0;
            if (KREParseHexUInt64(trimmed, &parsed)) return parsed;
            return fallback;
        }
        return strtoull(trimmed.UTF8String, NULL, 10);
    }
    return fallback;
}

static BOOL KREMDParseAddress(id raw, uint64_t *address) {
    if (!address) return NO;
    NSString *text = nil;
    if ([raw isKindOfClass:NSString.class]) {
        text = raw;
    } else if ([raw isKindOfClass:NSNumber.class]) {
        *address = [raw unsignedLongLongValue];
        return YES;
    }
    if (!text) return NO;
    NSString *trimmed = [text stringByTrimmingCharactersInSet:
        [NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (trimmed.length == 0) return NO;
    if ([trimmed hasPrefix:@"0x"] || [trimmed hasPrefix:@"0X"]) {
        return KREParseHexUInt64(trimmed, address);
    }
    const char *c = trimmed.UTF8String;
    errno = 0;
    char *end = NULL;
    unsigned long long value = strtoull(c, &end, 10);
    if (errno == 0 && end && end != c && *end == '\0') {
        *address = (uint64_t)value;
        return YES;
    }
    // Also accept bare hexadecimal (e.g. "deadbeef").
    return KREParseHexUInt64(trimmed, address);
}

static NSString *KREMDTrim(NSString *text) {
    if (!text) return @"";
    return [text stringByTrimmingCharactersInSet:
        [NSCharacterSet whitespaceAndNewlineCharacterSet]];
}

static NSString *KREMDAsciiDump(NSData *data, NSUInteger maxBytes) {
    const uint8_t *bytes = data.bytes;
    NSUInteger length = MIN(data.length, maxBytes);
    NSMutableString *ascii = [NSMutableString string];
    for (NSUInteger offset = 0; offset < length; offset += 16) {
        NSUInteger count = MIN((NSUInteger)16, length - offset);
        [ascii appendFormat:@"%08lx  ", (unsigned long)offset];
        for (NSUInteger i = 0; i < count; ++i) {
            uint8_t c = bytes[offset + i];
            [ascii appendFormat:@"%c", (c >= 0x20 && c <= 0x7e) ? (char)c : '.'];
        }
        [ascii appendString:@"\n"];
    }
    if (data.length > maxBytes) {
        [ascii appendFormat:@"... (%lu more bytes)\n",
            (unsigned long)(data.length - maxBytes)];
    }
    return ascii;
}

static NSString *KREMDEnvelope(NSString *tool, NSString *text, BOOL isError,
                               id _Nullable structured) {
    NSMutableDictionary *envelope = [NSMutableDictionary dictionaryWithDictionary:@{
        @"ok": @(!isError),
        @"tool": tool ?: @"",
        @"isError": @(isError),
        @"content": @[@{@"type": @"text", @"text": text ?: @""}],
    }];
    if (structured) envelope[@"structured"] = structured;
    return KREMDJSONString(envelope) ?:
        @"{\"ok\":false,\"tool\":\"\",\"isError\":true,\"content\":[{\"type\":\"text\",\"text\":\"result serialization failed\"}]}";
}

static NSString *KREMDError(NSString *tool, NSString *message) {
    return KREMDEnvelope(tool, message ?: @"error", YES, nil);
}

static NSString *KREMDStructured(NSString *tool, id object, BOOL pretty) {
    NSString *text = pretty ? KREMDJSONStringPretty(object) :
        KREMDJSONString(object);
    return KREMDEnvelope(tool, text ?: @"{}", NO, object);
}

#pragma mark - Tool definitions

static NSDictionary *KREMDTool(NSString *name, NSString *description,
                               NSDictionary *properties,
                               NSArray<NSString *> *required) {
    NSMutableDictionary *schema = [NSMutableDictionary dictionaryWithDictionary:@{
        @"type": @"object",
        @"properties": properties ?: @{},
    }];
    if (required.count) schema[@"required"] = required;
    return @{@"name": name, @"description": description, @"inputSchema": schema};
}

NSArray<NSDictionary<NSString *, id> *> *KREEngineMCPToolDefinitions(void) {
    NSDictionary *pidProp = @{@"type": @"integer",
        @"description": @"Process id (defaults to the attached process)"};
    return @[
        KREMDTool(@"engine_status",
            @"Exploit stage/status, kernel base/slide, carrier, attached process, write mode, scan state, and backend info.",
            @{}, @[]),
        KREMDTool(@"list_processes",
            @"Lightweight running-process list via kernel R/W allproc walk (kernel_task excluded): pid, name, uid, gid, kaddr, nameSource. Optional search filters case-insensitively over name, pid, uid, gid, or kaddr.",
            @{@"search": @{@"type": @"string",
                  @"description": @"Optional substring filter (name, pid, uid, gid, kaddr)"}},
            @[]),
        KREMDTool(@"attach",
            @"Attach to a process by pid or name. Memory/scan tools then default to it.",
            @{@"pid": @{@"type": @"integer"},
              @"name": @{@"type": @"string",
                  @"description": @"Process name, e.g. SpringBoard or the game name"}},
            @[]),
        KREMDTool(@"list_regions",
            @"List target vm_map regions (start/end/size/prot) and detected Mach-O modules.",
            @{@"pid": pidProp}, @[]),
        KREMDTool(@"read_memory",
            @"Read process memory (max 65536 bytes). Returns hex followed by an ASCII dump.",
            @{@"addr": @{@"type": @"string",
                  @"description": @"User virtual address, hex (0x...) or decimal"},
              @"length": @{@"type": @"integer", @"description": @"1..65536 bytes"},
              @"pid": pidProp},
            @[@"addr", @"length"]),
        KREMDTool(@"write_memory",
            @"Write hex bytes to process memory and verify by readback. Refused while read-only mode is active.",
            @{@"addr": @{@"type": @"string"},
              @"hexdata": @{@"type": @"string",
                  @"description": @"Hex bytes, e.g. 01 02 0a ff or 01020aff"},
              @"pid": pidProp},
            @[@"addr", @"hexdata"]),
        KREMDTool(@"get_value",
            @"Read a typed value (I8/U8/I16/U16/I32/U32/I64/U64/F32/F64). H5GG-compatible.",
            @{@"addr": @{@"type": @"string"},
              @"type": @{@"type": @"string"},
              @"pid": pidProp},
            @[@"addr", @"type"]),
        KREMDTool(@"set_value",
            @"Write a typed value and verify by readback. Refused while read-only mode is active.",
            @{@"addr": @{@"type": @"string"},
              @"type": @{@"type": @"string"},
              @"value": @{@"type": @"string"},
              @"pid": pidProp},
            @[@"addr", @"type", @"value"]),
        KREMDTool(@"scan_number",
            @"H5GG searchNumber: first call scans writable regions in [start,end) for exact value or range a~b; later calls refine existing results (mode=next forces a next scan; mode=new clears first). maxBytes bounds bytes read (default 16 MiB, max 256 MiB).",
            @{@"value": @{@"type": @"string",
                  @"description": @"Exact value or range a~b"},
              @"type": @{@"type": @"string",
                  @"description": @"I8/U8/I16/U16/I32/U32/I64/U64/F32/F64"},
              @"start": @{@"type": @"string", @"description": @"Hex/decimal start (default 0x0)"},
              @"end": @{@"type": @"string", @"description": @"Hex/decimal end (default 0x8000000000)"},
              @"maxBytes": @{@"type": @"integer",
                  @"description": @"Optional scan budget in bytes (max 256 MiB)"},
              @"mode": @{@"type": @"string",
                  @"enum": @[@"auto", @"new", @"next"],
                  @"description": @"auto (default): first/next; new: clear then scan; next: refine"}},
            @[@"value", @"type"]),
        KREMDTool(@"get_results",
            @"Return current scan candidates (address, current value, type).",
            @{@"count": @{@"type": @"integer",
                  @"description": @"Max results to return (default 100, max 10000)"},
              @"offset": @{@"type": @"integer", @"description": @"Skip count (default 0)"}},
            @[]),
        KREMDTool(@"clear_results",
            @"Clear scan results and start a fresh search next time.", @{}, @[]),
        KREMDTool(@"write_gate",
            @"Open or close the global memory write gate (read-only by default). enabled=true requires an active KRW session; use only with explicit operator consent. Closing the gate is always allowed.",
            @{@"enabled": @{@"type": @"boolean",
                  @"description": @"true opens the write gate; false closes it"}},
            @[@"enabled"]),
    ];
}

static NSSet<NSString *> *KREMDCoreToolNames(void) {
    static NSSet<NSString *> *names;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        names = [NSSet setWithArray:@[
            @"engine_status", @"list_processes", @"attach", @"list_regions",
            @"read_memory", @"write_memory", @"get_value", @"set_value",
            @"scan_number", @"get_results", @"clear_results", @"write_gate",
        ]];
    });
    return names;
}

BOOL KREEngineMCPIsCoreTool(NSString *toolName) {
    if (![toolName isKindOfClass:NSString.class]) return NO;
    return [KREMDCoreToolNames() containsObject:toolName];
}

NSString *KREEngineMCPManifestJSON(void) {
    NSDictionary *manifest = @{
        @"manifestVersion": @1,
        @"name": @"krw-engine-tools",
        @"version": KREEngineVersion(),
        @"handler": @"KREEngineMCPDispatch(toolName, argumentsJSON) -> resultJSON",
        @"resultEnvelope": @{
            @"ok": @"boolean: true when isError is false",
            @"tool": @"string: requested tool name",
            @"isError": @"boolean: MCP tools/call isError",
            @"content": @"MCP content array: [{type:\"text\", text:<text>}]",
            @"structured": @"optional JSON value for JSON-returning tools",
        },
        @"tools": KREEngineMCPToolDefinitions(),
    };
    return KREMDJSONStringPretty(manifest) ?: @"{}";
}

#pragma mark - Tool handlers

static NSString *KREMDHandleEngineStatus(NSString *tool) {
    KREKernelBackend *backend = KREKernelBackendCurrent();
    KREKernelOffsets offsets;
    BOOL offsetsReady = KREKernelBackendOffsets(backend, &offsets);
    NSMutableDictionary *status = [NSMutableDictionary dictionaryWithDictionary:@{
        @"version": KREEngineVersion(),
        @"backend": KREKernelBackendName(backend),
        @"exploitReady": @(KREEngineReady()),
        @"krwActive": @(KREKernelBackendReady(backend)),
        @"offsetsReady": @(offsetsReady),
        @"kernelBase": [NSString stringWithFormat:@"0x%llx",
            KREKernelBackendKernelBase(backend)],
        @"kernelSlide": [NSString stringWithFormat:@"0x%llx",
            KREKernelBackendKernelSlide(backend)],
        @"carrier": KREKernelBackendCarrierName(backend) ?: @"-",
        @"attachedPid": @(KREAttachedPID()),
        @"attachedName": KREAttachedName() ?: @"",
        @"attachedUid": @(KREAttachedUID()),
        @"attachedGid": @(KREAttachedGID()),
        @"attachedKaddr": [NSString stringWithFormat:@"0x%llx",
            KREAttachedKaddr()],
        @"writeEnabled": @(KREWriteAccessEnabled()),
        @"readOnly": @(!KREWriteAccessEnabled()),
        @"scanBudget": @(KREH5GGScanBudget()),
        @"resultCount": @(KREH5GGResultsCount()),
        @"kernelVaBits": @(offsetsReady ? offsets.kernelVaBits : 0),
    }];
    NSDictionary<NSString *, id> *extras = KREEngineStatusExtras();
    if (extras.count) {
        for (NSString *key in extras) status[key] = extras[key];
    }
    return KREMDStructured(tool, status, YES);
}

static NSString *KREMDHandleListProcesses(NSString *tool,
                                          NSDictionary *arguments) {
    if (!KREEngineReady()) {
        return KREMDError(tool, @"KRW is not ready; run Run Exploit first.");
    }
    NSString *error = nil;
    NSString *search = KREMDStringArg(arguments, @"search");
    NSArray<NSDictionary<NSString *, id> *> *list =
        KREListProcessesMatching(search, &error);
    if (!list) {
        return KREMDError(tool, error ?: @"process listing failed");
    }
    NSMutableArray *rows = [NSMutableArray arrayWithCapacity:list.count];
    for (NSDictionary<NSString *, id> *process in list) {
        if ([process[@"pid"] intValue] <= 0) continue;
        [rows addObject:@{
            @"pid": process[@"pid"] ?: @0,
            @"name": process[@"name"] ?: @"?",
            @"uid": process[@"uid"] ?: @0,
            @"gid": process[@"gid"] ?: @0,
            @"kaddr": process[@"proc"] ?: @"0x0",
            @"nameSource": process[@"nameSource"] ?: @"unknown",
        }];
    }
    return KREMDStructured(tool, rows, NO);
}

static NSString *KREMDHandleAttach(NSString *tool,
                                   NSDictionary *arguments) {
    if (!KREEngineReady()) {
        return KREMDError(tool, @"KRW is not ready; run Run Exploit first.");
    }
    NSString *error = nil;
    NSArray<NSDictionary<NSString *, id> *> *list =
        KREListProcessesMatching(nil, &error);
    if (!list) {
        return KREMDError(tool, error ?: @"process listing failed");
    }
    NSDictionary *match = nil;
    id pidValue = arguments[@"pid"];
    NSString *name = KREMDStringArg(arguments, @"name");
    if (pidValue != nil && ![pidValue isKindOfClass:NSNull.class]) {
        NSInteger wanted = KREMDIntegerArg(arguments, @"pid", 0);
        if (wanted <= 0) {
            return KREMDError(tool,
                @"kernel_task (pid 0) and invalid pids are not supported; pass an app process pid");
        }
        for (NSDictionary *process in list) {
            if ([process[@"pid"] integerValue] == wanted) {
                match = process;
                break;
            }
        }
        if (!match) {
            return KREMDError(tool, [NSString stringWithFormat:
                @"pid %ld not found", (long)wanted]);
        }
    } else if (name.length) {
        NSMutableArray *exact = [NSMutableArray array];
        NSMutableArray *folded = [NSMutableArray array];
        for (NSDictionary *process in list) {
            if ([process[@"pid"] intValue] <= 0) continue;
            NSString *processName = process[@"name"] ?: @"";
            if ([processName isEqualToString:name]) [exact addObject:process];
            if ([processName caseInsensitiveCompare:name] == NSOrderedSame) {
                [folded addObject:process];
            }
        }
        NSArray *matches = exact.count ? exact : folded;
        if (matches.count > 1) {
            NSMutableArray *pids = [NSMutableArray array];
            for (NSDictionary *process in matches) {
                [pids addObject:process[@"pid"] ?: @0];
            }
            return KREMDError(tool, [NSString stringWithFormat:
                @"multiple processes named %@ (pids %@); pass pid", name,
                [pids componentsJoinedByString:@","]]);
        }
        if (matches.count == 0) {
            return KREMDError(tool, [NSString stringWithFormat:
                @"process not found: %@", name]);
        }
        match = matches.firstObject;
    } else {
        return KREMDError(tool, @"attach requires pid or name");
    }
    int pid = [match[@"pid"] intValue];
    if (pid <= 0) {
        return KREMDError(tool, @"kernel_task (pid 0) is not supported");
    }
    NSString *foundName = match[@"name"] ?: @"?";
    NSNumber *foundUID = match[@"uid"] ?: @0;
    NSNumber *foundGID = match[@"gid"] ?: @0;
    NSString *foundKaddrText = match[@"proc"] ?: @"0x0";
    uint64_t foundKaddr = 0;
    KREParseHexUInt64(foundKaddrText, &foundKaddr);
    KREH5GGClearResults();
    KRESetAttachedProcessInfo((pid_t)pid, foundName,
                              foundUID.unsignedIntValue,
                              foundGID.unsignedIntValue, foundKaddr);
    KRELogFormat(@"[mcp] attach pid=%d name=%@ uid=%@ gid=%@ kaddr=%@",
        pid, foundName, foundUID, foundGID, foundKaddrText);
    NSDictionary *payload = @{
        @"pid": @(pid),
        @"name": foundName,
        @"uid": foundUID,
        @"gid": foundGID,
        @"kaddr": foundKaddrText,
    };
    return KREMDStructured(tool, payload, NO);
}

static NSString *KREMDHandleListRegions(NSString *tool,
                                        NSDictionary *arguments) {
    if (!KREEngineReady()) {
        return KREMDError(tool, @"KRW is not ready; run Run Exploit first.");
    }
    int pid = (int)KREMDIntegerArg(arguments, @"pid", KREAttachedPID());
    if (pid <= 0) {
        return KREMDError(tool,
            @"no process attached (pass pid or call attach)");
    }
    NSString *regionError = nil;
    NSArray<NSDictionary<NSString *, id> *> *regions =
        KREListRegions((pid_t)pid, &regionError);
    if (!regions) {
        return KREMDError(tool, regionError ?: @"region listing failed");
    }
    NSMutableArray *regionRows = [NSMutableArray arrayWithCapacity:regions.count];
    for (NSDictionary<NSString *, id> *region in regions) {
        uint64_t start = [region[@"start"] unsignedLongLongValue];
        uint64_t end = [region[@"end"] unsignedLongLongValue];
        [regionRows addObject:@{
            @"start": [NSString stringWithFormat:@"0x%llx", start],
            @"end": [NSString stringWithFormat:@"0x%llx", end],
            @"size": @(end - start),
            @"prot": region[@"prot"] ?: @0,
            @"protString": region[@"protString"] ?: @"---",
            @"isSubMap": region[@"isSubMap"] ?: @NO,
        }];
    }
    NSArray *modules = KREH5GGRangesList((pid_t)pid, @"", NULL) ?: @[];
    NSDictionary *payload = @{
        @"pid": @(pid),
        @"regions": regionRows,
        @"modules": modules,
    };
    return KREMDStructured(tool, payload, YES);
}

static NSString *KREMDHandleReadMemory(NSString *tool,
                                       NSDictionary *arguments) {
    if (!KREEngineReady()) {
        return KREMDError(tool, @"KRW is not ready; run Run Exploit first.");
    }
    int pid = (int)KREMDIntegerArg(arguments, @"pid", KREAttachedPID());
    if (pid <= 0) {
        return KREMDError(tool,
            @"no process attached (pass pid or call attach)");
    }
    uint64_t address = 0;
    if (!KREMDParseAddress(arguments[@"addr"], &address)) {
        return KREMDError(tool,
            @"addr must be a hex (0x...) or decimal address");
    }
    NSInteger length = KREMDIntegerArg(arguments, @"length", 0);
    if (length <= 0 || (NSUInteger)length > kKREMDMaxReadLength) {
        return KREMDError(tool, @"length must be 1..65536");
    }
    NSData *data = nil;
    NSString *error = nil;
    if (!KREReadMemory((pid_t)pid, address, (size_t)length, &data, &error)) {
        return KREMDError(tool, error ?: @"memory read failed");
    }
    const uint8_t *bytes = data.bytes;
    NSMutableString *hex = [NSMutableString stringWithCapacity:data.length * 2];
    for (NSUInteger i = 0; i < data.length; ++i) {
        [hex appendFormat:@"%02x", bytes[i]];
    }
    NSString *ascii = KREMDAsciiDump(data, 4096);
    NSString *text = [NSString stringWithFormat:@"%@\n\nASCII:\n%@", hex, ascii];
    NSDictionary *structured = @{
        @"pid": @(pid),
        @"addr": [NSString stringWithFormat:@"0x%llx", address],
        @"length": @(data.length),
        @"hex": hex,
        @"ascii": ascii,
    };
    return KREMDEnvelope(tool, text, NO, structured);
}

static NSString *KREMDHandleWriteMemory(NSString *tool,
                                        NSDictionary *arguments) {
    if (!KREWriteAccessEnabled()) {
        return KREMDError(tool,
            @"read-only mode: enable memory writes (opt-in) in KRW Engine Settings first.");
    }
    if (!KREEngineReady()) {
        return KREMDError(tool, @"KRW is not ready; run Run Exploit first.");
    }
    int pid = (int)KREMDIntegerArg(arguments, @"pid", KREAttachedPID());
    if (pid <= 0) {
        return KREMDError(tool,
            @"no process attached (pass pid or call attach)");
    }
    uint64_t address = 0;
    if (!KREMDParseAddress(arguments[@"addr"], &address)) {
        return KREMDError(tool,
            @"addr must be a hex (0x...) or decimal address");
    }
    NSData *data = KREParseHexBytes(KREMDStringArg(arguments, @"hexdata"));
    if (!data || data.length == 0) {
        return KREMDError(tool,
            @"hexdata must contain whole hex bytes (e.g. 01 02 ff)");
    }
    NSString *error = nil;
    if (!KREWriteMemory((pid_t)pid, address, data, &error)) {
        return KREMDError(tool, error ?: @"memory write failed");
    }
    KRELogFormat(@"[mcp] write_memory pid=%d addr=0x%llx len=%lu ok",
        pid, address, (unsigned long)data.length);
    NSString *text = [NSString stringWithFormat:
        @"wrote %lu byte(s) to 0x%llx (readback verified)",
        (unsigned long)data.length, address];
    NSDictionary *structured = @{
        @"pid": @(pid),
        @"addr": [NSString stringWithFormat:@"0x%llx", address],
        @"length": @(data.length),
        @"verified": @YES,
    };
    return KREMDEnvelope(tool, text, NO, structured);
}

static NSString *KREMDHandleGetValue(NSString *tool,
                                     NSDictionary *arguments) {
    int pid = (int)KREMDIntegerArg(arguments, @"pid", KREAttachedPID());
    if (pid <= 0) {
        return KREMDError(tool,
            @"no process attached (pass pid or call attach)");
    }
    NSString *address = KREMDStringArg(arguments, @"addr");
    NSString *type = KREMDStringArg(arguments, @"type");
    NSString *error = nil;
    NSString *value = KREH5GGGetValue((pid_t)pid, address ?: @"",
                                      type ?: @"", &error);
    if (error.length) {
        return KREMDError(tool, error);
    }
    return KREMDEnvelope(tool, value ?: @"", NO, @{
        @"pid": @(pid),
        @"addr": address ?: @"",
        @"type": type ?: @"",
        @"value": value ?: @"",
    });
}

static NSString *KREMDHandleSetValue(NSString *tool,
                                     NSDictionary *arguments) {
    if (!KREWriteAccessEnabled()) {
        return KREMDError(tool,
            @"read-only mode: enable memory writes (opt-in) in KRW Engine Settings first.");
    }
    int pid = (int)KREMDIntegerArg(arguments, @"pid", KREAttachedPID());
    if (pid <= 0) {
        return KREMDError(tool,
            @"no process attached (pass pid or call attach)");
    }
    NSString *address = KREMDStringArg(arguments, @"addr");
    NSString *type = KREMDStringArg(arguments, @"type");
    NSString *value = KREMDStringArg(arguments, @"value");
    NSString *error = nil;
    if (!KREH5GGSetValue((pid_t)pid, address ?: @"", value ?: @"",
                         type ?: @"", &error)) {
        return KREMDError(tool, error ?: @"set_value failed");
    }
    KRELogFormat(@"[mcp] set_value pid=%d addr=%@ type=%@ value=%@ ok",
        pid, address ?: @"", type ?: @"", value ?: @"");
    return KREMDEnvelope(tool, @"ok", NO, @{
        @"pid": @(pid),
        @"addr": address ?: @"",
        @"type": type ?: @"",
        @"value": value ?: @"",
        @"ok": @YES,
    });
}

static NSString *KREMDHandleScanNumber(NSString *tool,
                                       NSDictionary *arguments) {
    NSString *value = KREMDStringArg(arguments, @"value");
    NSString *type = KREMDStringArg(arguments, @"type");
    if (!value.length || !type.length) {
        return KREMDError(tool, @"scan_number requires value and type");
    }
    NSString *start = KREMDStringArg(arguments, @"start") ?: @"0x0";
    NSString *end = KREMDStringArg(arguments, @"end") ?: @"0x8000000000";
    uint64_t maxBytes = KREMDUInt64Arg(arguments, @"maxBytes", 0);
    NSString *mode = [KREMDTrim(KREMDStringArg(arguments, @"mode"))
        lowercaseString];
    if (mode.length == 0) mode = @"auto";
    if (![mode isEqualToString:@"auto"] && ![mode isEqualToString:@"new"] &&
        ![mode isEqualToString:@"next"]) {
        return KREMDError(tool, @"mode must be auto, new, or next");
    }
    if ([mode isEqualToString:@"new"]) {
        KREH5GGClearResults();
    }
    NSString *error = nil;
    NSDictionary *stats = nil;
    if ([mode isEqualToString:@"next"]) {
        stats = KREH5GGNext(value, type, &error);
    } else {
        stats = KREH5GGSearchNumber(value, type, start, end, maxBytes, &error);
    }
    if (!stats) {
        return KREMDError(tool, error ?: @"scan failed");
    }
    return KREMDStructured(tool, stats, NO);
}

static NSString *KREMDHandleGetResults(NSString *tool,
                                       NSDictionary *arguments) {
    NSInteger count = KREMDIntegerArg(arguments, @"count", 100);
    if (count <= 0) count = 100;
    if (count > 10000) count = 10000;
    NSInteger offset = KREMDIntegerArg(arguments, @"offset", 0);
    if (offset < 0) offset = 0;
    NSArray<NSDictionary<NSString *, id> *> *rows =
        KREH5GGGetResults(count, offset);
    return KREMDStructured(tool, rows ?: @[], NO);
}

static NSString *KREMDHandleClearResults(NSString *tool) {
    KREH5GGClearResults();
    return KREMDEnvelope(tool, @"cleared", NO, nil);
}

static BOOL KREMDParseBool(id raw, BOOL *value) {
    if ([raw isKindOfClass:NSNumber.class]) {
        *value = [raw boolValue];
        return YES;
    }
    if ([raw isKindOfClass:NSString.class]) {
        NSString *text = [raw lowercaseString];
        if ([text isEqualToString:@"true"] || [text isEqualToString:@"1"] ||
            [text isEqualToString:@"yes"] || [text isEqualToString:@"on"]) {
            *value = YES;
            return YES;
        }
        if ([text isEqualToString:@"false"] || [text isEqualToString:@"0"] ||
            [text isEqualToString:@"no"] || [text isEqualToString:@"off"]) {
            *value = NO;
            return YES;
        }
    }
    return NO;
}

static NSString *KREMDHandleWriteGate(NSString *tool,
                                      NSDictionary *arguments) {
    BOOL enabled = NO;
    if (!KREMDParseBool(arguments[@"enabled"], &enabled)) {
        return KREMDError(tool, @"write_gate requires boolean enabled");
    }
    if (enabled && !KREEngineReady()) {
        return KREMDError(tool, @"KRW is not ready; run Run Exploit first.");
    }
    KRESetWriteAccess(enabled);
    KRELogFormat(@"[mcp] write_gate enabled=%d", enabled ? 1 : 0);
    NSDictionary *payload = @{
        @"writeEnabled": @(KREWriteAccessEnabled()),
        @"readOnly": @(!KREWriteAccessEnabled()),
        @"enabled": @(enabled),
    };
    return KREMDStructured(tool, payload, YES);
}

static NSString *KREMDHandleTool(NSString *toolName,
                                 NSDictionary *arguments,
                                 BOOL *isErrorOut) {
    NSString *result = nil;
    if ([toolName isEqualToString:@"engine_status"]) {
        result = KREMDHandleEngineStatus(toolName);
    } else if ([toolName isEqualToString:@"list_processes"]) {
        result = KREMDHandleListProcesses(toolName, arguments);
    } else if ([toolName isEqualToString:@"attach"]) {
        result = KREMDHandleAttach(toolName, arguments);
    } else if ([toolName isEqualToString:@"list_regions"]) {
        result = KREMDHandleListRegions(toolName, arguments);
    } else if ([toolName isEqualToString:@"read_memory"]) {
        result = KREMDHandleReadMemory(toolName, arguments);
    } else if ([toolName isEqualToString:@"write_memory"]) {
        result = KREMDHandleWriteMemory(toolName, arguments);
    } else if ([toolName isEqualToString:@"get_value"]) {
        result = KREMDHandleGetValue(toolName, arguments);
    } else if ([toolName isEqualToString:@"set_value"]) {
        result = KREMDHandleSetValue(toolName, arguments);
    } else if ([toolName isEqualToString:@"scan_number"]) {
        result = KREMDHandleScanNumber(toolName, arguments);
    } else if ([toolName isEqualToString:@"get_results"]) {
        result = KREMDHandleGetResults(toolName, arguments);
    } else if ([toolName isEqualToString:@"clear_results"]) {
        result = KREMDHandleClearResults(toolName);
    } else if ([toolName isEqualToString:@"write_gate"]) {
        result = KREMDHandleWriteGate(toolName, arguments);
    } else {
        result = KREMDError(toolName, [NSString stringWithFormat:
            @"unknown tool: %@", toolName ?: @""]);
    }
    if (isErrorOut) {
        NSData *data = [result dataUsingEncoding:NSUTF8StringEncoding];
        id parsed = data ? [NSJSONSerialization JSONObjectWithData:data
                                                           options:0
                                                             error:nil]
                         : nil;
        *isErrorOut = [parsed isKindOfClass:NSDictionary.class] &&
            [parsed[@"isError"] boolValue];
    }
    return result;
}

NSString *KREEngineMCPDispatch(NSString *toolName, NSString *argumentsJSON) {
    if (![toolName isKindOfClass:NSString.class] || !toolName.length) {
        return KREMDError(toolName ?: @"", @"toolName is required");
    }
    NSDictionary *arguments = @{};
    if (argumentsJSON != nil) {
        if (![argumentsJSON isKindOfClass:NSString.class]) {
            return KREMDError(toolName, @"argumentsJSON must be a JSON string");
        }
        if (argumentsJSON.length) {
            NSData *data = [argumentsJSON dataUsingEncoding:NSUTF8StringEncoding];
            NSError *parseError = nil;
            id parsed = data ? [NSJSONSerialization JSONObjectWithData:data
                                                               options:0
                                                                 error:&parseError]
                             : nil;
            if (![parsed isKindOfClass:NSDictionary.class]) {
                return KREMDError(toolName,
                    @"arguments must be a JSON object");
            }
            arguments = parsed;
        }
    }
    BOOL isError = NO;
    NSString *result = KREMDHandleTool(toolName, arguments, &isError);
    if (KREEngineMCPIsCoreTool(toolName)) {
        KRELogFormat(@"[mcp] engine tool %@ -> %@", toolName,
            isError ? @"error" : @"ok");
    }
    return result ?: KREMDError(toolName, @"tool handler returned no result");
}
