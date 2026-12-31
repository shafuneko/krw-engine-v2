#!/usr/bin/env python3
"""Static checks for the v3 clean app foundation.

Verifies that the H5GG HTML/standalone-app UI and its loopback routes are
gone, that the JS brain + H5GG-compatible API and docs remain, that the
Floating System boundary stubs exist, that the SwiftUI UI has no leftover
placeholder text, and that the project/CI build an arm64e (+ arm64e.x1) IPA.
"""
from pathlib import Path
import json
import sys

ROOT = Path(__file__).resolve().parent.parent
failures = []
try:
    sys.stdout.reconfigure(encoding="utf-8")
except Exception:
    pass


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


# --- 1. H5GG HTML UI assets removed (JS docs stay) ---
h5gg = ROOT / "third_party" / "H5GG"
for name in ["Index.html", "Index-en.html", "Index-ja.html", "initial.js",
             "jquery.min.js"]:
    check(f"H5GG UI asset removed: {name}", not (h5gg / name).exists())
for name in ["h5gg-js-doc.js", "h5gg-js-doc-en.js", "h5gg-js-doc-ja.js",
             "LICENSE", "README.md"]:
    check(f"H5GG JS doc kept: {name}", (h5gg / name).is_file())

doc_ja = read("third_party/H5GG/h5gg-js-doc-ja.js")
doc_en = read("third_party/H5GG/h5gg-js-doc-en.js")
check("h5gg-js-doc-ja.js nonempty", len(doc_ja) > 1000)
check("h5gg-js-doc-en.js nonempty", len(doc_en) > 1000)
for token in ["h5gg.require(", "h5gg.setFloatTolerance(", "h5gg.searchNumber(",
              "h5gg.searchNearby(", "h5gg.getValue(", "h5gg.setValue(",
              "h5gg.editAll(", "h5gg.getResultsCount()", "h5gg.getResults(",
              "h5gg.clearResults()", "h5gg.getRangesList(", "h5gg.getProcList(",
              "h5gg.setTargetProc("]:
    check(f"h5gg-js-doc-ja.js API: {token}", token in doc_ja)
    check(f"h5gg-js-doc-en.js API: {token}", token in doc_en)

# --- 2. MCP server: no H5GG HTML UI / loopback routes, all tools present ---
server = read("engine/mcp_server.m")
for forbidden in ["/ui", "/h5gg", "Index-ja.html", "Index-en.html", "Index.html",
                  "KREMCPOverlayIndexHTML", "kKREOverlayShimScript",
                  "handleOverlayRequest", "loopbackBaseURL",
                  "KREMCPPeerIsLoopback", "KREMCPReadOverlayScript",
                  "KREMCPQueryValue", "KREMCPReadResourceFile",
                  "H5GGHandlePrompt", "Phase 2", "phase-2", "loopback"]:
    check(f"mcp_server.m has no {forbidden!r}", forbidden not in server)
required_tools = [
    "engine_status", "list_processes", "attach", "list_regions",
    "read_memory", "write_memory", "get_value", "set_value", "scan_number",
    "get_results", "clear_results", "write_gate", "eval_js", "load_js", "load_html",
    "save_script", "list_scripts", "read_script", "delete_script", "get_logs",
    "run_exploit", "stop_exploit", "overlay_status", "overlay_show",
    "overlay_hide", "overlay_update",
]
core_tools = [
    "engine_status", "list_processes", "attach", "list_regions",
    "read_memory", "write_memory", "get_value", "set_value", "scan_number",
    "get_results", "clear_results", "write_gate",
]
app_tools = [name for name in required_tools if name not in core_tools]
dispatch = read("engine/engine_mcp_dispatch.m")
manifest_path = ROOT / "engine" / "engine_mcp_manifest.json"
manifest = json.loads(manifest_path.read_text(encoding="utf-8")) if manifest_path.is_file() else {}
manifest_tools = [tool.get("name") for tool in manifest.get("tools", [])]
check("engine_mcp_manifest.json lists core tools",
      manifest_tools == core_tools, f"tools={manifest_tools}")
for name in core_tools:
    check(f"engine_mcp_dispatch.m handles core tool {name}",
          f'isEqualToString:@"{name}"' in dispatch and
          f'KREMDTool(@"{name}"' in dispatch)
for name in app_tools:
    check(f"mcp_server.m registers app tool {name}",
          f'KREMCPTool(@"{name}"' in server)
check("mcp_server.m delegates core tools to KREEngineMCPDispatch",
      "KREEngineMCPDispatch(" in server and "KREEngineMCPIsCoreTool(" in server)
check("mcp_server.m merges KREEngineMCPToolDefinitions",
      "KREEngineMCPToolDefinitions()" in server)
check("mcp_server.m uses FloatingSystemStatus()",
      "FloatingSystemStatus()" in server)
check("mcp_server.m has no loopbackBaseURL in header",
      "loopbackBaseURL" not in read("engine/mcp_server.h"))

h5_header = read("engine/h5gg_engine.h")
h5_impl = read("engine/h5gg_engine.m")
check("h5gg_engine drops KREH5GGHandlePrompt", "KREH5GGHandlePrompt" not in h5_header
      and "KREH5GGHandlePrompt" not in h5_impl)
check("h5gg_engine.h documents JSC-only dispatch", "JSC brain" in h5_header)
for token in ["h5gg.searchNumber", "h5gg.getProcList", "h5gg.setTargetProc",
              "h5gg.getRangesList", "h5gg.editAll", "h5gg.setFloatTolerance"]:
    check(f"h5gg_engine.m keeps command {token}",
          f'@"{token}"' in h5_impl)

# --- 3. JS brain prelude: h5gg.*, krw.*, hud.* ---
prelude = read("engine/engine_js.m")
for token in ["global.h5gg = h5gg;", "global.h5gg_internel_version = 7.9;",
              "global.krw = {", "global.hud = hud;", "h5gg.hud = hud;",
              "hud.clear", "hud.rect", "hud.box", "hud.text", "hud.line",
              "hud.commit", "hud.ready", "hud.enable", "hud.startLoop",
              "hud.stopLoop", "getSize: function()", "require: function(minver)",
              "krw.status"]:
    check(f"engine_js.m prelude has {token}", token in prelude)
check("engine_js.m has no Phase 2 text", "Phase 2" not in prelude)
for token in ['@"hud.clear"', '@"hud.rect"', '@"hud.box"', '@"hud.text"',
              '@"hud.line"', '@"hud.commit"', '@"hud.ready"', '@"hud.enable"',
              '@"hud.startLoop"', '@"hud.stopLoop"']:
    check(f"h5gg_engine.m dispatches {token}", token in h5_impl)

# --- 4. Floating System boundary + memos ---
floating_files = ["Floating/FloatingSystem.h", "Floating/FloatingSystem.m",
                  "Floating/FloatingHUD.h", "Floating/FloatingHUD.m",
                  "Floating/README.md", "Floating/KRWAdapter.md"]
floating_text = {}
for rel in floating_files:
    floating_text[rel] = read(rel)
floating_impl = floating_text["Floating/FloatingSystem.m"]
for symbol in ["FloatingSystemStart(", "FloatingSystemStop(",
               "FloatingSystemStatus(", "FloatingSystemIsReady(",
               "FloatingSystemStatusText(", "OverlayShow(", "OverlayHide(",
               "OverlayUpdate(", "HUDSetData("]:
    check(f"FloatingSystem.m defines {symbol}", symbol in floating_impl)
hud_impl = floating_text["Floating/FloatingHUD.m"]
for symbol in ["FloatingHUDClear(", "FloatingHUDRect(", "FloatingHUDText(",
               "FloatingHUDLine(", "FloatingHUDCommit(", "FloatingHUDStatus("]:
    check(f"FloatingHUD.m defines {symbol}", symbol in hud_impl)
check("Floating stub is not ready", "@NO" in floating_impl and "not-installed" in floating_impl)
check("KRWAdapter memo lists krw functions",
      all(t in floating_text["Floating/KRWAdapter.md"] for t in
          ["krw_init", "krw_deinit", "krw_kreadbuf", "krw_kwritebuf",
           "krw_is_ready", "krw_info", "krw_kmax64", "krw_kwrite64_exact"]))
check("KRWAdapter memo maps jinsb Kernel.h",
      all(t in floating_text["Floating/KRWAdapter.md"] for t in
          ["kernel_run", "fc_kread", "fc_kernel_39bit", "fc_strip",
           "fc_proc", "fc_task", "fc_kwrite64", "kernel_selftest"]))
check("KRWAdapter memo warns against mixing Terminus sessions",
      "One Terminus session per process" in floating_text["Floating/KRWAdapter.md"])
check("KRWAdapter memo covers krw_ext/sandbox_token gap",
      "krw_ext" in floating_text["Floating/KRWAdapter.md"]
      and "sandbox_token" in floating_text["Floating/KRWAdapter.md"])

# --- 5. SwiftUI UI cleanup ---
home = read("app/HomeView.swift")
settings = read("app/SettingsView.swift")
model = read("app/EngineModel.swift")
for rel, text in [("HomeView.swift", home), ("SettingsView.swift", settings),
                  ("EngineModel.swift", model)]:
    check(f"{rel} has no Phase 1/2 text",
          "Phase 1" not in text and "Phase 2" not in text)
    check(f"{rel} has no 2.0.0 fallback", "2.0.0" not in text)
check("HomeView shows Floating System status",
      'statusRow("Floating System", model.floatingStatus' in home)
check("SettingsView has Floating System section", '"Floating System"' in settings
      and "floatingSection" in settings)
check("EngineModel syncs after external exploit ops",
      "KREExploitDidChange" in model and "syncExploitStateFromEngine" in model)
check("EngineModel refreshes floating status",
      "FloatingSystemStatusText()" in model)

# --- 6. Project generator / generated project ---
generator = read("_tools/gen_xcodeproj.py")
for forbidden in ['"Index.html"', '"Index-ja.html"', '"Index-en.html"',
                  '"jquery.min.js"', '"initial.js"']:
    check(f"generator does not bundle {forbidden}", forbidden not in generator)
for token in ['"h5gg-js-doc-ja.js"', '"FloatingSystem.m"', '"FloatingHUD.m"',
              '"ARCHS": "arm64e"', '"VALID_ARCHS": "arm64e"',
              '"MARKETING_VERSION": "3.0.0"', '"$(SRCROOT)/Floating"']:
    check(f"generator has {token}", token in generator)
project = read("KRWEngine.xcodeproj/project.pbxproj")
for token in ['ARCHS = "arm64e"', 'VALID_ARCHS = "arm64e"',
              'MARKETING_VERSION = "3.0.0"', 'FloatingSystem.m in Sources',
              'FloatingHUD.m in Sources', 'h5gg-js-doc-ja.js in Resources',
              '$(SRCROOT)/Floating']:
    check(f"project.pbxproj has {token}", token in project)
for forbidden in ["Index.html", "Index-ja.html", "jquery.min.js", "initial.js"]:
    check(f"project.pbxproj has no {forbidden}", forbidden not in project)

# --- 7. CI workflow ---
workflow = read(".github/workflows/build.yml")
for token in ["v3-clean-latest", "lipo -archs", "_tools/verify_fat.py",
              "_tools/make_x1_slice.py", "python3 _tools/clean_app_test.py",
              "python3 _tools/mcp_manifest_test.py",
              "_tools/engine_host_test.m",
              "ARCHS=arm64e", "ONLY_ACTIVE_ARCH=NO", "VALID_ARCHS=arm64e",
              "arm64e.x1", "KRWEngine.ipa.sha256"]:
    check(f"workflow has {token}", token in workflow)
for forbidden in ['test -f "$APP/Index', 'test -f "$APP/jquery.min.js"',
                  'test -f "$APP/initial.js"', "h5gg_ja_test.py"]:
    check(f"workflow has no {forbidden}", forbidden not in workflow)
check("workflow verifies display name placeholder",
      'test "$display" = "KRW Engine"' in workflow)
check("workflow verifies version 3.0.0", 'test "$version" = "3.0.0"' in workflow)
check("workflow publishes main-latest and v3-clean-latest",
      'tag="main-latest"' in workflow and 'tag="v3-clean-latest"' in workflow)
check("workflow triggers on v3-clean branch", "v3-clean" in workflow.split("jobs:")[0])

# --- 8. mcp_client smoke requirements ---
client = read("_tools/mcp_client.py")
for name in required_tools:
    check(f"mcp_client.py expects {name}", f'"{name}"' in client)

print(f"clean_app_test: {len(failures)} failure(s)")
sys.exit(1 if failures else 0)
