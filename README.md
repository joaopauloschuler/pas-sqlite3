# pas-sqlite3

A faithful **AI made** port of **SQLite 3.53.0** (D. Richard Hipp et al.)
from C to **Free Pascal (FPC 3.2.2+)** targeting x86-64 Linux.

> **Phases 0–5 are complete.** All listed tasks for the parser (Phase 7)
> and benchmarks (Phase 11) are also complete.
> The [porting phases](#porting-phases) table lists the remaining work.
>
> The Pascal port opens databases, parses SQL, generates VDBE bytecode,
> and runs queries using its own pager, B-tree and VDBE. In the native
> regression run at `94f31ed` on 2026-12-19, all **114 `Test*` binaries exited
> successfully** and **all 5,903 reported assertions passed**. The seven
> `TestTcl*` programs required separate builds. The gate supplied no input
> to `TestFuzzDiff`. In a separate run, **392 of 392 inputs** matched C on
> stdout, stderr, exit code and database bytes after the [header mask](src/tests/corpus/MASK.md).
> `TestExplainParity` matched C on the opcode and P1, P2, P3 and P5 operands
> for **all 1,030 SQL statements**. Separately, `DiagPubApi` passed **487 of
> 487** checks. Differential probes such as `DiagOps` and `DiagCast`
> track remaining runtime differences.

---

## What this is

A behavioural and on-disk-parity port of SQLite.  The Pascal build must:

- produce byte-identical `.db` files for the same SQL input as the C reference,
- return identical query results, and
- emit the same VDBE bytecode for the same SQL.

This is **not** a wrapper around `libsqlite3.so` (FPC already ships
`sqlite3dyn` / `sqlite3conn` for that).  The goal is a pure-Pascal
implementation for study, hardening, and embedded use cases where a C
toolchain is unavailable.

---

## Prerequisites

- Free Pascal Compiler ≥ 3.2.2
- GCC (to build the C reference oracle `libsqlite3.so`)
- GNU Make
- Tcl (for SQLite's own Tcl test suite in Phase 9)
- The upstream SQLite split source tree at `../sqlite3/` (version 3.53.0 or
  later; **not** the amalgamation)

Run the dependency checker:

```bash
./install_dependencies.sh
```

---

## Build and test quick start

Choose a command to run from the project root. Run one test suite at a
time to limit RAM use.

**Rebuild and run the native tests**

```bash
./src/tests/build.sh
```

**Rerun the existing native test binaries**

```bash
./src/tests/run_regression.sh
```

**Build the Tcl library and driver, then run the default feature tests**

After engine changes, rebuild the Tcl library with `build_tcl_lib.sh`.
The native `build.sh` leaves it unchanged.

```bash
./src/tests/build_tcl_lib.sh && ./src/tests/build_tcl_driver.sh && ./bin/TclTestDriver --gate strict
```

**Run the recommended strict gate with default timeouts and failure logs**

```bash
./bin/TclTestDriver --gate strict --fail-log-dir bin/tcl-failure-logs
```

**Run general tcl tests**

This example sets a uniform ten-minute limit per file. It shortens longer
defaults, including those for `savepoint6` and `walcrash3`.

```bash
./bin/TclTestDriver --timeout 600000 --fail-log-dir bin/tcl-failure-logs
```

With `--gate strict`, only failures in files marked `pas-strict` in
[`STATUS.txt`](src/tests/tcl/STATUS.txt) count as regressions. The driver
still reports `pas-soft` and `pas-skip` failures without failing the gate.

---

## Project layout

<pre>
pas-sqlite3/
├── <a href="src/">src/</a>
│   ├── <a href="src/passqlite3.inc">passqlite3.inc</a>          # compiler directives (included first in every unit)
│   ├── <a href="src/passqlite3types.pas">passqlite3types.pas</a>     # primitive types, result codes, open flags, limits
│   ├── <a href="src/passqlite3internal.pas">passqlite3internal.pas</a>  # shared constants from sqliteInt.h
│   ├── <a href="src/passqlite3util.pas">passqlite3util.pas</a>      # hash, varint, printf glue, mprintf, UTF helpers
│   ├── <a href="src/passqlite3printf.pas">passqlite3printf.pas</a>    # sqlite3_snprintf / %!.*g / sqlite3RenderNumF
│   ├── <a href="src/passqlite3os.pas">passqlite3os.pas</a>        # VFS, POSIX file locks, mutexes
│   ├── <a href="src/passqlite3pcache.pas">passqlite3pcache.pas</a>    # page cache
│   ├── <a href="src/passqlite3pager.pas">passqlite3pager.pas</a>     # pager + journal
│   ├── <a href="src/passqlite3wal.pas">passqlite3wal.pas</a>       # write-ahead log
│   ├── <a href="src/passqlite3btree.pas">passqlite3btree.pas</a>     # B-tree
│   ├── <a href="src/passqlite3vdbe.pas">passqlite3vdbe.pas</a>      # VDBE bytecode interpreter
│   ├── <a href="src/passqlite3codegen.pas">passqlite3codegen.pas</a>   # SQL → VDBE code generators (build/select/expr/where/...)
│   ├── <a href="src/passqlite3parser.pas">passqlite3parser.pas</a>    # tokenizer + Lemon grammar
│   ├── <a href="src/passqlite3main.pas">passqlite3main.pas</a>      # public sqlite3_* API surface
│   ├── <a href="src/passqlite3backup.pas">passqlite3backup.pas</a>    # online backup API
│   ├── <a href="src/passqlite3vtab.pas">passqlite3vtab.pas</a>      # virtual-table interface
│   ├── <a href="src/passqlite3json.pas">passqlite3json.pas</a>      # JSON1 extension
│   ├── <a href="src/passqlite3jsoneach.pas">passqlite3jsoneach.pas</a>  # json_each / json_tree table-valued fns
│   ├── <a href="src/passqlite3carray.pas">passqlite3carray.pas</a>    # carray() table-valued function
│   ├── <a href="src/passqlite3dbpage.pas">passqlite3dbpage.pas</a>    # sqlite_dbpage virtual table
│   ├── <a href="src/passqlite3dbstat.pas">passqlite3dbstat.pas</a>    # sqlite_dbstat virtual table
│   ├── <a href="src/csqlite3.pas">csqlite3.pas</a>            # cdecl bindings to libsqlite3.so (tests only)
│   ├── <a href="src/passqlite3shell.pas">passqlite3shell.pas</a>     # command-line shell
│   ├── <a href="src/bench/">bench/</a>                  # speedtest1 port and benchmark drivers
│   └── <a href="src/tests/">tests/</a>
│       ├── <a href="src/tests/build.sh">build.sh</a>                  # build and run native tests
│       ├── <a href="src/tests/run_regression.sh">run_regression.sh</a>         # rerun compiled native tests
│       ├── <a href="src/tests/build_tcl_lib.sh">build_tcl_lib.sh</a>          # build the Tcl bridge
│       ├── <a href="src/tests/build_tcl_driver.sh">build_tcl_driver.sh</a>       # build the Tcl test driver
│       ├── <a href="src/tests/TclTestDriver.pas">TclTestDriver.pas</a>         # run upstream Tcl tests
│       ├── <a href="src/tests/tcl/">tcl/</a>                      # Tcl bridge, test harness and file selection
│       ├── <a href="src/tests/TestFuzzDiff.pas">TestFuzzDiff.pas</a>          # compare a single input against SQLite
│       ├── <a href="src/tests/fuzz/">fuzz/</a>                     # seeds and AFL scripts
│       ├── <a href="src/tests/vectors/">vectors/</a>                  # canonical .db files and .sql scripts
│       ├── <a href="src/tests/TestSmoke.pas">TestSmoke.pas</a>             # build-system health check
│       ├── <a href="src/tests/TestExplainParity.pas">TestExplainParity.pas</a>     # primary VDBE-bytecode parity gate
│       ├── <a href="src/tests/TestParser.pas">TestParser.pas</a> / <a href="src/tests/TestSelectBasic.pas">TestSelectBasic.pas</a> / <a href="src/tests/TestDMLBasic.pas">TestDMLBasic.pas</a> /
│       │   <a href="src/tests/TestWhereBasic.pas">TestWhereBasic.pas</a> / <a href="src/tests/TestVdbeAgg.pas">TestVdbeAgg.pas</a> / <a href="src/tests/TestSchemaBasic.pas">TestSchemaBasic.pas</a> /
│       │   <a href="src/tests/TestVdbeRecord.pas">TestVdbeRecord.pas</a> / <a href="src/tests/TestBtreeCompat.pas">TestBtreeCompat.pas</a> / <a href="src/tests/TestPager.pas">TestPager*.pas</a> /
│       │   <a href="src/tests/TestPCache.pas">TestPCache.pas</a> / <a href="src/tests/TestOSLayer.pas">TestOSLayer.pas</a> / <a href="src/tests/TestPrepareBasic.pas">TestPrepareBasic.pas</a> / ...
│       │     per-layer differential tests
│       └── <a href="src/tests/DiagOps.pas">Diag*.pas</a>                 # focused runtime-divergence probes
│                                     (<a href="src/tests/DiagOps.pas">DiagOps</a>, <a href="src/tests/DiagCast.pas">DiagCast</a>, <a href="src/tests/DiagDate.pas">DiagDate</a>, <a href="src/tests/DiagFunctions.pas">DiagFunctions</a>,
│                                      <a href="src/tests/DiagMoreFunc.pas">DiagMoreFunc</a>, <a href="src/tests/DiagFeatureProbe.pas">DiagFeatureProbe</a>, ...)
├── <a href="bench/">bench/</a>                       # benchmark scripts and baselines
├── bin/                         # compiled programs and libraries (git-ignored)
├── <a href="install_dependencies.sh">install_dependencies.sh</a>
├── <a href="LICENSE">LICENSE</a>                      # public domain (matching upstream SQLite)
├── <a href="README.md">README.md</a>                    # this file
└── <a href="tasklist.md">tasklist.md</a>                  # detailed phase-by-phase task list
</pre>

---

## Build

`src/tests/build.sh` prepares the C reference library, compiles the Pascal
programs into `bin/` and runs the regression gate. Use `SKIP_REGRESSION=1`
for a build only. Some specialized tests also launch an existing upstream
shell at `../sqlite3/sqlite3`.

### C reference library

`src/tests/build_oracle.sh` runs upstream `configure --enable-shared
--disable-amalgamation` in a temporary directory under `bin/`, then
`make libsqlite3.so`. The library uses the individual SQLite objects and
`-O2 -fPIC -UNDEBUG -DSQLITE_DEBUG -DSQLITE_ENABLE_EXPLAIN_COMMENTS
-DSQLITE_ENABLE_API_ARMOR`. The Pascal debug switch is independent.
The build leaves `../sqlite3/` untouched. Upstream's default make target
would generate the amalgamation even with this configure switch.

The helper checks the recipe, GCC executable, SQLite version, build files,
split sources and library checksum before reusing `bin/libsqlite3.so`.
It repairs both relative links in `src/` (`libsqlite3.so` and
`libsqlite3.so.0`) on each run. To force a fresh C build, remove
`bin/libsqlite3.stamp` and run `src/tests/build_oracle.sh`.

### Compile-time feature parity

Inspect the library loaded by the Pascal bindings after building the tests.
The smoke program writes the SQLite version and source ID to stderr and
one `sqlite3_compileoption_get()` entry per line to stdout.

```bash
LD_LIBRARY_PATH=src/ bin/TestSmoke --compile-options
```

Choose the reference that matches the test. For example, the local SQLite
3.53.0 builds have these differences.

| Consumer | C reference | Selected compile options |
| --- | --- | --- |
| Pascal differential tests using `csqlite3.pas` | `bin/libsqlite3.so` | `DEBUG`, `ENABLE_API_ARMOR`, `ENABLE_EXPLAIN_COMMENTS`, `ENABLE_MATH_FUNCTIONS`, `ENABLE_PERCENTILE`, `DEFAULT_PAGE_SIZE=4096` |
| Shell and specialized FTS tests | `../sqlite3/sqlite3` | Adds `DQS=0`, `STRICT_SUBTYPE`, `ENABLE_FTS3`, `ENABLE_FTS4`, `ENABLE_RTREE` and shell virtual tables |
| Upstream Tcl tests | `../sqlite3/testfixture` | `TEST`, `NO_SYNC`, `ENABLE_CARRAY`, `DEFAULT_PAGE_SIZE=1024` |

Upstream `main.mk` builds the regular shell with its own embedded engine and
`SHELL_OPT`. The development target `sqlite3d` uses split objects. For
library parity, use the smoke output above.

Inspect the Pascal build with `bin/passqlite3 :memory: "PRAGMA compile_options"`.
The public functions `sqlite3_compileoption_get` and `sqlite3_compileoption_used`
share the pragma's sorted list with the SQL functions `sqlite_compileoption_get`
and `sqlite_compileoption_used`. The registry in `src/passqlite3ctime.pas`
uses the port's own defaults and FPC switches. The default Pascal build
reports 51 entries. Both engines allow up to 1000 arguments per SQL function.
`sqlite3_limit(db, SQLITE_LIMIT_FUNCTION_ARG, n)` can lower the limit for
calls on a connection. Function registration keeps the compile-time maximum.

| Setting | Pascal production build | Linked C library |
| --- | --- | --- |
| Compiler and diagnostics | FPC, debug and API armor off by default | GCC, debug, API armor and EXPLAIN comments |
| WAL atomic intrinsics | 0, plain loads and stores | 1 |
| Initial page-cache allocation | 0 pages | 20 pages |
| Hash allocation soft limit | 0, uncapped | 1024 bytes |
| Maximum mmap size | 0 | `0x7fff0000` |
| Direct overflow reads, shared cache, run-time extension loading | Unavailable | Available |
| Double-quoted string defaults | `DQS=0` | Both enabled |
| Additional Pascal features | Carray, dbpage, dbstat, FTS3/4, SQL normalization, sqlite_offset, UPDATE/DELETE LIMIT | Absent |

The Tcl recipe adds `TEST` and `NO_SYNC`, sets the default page size to
1024 and makes FTS3 parentheses a run-time setting. It enables double-quoted
strings per connection. The harness also tracks test capabilities separately
in `src/tests/tcl/tester_min.tcl`. See `tasklist.md` 6.40 and 6.41 for feature
gaps.

---

## Running the smoke test

```bash
LD_LIBRARY_PATH=src/ bin/TestSmoke
```

The smoke test checks the three required debug, API armor and EXPLAIN
options, then runs `SELECT 1` in memory. A successful run ends with
`PASS: TestSmoke (all steps)`.

---

## Regression testing

The formal regression gate runs every `Test*` binary under `bin/` and treats
each binary's exit code as its pass/fail signal (exit 0 = pass, non-zero =
fail).  All `Test*` binaries follow this convention, so the gate auto-discovers
new tests by construction — adding a `Test*.pas` to `src/tests/build.sh` is
enough to put it under the gate.

`Diag*` binaries are *differential probes* (port vs. C oracle) rather than
pass/fail tests, and many legitimately emit non-zero divergence counts while
the port matures.  They are deliberately **not** part of the binary
pass/fail gate; their divergence counts are tracked in `tasklist.md`
instead.

To run the test:

```bash
src/tests/run_regression.sh    # run every bin/Test* and aggregate results
```

Each test runs in its own temporary working directory under a per-test
timeout (default 60s, override with `REGRESSION_TIMEOUT=<seconds>`).

> **Do not run `Test*` binaries (or `TclTestDriver` shards) in parallel.**
> Concurrent runs exhaust RAM on a typical workstation — page caches,
> per-driver `libpassqlite3tcl.so` instances, and tclsh interpreters
> stack up and one of the runs gets OOM-killed silently, leaving you
> with a partial log that looks clean.  `run_regression.sh` is already
> sequential by design; keep manual invocations the same way.

Per-test logs are retained under a temporary directory only when at least
one binary fails; an all-green run cleans them up.  The script exits
non-zero if any binary fails, so it can be wired into CI directly.

- **Known failures**: Failures are deliberately left visible rather than quarantined so they
cannot be silently ignored.

### Full SQL corpus differential (`TestSQLCorpus`)

[`TestSQLCorpus`](src/tests/TestSQLCorpus.pas) extracts SQL scripts from
selected `Diag*.pas` and `Test*.pas` files. It runs each script against the
Pascal and C engines in separate working directories and compares the return
codes, stdout, stderr and database bytes after masking the documented
header fields.

```bash
LD_LIBRARY_PATH=src/ bin/TestSQLCorpus
```

The summary reports how many scripts ran, matched or diverged. For each
source file with differences, `src/tests/DIVERGENCES.md` records the count,
the first mismatched channel and an excerpt of the corresponding SQL.
The console shows up to 16 bytes of each engine's output for that mismatch.
See Phase 9.1 in [`tasklist.md`](tasklist.md) for the workflow.

- [`src/tests/corpus/MANIFEST.txt`](src/tests/corpus/MANIFEST.txt) — tier-1 / tier-2 source-file inventory
- [`src/tests/corpus/MASK.md`](src/tests/corpus/MASK.md) — masked db-header byte ranges + C cites
- [`src/tests/SQLLiteralExtractor.pas`](src/tests/SQLLiteralExtractor.pas) — the literal-extraction scanner
- [`src/tests/CorpusOracle.pas`](src/tests/CorpusOracle.pas) — Pascal-port + libsqlite3 oracle plumbing

A divergence in a `pas-strict` file makes the harness exit with code 1.
It also records `pas-soft` and `pas-skip` divergences without failing the
gate. See the [corpus status tags](src/tests/corpus/STATUS.txt).

### Upstream Tcl test suite (`bin/TclTestDriver`)

#### How the integration works

SQLite ships a large `.test` corpus written in Tcl.  Each test file drives
the engine through a Tcl command named `sqlite3`, which upstream defines in
C in `tclsqlite.c`.  Rather than rewrite those tests, this project makes the
**Pascal engine impersonate that C shim**, so the *unmodified* upstream
`.test` files run against pas-sqlite3 as a differential acceptance gate.

Four layers cooperate (full design in [`src/tests/tcl/PLAN.md`](src/tests/tcl/PLAN.md)):

```
bin/TclTestDriver (Pascal)   forks system tclsh once per .test file,
        │                    collects PASS / FAIL / SKIP + timing
        ▼
tclsh (system Tcl 8.6)       load bin/libpassqlite3tcl.so Sqlite3
        │                    source tester_min.tcl   (harness shim)
        │                    source <name>.test       (UNMODIFIED upstream test)
        ▼
libpassqlite3tcl.so          FPC-built bridge: registers the `sqlite3` Tcl
        │                    command (PasTclBridge.pas + PasTclSqlite.pas,
        │                    a faithful port of tclsqlite.c) + test-only
        │                    vtab/extension modules (testmodules/)
        ▼
passqlite3 core              the pure-Pascal engine, called via the C ABI
```

Key points:

- The driver **never links Tcl itself** — it shells out to `/usr/bin/tclsh`,
  and the bridge `.so` is the *only* artefact that imports libtcl symbols.
  This keeps the production engine build free of any Tcl dependency.
- `src/tests/tcl/tester_min.tcl` is a trimmed port of upstream `tester.tcl`,
  supplying the procs every test assumes (`do_test`, `do_execsql_test`,
  `execsql`, `ifcapable`, `integrity_check`, `finalize_testing`, …) plus the
  `ifcapable` capability map described under *Compile-time feature parity*
  above.
- The bridge is built **separately** by `src/tests/build_tcl_lib.sh` (with
  `-dSQLITE_TEST`), **not** by `src/tests/build.sh`.  Re-run it after any
  engine edit, or the sweep silently tests a stale `.so`.
- `src/tests/tcl/STATUS.txt` controls the strict gate. The default exit code
  is 1 on any `FAIL`. With `--gate strict`, only `FAIL` on a `pas-strict` row
  is a regression. The driver and `src/tests/tcl/check_status_regression.sh`
  warn about skipped strict files. `pas-soft` (tracked divergences) and
  `pas-skip` (deferred files) are non-blocking. Both still run when selected.

The minimal build → run → gate sequence:

```bash
./src/tests/build_tcl_lib.sh          # → bin/libpassqlite3tcl.so  (rerun after engine edits)
./src/tests/build_tcl_driver.sh       # → bin/TclTestDriver
bin/TclTestDriver --filter select1 --gate strict
```

The default, memdebug and threadsafe Tcl builds accept `PREUPDATE=1` and
`UNLOCK_NOTIFY=1`, separately or together. Both options default to off.
Run `src/tests/tcl/test_build_options.sh` to check incremental builds and
the immediate unlock callback in a temporary directory. Shared cache
remains disabled, so the upstream `notify*.test` files still skip.

#### Running the default feature sweep

`TclTestDriver` selects all 1,003 `tcl-feature` entries in
`src/tests/tcl/MANIFEST.txt` by default. All are tagged `pas-strict`.
The 169 `tcl-internal` and 17 `tcl-perf` entries require explicit selection.
The watchdog defaults to 30 seconds per file. [Longer timeouts](src/tests/TclTestDriver.pas)
cover slow tests, including 1,800 seconds each for `savepoint6` and `fuzz`.
`--timeout MS` replaces every per-file limit.

Regenerate the inventory with `sh src/tests/tcl/inventory.sh`. When the
SQLite checkout includes its Fossil manifest, only listed upstream tests
are imported. Otherwise the script scans `test/*.test`. It also keeps the
local `preupdate.test` port. The [generator](src/tests/tcl/inventory.sh)
preserves 44 verified `tcl-feature` exceptions by filename, grouped by the
test controls, status counters or Tcl helpers they use. Other tests using
the same hooks still require explicit selection.

**Run the shards sequentially.** Concurrent runs can exhaust RAM. Allow the
driver to enforce its per-file limits. A one-hour limit on an entire shard
can interrupt `walcrash3`, which has a two-hour budget by itself. This
example keeps each sweep's logs together and checks for missing results.

```bash
(
  set -e
  ./src/tests/build_tcl_lib.sh
  ./src/tests/build_tcl_driver.sh
  logs=$(mktemp -d bin/tcl-shards-XXXXXXXX)
  echo "Writing logs to $logs"
  rc=0
  for s in 0 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15; do
    echo "=== shard $s/16 ==="
    bin/TclTestDriver --gate strict --shard "$s/16" --fail-log-dir "$logs/failures" \
      > "$logs/shard-$s.log" 2> "$logs/shard-$s.err" || rc=1
  done
  expected=$(grep -c '^tcl-feature[[:space:]]' src/tests/tcl/MANIFEST.txt)
  reported=$(awk '/^(PASS|FAIL|SKIP) / {n++} END {print n+0}' "$logs"/shard-*.log)
  echo "$reported of $expected files reported"
  src/tests/tcl/check_status_regression.sh "$logs"/shard-*.log || rc=1
  if [ "$reported" -ne "$expected" ]; then
    echo "Incomplete sweep. Check shard logs in $logs" >&2
    exit 1
  fi
  exit "$rc"
)
```

#### Comparing with SQLite's C testfixture

Use Python 3.7+ on POSIX and a built `../sqlite3/testfixture`. Run each
command separately, waiting for the previous sweep to finish. Reuse an
existing Pascal stdout log if it covers the same manifest.

```bash
bin/TclTestDriver --timeout 600000 --fail-log-dir bin/tcl-pas-logs > bin/tcl-pas.log
python3 src/tests/tcl/c_baseline.py run --timeout 600000 --log-dir bin/tcl-c-logs > bin/tcl-c.log
python3 src/tests/tcl/c_baseline.py compare bin/tcl-c.log bin/tcl-pas.log
```

For a subset, pass the same `--manifest PATH` to all three commands.
The [C runner](src/tests/tcl/c_baseline.py) uses the original scripts and
`tester.tcl` in a fresh working directory per file. Use `run --sqlite-dir PATH`
to point it at a scratch copy of the built SQLite tree. The log directory
holds per-file output and `build.txt` with C versions, compile options and
capabilities. Check those flags when one side skips a file.

C rows give the outcome, manifest path, subtest count, milliseconds and
optional reason. Counts exclude the extra increment in `finalize_testing`.
A clean exit with zero checks or no summary is a `SKIP`. The nine suite
launchers and local `preupdate.test` are `INCOMPARABLE`. Both drivers pass
`-timeout 1` to `soak.test`.

The C run exits 1 on failure, including timeouts. Compare even if either
sweep exits 1. Comparison lists outcome differences and same-outcome count
differences separately, returning 1 for either difference or any failure.
Missing, duplicate or unexpected result paths return 2. Run the tooling
tests with `python3 -B src/tests/tcl/test_c_baseline.py`.

#### Selecting files

`--category` accepts a manifest tag or `all` for all three categories.
Within that selection,
`--filter SUBSTR` matches a case-sensitive substring of the basename.
An explicit filter with no matches exits 2, including under `--gate strict`.
Selection then applies `--pct P` (an evenly spaced sample rounded up),
`--limit N` (the first N), and finally `--shard I/N` (a contiguous,
zero-based slice). A shard can legitimately be empty.

```bash
bin/TclTestDriver --filter alterqf.test --gate strict
bin/TclTestDriver --category tcl-internal --filter eqp.test  # Reproduce the DISTINCT plan differences
bin/TclTestDriver --category tcl-perf --filter autoindex1.test
bin/TclTestDriver --category all --filter autoindex --limit 2
```

For a backlog group in task **9.4.8.f**, select the exact paths by their
status citation. These groups span both opt-in categories. The following
example runs the first group and leaves failures visible.

```bash
awk -F '\t' 'NR==FNR { if ($3=="9.4.8.f.1") wanted[$2]=1; next }
             $2 in wanted' src/tests/tcl/STATUS.txt src/tests/tcl/MANIFEST.txt > bin/tcl-f1.txt
bin/TclTestDriver --category all --manifest bin/tcl-f1.txt
```

Other flags accepted by the driver (see `src/tests/TclTestDriver.pas`):

- `--manifest PATH` — point at an alternate manifest
- `--fail-log-dir DIR` — write a per-test log on FAIL
- `--build PROFILE` — load an alternate engine `.so`
  (e.g. `threadsafe`, `memdebug`)
- `--permutation NAME` — apply a named runtime permutation
- `--gate strict` — diff results against the committed `STATUS.txt`
- `--coverage` — opt-in opcode-coverage mode

---

## Quick start examples

Two ways to drive the Pascal port: link against the `passqlite3*` units
from your own program, or pipe SQL through the `passqlite3` shell binary.
Both examples match the canonical SQLite quickstart at
<https://www.sqlite.org/quickstart.html>; see
[`src/tests/DiagSampleProg.pas`](src/tests/DiagSampleProg.pas) for a fuller
sample (prepare/step, bind, callback) that is run side-by-side against the
C reference for byte-identical transcripts.

### 1. From Pascal code

```pascal
{$I passqlite3.inc}
program QuickStart;

uses
  SysUtils,
  passqlite3types, passqlite3util, passqlite3os,
  passqlite3pcache, passqlite3pager, passqlite3wal,
  passqlite3btree, passqlite3vdbe, passqlite3codegen,
  passqlite3parser, passqlite3vtab,
  passqlite3main;

function PrintRow(pArg: Pointer; nCol: i32;
  argv, colv: PPAnsiChar): i32; cdecl;
var
  i: i32;
  pCol, pVal: PPAnsiChar;
begin
  pCol := colv; pVal := argv;
  for i := 0 to nCol - 1 do begin
    if pVal^ = nil then
      WriteLn(pCol^, ' = NULL')
    else
      WriteLn(pCol^, ' = ', pVal^);
    Inc(pCol); Inc(pVal);
  end;
  WriteLn;
  Result := 0;
end;

var
  db: PTsqlite3;
  pErr: PAnsiChar;
begin
  if sqlite3_open(':memory:', @db) <> SQLITE_OK then Halt(1);
  pErr := nil;

  sqlite3_exec(db,
    'CREATE TABLE t(a INTEGER, b TEXT);'#10 +
    'INSERT INTO t VALUES(1, ''one''), (2, ''two''), (3, NULL);',
    nil, nil, @pErr);
  if pErr <> nil then begin sqlite3_free(pErr); pErr := nil; end;

  sqlite3_exec(db, 'SELECT a, b FROM t ORDER BY a;',
               @PrintRow, nil, @pErr);
  if pErr <> nil then sqlite3_free(pErr);

  sqlite3_close(db);
end.
```

Compile alongside the rest of the suite via `src/tests/build.sh`, or copy
the `fpc` invocation from there. No `libsqlite3.so` is required at run
time — the binary is pure Pascal.

For a prepared-statement / bind / step variant, see
`RunSample_Pas_BindInsert` in `src/tests/DiagSampleProg.pas:186`.

### 2. From the CLI

`src/tests/build.sh` produces `bin/passqlite3`, the Pascal port of
SQLite's command-line shell. Run `bin/passqlite3 :memory: ".help"`
to list its dot-commands.

```bash
# Run a one-shot SQL string against an on-disk database:
bin/passqlite3 demo.db \
  "CREATE TABLE t(a INTEGER, b TEXT);
   INSERT INTO t VALUES(1,'one'),(2,'two'),(3,NULL);
   SELECT * FROM t;"
```

Output:

```
1|one
2|two
3|
```

Or pipe SQL into an in-memory database:

```bash
echo "SELECT 1+1, 'hello';" | bin/passqlite3 :memory:
```

---

## Porting phases

| Phase | Contents | Status |
|-------|----------|--------|
| 0 | Infrastructure (inc, types, csqlite3, build scripts) | ✅ Done |
| 1 | OS abstraction (VFS, POSIX locks, mutexes) | ✅ Done |
| 2 | Utilities (varint, hash, printf, random, UTF) | ✅ Done |
| 3 | Page cache + Pager + WAL | ✅ Done |
| 4 | B-tree | ✅ Done |
| 5 | VDBE bytecode interpreter | ✅ Done |
| 6 | Code generators (SQL → VDBE) | 🚧 All 1,030 EXPLAIN checks pass. Feature gaps remain. |
| 7 | Parser (tokenizer + Lemon grammar) | ✅ All listed tasks complete |
| 8 | Public API | 🚧 Allocator size reporting and lookaside handling still differ from C. |
| 9 | Differential testing and fuzzing | 🚧 The selected Tcl sweep had 41 skips. A full rerun is pending. |
| 10 | CLI (`passqlite3shell.pas`) | 🚧 Dot-command parity and line editing need follow-up. |
| 11 | Benchmarks (Pascal `speedtest1` port) | ✅ All listed tasks complete |
| 12 | Performance optimisation | 🚧 Initial profiling is complete. Further VDBE optimisations remain. |
| 13 | Coverage-guided fuzzing (AFL) | 🚧 Driver and scripts added. AFL verification and a 24-hour run are pending. |

See [`tasklist.md`](tasklist.md) for individual tasks and known differences from SQLite.

---

## References

- SQLite upstream: <https://sqlite.org/src/>
- SQLite file format: <https://sqlite.org/fileformat.html>
- SQLite VDBE opcodes: <https://sqlite.org/opcode.html>
- D. Richard Hipp et al., SQLite, public domain.
