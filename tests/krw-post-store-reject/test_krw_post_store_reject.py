#!/usr/bin/env python3
"""Regression tests for unkeyed ANE 0x10004 post-store reject handling (#447)."""
from pathlib import Path
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]
SRC = ROOT / "Cyanide/terminus/sources"
KRW = SRC / "krw"


class PostStoreRejectTests(unittest.TestCase):
    def test_compiled_runtime_harness(self):
        includes = sorted({str(p.parent) for p in SRC.rglob("*.h")})
        cmd = [
            "clang", "-w", "-fobjc-arc", "-include", "objc/runtime.h",
            "-framework", "Foundation", "-framework", "CoreFoundation",
            "-framework", "IOKit",
            *[arg for inc in includes for arg in ("-I", inc)],
            "-I", str(SRC.parent / "third_party/libgrabkernel2/include"),
            "-undefined", "dynamic_lookup",
            str(ROOT / "tests/krw-post-store-reject/test_post_store_reject.m"),
            str(KRW / "transport.m"),
            str(KRW / "krw_util.m"),
        ]
        with tempfile.TemporaryDirectory() as tmp:
            binary = str(Path(tmp) / "post_store_reject")
            subprocess.run(cmd + ["-o", binary], check=True)
            result = subprocess.run([binary], capture_output=True, text=True)
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)

    def test_transport_breaks_retries_and_skips_clone_double_store(self):
        t = (KRW / "transport.m").read_text()
        # Clone loop and direct loop both break on the unkeyed reject before sleeping.
        self.assertGreaterEqual(
            t.count("KRWIsUnkeyedPostStoreReject(loadError) ||"), 2)
        # Direct-first clone fallback must not re-run a completed mapped store.
        self.assertIn("!KRWIsUnkeyedPostStoreReject(result.loadError))", t)


if __name__ == "__main__":
    unittest.main()
