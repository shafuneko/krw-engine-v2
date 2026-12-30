#import <Foundation/Foundation.h>
#import <sys/types.h>

NS_ASSUME_NONNULL_BEGIN

/// H5GG engine version exposed to scripts via h5gg.require() / version banner.
FOUNDATION_EXPORT double KREH5GGVersion(void);

/// Executes one h5gg.* prompt command. `payload` is the JSON string
/// {"cmd":"h5gg.searchNumber","args":[...]}; the return value is a JSON
/// fragment (or "null"). Used by the loopback /h5gg route.
FOUNDATION_EXPORT NSString *KREH5GGHandlePrompt(NSString * _Nullable payload);

/// Thread-safe command dispatcher shared by the JSC bridge and loopback route.
/// `cmd` is e.g. "h5gg.searchNumber", "krw.status". Returns a JSON-compatible
/// Foundation object (or NSNull.null).
FOUNDATION_EXPORT id KREH5GGDispatchCommand(NSString *cmd, NSArray * _Nullable args);

/// Last error recorded by a dispatched command (empty when none).
FOUNDATION_EXPORT NSString *KREH5GGLatestError(void);

/// H5GG-compatible engine entry points shared with the MCP server. Unless a
/// pid argument is present they operate on the attached process.
FOUNDATION_EXPORT NSDictionary<NSString *, id> * _Nullable
KREH5GGSearchNumber(NSString *value, NSString *type, NSString *memoryFrom,
                    NSString *memoryTo, uint64_t maxBytes,
                    NSString * _Nullable * _Nullable error);

/// Explicit secondary ("next") scan over the current candidates.
FOUNDATION_EXPORT NSDictionary<NSString *, id> * _Nullable
KREH5GGNext(NSString *value, NSString *type,
            NSString * _Nullable * _Nullable error);

FOUNDATION_EXPORT NSDictionary<NSString *, id> * _Nullable
KREH5GGSearchNearby(NSString *value, NSString *type, NSString *rangeHex,
                    NSString * _Nullable * _Nullable error);
FOUNDATION_EXPORT NSInteger KREH5GGResultsCount(void);
FOUNDATION_EXPORT NSArray<NSDictionary<NSString *, id> *> *
KREH5GGGetResults(NSInteger maxCount, NSInteger skipCount);
FOUNDATION_EXPORT void KREH5GGClearResults(void);
FOUNDATION_EXPORT NSString *KREH5GGGetValue(pid_t pid, NSString *address,
                                            NSString *type,
                                            NSString * _Nullable * _Nullable error);
FOUNDATION_EXPORT BOOL KREH5GGSetValue(pid_t pid, NSString *address,
                                       NSString *value, NSString *type,
                                       NSString * _Nullable * _Nullable error);
FOUNDATION_EXPORT NSInteger KREH5GGEditAll(NSString *value, NSString *type,
                                           NSString * _Nullable * _Nullable error);
FOUNDATION_EXPORT NSArray<NSDictionary<NSString *, id> *> * _Nullable
KREH5GGRangesList(pid_t pid, NSString * _Nullable filter,
                  NSString * _Nullable * _Nullable error);
FOUNDATION_EXPORT void KREH5GGSetScanBudget(uint64_t maxBytes);
FOUNDATION_EXPORT uint64_t KREH5GGScanBudget(void);
FOUNDATION_EXPORT NSArray<NSDictionary<NSString *, id> *> *
KREH5GGLocalScripts(void);

NS_ASSUME_NONNULL_END
