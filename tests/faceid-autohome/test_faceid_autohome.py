#!/usr/bin/env python3
"""Face ID Auto-Home: one native SpringBoard method swap, no timers/polling.

The package is opt-in, keeps the existing FastLockX Lite package in place, and
restores the saved original IMP for the current boot.
"""
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
CY = ROOT / "Cyanide"
FAH = (CY / "tweaks/faceid_autohome.m").read_text()
SETTINGS_H = (CY / "SettingsViewController.h").read_text()
SETTINGS_M = (CY / "SettingsViewController.m").read_text()
CATALOG = (CY / "installer/PackageCatalog.m").read_text()
README = (ROOT / "README.md").read_text()


def body(src, head):
    i = src.index(head)
    return src[i:src.index("\n}\n", i)]


assert "SBPearlUnlockTrigger" in FAH
assert '"bioUnlock"' in FAH
assert '"NSProxy"' in FAH and '"isProxy"' in FAH
assert '"method_setImplementation"' in FAH
assert "kern.boottime" in FAH
assert "kFAHOriginalImpBootKey" in FAH
assert "fah_clear_saved_original_imp()" in FAH
assert "NSTimer" not in FAH and "dispatch_after" not in FAH and "usleep" not in FAH
assert "bool faceidautohome_apply_in_session(void)" in FAH
assert "bool faceidautohome_stop_in_session(void)" in FAH
assert "void faceidautohome_forget_remote_state(void)" in FAH

# Settings/package wiring, opt-in default, cleanup/live apply/UI restore.
assert "extern NSString * const kSettingsFaceIDAutoHomeEnabled;" in SETTINGS_H
assert "SectionFaceIDAutoHome" in SETTINGS_H
assert 'NSString * const kSettingsFaceIDAutoHomeEnabled = @"FaceIDAutoHomeEnabled";' in SETTINGS_M
assert "kSettingsFaceIDAutoHomeEnabled: @NO," in SETTINGS_M
assert "settings_stop_faceid_autohome_registered" in SETTINGS_M
assert "faceidautohome_apply_in_session()" in SETTINGS_M
assert "faceidautohome_stop_in_session()" in SETTINGS_M
assert "faceidautohome_forget_remote_state()" in SETTINGS_M
assert '"faceidautohome-restore"' in SETTINGS_M

oneshot = SETTINGS_M[SETTINGS_M.index("static NSSet<NSString *> *settings_springboard_oneshot_keys(void)"):]
oneshot = oneshot[:oneshot.index("};\n")]
assert "kSettingsFaceIDAutoHomeEnabled" in oneshot

assert "Face ID Auto-Home" in CATALOG
assert 'com.darksword.faceid-autohome' in CATALOG
assert 'com.darksword.fastlockx-lite' in CATALOG  # existing package remains
assert "faceIDAutoHome," in CATALOG
assert "Face ID Auto-Home" in README

print("faceid autohome ok")
