#!/usr/bin/env python3
"""Subtype 6 redirect uses two-map zero carrier; legacy stays native 1-map."""
import subprocess
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
KRW = ROOT / "Cyanide/terminus/sources/krw"
KASLR = ROOT / "Cyanide/terminus/sources/kaslr"

HARNESS = r'''
#include <stdio.h>
#include <string.h>
#include <sys/sysctl.h>

static const char *gBuild = "24A446";
static int fake_sysctlbyname(const char *name, void *out, size_t *size,
                             void *newp, size_t newlen) {
    (void)newp; (void)newlen;
    const char *v = strcmp(name, "hw.machine") == 0 ? "iPhone15,2" :
                    strcmp(name, "kern.osversion") == 0 ? gBuild : NULL;
    if (!v) return -1;
    size_t need = strlen(v) + 1;
    if (out) { if (*size < need) return -1; memcpy(out, v, need); }
    *size = need;
    return 0;
}
#define sysctlbyname fake_sysctlbyname
#include "target.m"

int main(void) {
    int bad = 0;
    for (int redirect = 0; redirect <= 1; redirect++) {
        KRWKernelLayout l;
        memset(&l, 0, sizeof(l));
        l.staticKernelBase = 0xfffffff00700c000ULL;
        l.imageSize = 0x5000000;
        l.aneGeneration = KRWANEGenerationH11;
        l.scratchBase = l.staticKernelBase + 0x3d00000; l.scratchSize = 0x3000;
        l.traceRingBase = l.staticKernelBase + 0x3800000;
        l.traceRingCounter = l.traceRingBase + 0x18000;
        l.hostVMInfo64ControlBase = l.staticKernelBase + 0x3c00000;
        l.hostVMInfo64DataBase = l.staticKernelBase + 0x3c10000;
        l.hostVMInfo64Size = 0x1a0;
        l.bulkReadControlBase = l.hostVMInfo64ControlBase + 0xf0;
        l.bulkReadDataBase = l.staticKernelBase + 0x3c20000;
        l.bulkReadAckControlBase = l.hostVMInfo64ControlBase + 0x28;
        l.bulkReadAckDataBase = l.staticKernelBase + 0x3c30000;
        l.socketPIDHashDescriptor = l.staticKernelBase + 0x3e00000;
        l.socketApertureCountPointer = l.staticKernelBase + 0x3e01000;
        l.socketApertureTablePointer = l.staticKernelBase + 0x3e02000;
        l.socketDebug = l.staticKernelBase + 0x3e03000;
        if (redirect) {
            l.readPostObjectLinkOffset = 0x2710;
            l.readSinkLowPlane = 237; l.readSinkHighPlane = 238;
            l.writeLowPlane = 93; l.writeHighPlane = 94;
        } else {
            l.readSinkLowPlane = 235; l.readSinkHighPlane = 236;
            l.writeLowPlane = 91; l.writeHighPlane = 92;
        }
        KRWTarget t; NSString *err = nil;
        if (!KRWTargetConfigure(&l, 6, &t, &err)) {
            printf("FAIL configure: %s\n", err.UTF8String); bad++;
            continue;
        }
        if (redirect) {
            int ok = t.zeroMapCount == 2 && t.transientZeroWrite &&
                !t.acceptsCompletedLoad &&
                strcmp(t.zeroTemplate, "zero_h18_template") == 0 &&
                strcmp(t.readTemplate, "read_s6_template") == 0 &&
                t.exactCallerProcedureLowPlane == 163;
            printf("%s subtype 6 redirect uses 2-map kZeroRedirect\n", ok ? "ok" : "FAIL");
            bad += !ok;
        } else {
            int ok = t.zeroMapCount == 1 && t.transientZeroWrite &&
                strcmp(t.zeroTemplate, "zero_template") == 0;
            printf("%s subtype 6 legacy keeps 1-map generic zero\n", ok ? "ok" : "FAIL");
            bad += !ok;
        }
    }
    return bad ? 1 : 0;
}
'''


class Subtype6ZeroTests(unittest.TestCase):
    def test_harness(self):
        includes = [str(KRW), str(KASLR)]
        with tempfile.TemporaryDirectory() as tmp:
            src = Path(tmp) / "t.m"
            src.write_text(HARNESS)
            binp = Path(tmp) / "t"
            subprocess.run([
                "clang", "-w", "-fobjc-arc", "-framework", "Foundation",
                *[a for i in includes for a in ("-I", i)],
                str(src), str(KASLR / "kernel_layout.c"),
                "-o", str(binp),
            ], check=True)
            r = subprocess.run([str(binp)], capture_output=True, text=True)
            self.assertEqual(r.returncode, 0, r.stdout + r.stderr)


if __name__ == "__main__":
    unittest.main()
