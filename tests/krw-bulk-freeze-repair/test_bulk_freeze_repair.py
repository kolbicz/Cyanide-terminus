#!/usr/bin/env python3
"""Runtime and source checks for post-freeze primary pointer repair (#291, #311)."""
from pathlib import Path
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]
SRC = ROOT / "Cyanide/terminus/sources"
KRW = SRC / "krw"


class BulkFreezeRepairTests(unittest.TestCase):
    def test_compiled_simulation_harness(self):
        includes = sorted({str(p.parent) for p in SRC.rglob("*.h")})
        cmd = [
            "clang", "-w", "-fobjc-arc", "-include", "objc/runtime.h",
            "-framework", "Foundation", "-framework", "CoreFoundation",
            "-framework", "IOKit",
            *[arg for inc in includes for arg in ("-I", inc)],
            "-I", str(SRC.parent / "third_party/libgrabkernel2/include"),
            "-undefined", "dynamic_lookup",
            str(ROOT / "tests/krw-bulk-freeze-repair/test_bulk_freeze_repair.m"),
            str(KRW / "krw_util.m"),
        ]
        with tempfile.TemporaryDirectory() as tmp:
            binary = str(Path(tmp) / "bulk_freeze_repair")
            subprocess.run(cmd + ["-o", binary], check=True)
            result = subprocess.run([binary], capture_output=True, text=True)
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)

    def test_unconditional_repair_source_invariant(self):
        b = (KRW / "krw_bulk.m").read_text()
        start = b.index('@"KBULK FREEZE_POINTER')
        end = b.index("bulk primary-cache pointer restore failed", start)
        segment = b[start:end]
        self.assertIn("write64ExactAtAddress:primaryPointerField", segment)
        self.assertNotIn("if (pointerAfterFreeze != originalData)", segment)
        self.assertIn("waitForBulkReadDataPointer:originalData", segment)


if __name__ == "__main__":
    unittest.main()
