#!/usr/bin/env python3
"""Generate KRWEngine.xcodeproj/project.pbxproj and shared scheme (objectVersion 56)."""
import os

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))

counter = 0


def new_id(prefix="A"):
    global counter
    counter += 1
    return f"{prefix}{counter:023X}"


file_refs = {}      # key -> (id, name, path, ftype, source_tree)
build_files = {}    # key -> (id, file_key, comment)
sources_phase = []
resources_phase = []
frameworks_phase = []


def add_file(key, name, path, ftype, source_tree="<group>"):
    fid = new_id("F")
    file_refs[key] = (fid, name, path, ftype, source_tree)
    return fid


def add_build(key, file_key, phase, comment):
    bid = new_id("B")
    build_files[key] = (bid, file_key, comment)
    phase.append(bid)
    return bid


# ---- app (SwiftUI + resources) ----
app_files = [
    ("KRWEngineApp.swift", "sourcecode.swift"),
    ("EngineModel.swift", "sourcecode.swift"),
    ("HomeView.swift", "sourcecode.swift"),
    ("SettingsView.swift", "sourcecode.swift"),
    ("ProcessPickerView.swift", "sourcecode.swift"),
    ("Theme.swift", "sourcecode.swift"),
    ("bridging_header.h", "sourcecode.c.h"),
    ("info.plist", "text.plist.xml"),
    ("Assets.xcassets", "folder.assetcatalog"),
]
for name, ftype in app_files:
    add_file(("app", name), name, name, ftype)

app_source_keys = [
    "KRWEngineApp.swift", "EngineModel.swift", "HomeView.swift",
    "SettingsView.swift", "ProcessPickerView.swift", "Theme.swift",
]
for key in app_source_keys:
    add_build(("app", key), ("app", key), sources_phase, f"{key} in Sources")
add_build(("app", "Assets.xcassets"), ("app", "Assets.xcassets"),
          resources_phase, "Assets.xcassets in Resources")

# ---- engine (ObjC/C) ----
engine_files = [
    ("engine_bridge.h", "sourcecode.c.h", False),
    ("engine_bridge.m", "sourcecode.c.objc", True),
    ("kre_kernel_backend.h", "sourcecode.c.h", False),
    ("kre_kernel_backend.m", "sourcecode.c.objc", True),
    ("kre_backend_terminus.h", "sourcecode.c.h", False),
    ("kre_backend_terminus.m", "sourcecode.c.objc", True),
    ("kre_backend_jinsb.h", "sourcecode.c.h", False),
    ("kre_backend_jinsb.m", "sourcecode.c.objc", True),
    ("kre_engine_runtime.h", "sourcecode.c.h", False),
    ("kre_engine_runtime.m", "sourcecode.c.objc", True),
    ("kre_engine_util.h", "sourcecode.c.h", False),
    ("kre_engine_util.m", "sourcecode.c.objc", True),
    ("engine_log.h", "sourcecode.c.h", False),
    ("engine_log.m", "sourcecode.c.objc", True),
    ("engine_mem.h", "sourcecode.c.h", False),
    ("engine_mem.m", "sourcecode.c.objc", True),
    ("engine_process.h", "sourcecode.c.h", False),
    ("engine_process.m", "sourcecode.c.objc", True),
    ("proc_util.h", "sourcecode.c.h", False),
    ("proc_util.c", "sourcecode.c.c", True),
    ("engine_js.h", "sourcecode.c.h", False),
    ("engine_js.m", "sourcecode.c.objc", True),
    ("h5gg_engine.h", "sourcecode.c.h", False),
    ("h5gg_engine.m", "sourcecode.c.objc", True),
    ("mcp_server.h", "sourcecode.c.h", False),
    ("mcp_server.m", "sourcecode.c.objc", True),
    ("engine_mcp_dispatch.h", "sourcecode.c.h", False),
    ("engine_mcp_dispatch.m", "sourcecode.c.objc", True),
    ("pm_walk.h", "sourcecode.c.h", False),
    ("pm_walk.c", "sourcecode.c.c", True),
    ("hud_stage.h", "sourcecode.c.h", False),
    ("hud_stage.c", "sourcecode.c.c", True),
    ("demo_target.h", "sourcecode.c.h", False),
    ("demo_target.m", "sourcecode.c.objc", True),
]
for name, ftype, builds in engine_files:
    add_file(("engine", name), name, name, ftype)
    if builds:
        add_build(("engine", name), ("engine", name), sources_phase,
                  f"{name} in Sources")

# ---- Floating System boundary (stub backend, jinsb integration later) ----
floating_files = [
    ("FloatingSystem.h", "sourcecode.c.h", False),
    ("FloatingSystem.m", "sourcecode.c.objc", True),
    ("FloatingHUD.h", "sourcecode.c.h", False),
    ("FloatingHUD.m", "sourcecode.c.objc", True),
]
for name, ftype, builds in floating_files:
    add_file(("floating", name), name, name, ftype)
    if builds:
        add_build(("floating", name), ("floating", name), sources_phase,
                  f"{name} in Sources")

# ---- sources/krw ----
krw_children = []
for name in sorted(os.listdir(os.path.join(ROOT, "sources", "krw"))):
    ext = os.path.splitext(name)[1]
    if ext not in (".h", ".m", ".c"):
        continue
    ftype = {".h": "sourcecode.c.h", ".m": "sourcecode.c.objc",
             ".c": "sourcecode.c.c"}[ext]
    add_file(("krw", name), name, name, ftype)
    krw_children.append(("krw", name))
    if ext in (".m", ".c"):
        add_build(("krw", name), ("krw", name), sources_phase,
                  f"{name} in Sources")

# ---- sources/kaslr ----
kaslr_children = []
for name in sorted(os.listdir(os.path.join(ROOT, "sources", "kaslr"))):
    ext = os.path.splitext(name)[1]
    if ext not in (".h", ".m", ".c"):
        continue
    ftype = {".h": "sourcecode.c.h", ".m": "sourcecode.c.objc",
             ".c": "sourcecode.c.c"}[ext]
    add_file(("kaslr", name), name, name, ftype)
    kaslr_children.append(("kaslr", name))
    if ext in (".m", ".c"):
        add_build(("kaslr", name), ("kaslr", name), sources_phase,
                  f"{name} in Sources")

# ---- third_party native dependencies ----
tp_children = []
tp_files = [
    ("grabkernel.h", "libgrabkernel2/include/grabkernel.h", "sourcecode.c.h", False),
    ("appledb.h", "libgrabkernel2/include/appledb.h", "sourcecode.c.h", False),
    ("utils.h", "libgrabkernel2/include/utils.h", "sourcecode.c.h", False),
    ("grabkernel.m", "libgrabkernel2/src/grabkernel.m", "sourcecode.c.objc", True),
    ("appledb.m", "libgrabkernel2/src/appledb.m", "sourcecode.c.objc", True),
    ("tp_utils.m", "libgrabkernel2/src/utils.m", "sourcecode.c.objc", True),
    ("partial.h", "partial/include/partial.h", "sourcecode.c.h", False),
    ("partial_private.h", "partial/include/partial_private.h", "sourcecode.c.h", False),
    ("partial.m", "partial/src/partial.m", "sourcecode.c.objc", True),
]
for key, path, ftype, builds in tp_files:
    add_file(("tp", key), os.path.basename(path), path, ftype)
    tp_children.append(("tp", key))
    if builds:
        add_build(("tp", key), ("tp", key), sources_phase,
                  f"{os.path.basename(path)} in Sources")

# ---- resources (.hwx templates) ----
res_children = []
for name in sorted(os.listdir(os.path.join(ROOT, "resources"))):
    if not name.endswith(".hwx"):
        continue
    add_file(("res", name), name, name, "file")
    res_children.append(("res", name))
    add_build(("res", name), ("res", name), resources_phase,
              f"{name} in Resources")

# ---- bundled H5GG JS API documentation only (MIT) ----
# The H5GG HTML UI assets (Index*.html, jquery.min.js, initial.js) and the
# H5GG standalone/GlobalView app model were removed from the clean app. The
# JS API itself lives natively in engine/h5gg_engine.m + engine/engine_js.m.
h5gg_children = []
for name in ["h5gg-js-doc.js", "h5gg-js-doc-en.js", "h5gg-js-doc-ja.js"]:
    add_file(("h5gg", name), name, name, "file")
    h5gg_children.append(("h5gg", name))
    add_build(("h5gg", name), ("h5gg", name), resources_phase,
              f"{name} in Resources")

# ---- frameworks ----
frameworks = ["UIKit", "IOKit", "JavaScriptCore", "AVFoundation",
              "UniformTypeIdentifiers"]
for fw in frameworks:
    add_file(("fw", fw), f"{fw}.framework",
             f"System/Library/Frameworks/{fw}.framework",
             "wrapper.framework", "SDKROOT")
    add_build(("fw", fw), ("fw", fw), frameworks_phase,
              f"{fw}.framework in Frameworks")

# ---- product ----
product_id = add_file(("product",), "KRWEngine.app", "KRWEngine.app",
                      "wrapper.application", "BUILT_PRODUCTS_DIR")

# ---- groups ----
groups = []


def add_group(name, path, children):
    gid = new_id("G")
    groups.append((gid, name, path, children))
    return gid


g_engine = add_group("engine", "engine",
                     [("file", file_refs[("engine", k)][0]) for k, _, _ in engine_files])
g_floating = add_group("Floating", "Floating",
                       [("file", file_refs[("floating", k)][0]) for k, _, _ in floating_files])
app_children = [("file", file_refs[("app", k)][0]) for k, _ in app_files]
g_app = add_group("app", "app", app_children)
g_krw = add_group("krw", "sources/krw",
                  [("file", file_refs[k][0]) for k in krw_children])
g_kaslr = add_group("kaslr", "sources/kaslr",
                    [("file", file_refs[k][0]) for k in kaslr_children])
g_tp = add_group("third_party", "third_party",
                 [("file", file_refs[k][0]) for k in tp_children])
g_res = add_group("resources", "resources",
                  [("file", file_refs[k][0]) for k in res_children])
g_h5gg = add_group("h5gg-js-docs", "third_party/H5GG",
                   [("file", file_refs[k][0]) for k in h5gg_children])
g_frameworks = add_group("Frameworks", None,
                         [("file", file_refs[("fw", fw)][0]) for fw in frameworks])
g_products = add_group("Products", None, [("file", product_id)])
g_main = add_group(None, None,
                   [("group", g_app), ("group", g_engine), ("group", g_floating),
                    ("group", g_krw), ("group", g_kaslr),
                    ("group", g_tp), ("group", g_res), ("group", g_h5gg),
                    ("group", g_frameworks), ("group", g_products)])

# ---- phases / target / project ----
sources_phase_id = new_id("P")
frameworks_phase_id = new_id("P")
resources_phase_id = new_id("P")
target_id = new_id("T")
project_id = new_id("T")
project_cfg_list = new_id("L")
target_cfg_list = new_id("L")
proj_debug = new_id("C")
proj_release = new_id("C")
target_debug = new_id("C")
target_release = new_id("C")


def comment_for_build(bid):
    for _k, (v_bid, v_fkey, comment) in build_files.items():
        if v_bid == bid:
            return comment, file_refs[v_fkey][1]
    return "", ""


lines = []
lines.append("// !$*UTF8*$!")
lines.append("{")
lines.append("\tarchiveVersion = 1;")
lines.append("\tclasses = {")
lines.append("\t};")
lines.append("\tobjectVersion = 56;")
lines.append("\tobjects = {")
lines.append("")

lines.append("/* Begin PBXBuildFile section */")
for key, (bid, fkey, comment) in build_files.items():
    fid = file_refs[fkey][0]
    lines.append(f"\t\t{bid} /* {comment} */ = {{isa = PBXBuildFile; fileRef = {fid} /* {file_refs[fkey][1]} */; }};")
lines.append("/* End PBXBuildFile section */")
lines.append("")

lines.append("/* Begin PBXFileReference section */")
for key, (fid, name, path, ftype, tree) in file_refs.items():
    extra = ""
    if name and name != path:
        extra = f" name = \"{name}\";"
    elif "/" in path or name.endswith("framework"):
        extra = f" name = \"{name}\";"
    if key == ("product",):
        lines.append(f"\t\t{fid} /* {path} */ = {{isa = PBXFileReference; explicitFileType = {ftype}; includeInIndex = 0; path = \"{path}\"; sourceTree = \"{tree}\"; }};")
    else:
        lines.append(f"\t\t{fid} /* {path} */ = {{isa = PBXFileReference; lastKnownFileType = {ftype};{extra} path = \"{path}\"; sourceTree = \"{tree}\"; }};")
lines.append("/* End PBXFileReference section */")
lines.append("")

lines.append("/* Begin PBXFrameworksBuildPhase section */")
lines.append(f"\t\t{frameworks_phase_id} /* Frameworks */ = {{")
lines.append("\t\t\tisa = PBXFrameworksBuildPhase;")
lines.append("\t\t\tbuildActionMask = 2147483647;")
lines.append("\t\t\tfiles = (")
for bid in frameworks_phase:
    _, comment = comment_for_build(bid)
    lines.append(f"\t\t\t\t{bid} /* {comment} */,")
lines.append("\t\t\t);")
lines.append("\t\t\trunOnlyForDeploymentPostprocessing = 0;")
lines.append("\t\t};")
lines.append("/* End PBXFrameworksBuildPhase section */")
lines.append("")

lines.append("/* Begin PBXGroup section */")
for gid, name, path, children in groups:
    lines.append(f"\t\t{gid}" + (f" /* {name} */" if name else "") + " = {")
    lines.append("\t\t\tisa = PBXGroup;")
    lines.append("\t\t\tchildren = (")
    for kind, cid in children:
        cname = None
        if kind == "file":
            for _k, (fid, fname, _p, _t, _s) in file_refs.items():
                if fid == cid:
                    cname = fname
                    break
        else:
            for g2 in groups:
                if g2[0] == cid:
                    cname = g2[1] or "mainGroup"
                    break
        lines.append(f"\t\t\t\t{cid}" + (f" /* {cname} */" if cname else "") + ",")
    lines.append("\t\t\t);")
    if name:
        lines.append(f"\t\t\tname = \"{name}\";")
    if path:
        lines.append(f"\t\t\tpath = \"{path}\";")
    lines.append("\t\t\tsourceTree = \"<group>\";")
    lines.append("\t\t};")
lines.append("/* End PBXGroup section */")
lines.append("")

lines.append("/* Begin PBXNativeTarget section */")
lines.append(f"\t\t{target_id} /* KRWEngine */ = {{")
lines.append("\t\t\tisa = PBXNativeTarget;")
lines.append(f"\t\t\tbuildConfigurationList = {target_cfg_list} /* Build configuration list for PBXNativeTarget \"KRWEngine\" */;")
lines.append("\t\t\tbuildPhases = (")
lines.append(f"\t\t\t\t{sources_phase_id} /* Sources */,")
lines.append(f"\t\t\t\t{frameworks_phase_id} /* Frameworks */,")
lines.append(f"\t\t\t\t{resources_phase_id} /* Resources */,")
lines.append("\t\t\t);")
lines.append("\t\t\tbuildRules = (")
lines.append("\t\t\t);")
lines.append("\t\t\tdependencies = (")
lines.append("\t\t\t);")
lines.append("\t\t\tname = KRWEngine;")
lines.append("\t\t\tproductName = KRWEngine;")
lines.append(f"\t\t\tproductReference = {product_id} /* KRWEngine.app */;")
lines.append("\t\t\tproductType = \"com.apple.product-type.application\";")
lines.append("\t\t};")
lines.append("/* End PBXNativeTarget section */")
lines.append("")

lines.append("/* Begin PBXProject section */")
lines.append(f"\t\t{project_id} /* Project object */ = {{")
lines.append("\t\t\tisa = PBXProject;")
lines.append("\t\t\tattributes = {")
lines.append("\t\t\t\tBuildIndependentTargetsInParallel = 1;")
lines.append("\t\t\t\tLastUpgradeCheck = 1600;")
lines.append("\t\t\t\tTargetAttributes = {")
lines.append(f"\t\t\t\t\t{target_id} = {{")
lines.append("\t\t\t\t\t\tCreatedOnToolsVersion = 16.0;")
lines.append("\t\t\t\t\t};")
lines.append("\t\t\t\t};")
lines.append("\t\t\t};")
lines.append(f"\t\t\tbuildConfigurationList = {project_cfg_list} /* Build configuration list for PBXProject \"KRWEngine\" */;")
lines.append("\t\t\tcompatibilityVersion = \"Xcode 14.0\";")
lines.append("\t\t\tdevelopmentRegion = en;")
lines.append("\t\t\thasScannedForEncodings = 0;")
lines.append("\t\t\tknownRegions = (")
lines.append("\t\t\t\ten,")
lines.append("\t\t\t\tBase,")
lines.append("\t\t\t);")
lines.append(f"\t\t\tmainGroup = {g_main};")
lines.append(f"\t\t\tproductRefGroup = {g_products} /* Products */;")
lines.append("\t\t\tprojectDirPath = \"\";")
lines.append("\t\t\tprojectRoot = \"\";")
lines.append("\t\t\ttargets = (")
lines.append(f"\t\t\t\t{target_id} /* KRWEngine */,")
lines.append("\t\t\t);")
lines.append("\t\t};")
lines.append("/* End PBXProject section */")
lines.append("")

lines.append("/* Begin PBXResourcesBuildPhase section */")
lines.append(f"\t\t{resources_phase_id} /* Resources */ = {{")
lines.append("\t\t\tisa = PBXResourcesBuildPhase;")
lines.append("\t\t\tbuildActionMask = 2147483647;")
lines.append("\t\t\tfiles = (")
for bid in resources_phase:
    comment, _ = comment_for_build(bid)
    lines.append(f"\t\t\t\t{bid} /* {comment} */,")
lines.append("\t\t\t);")
lines.append("\t\t\trunOnlyForDeploymentPostprocessing = 0;")
lines.append("\t\t};")
lines.append("/* End PBXResourcesBuildPhase section */")
lines.append("")

lines.append("/* Begin PBXSourcesBuildPhase section */")
lines.append(f"\t\t{sources_phase_id} /* Sources */ = {{")
lines.append("\t\t\tisa = PBXSourcesBuildPhase;")
lines.append("\t\t\tbuildActionMask = 2147483647;")
lines.append("\t\t\tfiles = (")
for bid in sources_phase:
    comment, _ = comment_for_build(bid)
    lines.append(f"\t\t\t\t{bid} /* {comment} */,")
lines.append("\t\t\t);")
lines.append("\t\t\trunOnlyForDeploymentPostprocessing = 0;")
lines.append("\t\t};")
lines.append("/* End PBXSourcesBuildPhase section */")
lines.append("")


def config_block(cid, name, settings, comment):
    out = []
    out.append(f"\t\t{cid} /* {comment} */ = {{")
    out.append("\t\t\tisa = XCBuildConfiguration;")
    out.append("\t\t\tbuildSettings = {")
    for key in sorted(settings):
        value = settings[key]
        if isinstance(value, list):
            out.append(f"\t\t\t\t{key} = (")
            for item in value:
                out.append(f"\t\t\t\t\t\"{item}\",")
            out.append("\t\t\t\t);")
        elif isinstance(value, tuple):
            out.append(f"\t\t\t\t{key} = {value[0]};")
        elif value.isdigit():
            out.append(f"\t\t\t\t{key} = {value};")
        else:
            out.append(f"\t\t\t\t{key} = \"{value}\";")
    out.append("\t\t\t};")
    out.append(f"\t\t\tname = {name};")
    out.append("\t\t};")
    return out


proj_debug_settings = {
    "ALWAYS_SEARCH_USER_PATHS": "NO",
    "CLANG_ENABLE_MODULES": "YES",
    "CLANG_ENABLE_OBJC_ARC": "YES",
    "COPY_PHASE_STRIP": "NO",
    "DEBUG_INFORMATION_FORMAT": "dwarf",
    "ENABLE_TESTABILITY": "YES",
    "GCC_C_LANGUAGE_STANDARD": "gnu17",
    "GCC_OPTIMIZATION_LEVEL": "0",
    "IPHONEOS_DEPLOYMENT_TARGET": "16.0",
    "ONLY_ACTIVE_ARCH": "YES",
    "SDKROOT": "iphoneos",
}
proj_release_settings = {
    "ALWAYS_SEARCH_USER_PATHS": "NO",
    "CLANG_ENABLE_MODULES": "YES",
    "CLANG_ENABLE_OBJC_ARC": "YES",
    "COPY_PHASE_STRIP": "YES",
    "DEBUG_INFORMATION_FORMAT": "dwarf-with-dsym",
    "GCC_C_LANGUAGE_STANDARD": "gnu17",
    "IPHONEOS_DEPLOYMENT_TARGET": "16.0",
    "SDKROOT": "iphoneos",
    "VALIDATE_PRODUCT": "YES",
}
common_target_settings = {
    "ARCHS": "arm64e",
    "VALID_ARCHS": "arm64e",
    "ONLY_ACTIVE_ARCH": "NO",
    "ASSETCATALOG_COMPILER_APPICON_NAME": "AppIcon",
    "CODE_SIGN_IDENTITY": "Apple Development",
    "CODE_SIGN_STYLE": "Automatic",
    "CURRENT_PROJECT_VERSION": "1",
    "GENERATE_INFOPLIST_FILE": "NO",
    "HEADER_SEARCH_PATHS": [
        "$(SRCROOT)/app",
        "$(SRCROOT)/engine",
        "$(SRCROOT)/Floating",
        "$(SRCROOT)/sources/krw",
        "$(SRCROOT)/sources/kaslr",
        "$(SRCROOT)/third_party/libgrabkernel2/include",
        "$(SRCROOT)/third_party/partial/include",
    ],
    "INFOPLIST_FILE": "app/info.plist",
    "MARKETING_VERSION": "3.0.0",
    "OTHER_LDFLAGS": ["$(inherited)", "-lcompression", "-lz"],
    "PRODUCT_BUNDLE_IDENTIFIER": "com.shafuneko.krwengine",
    "PRODUCT_NAME": "KRWEngine",
    "PROVISIONING_PROFILE_SPECIFIER": "",
    "SUPPORTED_PLATFORMS": "iphoneos",
    "SUPPORTS_MACCATALYST": "NO",
    "SWIFT_OBJC_BRIDGING_HEADER": "app/bridging_header.h",
    "SWIFT_VERSION": "5.0",
    "TARGETED_DEVICE_FAMILY": "1,2",
    "WRAPPER_EXTENSION": "app",
}

lines.append("/* Begin XCBuildConfiguration section */")
lines.extend(config_block(proj_debug, "Debug", proj_debug_settings, "Debug"))
lines.extend(config_block(proj_release, "Release", proj_release_settings, "Release"))
lines.extend(config_block(target_debug, "Debug", common_target_settings, "Debug"))
lines.extend(config_block(target_release, "Release", common_target_settings, "Release"))
lines.append("/* End XCBuildConfiguration section */")
lines.append("")

lines.append("/* Begin XCConfigurationList section */")
for cid, debug, release, comment in (
    (project_cfg_list, proj_debug, proj_release, 'Build configuration list for PBXProject "KRWEngine"'),
    (target_cfg_list, target_debug, target_release, 'Build configuration list for PBXNativeTarget "KRWEngine"'),
):
    lines.append(f"\t\t{cid} /* {comment} */ = {{")
    lines.append("\t\t\tisa = XCConfigurationList;")
    lines.append("\t\t\tbuildConfigurations = (")
    lines.append(f"\t\t\t\t{debug} /* Debug */,")
    lines.append(f"\t\t\t\t{release} /* Release */,")
    lines.append("\t\t\t);")
    lines.append("\t\t\tdefaultConfigurationIsVisible = 0;")
    lines.append("\t\t\tdefaultConfigurationName = Release;")
    lines.append("\t\t};")
lines.append("/* End XCConfigurationList section */")
lines.append("\t};")
lines.append(f"\trootObject = {project_id} /* Project object */;")
lines.append("}")
lines.append("")

out_dir = os.path.join(ROOT, "KRWEngine.xcodeproj")
os.makedirs(out_dir, exist_ok=True)
with open(os.path.join(out_dir, "project.pbxproj"), "w", encoding="utf-8", newline="\n") as fh:
    fh.write("\n".join(lines))

scheme_dir = os.path.join(out_dir, "xcshareddata", "xcschemes")
os.makedirs(scheme_dir, exist_ok=True)
scheme = f'''<?xml version="1.0" encoding="UTF-8"?>
<Scheme
   LastUpgradeVersion = "1600"
   version = "1.7">
   <BuildAction
      parallelizeBuildables = "YES"
      buildImplicitDependencies = "YES">
      <BuildActionEntries>
         <BuildActionEntry
            buildForTesting = "YES"
            buildForRunning = "YES"
            buildForProfiling = "YES"
            buildForArchiving = "YES"
            buildForAnalyzing = "YES">
            <BuildableReference
               BuildableIdentifier = "primary"
               BlueprintIdentifier = "{target_id}"
               BuildableName = "KRWEngine.app"
               BlueprintName = "KRWEngine"
               ReferencedContainer = "container:KRWEngine.xcodeproj">
            </BuildableReference>
         </BuildActionEntry>
      </BuildActionEntries>
   </BuildAction>
   <TestAction
      buildConfiguration = "Debug"
      selectedDebuggerIdentifier = "Xcode.DebuggerFoundation.Debugger.LLDB"
      selectedLauncherIdentifier = "Xcode.DebuggerFoundation.Launcher.LLDB"
      shouldUseLaunchSchemeArgsEnv = "YES">
      <Testables>
      </Testables>
   </TestAction>
   <LaunchAction
      buildConfiguration = "Debug"
      selectedDebuggerIdentifier = "Xcode.DebuggerFoundation.Debugger.LLDB"
      selectedLauncherIdentifier = "Xcode.DebuggerFoundation.Launcher.LLDB"
      launchStyle = "0"
      useCustomWorkingDirectory = "NO"
      ignoresPersistentStateOnLaunch = "NO"
      debugDocumentVersioning = "YES"
      debugServiceExtension = "internal"
      allowLocationSimulation = "YES">
      <BuildableProductRunnable
         runnableDebuggingMode = "0">
         <BuildableReference
            BuildableIdentifier = "primary"
            BlueprintIdentifier = "{target_id}"
            BuildableName = "KRWEngine.app"
            BlueprintName = "KRWEngine"
            ReferencedContainer = "container:KRWEngine.xcodeproj">
         </BuildableReference>
      </BuildableProductRunnable>
   </LaunchAction>
   <ProfileAction
      buildConfiguration = "Release"
      shouldUseLaunchSchemeArgsEnv = "YES"
      savedToolIdentifier = ""
      useCustomWorkingDirectory = "NO"
      debugDocumentVersioning = "YES">
      <BuildableProductRunnable
         runnableDebuggingMode = "0">
         <BuildableReference
            BuildableIdentifier = "primary"
            BlueprintIdentifier = "{target_id}"
            BuildableName = "KRWEngine.app"
            BlueprintName = "KRWEngine"
            ReferencedContainer = "container:KRWEngine.xcodeproj">
         </BuildableReference>
      </BuildableProductRunnable>
   </ProfileAction>
   <AnalyzeAction
      buildConfiguration = "Debug">
   </AnalyzeAction>
   <ArchiveAction
      buildConfiguration = "Release"
      revealArchiveInOrganizer = "YES">
   </ArchiveAction>
</Scheme>
'''
with open(os.path.join(scheme_dir, "KRWEngine.xcscheme"), "w",
          encoding="utf-8", newline="\n") as fh:
    fh.write(scheme)

print("wrote", os.path.join(out_dir, "project.pbxproj"), len(lines), "lines; target", target_id)
