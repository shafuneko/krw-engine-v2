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
    'engine_js.m', 'h5gg_engine.m', 'mcp_server.m', 'pm_walk.c', 'hud_stage.c',
    'demo_target.m', 'EngineModel.swift', 'KRWEngineApp.swift', 'HomeView.swift',
    'SettingsView.swift', 'ProcessPickerView.swift', 'Theme.swift',
    'JavaScriptCore.framework', 'AVFoundation.framework',
    'UniformTypeIdentifiers.framework',
]
for f in required:
    if ('path = "%s"' % f) not in s and ('name = "%s"' % f) not in s:
        print('MISSING', f)
for forbidden in ['ContentView.swift', 'EngineModel_old', 'web_shell.m', 'hud_engine.m']:
    if forbidden in s:
        print('FORBIDDEN', forbidden)
for key in ['PRODUCT_BUNDLE_IDENTIFIER = "com.shafuneko.krwengine"',
            'MARKETING_VERSION = "2.0.0"',
            'INFOPLIST_FILE = "app/info.plist"',
            'SWIFT_OBJC_BRIDGING_HEADER = "app/bridging_header.h"']:
    if key not in s:
        print('MISSING SETTING', key)
