#import "FloatingHUD.h"

#import "FloatingSystem.h"
#import "engine_log.h"
#include "hud_stage.h"

#include <stdio.h>

static KREHudStage gKREFloatingHUDStage;
static NSMutableDictionary<NSString *, NSNumber *> *gKREFloatingHUDLogCounts;

static NSLock *KREFloatingHUDLock(void) {
    static NSLock *lock;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        lock = [NSLock new];
        lock.name = @"KRWEngine.hud";
        gKREFloatingHUDLogCounts = [NSMutableDictionary dictionary];
    });
    return lock;
}

static void KREFloatingHUDLogLocked(NSString *category, NSUInteger every,
                                    NSString *message) {
    NSUInteger count = [gKREFloatingHUDLogCounts[category] unsignedIntegerValue] + 1;
    gKREFloatingHUDLogCounts[category] = @(count);
    if (count == 1 || (every > 0 && (count % every) == 0)) {
        KRELogFormat(@"[hud] %@ (call #%lu)", message ?: @"",
            (unsigned long)count);
    }
}

static NSString *KREFloatingHUDColor(NSString *color) {
    if (![color isKindOfClass:NSString.class] || color.length == 0) {
        return @"#FFFFFF";
    }
    return color;
}

void FloatingHUDClear(void) {
    NSLock *lock = KREFloatingHUDLock();
    [lock lock];
    krehud_stage_reset(&gKREFloatingHUDStage);
    KREFloatingHUDLogLocked(@"clear", 0, @"clear (staged HUD reset)");
    [lock unlock];
}

BOOL FloatingHUDRect(double x, double y, double width, double height,
                     NSString * _Nullable color, double thickness,
                     BOOL hasThickness) {
    NSString *resolved = KREFloatingHUDColor(color);
    NSLock *lock = KREFloatingHUDLock();
    [lock lock];
    int ok = krehud_stage_box(&gKREFloatingHUDStage, x, y, width, height,
        resolved.UTF8String, thickness, hasThickness ? 1 : 0);
    KREFloatingHUDLogLocked(ok ? @"rect" : @"rect.rejected", 512,
        [NSString stringWithFormat:
            @"rect x=%.1f y=%.1f w=%.1f h=%.1f color=%@ %@ (boxes=%u accepted=%u dropped=%u; renderer stub)",
            x, y, width, height, resolved, ok ? @"staged" : @"rejected",
            gKREFloatingHUDStage.box_count, gKREFloatingHUDStage.accepted,
            gKREFloatingHUDStage.dropped]);
    [lock unlock];
    return ok ? YES : NO;
}

BOOL FloatingHUDText(double x, double y, NSString *text,
                     NSString * _Nullable color, double size, BOOL hasSize) {
    NSString *value = [text isKindOfClass:NSString.class] ? text : @"";
    NSString *resolved = KREFloatingHUDColor(color);
    NSLock *lock = KREFloatingHUDLock();
    [lock lock];
    int ok = krehud_stage_text(&gKREFloatingHUDStage, x, y, value.UTF8String,
        resolved.UTF8String, size, hasSize ? 1 : 0);
    NSString *preview = value.length > 48 ?
        [[value substringToIndex:48] stringByAppendingString:@"…"] : value;
    KREFloatingHUDLogLocked(ok ? @"text" : @"text.rejected", 512,
        [NSString stringWithFormat:
            @"text x=%.1f y=%.1f size=%.1f color=%@ %@ text=%@ (texts=%u accepted=%u dropped=%u; renderer stub)",
            x, y, size, resolved, ok ? @"staged" : @"rejected", preview,
            gKREFloatingHUDStage.text_count, gKREFloatingHUDStage.accepted,
            gKREFloatingHUDStage.dropped]);
    [lock unlock];
    return ok ? YES : NO;
}

BOOL FloatingHUDLine(double x1, double y1, double x2, double y2,
                     NSString * _Nullable color, double thickness,
                     BOOL hasThickness) {
    NSString *resolved = KREFloatingHUDColor(color);
    NSLock *lock = KREFloatingHUDLock();
    [lock lock];
    int ok = krehud_stage_line(&gKREFloatingHUDStage, x1, y1, x2, y2,
        resolved.UTF8String, thickness, hasThickness ? 1 : 0);
    KREFloatingHUDLogLocked(ok ? @"line" : @"line.rejected", 512,
        [NSString stringWithFormat:
            @"line (%.1f,%.1f)-(%.1f,%.1f) color=%@ %@ (lines=%u accepted=%u dropped=%u; renderer stub)",
            x1, y1, x2, y2, resolved, ok ? @"staged" : @"rejected",
            gKREFloatingHUDStage.line_count, gKREFloatingHUDStage.accepted,
            gKREFloatingHUDStage.dropped]);
    [lock unlock];
    return ok ? YES : NO;
}

BOOL FloatingHUDCommit(void) {
    char payload[256] = {0};
    NSLock *lock = KREFloatingHUDLock();
    [lock lock];
    unsigned boxes = gKREFloatingHUDStage.box_count;
    unsigned texts = gKREFloatingHUDStage.text_count;
    unsigned lines = gKREFloatingHUDStage.line_count;
    unsigned accepted = gKREFloatingHUDStage.accepted;
    unsigned dropped = gKREFloatingHUDStage.dropped;
    snprintf(payload, sizeof(payload),
        "{\"boxes\":%u,\"texts\":%u,\"lines\":%u,\"accepted\":%u,\"dropped\":%u}",
        boxes, texts, lines, accepted, dropped);
    KREFloatingHUDLogLocked(@"commit", 256,
        [NSString stringWithFormat:
            @"commit boxes=%u texts=%u lines=%u accepted=%u dropped=%u (renderer stub)",
            boxes, texts, lines, accepted, dropped]);
    [lock unlock];
    NSString *summary = [NSString stringWithUTF8String:payload];
    NSString *error = nil;
    BOOL rendered = HUDSetData(summary, &error);
    return rendered;
}

NSDictionary<NSString *, id> *FloatingHUDStatus(void) {
    NSLock *lock = KREFloatingHUDLock();
    [lock lock];
    NSDictionary<NSString *, id> *status = @{
        @"staged": @YES,
        @"boxes": @(gKREFloatingHUDStage.box_count),
        @"texts": @(gKREFloatingHUDStage.text_count),
        @"lines": @(gKREFloatingHUDStage.line_count),
        @"accepted": @(gKREFloatingHUDStage.accepted),
        @"dropped": @(gKREFloatingHUDStage.dropped),
        @"renderer": @"stub",
    };
    [lock unlock];
    return status;
}
