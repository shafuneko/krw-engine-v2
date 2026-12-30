#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// Lightweight LAN MCP (JSON-RPC 2.0 over Streamable HTTP) server for KRW Engine.
/// Uses POSIX sockets only and requires a per-launch bearer token.
@interface KREMCPServer : NSObject

+ (instancetype)sharedServer;

@property (nonatomic, readonly, getter=isRunning) BOOL running;
@property (nonatomic, readonly) uint16_t port;
@property (nonatomic, copy, readonly) NSString *token;
@property (nonatomic, copy, readonly) NSString *endpointURL;

- (BOOL)startOnPort:(uint16_t)port error:(NSString * _Nullable * _Nullable)error;
- (void)stop;
/// http://127.0.0.1:<port> used by the (Phase 2) loopback overlay WebView.
- (NSString *)loopbackBaseURL;
+ (NSString *)localIPv4Address;

@end

/// http://<LAN-IP>:<port>/mcp preview URL (also when the server is stopped).
FOUNDATION_EXPORT NSString *KREMCPEndpointURLForPort(uint16_t port);

/// Handles one JSON-RPC request body. Returns the JSON response body, or nil
/// for notifications (which get HTTP 204).
FOUNDATION_EXPORT NSString * _Nullable KREHandleMCPJSONRPC(NSString *body);

NS_ASSUME_NONNULL_END
