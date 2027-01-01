#!/usr/bin/env python3
"""Keep the public summary path independent of session and live log contents."""
import pathlib

ROOT = pathlib.Path(__file__).resolve().parents[2]
source = (ROOT / "Cyanide/SettingsViewController.m").read_text()

choice = source.split("- (void)chooseDiagnosticShareFrom:", 1)[1].split(
    "\n- (void)openShareLog\n", 1
)[0]
summary, full = choice.split("UIAlertActionStyleDestructive", 1)

assert "initWithActivityItems:@[summary]" in summary
assert "appVersion, iosVersion, machine" in summary
assert "settings_app_version_string" in summary
assert "UIDevice currentDevice" in summary
for token in (
    "log_most_recent_session_path",
    "log_live_flush",
    "NSFileManager",
    "fileURLWithPath",
    "openShareLog",
    "openShareLiveLogFrom",
    "log_share(self",
):
    assert token not in summary, token

assert "[self openShareLiveLogFrom:sourceView]" in full
assert "[self openShareLog]" in full
assert "UIAlertActionStyleCancel" in full
assert "Share Summary Only" in choice and "Include Full Log" in choice
assert "[self chooseDiagnosticShareFrom:cell live:(indexPath.row == 5)]" in source

print("share summary privacy ok")
