#!/usr/bin/env python3
"""DuoBar (ported from 34306/DuoBar): iOS 27 availability, one-shot SpringBoard
session lifecycle, 436-unit renderer, STUIStatusBar walker + fallback, and UI wiring."""
import pathlib
import re
import subprocess
import sys
import tempfile
import unittest

ROOT = pathlib.Path(__file__).resolve().parents[2]
CY = ROOT / "Cyanide"


class DuoBarTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.duobar_h = (CY / "tweaks/duobar.h").read_text()
        cls.duobar_m = (CY / "tweaks/duobar.m").read_text()
        cls.avail = (CY / "ios27_availability.m").read_text()
        cls.settings_h = (CY / "SettingsViewController.h").read_text()
        cls.settings_m = (CY / "SettingsViewController.m").read_text()
        cls.catalog = (CY / "installer/PackageCatalog.m").read_text()

    def test_duobar_is_enabled_on_ios27_and_non_persistent(self):
        self.assertNotIn("kSettingsDuoBarEnabled", self.avail)
        self.assertNotIn("SectionDuoBar", self.avail)
        self.assertRegex(
            self.settings_m,
            r"\{\s*kSettingsDuoBarEnabled,\s*\"DuoBar\",\s*NULL,\s*settings_stop_duobar_registered,\s*duobar_forget_remote_state,\s*NULL,\s*NO,\s*NO\s*\}",
        )

    def test_duobar_renderer_and_springboard_hooks(self):
        # Exact 436-unit DuoBarView.m geometry + dedicated overlay UIWindow + permanent item suppression
        self.assertIn("MIN(w, h) / 436.0f", self.duobar_m)
        self.assertIn("151.5f", self.duobar_m)
        self.assertIn("237.0f", self.duobar_m)
        self.assertIn("163.0f", self.duobar_m)
        self.assertIn("{143, 202, 272, 331}", self.duobar_m)
        self.assertIn("{342, 372, 372, 342}", self.duobar_m)
        self.assertIn("Y(60)", self.duobar_m)
        self.assertIn("UIFontWeightBold", self.duobar_m)
        self.assertIn("kCTFontUIFontSystem", self.duobar_m)
        self.assertNotIn('.SFUI-Bold', self.duobar_m)
        self.assertIn("frame.height > ctx->battRect.height", self.duobar_m)
        self.assertIn("duobar_read_notify_lpm", self.duobar_m)
        self.assertIn("DuoBarSafetyTimerCallback", self.duobar_m)
        self.assertIn("duobar_render_png", self.duobar_m)
        self.assertIn("duobar_install_overlay_window", self.duobar_m)
        self.assertIn("initWithData:scale:", self.duobar_m)
        self.assertIn("duobar_suppress_stock_items", self.duobar_m)
        self.assertIn("duobar_restore_stock_item_hooks", self.duobar_m)
        self.assertIn("canEnableDisplayItem:fromData:", self.duobar_m)
        self.assertIn("connectedScenes", self.duobar_m)
        self.assertIn("statusBarForEmbeddedDisplay", self.duobar_m)
        self.assertIn("STUIStatusBar", self.duobar_m)
        self.assertIn("remote_call_run_main_loop(", self.duobar_m)
        self.assertIn("duobar_stop_in_session(void)", self.duobar_m)
        self.assertIn("darkswordDuoBarOverlayWindow", self.duobar_m)
        self.assertIn("duobar_helper_live_tick()", self.duobar_m)
        self.assertIn("duobar_install_native_live_engine", self.duobar_m)
        self.assertIn("duobar_teardown_native_live_engine", self.duobar_m)
        self.assertIn("objc_allocateProtocol", self.duobar_m)
        self.assertIn("kCFRunLoopCommonModes", self.duobar_m)
        self.assertIn("UIDeviceBatteryStateDidChangeNotification", self.duobar_m)
        self.assertIn("NSProcessInfoPowerStateDidChangeNotification", self.duobar_m)
        self.assertIn("kern.boottime", self.duobar_m)
        self.assertIn("InternalBattery", self.duobar_m)

    def test_native_jsc_bridge_runtime_on_macos(self):
        if sys.platform != "darwin":
            return
        src = pathlib.Path(__file__).resolve().parent / "test_duobar_jsc.m"
        with tempfile.TemporaryDirectory() as tmp:
            exe = pathlib.Path(tmp) / "test_duobar_jsc"
            subprocess.run(
                [
                    "clang", "-fobjc-arc", "-Wall", "-Wextra",
                    "-framework", "Foundation",
                    "-framework", "JavaScriptCore",
                    "-framework", "QuartzCore",
                    str(src), "-o", str(exe),
                ],
                check=True,
            )
            res = subprocess.run([str(exe)], capture_output=True, text=True)
            if res.returncode != 0:
                self.fail(f"test_duobar_jsc rc={res.returncode}\nstdout={res.stdout}\nstderr={res.stderr}")
            self.assertIn("PASS: DuoBar native JSC", res.stdout)
        self.assertIn("darkswordDuoBarHiddenViews", self.duobar_m)

    def test_ios27_systemstatus_jsexport_and_fastpath(self):
        self.assertIn("STStatusBarDataWifiEntry", self.duobar_m)
        self.assertIn("STStatusBarDataCellularEntry", self.duobar_m)
        self.assertIn("duobar_format_cellular_badge", self.duobar_m)
        self.assertIn("statusBarForEmbeddedDisplay", self.duobar_m)

    def test_duobar_package_and_settings_wiring(self):
        self.assertIn("SectionDuoBar", self.settings_h)
        self.assertIn("kSettingsDuoBarEnabled", self.settings_h)
        self.assertIn('@"com.darksword.duobar"', self.catalog)
        self.assertIn("duoBar.settingsSection = kSecDuoBar;", self.catalog)
        self.assertIn("duobar_apply_in_session(cfg)", self.settings_m)
        self.assertIn("case SectionDuoBar:    return self.duoBarRows;", self.settings_m)
        self.assertIn("presentDuoBarColorModePicker", self.settings_m)
        self.assertIn("presentDuoBarCustomColorEditor", self.settings_m)


if __name__ == "__main__":
    unittest.main()
