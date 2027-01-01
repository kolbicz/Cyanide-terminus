#!/usr/bin/env python3
"""Runtime checks for socketOptional ANE fallback on clean socket failure."""
from pathlib import Path
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]
SRC = ROOT / "Cyanide/terminus/sources"
KRW = SRC / "krw"
KASLR = SRC / "kaslr"


class SocketFallbackTests(unittest.TestCase):
    def test_harness(self):
        includes = sorted({str(p.parent) for p in SRC.rglob("*.h")})
        with tempfile.TemporaryDirectory() as tmp:
            binary = Path(tmp) / "socket_fallback"
            subprocess.run([
                "clang", "-w", "-fobjc-arc", "-include", "objc/runtime.h",
                "-framework", "Foundation", "-framework", "CoreFoundation",
                "-framework", "IOKit",
                *[a for i in includes for a in ("-I", i)],
                "-I", str(SRC.parent / "third_party/libgrabkernel2/include"),
                "-undefined", "dynamic_lookup",
                str(ROOT / "tests/krw-socket-fallback/test_socket_fallback.m"),
                str(KRW / "target.m"),
                str(KASLR / "kernel_layout.c"),
                str(KRW / "krw_util.m"),
                "-o", str(binary),
            ], check=True)
            r = subprocess.run([str(binary)], capture_output=True, text=True)
            self.assertEqual(r.returncode, 0, r.stdout + r.stderr)


if __name__ == "__main__":
    unittest.main()
