#import "engine_log.h"

#import <mach/mach.h>
#import <mach/task_info.h>
#import <string.h>
#import <sys/sysctl.h>
#import <unistd.h>

NSNotificationName const KRELogDidChangeNotification =
    @"KRELogDidChangeNotification";

static const NSUInteger kKRELogMaxLines = 800;

static NSLock *KRELogLock(void) {
    static NSLock *lock;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        lock = [NSLock new];
    });
    return lock;
}

static NSMutableArray<NSString *> *KRELogLines(void) {
    static NSMutableArray<NSString *> *lines;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        lines = [NSMutableArray array];
    });
    return lines;
}

static NSFileHandle *KRELogHandle(void) {
    static NSFileHandle *handle;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSString *path = KRELogFilePath();
        NSFileManager *manager = [NSFileManager defaultManager];
        if (![manager fileExistsAtPath:path]) {
            [manager createFileAtPath:path contents:nil attributes:nil];
        }
        handle = [NSFileHandle fileHandleForWritingAtPath:path];
        @try {
            [handle seekToEndOfFile];
        } @catch (__unused NSException *exception) {
            handle = nil;
        }
    });
    return handle;
}

static NSString *KRESysctlString(const char *name) {
    size_t size = 0;
    if (sysctlbyname(name, NULL, &size, NULL, 0) != 0 || size < 2) {
        return @"?";
    }
    NSMutableData *data = [NSMutableData dataWithLength:size];
    if (sysctlbyname(name, data.mutableBytes, &size, NULL, 0) != 0) {
        return @"?";
    }
    NSString *value = [NSString stringWithUTF8String:data.bytes];
    return value.length ? value : @"?";
}

NSString *KRELogFilePath(void) {
    static NSString *path;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSString *documents = [NSHomeDirectory()
            stringByAppendingPathComponent:@"Documents"];
        [[NSFileManager defaultManager]
            createDirectoryAtPath:documents
      withIntermediateDirectories:YES
                       attributes:nil
                            error:nil];
        path = [documents stringByAppendingPathComponent:@"krw-engine.log"];
    });
    return path;
}

NSString *KREDeviceSummary(void) {
    NSString *version =
        [NSBundle.mainBundle objectForInfoDictionaryKey:
            @"CFBundleShortVersionString"];
    if (![version isKindOfClass:NSString.class]) version = @"2.0.0";
    return [NSString stringWithFormat:@"%@ (%@) / iOS %@ (%@) / KRW Engine %@",
        KRESysctlString("hw.machine"), KRESysctlString("hw.model"),
        KRESysctlString("kern.osproductversion"),
        KRESysctlString("kern.osversion"), version];
}

void KRELogFootprint(NSString *tag) {
    @try {
        task_vm_info_data_t info;
        memset(&info, 0, sizeof(info));
        mach_msg_type_number_t count = TASK_VM_INFO_COUNT;
        kern_return_t kr = task_info(mach_task_self(), TASK_VM_INFO,
                                     (task_info_t)&info, &count);
        if (kr == KERN_SUCCESS) {
            double footprintMB = (double)info.phys_footprint / (1024.0 * 1024.0);
            double residentMB = (double)info.resident_size / (1024.0 * 1024.0);
            KRELogFormat(@"[mem] %@ phys_footprint=%.1fMB resident=%.1fMB",
                tag ?: @"?", footprintMB, residentMB);
        } else {
            KRELogFormat(@"[mem] %@ footprint unavailable kr=0x%x",
                tag ?: @"?", kr);
        }
    } @catch (__unused NSException *exception) {
        KRELogFormat(@"[mem] %@ footprint unavailable (exception)", tag ?: @"?");
    }
}

static NSDateFormatter *KRELogFormatter(void) {
    static NSDateFormatter *formatter;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        formatter = [NSDateFormatter new];
        formatter.locale = [[NSLocale alloc] initWithLocaleIdentifier:@"en_US_POSIX"];
        formatter.dateFormat = @"HH:mm:ss.SSS";
    });
    return formatter;
}

BOOL KRELogFileSaveEnabled(void) {
    id value = [NSUserDefaults.standardUserDefaults
        objectForKey:@"KRWLogSaveEnabled"];
    if (![value isKindOfClass:NSNumber.class]) return YES;
    return [value boolValue];
}

void KRELogSetFileSaveEnabled(BOOL enabled) {
    [NSUserDefaults.standardUserDefaults setBool:enabled
                                          forKey:@"KRWLogSaveEnabled"];
}

void KRELogWrite(NSString *line) {
    if (line == nil) line = @"";
    NSArray<NSString *> *parts = [line componentsSeparatedByString:@"\n"];
    if (parts.count == 0) return;

    NSLock *lock = KRELogLock();
    [lock lock];
    NSMutableArray<NSString *> *entries = [NSMutableArray array];
    NSString *stamp = [KRELogFormatter() stringFromDate:[NSDate date]];
    for (NSString *part in parts) {
        if (part.length == 0 && parts.count > 1) continue;
        [entries addObject:[NSString stringWithFormat:@"[%@] %@", stamp, part]];
    }
    if (entries.count == 0) {
        [lock unlock];
        return;
    }
    NSMutableArray<NSString *> *lines = KRELogLines();
    [lines addObjectsFromArray:entries];
    if (lines.count > kKRELogMaxLines) {
        [lines removeObjectsInRange:NSMakeRange(0, lines.count - kKRELogMaxLines)];
    }
    NSFileHandle *handle = KRELogFileSaveEnabled() ? KRELogHandle() : nil;
    NSData *data = [[[entries componentsJoinedByString:@"\n"]
        stringByAppendingString:@"\n"] dataUsingEncoding:NSUTF8StringEncoding];
    if (handle && data) {
        @try {
            [handle seekToEndOfFile];
            [handle writeData:data];
        } @catch (__unused NSException *exception) {
        }
    }
    [lock unlock];

    for (NSString *entry in entries) {
        NSLog(@"[KRW Engine] %@", entry);
    }
    dispatch_async(dispatch_get_main_queue(), ^{
        [[NSNotificationCenter defaultCenter]
            postNotificationName:KRELogDidChangeNotification
                          object:nil];
    });
}

void KRELogFormat(NSString *format, ...) {
    va_list arguments;
    va_start(arguments, format);
    NSString *line = [[NSString alloc] initWithFormat:format arguments:arguments];
    va_end(arguments);
    KRELogWrite(line);
}

NSArray<NSString *> *KRELogRecentLines(void) {
    NSLock *lock = KRELogLock();
    [lock lock];
    NSArray<NSString *> *copy = [KRELogLines() copy];
    [lock unlock];
    return copy ?: @[];
}

void KRELogClear(void) {
    NSLock *lock = KRELogLock();
    [lock lock];
    [KRELogLines() removeAllObjects];
    NSFileHandle *handle = KRELogHandle();
    if (handle) {
        @try {
            [handle truncateFileAtOffset:0];
            [handle seekToFileOffset:0];
        } @catch (__unused NSException *exception) {
        }
    }
    [lock unlock];
    dispatch_async(dispatch_get_main_queue(), ^{
        [[NSNotificationCenter defaultCenter]
            postNotificationName:KRELogDidChangeNotification
                          object:nil];
    });
}
