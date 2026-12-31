#!/usr/bin/env python3
"""Generate engine/engine_mcp_manifest.json for the portable engine MCP tools.

The tool definitions mirror KREEngineMCPToolDefinitions() in
engine/engine_mcp_dispatch.m; _tools/engine_host_test.m compares the runtime
manifest against this file on CI so the two cannot drift.
"""
import json
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
OUT = ROOT / "engine" / "engine_mcp_manifest.json"


def tool(name, description, properties, required=None):
    schema = {"type": "object", "properties": properties}
    if required:
        schema["required"] = required
    return {"name": name, "description": description, "inputSchema": schema}


PID = {
    "type": "integer",
    "description": "Process id (defaults to the attached process)",
}

TOOLS = [
    tool(
        "engine_status",
        "Exploit stage/status, kernel base/slide, carrier, attached process, write mode, scan state, and backend info.",
        {},
    ),
    tool(
        "list_processes",
        "Lightweight running-process list via kernel R/W allproc walk (kernel_task excluded): pid, name, uid, gid, kaddr, nameSource. Optional search filters case-insensitively over name, pid, uid, gid, or kaddr.",
        {
            "search": {
                "type": "string",
                "description": "Optional substring filter (name, pid, uid, gid, kaddr)",
            }
        },
    ),
    tool(
        "attach",
        "Attach to a process by pid or name. Memory/scan tools then default to it.",
        {
            "pid": {"type": "integer"},
            "name": {
                "type": "string",
                "description": "Process name, e.g. SpringBoard or the game name",
            },
        },
    ),
    tool(
        "list_regions",
        "List target vm_map regions (start/end/size/prot) and detected Mach-O modules.",
        {"pid": PID},
    ),
    tool(
        "read_memory",
        "Read process memory (max 65536 bytes). Returns hex followed by an ASCII dump.",
        {
            "addr": {
                "type": "string",
                "description": "User virtual address, hex (0x...) or decimal",
            },
            "length": {"type": "integer", "description": "1..65536 bytes"},
            "pid": PID,
        },
        ["addr", "length"],
    ),
    tool(
        "write_memory",
        "Write hex bytes to process memory and verify by readback. Refused while read-only mode is active.",
        {
            "addr": {"type": "string"},
            "hexdata": {
                "type": "string",
                "description": "Hex bytes, e.g. 01 02 0a ff or 01020aff",
            },
            "pid": PID,
        },
        ["addr", "hexdata"],
    ),
    tool(
        "get_value",
        "Read a typed value (I8/U8/I16/U16/I32/U32/I64/U64/F32/F64). H5GG-compatible.",
        {
            "addr": {"type": "string"},
            "type": {"type": "string"},
            "pid": PID,
        },
        ["addr", "type"],
    ),
    tool(
        "set_value",
        "Write a typed value and verify by readback. Refused while read-only mode is active.",
        {
            "addr": {"type": "string"},
            "type": {"type": "string"},
            "value": {"type": "string"},
            "pid": PID,
        },
        ["addr", "type", "value"],
    ),
    tool(
        "scan_number",
        "H5GG searchNumber: first call scans writable regions in [start,end) for exact value or range a~b; later calls refine existing results (mode=next forces a next scan; mode=new clears first). maxBytes bounds bytes read (default 16 MiB, max 256 MiB).",
        {
            "value": {"type": "string", "description": "Exact value or range a~b"},
            "type": {
                "type": "string",
                "description": "I8/U8/I16/U16/I32/U32/I64/U64/F32/F64",
            },
            "start": {
                "type": "string",
                "description": "Hex/decimal start (default 0x0)",
            },
            "end": {
                "type": "string",
                "description": "Hex/decimal end (default 0x8000000000)",
            },
            "maxBytes": {
                "type": "integer",
                "description": "Optional scan budget in bytes (max 256 MiB)",
            },
            "mode": {
                "type": "string",
                "enum": ["auto", "new", "next"],
                "description": "auto (default): first/next; new: clear then scan; next: refine",
            },
        },
        ["value", "type"],
    ),
    tool(
        "get_results",
        "Return current scan candidates (address, current value, type).",
        {
            "count": {
                "type": "integer",
                "description": "Max results to return (default 100, max 10000)",
            },
            "offset": {"type": "integer", "description": "Skip count (default 0)"},
        },
    ),
    tool(
        "clear_results",
        "Clear scan results and start a fresh search next time.",
        {},
    ),
    tool(
        "write_gate",
        "Open or close the global memory write gate (read-only by default). enabled=true requires an active KRW session; use only with explicit operator consent. Closing the gate is always allowed.",
        {
            "enabled": {
                "type": "boolean",
                "description": "true opens the write gate; false closes it",
            }
        },
        ["enabled"],
    ),
]

MANIFEST = {
    "manifestVersion": 1,
    "name": "krw-engine-tools",
    "version": "3.0.0",
    "handler": "KREEngineMCPDispatch(toolName, argumentsJSON) -> resultJSON",
    "resultEnvelope": {
        "ok": "boolean: true when isError is false",
        "tool": "string: requested tool name",
        "isError": "boolean: MCP tools/call isError",
        "content": 'MCP content array: [{type:"text", text:<text>}]',
        "structured": "optional JSON value for JSON-returning tools",
    },
    "tools": TOOLS,
}

OUT.write_text(
    json.dumps(MANIFEST, indent=2, ensure_ascii=False) + "\n", encoding="utf-8"
)
print("wrote", OUT, len(TOOLS), "tools")
