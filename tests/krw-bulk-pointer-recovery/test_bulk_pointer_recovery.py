#!/usr/bin/env python3
"""Runtime and source checks for bulk global cache pointer recovery (#263, #447)."""
from pathlib import Path
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]
SRC = ROOT / "Cyanide/terminus/sources"
KRW = SRC / "krw"


class BulkPointerRecoveryTests(unittest.TestCase):
    def test_compiled_simulation_harness(self):
        includes = sorted({str(p.parent) for p in SRC.rglob("*.h")})
        cmd = [
            "clang", "-w", "-fobjc-arc", "-include", "objc/runtime.h",
            "-framework", "Foundation", "-framework", "CoreFoundation",
            "-framework", "IOKit",
            *[arg for inc in includes for arg in ("-I", inc)],
            "-I", str(SRC.parent / "third_party/libgrabkernel2/include"),
            "-undefined", "dynamic_lookup",
            str(ROOT / "tests/krw-bulk-pointer-recovery/test_bulk_pointer_recovery.m"),
            str(KRW / "krw_util.m"),
        ]
        with tempfile.TemporaryDirectory() as tmp:
            binary = str(Path(tmp) / "bulk_pointer_recovery")
            subprocess.run(cmd + ["-o", binary], check=True)
            result = subprocess.run([binary], capture_output=True, text=True)
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)

    def test_bulk_source_invariants(self):
        b = (KRW / "krw_bulk.m").read_text()
        self.assertIn("_bulk.restorePending = YES;", b)
        self.assertIn("if (!_bulk.active && !_bulk.restorePending) return YES;", b)
        # Ack redirect happens before ackReady, so partial restore must cover ack too.
        self.assertIn("write64ExactAtAddress:_bulk.ackControl + 0x18", b)
        k = (KRW / "krw.m").read_text()
        self.assertIn("return [self endBulkReadSessionWithError:error];", k)


if __name__ == "__main__":
    unittest.main()
