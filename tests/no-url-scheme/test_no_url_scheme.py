#!/usr/bin/env python3
"""Cyanide registers no URL scheme: other apps could look for it. Shortcuts and controls still work."""
import pathlib
import plistlib
import re

ROOT = pathlib.Path(__file__).resolve().parents[2]
for p in [ROOT / 'Cyanide/Info.plist', *(ROOT / 'CyanideControls').glob('*.plist')]:
    assert 'CFBundleURLTypes' not in plistlib.loads(p.read_bytes()), p
assert 'INFOPLIST_KEY_CFBundleURLTypes' not in (ROOT / 'Cyanide.xcodeproj/project.pbxproj').read_text()

scene = (ROOT / 'Cyanide/SceneDelegate.m').read_text()
assert 'openURLContexts' not in scene and 'URLContexts' not in scene
assert '+ (void)cy_runLocationURL:(NSURL *)url completion:' in scene

# Every request the actions make is one the app handles.
swift = ''.join(p.read_text() for p in (ROOT / 'CyanideControls').glob('*.swift'))
hosts = set(re.findall(r'runURL\("cyanide://([a-z-]+)', swift))
assert hosts == {'respring', 'reboot', 'carplay', 'location-services'}, hosts
for host in hosts:
    assert f'isEqualToString:@"{host}"]' in scene, host
print('no url scheme ok')
