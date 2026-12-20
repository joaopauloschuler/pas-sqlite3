"""Shell input regressions. Run python3 src/tests/test_shell_paste.py after building the CLI."""

import fcntl
import os
from pathlib import Path
import pty
import select
import struct
import subprocess
from tempfile import TemporaryDirectory
import termios
import time
import unittest


ROOT = Path(__file__).resolve().parents[2]
UPSTREAM = Path(os.environ.get("UPSTREAM_SQLITE3", ROOT.parent / "sqlite3/sqlite3")).resolve()
PASCAL = ROOT / "bin/passqlite3"


def shell_env(work):
    return dict(os.environ, HOME=work, TERM="dumb", INPUTRC=os.devnull,
                SQLITE_HISTORY=work + "/history", PASSQLITE_HISTORY=work + "/history")


class ShellPasteTest(unittest.TestCase):
    def session(self, shell, newline=None):
        master, slave = pty.openpty()
        transcript = bytearray()

        def wait_for(marker):
            deadline = time.monotonic() + 3
            while not transcript.endswith(marker):
                left = deadline - time.monotonic()
                if left <= 0 or not select.select([master], [], [], left)[0]:
                    self.fail(f"{shell} timed out waiting for {marker!r}, got {transcript!r}")
                transcript.extend(os.read(master, 4096))

        try:
            fcntl.ioctl(slave, termios.TIOCSWINSZ, struct.pack("HHHH", 24, 72, 0, 0))
            original = termios.tcgetattr(slave)
            with TemporaryDirectory() as work:
                proc = subprocess.Popen([shell, "-noinit", ":memory:"], env=shell_env(work), cwd=work,
                                        stdin=slave, stdout=slave, stderr=slave)
                try:
                    wait_for(b"sqlite> ")
                    if newline is None:
                        os.write(master, b"\x04")
                    else:
                        # Queue the entire paste before the editor returns the first line.
                        paste = newline.join([b"-- comment", b".mode list", b"SELECT 6 *", b"7;", b""])
                        self.assertEqual(os.write(master, paste), len(paste))
                        wait_for(b"\r\n42\r\nsqlite> ")
                        os.write(master, b".quit" + newline)
                        wait_for(b".quit\r\n")
                    self.assertEqual(proc.wait(timeout=3), 0)
                    # Collect all remaining output, including any extra EOF newlines.
                    while select.select([master], [], [], 0)[0]:
                        transcript.extend(os.read(master, 4096))
                    self.assertEqual(termios.tcgetattr(slave), original)
                    return transcript
                finally:
                    if proc.poll() is None:
                        proc.kill()
                        proc.wait()
        finally:
            os.close(slave)
            os.close(master)

    def test_multiline_paste(self):
        for newline in (b"\n", b"\r"):
            with self.subTest(newline=newline):
                expected = self.session(UPSTREAM, newline)
                self.assertEqual(self.session(PASCAL, newline), expected)

    def test_ctrl_d_at_empty_prompt(self):
        expected = self.session(UPSTREAM)
        self.assertEqual(self.session(PASCAL), expected)

    def test_redirected_input(self):
        def run(shell, flags, script):
            with TemporaryDirectory() as work:
                proc = subprocess.run([shell, *flags, "-noinit", ":memory:"], cwd=work,
                                      env=shell_env(work), input=script, capture_output=True, timeout=3)
                return proc.returncode, proc.stdout, proc.stderr

        # Include a blank line and a final line without a newline.
        for flags in (["-interactive"], []):
            for newline in (b"\n", b"\r\n"):
                with self.subTest(flags=flags, newline=newline):
                    script = newline.join([b".mode list", b"", b"SELECT 6 *", b"  7;"])
                    expected = run(UPSTREAM, flags, script)
                    self.assertEqual(run(PASCAL, flags, script), expected)


if __name__ == "__main__":
    unittest.main()
