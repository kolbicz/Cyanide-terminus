"""Keep both public summary paths independent of session and live log contents."""
from pathlib import Path

source = (Path(__file__).resolve().parents[2] / "Cyanide/SettingsViewController.m").read_text()
choice = source.split("- (void)chooseDiagnosticShareFrom:", 1)[1].split(
    "- (void)openShareLogWithSummary:", 1
)[0]
summary, full = choice.split("UIAlertActionStyleDestructive", 1)
assert "initWithActivityItems:@[summary]" in summary
assert "appVersion, iosVersion, machine" in summary
for token in ("log_most_recent_session_path", "log_live_flush", "NSFileManager",
              "fileURLWithPath", "openShareLog", "openShareLiveLog"):
    assert token not in summary, token
assert "[self openShareLiveLogFrom:sourceView]" in full
assert "[self openShareLogWithSummary:summary]" in full
assert "UIAlertActionStyleCancel handler:nil" in full
assert "[self chooseDiagnosticShareFrom:cell live:(indexPath.row == 5)]" in source
