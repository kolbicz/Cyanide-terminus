#!/usr/bin/env python3
"""Atria Lite's option titles are data in atria.m, which test_chinese.py doesn't
scan: each needs its Chinese translation too."""
import plistlib
import re
from pathlib import Path

BASE = Path(__file__).resolve().parents[2] / "Cyanide"
titles = re.findall(r'at_(?:number|other)\(\w+, @"\w+", @"([^"]+)"', (BASE / "tweaks/atria.m").read_text())
pack = (BASE / "Localization-zh-Hans.plist").read_bytes()
known = max((v for v in plistlib.loads(pack).values() if isinstance(v, dict)), key=len)
missing = [title for title in titles if title not in known]
assert len(titles) > 50 and not missing, missing
print(f"ok: {len(titles)} option titles translated")
