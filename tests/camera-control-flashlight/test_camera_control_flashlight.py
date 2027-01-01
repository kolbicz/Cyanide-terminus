#!/usr/bin/env python3
"""Camera Control flashlight: wiring plus the owned-owner rollback probe."""
import pathlib
import subprocess

ROOT = pathlib.Path(__file__).resolve().parents[2]
CY = ROOT / "Cyanide"
S = (CY / "SettingsViewController.m").read_text()
H = (CY / "SettingsViewController.h").read_text()
CATALOG = (CY / "installer/PackageCatalog.m").read_text()
README = (ROOT / "README.md").read_text()
LICENSES = (CY / "docs/LicensesViewController.m").read_text()

key = "kSettingsCameraControlFlashlightEnabled"
for line in [
    f"extern NSString * const {key};",
    "SectionCameraControlFlashlight,",
    f'{key} = @"CameraControlFlashlightEnabled"',
    f"{key}: @NO,",
    f'{{ {key}, "Camera Control Flashlight", NULL, settings_stop_camera_control_flashlight_registered, camera_control_flashlight_forget_remote_state, NULL, NO, NO }}',
    "BOOL runCameraControlFlashlight =",
    "if (runCameraControlFlashlight) total++;",
    "|| runCameraControlFlashlight ||",
    'if (runCameraControlFlashlight) [enabledTweaks addObject:@"camera-control-flashlight"];',
    "bool ok = supported &&",
    "settings_apply_camera_control_flashlight(d);",
    "if (runCameraControlFlashlight) {",
    "case SectionCameraControlFlashlight: return self.cameraControlFlashlightRows;",
    'if ([key isEqualToString:kSettingsCameraControlFlashlightEnabled]) {',
]:
    assert line in S or line in H, line

oneshot = S.split("static NSSet<NSString *> *settings_springboard_oneshot_keys(void)", 1)[1]
oneshot = oneshot.split("static dispatch_once_t once;", 1)[1]
assert key in oneshot

assert CATALOG.count('initWithIdentifier:@"com.elixss.camera-control-flashlight"') == 1
assert CATALOG.count("enabledKey:" + key) == 1
assert "            cameraControlFlashlight,\n" in CATALOG
assert "cameraControlFlashlight.settingsSection = kSecCameraControlFlashlight;" in CATALOG
assert "camera_control_flashlight_supported_device()" in CATALOG
assert "Camera Control Flashlight" in README
assert "CameraTorch + SmoothEnabler" in LICENSES

header = (CY / "tweaks/camera_control_flashlight.h").read_text()
m = (CY / "tweaks/camera_control_flashlight.m").read_text()
assert "SPDX-License-Identifier: GPL-3.0-only" in header
assert "SPDX-License-Identifier: GPL-3.0-only" in m
assert 'strcmp(machine, "iPhone18,2")' in m and 'strcmp(build, "24B156")' in m
assert "ct_remove_owned" in m and "flashlightActivityElementRequestsTogglingFlashlight:" in m
assert "addObserver:selector:name:object:" in m
assert (CY / "tweaks/NOTICE-CameraMotion.md").exists()

probe = subprocess.run(
    ["bash", str(ROOT / "tests/camera-control-flashlight/run-host-probe.sh")],
    check=True, capture_output=True, text=True,
)
for line in (
    "timing_and_stop=PASS calls=120",
    "foreign_owner=PASS",
    "foreign_takeover_stop=PASS",
    "failure_points=120/120",
    "lost_reply_points=8/8",
):
    assert line in probe.stdout, line

print("camera control flashlight ok")
