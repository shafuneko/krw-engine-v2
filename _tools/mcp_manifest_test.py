#!/usr/bin/env python3
"""Static checks for the portable engine MCP manifest and dispatch wiring."""
import json
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
failures = []


def check(name, condition, detail=""):
    if condition:
        print(f"PASS {name}")
    else:
        print(f"FAIL {name}" + (f": {detail}" if detail else ""))
        failures.append(name)


def read(rel):
    path = ROOT / rel
    if not path.is_file():
        check(f"{rel} exists", False, "missing")
        return ""
    return path.read_text(encoding="utf-8")


manifest_path = ROOT / "engine" / "engine_mcp_manifest.json"
check("engine_mcp_manifest.json exists", manifest_path.is_file())
manifest = json.loads(manifest_path.read_text(encoding="utf-8")) if manifest_path.is_file() else {}

expected_tools = [
    "engine_status", "list_processes", "attach", "list_regions",
    "read_memory", "write_memory", "get_value", "set_value",
    "scan_number", "get_results", "clear_results", "write_gate",
]
check("manifestVersion", manifest.get("manifestVersion") == 1)
check("handler signature",
      manifest.get("handler") == "KREEngineMCPDispatch(toolName, argumentsJSON) -> resultJSON")
check("resultEnvelope present", isinstance(manifest.get("resultEnvelope"), dict) and
      all(k in manifest.get("resultEnvelope", {}) for k in ("ok", "tool", "isError", "content")))

tools = manifest.get("tools", [])
names = [t.get("name") for t in tools]
check("manifest tool list matches expected core tools", names == expected_tools,
      f"names={names}")
check("no duplicate tool names", len(names) == len(set(names)))

dispatch_src = read("engine/engine_mcp_dispatch.m")
mcp_server = read("engine/mcp_server.m")
for name in expected_tools:
    check(f"manifest tool {name}", name in names)
    schema = next((t.get("inputSchema") for t in tools if t.get("name") == name), None)
    check(f"manifest {name} inputSchema object",
          isinstance(schema, dict) and schema.get("type") == "object" and
          isinstance(schema.get("properties"), dict))
    check(f"dispatch handles {name}", f'isEqualToString:@"{name}"' in dispatch_src)
    check(f"dispatch definition lists {name}", f'KREMDTool(@"{name}"' in dispatch_src)

required_args = {
    "read_memory": ["addr", "length"],
    "write_memory": ["addr", "hexdata"],
    "get_value": ["addr", "type"],
    "set_value": ["addr", "type", "value"],
    "scan_number": ["value", "type"],
    "write_gate": ["enabled"],
}
for name, required in required_args.items():
    schema = next((t.get("inputSchema") for t in tools if t.get("name") == name), {})
    check(f"{name} required args {required}",
          schema.get("required") == required, f"got={schema.get('required')}")
    props = schema.get("properties", {})
    check(f"{name} properties include required",
          all(key in props for key in required), f"props={sorted(props)}")

check("mcp_server calls KREEngineMCPDispatch", "KREEngineMCPDispatch(" in mcp_server)
check("mcp_server merges KREEngineMCPToolDefinitions",
      "KREEngineMCPToolDefinitions()" in mcp_server)
check("mcp_server checks KREEngineMCPIsCoreTool",
      "KREEngineMCPIsCoreTool(" in mcp_server)
for name in expected_tools:
    check(f"mcp_server does not duplicate core tool {name}",
          f'KREMCPTool(@"{name}"' not in mcp_server)
for name in ["run_exploit", "stop_exploit", "eval_js", "load_js", "load_html",
             "save_script", "list_scripts", "read_script", "delete_script",
             "get_logs", "overlay_status", "overlay_show", "overlay_hide",
             "overlay_update"]:
    check(f"mcp_server registers app tool {name}", f'KREMCPTool(@"{name}"' in mcp_server)
check("dispatch has no app/HTTP dependency",
      "mcp_server.h" not in dispatch_src and "Floating" not in dispatch_src)
check("mcp_client expects write_gate", '"write_gate"' in read("_tools/mcp_client.py"))

print(f"mcp_manifest_test: {len(failures)} failure(s)")
sys.exit(1 if failures else 0)
