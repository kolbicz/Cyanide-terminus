#!/usr/bin/env python3
"""Tests for generic ANE code-57 direct-load to compiler-clone fallback."""
from pathlib import Path
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]
SRC = ROOT / "Cyanide/terminus/sources"
KRW = SRC / "krw"


class Code57CloneTests(unittest.TestCase):
    def test_harness(self):
        includes = [str(KRW)]
        with tempfile.TemporaryDirectory() as tmp:
            binary = Path(tmp) / "code57"
            subprocess.run([
                "clang", "-w", "-fobjc-arc", "-framework", "Foundation",
                *[a for i in includes for a in ("-I", i)],
                str(ROOT / "tests/krw-code57-clone/test_code57_clone.m"),
                "-o", str(binary),
            ], check=True)
            r = subprocess.run([str(binary)], capture_output=True, text=True)
            self.assertEqual(r.returncode, 0, r.stdout + r.stderr)

    def test_source_guards(self):
        t = (KRW / "transport.m").read_text()
        self.assertIn("KRWIsCode57Refusal(result.loadError) &&\n                !KRWIsUnkeyedPostStoreReject(result.loadError)", t)
        self.assertIn("!_code57CloneFallbackTried", t)


if __name__ == "__main__":
    unittest.main()
