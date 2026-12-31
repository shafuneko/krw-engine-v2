#import "mcp_server.h"

#import "FloatingHUD.h"
#import "FloatingSystem.h"
#import "engine_bridge.h"
#import "engine_js.h"
#import "engine_log.h"
#import "engine_mem.h"
#import "engine_process.h"
#import "h5gg_engine.h"
#import "krw.h"

#import <arpa/inet.h>
#import <errno.h>
#import <ifaddrs.h>
#import <net/if.h>
#import <netinet/in.h>
#import <pthread.h>
#import <stdatomic.h>
#import <stdlib.h>
#import <string.h>
#import <sys/socket.h>
#import <sys/time.h>
#import <unistd.h>

static const size_t kKREMCPMaxHeaderBytes = 64 * 1024;
static const size_t kKREMCPMaxBodyBytes = 8 * 1024 * 1024;
static const NSUInteger kKREMCPMaxReadLength = 65536;
static const NSUInteger kKREMCPMaxScriptBytes = 8 * 1024 * 1024;

@class KREMCPServer;

typedef struct {
    __unsafe_unretained KREMCPServer *server;
    int listenFD;
    NSUInteger generation;
} KREMCPAcceptArgs;

@interface KREMCPServer ()
@property (nonatomic, readwrite, getter=isRunning) BOOL running;
@property (nonatomic, readwrite) uint16_t port;
@property (nonatomic, copy, readwrite) NSString *token;
@property (nonatomic, assign) int listenFD;
@property (nonatomic, assign) pthread_t thread;
@property (nonatomic, assign) NSUInteger generation;
@property (nonatomic, strong) NSLock *stateLock;
- (void)acceptLoopWithFD:(int)listenFD generation:(NSUInteger)generation;
- (BOOL)isCurrentFD:(int)listenFD generation:(NSUInteger)generation;
- (void)handleClient:(int)client;
@end

#pragma mark - Small helpers

static int KREMCPWriteAll(int fd, const void *buffer, size_t length) {
    const uint8_t *bytes = buffer;
    size_t done = 0;
    while (done < length) {
        ssize_t written = send(fd, bytes + done, length - done, 0);
        if (written < 0) {
            if (errno == EINTR) continue;
            return -1;
        }
        if (written == 0) return -1;
        done += (size_t)written;
    }
    return 0;
}

static BOOL KREMCPTokensEqual(NSString *expected, NSString *provided) {
    if (!expected.length || !provided.length) return NO;
    NSData *a = [expected dataUsingEncoding:NSUTF8StringEncoding];
    NSData *b = [provided dataUsingEncoding:NSUTF8StringEncoding];
    if (a.length != b.length) return NO;
    const uint8_t *pa = a.bytes;
    const uint8_t *pb = b.bytes;
    uint8_t diff = 0;
    for (NSUInteger i = 0; i < a.length; ++i) diff |= (uint8_t)(pa[i] ^ pb[i]);
    return diff == 0;
}

static NSString *KREMCPJSONString(id object) {
    if (!object) return nil;
    NSError *error = nil;
    NSData *data = [NSJSONSerialization dataWithJSONObject:object
                                                   options:NSJSONWritingFragmentsAllowed
                                                     error:&error];
    if (!data) return nil;
    return [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
}

static NSString *KREMCPJSONStringPretty(id object) {
    if (!object) return nil;
    NSError *error = nil;
    NSData *data = [NSJSONSerialization dataWithJSONObject:object
                                                   options:NSJSONWritingPrettyPrinted | NSJSONWritingSortedKeys
                                                     error:&error];
    if (!data) return nil;
    return [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
}

static NSString *KREMCPStringArg(NSDictionary *arguments, NSString *key) {
    id value = arguments[key];
    if ([value isKindOfClass:NSString.class]) return value;
    if ([value isKindOfClass:NSNumber.class]) return [value stringValue];
    return nil;
}

static BOOL KREMCPHasArg(NSDictionary *arguments, NSString *key) {
    id value = arguments[key];
    return value != nil && ![value isKindOfClass:NSNull.class];
}

static NSInteger KREMCPIntegerArg(NSDictionary *arguments, NSString *key,
                                  NSInteger fallback) {
    id value = arguments[key];
    if ([value isKindOfClass:NSNumber.class]) return [value integerValue];
    if ([value isKindOfClass:NSString.class]) return [value integerValue];
    return fallback;
}

static uint64_t KREMCPUInt64Arg(NSDictionary *arguments, NSString *key,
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

static BOOL KREMCPParseAddress(id raw, uint64_t *address) {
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

static NSString *KREMCPScriptsDirectory(void) {
    NSString *directory = [[NSHomeDirectory()
        stringByAppendingPathComponent:@"Documents"]
        stringByAppendingPathComponent:@"scripts"];
    [[NSFileManager defaultManager] createDirectoryAtPath:directory
                              withIntermediateDirectories:YES
                                               attributes:nil
                                                    error:nil];
    return directory;
}

static NSString *KREMCPSanitizeScriptName(NSString *raw,
                                          NSString *defaultExtension,
                                          BOOL requireScriptExtension) {
    if (![raw isKindOfClass:NSString.class]) return nil;
    NSString *name = [raw stringByTrimmingCharactersInSet:
        [NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (name.length == 0 || name.length > 128) return nil;
    if ([name containsString:@"/"] || [name containsString:@"\\"] ||
        [name hasPrefix:@"."]) return nil;
    NSCharacterSet *allowed = [NSCharacterSet
        characterSetWithCharactersInString:@"abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789._-"];
    if ([name rangeOfCharacterFromSet:[allowed invertedSet]].location != NSNotFound) {
        return nil;
    }
    NSString *lower = name.lowercaseString;
    BOOL isJS = [lower hasSuffix:@".js"];
    BOOL isHTML = [lower hasSuffix:@".html"];
    if (!isJS && !isHTML) {
        if (requireScriptExtension || defaultExtension.length == 0) return nil;
        name = [name stringByAppendingString:defaultExtension];
        lower = name.lowercaseString;
        isJS = [lower hasSuffix:@".js"];
        isHTML = [lower hasSuffix:@".html"];
    }
    return (isJS || isHTML) ? name : nil;
}

static NSString *KREMCPTrim(NSString *text) {
    if (!text) return @"";
    return [text stringByTrimmingCharactersInSet:
        [NSCharacterSet whitespaceAndNewlineCharacterSet]];
}

static NSString *KREMCPFetchURLString(NSURL *url, NSString **error) {
    if (!url) {
        if (error) *error = @"invalid URL";
        return nil;
    }
    if ([url isFileURL]) {
        NSError *readError = nil;
        NSString *text = [NSString stringWithContentsOfURL:url
                                                 encoding:NSUTF8StringEncoding
                                                    error:&readError];
        if (!text) {
            if (error) *error = readError.localizedDescription ?: @"file read failed";
        } else if ([text lengthOfBytesUsingEncoding:NSUTF8StringEncoding] >
                   kKREMCPMaxScriptBytes) {
            if (error) *error = @"file exceeds 8 MiB script limit";
            return nil;
        }
        return text;
    }
    NSString *scheme = url.scheme.lowercaseString;
    if (![scheme isEqualToString:@"http"] && ![scheme isEqualToString:@"https"]) {
        if (error) *error = @"URL must be http(s) or file";
        return nil;
    }
    __block NSData *data = nil;
    __block NSError *taskError = nil;
    dispatch_semaphore_t semaphore = dispatch_semaphore_create(0);
    NSURLSessionDataTask *task = [[NSURLSession sharedSession]
        dataTaskWithURL:url completionHandler:^(NSData *body, NSURLResponse *response,
                                               NSError *requestError) {
            data = body;
            taskError = requestError;
            if (!requestError && [response isKindOfClass:NSHTTPURLResponse.class]) {
                NSInteger status = [(NSHTTPURLResponse *)response statusCode];
                if (status < 200 || status >= 300) {
                    taskError = [NSError errorWithDomain:@"KRWEngine"
                        code:status
                        userInfo:@{NSLocalizedDescriptionKey:
                            [NSString stringWithFormat:@"HTTP %ld", (long)status]}];
                }
            }
            dispatch_semaphore_signal(semaphore);
        }];
    [task resume];
    if (dispatch_semaphore_wait(semaphore,
            dispatch_time(DISPATCH_TIME_NOW, 20 * NSEC_PER_SEC)) != 0) {
        [task cancel];
        if (error) *error = @"URL fetch timed out";
        return nil;
    }
    if (taskError || !data) {
        if (error) *error = taskError.localizedDescription ?: @"URL fetch failed";
        return nil;
    }
    if (data.length > kKREMCPMaxScriptBytes) {
        if (error) *error = @"URL content exceeds 8 MiB script limit";
        return nil;
    }
    NSString *text = [[NSString alloc] initWithData:data
                                           encoding:NSUTF8StringEncoding];
    if (!text && error) *error = @"URL content is not valid UTF-8 text";
    return text;
}

static NSString *KREMCPAsciiDump(NSData *data, NSUInteger maxBytes) {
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

#pragma mark - MCP tool definitions

static NSDictionary *KREMCPTool(NSString *name, NSString *description,
                                NSDictionary *properties,
                                NSArray<NSString *> *required) {
    NSMutableDictionary *schema = [NSMutableDictionary dictionaryWithDictionary:@{
        @"type": @"object",
        @"properties": properties ?: @{},
    }];
    if (required.count) schema[@"required"] = required;
    return @{@"name": name, @"description": description, @"inputSchema": schema};
}

static NSArray<NSDictionary *> *KREMCPToolDefinitions(void) {
    NSDictionary *pidProp = @{@"type": @"integer",
        @"description": @"Process id (defaults to the attached process)"};
    return @[
        KREMCPTool(@"engine_status",
            @"Exploit stage/status, kernel base/slide, carrier, attached process, write mode, scan state, MCP info, and Floating System (overlay/HUD) stub status.",
            @{}, @[]),
        KREMCPTool(@"run_exploit",
            @"Run the KRW exploit flow in the app (KASLR -> ANE -> carrier -> layout -> pm self-test) and return the result. Blocking; refused while another exploit operation is in progress. The write gate stays closed. The app UI resyncs when it finishes.",
            @{}, @[]),
        KREMCPTool(@"stop_exploit",
            @"Stop KRW, restore kernel state, clear scan results/JS context/attached target, and close the write gate. Blocking; refused while another exploit operation is in progress.",
            @{}, @[]),
        KREMCPTool(@"list_processes",
            @"Lightweight running-process list via kernel R/W allproc walk (kernel_task excluded): pid, name, uid, gid, kaddr, nameSource. Optional search filters case-insensitively over name, pid, uid, gid, or kaddr.",
            @{@"search": @{@"type": @"string",
                  @"description": @"Optional substring filter (name, pid, uid, gid, kaddr)"}},
            @[]),
        KREMCPTool(@"attach",
            @"Attach to a process by pid or name. Memory/scan tools then default to it.",
            @{@"pid": @{@"type": @"integer"},
              @"name": @{@"type": @"string",
                  @"description": @"Process name, e.g. SpringBoard or the game name"}},
            @[]),
        KREMCPTool(@"list_regions",
            @"List target vm_map regions (start/end/size/prot) and detected Mach-O modules.",
            @{@"pid": pidProp}, @[]),
        KREMCPTool(@"read_memory",
            @"Read process memory (max 65536 bytes). Returns hex followed by an ASCII dump.",
            @{@"addr": @{@"type": @"string",
                  @"description": @"User virtual address, hex (0x...) or decimal"},
              @"length": @{@"type": @"integer", @"description": @"1..65536 bytes"},
              @"pid": pidProp},
            @[@"addr", @"length"]),
        KREMCPTool(@"write_memory",
            @"Write hex bytes to process memory and verify by readback. Refused while read-only mode is active.",
            @{@"addr": @{@"type": @"string"},
              @"hexdata": @{@"type": @"string",
                  @"description": @"Hex bytes, e.g. 01 02 0a ff or 01020aff"},
              @"pid": pidProp},
            @[@"addr", @"hexdata"]),
        KREMCPTool(@"get_value",
            @"Read a typed value (I8/U8/I16/U16/I32/U32/I64/U64/F32/F64). H5GG-compatible.",
            @{@"addr": @{@"type": @"string"},
              @"type": @{@"type": @"string"},
              @"pid": pidProp},
            @[@"addr", @"type"]),
        KREMCPTool(@"set_value",
            @"Write a typed value and verify by readback. Refused while read-only mode is active.",
            @{@"addr": @{@"type": @"string"},
              @"type": @{@"type": @"string"},
              @"value": @{@"type": @"string"},
              @"pid": pidProp},
            @[@"addr", @"type", @"value"]),
        KREMCPTool(@"scan_number",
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
        KREMCPTool(@"get_results",
            @"Return current scan candidates (address, current value, type).",
            @{@"count": @{@"type": @"integer",
                  @"description": @"Max results to return (default 100, max 10000)"},
              @"offset": @{@"type": @"integer", @"description": @"Skip count (default 0)"}},
            @[]),
        KREMCPTool(@"clear_results",
            @"Clear scan results and start a fresh search next time.", @{}, @[]),
        KREMCPTool(@"eval_js",
            @"Evaluate JavaScript in the engine's JavaScriptCore context (h5gg.*, krw.*, and hud.* available) and return the result as text/JSON. Large results and full JavaScript errors are returned.",
            @{@"code": @{@"type": @"string"}}, @[@"code"]),
        KREMCPTool(@"load_js",
            @"Fetch/evaluate JavaScript in the engine JS context (code or url). If name is given, it is also saved to Documents/scripts.",
            @{@"code": @{@"type": @"string"},
              @"url": @{@"type": @"string"},
              @"name": @{@"type": @"string"}},
            @[]),
        KREMCPTool(@"load_html",
            @"Store HTML (inline html or http/https/file url) in Documents/scripts. Storage only: this build has no WebView or HTML renderer; use eval_js/load_js for engine JavaScript.",
            @{@"html": @{@"type": @"string"},
              @"url": @{@"type": @"string"},
              @"name": @{@"type": @"string",
                  @"description": @"Optional .html file name (default modmenu.html)"}},
            @[]),
        KREMCPTool(@"save_script",
            @"Save a script (.js/.html) to Documents/scripts so it persists across launches.",
            @{@"name": @{@"type": @"string"},
              @"code": @{@"type": @"string"}},
            @[@"name", @"code"]),
        KREMCPTool(@"list_scripts",
            @"List saved scripts in Documents/scripts.", @{}, @[]),
        KREMCPTool(@"read_script",
            @"Return the contents of a saved script.",
            @{@"name": @{@"type": @"string"}}, @[@"name"]),
        KREMCPTool(@"delete_script",
            @"Delete a saved script.",
            @{@"name": @{@"type": @"string"}}, @[@"name"]),
        KREMCPTool(@"get_logs",
            @"Return recent KRW Engine log lines.",
            @{@"tail": @{@"type": @"integer",
                  @"description": @"Number of trailing lines (default 200, max 2000)"}},
            @[]),
        KREMCPTool(@"overlay_status",
            @"Floating System status (overlay/HUD backend). Returns JSON: available/ready/backend/state/components/hud counters. In this build the backend is a stub (available=false, state=not-installed).",
            @{}, @[]),
        KREMCPTool(@"overlay_show",
            @"Request overlay window creation through the Floating System (OverlayShow). Stub in this build: returns an error explaining the backend is not installed.",
            @{@"id": @{@"type": @"string",
                  @"description": @"Overlay identifier (default main)"},
              @"config": @{@"type": @"string",
                  @"description": @"Optional JSON configuration for the overlay"}},
            @[]),
        KREMCPTool(@"overlay_hide",
            @"Request overlay window removal through the Floating System (OverlayHide). Stub in this build: returns an error explaining the backend is not installed.",
            @{@"id": @{@"type": @"string",
                  @"description": @"Overlay identifier (default main)"}},
            @[]),
        KREMCPTool(@"overlay_update",
            @"Request an overlay window update through the Floating System (OverlayUpdate). Stub in this build: returns an error explaining the backend is not installed.",
            @{@"id": @{@"type": @"string",
                  @"description": @"Overlay identifier (default main)"},
              @"payload": @{@"type": @"string",
                  @"description": @"Optional JSON payload for the overlay"}},
            @[]),
    ];
}

#pragma mark - MCP tools

static NSDictionary *KREMCPText(NSString *text, BOOL isError) {
    return @{
        @"content": @[@{@"type": @"text", @"text": text ?: @""}],
        @"isError": @(isError),
    };
}

static NSDictionary *KREMCPJSONResult(id object, BOOL isError) {
    return KREMCPText(KREMCPJSONString(object) ?: @"{}", isError);
}

static NSDictionary *KREMCPHandleTool(NSString *toolName,
                                      NSDictionary *arguments,
                                      BOOL *isErrorOut) {
    *isErrorOut = NO;
    if ([toolName isEqualToString:@"engine_status"]) {
        KRWInfo info = krw_info();
        KREMCPServer *server = [KREMCPServer sharedServer];
        NSDictionary *status = @{
            @"version": KREEngineVersion(),
            @"build": @"v3-clean",
            @"phase": @"v3-clean",
            @"app": @"KRW Engine",
            @"exploitStage": KREExploitStageName(KREExploitStageNow()),
            @"exploitReady": @(KREExploitReady()),
            @"exploitOperationBusy": @(KREExploitOperationBusy()),
            @"krwActive": @(krw_is_ready()),
            @"kernelBase": [NSString stringWithFormat:@"0x%llx", info.kernelBase],
            @"kernelSlide": [NSString stringWithFormat:@"0x%llx", info.kernelSlide],
            @"carrier": KRECarrierText() ?: @"-",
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
            @"mcpRunning": @(server.isRunning),
            @"mcpPort": @(server.port),
            @"mcpEndpoint": server.endpointURL ?: @"",
            @"summary": KREExploitSummary() ?: @"",
            @"failure": KREExploitFailureText() ?: @"",
            @"overlay": FloatingSystemStatus(),
        };
        return KREMCPText(KREMCPJSONStringPretty(status) ?: @"{}", NO);
    }
    if ([toolName isEqualToString:@"run_exploit"] ||
        [toolName isEqualToString:@"stop_exploit"]) {
        BOOL isRun = [toolName isEqualToString:@"run_exploit"];
        if (KREExploitOperationBusy()) {
            *isErrorOut = YES;
            return KREMCPText(@"another exploit operation is already in progress", YES);
        }
        KRELogFormat(@"[mcp] %@ requested", toolName);
        KRELogBlock logger = ^(NSString *line) {
            if (line.length) KRELogWrite(line);
        };
        BOOL ok = isRun ? KRERunExploit(logger, nil) : KREStopExploit(logger);
        KRWInfo info = krw_info();
        NSDictionary *payload = @{
            @"ok": @(ok),
            @"exploitReady": @(KREExploitReady()),
            @"stage": KREExploitStageName(KREExploitStageNow()),
            @"kernelBase": [NSString stringWithFormat:@"0x%llx", info.kernelBase],
            @"kernelSlide": [NSString stringWithFormat:@"0x%llx", info.kernelSlide],
            @"carrier": KRECarrierText() ?: @"-",
            @"summary": KREExploitSummary() ?: @"",
            @"failure": KREExploitFailureText() ?: @"",
        };
        *isErrorOut = !ok;
        return KREMCPJSONResult(payload, !ok);
    }
    if ([toolName isEqualToString:@"list_processes"]) {
        if (!KREExploitReady()) {
            *isErrorOut = YES;
            return KREMCPText(@"KRW is not ready; run Run Exploit first.", YES);
        }
        NSString *error = nil;
        NSString *search = KREMCPStringArg(arguments, @"search");
        NSArray<NSDictionary<NSString *, id> *> *list =
            KREListProcessesMatching(search, &error);
        if (!list) {
            *isErrorOut = YES;
            return KREMCPText(error ?: @"process listing failed", YES);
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
        return KREMCPJSONResult(rows, NO);
    }
    if ([toolName isEqualToString:@"attach"]) {
        if (!KREExploitReady()) {
            *isErrorOut = YES;
            return KREMCPText(@"KRW is not ready; run Run Exploit first.", YES);
        }
        NSString *error = nil;
        NSArray<NSDictionary<NSString *, id> *> *list =
            KREListProcessesMatching(nil, &error);
        if (!list) {
            *isErrorOut = YES;
            return KREMCPText(error ?: @"process listing failed", YES);
        }
        NSDictionary *match = nil;
        id pidValue = arguments[@"pid"];
        NSString *name = KREMCPStringArg(arguments, @"name");
        if (pidValue != nil && ![pidValue isKindOfClass:NSNull.class]) {
            NSInteger wanted = KREMCPIntegerArg(arguments, @"pid", 0);
            if (wanted <= 0) {
                *isErrorOut = YES;
                return KREMCPText(@"kernel_task (pid 0) and invalid pids are not supported; pass an app process pid", YES);
            }
            for (NSDictionary *process in list) {
                if ([process[@"pid"] integerValue] == wanted) {
                    match = process;
                    break;
                }
            }
            if (!match) {
                *isErrorOut = YES;
                return KREMCPText([NSString stringWithFormat:@"pid %ld not found", (long)wanted], YES);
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
                *isErrorOut = YES;
                NSMutableArray *pids = [NSMutableArray array];
                for (NSDictionary *process in matches) [pids addObject:process[@"pid"] ?: @0];
                return KREMCPText([NSString stringWithFormat:
                    @"multiple processes named %@ (pids %@); pass pid", name,
                    [pids componentsJoinedByString:@","]], YES);
            }
            if (matches.count == 0) {
                *isErrorOut = YES;
                return KREMCPText([NSString stringWithFormat:@"process not found: %@", name], YES);
            }
            match = matches.firstObject;
        } else {
            *isErrorOut = YES;
            return KREMCPText(@"attach requires pid or name", YES);
        }
        int pid = [match[@"pid"] intValue];
        if (pid <= 0) {
            *isErrorOut = YES;
            return KREMCPText(@"kernel_task (pid 0) is not supported", YES);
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
        return KREMCPJSONResult(@{
            @"pid": @(pid),
            @"name": foundName,
            @"uid": foundUID,
            @"gid": foundGID,
            @"kaddr": foundKaddrText,
        }, NO);
    }
    if ([toolName isEqualToString:@"list_regions"]) {
        if (!KREExploitReady()) {
            *isErrorOut = YES;
            return KREMCPText(@"KRW is not ready; run Run Exploit first.", YES);
        }
        int pid = (int)KREMCPIntegerArg(arguments, @"pid", KREAttachedPID());
        if (pid <= 0) {
            *isErrorOut = YES;
            return KREMCPText(@"no process attached (pass pid or call attach)", YES);
        }
        NSString *regionError = nil;
        NSArray<NSDictionary<NSString *, id> *> *regions =
            KREListRegions((pid_t)pid, &regionError);
        if (!regions) {
            *isErrorOut = YES;
            return KREMCPText(regionError ?: @"region listing failed", YES);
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
        NSDictionary *payload = @{@"pid": @(pid),
            @"regions": regionRows, @"modules": modules};
        return KREMCPText(KREMCPJSONStringPretty(payload) ?: @"{}", NO);
    }
    if ([toolName isEqualToString:@"read_memory"]) {
        if (!KREExploitReady()) {
            *isErrorOut = YES;
            return KREMCPText(@"KRW is not ready; run Run Exploit first.", YES);
        }
        int pid = (int)KREMCPIntegerArg(arguments, @"pid", KREAttachedPID());
        if (pid <= 0) {
            *isErrorOut = YES;
            return KREMCPText(@"no process attached (pass pid or call attach)", YES);
        }
        uint64_t address = 0;
        if (!KREMCPParseAddress(arguments[@"addr"], &address)) {
            *isErrorOut = YES;
            return KREMCPText(@"addr must be a hex (0x...) or decimal address", YES);
        }
        NSInteger length = KREMCPIntegerArg(arguments, @"length", 0);
        if (length <= 0 || (NSUInteger)length > kKREMCPMaxReadLength) {
            *isErrorOut = YES;
            return KREMCPText(@"length must be 1..65536", YES);
        }
        NSData *data = nil;
        NSString *error = nil;
        if (!KREReadMemory((pid_t)pid, address, (size_t)length, &data, &error)) {
            *isErrorOut = YES;
            return KREMCPText(error ?: @"memory read failed", YES);
        }
        const uint8_t *bytes = data.bytes;
        NSMutableString *hex = [NSMutableString stringWithCapacity:data.length * 2];
        for (NSUInteger i = 0; i < data.length; ++i) {
            [hex appendFormat:@"%02x", bytes[i]];
        }
        NSString *ascii = KREMCPAsciiDump(data, 4096);
        NSString *text = [NSString stringWithFormat:@"%@\n\nASCII:\n%@", hex, ascii];
        return KREMCPText(text, NO);
    }
    if ([toolName isEqualToString:@"write_memory"]) {
        if (!KREWriteAccessEnabled()) {
            *isErrorOut = YES;
            return KREMCPText(@"read-only mode: enable memory writes (opt-in) in KRW Engine Settings first.", YES);
        }
        if (!KREExploitReady()) {
            *isErrorOut = YES;
            return KREMCPText(@"KRW is not ready; run Run Exploit first.", YES);
        }
        int pid = (int)KREMCPIntegerArg(arguments, @"pid", KREAttachedPID());
        if (pid <= 0) {
            *isErrorOut = YES;
            return KREMCPText(@"no process attached (pass pid or call attach)", YES);
        }
        uint64_t address = 0;
        if (!KREMCPParseAddress(arguments[@"addr"], &address)) {
            *isErrorOut = YES;
            return KREMCPText(@"addr must be a hex (0x...) or decimal address", YES);
        }
        NSData *data = KREParseHexBytes(KREMCPStringArg(arguments, @"hexdata"));
        if (!data || data.length == 0) {
            *isErrorOut = YES;
            return KREMCPText(@"hexdata must contain whole hex bytes (e.g. 01 02 ff)", YES);
        }
        NSString *error = nil;
        if (!KREWriteMemory((pid_t)pid, address, data, &error)) {
            *isErrorOut = YES;
            return KREMCPText(error ?: @"memory write failed", YES);
        }
        KRELogFormat(@"[mcp] write_memory pid=%d addr=0x%llx len=%lu ok",
            pid, address, (unsigned long)data.length);
        return KREMCPText([NSString stringWithFormat:@"wrote %lu byte(s) to 0x%llx (readback verified)",
            (unsigned long)data.length, address], NO);
    }
    if ([toolName isEqualToString:@"get_value"]) {
        int pid = (int)KREMCPIntegerArg(arguments, @"pid", KREAttachedPID());
        if (pid <= 0) {
            *isErrorOut = YES;
            return KREMCPText(@"no process attached (pass pid or call attach)", YES);
        }
        NSString *address = KREMCPStringArg(arguments, @"addr");
        NSString *type = KREMCPStringArg(arguments, @"type");
        NSString *error = nil;
        NSString *value = KREH5GGGetValue((pid_t)pid, address ?: @"", type ?: @"", &error);
        if (error.length) {
            *isErrorOut = YES;
            return KREMCPText(error, YES);
        }
        return KREMCPText(value ?: @"", NO);
    }
    if ([toolName isEqualToString:@"set_value"]) {
        if (!KREWriteAccessEnabled()) {
            *isErrorOut = YES;
            return KREMCPText(@"read-only mode: enable memory writes (opt-in) in KRW Engine Settings first.", YES);
        }
        int pid = (int)KREMCPIntegerArg(arguments, @"pid", KREAttachedPID());
        if (pid <= 0) {
            *isErrorOut = YES;
            return KREMCPText(@"no process attached (pass pid or call attach)", YES);
        }
        NSString *address = KREMCPStringArg(arguments, @"addr");
        NSString *type = KREMCPStringArg(arguments, @"type");
        NSString *value = KREMCPStringArg(arguments, @"value");
        NSString *error = nil;
        if (!KREH5GGSetValue((pid_t)pid, address ?: @"", value ?: @"",
                             type ?: @"", &error)) {
            *isErrorOut = YES;
            return KREMCPText(error ?: @"set_value failed", YES);
        }
        KRELogFormat(@"[mcp] set_value pid=%d addr=%@ type=%@ value=%@ ok",
            pid, address ?: @"", type ?: @"", value ?: @"");
        return KREMCPText(@"ok", NO);
    }
    if ([toolName isEqualToString:@"scan_number"]) {
        NSString *value = KREMCPStringArg(arguments, @"value");
        NSString *type = KREMCPStringArg(arguments, @"type");
        if (!value.length || !type.length) {
            *isErrorOut = YES;
            return KREMCPText(@"scan_number requires value and type", YES);
        }
        NSString *start = KREMCPStringArg(arguments, @"start") ?: @"0x0";
        NSString *end = KREMCPStringArg(arguments, @"end") ?: @"0x8000000000";
        uint64_t maxBytes = KREMCPUInt64Arg(arguments, @"maxBytes", 0);
        NSString *mode = [KREMCPTrim(KREMCPStringArg(arguments, @"mode")) lowercaseString];
        if (mode.length == 0) mode = @"auto";
        if (![mode isEqualToString:@"auto"] && ![mode isEqualToString:@"new"] &&
            ![mode isEqualToString:@"next"]) {
            *isErrorOut = YES;
            return KREMCPText(@"mode must be auto, new, or next", YES);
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
            *isErrorOut = YES;
            return KREMCPText(error ?: @"scan failed", YES);
        }
        return KREMCPJSONResult(stats, NO);
    }
    if ([toolName isEqualToString:@"get_results"]) {
        NSInteger count = KREMCPIntegerArg(arguments, @"count", 100);
        if (count <= 0) count = 100;
        if (count > 10000) count = 10000;
        NSInteger offset = KREMCPIntegerArg(arguments, @"offset", 0);
        if (offset < 0) offset = 0;
        NSArray<NSDictionary<NSString *, id> *> *rows =
            KREH5GGGetResults(count, offset);
        return KREMCPJSONResult(rows ?: @[], NO);
    }
    if ([toolName isEqualToString:@"clear_results"]) {
        KREH5GGClearResults();
        return KREMCPText(@"cleared", NO);
    }
    if ([toolName isEqualToString:@"eval_js"]) {
        NSString *code = KREMCPStringArg(arguments, @"code");
        if (!code.length) {
            *isErrorOut = YES;
            return KREMCPText(@"eval_js requires code", YES);
        }
        NSString *text = nil, *error = nil;
        if (!KREEvalJS(code, &text, &error)) {
            *isErrorOut = YES;
            return KREMCPText(error ?: @"JavaScript evaluation failed", YES);
        }
        return KREMCPText(text ?: @"undefined", NO);
    }
    if ([toolName isEqualToString:@"load_js"]) {
        NSString *code = KREMCPStringArg(arguments, @"code");
        NSString *urlText = KREMCPStringArg(arguments, @"url");
        NSString *name = KREMCPStringArg(arguments, @"name");
        NSString *error = nil;
        if (!code.length && urlText.length) {
            NSURL *url = [NSURL URLWithString:urlText];
            code = KREMCPFetchURLString(url, &error);
            if (!code) {
                *isErrorOut = YES;
                return KREMCPText(error ?: @"script fetch failed", YES);
            }
        }
        if (!code.length) {
            *isErrorOut = YES;
            return KREMCPText(@"load_js requires non-empty code or url", YES);
        }
        NSString *savedPath = nil;
        if (name.length) {
            NSString *scriptName = KREMCPSanitizeScriptName(name, @".js", NO);
            if (!scriptName || ![scriptName.lowercaseString hasSuffix:@".js"]) {
                *isErrorOut = YES;
                return KREMCPText(@"invalid script name (use letters, digits, ._- and .js suffix)", YES);
            }
            savedPath = [KREMCPScriptsDirectory()
                stringByAppendingPathComponent:scriptName];
            NSError *writeError = nil;
            if (![code writeToFile:savedPath atomically:YES
                          encoding:NSUTF8StringEncoding error:&writeError]) {
                *isErrorOut = YES;
                return KREMCPText(writeError.localizedDescription ?: @"save failed", YES);
            }
        }
        NSString *text = nil;
        if (!KREEvalJS(code, &text, &error)) {
            *isErrorOut = YES;
            NSString *message = error ?: @"JavaScript evaluation failed";
            if (savedPath) {
                message = [message stringByAppendingFormat:@"\n(saved: %@)", savedPath];
            }
            return KREMCPText(message, YES);
        }
        if (savedPath) {
            return KREMCPText([NSString stringWithFormat:@"%@\n(saved: %@)",
                text ?: @"undefined", savedPath], NO);
        }
        return KREMCPText(text ?: @"undefined", NO);
    }
    if ([toolName isEqualToString:@"load_html"]) {
        NSString *html = KREMCPStringArg(arguments, @"html");
        NSString *urlText = KREMCPStringArg(arguments, @"url");
        NSString *name = KREMCPStringArg(arguments, @"name");
        NSString *error = nil;
        if (!html.length && urlText.length) {
            NSURL *url = [NSURL URLWithString:urlText];
            html = KREMCPFetchURLString(url, &error);
            if (!html) {
                *isErrorOut = YES;
                return KREMCPText(error ?: @"HTML fetch failed", YES);
            }
        }
        if (!html.length) {
            *isErrorOut = YES;
            return KREMCPText(@"load_html requires non-empty html or url", YES);
        }
        NSString *scriptName = KREMCPSanitizeScriptName(
            name.length ? name : @"modmenu.html", @".html", NO);
        if (!scriptName || ![scriptName.lowercaseString hasSuffix:@".html"]) {
            *isErrorOut = YES;
            return KREMCPText(@"invalid HTML name (use letters, digits, ._- and .html suffix)", YES);
        }
        NSString *savedPath = [KREMCPScriptsDirectory()
            stringByAppendingPathComponent:scriptName];
        NSError *writeError = nil;
        if (![html writeToFile:savedPath atomically:YES
                      encoding:NSUTF8StringEncoding error:&writeError]) {
            *isErrorOut = YES;
            return KREMCPText(writeError.localizedDescription ?: @"HTML save failed", YES);
        }
        NSUInteger byteCount = [html lengthOfBytesUsingEncoding:NSUTF8StringEncoding];
        NSDictionary *reply = @{
            @"saved": savedPath,
            @"bytes": @(byteCount),
            @"note": @"Stored in Documents/scripts (storage only; this build has no WebView/HTML renderer). Use eval_js/load_js for engine JavaScript.",
        };
        KRELogFormat(@"[mcp] load_html saved %@ (%lu bytes)",
            scriptName, (unsigned long)byteCount);
        return KREMCPJSONResult(reply, NO);
    }
    if ([toolName isEqualToString:@"save_script"] ||
        [toolName isEqualToString:@"read_script"] ||
        [toolName isEqualToString:@"delete_script"]) {
        NSString *rawName = KREMCPStringArg(arguments, @"name");
        NSString *scriptName = KREMCPSanitizeScriptName(rawName, nil, YES);
        if (!scriptName) {
            *isErrorOut = YES;
            return KREMCPText(@"invalid script name (use letters, digits, ._- and .js/.html suffix)", YES);
        }
        NSString *path = [KREMCPScriptsDirectory()
            stringByAppendingPathComponent:scriptName];
        if ([toolName isEqualToString:@"save_script"]) {
            NSString *code = KREMCPStringArg(arguments, @"code");
            if (code == nil) {
                *isErrorOut = YES;
                return KREMCPText(@"save_script requires code", YES);
            }
            NSError *writeError = nil;
            if (![code writeToFile:path atomically:YES encoding:NSUTF8StringEncoding
                             error:&writeError]) {
                *isErrorOut = YES;
                return KREMCPText(writeError.localizedDescription ?: @"save failed", YES);
            }
            KRELogFormat(@"[mcp] save_script %@ (%lu bytes)", scriptName,
                (unsigned long)[code lengthOfBytesUsingEncoding:NSUTF8StringEncoding]);
            return KREMCPText(path, NO);
        }
        if ([toolName isEqualToString:@"read_script"]) {
            NSError *readError = nil;
            NSString *code = [NSString stringWithContentsOfFile:path
                                                       encoding:NSUTF8StringEncoding
                                                          error:&readError];
            if (!code) {
                *isErrorOut = YES;
                return KREMCPText(readError.localizedDescription ?: @"script not found", YES);
            }
            return KREMCPText(code, NO);
        }
        NSError *removeError = nil;
        if (![[NSFileManager defaultManager] removeItemAtPath:path error:&removeError]) {
            *isErrorOut = YES;
            return KREMCPText(removeError.localizedDescription ?: @"delete failed", YES);
        }
        KRELogFormat(@"[mcp] delete_script %@", scriptName);
        return KREMCPText(@"deleted", NO);
    }
    if ([toolName isEqualToString:@"list_scripts"]) {
        NSString *directory = KREMCPScriptsDirectory();
        NSArray<NSString *> *files =
            [[NSFileManager defaultManager] contentsOfDirectoryAtPath:directory error:nil] ?: @[];
        NSMutableArray *rows = [NSMutableArray array];
        for (NSString *file in [files sortedArrayUsingSelector:@selector(compare:)]) {
            if ([file hasPrefix:@"."]) continue;
            NSString *lower = file.lowercaseString;
            if (![lower hasSuffix:@".js"] && ![lower hasSuffix:@".html"]) continue;
            NSString *path = [directory stringByAppendingPathComponent:file];
            NSDictionary *attributes = [[NSFileManager defaultManager]
                attributesOfItemAtPath:path error:nil];
            NSDate *modified = attributes[NSFileModificationDate];
            [rows addObject:@{
                @"name": file,
                @"size": attributes[NSFileSize] ?: @0,
                @"modified": modified ?
                    [[NSISO8601DateFormatter new] stringFromDate:modified] : @"",
            }];
        }
        return KREMCPJSONResult(rows, NO);
    }
    if ([toolName isEqualToString:@"get_logs"]) {
        NSInteger tail = KREMCPIntegerArg(arguments, @"tail", 200);
        if (tail <= 0) tail = 200;
        if (tail > 2000) tail = 2000;
        NSArray<NSString *> *lines = KRELogRecentLines();
        NSUInteger start = lines.count > (NSUInteger)tail ?
            lines.count - (NSUInteger)tail : 0;
        NSArray<NSString *> *slice = [lines subarrayWithRange:
            NSMakeRange(start, lines.count - start)];
        return KREMCPText([slice componentsJoinedByString:@"\n"], NO);
    }
    if ([toolName isEqualToString:@"overlay_status"]) {
        return KREMCPText(KREMCPJSONStringPretty(FloatingSystemStatus()) ?: @"{}", NO);
    }
    if ([toolName isEqualToString:@"overlay_show"] ||
        [toolName isEqualToString:@"overlay_hide"] ||
        [toolName isEqualToString:@"overlay_update"]) {
        NSString *identifier = KREMCPStringArg(arguments, @"id");
        if (!identifier.length) identifier = nil;
        NSString *error = nil;
        BOOL ok = NO;
        if ([toolName isEqualToString:@"overlay_show"]) {
            NSString *config = KREMCPStringArg(arguments, @"config");
            ok = OverlayShow(identifier, config, &error);
        } else if ([toolName isEqualToString:@"overlay_hide"]) {
            ok = OverlayHide(identifier, &error);
        } else {
            NSString *payload = KREMCPStringArg(arguments, @"payload");
            ok = OverlayUpdate(identifier, payload, &error);
        }
        if (!ok) {
            *isErrorOut = YES;
            return KREMCPText(error ?: [NSString stringWithFormat:@"%@ failed", toolName], YES);
        }
        return KREMCPText(KREMCPJSONStringPretty(FloatingSystemStatus()) ?: @"{}", NO);
    }
    *isErrorOut = YES;
    return KREMCPText([NSString stringWithFormat:@"unknown tool: %@", toolName], YES);
}

#pragma mark - JSON-RPC 2.0

NSString *KREHandleMCPJSONRPC(NSString *body) {
    NSData *data = [body dataUsingEncoding:NSUTF8StringEncoding];
    NSError *parseError = nil;
    id object = data ? [NSJSONSerialization JSONObjectWithData:data
                                                       options:0
                                                         error:&parseError] : nil;
    if (!object) {
        return KREMCPJSONString(@{@"jsonrpc": @"2.0", @"id": NSNull.null,
            @"error": @{@"code": @-32700, @"message": @"Parse error"}});
    }
    if (![object isKindOfClass:NSDictionary.class]) {
        return KREMCPJSONString(@{@"jsonrpc": @"2.0", @"id": NSNull.null,
            @"error": @{@"code": @-32600, @"message": @"Invalid Request"}});
    }
    NSDictionary *request = object;
    BOOL hasID = request[@"id"] != nil;
    id requestID = hasID ? request[@"id"] : NSNull.null;
    NSString *method = [request[@"method"] isKindOfClass:NSString.class] ?
        request[@"method"] : nil;
    id params = request[@"params"];
    if (!method || !([request[@"jsonrpc"] isEqual:@"2.0"])) {
        if (!hasID) return nil;
        return KREMCPJSONString(@{@"jsonrpc": @"2.0", @"id": requestID,
            @"error": @{@"code": @-32600, @"message": @"Invalid Request"}});
    }
    if ([method hasPrefix:@"notifications/"] || !hasID) {
        return nil;
    }
    id result = nil;
    NSDictionary *errorObject = nil;
    if ([method isEqualToString:@"initialize"]) {
        NSString *protocol = @"2025-06-18";
        if ([params isKindOfClass:NSDictionary.class] &&
            [params[@"protocolVersion"] isKindOfClass:NSString.class]) {
            protocol = params[@"protocolVersion"];
        }
        result = @{
            @"protocolVersion": protocol,
            @"capabilities": @{@"tools": @{}},
            @"serverInfo": @{@"name": @"krw-engine",
                             @"version": KREEngineVersion()},
            @"instructions": @"KRW Engine v3 clean app: external kernel R/W engine with JSC brain and LAN MCP server. Run Exploit in the app (or call run_exploit) first. Read-only by default; writes require explicit opt-in in Settings. Use h5gg.*, krw.*, and hud.* in eval_js/load_js. Floating System overlay tools are stubs until the jinsb backend is integrated.",
        };
    } else if ([method isEqualToString:@"ping"]) {
        result = @{};
    } else if ([method isEqualToString:@"tools/list"]) {
        result = @{@"tools": KREMCPToolDefinitions()};
    } else if ([method isEqualToString:@"tools/call"]) {
        if (![params isKindOfClass:NSDictionary.class] ||
            ![params[@"name"] isKindOfClass:NSString.class]) {
            errorObject = @{@"code": @-32602, @"message": @"Invalid params"};
        } else {
            NSString *toolName = params[@"name"];
            NSDictionary *arguments = [params[@"arguments"] isKindOfClass:NSDictionary.class] ?
                params[@"arguments"] : @{};
            BOOL isError = NO;
            NSDictionary *toolResult = KREMCPHandleTool(toolName, arguments, &isError);
            KRELogFormat(@"[mcp] tools/call %@ -> %@", toolName,
                isError ? @"error" : @"ok");
            result = toolResult;
        }
    } else {
        errorObject = @{@"code": @-32601,
            @"message": [NSString stringWithFormat:@"Method not found: %@", method]};
    }
    if (errorObject) {
        return KREMCPJSONString(@{@"jsonrpc": @"2.0", @"id": requestID,
                                  @"error": errorObject});
    }
    return KREMCPJSONString(@{@"jsonrpc": @"2.0", @"id": requestID,
                              @"result": result ?: @{}});
}

#pragma mark - HTTP server

static void *KREMCPAcceptThread(void *arg) {
    @autoreleasepool {
        KREMCPAcceptArgs *context = (KREMCPAcceptArgs *)arg;
        KREMCPServer *server = context->server;
        int fd = context->listenFD;
        NSUInteger generation = context->generation;
        free(context);
        [server acceptLoopWithFD:fd generation:generation];
    }
    return NULL;
}

@implementation KREMCPServer

+ (instancetype)sharedServer {
    static KREMCPServer *server;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        server = [[KREMCPServer alloc] init];
    });
    return server;
}

- (instancetype)init {
    self = [super init];
    if (self) {
        _stateLock = [NSLock new];
        _listenFD = -1;
        _port = 8765;
        uint8_t randomBytes[16] = {0};
        arc4random_buf(randomBytes, sizeof(randomBytes));
        NSMutableString *token = [NSMutableString stringWithCapacity:32];
        for (int i = 0; i < 16; ++i) {
            [token appendFormat:@"%02x", randomBytes[i]];
        }
        _token = [token copy];
    }
    return self;
}

+ (NSString *)localIPv4Address {
    struct ifaddrs *interfaces = NULL;
    if (getifaddrs(&interfaces) != 0 || !interfaces) return @"127.0.0.1";
    NSString *fallback = nil;
    NSString *preferred = nil;
    for (struct ifaddrs *entry = interfaces; entry; entry = entry->ifa_next) {
        if (!entry->ifa_addr || entry->ifa_addr->sa_family != AF_INET) continue;
        if ((entry->ifa_flags & IFF_LOOPBACK) != 0) continue;
        if ((entry->ifa_flags & IFF_UP) == 0) continue;
        char address[INET_ADDRSTRLEN] = {0};
        struct sockaddr_in *socketAddress =
            (struct sockaddr_in *)entry->ifa_addr;
        if (!inet_ntop(AF_INET, &socketAddress->sin_addr, address,
                       sizeof(address))) continue;
        NSString *text = [NSString stringWithUTF8String:address];
        if (!text.length) continue;
        if (strcmp(entry->ifa_name, "en0") == 0) {
            preferred = text;
            break;
        }
        if (!fallback) fallback = text;
    }
    freeifaddrs(interfaces);
    return preferred ?: fallback ?: @"127.0.0.1";
}

- (NSString *)endpointURL {
    uint16_t port = self.port ? self.port : 8765;
    return [NSString stringWithFormat:@"http://%@:%u/mcp",
        [KREMCPServer localIPv4Address], (unsigned)port];
}

- (BOOL)startOnPort:(uint16_t)port error:(NSString **)error {
    if (error) *error = nil;
    if (port == 0) port = 8765;
    if (port < 1024) {
        if (error) *error = @"Port must be 1024–65535";
        return NO;
    }
    [self.stateLock lock];
    @try {
        if (self.running) {
            if (error) *error = @"MCP server is already running";
            return NO;
        }
        int fd = socket(AF_INET, SOCK_STREAM, 0);
        if (fd < 0) {
            if (error) *error = [NSString stringWithFormat:
                @"socket() failed: %s", strerror(errno)];
            return NO;
        }
        int reuse = 1;
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &reuse, sizeof(reuse));
        struct sockaddr_in address = {0};
        address.sin_len = sizeof(address);
        address.sin_family = AF_INET;
        address.sin_addr.s_addr = htonl(INADDR_ANY);
        address.sin_port = htons(port);
        if (bind(fd, (struct sockaddr *)&address, sizeof(address)) != 0) {
            if (error) *error = [NSString stringWithFormat:
                @"bind(%u) failed: %s", (unsigned)port, strerror(errno)];
            close(fd);
            return NO;
        }
        if (listen(fd, 8) != 0) {
            if (error) *error = [NSString stringWithFormat:
                @"listen() failed: %s", strerror(errno)];
            close(fd);
            return NO;
        }
        self.listenFD = fd;
        self.port = port;
        self.running = YES;
        self.generation = self.generation + 1;
        NSUInteger generation = self.generation;
        KREMCPAcceptArgs *context = (KREMCPAcceptArgs *)malloc(sizeof(*context));
        if (!context) {
            if (error) *error = @"accept context allocation failed";
            self.running = NO;
            self.listenFD = -1;
            close(fd);
            return NO;
        }
        context->server = self;
        context->listenFD = fd;
        context->generation = generation;
        pthread_attr_t attributes;
        pthread_attr_init(&attributes);
        pthread_attr_setdetachstate(&attributes, PTHREAD_CREATE_DETACHED);
        int created = pthread_create(&_thread, &attributes,
                                     KREMCPAcceptThread, context);
        pthread_attr_destroy(&attributes);
        if (created != 0) {
            free(context);
            if (error) *error = [NSString stringWithFormat:
                @"pthread_create failed: %d", created];
            self.running = NO;
            self.listenFD = -1;
            close(fd);
            return NO;
        }
        KRELogFormat(@"[mcp] server listening on %@ (token redacted, %u chars)",
            self.endpointURL, (unsigned)self.token.length);
        return YES;
    } @finally {
        [self.stateLock unlock];
    }
}

- (void)stop {
    [self.stateLock lock];
    BOOL wasRunning = self.running;
    self.running = NO;
    self.generation = self.generation + 1;
    int fd = self.listenFD;
    self.listenFD = -1;
    [self.stateLock unlock];
    if (fd >= 0) {
        shutdown(fd, SHUT_RDWR);
        close(fd);
    }
    if (wasRunning) KRELogWrite(@"[mcp] server stopped");
}

- (BOOL)isCurrentFD:(int)listenFD generation:(NSUInteger)generation {
    [self.stateLock lock];
    @try {
        return self.running && self.listenFD == listenFD &&
            self.generation == generation;
    } @finally {
        [self.stateLock unlock];
    }
}

- (void)acceptLoopWithFD:(int)listenFD generation:(NSUInteger)generation {
    for (;;) {
        @autoreleasepool {
            if (![self isCurrentFD:listenFD generation:generation]) break;
            struct sockaddr_in clientAddress = {0};
            socklen_t clientLength = sizeof(clientAddress);
            int client = accept(listenFD, (struct sockaddr *)&clientAddress,
                                &clientLength);
            if (client < 0) {
                if (errno == EINTR) continue;
                if (![self isCurrentFD:listenFD generation:generation]) break;
                usleep(50000);
                continue;
            }
            struct timeval receiveTimeout = {.tv_sec = 15, .tv_usec = 0};
            struct timeval sendTimeout = {.tv_sec = 300, .tv_usec = 0};
            int noSigPipe = 1;
            setsockopt(client, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe,
                       sizeof(noSigPipe));
            setsockopt(client, SOL_SOCKET, SO_RCVTIMEO, &receiveTimeout,
                       sizeof(receiveTimeout));
            setsockopt(client, SOL_SOCKET, SO_SNDTIMEO, &sendTimeout,
                       sizeof(sendTimeout));
            [self handleClient:client];
            close(client);
        }
    }
}

- (void)sendResponse:(int)client status:(int)status reason:(NSString *)reason
         contentType:(NSString *)contentType body:(NSData *)body
      extraHeaders:(NSString *)extraHeaders {
    NSMutableString *headers = [NSMutableString stringWithFormat:
        @"HTTP/1.1 %d %@\r\nContent-Length: %lu\r\nConnection: close\r\n",
        status, reason, (unsigned long)body.length];
    if (contentType.length) {
        [headers appendFormat:@"Content-Type: %@\r\n", contentType];
    }
    if (extraHeaders.length) [headers appendString:extraHeaders];
    [headers appendString:@"\r\n"];
    NSData *headerData = [headers dataUsingEncoding:NSUTF8StringEncoding];
    KREMCPWriteAll(client, headerData.bytes, headerData.length);
    if (body.length) KREMCPWriteAll(client, body.bytes, body.length);
}

- (void)handleClient:(int)client {
    NSMutableData *requestData = [NSMutableData data];
    uint8_t buffer[4096];
    NSData *headerTerminator = [@"\r\n\r\n" dataUsingEncoding:NSASCIIStringEncoding];
    NSRange headerRange = NSMakeRange(NSNotFound, 0);
    while (requestData.length <= kKREMCPMaxHeaderBytes) {
        ssize_t received = recv(client, buffer, sizeof(buffer), 0);
        if (received <= 0) return;
        [requestData appendBytes:buffer length:(NSUInteger)received];
        headerRange = [requestData rangeOfData:headerTerminator
                                       options:0
                                         range:NSMakeRange(0, requestData.length)];
        if (headerRange.location != NSNotFound) break;
    }
    if (headerRange.location == NSNotFound) {
        NSData *body = [@"{\"error\":\"bad request\"}" dataUsingEncoding:NSUTF8StringEncoding];
        [self sendResponse:client status:400 reason:@"Bad Request"
               contentType:@"application/json" body:body extraHeaders:nil];
        return;
    }
    NSData *headerData = [requestData subdataWithRange:
        NSMakeRange(0, headerRange.location)];
    NSString *headerText = [[NSString alloc] initWithData:headerData
                                                 encoding:NSUTF8StringEncoding];
    if (!headerText) headerText = [[NSString alloc] initWithData:headerData
                                                        encoding:NSISOLatin1StringEncoding];
    NSArray<NSString *> *lines = [headerText componentsSeparatedByString:@"\r\n"];
    if (lines.count == 0) {
        NSData *body = [@"{\"error\":\"bad request\"}" dataUsingEncoding:NSUTF8StringEncoding];
        [self sendResponse:client status:400 reason:@"Bad Request"
               contentType:@"application/json" body:body extraHeaders:nil];
        return;
    }
    NSArray<NSString *> *requestLine = [lines[0] componentsSeparatedByString:@" "];
    if (requestLine.count < 2) {
        NSData *body = [@"{\"error\":\"bad request\"}" dataUsingEncoding:NSUTF8StringEncoding];
        [self sendResponse:client status:400 reason:@"Bad Request"
               contentType:@"application/json" body:body extraHeaders:nil];
        return;
    }
    NSString *method = requestLine[0];
    NSString *fullPath = requestLine[1];
    NSString *path = fullPath;
    NSRange queryRange = [path rangeOfString:@"?"];
    if (queryRange.location != NSNotFound) {
        path = [path substringToIndex:queryRange.location];
    }
    NSMutableDictionary<NSString *, NSString *> *headers = [NSMutableDictionary dictionary];
    for (NSUInteger i = 1; i < lines.count; ++i) {
        NSRange colon = [lines[i] rangeOfString:@":"];
        if (colon.location == NSNotFound) continue;
        NSString *key = [[lines[i] substringToIndex:colon.location]
            stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]]
            .lowercaseString;
        NSString *value = [[lines[i] substringFromIndex:colon.location + 1]
            stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
        if (key.length) headers[key] = value;
    }
    NSString *expectHeader = headers[@"expect"];
    if (expectHeader &&
        [expectHeader caseInsensitiveCompare:@"100-continue"] == NSOrderedSame) {
        KREMCPWriteAll(client, "HTTP/1.1 100 Continue\r\n\r\n", 25);
    }
    NSUInteger contentLength = (NSUInteger)[headers[@"content-length"] integerValue];
    if (contentLength > kKREMCPMaxBodyBytes) {
        NSData *body = [@"{\"error\":\"payload too large\"}" dataUsingEncoding:NSUTF8StringEncoding];
        [self sendResponse:client status:413 reason:@"Payload Too Large"
               contentType:@"application/json" body:body extraHeaders:nil];
        return;
    }
    NSUInteger bodyStart = headerRange.location + headerRange.length;
    NSMutableData *bodyData = [NSMutableData data];
    if (requestData.length > bodyStart) {
        [bodyData appendData:[requestData subdataWithRange:
            NSMakeRange(bodyStart, requestData.length - bodyStart)]];
    }
    while (bodyData.length < contentLength) {
        ssize_t received = recv(client, buffer,
            MIN(sizeof(buffer), contentLength - bodyData.length), 0);
        if (received <= 0) break;
        [bodyData appendBytes:buffer length:(NSUInteger)received];
    }
    if (bodyData.length > contentLength) {
        [bodyData setLength:contentLength];
    }

    if ([method isEqualToString:@"OPTIONS"]) {
        [self sendResponse:client status:204 reason:@"No Content"
               contentType:nil body:[NSData data]
              extraHeaders:@"Allow: GET, POST, OPTIONS\r\n"];
        return;
    }

    // Authentication: Bearer token or X-API-Key.
    NSString *authorization = headers[@"authorization"];
    NSString *provided = nil;
    if ([authorization.lowercaseString hasPrefix:@"bearer "]) {
        provided = [authorization substringFromIndex:7];
        provided = [provided stringByTrimmingCharactersInSet:
            [NSCharacterSet whitespaceCharacterSet]];
    }
    if (!provided.length) {
        provided = headers[@"x-api-key"];
        provided = [provided stringByTrimmingCharactersInSet:
            [NSCharacterSet whitespaceCharacterSet]];
    }
    if (!KREMCPTokensEqual(self.token, provided)) {
        NSData *body = [@"{\"error\":\"unauthorized\"}" dataUsingEncoding:NSUTF8StringEncoding];
        [self sendResponse:client status:401 reason:@"Unauthorized"
               contentType:@"application/json" body:body
              extraHeaders:@"WWW-Authenticate: Bearer\r\n"];
        return;
    }

    if ([method isEqualToString:@"GET"] && [path isEqualToString:@"/"]) {
        NSString *info = [NSString stringWithFormat:
            @"KRW Engine MCP server\nEndpoint: POST %@\nAuth: Authorization: Bearer <token> or X-API-Key: <token>\n",
            self.endpointURL ?: @"/mcp"];
        NSData *body = [info dataUsingEncoding:NSUTF8StringEncoding];
        [self sendResponse:client status:200 reason:@"OK"
               contentType:@"text/plain; charset=utf-8" body:body extraHeaders:nil];
        return;
    }
    if ([method isEqualToString:@"GET"] && [path isEqualToString:@"/mcp"]) {
        NSData *body = [@"{\"error\":\"use POST /mcp with JSON-RPC 2.0\"}" dataUsingEncoding:NSUTF8StringEncoding];
        [self sendResponse:client status:405 reason:@"Method Not Allowed"
               contentType:@"application/json" body:body
              extraHeaders:@"Allow: POST, OPTIONS\r\n"];
        return;
    }
    if (![method isEqualToString:@"POST"] || ![path isEqualToString:@"/mcp"]) {
        NSData *body = [@"{\"error\":\"not found\"}" dataUsingEncoding:NSUTF8StringEncoding];
        [self sendResponse:client status:404 reason:@"Not Found"
               contentType:@"application/json" body:body extraHeaders:nil];
        return;
    }
    NSString *requestBody = [[NSString alloc] initWithData:bodyData
                                                  encoding:NSUTF8StringEncoding];
    if (!requestBody) {
        NSData *body = [@"{\"error\":\"invalid utf-8\"}" dataUsingEncoding:NSUTF8StringEncoding];
        [self sendResponse:client status:400 reason:@"Bad Request"
               contentType:@"application/json" body:body extraHeaders:nil];
        return;
    }
    NSString *responseBody = nil;
    @try {
        responseBody = KREHandleMCPJSONRPC(requestBody);
    } @catch (NSException *exception) {
        KRELogFormat(@"[mcp] handler exception: %@", exception);
        responseBody = @"{\"jsonrpc\":\"2.0\",\"id\":null,\"error\":{\"code\":-32603,\"message\":\"Internal error\"}}";
    }
    if (!responseBody) {
        [self sendResponse:client status:204 reason:@"No Content"
               contentType:nil body:[NSData data] extraHeaders:nil];
        return;
    }
    NSData *body = [responseBody dataUsingEncoding:NSUTF8StringEncoding];
    [self sendResponse:client status:200 reason:@"OK"
           contentType:@"application/json; charset=utf-8" body:body
          extraHeaders:@"Cache-Control: no-store\r\n"];
}

@end

NSString *KREMCPEndpointURLForPort(uint16_t port) {
    if (port == 0) port = 8765;
    return [NSString stringWithFormat:@"http://%@:%u/mcp",
        [KREMCPServer localIPv4Address], (unsigned)port];
}
