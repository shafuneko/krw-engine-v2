#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// Portable engine MCP tool layer used by the v3-clean LAN server and by the
/// jinsb fork's MCP server. HTTP/JSON-RPC/auth stay in the host server; this
/// module only maps a tool name + JSON arguments to a JSON result envelope.
///
/// `KREEngineMCPDispatch` result JSON shape:
///   {
///     "ok": true|false,
///     "tool": "<name>",
///     "isError": true|false,
///     "content": [{"type": "text", "text": "<text>"}],
///     "structured": { ... }        // present for JSON-returning tools
///   }
/// The MCP `tools/call` result is `{content, isError}` from the envelope; a
/// server may forward those two fields as-is (or the entire envelope).
FOUNDATION_EXPORT NSString *KREEngineMCPDispatch(
    NSString *toolName, NSString * _Nullable argumentsJSON);

/// Returns YES for the portable core tools handled by this module.
FOUNDATION_EXPORT BOOL KREEngineMCPIsCoreTool(NSString *toolName);

/// Tool definitions (`name`/`description`/`inputSchema`) for the core tools.
/// Mirrors `engine/engine_mcp_manifest.json`.
FOUNDATION_EXPORT NSArray<NSDictionary<NSString *, id> *> *
KREEngineMCPToolDefinitions(void);

/// Full manifest JSON (manifestVersion/name/version/handler/resultEnvelope/
/// tools) generated from the same definitions; used by the manifest test and
/// available to hosts that prefer a runtime-generated manifest.
FOUNDATION_EXPORT NSString *KREEngineMCPManifestJSON(void);

NS_ASSUME_NONNULL_END
