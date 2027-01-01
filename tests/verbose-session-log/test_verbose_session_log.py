#!/usr/bin/env python3
"""Verbose-only call traces must not leak when the Settings switch is off.

log_verbose_enabled() is the always-on low-level log-sink flag, not the user
setting. PowerCuff, CarPlay, kutils, and the SpringBoard session opener must all
use the RemoteCall verbose getter so the normal filtered session logger runs.
"""
import pathlib
import subprocess
import tempfile
import unittest

ROOT = pathlib.Path(__file__).resolve().parents[2]


def cut_fn(src, signature):
    i = src.index(signature)
    j = src.index("\n}\n", i) + 3
    return src[i:j]


class VerboseSessionLogTests(unittest.TestCase):
    def test_tweak_and_diagnostic_callers_use_user_setting(self):
        for rel in ("Cyanide/tweaks/powercuff.m", "Cyanide/tweaks/carplay_siri.m",
                    "Cyanide/kexploit/kutils.m"):
            text = (ROOT / rel).read_text()
            code = "\n".join(line.split("//", 1)[0]
                             for line in text.splitlines())
            self.assertNotIn("log_verbose_enabled()", code, rel)
            self.assertIn("remote_call_verbose_enabled()", code, rel)
        settings = (ROOT / "Cyanide/SettingsViewController.m").read_text()
        self.assertIn("const bool verboseDuo = remote_call_verbose_enabled();",
                      settings)

    def test_public_getter_tracks_setter(self):
        header = (ROOT / "Cyanide/TaskRop/RemoteCall.h").read_text()
        source = (ROOT / "Cyanide/TaskRop/RemoteCall.m").read_text()
        self.assertIn("bool remote_call_verbose_enabled(void);", header)
        self.assertIn("bool remote_call_verbose_enabled(void)", source)

        harness = (
            "#include <stdatomic.h>\n"
            "#include <stdbool.h>\n"
            "#include <stdio.h>\n"
            "#include <stdlib.h>\n"
            "#include <string.h>\n"
            "static _Atomic int g_rc_verbose = -1;\n"
            + cut_fn(source, "void remote_call_set_verbose(bool on)\n{") + "\n"
            + cut_fn(source, "static bool remote_call_verbose_logging(void)\n{") + "\n"
            + cut_fn(source, "bool remote_call_verbose_enabled(void)\n{") + "\n"
            + r"""
int main(void) {
    remote_call_set_verbose(false);
    if (remote_call_verbose_enabled()) return 1;
    remote_call_set_verbose(true);
    if (!remote_call_verbose_enabled()) return 2;
    printf("verbose getter tracks setter\n");
    return 0;
}
"""
        )
        with tempfile.TemporaryDirectory() as tmp:
            src = pathlib.Path(tmp, "harness.c")
            exe = pathlib.Path(tmp, "harness")
            src.write_text(harness)
            subprocess.run(["clang", "-w", "-std=c11", str(src), "-o", str(exe)],
                           check=True)
            r = subprocess.run([str(exe)], capture_output=True, text=True,
                               timeout=20)
            self.assertEqual(r.returncode, 0, r.stdout + r.stderr)
            self.assertIn("verbose getter tracks setter", r.stdout)


if __name__ == "__main__":
    unittest.main()
