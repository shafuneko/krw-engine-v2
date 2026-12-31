#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// Pure engine helpers shared by the app bridge, MCP dispatch and scanner.
/// Formats bytes as a classic hex dump.
FOUNDATION_EXPORT NSString *KREHexDump(NSData *data, uint64_t baseAddress);

/// Parses "0x1234", "1234", or "ff" into an unsigned 64-bit value.
FOUNDATION_EXPORT BOOL KREParseHexUInt64(NSString *text,
                                         uint64_t * _Nonnull value);

/// Parses "de ad be ef", "0xde 0xad 0xbe 0xef", or "deadbeef" into bytes.
FOUNDATION_EXPORT NSData * _Nullable KREParseHexBytes(NSString *text);

NS_ASSUME_NONNULL_END
