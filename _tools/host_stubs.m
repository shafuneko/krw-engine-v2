// Host-test stubs for engine_log.h so the engine core can be linked without
// the app's file/NSLog logger.
#import <Foundation/Foundation.h>
#import "engine_log.h"

NSNotificationName const KRELogDidChangeNotification =
    @"KRELogDidChangeNotification";

void KRELogWrite(NSString *line) { (void)line; }

void KRELogFormat(NSString *format, ...) { (void)format; }

void KRELogSetFileSaveEnabled(BOOL enabled) { (void)enabled; }

BOOL KRELogFileSaveEnabled(void) { return NO; }

NSArray<NSString *> *KRELogRecentLines(void) { return @[]; }

NSString *KRELogFilePath(void) { return @"/dev/null"; }

void KRELogClear(void) {}

NSString *KREDeviceSummary(void) { return @"host-test"; }

void KRELogFootprint(NSString *tag) { (void)tag; }
