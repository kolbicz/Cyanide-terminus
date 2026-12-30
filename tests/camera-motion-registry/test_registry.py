#!/usr/bin/env python3
"""Check every one-shot Installer/Settings registration for the two ports."""

from pathlib import Path

ROOT = Path(__file__).resolve().parents[2] / "Cyanide"
settings = (ROOT / "SettingsViewController.m").read_text()
header = (ROOT / "SettingsViewController.h").read_text()
catalog = (ROOT / "installer/PackageCatalog.m").read_text()


def registered(key: str, section: str, package_id: str, apply: str, stop: str) -> None:
    assert f"extern NSString * const {key};" in header
    assert f"{section}," in header
    assert catalog.count(f'initWithIdentifier:@"{package_id}"') == 1
    assert catalog.count(f"enabledKey:{key}") == 1
    assert f"{key}: @NO" in settings  # opt in on first install
    assert f"{{ {key}," in settings  # cleanup registry
    assert f"case {section}: return self." in settings
    assert f"@({section})" in settings
    assert f"{apply}(" in settings
    assert f"{stop}(" in settings
    assert f"settings_mark_tweak_applied({key}," in settings


registered(
    "kSettingsCameraControlFlashlightEnabled",
    "SectionCameraControlFlashlight",
    "com.elixss.camera-control-flashlight",
    "camera_control_flashlight_apply_in_session",
    "camera_control_flashlight_stop_in_session",
)
registered(
    "kSettingsElixssForce120HzEnabled",
    "SectionForce120Hz",
    "com.elixss.force120hz-24b156",
    "force120hz_apply_in_session",
    "force120hz_stop_in_session",
)

oneshot = settings.split("static NSSet<NSString *> *settings_springboard_oneshot_keys(void)", 1)[1]
oneshot = oneshot.split("static BOOL settings_key_is_springboard_oneshot", 1)[0]
for key in ("kSettingsCameraControlFlashlightEnabled", "kSettingsElixssForce120HzEnabled"):
    assert key in oneshot

assert 'kSettingsElixssForce120HzEnabled = @"ElixssForce120Hz24B156Enabled"' in settings
assert 'kSettingsElixssForce120HzIncludeSpringBoard = @"ElixssForce120Hz24B156IncludeSpringBoard"' in settings
assert "Force120HzApps |" in settings
assert "Force120HzSpringBoard" in settings
assert "runCameraControlFlashlight || runForce120Hz" in settings
assert "if (runCameraControlFlashlight) total++;" in settings
assert "if (runForce120Hz) total++;" in settings
assert "camera_control_flashlight_supported_device()" in catalog
assert "force120hz_supported()" in catalog

# Beta 7 permits one process connection per run. A scoped CarPlay/Powercuff
# run must suppress both new SpringBoard tweaks before needsSpringBoardWork is
# computed, even when a pending refresh initially widened the run scope.
one_connection = settings.split("BOOL dedicatedOtherTarget = oneConnection &&", 1)[1]
assert "!dedicatedOtherTarget &&" in one_connection.split("BOOL springBoardPendingOnly =", 1)[0]
one_connection = one_connection.split("BOOL needsSpringBoardWork =", 1)[0]
assert "runCameraControlFlashlight = NO;" in one_connection
assert "runForce120Hz = NO;" in one_connection

print("camera and motion registry ok")
