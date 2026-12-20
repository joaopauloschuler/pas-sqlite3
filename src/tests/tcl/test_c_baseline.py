"""Regression tests for c_baseline.py. Run with python3 -B from this directory."""

import argparse
from contextlib import redirect_stdout
from io import StringIO
import os
from pathlib import Path
import select
from tempfile import TemporaryDirectory
import unittest

import c_baseline as baseline


class BaselineTests(unittest.TestCase):
    def test_summary(self):
        success = b"0 errors out of 26 tests on Linux\n"
        self.assertEqual(baseline.classify([success], 0), ("PASS", 25, ""))
        empty = b"0 errors out of 1 tests on Linux\n"
        self.assertEqual(baseline.classify([empty], 0), ("SKIP", 0, "no-checks"))
        self.assertEqual(baseline.classify([], 0), ("SKIP", 0, "no-summary"))
        for line, rc in [(success, 1), (success, None), (b"Error: failed\n", 0),
                         (b"! name expected: [123]\n", 0), (b"1 errors out of 2 tests\n", 0)]:
            with self.subTest(line=line, rc=rc):
                self.assertEqual(baseline.classify([line], rc)[0], "FAIL")

    def test_timeout_cleans_up_descendants(self):
        # A surviving sleep would keep the output pipe open after the shell dies.
        r, w = os.pipe()
        with TemporaryDirectory() as work, os.fdopen(r, "rb") as reader:
            with os.fdopen(w, "wb") as writer:
                cmd = ["sh", "-c", "sleep 10 & echo started; wait"]
                self.assertIsNone(baseline.invoke(cmd, work, writer, 1000))
            self.assertEqual(reader.readline(), b"started\n")
            self.assertTrue(select.select([reader], [], [], 2)[0])

    def test_compare(self):
        with TemporaryDirectory() as work:
            manifest = Path(work) / "manifest"
            args = argparse.Namespace(c_log=Path(work) / "c", pas_log=Path(work) / "pas")
            paths = ["../sqlite3/test/" + name + ".test" for name in ("alias", "affinity2", "all")]
            a, b, suite = paths
            manifest.write_text("".join(f"tcl-feature\t{x}\n" for x in paths))
            selected = baseline.inventory(manifest)
            args.c_log.write_text(f"PASS {b} 25 3\nSKIP {a} 0 1 no-summary\n"
                                  f"INCOMPARABLE {suite} 0 0 suite\n")
            matching = f"SKIP {a} 0 1\nPASS {b} 25 30\nSKIP {suite} 0 1\n"
            args.pas_log.write_text(matching)
            with redirect_stdout(StringIO()):
                self.assertEqual(baseline.compare(args, selected), 0)
            args.pas_log.write_text(f"FAIL {a} 0 5\nPASS {b} 26 1\nSKIP {suite} 0 1\n")
            with redirect_stdout(StringIO()) as output:
                self.assertEqual(baseline.compare(args, selected), 1)
            for kind in ("OUTCOME", "COUNT", "INCOMPARABLE"):
                self.assertIn(f"{kind}=1", output.getvalue())
            for rows in ("", matching + matching, matching.replace("25", "0")):
                args.pas_log.write_text(rows)
                with self.assertRaises(ValueError):
                    baseline.compare(args, selected)


if __name__ == "__main__":
    unittest.main()
