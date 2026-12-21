#!/usr/bin/env python3
"""Regenerate the Night Shelf transcripts using the shells from verify-cli-demo.sh."""

import json
import os
import shutil
import subprocess
import tempfile
from pathlib import Path


VIDEO = Path(__file__).resolve().parent
DEMO = VIDEO.parent
ROOT = DEMO.parent
SQL = (DEMO / "cli-demo.sql").read_text(encoding="utf-8").splitlines()
SCENES = {
    "setup": [(2, 5), (8, 22), (23, 23), (24, 24)],
    "stock": [(26, 31), (32, 33)],
    "picks": [(36, 37)],
    "author": [(40, 44)],
    "ranking": [(47, 54)],
    "json": [(57, 60)],
    "plan": [(63, 64), (65, 67)],
    "savepoint": [(70, 74), (75, 78)],
    "undo": [(81, 83), (84, 85)],
    "retry": [(88, 89), (90, 91)],
    "close": [(94, 97), (98, 99)],
}
SHELLS = {
    "c": Path(os.getenv("SQLITE3_C") or ROOT.parent / "sqlite3/sqlite3").resolve(),
    "pascal": Path(os.getenv("SQLITE3_PASCAL") or ROOT / "bin/passqlite3").resolve(),
}


def lines(first, last):
    return "\n".join(SQL[first - 1:last])


def run_batch(side, directory, blocks, *, readonly=False):
    first, last = blocks[0][0], blocks[-1][1]
    command = lines(first, last)
    args = [SHELLS[side], "-batch", "-noinit"]
    prefix = ""
    if first != 2:
        if readonly:
            args.append("-readonly")
        args.append("bookshop.db")
        prefix = lines(3, 5) + "\n"  # Restore per-connection settings.
    if first == 88:
        # Keep the CHECK violation at the source line reported by the full demo.
        prefix += "\n" * (first - 1 - prefix.count("\n"))

    proc = subprocess.run(
        args, cwd=directory, input=(prefix + command + "\n").encode(), capture_output=True
    )
    stdout, stderr = proc.stdout.decode(), proc.stderr.decode()
    if proc.returncode != (1 if first == 88 else 0):
        raise RuntimeError(f"{side} lines {first}–{last} exited {proc.returncode}: {stderr}")

    steps = []
    if len(blocks) == 2:
        # Each transaction has two one-row SELECTs with the same header.
        # The first result has no exit code because the process is still running.
        rows = stdout.splitlines(keepends=True)
        if stderr or len(rows) != 6 or rows[:2] != rows[3:5]:
            raise RuntimeError(f"{side} unexpected transaction output: {stdout!r} {stderr!r}")
        steps.append(dict(command=lines(*blocks[0]), stdout="".join(rows[:3]), stderr=""))
        command, stdout = lines(*blocks[1]), "".join(rows[3:])
    steps.append(dict(command=command, stdout=stdout, stderr=stderr, exit_code=proc.returncode))
    return steps


def capture(side, directory, reference):
    directory.mkdir()
    scenes = {}
    for scene, blocks in SCENES.items():
        if scene in ("savepoint", "undo"):
            scenes[scene] = run_batch(side, directory, blocks)
        else:
            scenes[scene] = [run_batch(side, directory, [block])[0] for block in blocks]

    steps = [step for scene in scenes.values() for step in scene]
    commands = [s for s in SQL if s and not s.startswith(("--", ".print "))]
    if "\n".join(s["command"] for s in steps) != "\n".join(commands):
        raise RuntimeError("Scene ranges no longer cover cli-demo.sql in order")

    headings = {s[len(".print '"):-1] + "\n" for s in SQL if s.startswith(".print '")}
    for stream in ("stdout", "stderr"):
        full = (reference / f"demo.{stream}").read_bytes().decode()
        if stream == "stdout":
            full = "".join(row for row in full.splitlines(keepends=True) if row not in headings)
        if "".join(step[stream] for step in steps) != full:
            raise RuntimeError(f"{side} {stream} differs from the verified batch")
    if (directory / "bookshop.db").read_bytes() != (reference / "bookshop.db").read_bytes():
        raise RuntimeError(f"{side} database differs from the verified batch")
    return scenes


def write_json(name, content):
    path = VIDEO / "transcripts" / f"{name}.json"
    path.write_text(json.dumps(content, indent=2) + "\n", encoding="utf-8")


def main():
    os.environ["LC_ALL"] = "C"
    with tempfile.TemporaryDirectory() as temp:
        work = Path(temp)
        verifier = subprocess.run(
            [DEMO / "verify-cli-demo.sh", "--keep"], cwd=work, capture_output=True,
            env=dict(os.environ, TMPDIR=temp, SQLITE3_C=str(SHELLS["c"]),
                     SQLITE3_PASCAL=str(SHELLS["pascal"])),
        )
        if verifier.returncode:
            raise SystemExit((verifier.stdout + verifier.stderr).decode())
        reference, = work.glob("cli-demo.*")
        versions = {
            side: subprocess.check_output([shell, "-noinit", "-version"], cwd=work).decode().strip()
            for side, shell in SHELLS.items()
        }
        records = {side: capture(side, work / side, reference / side) for side in SHELLS}
        database = (work / "c/bookshop.db").read_bytes()
        if not database or database != (work / "pascal/bookshop.db").read_bytes():
            raise RuntimeError("The two recorded databases must be identical and nonempty")

        exchange = {}
        for reader, writer in (("c", "pascal"), ("pascal", "c")):
            directory = work / f"{reader}-reader"
            directory.mkdir()
            other = directory / "bookshop.db"
            shutil.copyfile(work / writer / "bookshop.db", other)
            result = run_batch(reader, directory, [(95, 99)], readonly=True)
            records[reader]["exchange"] = result
            closing = "".join(step["stdout"] for step in records[writer]["close"])
            if result[0]["stdout"] != closing or result[0]["stderr"] or other.read_bytes() != database:
                raise RuntimeError(f"{reader} failed read-only verification of {writer}'s file")
            exchange[reader] = dict(read_from=writer, exit_code=result[0]["exit_code"])

        for scene in records["c"]:
            if records["c"][scene] != records["pascal"][scene]:
                raise RuntimeError(f"C and Pascal transcripts differ for {scene}")
        summary = {
            "versions": versions,
            "verifier": {
                "exit_code": verifier.returncode,
                # The first two lines print the local paths to the executables.
                "report": verifier.stdout.decode().splitlines()[2:],
            },
            "database_bytes": len(database),
            "readonly_exchange": exchange,
        }

    (VIDEO / "transcripts").mkdir(exist_ok=True)
    for side, scenes in records.items():
        for scene, steps in scenes.items():
            write_json(f"{scene}-{side}", steps)
    write_json("verification", summary)


if __name__ == "__main__":
    main()
