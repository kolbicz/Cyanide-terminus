#!/usr/bin/env python3
"""Hotspot TTL / Hop Limit tool and diagnostics.

Both IPv4 TTL and IPv6 Hop Limit are read/written and verified together, only
on the validated iPhone19,3 / 24A446 profile, with auto-apply opt-in.
"""
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
CY = ROOT / "Cyanide"
S = (CY / "SettingsViewController.m").read_text()
H = (CY / "SettingsViewController.h").read_text()
DIAG_H = (CY / "HotspotDiagnosticsViewController.h").read_text()
DIAG_M = (CY / "HotspotDiagnosticsViewController.m").read_text()
README = (ROOT / "README.md").read_text()


def body(src, head):
    i = src.index(head)
    return src[i:src.index("\n}\n", i)]


assert "extern NSString * const kSettingsHotspotTTL63Enabled;" in H
assert 'NSString * const kSettingsHotspotTTL63Enabled = @"HotspotTTL63Enabled";' in S
assert "kSettingsHotspotTTL63Enabled: @NO," in S  # opt-in
assert "ip_defttl" in S and "ip6_defhlim" in S
assert "0xfffffe000b705e38ULL" in S and "0xfffffe000b7005e8ULL" in S
assert 'strcmp(profile, "iphone19,3-24A446") == 0' in S

profile_guard = body(S, "static BOOL hotspot_profile_supported(void)\n{")
assert "iphone19,3-24A446" in profile_guard
verified = body(S, "static int hotspot_write_both_verified(int32_t target, int32_t *ttl_out, int32_t *hlim_out)\n{")
for needle in ("hotspot_ttl_write(target)", "hotspot_hoplimit_write(target)",
               "hotspot_ttl_read(&ttl)", "hotspot_hoplimit_read(&hlim)",
               "ttl == target && hlim == target"):
    assert needle in verified, needle

# Manual System tool, prompt, diagnostics screen, Launch Options row and run hook.
assert 'custom": @"hotspottll"' in S
assert '[self presentHotspotTTLControls]' in S
assert "HotspotDiagnosticsViewController *vc" in body(S, "- (void)showHotspotTTLPrompt")
assert '"Phone diagnostics"' in S
assert "kSettingsHotspotTTL63Enabled" in S
assert "Auto-apply Hotspot TTL 63" in S
run = body(S, "static void settings_run_actions_internal(")
assert "runHotspotTTL63" in run
assert "hotspot_write_both_verified(63, &ttl, &hlim)" in run
assert "hotspot_profile_supported()" in run

assert "initWithIPv4TTL:" in DIAG_H
assert "hotspot.diagnostics" in DIAG_M
assert "speed.cloudflare.com" in DIAG_M
assert "Hotspot TTL / Hop Limit" in README

print("hotspot ttl ok")
