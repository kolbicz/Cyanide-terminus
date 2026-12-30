#!/usr/bin/env python3
"""SBCustomizer layout snapshot: save/restore Home Screen pages and the Dock.

The snapshot must stay optional, remember the full ordered page lists and Dock
(including the 5th slot), restore before the normal Dock/arrange work, and only
restore when the layout settings match the snapshot.
"""
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
SETTINGS_H = (ROOT / "Cyanide/SettingsViewController.h").read_text()
SETTINGS_M = (ROOT / "Cyanide/SettingsViewController.m").read_text()
SBC_H = (ROOT / "Cyanide/tweaks/sbcustomizer.h").read_text()
SBC_M = (ROOT / "Cyanide/tweaks/sbcustomizer.m").read_text()


def body(src, head):
    i = src.index(head)
    return src[i:src.index("\n}\n", i)]


# Setting key/default and reset wiring.
assert "extern NSString * const kSettingsSBCRememberLayout;" in SETTINGS_H
assert 'NSString * const kSettingsSBCRememberLayout = @"SBCRememberLayout";' in SETTINGS_M
assert "static const BOOL kSBCDefaultRememberLayout = YES;" in SETTINGS_M
assert "static const BOOL kSBCDefaultArrangePages = NO;" in SETTINGS_M  # preserve upstream default
assert "kSettingsSBCRememberLayout: @(kSBCDefaultRememberLayout)" in SETTINGS_M
assert "[d setBool:kSBCDefaultRememberLayout forKey:kSettingsSBCRememberLayout];" in SETTINGS_M
assert "sbcustomizer_clear_layout_snapshot();" in body(SETTINGS_M, "static void settings_reset_sbc_defaults(void)")
for key in ("RememberLayout",):
    assert SETTINGS_M.count(f"[key isEqualToString:kSettingsSBC{key}]") == 2, key
assert '[d boolForKey:kSettingsSBCRememberLayout]' in body(
    SETTINGS_M, "static bool settings_apply_sbc_from_defaults_locked(")

# Public API and snapshot storage.
assert "void sbcustomizer_clear_layout_snapshot(void);" in SBC_H
assert 'static NSString *const kSBCLayoutSnapshotKey = @"SBCLayoutSnapshot";' in SBC_M
for key in ('@"pages"', '@"dock"', '@"cols"', '@"rows"',
            '@"landscapeCols"', '@"landscapeRows"', '@"firstPageIcons"',
            '@"otherPageIcons"', '@"dockIcons"', '@"arrangePages"',
            '@"autoDockApp"', '@"dockAppBundleID"'):
    assert key in body(SBC_M, "static bool capture_layout_snapshot("), key

capture = body(SBC_M, "static bool capture_layout_snapshot(")
assert "icon_bundle_id(icon)" in capture
assert '[tokens addObject:@""]' in capture  # non-app ordered placeholder
assert "dockView = resolve_dock_list_view(mgr, iconCtrl);" in capture
assert "[defaults setObject:snapshot forKey:kSBCLayoutSnapshotKey];" in capture

match = body(SBC_M, "static bool sbc_snap_config_matches(")
for key in ('@"version"', '@"dockIcons"', '@"cols"', '@"rows"',
            '@"landscapeCols"', '@"landscapeRows"', '@"firstPageIcons"',
            '@"otherPageIcons"', '@"arrangePages"', '@"autoDockApp"',
            '@"dockAppBundleID"'):
    assert key in match, key

restore = body(SBC_M, "static void restore_layout_snapshot(")
for needle in ("sbc_snap_icon_key(icon)",
               "sbc_snap_map_token(",
               "targets[ctx.dockIndex]",
               "sbc_snap_remove(",
               "sbc_snap_insert(",
               "sbc_snap_model_capacity(",
               "grow_model_grid_to_fit("):
    assert needle in restore, needle

# Restore happens after the Dock/grid capacity work and before auto-add/arrange;
# the fresh snapshot is captured only after a successful apply.
apply = body(SBC_M, "bool sbcustomizer_apply_in_session(")
assert apply.index("patch_dock(iconCtrl, dockIcons)") < apply.index("restore_layout_snapshot(iconCtrl")
assert apply.index("patch_homescreen_grid(iconCtrl") < apply.index("restore_layout_snapshot(iconCtrl")
assert apply.index("restore_layout_snapshot(iconCtrl") < apply.index("auto_add_app_to_dock(iconCtrl")
assert apply.index("restore_layout_snapshot(iconCtrl") < apply.index("arrange_homescreen_pages(")
assert apply.index("capture_layout_snapshot(iconCtrl") < apply.index("} while (0);")
assert "ok = dockOK && gridOK && arrangeOK && dockAppOK;" in apply

print("sbc layout snapshot ok")
