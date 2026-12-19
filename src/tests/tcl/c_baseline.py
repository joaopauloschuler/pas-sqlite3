#!/usr/bin/env python3
"""Run SQLite's original testfixture serially, or compare its rows to TclTestDriver."""

import argparse
from collections import Counter
from contextlib import suppress
import os
from pathlib import Path
import re
import signal
import subprocess
import sys
from tempfile import TemporaryDirectory
import time


HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[2]
SUITES = {"all", "quick", "full", "extraquick", "veryquick", "fts3", "rbu", "rtree", "session"}
BUILD_INFO = """\
sqlite3 db :memory:
puts "SQLite [sqlite3 -version] [sqlite3 -sourceid] Tcl [info patchlevel]"
puts "compile_options [db eval {PRAGMA compile_options}]"
foreach key [lsort [array names sqlite_options]] {puts "$key=$sqlite_options($key)"}
db close
"""


def inventory(manifest):
    """Keep the original path as the join key, even for a scratch SQLite build."""
    paths = {}
    for line in manifest.read_text().splitlines():
        tag, _, path = line.partition("\t")
        if not line or line.startswith("#") or tag in ("tcl-internal", "tcl-perf"):
            continue
        if tag != "tcl-feature":
            raise ValueError(f"{manifest}: invalid row {line!r}")
        if path in paths:
            raise ValueError(f"{manifest}: duplicate path {path}")
        if path == "src/tests/tcl/preupdate.test":
            paths[path] = "local-only"
        elif re.fullmatch(r"\.\./sqlite3/test/[\w.-]+\.test", path):
            paths[path] = "suite" if Path(path).stem in SUITES else None
        else:
            raise ValueError(f"{manifest}: invalid tcl-feature path {path!r}")
    if not paths:
        raise ValueError(f"{manifest}: no tcl-feature rows")
    return paths


def invoke(command, work, output, timeout_ms):
    with subprocess.Popen(command, cwd=work, start_new_session=True,
                          stdin=subprocess.DEVNULL, stdout=output,
                          stderr=subprocess.STDOUT) as child:
        try:
            return child.wait(timeout=timeout_ms / 1000)
        except subprocess.TimeoutExpired:
            return None
        finally:
            # Scripts can spawn child processes, even when the fixture exits cleanly.
            with suppress(ProcessLookupError):
                os.killpg(child.pid, signal.SIGKILL)


def classify(lines, rc):
    count = None
    failure = ""
    for line in lines:
        match = re.match(rb"^(\d+) errors out of (\d+) tests(?: on .*)?$", line)
        if match:
            errors, total = map(int, match.groups())
            # SQLite test/tester.tcl finalize_testing increments nTest once.
            if count is not None or total < 1:
                failure = "invalid-summary"
            count = max(0, total - 1)
            if errors:
                failure = f"errors={errors}"
        elif re.match(rb"^(! .* expected: \[|Error: |!Failures on these tests:)", line):
            failure = "assertion"
    if rc is None:
        failure = "timeout"
    elif rc:
        failure = f"exit={rc}"
    if failure:
        return "FAIL", count or 0, failure
    if not count:
        return "SKIP", 0, "no-summary" if count is None else "no-checks"
    return "PASS", count, ""


def summary(totals):
    counts = " ".join(f"{key}={value}" for key, value in totals.items())
    return f"Total {sum(totals.values())} files {counts}"


def run(args, paths):
    if args.timeout <= 0:
        raise ValueError("--timeout must be positive milliseconds")
    sqlite = args.sqlite_dir.resolve()
    fixture = sqlite / "testfixture"
    if not (sqlite / "test/tester.tcl").is_file():
        raise ValueError(f"missing {sqlite}/test/tester.tcl")
    args.log_dir.mkdir(parents=True, exist_ok=True)
    build = args.log_dir / "build.txt"
    with TemporaryDirectory() as work, build.open("w") as out:
        probe = Path(work) / "build.tcl"
        probe.write_text(BUILD_INFO)
        print(f"{fixture} timeout_ms={args.timeout}", file=out, flush=True)
        if invoke([fixture, probe], work, out, 10000) != 0:
            raise ValueError(f"cannot query testfixture, see {build}")

    totals = Counter()
    for path, reason in paths.items():
        if reason:
            status, count, elapsed = "INCOMPARABLE", 0, 0
        else:
            script = sqlite / "test" / Path(path).name
            command = [fixture, script]
            if script.name == "soak.test":
                command.extend(["-timeout", "1"])
            log = args.log_dir / (script.name + ".log")
            with TemporaryDirectory() as work, log.open("w+b") as out:
                start = time.monotonic()
                rc = invoke(command, work, out, args.timeout)
                elapsed = round((time.monotonic() - start) * 1000)
                out.seek(0)
                status, count, reason = classify(out, rc)
        print(f"{status} {path} {count} {elapsed} {reason}".rstrip(), flush=True)
        totals[status] += 1
    print(summary(totals), file=sys.stderr)
    return int(totals["FAIL"] > 0)


def read_results(log, paths, is_c):
    results = {}
    for n, line in enumerate(log.read_text().splitlines(), 1):
        fields = line.split()
        if not fields or fields[0] not in ("PASS", "FAIL", "SKIP", "INCOMPARABLE"):
            continue  # Allow driver diagnostics mixed into stdout.
        if len(fields) not in (4, 5) or not fields[2].isdigit() or not fields[3].isdigit():
            raise ValueError(f"{log}:{n}: malformed result {line}")
        status, path, count = fields[0], fields[1], int(fields[2])
        if path not in paths:
            raise ValueError(f"{log}:{n}: unexpected path {path}")
        if path in results:
            raise ValueError(f"{log}:{n}: duplicate path {path}")
        if (status == "INCOMPARABLE") != (is_c and bool(paths[path])):
            raise ValueError(f"{log}:{n}: invalid classification for {path}")
        if (status == "PASS" and not count) or (status in ("SKIP", "INCOMPARABLE") and count):
            raise ValueError(f"{log}:{n}: invalid count for {status} {path}")
        results[path] = status, count
    missing = paths.keys() - results.keys()
    if missing:
        raise ValueError(f"{log}: missing {len(missing)} rows including {min(missing)}")
    return results


def compare(args, paths):
    c = read_results(args.c_log, paths, True)
    pas = read_results(args.pas_log, paths, False)
    pairs = Counter()
    totals = Counter()
    for path, reason in paths.items():
        cs, cn = c[path]
        ps, pn = pas[path]
        pairs[cs, ps] += 1
        if reason:
            kind = "INCOMPARABLE"
        elif cs != ps:
            kind = "OUTCOME"
        elif cn != pn:
            kind = "COUNT"
        elif cs == "FAIL":
            kind = "BOTH-FAIL"
        else:
            kind = "MATCH"
        totals[kind] += 1
        if kind != "MATCH":
            print(f"{kind} {path} C={cs}/{cn} Pascal={ps}/{pn}")
    for (cs, ps), n in sorted(pairs.items()):
        print(f"C={cs} Pascal={ps} files={n}")
    print(summary(totals))
    failed = any("FAIL" in pair for pair in pairs)
    return int(failed or totals["OUTCOME"] > 0 or totals["COUNT"] > 0)


def terminate(signum, frame):
    # Unwind invoke() and TemporaryDirectory when an outer watchdog stops us.
    raise SystemExit(128 + signum)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    commands = parser.add_subparsers(required=True)
    runner = commands.add_parser("run", help="run tcl-feature files with testfixture")
    runner.set_defaults(action=run)
    runner.add_argument("--timeout", type=int, default=600000, metavar="MS",
                        help="per-file watchdog in milliseconds (default 600000)")
    runner.add_argument("--sqlite-dir", type=Path, default=ROOT.parent / "sqlite3",
                        help="directory containing testfixture and test/ (default ../sqlite3)")
    runner.add_argument("--log-dir", type=Path, default=ROOT / "bin/tcl-c-logs",
                        help="build details and raw output (default bin/tcl-c-logs)")
    diff = commands.add_parser("compare", help="compare C and TclTestDriver stdout logs")
    diff.set_defaults(action=compare)
    diff.add_argument("c_log", type=Path)
    diff.add_argument("pas_log", type=Path)
    for cmd in (runner, diff):
        cmd.add_argument("--manifest", type=Path, default=HERE / "MANIFEST.txt",
                         help="select tcl-feature rows (default src/tests/tcl/MANIFEST.txt)")
    args = parser.parse_args()
    signal.signal(signal.SIGTERM, terminate)
    try:
        return args.action(args, inventory(args.manifest))
    except (OSError, ValueError) as error:
        parser.error(str(error))


if __name__ == "__main__":
    sys.exit(main())
