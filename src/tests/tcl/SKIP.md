# Tcl test deferrals and harness coverage

See [STATUS.txt](STATUS.txt) for current gate tags. The driver attempts
every selected file. A clean run without reported checks is a `SKIP`,
even for a `pas-strict` file. A watchdog timeout is a `FAIL`.

All `tcl-feature` files are tagged `pas-strict`. The
[driver](../TclTestDriver.pas) gives slow files individual timeouts based
on measured runs. Omit `--timeout` to use these defaults.

The 9.4.4.b and 9.4.4.b.2 sections below record historical sweep results.
Their failure reports and pending tasks describe the fixture at that time.

Bootstrapped under task **9.4.4.a**; re-curated under **9.4.4.b**;
re-swept under **9.4.4.b.2** (see the 9.4.4.b.2 re-sweep note at the
bottom — most of the original SKIP entries now *run* and several
PASS).  Format:

    - **<path>** — <reason>.  Cite: <Phase X.Y bullet | unported helper | etc.>

**Policy (added 2026-06-09):** every entry must carry an explicit
**RECHECK** gate — a tasklist bullet, divbug number, or sweep task on
whose close the entry is re-probed.  A skip with only a *condition*
("once X lands") and no gate is a permanent skip: nobody comes back to
check whether the condition fired.  Proof: select4.test and printf.test
sat in the long-running section after their blocking divbugs (84/86)
closed, and both turned out to already PASS.

## Tester-shim helpers in the 9.4.4.b sweep

- **../sqlite3/test/insert.test**       — needs `ifcapable`, `catchsql`,
  `do_catchsql_test`, `integrity_check`, `finish_test` (all landed
  g.1..g.5).  9.4.4.b re-sweep: now **hangs** past `insert-1.3` (60s
  driver timeout fires).  Reclassified as engine divergence —
  see **9.4.divbug.7** in `tasklist.md`.  Kept here for the
  re-sweep gate but should move out once divbug.7 is rooted.
  RECHECK on 9.4.4.c.
- **../sqlite3/test/update.test**       — shim helpers all landed; still
  needs `reset_db` (sub-command for fresh DB rebuild used between
  major test groups) and `do_eqp_test` (9.4.2.g.6).  9.4.4.b
  re-sweep: 34 errors / 128 tests with `SOURCE-ERROR: invalid
  command name "reset_db"` at the end.  Most failures are
  **9.4.divbug.4** (out-of-memory) and **9.4.divbug.2** (truncated
  error messages).  Cite: 9.4.2.g.6 bullet (`do_eqp_test` pending)
  and new sub-task for `reset_db`.  RECHECK on 9.4.2.g.6 close
  (and see 9.4.divbug.12 — the b.2 re-sweep SIGSEGV).
- **../sqlite3/test/delete.test**       — shim helpers all landed.
  9.4.4.b re-sweep: 1 error / 23 sub-tests; SOURCE-ERROR is
  `unknown subcommand "one"` — the `db one` sub-command (single-row
  shortcut over `db eval`) is still unported (PasTclSqlite.pas;
  follow-up to 9.4.2.d..f).  Close to PASS once `db one` lands.
  RECHECK on the 9.4.2.d..f follow-up close.
- **../sqlite3/test/index.test**        — shim helpers landed.
  9.4.4.b re-sweep: **segfaults** at `index-3.3` after surfacing
  **9.4.divbug.3** (schema columns) on `index-1.1c/1.1d`.  Crash
  reclassified as **9.4.divbug.8**.  RECHECK on divbug.8 close.
- **../sqlite3/test/lastinsert.test**   — shim helpers landed.
  9.4.4.b re-sweep: **segfaults** at `lastinsert-1.1w` (64-bit
  rowid variant).  Reclassified as engine divergence
  **9.4.divbug.9**.  RECHECK on 9.4.4.c.
- **../sqlite3/test/boundary1.test**    — shim-complete after
  9.4.2.g.5 (`working_64bit_int`).  9.4.4.b re-sweep: **runs**
  (1511 sub-tests) but 1481/1511 fail with empty result on
  large-rowid range queries.  Reclassified as engine divergence
  **9.4.divbug.10**.  RECHECK on 9.4.4.c.

## Promoted to PASS under 9.4.4.b (no longer in SKIP)

- **../sqlite3/test/cast.test** — ~~vacuous PASS via the old
  `ifcapable` stub that unconditionally executed BODY~~.
  **RESOLVED 2026-06-09:** `ifcapable` gained real expression
  evaluation (tester_min.tcl, unset caps default to enabled);
  cast.test now runs 134 real sub-tests and PASSes.
- **../sqlite3/test/reindex.test** — ~~same vacuous-PASS pattern~~.
  **RESOLVED 2026-06-09:** runs 33 real sub-tests, PASSes (e_reindex
  115 sub-tests likewise).

## 9.4.4.b shim-completeness note

After landing g.1..g.5 + g.7 every helper in the original SKIP
list is shim-complete; remaining failures fall into:

  - engine divergences (divbug.1..5, 7..10) — listed as
    `9.4.divbug.*` bullets in `tasklist.md`;
  - missing `db` sub-commands (`db one`, `reset_db`) — port-side
    follow-ups to 9.4.2.d..f, *not* shim limitations;
  - the lingering `do_eqp_test` helper (9.4.2.g.6) which only
    `update.test` depends on inside the 10-test set.

## `*_common.tcl` source-include helpers — 9.4.2.g.13 audit

Upstream `.test` files use `source $testdir/<name>_common.tcl`. The
driver initially points `::testdir` at `src/tests/tcl/`. When a test
sets it to the upstream directory, the driver preserves that path
across the `tester.tcl` substitution.

Audited every `../sqlite3/test/*_common.tcl` (note: there is **no**
`incrblob_common.tcl` upstream — incrblob tests inline their helpers).

### Local helpers in `src/tests/tcl/`

- **wal_common.tcl** — pure Tcl: `expr` / `binary` / `file` / `open`
  arithmetic + WAL header checksum helpers.  `set_tvfs_hdr` /
  `incr_tvfs_hdr` reference the `tvfs` testvfs command, but only
  inside proc bodies. The `shm` subcommand is still missing in
  `TestModuleVfs.pas`. RECHECK **9.4.8.f.4** for the WAL tests.
- **fuzz_common.tcl** — pure-Tcl SQL fuzz generators; at source time
  only opens `fuzzy.log` and defines procs.  `do_fuzzy_test` uses
  `do_test` / `execsql` / `subst` (all in tester_min.tcl).
- **fts3_common.tcl** — staged under **9.4.divbug.61**.
  `TestModuleFts3.pas` registers `sqlite3_fts3_may_be_corrupt`.
  The promoted `fts3corrupt6`, `fts4check` and `fts4merge` tests
  source the helper from the upstream directory.

### Other upstream helpers

- **malloc_common.tcl** — `tester_min.tcl` implements `do_malloc_test`
  and the passive form of `do_select_test`. Its `do_faultsim_test`
  runs each body once without injecting faults. RECHECK **9.4.2.g.13.a**
  against the fault loops in `malloc_common.tcl` (lines 121 and 326).
- **lock_common.tcl** — `do_multiclient_test` / `launch_testfixture` /
  `testfixture` need a child `testfixture` process,
  `sqlite3_test_control_pending_byte`, and `permutation`.
  RECHECK **9.4.8.f.1** for `external_reader.test` and **9.4.8.f.4**
  for `wal.test`.
- **bc_common.tcl** — `bc_find_binaries` / `do_bc_test` need
  `launch_testfixture` + `testfixture` (backwards-compat against
  historical binaries). RECHECK **9.4.8.f.1** for `backcompat.test`.
- **pg_common.tcl** — `package require Pgtcl`, connects to a live
  Postgres at source time, and **redefines** `execsql` to route to
  pg_exec.  Not a SQLite-side helper at all (used only to regenerate
  golden `.test` files).  Cite: not applicable — out of scope for the
  pas-sqlite3 sweep.
- **thread_common.tcl** — `run_thread_tests` skips threaded checks
  when the fixture lacks `sqlthread`. RECHECK **9.4.port.threads**.

## 9.4.4.b.2 re-sweep result

Re-ran the 10-test set under `bin/TclTestDriver` after fixing the
driver's relative-path regression (see the 9.4.4.b.2 divbug bullets
in tasklist.md).  Every original SKIP entry is now shim-complete *and*
runs to completion or further:

- **numcast.test** — now **PASS 51/51** (divbug.5 fixed).  Removed
  from the SKIP gate.
- **lastinsert.test** — now **PASS 6/6** (divbug.9 fixed).  Removed.
- **insert.test** — now **runs** 36 sub-tests, 3 errors (divbug.7
  hang fixed); remaining fails are divbug.14/.15 + a `source`-time
  `can't read "AUTOVACUUM"` (the test reads `$AUTOVACUUM` from the
  shim — `tester_min.tcl` should `set ::AUTOVACUUM 0`).  Stays as a
  divergence-gated entry, not a shim gate.
- **index.test** — now **runs** 101 sub-tests, 11 errors (divbug.3
  + .8 crashes fixed); remaining are divbug.14 error-text +
  `sqlite3_db_config` SOURCE-ERROR (unported test command).
- **delete.test** — now **runs** 49 sub-tests, 2 errors; the old
  `db one` blocker is gone; remaining are divbug.15 + a
  `sqlite3_connection_pointer` SOURCE-ERROR (unported test command).
  (CTAS-blocker fixed by 9.4.divbug.39.)
- **update.test** — now SIGSEGVs at `update-17.10` — new
  **9.4.divbug.12**.
- **boundary1.test** — empty-result (divbug.10) fixed; now fails on
  row *ordering* — new **9.4.divbug.13**.

Remaining shim/test-command gaps surfaced (port-side follow-ups,
not divergences): `sqlite3_db_config`, `sqlite3_connection_pointer`,
and `set ::AUTOVACUUM` in `tester_min.tcl`.

## Implemented shim helpers

The original sweep needed these helpers from [tester_min.tcl](tester_min.tcl).

| Task | Helpers |
| --- | --- |
| 9.4.2.g.1 | `ifcapable` evaluates capability expressions. |
| 9.4.2.g.2 | `catchsql` and `do_catchsql_test` capture and check SQL errors. |
| 9.4.2.g.3 | `finish_test`, `forcedelete` and `delete_file` handle reporting and cleanup. |
| 9.4.2.g.4 | `integrity_check` checks the result of `PRAGMA integrity_check`. |
| 9.4.2.g.5 | `working_64bit_int`, `presql` and `omit_test` support test setup and selection. |
| 9.4.2.g.6 | `do_eqp_test` compares `EXPLAIN QUERY PLAN` output. |
| 9.4.2.g.7 | `do_realnum_test` checks numeric results. |
