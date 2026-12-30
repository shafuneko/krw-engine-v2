#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// Posted on the main queue after a log line is written or the log is cleared.
FOUNDATION_EXPORT NSNotificationName const KRELogDidChangeNotification;

/// Appends one or more newline-separated lines to the in-memory tail (latest
/// 800 lines), NSLog, and (when enabled) Documents/krw-engine.log.
/// Safe to call from any thread.
FOUNDATION_EXPORT void KRELogWrite(NSString *line);
FOUNDATION_EXPORT void KRELogFormat(NSString *format, ...)
    NS_FORMAT_FUNCTION(1, 2);

/// File logging switch (default ON), persisted in NSUserDefaults.
FOUNDATION_EXPORT void KRELogSetFileSaveEnabled(BOOL enabled);
FOUNDATION_EXPORT BOOL KRELogFileSaveEnabled(void);

/// Snapshot of the most recent in-memory log lines (oldest first).
FOUNDATION_EXPORT NSArray<NSString *> *KRELogRecentLines(void);

/// Full path of Documents/krw-engine.log.
FOUNDATION_EXPORT NSString *KRELogFilePath(void);

/// Truncates Documents/krw-engine.log and clears the in-memory tail.
FOUNDATION_EXPORT void KRELogClear(void);

/// One-line description of the running device and app build.
FOUNDATION_EXPORT NSString *KREDeviceSummary(void);

/// Logs the current process phys_footprint (and resident size) in MB under
/// [mem] for OOM/jetsam diagnostics. Safe from any thread.
FOUNDATION_EXPORT void KRELogFootprint(NSString *tag);

NS_ASSUME_NONNULL_END
