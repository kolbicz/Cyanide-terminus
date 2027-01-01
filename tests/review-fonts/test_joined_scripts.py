#!/usr/bin/env python3
"""Font Overwrite and Arabic (#420), compiled natively from the real font code.

iOS doesn't join letters in its main system font; Arabic comes from
SFArabic.ttf. A replacement with Arabic letters of its own showed each of them
separately. Those letters have to leave its cmap, unless the font it replaces
has them too. The fonts here are synthetic, built in memory.
"""
from pathlib import Path
import importlib.util
import shutil
import subprocess
import tempfile
import unittest

HERE = Path(__file__).resolve().parent
spec = importlib.util.spec_from_file_location("usable", HERE / "test_source_usable.py")
usable = importlib.util.module_from_spec(spec)
spec.loader.exec_module(usable)

HARNESS = r"""
#include "tweaks/font_patcher.m"
static NSData *font(NSData *cmap) { return fp_assemble(@{ @"cmap": cmap, @"head": [NSMutableData dataWithLength:54] }); }
static NSData *table(uint16_t encoding, NSData *sub) {
    NSMutableData *d = [NSMutableData data];
    ap16(d, 0); ap16(d, 1); ap16(d, 3); ap16(d, encoding); ap32(d, 12); [d appendData:sub];
    return d;
}
static NSData *f12(const uint32_t (*g)[3], uint32_t n) {
    NSMutableData *d = [NSMutableData data];
    ap16(d, 12); ap16(d, 0); ap32(d, 16 + n * 12); ap32(d, 0); ap32(d, n);
    for (uint32_t i = 0; i < n; i++) for (int k = 0; k < 3; k++) ap32(d, g[i][k]);
    return table(10, d);
}
// Format 4: A-Z by delta, U+0627-U+062A through the glyph array.
static NSData *f4(void) {
    NSMutableData *d = [NSMutableData data];
    const uint16_t w[] = { 4, 48, 0, 6, 0, 0, 0,  0x5A, 0x62A, 0xFFFF, 0,  0x41, 0x627, 0xFFFF,
                           (uint16_t)(10 - 0x41), 0, 1,  0, 4, 0,  70, 71, 0, 73 };
    for (size_t i = 0; i < sizeof(w) / 2; i++) ap16(d, w[i]);
    return table(1, d);
}
static uint32_t glyph(NSData *f, uint32_t c) {
    NSString *why = nil;
    NSData *m = fp_cmap_groups(fp_tables(f, &why)[@"cmap"]);
    const FPCmapGroup *g = m.bytes;
    for (size_t i = 0; i < m.length / sizeof(*g); i++) if (c >= g[i].first && c <= g[i].last) return g[i].glyph + c - g[i].first;
    return 0;
}
static int bad;
#define CHECK(x) do { if (!(x)) { bad++; printf("FAIL line %d: %s\n", __LINE__, #x); } } while (0)
int main(void) { @autoreleasepool {
    const uint32_t latin[][3] = { { 0x20, 0x17F, 1 } }, arabic[][3] = { { 0x20, 0x7E, 1 }, { 0x600, 0x6FF, 300 } };
    // One group from Hebrew into Arabic, then Devanagari, Thai and presentation forms.
    const uint32_t mixed[][3] = { { 0x20, 0x17F, 5 }, { 0x5D0, 0x64A, 400 }, { 0x900, 0x97F, 600 }, { 0xE01, 0xE3A, 800 },
                                  { 0xFE70, 0xFEFF, 900 }, { 0x1F600, 0x1F610, 1200 } };
    NSData *sf = font(f12(latin, 1)), *sfArabic = font(f12(arabic, 2)), *src = font(f12(mixed, 6));

    NSData *out = fontpatch_without_joined_scripts(sf, src);
    CHECK(out != src);
    CHECK(glyph(out, 'A') == glyph(src, 'A') && glyph(out, 0x17F) == glyph(src, 0x17F));
    CHECK(glyph(out, 0x5D0) == 400 && glyph(out, 0x5FF) == 400 + 0x2F);   // the group is cut, not dropped
    CHECK(!glyph(out, 0x600) && !glyph(out, 0x628) && !glyph(out, 0x64A));
    CHECK(!glyph(out, 0x915) && !glyph(out, 0xFE91));
    CHECK(glyph(out, 0xE01) == 800 && glyph(out, 0xFEFF) == 900 + 0x8F && glyph(out, 0x1F610) == 1216);
    CHECK(fontpatch_without_joined_scripts(sf, out) == out);              // nothing left to do

    // In place of the Arabic font, its letters stay; scripts it lacks still go.
    out = fontpatch_without_joined_scripts(sfArabic, src);
    CHECK(glyph(out, 0x628) == glyph(src, 0x628) && !glyph(out, 0x915));

    NSData *latinOnly = font(f12(latin, 1));
    CHECK(fontpatch_without_joined_scripts(sf, latinOnly) == latinOnly);

    NSData *old = font(f4());
    CHECK(glyph(old, 'A') == 10 && glyph(old, 0x627) == 70 && !glyph(old, 0x629) && glyph(old, 0x62A) == 73);
    out = fontpatch_without_joined_scripts(sf, old);
    CHECK(glyph(out, 'A') == 10 && glyph(out, 'Z') == 35 && !glyph(out, 0x627) && !glyph(out, 0x62A));

    // Damaged or foreign input comes back unchanged.
    const uint32_t backwards[][3] = { { 0x600, 0x6FF, 1 }, { 0x20, 0x7E, 1 } }, huge[][3] = { { 0x20, 0xFFFFFFFF, 1 } };
    NSData *cases[] = { font(f12(backwards, 2)), font(f12(huge, 1)), [@"not a font" dataUsingEncoding:NSUTF8StringEncoding],
                        font([f12(mixed, 6) subdataWithRange:NSMakeRange(0, 40)]), font([f4() subdataWithRange:NSMakeRange(0, 34)]),
                        font([NSData data]) };
    for (size_t i = 0; i < sizeof(cases) / sizeof(cases[0]); i++) CHECK(fontpatch_without_joined_scripts(sf, cases[i]) == cases[i]);
    puts(bad ? "FAIL" : "PASS");
    return bad;
} }
"""


class JoinedScriptsTests(unittest.TestCase):
    def test_letters_ios_cannot_join_are_left_to_their_own_font(self):
        with tempfile.TemporaryDirectory() as tmp:
            tmp = Path(tmp)
            (tmp / "tweaks").mkdir()
            for name in ("font_patcher.m", "font_patcher.h"):
                shutil.copy(usable.TWEAKS / name, tmp / "tweaks" / name)
            (tmp / "LogTextView.h").write_text(usable.LOG_STUB)
            (tmp / "main.m").write_text(HARNESS)
            exe = tmp / "check"
            subprocess.run(["xcrun", "--sdk", "macosx", "clang", "-fobjc-arc", "-fsanitize=address,undefined",
                            "-Wno-nullability-completeness", "-Wno-unused-function", "-I", str(tmp),
                            "-framework", "Foundation", str(tmp / "main.m"), "-o", str(exe)], check=True)
            result = subprocess.run([str(exe)], capture_output=True, text=True)
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
            self.assertIn("PASS", result.stdout)

    def test_applied_before_adapting_and_arabic_font_offered(self):
        apply = (usable.TWEAKS / "font_overwrite.m").read_text()
        self.assertLess(apply.index("fontpatch_without_joined_scripts("), apply.index("fontpatch_needed("))
        self.assertIn("Core/SFArabic.ttf", apply)


if __name__ == "__main__":
    unittest.main()
