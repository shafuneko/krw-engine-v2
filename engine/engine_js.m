#import "engine_js.h"

#import "engine_bridge.h"
#import "engine_log.h"
#import "engine_mem.h"
#import "h5gg_engine.h"

#import <JavaScriptCore/JavaScriptCore.h>

static const NSUInteger kKREJSMaxOutputCharacters = 2 * 1024 * 1024;
static const NSUInteger kKREJSMaxErrorCharacters = 64 * 1024;

static NSRecursiveLock *KREJSLock(void) {
    static NSRecursiveLock *lock;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        lock = [NSRecursiveLock new];
        lock.name = @"KRWEngine.js";
    });
    return lock;
}

static JSContext *gKREJSContext = nil;

static NSString *const kKREJSPrelude =
    @"(function(global) {\n"
     "  'use strict';\n"
     "  global.window = global;\n"
     "  global.innerWidth = global.innerWidth || 393;\n"
     "  global.innerHeight = global.innerHeight || 852;\n"
     "  function call(cmd, args) { return global.__krwNative(String(cmd), args || []); }\n"
     "  function h5(name, args) { return call('h5gg.' + name, args); }\n"
     "  function str(v) { return v === undefined || v === null ? '' : String(v); }\n"
     "  function num(v) { if (v === undefined || v === null || v === '') return 0; var n = Number(v); return isFinite(n) ? n : 0; }\n"
     "  var h5gg = {\n"
     "    require: function(minver) { return !!h5('require', [num(minver)]); },\n"
     "    setFloatTolerance: function(v) { h5('setFloatTolerance', [str(v)]); },\n"
     "    searchNumber: function(value, type, from, to) { h5('searchNumber', [str(value), str(type), str(from), str(to)]); },\n"
     "    searchExact: function(value, type, from, to) { h5('searchNumber', [str(value), str(type), str(from), str(to)]); },\n"
     "    next: function(value, type) { return h5('next', [str(value), str(type)]); },\n"
     "    searchNearby: function(value, type, range) { h5('searchNearby', [str(value), str(type), str(range)]); },\n"
     "    getValue: function(address, type) {\n"
     "      var r = h5('getValue', [str(address), str(type)]);\n"
     "      return r === null || r === undefined ? '' : String(r);\n"
     "    },\n"
     "    setValue: function(address, value, type) { return !!h5('setValue', [str(address), str(value), str(type)]); },\n"
     "    editAll: function(value, type) { var n = Number(h5('editAll', [str(value), str(type)])); return isFinite(n) ? n : 0; },\n"
     "    getResultsCount: function() { var n = Number(h5('getResultsCount', [])); return isFinite(n) ? n : 0; },\n"
     "    getResults: function(maxCount, skipCount) { return h5('getResults', [num(maxCount), num(skipCount)]) || []; },\n"
     "    clearResults: function() { h5('clearResults', []); },\n"
     "    getRangesList: function(filter) { var r = h5('getRangesList', [str(filter)]); return r || []; },\n"
     "    getProcList: function(filter) { return h5('getProcList', [str(filter)]); },\n"
     "    setTargetProc: function(pid) { return !!h5('setTargetProc', [str(pid)]); },\n"
     "    getLocalScripts: function() { var r = h5('getLocalScripts', []); return r || []; },\n"
     "    pickScriptFile: function(cb) { if (typeof cb === 'function') cb(''); },\n"
     "    loadPlugin: function() { return null; },\n"
     "    makeTweak: function() { return 'KRW Engine is a non-jailbreak external engine; use MCP load_js/save_script.'; },\n"
     "    overlayLog: function(msg) { return h5('overlayLog', [str(msg)]); },\n"
     "    setWindowVisible: function(v) { call('h5gg.overlayLog', ['setWindowVisible ignored (Floating System backend not installed)']); },\n"
     "    setWindowRect: function() {},\n"
     "    setWindowDrag: function() {},\n"
     "    setWindowTouch: function() {},\n"
     "    getWindowVisible: function() { return false; },\n"
     "    setButtonImage: function() { return false; },\n"
     "    setButtonAction: function(fn) { global.__krwButtonAction = fn; },\n"
     "    setLayoutAction: function(cb) {\n"
     "      if (typeof cb === 'function') {\n"
     "        try { cb(global.innerWidth, global.innerHeight); } catch (e) {}\n"
     "      }\n"
     "    }\n"
     "  };\n"
     "  global.h5gg = h5gg;\n"
     "  global.h5gg_internel_version = 7.9;\n"
     "  var hud = {\n"
     "    enable: function() { return !!call('hud.enable', []); },\n"
     "    ready: function() { return !!call('hud.ready', []); },\n"
     "    clear: function() { call('hud.clear', []); },\n"
     "    rect: function(x, y, w, h, color, thickness) { return !!call('hud.rect', [num(x), num(y), num(w), num(h), str(color), num(thickness)]); },\n"
     "    box: function(x, y, w, h, color, thickness) { return !!call('hud.box', [num(x), num(y), num(w), num(h), str(color), num(thickness)]); },\n"
     "    text: function(x, y, text, color, size) { return !!call('hud.text', [num(x), num(y), str(text), str(color), num(size)]); },\n"
     "    line: function(x1, y1, x2, y2, color, thickness) { return !!call('hud.line', [num(x1), num(y1), num(x2), num(y2), str(color), num(thickness)]); },\n"
     "    commit: function() { return !!call('hud.commit', []); },\n"
     "    startLoop: function(fn, ms) { call('hud.startLoop', [num(ms)]); return null; },\n"
     "    stopLoop: function() { call('hud.stopLoop', []); return false; },\n"
     "    getSize: function() { return {width: global.innerWidth, height: global.innerHeight}; }\n"
     "  };\n"
     "  global.hud = hud;\n"
     "  h5gg.hud = hud;\n"
     "  global.krw = {\n"
     "    status: function() { return call('krw.status', []) || {}; },\n"
     "    call: function(cmd, args) { return call(str(cmd), args || []); },\n"
     "    lastError: function() { return String(global.__krwLastError()); },\n"
     "    setScanBudget: function(bytes) { var n = Number(call('krw.setScanBudget', [num(bytes)])); return isFinite(n) ? n : 0; },\n"
     "    scanBudget: function() { var n = Number(call('krw.scanBudget', [])); return isFinite(n) ? n : 0; },\n"
     "    log: function(msg) { global.__krwLog(str(msg)); }\n"
     "  };\n"
     "  global.log = function() {\n"
     "    var parts = [];\n"
     "    for (var i = 0; i < arguments.length; i++) {\n"
     "      var a = arguments[i];\n"
     "      if (typeof a === 'string') { parts.push(a); }\n"
     "      else {\n"
     "        try { parts.push(typeof a === 'undefined' ? 'undefined' : JSON.stringify(a)); }\n"
     "        catch (e) { parts.push(String(a)); }\n"
     "      }\n"
     "    }\n"
     "    global.__krwLog(parts.join(' '));\n"
     "  };\n"
     "  global.console = global.console || {};\n"
     "  global.console.log = global.log;\n"
     "  global.console.info = global.log;\n"
     "  global.console.warn = global.log;\n"
     "  global.console.error = global.log;\n"
     "  global.alert = function(msg) { global.__krwLog('alert: ' + str(msg)); };\n"
     "  global.confirm = function(msg) { global.__krwLog('confirm: ' + str(msg)); return false; };\n"
     "  global.prompt = function(msg, def) { global.__krwLog('prompt: ' + str(msg)); return def === undefined ? '' : def; };\n"
     "  global.setWindowVisible = function(v) { h5gg.setWindowVisible(v); };\n"
     "  global.setWindowRect = function() {};\n"
     "  global.setWindowDrag = function() {};\n"
     "  global.setWindowTouch = function() {};\n"
     "  global.setLayoutAction = function(cb) { h5gg.setLayoutAction(cb); };\n"
     "  global.setButtonImage = function() { return false; };\n"
     "  global.setButtonAction = function(fn) { h5gg.setButtonAction(fn); };\n"
     "  global.__krwSerialize = function(v) {\n"
     "    if (typeof v === 'undefined') return 'undefined';\n"
     "    if (v === null) return 'null';\n"
     "    var t = typeof v;\n"
     "    if (t === 'string') return v;\n"
     "    if (t === 'number' || t === 'boolean' || t === 'bigint') return String(v);\n"
     "    if (t === 'function') return String(v);\n"
     "    try {\n"
     "      var s = JSON.stringify(v, function(k, val) {\n"
     "        return typeof val === 'bigint' ? val.toString() : val;\n"
     "      });\n"
     "      return typeof s === 'string' ? s : String(v);\n"
     "    } catch (e) {\n"
     "      try { return String(v); } catch (e2) { return '[unserializable]'; }\n"
     "    }\n"
     "  };\n"
     "})(this);\n";

static NSString *KREJSExceptionDescription(JSContext *context,
                                           JSValue *exception) {
    (void)context;
    if (!exception || exception.isUndefined || exception.isNull) return nil;
    NSString *message = [exception toString];
    if (!message.length) message = @"JavaScript exception";
    NSMutableString *text = [NSMutableString stringWithFormat:
        @"JavaScript error: %@", message];
    JSValue *line = [exception valueForProperty:@"line"];
    JSValue *column = [exception valueForProperty:@"column"];
    if (!line.isUndefined && !line.isNull) {
        NSString *lineText = [line toString];
        NSString *columnText = (!column.isUndefined && !column.isNull) ?
            [column toString] : nil;
        if (lineText.length) {
            if (columnText.length) {
                [text appendFormat:@" (line %@, column %@)", lineText, columnText];
            } else {
                [text appendFormat:@" (line %@)", lineText];
            }
        }
    }
    JSValue *stack = [exception valueForProperty:@"stack"];
    if (!stack.isUndefined && !stack.isNull) {
        NSString *stackText = [stack toString];
        if (stackText.length && ![stackText isEqualToString:message]) {
            [text appendFormat:@"\n%@", stackText];
        }
    }
    if (text.length > kKREJSMaxErrorCharacters) {
        [text deleteCharactersInRange:NSMakeRange(kKREJSMaxErrorCharacters,
            text.length - kKREJSMaxErrorCharacters)];
        [text appendString:@"\n… (error truncated)"];
    }
    return text;
}

static JSContext *KREJSCreateContextLocked(NSString **error) {
    JSContext *context = [[JSContext alloc] init];
    if (!context) {
        if (error) *error = @"could not create JavaScriptCore context";
        return nil;
    }
    context.name = @"KRW Engine";
    context.exceptionHandler = ^(JSContext *ctx, JSValue *exception) {
        (void)ctx;
        (void)exception;
    };
    context[@"__krwNative"] = ^id(NSString *cmd, NSArray *args) {
        if (![cmd isKindOfClass:NSString.class]) return NSNull.null;
        id result = KREH5GGDispatchCommand(cmd,
            [args isKindOfClass:NSArray.class] ? args : @[]);
        return result ?: NSNull.null;
    };
    context[@"__krwLog"] = ^(NSString *message) {
        KRELogFormat(@"[js] %@", message ?: @"");
    };
    context[@"__krwLastError"] = ^NSString *{
        return KREH5GGLatestError() ?: @"";
    };

    __block JSValue *preludeException = nil;
    context.exceptionHandler = ^(JSContext *ctx, JSValue *exception) {
        (void)ctx;
        preludeException = exception;
    };
    [context evaluateScript:kKREJSPrelude
              withSourceURL:[NSURL URLWithString:@"https://krw-engine.local/krw-prelude.js"]];
    if (preludeException) {
        NSString *reason = KREJSExceptionDescription(context, preludeException)
            ?: @"JavaScript prelude failed";
        if (error) *error = reason;
        KRELogFormat(@"[js] prelude failed: %@", reason);
        return nil;
    }
    return context;
}

static BOOL KREJSEnsureContextLocked(NSString **error) {
    if (gKREJSContext) return YES;
    NSString *reason = nil;
    JSContext *context = KREJSCreateContextLocked(&reason);
    if (!context) {
        if (error) *error = reason ?: @"could not create JavaScript context";
        return NO;
    }
    gKREJSContext = context;
    return YES;
}

void KREResetJSContext(void) {
    NSRecursiveLock *lock = KREJSLock();
    [lock lock];
    @try {
        gKREJSContext = nil;
    } @finally {
        [lock unlock];
    }
}

BOOL KREEvalJS(NSString *source, NSString **output, NSString **error) {
    if (output) *output = nil;
    if (error) *error = nil;
    if (![source isKindOfClass:NSString.class]) {
        if (error) *error = @"missing JavaScript source";
        return NO;
    }
    NSRecursiveLock *lock = KREJSLock();
    [lock lock];
    @try {
        NSString *contextError = nil;
        if (!KREJSEnsureContextLocked(&contextError)) {
            if (error) *error = contextError ?: @"JavaScript context unavailable";
            return NO;
        }
        JSContext *context = gKREJSContext;
        context[@"pid"] = @((int)KREAttachedPID());
        context[@"name"] = KREAttachedName() ?: @"";
        context[@"readOnly"] = @(!KREWriteAccessEnabled());
        context[@"writeEnabled"] = @(KREWriteAccessEnabled());

        __block JSValue *caught = nil;
        context.exceptionHandler = ^(JSContext *ctx, JSValue *exception) {
            (void)ctx;
            caught = exception;
        };
        JSValue *value = [context evaluateScript:source
                                   withSourceURL:[NSURL URLWithString:@"https://krw-engine.local/krw-eval.js"]];
        if (caught) {
            NSString *description = KREJSExceptionDescription(context, caught)
                ?: @"JavaScript exception";
            if (error) *error = description;
            KRELogFormat(@"[js] eval error: %@",
                description.length > 512 ?
                    [[description substringToIndex:512] stringByAppendingString:@"…"] :
                    description);
            return NO;
        }

        JSValue *serialized = [context[@"__krwSerialize"]
            callWithArguments:@[value ?: [JSValue valueWithUndefinedInContext:context]]];
        NSString *text = nil;
        if (serialized && !serialized.isUndefined && !serialized.isNull) {
            text = [serialized toString];
        }
        if (!text) text = @"undefined";
        if (text.length > kKREJSMaxOutputCharacters) {
            NSUInteger omitted = text.length - kKREJSMaxOutputCharacters;
            NSMutableString *trimmed = [[text substringToIndex:
                kKREJSMaxOutputCharacters] mutableCopy];
            [trimmed appendFormat:
                @"\n… [truncated %lu characters; limit is %lu]",
                (unsigned long)omitted,
                (unsigned long)kKREJSMaxOutputCharacters];
            text = [trimmed copy];
        }
        if (output) *output = text;
        KRELogFormat(@"[js] eval %lu chars source -> %lu chars result",
            (unsigned long)source.length, (unsigned long)text.length);
        return YES;
    } @finally {
        [lock unlock];
    }
}
