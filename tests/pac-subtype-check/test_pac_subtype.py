#!/usr/bin/env python3
"""Compiled checks for is_pac_supported() arm64e.x1 and CPU_SUBTYPE_MASK handling."""
import pathlib
import re
import subprocess
import tempfile
import unittest

ROOT = pathlib.Path(__file__).resolve().parents[2]
SRC = ROOT / "Cyanide/kexploit/offsets.m"


class PacSubtypeTests(unittest.TestCase):
    def test_is_pac_supported(self):
        text = SRC.read_text()
        m = re.search(r'\bbool\s+is_pac_supported\s*\([^)]*\)\s*\{', text)
        self.assertIsNotNone(m)
        start = m.start()
        depth = 0
        end = None
        for i in range(text.index('{', start), len(text)):
            if text[i] == '{':
                depth += 1
            elif text[i] == '}':
                depth -= 1
                if depth == 0:
                    end = i + 1
                    break
        self.assertIsNotNone(end)
        func_src = text[start:end]
        self.assertIn('gIsPACSupported = is_pac_supported();', text)

        harness = r'''
#include <stdio.h>
#include <stdbool.h>
#include <stdint.h>
#include <string.h>
#include <sys/sysctl.h>
#include <mach/machine.h>

static cpu_subtype_t fake_subtype = 0;
static int fake_sysctl_rc = 0;
static int fake_sysctl(const char *name, void *out, size_t *size,
                       void *newp, size_t newlen) {
    (void)newp; (void)newlen;
    if (strcmp(name, "hw.cpusubtype") != 0 || !out) return -1;
    if (*size < sizeof(cpu_subtype_t)) return -1;
    memcpy(out, &fake_subtype, sizeof(fake_subtype));
    *size = sizeof(cpu_subtype_t);
    return fake_sysctl_rc;
}
#define sysctlbyname fake_sysctl

''' + func_src + r'''

static int failures = 0;
static void expect(cpu_subtype_t v, bool want, const char *label) {
    fake_subtype = v;
    fake_sysctl_rc = 0;
    bool got = is_pac_supported();
    if (got != want) {
        printf("FAIL %s: got %d want %d (v=%#x)\n", label, got, want, v);
        failures++;
    } else {
        printf("ok   %s\n", label);
    }
}

int main(void) {
    expect(CPU_SUBTYPE_ARM64E, true, "ARM64E (2)");
    expect(CPU_SUBTYPE_ARM64E | 0x01000000, true, "ARM64E with ABI flag 0x01000000");
    expect(CPU_SUBTYPE_ARM64E | 0x02000000, true, "ARM64E with ABI flag 0x02000000");
    expect(CPU_SUBTYPE_ARM64E | CPU_SUBTYPE_MASK, true, "ARM64E with full mask flags");
    expect(12, true, "ARM64E_X1 (12)");
    expect(12 | 0x01000000, true, "ARM64E_X1 with ABI flag");
    expect(12 | CPU_SUBTYPE_MASK, true, "ARM64E_X1 with full mask flags");
    expect(1, false, "plain ARM64 v8.1 (1) has no PAC");
    expect(1 | 0x01000000, false, "ARM64 v8.1 (1) with flags still no PAC");
    expect(11, false, "subtype 11 not arm64e");
    expect(13, false, "subtype 13 not arm64e.x1");
    expect(0, false, "zero subtype");
    fake_subtype = CPU_SUBTYPE_ARM64E;
    fake_sysctl_rc = -1;
    if (is_pac_supported()) {
        printf("FAIL sysctl failure must return false\n");
        failures++;
    } else {
        printf("ok   sysctl failure returns false\n");
    }
    if (failures) { printf("%d PAC checks failed\n", failures); return 1; }
    puts("is_pac_supported subtype checks passed");
    return 0;
}
'''
        with tempfile.TemporaryDirectory() as tmp:
            cfile = pathlib.Path(tmp) / "pac.c"
            cfile.write_text(harness)
            exe = pathlib.Path(tmp) / "pac"
            subprocess.run(["clang", "-Wall", "-Werror", str(cfile), "-o", str(exe)],
                           check=True)
            r = subprocess.run([str(exe)], capture_output=True, text=True)
            self.assertEqual(r.returncode, 0, r.stdout + r.stderr)


if __name__ == "__main__":
    unittest.main()
