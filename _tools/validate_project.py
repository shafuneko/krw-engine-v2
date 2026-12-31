#!/usr/bin/env python3
"""Static sanity checks for the generated Xcode project."""
import re

s = open('KRWEngine.xcodeproj/project.pbxproj', encoding='utf-8').read()
c = re.sub(r'/\*.*?\*/', '', s, flags=re.S)
print('brace', c.count('{'), c.count('}'), 'paren', c.count('('), c.count(')'))
ids = set(re.findall(r'\b([A-Z][0-9A-F]{23})\b', c))
defined = set(re.findall(r'^\t\t([A-Z][0-9A-F]{23})\b', c, flags=re.M))
print('ids', len(ids), 'defined', len(defined), 'undef', sorted(ids - defined))
print('sources', len(re.findall(r'in Sources \*/ = \{isa = PBXBuildFile', s)),
      'resources', len(re.findall(r'in Resources \*/ = \{isa = PBXBuildFile', s)),
      'frameworks', len(re.findall(r'framework in Frameworks \*/ = \{isa = PBXBuildFile', s)))
print('hwx refs', len(re.findall(r'\.hwx', s)))
required = [
    'engine_bridge.m', 'engine_log.m', 'engine_mem.m', 'engine_process.m',
    'kre_kernel_backend.m', 'kre_backend_terminus.m', 'kre_backend_jinsb.m',
    'kre_engine_runtime.m', 'kre_engine_util.m', 'engine_mcp_dispatch.m',
    'proc_util.c', 'engine_js.m', 'h5gg_engine.m', 'mcp_server.m', 'pm_walk.c', 'hud_stage.c',
    'FloatingSystem.h', 'FloatingSystem.m', 'FloatingHUD.h', 'FloatingHUD.m',
    'h5gg-js-doc-ja.js',
    'demo_target.m', 'EngineModel.swift', 'KRWEngineApp.swift', 'HomeView.swift',
    'SettingsView.swift', 'ProcessPickerView.swift', 'Theme.swift',
    'JavaScriptCore.framework', 'AVFoundation.framework',
    'UniformTypeIdentifiers.framework',
]
for f in required:
    if ('path = "%s"' % f) not in s and ('name = "%s"' % f) not in s:
        print('MISSING', f)
for forbidden in ['ContentView.swift', 'EngineModel_old', 'web_shell.m', 'hud_engine.m',
                  'Index.html', 'Index-ja.html', 'Index-en.html', 'jquery.min.js',
                  'initial.js']:
    if forbidden in s:
        print('FORBIDDEN', forbidden)
for key in ['PRODUCT_BUNDLE_IDENTIFIER = "com.shafuneko.krwengine"',
            'MARKETING_VERSION = "3.0.0"',
            'ARCHS = "arm64e"',
            'VALID_ARCHS = "arm64e"',
            '$(SRCROOT)/Floating',
            'INFOPLIST_FILE = "app/info.plist"',
            'SWIFT_OBJC_BRIDGING_HEADER = "app/bridging_header.h"']:
    if key not in s:
        print('MISSING SETTING', key)

# Resolve source/resource file references through the PBXGroup tree and make
# sure every local file exists on disk.
import os

file_paths = {}
for m in re.finditer(r'\t\t([F][0-9A-F]{23})[^=]*= \{isa = PBXFileReference;(.*?)\};', c, flags=re.S):
    fid, body = m.group(1), m.group(2)
    pm = re.search(r'path = "([^"]+)";', body)
    tm = re.search(r'sourceTree = "([^"]+)";', body)
    if pm and tm:
        file_paths[fid] = (pm.group(1), tm.group(1))

group_blocks = {}
for m in re.finditer(r'\t\t([G][0-9A-F]{23})[^=]*= \{(.*?)\n\t\t\};', c, flags=re.S):
    gid, body = m.group(1), m.group(2)
    p = re.search(r'path = "([^"]+)";', body)
    ch = re.search(r'children = \((.*?)\);', body, flags=re.S)
    children = re.findall(r'([FG][0-9A-F]{23})', ch.group(1)) if ch else []
    group_blocks[gid] = (p.group(1) if p else "", children)

main = re.search(r'mainGroup = ([G][0-9A-F]{23})', c)
missing_on_disk = []


def walk_group(gid, prefix):
    path, children = group_blocks.get(gid, ("", []))
    base = os.path.join(prefix, path) if path else prefix
    for cid in children:
        if cid in group_blocks:
            walk_group(cid, base)
        elif cid in file_paths:
            fpath, tree = file_paths[cid]
            if tree == "<group>":
                resolved = os.path.join(base, fpath)
                if not os.path.exists(resolved):
                    missing_on_disk.append(resolved)


if main:
    walk_group(main.group(1), "")
print('missing_on_disk', missing_on_disk)
