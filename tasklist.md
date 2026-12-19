# pas-sqlite3 — Remaining Task List

Port of **SQLite 3** (D. Richard Hipp et al., public domain) from C to Free Pascal.
Source of truth: `../sqlite3/` (the original C reference — the upstream split
source tree under `../sqlite3/src/*.c`). The amalgamation is **not used** by
this project, neither as a porting reference nor as an oracle build input.
Inspiration for structure, tone, and workflow: `../pas-core-math/`, `../pas-bzip2/`.

REMEMBER: You are porting code. DO NOT RANDOMLY ADD TESTS unless you are looking for a specific bug. If you are porting existing tests in C, mention the origin of the test that you are porting.

If you don't have a house, you wont have a water leak in your house. If you build a house, you will not destroy the house because it has a water leak. If you can not solve the water leak, you'll keep the house and take note to fix it in a day that you can fix.

DO NOT default to the same work pattern as recent commits without questioning whether actually move the project forward.

BEFORE TRYING TO FIX A BUG, LOOK AT THE ORIGINAL C IMPLEMENTATION!!!

BEFORE STARTING TO PORT A NEW FUNCTION OR PROCEDURE, CHECK IF THIS FUNCTION ALREADY EXISTS AND IS NOT A STUB.

Goal: **behavioural and on-disk parity with the C reference.** The Pascal build
must (a) produce byte-identical `.db` files for the same SQL input, (b) return
identical query results, and (c) emit the same VDBE bytecode for the same SQL.
Any deviation is a bug in the port, never an improvement.

Important: At the end of this document, please find:
* Architectural notes and known pitfalls
* Per-function porting checklist
* Key rules for the developer

> Closed tasks/bugs are intentionally terse — full postmortems live in git
> history. Re-open a bullet (flip `[X]` → `[ ]`) and re-add detail only if the
> symptom returns.

---

## Working on this codebase (orientation for new contributors)

Correctness is defined **differentially against the C oracle**, not by hand-written
assertions.  Two gates matter:

* `bin/TestExplainParity` — the **bytecode** gate.  **1026/1026** SQL
  statements emit byte-identical VDBE vs C as of 2026-05-06 (a3).
* `src/tests/Diag*.pas` (`DiagOps`, `DiagCast`, `DiagFunctions`, `DiagWindow`,
  `DiagTxn`, `DiagFeatureProbe`, …) — the **runtime** gates.  Each probe pins a
  narrow runtime divergence to a numbered "Open Bugs" bullet.  When a Diag
  starts passing, tick the bullet.

Build with `src/tests/build.sh` and run binaries with
`LD_LIBRARY_PATH=src/ bin/<TestName>`. Inspect the C library used by
`csqlite3.pas` with `LD_LIBRARY_PATH=src/ bin/TestSmoke --compile-options`.
The upstream shell and Tcl testfixture have their own compile options.

FPC porting traps that recur often enough to call out up-front:

* Free Pascal identifiers are case-insensitive, so `var pPager: PPager` collides
  with the type name — rename the local (e.g. `pPgr`).  Same pattern with
  `pgno: Pgno` → `pg: Pgno`.
* `pager_error` collides with the `PAGER_ERROR` constant — always call
  `pagerSetError`.
* `var pTrigger: PTrigger` shadows a record field — rename to `pTrg`.
* The token `TK_GT` collides; use `TK_GT_TK` (and `WO_GT_WO`) when porting C arms.
* Never commit binaries from `bin/` (or `*.o`, `*.ppu`); `git rm --cached` if
  one slipped in.

---

> Closed-task postmortems live in git history.  This file keeps task IDs +
> one-line outcomes + key cites only.

## Phase 5 — carry-overs

- [X] **5.7.b** PMA disk-spill port COMPLETE
  - [X] **5.7.b.1** Sorter struct decls
  - [X] **5.7.b.2** Temp-file plumbing
  - [X] **5.7.b.3** `PmaWriter`
  - [X] **5.7.b.4** `PmaReader` read primitives
  - [X] **5.7.b.5** In-memory engine rebased 1:1 onto C
  - [X] **5.7.b.6** `MergeEngine` aTree[] tournament
  - [X] **5.7.b.7** Single-threaded `IncrMerger`
  - [X] **5.7.b.8** Tree build + merge setup
  - [X] **5.7.b.9** Public-API PMA arms wired
  - [X] **5.7.b.10** Verify

---

## Phase 6 — Code generators (close the EXPLAIN gate)

> TestExplainParity reports **1026 / 1026 PASS** as of 2026-05-06 (a3).

- [X] **6.8.0..6.8.6** Pragma vtab register, GenerateConstraintChecks
- [X] **6.8.1** sqlite3Update
- [X] **6.9** sqlite3VdbeRecordCompare / FindCompare full bodies in btree.pas
- [X] **6.24** Aggregate-with-ORDER-BY codegen
- [~] **6.26** Window functions (window.c). DiagWindow: 0 divergences. Reopen if DiagWindow regresses.
- [X] **6.27** schema-mutation + statistics
- [~] **6.28** sweep — re-search for "stub" in the pascal source code and port from C to pascal in full any function or procedure still marked as "stub" that was missed (catch-all). OP_Vacuum, BtreeIncrVacuum done; incrVacuumStep / relocatePage / modifyPagePointer not ported (gated on productive ptrmap). Inventory landed at `src/tests/STUB_INVENTORY.md` (originally 21 actionable entries: 7 high / 6 med / 8 low; after the 6.28.x audit passes + 2026-06-09 re-audit: **0 actionable** — #4 landed in 6.28.4, #13 PMA disk-spill landed in 5.7.b with SORTER_PMA_ENABLED=True; remaining markers are stale banners or faithful INTENTIONAL no-ops). One small high-priority entry ported in 6.28 commit (`pas_openDirectory`, os_unix.c:3874..3894 → src/passqlite3os.pas:2331). Doable subtasks for the remaining six high-priority stubs (each cites the open Phase-6/9 bullet it blocks; see STUB_INVENTORY.md for full Pascal/C citations):
  - [X] **6.28.1** `whereLoopAddVirtual` deeper arms
  - [X] **6.28.2** `sqlite3OpenTableAndIndices` full body
  - [X] **6.28.3** `sqlite3NestedParse` body ported
  - [X] **6.28.4** `sqlite3AddColumn` drift arms
  - [X] **6.28.5** `sqlite3LimitWhere`
  - [X] **6.28.6** `OP_IntegrityCk` body + `sqlite3BtreeIntegrityCheck`
  - [X] **6.28.6.b** Higher-level `PRAGMA integrity_check` walk arms
  - [X] **6.28.6.a** PRAGMA integrity_check/quick_check wired to emit real
  - [X] **6.28.6.c** vtab xIntegrity dispatch
    - [~] **6.28.6.c.1** ~~FK referential walk~~ DROPPED 2026-05-13 — phantom cite (integrity_check carries no FK walk; PRAGMA foreign_key_check is separate). Archive.
    - [X] **6.28.6.c.2** vtab `xIntegrity` dispatch
  - [X] **6.28.7** `getRowTrigger` / `codeRowTrigger`
  - [X] **6.28.8** Audit pass on high-priority STUB_INVENTORY entries
  - [X] **6.28.9** Medium-priority audit pass
  - [X] **6.28.10** Low-priority audit pass

### Closed bugs (kept as ticked stubs)

- [X] **6.10** TestExplainParity closed
- [X] **6.11** PRAGMA page_count + DROP TABLE remaining gap closed
- [X] **6.12** sqlite3Pragma full port
- [X] **6.13** `pragma_foreign_key_list(s.name)`
- [X] **6.14** Compound `SELECT … FROM sqlite_schema … UNION ALL …`
- [X] **6.15** TestExplainParity transient regression
- [X] **6.16** Multi-vtab LEFT-JOIN + multi-aggregate AV
- [X] **6.17** OR-decomposed Case-5 codegen + LIKE/GLOB range-bound prefix
- [X] **6.18** pcachetrace / memtrace trampoline AV when sink is non-nil
- [X] **6.19** `.open --deserialize`
- [X] **6.20** Shim-VFS re-init chain corruption
- [X] **6.21** `-memtrace` silent
- [X] **6.22** Safe-mode error-prefix gap
- [X] **6.23** `sqlite3_open_v2` doesn't honor `file:` URI filenames
- [X] **6.29 / 6.29.followup** `sum(b) OVER
- [X] **6.30** unix VFS iVersion bumped to 3
- [X] **6.31** unix-VFS locking-style shims
- [X] **6.13.B.11** `.expert` `(no new indexes)`

### Open Bugs (re-opened 2026-05-11)

- [X] **6.32** DiagTxn savepoint-rollback hang

### 6.40 — Unported feature/extension gaps surfaced by Tcl sweep (2026-05-22)

> Each bullet is a Tcl `.test` failure whose *root cause is a missing ported
> feature*, not a runtime divergence. Counts are occurrences across the
> 2026-05-22 full-suite run (612 pass / 347 fail). "ENGINE" = real library
> feature to port; "EXT" = loadable/test extension to register; "HARNESS" =
> testfixture-only Tcl command. Port the C source 1:1 as usual; for HARNESS
> entries the C lives in `../sqlite3/src/test*.c` and is registered through the
> Tcl bridge (`src/tests/tcl/testmodules/`), not the engine.

- [~] **6.40.1** **FTS3/FTS4 full-text search** (ENGINE/EXT, XL; ~21 kLOC across `../sqlite3/ext/fts3/`). All of fts3.c/fts3_*.c ported into `src/passqlite3fts3.pas` and auto-registered from `sqlite3Fts3Init` at openDatabase (.a..o all DONE). fts3/fts4/fts4aux/fts3tokenize modules + fts3_tokenizer(_test) funcs + the fts3_test.c Tcl harness all live; the `fts3` capability is flipped on. Core FTS works (35 fts .test files PASS pas-strict + basic MATCH/phrase/NEAR/snippet/offsets/matchinfo/prefix/aux all green, oracle-diff'd). STAYS `[~]`: ~50 fts files remain pas-soft on three documented residual classes — (1) order=desc doclist hang/corruption (6.40.1.o.1), (2) heavy-segment-merge build perf timeouts (6.40.1.o.2), (3) assorted per-file edge cases (6.40.1.o.3). Reopen-to-strict as those residuals close.
  - **Cluster A — tokenizer subsystem (the easy wins; entirely independent of the 12 kLOC segment/vtab core).** Each item drives the `sqlite3_tokenizer_module` vtable directly, so each is unit-testable in isolation against the C oracle via a small `DiagFts3Tok` probe — no FTS vtab needed. Landing all of Cluster A flips the two biggest buckets: `fts3_tokenizer_test` (77) and `fts3tokenize` (2).
    - [X] **6.40.1.a** ABI skeleton landed in new unit
    - [X] **6.40.1.b** `fts3_hash.c` ported
    - [X] **6.40.1.c** `fts3_tokenizer1.c` 1:1
    - [X] **6.40.1.d** `fts3_porter.c` 1:1
    - [X] **6.40.1.e** `fts3_unicode2.c` ported verbatim
    - [X] **6.40.1.f** `fts3_unicode.c` "unicode61" tokenizer ported
    - [X] **6.40.1.g** fts3_tokenizer.c ported into passqlite3fts3.pas
    - [X] **6.40.1.h** `fts3_tokenize_vtab.c` ported into passqlite3fts3.pas
    - [X] **6.40.1.i** `fts3_expr.c` ported into passqlite3fts3.pas
    - [X] **6.40.1.j** `fts3_write.c`
    - [X] **6.40.1.k** fts3.c fts3/fts4 vtab module ported into
      - [X] **6.40.1.k.1** FTS4 key=value option parser ported
      - [X] **6.40.1.k.2** %_docsize/%_stat DDL in fts3CreateTables
      - [X] **6.40.1.k.3** FTS4 feature tests run under the cap flip
    - [X] **6.40.1.l** `fts3_snippet.c` ported into passqlite3fts3.pas
    - [X] **6.40.1.m** `fts3_aux.c` ported into passqlite3fts3.pas
    - [X] **6.40.1.n** `fts3_term.c` ported
    - [X] **6.40.1.o** Wiring + cap flip + sweep DONE
      - [X] **6.40.1.o.1** order=desc / docid-update doclist residual CLOSED
        - [X] **6.40.1.o.1.1** TestFts3DescUpdate.pas added
        - [X] **6.40.1.o.1.2** Reverse-poslist reader, not pending arm: final
        - [X] **6.40.1.o.1.3** Fixed `fts3ReversePoslist`
        - [X] **6.40.1.o.1.4** Promoted fts4docid + tkt-bdc6bbbb38 + orderby7
        - [X] **6.40.1.o.1.5** fts3aa-10.1 fixed → pas-strict
      - [X] **6.40.1.o.3** misc per-file FTS edge-case fails
        - [X] **6.40.1.o.3.1** corruption-detection: fts3corrupt +
        - [X] **6.40.1.o.3.2** fault-injection/OOM: all three demoted with
        - [X] **6.40.1.o.3.3** eval output: fts3snippet + fts3rank PASS
        - [X] **6.40.1.o.3.4** content/notindexed/external-content: all
        - [X] **6.40.1.o.3.5** DDL: fts3drop + fts3dropmod PASS
        - [X] **6.40.1.o.3.6** conflict/upsert + misc: all demoted with cause
        - [X] **6.40.1.o.3.7** fts3 acceptance-suite chunks
        - [X] **6.40.1.o.3.8** fts3shared
    - [X] **6.40.1.p** Replaced 5 libc externals in passqlite3fts3.pas with
    - [X] **6.40.1.p.2** DONE
      - [X] **6.40.1.p.2.1** `passqlite3util.pas`: removed
      - [X] **6.40.1.p.2.2** Removed `libc_strcmp`/`libc_atoi`
      - [X] **6.40.1.p.2.3** Removed strlenC/strcmpC/strncmpC/memcmpC
      - [X] **6.40.1.p.2.4** Removed strlenC/strcmpC/memcmpC externals
      - [X] **6.40.1.p.2.5** spellfix: strlen→StrLen
      - [X] **6.40.1.p.2.6** Replaced libc_qsort external with `fts3Qsort`
- [X] **6.40.2** ICU extension
- [X] **6.40.3** preupdate_hook
- [~] **6.40.4** Loadable extensions for `load_static_extension` — DONE: extended the existing aExtension[] table (TestModuleTest1.pas:581 tclLoadStaticExtensionCmd, mirrors test1.c:8406) from 11→23 names by wiring the already-ported sqlite3*Init shims: series/spellfix/closure/csv/fuzzer/prefixes/randomjson/appendvfs/amatch/nextchar/remember/unionvtab. All now load (was "no such extension"). prefixes/fuzzer1/fuzzer2/json108 now PASS; series/csv/spellfix/closure/randomjson/appendvfs load OK but tests still FAIL on deeper pre-existing engine bugs (tabfunc01 hangs at 1.7 4-arg series-arg rejection; join8 SIGSEGV at 9000; csv01/spellfix2/json106 deeper). All flagged tests were baseline-FAIL (errored on the first `load_static_extension` line), so no NEW pas-strict regression. TODO: port `register_fs_module` (vtabH, test_fs.c 920L) + `register_schema_module` (test_schema.c 367L) — full vtab-module ports (tracked as 9.4.port.fs-schema-vtab). (`echo` already works via register_echo_module, test8.c; swarmvtab2 PASS.)
- [X] **6.40.5** `sqlite3_prepare_v3` Tcl trampoline
- [~] **6.40.6** Crash/pager/IO harness cmds. DONE: `btree_pager_stats` (test3.c:147→TestModuleTest1; needed engine `sqlite3PagerStats` pager.c:6854 + `sqlite3PcacheGetCachesize` pcache.c:855 + new `Pager.nRead` field & PAGER_INCR at pager.c:3068); `sqlite3_pager_refcounts` (test1.c:6558); `pcache_stats` (test1.c:7573 + engine `sqlite3PcacheStats` pcache1.c:1261); `uses_stmt_journal` (test1.c:3060); `extra_schema_checks` (test1.c:7522); `file_control_powersafe_overwrite` (test1.c:7190); pure-Tcl `catchcmd`/`catchsafecmd`/`catchcmdex`/`dumpbytes` (tester.tcl:821-871) + `allcksum` (tester.tcl:2145) into tester_min.tcl. Results: cache.test 2→189 subtests (4 residual = pre-existing PRAGMA cache_size=0 readback bug), incrblob 12→7 err, pcache.test/fkey8.test PASS, ioerr2 now PASSES in full (residual ioerr2-6 fixed: unixAccess was missing the SimulateIOError(return SQLITE_IOERR_ACCESS) injection, os_unix.c:6888). No NEW pas-strict regression (cache/incrblob were already baseline-FAIL stale-strict; both improved). TODO: port `crash_on_write` (test6.c:984, needs devsym VFS test_devsym.c); `btree_open` (test3.c:36 standalone Btree harness); `sqlite3_config_heap`/`mutex_counters`/`sorter_test_*`/`clock_seconds`/`isquick` (separate subsystems).
- [X] **6.40.7** Snapshot Tcl trampolines NOT registered
- [X] **6.40.8** Misc test SQL fns: added test_setsubtype/test_getsubtype to
- [~] **6.40.9** WAL/blob harness cmds: ported blob_reopen, wal_checkpoint_v2, mmap_warm, interrupt, is_interrupted, utf8_to_utf8 + utf8To8Inplace (TestModuleTest1.pas; test1.c:1824/5984/6005/7685/8734, test_hexio.c:306). incrblob3 29→4 err, badutf2/mmapwarm cmds pass. TODO: port quota_glob (test_quota.c VFS shim — large).

### 6.41 — Feature gaps surfaced by the 2026-06-09 empty-PASS audit

> The first three gaps affect coverage through `tester_min.tcl` capability
> flags. Check each feature against the relevant reference build before
> enabling it. For example, the original audit included shell-only options.

- [ ] **6.41.1** **Shared-cache mode** (ENGINE, L; btree.c shared-Btree
  path + table-lock machinery). Port is deliberately on the
  `SQLITE_OMIT_SHARED_CACHE` path — `sqlite3_enable_shared_cache` is an
  accept-and-ignore stub (passqlite3main.pas:5428). Oracle HAS shared
  cache. Gates `shared_cache=0` → empties shared3/4/6/7/8/A/B,
  sharedlock, vtab_shared, walshared, ioerr4/5, fts3shared, fts4merge4,
  notify2/3, thread001-005 and more (~13 zero-subtest PASS files + the
  thread family).
- [ ] **6.41.2** **mmap I/O** (ENGINE, M; pager xFetch/xUnfetch memory-map
  read path, os_unix mmap methods, PRAGMA mmap_size). Port treats
  SQLITE_MAX_MMAP_SIZE as 0 (tester_min.tcl:460 comment "mmap I/O not
  ported"); oracle has MAX_MMAP_SIZE=0x7fff0000. Gates `mmap=0` →
  empties mmap2, mmapcorrupt, bigmmap.
- [ ] **6.41.3** **rtree extension** (EXT, L; ext/rtree/rtree.c ~4.5 kLOC
  + geopoly). No rtree module exists anywhere in the Pascal sources.
  Only the local C shell has ENABLE_RTREE. Gates `rtree=0` → empties
  rtree.test (permutation driver) and contributes to vtabK skip.
  Port order/precedent: follow the fts3 module pattern
  (passqlite3fts3.pas, auto-registered at openDatabase).
- [X] **6.41.4 prerequisite** `src/tests/build_oracle.sh` builds the split-source
  library in isolation and verifies its cached inputs and binary. The local
  3.53.0 library reports 43 options via `bin/TestSmoke --compile-options`,
  the regular shell 54 and the Tcl testfixture 51.
- [X] **6.41.4** Compile-option reporting. `passqlite3ctime.pas` supplies
  one sorted table and lookup for the public API, SQL functions and pragma.
  The core now registers percentile functions (func.c:3365..3378). The
  deprecated APIs exist and autoinit is enabled. `OMIT_LOAD_EXTENSION`
  reflects the disabled `sqlite3_load_extension` shim. See README for
  differences from the 43-option linked library. TestPublicApi checks all
  rows against the API, upstream ctime.test passes 80/80 in the Tcl build.
  - [X] **6.41.4.a** Corrected `direct_read=0` exposes corrupt3 (12/12) and
    pageropt (15/15). Ported the SQLITE_TEST counters (pager.c, test1.c)
    and the omitted PAGER_GET_NOCONTENT arm (pager.c:5599..5614).
  - [ ] **6.41.4.b** Align remaining engine defaults with the linked library.
    Check the zero initial page-cache allocation against global.c's 20
    and uncapped hash growth against hash.c:117's 1024-byte cap. The
    worker-thread limit is 8 but the sorter still runs single-threaded.
    - [X] Function arguments use `SQLITE_MAX_FUNCTION_ARG=1000` for
      `aHardLimit`, registration, compile options and the Tcl fixture.
      Scalar calls now check each argument for constant folding (expr.c:5414).
      TestRegistration exercises 33, 128, 256 and 1000 arguments. Upstream
      sqllimits1 passes 3116/3116 and func-26 passes all 6 registration cases.
    - [ ] Recheck wide calls when the C reference changes. SQLite 3.53.0
      and Pascal both reuse the register for the constant after 32 column
      arguments (expr.c:5414,5444). This Tcl probe returns
      `100 81 81 82 82 83`. The expected result, also returned by Pascal
      before f59faf9, is `100 81 100 82 100 83`.
      ```tcl
      sqlite3 db :memory:
      db eval {CREATE TABLE t(x,y); INSERT INTO t VALUES(41,81),(42,82),(43,83)}
      puts [db eval "SELECT max([string repeat x, 32]100),min([string repeat y, 32]y) FROM t"]
      ```
  - [ ] **6.41.4.c** Implement direct overflow reads in `accessPayload`
    (btree.c:5257), then update both the registry and Tcl capability.
    The pager helper alone does not bypass the page cache.
  - [ ] **6.41.4.d** Investigate savepoint4.test crash children reporting
    `database disk image is malformed` from delay 7 and retrying indefinitely
    in isolated Tcl runs with `PAS_TCL_PKG_DIR` set. Reproduced before
    and after the PAGER_GET_NOCONTENT fix. Check the crash fixture and
    child settings before changing the pager.

> NOTE (2026-05-22): securedel.test failures are NOT an engine porting gap — the
> engine returns the correct `secure_delete` propagation when driven via the CLI;
> the residual `{1 0}` is a Tcl-bridge prepared-statement-caching interaction with
> codegen-time pragma side effects. Track separately if pursued.

---

## Phase 7 — Parser

- [X] **7.1.1** Schema initialisation
- [X] **7.1.2** sqlite3NestedParse full driver
- [X] **7.1.8** ATTACH / DETACH
- [X] **7.1.9** ALTER TABLE
- [X] **7.4b** TestBytecodeParity gate landed
- [X] **7.4c** TestVdbeTrace differential opcode-trace gate
- [X] **7.4d** WITHOUT ROWID runtime corruption
- [X] **7.4e** Bare-bareword INSERT → no-such-column error wired in resolver

---

## Phase 8 — Public API

Public-API gap analysis: `../sqlite3/src/sqlite.h.in` exports
~238 `sqlite3_*` symbols; the Pascal port currently exposes ~156.
Windows-only entry points (`sqlite3_win32_*`) and pure typedefs are excluded.

- [X] **8.4.1** sqlite3_test_control full varargs coverage
- [X] **8.2.1** sqlite3VdbeScanStatus + ScanStatusRange + ScanStatusCounters
- [X] **8.1.1** sqlite3_config / sqlite3_db_config full varargs coverage
- [X] **8.9.2** Carray / shared-cache / misc
- [X] **8.x** unixCurrentTimeInt64
- [X] **8.10** Public-API sample-program gate
- [X] **8.x.colneed** sqlite3_collation_needed callback fires
- [X] **8.x.memused** db^.pnBytesFreed dry-run accounting honoured
- [X] **8.x.limits** `DiagPubApi` checks the 30-byte LENGTH floor and
  `sqlite3_soft_heap_limit(0)` with and without a hard heap limit.
  - [X] `strftime` appends literal runs as in date.c:1430–1436,1569.
    `DiagPubApi` checks the length boundary and `sqllimits1.test` passes
    3116/3116, including 5.20–21.
  - [X] Oversized result names reach the parser (9.4.8.f.3.ad–ae).
  - [ ] Align default allocator size reporting globally (mem1.c:129–150,178–186,232).
    Pascal still uses `malloc_usable_size`. StrAccum now accounts for the
    reference allocator's ROUND8 locally. All 20 `group_concat` probes
    match, including rejection at 96 bytes and success at 100.
  - [ ] Account for lookaside capacity in StrAccum. Create k with one
    28-byte UNIQUE column name and then lower SQLITE_LIMIT_LENGTH to 30.
    `INSERT INTO k VALUES(1)` succeeds with the linked C library's default
    lookaside. With lookaside disabled, C reports SQLITE_TOOBIG, as do
    the C testfixture and Pascal (build.c:5480, printf.c:1084–1129).

---

## Phase 9 — Acceptance: differential + fuzz

> **a4 session 2026-06-04 (pas-soft sweep):** Verified-and-FIXED — `reservebytes` 3→0
> (full `sqlite3BtreeSetPageSize` port incl. `nReserveWanted`, btree.c:3069..3100; 7b5c5e0);
> `shell2` 10→3 / `shell3` 1→0 (CLI: `.header` abbrev, case-insens on/off, `-safe` auth,
> hexdb `%x` parse; c39a82a — NOTE shell tests need `TESTFIXTURE_HOME=$(pwd)/bin` or
> runtest.sh measures /usr/bin/sqlite3); `corrupt2` 3→1 (dup-index schema via INITFLAG_FreshLoad
> + flipped-page-type seek leaving *pRes=0, btree.c:5945; cd9b1ca); `e_fkey` 10→4
> (INSERT…SELECT into parent must keep isMultiWrite so sqlite3FkLocateIndex runs, insert.c:1018;
> 583ecfc).  WATER-LEAKS (root-caused, reverted, do NOT re-pick as quick wins):
> `pushdown-6.x` needs IN-RHS subroutine-dedup/bloom machinery (not yet implemented at codegen 74088; → 9.4.port.coroutine-from);
> `pushdown-3.6`/`select9-4.5` flatten a compound view C keeps as CO-ROUTINE (affinity restriction-17h);
> `aggnested-10.1` needs NameContext `pNC->nRef` correlation accounting (port uses bespoke passes
> that don't descend into expr-subqueries); `update-21.12` flattens a windowed CTE (no auto-idx/bloom);
> `corruptN-6.3`/`corruptK-3.3` need deeper btree cell-overflow / cursor-save corruption checks.
> Many other pas-soft files now pass (joinC, windowE, collate4, count, etc.) — tasklist notes stale.

Each 9.x lands a self-contained gate. Pascal differential tests use
`bin/libsqlite3.so` built from `../sqlite3/` by `src/tests/build.sh`.
Shell and Tcl comparisons use their respective reference programs.
Pascal output → C output diff is the only pass criterion; any deviation
is a port bug (see top of file).  All gates must run unattended under
`src/tests/build.sh` and exit non-zero on first divergence so CI catches
regressions without human triage.

### 9.1 `TestSQLCorpus.pas` — full SQL corpus differential

- [X] **9.1.1** Corpus inventory

- [X] **9.1.2** Oracle runner helper

- [~] **9.1.3** `TestSQLCorpus.pas` skeleton — iterate MANIFEST, run both oracles, byte-compare all four channels; first diverging file prints summary and exits non-zero. Gate: `bin/TestSQLCorpus` rc=0. Skeleton landed 2026-05-12; full coverage delivered by 9.1.3.followup.

- [X] **9.1.3.followup** Full MANIFEST coverage via `SQLLiteralExtractor.pas`

- [X] **9.1.4** Determinism scrub
  - [X] **9.1.divbug.1** RELEASE-without-SAVEPOINT errmsg
  - [X] **9.1.divbug.2** PRAGMA mmap_size / journal_mode output shape
  - [X] **9.1.divbug.3** DROP INDEX errmsg truncation
  - [X] **9.1.divbug.4..8** Five sites, single root cause

- [X] **9.1.5** Corpus status tags landed in `src/tests/corpus/STATUS.txt`

- [X] **9.1.6** Coverage check

### 9.2 `TestReferenceVectors.pas` — canonical `.db` snapshots

- [X] **9.2.1** Vector inventory

- [~] **9.2.2** Read-only parity probe — `bin/TestVectorReadOnly` + per-vector `*.queries.sql` (11 vectors). Bucket-A FIXED in 9.2.divbug.A (btreeBeginTrans wrflag gate); the unioned pas-skip list now covers bucket-F (autovacuum/incrvacuum), bucket-G (utf16), bucket-H (withoutrowid), bucket-I (wal/multipage/generated-column round-trip drift) and bucket-J (triggers round-trip crash) plus bucket-C/E for view-cte/partial-index — but those buckets affect 9.2.3/9.2.4 only.  RO probe today: gated=1 ok=1 diverged=0 skipped=10 rc=0; the actual fix lifted SQLITE_READONLY for every vector and the remaining skips are pre-existing non-RO bugs surfaced after bucket-A was lifted.

- [~] **9.2.3** Round-trip probe — `bin/TestVectorRoundTrip` + per-vector `<name>.mutate.sql` (11 mutators each exercising the vector's feature). Re-uses `CorpusOracle.ApplyHeaderMask`. Today (post-9.2.3.followup, cite-aware RT filter): gated=8 ok=8 diverged=0 skipped=3 rc=0.  Remaining skips: autovacuum (bucket-L, also bucket-B for schema-change), incrvacuum (bucket-L), utf16 (bucket-M, also bucket-K for RO).  Bucket-A umbrella lifted; bucket-I (4-vector RT cell-layout drift) closed; bucket-J (triggers RT crash) closed.

- [~] **9.2.4** Schema-change probe — `bin/TestVectorSchemaChange` + per-vector `<name>.schema.sql` (8 vectors). Opens RW so does NOT inherit bucket-A; surfaced 4 new buckets (B/C/D/E — see 9.2.divbug.* below). 9.2.divbug.C closed (view-cte rename arm), 9.2.divbug.E closed (partial-index RENAME COLUMN aColExpr pin), but both view-cte and partial-index still hit bucket-B at the trailing VACUUM so they stay pas-skip. Today: gated=1 ok=1 diverged=0 skipped=7 rc=0.

- [X] **9.2.5** Vector regen script
  - [X] **9.2.divbug.A** RO-open trips `SQLITE_READONLY`
  - [X] **9.2.divbug.F** PRAGMA auto_vacuum returns 0 on RO-open
  - [X] **9.2.divbug.G** PRAGMA encoding garbled on UTF-16 RO
  - [X] **9.2.divbug.H** WITHOUT ROWID count(*) fast path → CORRUPT
  - [X] **9.2.divbug.I** Round-trip cell-layout drift
  - [X] **9.2.divbug.J** Round-trip trigger-fire EAV
  - [X] **9.2.divbug.B** Bare `VACUUM;` EAccessViolation
  - [X] **9.2.divbug.C** ALTER TABLE RENAME on VIEW-dependent table → EAV
  - [X] **9.2.divbug.D** CREATE INDEX on WITHOUT ROWID byte-different
  - [X] **9.2.divbug.E** RENAME COLUMN on partial-index byte-different
  - [X] **9.2.divbug.K** UTF-16 `hex()` byte-swapped
  - [X] **9.2.divbug.L** Auto-vacuum round-trip page-count drift
  - [X] **9.2.divbug.L.1** Port `incrVacuumStep`
  - [X] **9.2.divbug.L.2** Port `relocatePage` + `modifyPagePointer`
  - [X] **9.2.divbug.L.3** Wire `autoVacuumCommit` body
  - [X] **9.2.divbug.M** ~~UTF-16 INSERT raw-UTF-8~~ CLOSED
  - [X] **9.2.divbug.N** ~~Freeblock zeroing~~ CLOSED

- [X] **9.2.3.followup** Round-trip parser cite-aware

- [X] **9.1.6.followup** Categorize 47 cold opcodes

### 9.3 `TestFuzzDiff.pas` — differential fuzzer

- [X] **9.3.1** In-process harness

- [X] **9.3.2** Seed corpus import

### 9.4 SQLite Tcl test suite as alternate target

> Reorganised 2026-05-13: each umbrella bullet (9.4.1 .. 9.4.5) is
> immediately followed by its decomposed sub-arms; trailing
> `9.4.divbug.N` cluster bullets sit at the end in numeric order
> (this tasklist is the canonical divbug ledger; the old
> `src/tests/tcl/DIVERGENCES.md` skeleton was removed).
>
> **Timing & timeout rules (read before launching a run — 2026-05-16).**
> The driver applies a **20 s per-test watchdog**; the full MANIFEST
> (~959 entries) takes ~25 min unsharded and will be killed by any
> 20-min outer wall-clock (CI, `timeout`, agent harnesses).  Always
> shard 4-way — but **run the shards sequentially, never in parallel**:
> concurrent shards OOM-kill each other (silent partial results) due to
> stacked page caches + per-shard `libpassqlite3tcl.so` + tclsh
> footprints on a typical workstation.  Sequential 4-shard cost is
> ~25–60 min wall-clock.  See `README.md` → "Upstream Tcl test suite"
> for the exact command.  The same rule applies to running multiple
> `bin/Test*` binaries — `run_regression.sh` is already sequential;
> keep manual invocations the same way.  Three test files currently exceed the
> watchdog and **burn the entire shard-2 budget** if left in:
> `pragma4.test`, `printf.test`, `securedel.test` (tracked as
> `9.4.divbug.86`; sibling `.84` covers `select4.test` /
> `writecrash.test` / `securedel2.test`).  Until those are fixed or
> moved to `src/tests/tcl/SKIP.md`, shard 2 will not complete under
> 25 min — accept the partial result or skip them.  Most `FAIL` lines
> in shard logs are `pas-soft` and already cited in `STATUS.txt`; the
> only signal that matters is `REGRESSION (pas-strict FAIL): <path>`
> from `src/tests/tcl/check_status_regression.sh`.

- [X] **9.4.1** Inventory
  - [X] **9.4.1.a** Inventory script `src/tests/tcl/inventory.sh`

- [~] **9.4.2** Tcl binding shim.  Reuse / port the minimum of
  `../sqlite3/src/tclsqlite.c` (~6000 C lines total, but only a
  small subset is needed) so the upstream `interp` can attach to
  passqlite3 via the same `sqlite3` Tcl command.  Realistic complexity:
  **M** for the minimal `sqlite3 db1 :memory:` + `db eval` + `db close`
  trio that unblocks ~80% of `tcl-feature`; **L** if `db function` /
  `db trace` / `db authorizer` callbacks also need wiring (many
  feature tests use them).  Pre-requisite: a working
  FPC↔Tcl bridge (likely `tcl.pp` from fpc-extras or a hand-rolled
  cdecl binding to libtcl).  Sub-step before any porting: port
  `../sqlite3/test/tester.tcl` dependencies — it's the common harness
  every `.test` file loads via `source $testdir/tester.tcl`, and it
  pulls in `do_test` / `do_execsql_test` / `expected` / etc.  Without
  tester.tcl no `.test` file runs.
  - [X] **9.4.2.0** Plan doc `src/tests/tcl/PLAN.md`
  - [X] **9.4.2.a** Bridge unit
  - [X] **9.4.2.b** `Sqlite3_Init` exporter
  - [X] **9.4.2.c** `sqlite3 db1 :memory:` constructor
  - [X] **9.4.2.d** `db eval $sql`
  - [X] **9.4.2.e** `db version` / `changes` / `last_insert_rowid`
  - [X] **9.4.2.f** `db function NAME ?-argcount N? proc`
  - [~] **9.4.2.g** `tester_min.tcl` — `src/tests/tcl/tester_min.tcl`
    re-exports just `do_test`, `do_execsql_test`, `execsql`,
    `expected`, `set_test_counter`, `finalize_testing`, and the global
    `db` handle — enough to source a hand-picked simple `.test` file.
    Body adapted from `../sqlite3/test/tester.tcl:703..` and `941..`.
    Smoke gate `bin/TestTclTesterMin` sources tester_min.tcl + runs
    `do_test foo-1.0 {expr 1+1} 2`.  Remaining helpers tracked in
    9.4.2.g.1.
  - [X] **9.4.2.g.1** `ifcapable`
  - [X] **9.4.2.g.2** `catchsql` + `do_catchsql_test`
  - [X] **9.4.2.g.3** `finish_test` + `forcedelete` + `delete_file`
  - [X] **9.4.2.g.4** `integrity_check`
  - [X] **9.4.2.g.5** `working_64bit_int` + `presql` + `omit_test`
  - [X] **9.4.2.g.6** `do_eqp_test`
  - [X] **9.4.2.g.7** `do_test` glob/regexp/numeric-range forms +
  - [X] **9.4.2.g.8** `permutations.tcl` skip-shim
  - [X] **9.4.2.g.9** `do_malloc_test` ported verbatim into `tester_min.tcl`
  - [X] **9.4.2.g.10** `do_ioerr_test` + `run_ioerr_prep` ported verbatim into
  - [X] **9.4.2.g.11** `crashsql` Tcl proc
  - [X] **9.4.2.g.12** `db_save_and_close` / `db_restore_and_reopen` +
  - [X] **9.4.2.g.13** `*_common.tcl` source-include shims
  - [X] **9.4.2.g.14** `tester_min.tcl` config vars
  - [X] **9.4.2.h** `db eval` 3-arg form
  - [X] **9.4.2.i** `db trace` / `db trace_v2` / `db profile`
  - [X] **9.4.2.j** `db authorizer`
  - [X] **9.4.2.k** `db busy` + `db progress` + `db interrupt`
  - [X] **9.4.2.l** `db update_hook` / `db commit_hook` / `db rollback_hook`
  - [X] **9.4.2.m** `db collate` + `db collation_needed`
  - [X] **9.4.2.n** `db transaction { script }`
  - [X] **9.4.2.o** `db total_changes` / `db onecolumn
  - [X] **9.4.2.p** `db incrblob`
  - [X] **9.4.2.q** `db backup` / `db restore`
  - [X] **9.4.2.r** `db serialize` / `db deserialize`
  - [X] **9.4.2.s** `db function` enhancements: `-returntype`, `-directonly`
  - [X] **9.4.2.s.1** `DbSqlFunc` script-body forms
  - [X] **9.4.2.t** `db nullvalue` follow-ups + `db errorcode` extended-code
  - [X] **9.4.2.u** `db preupdate_hook`
  - [X] **9.4.2.u.1** Runtime-exercise the preupdate hook
  - [X] **9.4.2.v** `db unlock_notify`
  - [X] **9.4.2.w** Bridge symbol-table audit
  - [~] **9.4.2.x** NRE (Non-Recursive Eval) support — `db eval`
    with a script body and `db transaction` need
    `Tcl_NRCreateCommand` + `Tcl_NREvalObj` arms to interrupt
    cleanly across nested `vwait`.  Optional for first cut; many
    tests pass without it.  C ref: `tclsqlite.c:1888..1915`
    Done: command-dispatch NRE trampoline (`Tcl_NRCreateCommand` +
    `DbObjCmdNRE` + `DbUseNre` version probe) + the NRE externs in
    `PasTclBridge.pas`.  Non-NRE paths left intact.
  - [~] **9.4.2.x.1** NRE continuations — convert `DbEvalArm` and
    `DbTransactionArm` script bodies from the recursive
    `Tcl_EvalObjEx` path to genuine `Tcl_NRAddCallback` /
    `Tcl_NREvalObj` continuations (`DbEvalNextCmd` / `DbTransPostCmd`
    as `TTclNRPostProc`s).  C ref: `tclsqlite.c` `DbEvalNextCmd` /
    `DbTransPostCmd`.
    Done (transaction half): added `DbTransPostCmdNRE` matching the
    `TTclNRPostProc` shape (tclsqlite.c:1308..1348) and wired
    `DbTransactionArm` to take the NRE branch (tclsqlite.c:4002..4004)
    when `DbUseNre` is true.  Recursive `Tcl_EvalObjEx` path retained as
    the `!DbUseNre` fallback (tclsqlite.c:4005..4006).
    Eval half left as sub-arms because the Pascal `DbEvalArm` differs
    structurally from upstream and cannot be wholesale-converted (per
    9.4.2.x.1's "surface the gap" guidance):
    - [X] **9.4.2.x.1.a** Port `SqlPreparedStmt` cache + `DbPrepareAndBind`
    - [X] **9.4.2.x.1.b** Port `AddDatabaseRef` / `DelDatabaseRef`
    - [X] **9.4.2.x.1.c** `TDbEvalContext` record
    - [X] **9.4.2.x.1.d** Implement `DbEvalNextCmd: TTclNRPostProc`
    - [X] **9.4.2.x.1.e** Closed 2026-06-05

- [~] **9.4.3** Driver `src/tests/TclTestDriver.pas`.  Spawns
  `tclsh` against each manifest entry with the port's shim
  preloaded; collects pass/fail/skip per test.  Output format:
  one line per test (`PASS|FAIL|SKIP <path> <assertions> <duration>`),
  matching upstream's `make test` log shape.  The gate is "every
  `tcl-feature` test exits 0 or matches the upstream skip list".
  Per the skip-and-cite contract from 9.1.3.followup, divergences
  surface as `9.4.divbug.N` bullets in this tasklist rather than blocking
  the driver — each cluster becomes a `9.4.divbug.N` follow-up
  bullet for triage.
  - [X] **9.4.3.a** Driver skeleton `src/tests/TclTestDriver.pas`
  - [X] **9.4.3.b** Fix the driver polling race
  - [X] **9.4.3.c** Per-test `testdir` wiring
  - [X] **9.4.3.d** Select `--category tcl-feature` (default), `tcl-internal`, `tcl-perf` or `all`. An unmatched `--filter` exits 2 before sharding. Serial and worker runs record clean exits without reported subtests as SKIP. Both strict gates warn about skipped strict files.

- [~] **9.4.4** Skip-list curation.  Tests that depend on
  `sqlite3_test_control`, `PRAGMA legacy_*`, or other internal
  knobs land in `src/tests/tcl/SKIP.md` with a citation to the
  Phase 6/7/8 bullet that gates them.  Empty skip-list is the
  long-term goal; closed bullets prune entries here.
  - [X] **9.4.4.a** First 10-test sweep
  - [X] **9.4.4.b** Re-ran 10-test sweep after g.1..g.5 + g.7 + divbug.6
  - [X] **9.4.4.b.2** Re-sweep of the first 10 tests after the 2026-05-14 wave
  - [X] **9.4.4.c** Broaden sweep to first 50 tcl-feature tests
  - [X] **9.4.4.d** Broaden sweep to first 100 tcl-feature tests
  - [X] **9.4.4.e** Broaden sweep to 250 tests
  - [X] **9.4.4.f** Broaden sweep to 500 tests
  - [X] **9.4.4.g** Full tcl-feature sweep
  - [X] **9.4.4.h** tcl-internal re-evaluation

- [X] **9.4.5** Linux-only nightly
  - [X] **9.4.5.a** CI config
  - [X] **9.4.5.b** Sharding
  - [X] **9.4.5.c** Failure-report artefact

- [~] **9.4.6** Test-only public-API export delta.  Many `.test`
  files call into the C ABI beyond the "publicly documented" subset.
  Each bullet here adds the engine port + Tcl shim required by some
  number of `.test` files.  Audit current `src/*.pas` first — many
  of these already exist with partial coverage.
  - [X] **9.4.6.a** `sqlite3_compileoption_used` / `sqlite3_compileoption_get`
  - [X] **9.4.6.b** `register_dbstat_vtab`
  - [X] **9.4.6.c** `sqlite3_db_status` / `sqlite3_stmt_status`
    - [X] **9.4.6.c.1** `SQLITE_DBSTATUS_SCHEMA_USED` counts tables without decrementing references or unlinking indexes and skips parser-owned RETURNING triggers (status.c:291–329, build.c:822,861, trigger.c:640). Repeated reads and shell `.stats` preserve queries and integrity checks. DiagPubApi passes 291/291 and TestExplainParity 1026/1026.
    - [X] **9.4.6.c.2** `SQLITE_DBSTATUS_STMT_USED` and `SQLITE_STMTSTATUS_MEMUSED` count statement allocations without changing opcodes, bindings, result rows, auxdata or trigger programs (vdbeaux.c:1368–1449,2179–2190,3734–3793). DiagPubApi passes 332/332 and TestExplainParity 1026/1026.
    - [X] **9.4.6.c.3** The schema status test exposed two out-of-bounds reads. DEFAULT now copies the span and child together (build.c:1755–1763), and view type assignment masks `colFlags` at 16 bits (select.c:2420). DiagPubApi passes 334/334 with zero invalid reads under Valgrind and TestExplainParity passes 1026/1026.
    - [X] **9.4.6.c.4** `sqlite3AtoF` reads each fractional digit as one byte (util.c:904–916). Valgrind reports zero invalid reads for `ALTER TABLE t ADD COLUMN y REAL DEFAULT +1.25`. TestUtil T4 places the NUL immediately before a protected page. All 2,340 parse states and double values match C. TestExplainParity passes 1026/1026.
  - [X] **9.4.6.d** `sqlite3_table_column_metadata`
  - [X] **9.4.6.e** `sqlite3_set_authorizer`
  - [X] **9.4.6.f** `sqlite3_create_collation` / `sqlite3_create_collation_v2`
  - [X] **9.4.6.g** `sqlite3_blob_open` / `_read` / `_write` / `_close`
  - [X] **9.4.6.h** `sqlite3_soft_heap_limit64` / `sqlite3_hard_heap_limit64`
  - [X] **9.4.6.i** `sqlite3_user_data` / `sqlite3_aggregate_context`
  - [X] **9.4.6.j** `sqlite3_extended_result_codes`
  - [X] **9.4.6.k** `sqlite3_unlock_notify`
  - [~] **9.4.6.l** Test-only modules — landed as
    `src/tests/tcl/testmodules/` unit per file.
    Done: `register_tcl_module` (test_tclvar.c → `TestModuleTclvar.pas`),
    `Md5_Register` + md5/md5file Tcl cmds (test_md5.c →
    `TestModuleMd5.pas`).  `register_wholenumber_module` already
    done in 10.1.69.  Remaining sub-tasks below.
    - [X] **9.4.6.l.1** `register_echo_module`
    - [X] **9.4.6.l.4** `registerTestFunction`
    - [X] **9.4.6.l.5** `register_async_vtab`
  - [X] **9.4.6.m** `sqlite3_log`
  - [X] **9.4.6.n** `sqlite3_memdebug_*`
  - [X] **9.4.6.o** File-control opcodes
  - [X] **9.4.6.p** `sqlite3_busy_timeout` / `sqlite3_busy_handler`
  - [X] **9.4.6.q** Unported test-only Tcl commands
    - [X] **9.4.6.q.1** test1.c prepared-statement C-API subset
    - [X] **9.4.6.q.2** Remaining 9.4.4.d-surfaced test commands
  - [X] **9.4.6.r** Faithful `fcntlSizeHint` port

- [~] **9.4.7** Build-matrix / harness infrastructure.  Many tests
  require a *different* build of libpassqlite3 than the default.
  Each profile lives as its own `bin/libpassqlite3tcl-<profile>.so`
  and the driver picks one via `--build`.
  - [X] **9.4.7.a** Compile-flag introspection finishing
  - [X] **9.4.7.b** Memdebug build profile
  - [X] **9.4.7.c** I/O-error injection
  - [~] **9.4.7.c.old** ~~test_devsym.c wrapper VFS~~ — superseded by the counter-instrumentation approach above; kept only if a future test needs a real device-characteristics shim.  Registers via
    `sqlite3_vfs_register`.
  - [~] **9.4.7.d** Crash-test harness — faithful port of `test6.c`
    landed as `src/tests/tcl/testmodules/TestModuleCrash.pas` (Agent
    6, 2026-05-16).  The "crash" VFS wraps the system default unix
    VFS, queues every `xWrite`/`xTruncate` in an in-memory write
    list, and on the `iCrash`'th `xSync` of the configured
    `zCrashFile` calls `_exit(-1)` — exactly the upstream power-loss
    semantics.  Tcl bindings `sqlite3_crash_enable`,
    `sqlite3_crash_now`, `sqlite3_crashparams` registered via
    `Sqlitetest6_Init` from `PasTclSqlite.pas:Sqlite3_Init`.
    `crashsql` Tcl proc landed under 9.4.2.g.11.  Verified
    end-to-end through `bin/TclTestDriver`: a hand-rolled .test
    using `crashsql -delay 1 -file test.db-journal { INSERT ... }`
    runs, the child crashes mid-journal-sync, the parent reopens
    and confirms recovery + integrity_check ok.  Marked [~] (not
    [X]) because three followups remain — see 9.4.2.g.11 for the
    list (`ifcapable crashtest`, WAL shm methods, the upstream
    `unixVfsObjFoo := unixVfsObj` record-copy issue).
    - [X] **9.4.7.d.fix1** (2026-06-10) crash.test FAIL@270 + crash2.test
      FAIL@83 (2026-06-09 sweep) — TWO harness gaps, no pager divergence:
      (1) `btree_set_cache_size` (test3.c:584..607) was never ported, so
      the `catch {set bt [btree_from_db db]; btree_set_cache_size $bt 10}`
      line crashsql writes into the child script silently no-opped; the
      child kept the default 2000-page cache, never spilled under the big
      crash-2/3/4 workloads, synced the journal only twice, and exited
      cleanly for every `-delay 3..5` case (`{0 {}}` instead of
      `{1 {child process exited abnormally}}`).  Ported into
      TestModuleTest1.pas (cmd table test3.c:678) reusing
      sqlite3TestTextToPtr + engine sqlite3BtreeSetCacheSize
      (passqlite3btree.pas:8353).  (2) TestModuleCrash.pas writeListSync
      arm-1 (write-out-correctly) was missing C's post-switch
      `if(pWrite==pFinal) break;` (test6.c:342) — only arms 2/3 had it —
      so in SEQUENTIAL/SAFE_APPEND crash mode entries *past* the randomly
      chosen pFinal could still be flushed/trashed.  Result: crash.test
      890/890, crash2.test 83/83 (driver PASS), crash6 140/140,
      crash7 293/293, crash8 45/45, journal1 + TestExplainParity
      1026/1026 unchanged.
  - [ ] **9.4.7.e** `permutations.tcl` matrix — full upstream re-runs
    each test under ~30 build-flag combinations.  Land as
    optional second-tier gate (not in baseline CI).  Requires:
    a build matrix generator script that emits one .so per
    permutation + driver flag `--permutation NAME` to pick.
    C ref: `../sqlite3/test/permutations.tcl`.
  - [X] **9.4.7.f** Per-test isolation
  - [X] **9.4.7.g** Driver concurrency
  - [X] **9.4.7.h** `tclsqlite3_Init` package-config
  - [X] **9.4.7.i** Threading build

- [~] **9.4.8** Full-corpus parity gate.
  - [X] **9.4.8.a** Per-test status tags
  - [X] **9.4.8.b** STATUS.txt seeded from current sweeps
  - [X] **9.4.8.c** Strict gate
  - [X] **9.4.8.d** Coverage check
  - [X] **9.4.8.e** Regression archive
  - [ ] **9.4.8.f** Complete triage of the 223 remaining deferred files in shards 1–5 (206 tcl-internal, 17 tcl-perf). The two tcl-feature timeouts under 9.4.8.f.6 bring the STATUS.txt total to 225 pas-skip rows. Shard ranges refer to the original 229 rows. [Select each group by citation](README.md#selecting-files) with `--category all`. Only spot checks have run through the new selector. Each row still needs pas-strict, pas-soft with a live divbug cite, or pas-skip with a named blocker before closing its group.
    - [ ] **9.4.8.f.1** sweep shard 1/5 — alphabetical rows 1–46. `analyze9.test` and `atomic2.test` exit cleanly with zero reported subtests on this build. Recheck with stat4 and atomic batch write support respectively.
      - [X] **9.4.8.f.1.a** `alter.test` passes 119/119 and joins tcl-feature / pas-strict. Fixed internal function visibility (9.3), nested WITH scope during trigger rename (19.1), ORDER BY plan lifetime (19.3) and STRICT default validation (20.2). TestExplainParity 1026/1026.
      - [X] **9.4.8.f.1.b** `autoindex1.test` passes 39/39. CTEs and FROM subqueries derive column names after wildcard expansion and before name resolution (select.c:2260–2285,5810–5831,5892–5893,6010–6016), preserving `sheep_no` in the automatic index plan for 600a. For a fixed CTE width mismatch, setup terms check missing sources before reporting the width and defer nested column resolution (select.c:5796–5831). DiagColName passes 34/34, `colname.test` 67/67 and TestExplainParity 1026/1026.
      - [X] **9.4.8.f.1.c** `altercol.test` (255/255) and `altertab.test` (129/129) join tcl-feature / pas-strict. RENAME COLUMN preserves view aliases (15.2, resolve.c:688–694), tracks single-quoted index terms (first 23.0, parse.y:1166–1168,1194) and updates table-level INTEGER primary keys on WITHOUT ROWID tables (18.1.1–2, build.c:2398–2400). DiagFeatureProbe 37/37 and TestExplainParity 1026/1026.
      - [ ] **9.4.8.f.1.d** `alterqf.test` fails 1.11 with “SQL logic error” when `sqlite_rename_quotefix` processes a trigger with a window function and a correlated subquery. C testfixture passes. The other 13 Pascal checks pass.
      - [X] **9.4.8.f.1.e** `altertab.test` 21.1–3. SELECT checks the matched function and validates the original `likelihood()` probability before resolving arguments (resolve.c:1130–1161,1306). Compound ORDER BY trials discard the local error and its offset. TestRegistration covers overrides, wrong arity and diagnostic priority.
      - [X] **9.4.8.f.1.f** Function arguments expand referenced CTEs and views before an invalid call can stop name resolution (select.c:5793–5840,6040–6073). TestRegistration checks missing sources, unused CTEs, circular references and CTE column counts.
      - [ ] **9.4.8.f.1.g** The Pascal expander also resolves columns inside CTE and FROM subquery bodies. With `CREATE TABLE q(x);`, both `SELECT likelihood(1,(WITH v AS (SELECT missing FROM q) SELECT * FROM v));` and `SELECT likelihood(1,(SELECT * FROM (SELECT missing FROM q)));` report `no such column: missing` as at fd3d8f1. C reports the invalid probability. Compare expansion and name resolution in select.c:6369–6382 and resolve.c:1917–1953.
    - [ ] **9.4.8.f.2** sweep shard 2/5 — rows 47–92
      - [X] **9.4.8.f.2.a** `func.test` 24.8–14 pass. `group_concat` and `string_agg` count empty inputs, skip NULLs and reset separator state when a sliding frame loses its last byte (func.c:2177–2322, printf.c:1223–1233). DiagWindow reports zero differences and TestExplainParity passes 1026/1026.
      - [X] **9.4.8.f.2.b** `func.test` passes 15,031/15,031 in Pascal and C, including result destructors in 12.2, 12.4 and 12.6. VDBE halt restores the main program on abort, closes cursors, releases registers and drains deferred trigger frames and auxdata (vdbeaux.c:2374–2385,2796–2857,3339). TestRegistration covers live rows, binding lifetime through reset and reprepare, and nested trigger abort and reuse. TestExplainParity passes 1026/1026 and DiagPubApi passes 334/334.
      - [X] **9.4.8.f.2.c** `func.test` 16.2 passes. `quote()` and `unistr_quote()` use `%!0.17g` to emit the SQL literals `9.0e+999` and `-9.0e+999` for infinities (func.c:1100–1105, printf.c:555–564). Ordinary text conversion still returns `Inf` and `-Inf`. TestRegistration passes 132/132 including SQL round trips and TestExplainParity passes 1026/1026.
      - [X] **9.4.8.f.2.d** `func.test` 15.1 and 32.100–150 pass. Scalar callbacks format a NULL error message as empty text (vdbe.c:8884, printf.c:794–807). `test_frombind` checks the first 63 arguments with `sqlite3_value_frombind` (test_func.c:636–648,695). TestTclSqliteFunction covers messages, direct parameters, expressions and the mask limit. TestExplainParity passes 1026/1026.
      - [X] **9.4.8.f.2.e** The parser and VDBE share `sqlite3ErrStr` (main.c:1648–1707). `SQLITE_NOTFOUND` gives “unknown operation”. `SQLITE_INTERNAL` and, unless `SQLITE_DISABLE_LFS` is set, `SQLITE_NOLFS` give “unknown error”. TestTclSqliteFunction checks `test_error(NULL,12)` and preserves explicit empty messages. DiagPubApi passes 372/372 including primary and extended codes, `func.test` passes 15,031/15,031 and TestExplainParity passes 1026/1026.
      - [X] **9.4.8.f.2.f** `func.test` group 13 passes with `test_auxdata` (test_func.c:184–215,682). Each scalar opcode retains data only for constant argument indices 0–31 and shared negative keys. Halt clears the cache (vdbe.c:8882–8889, vdbeaux.c:2855–2857,3706–3724). TestRegistration and TestTclSqliteFunction cover replacement, errors, reset, indices 31–32 and changing regexp patterns. TestExplainParity passes 1026/1026.
      - [X] **9.4.8.f.2.g** `hex()`, `quote()` and `unistr_quote()` format both hexadecimal digits from a single unsigned byte (func.c:1120–1123,1349–1353). TestRegistration passes 197/197 including blobs with zero and high bytes, empty blobs and NULL. Nine SQL examples match C, `func.test` passes 15,031/15,031 and TestExplainParity passes 1026/1026.
    - [ ] **9.4.8.f.3** sweep shard 3/5 — rows 93–138
      - [X] **9.4.8.f.3.a** `returning1.test` 20.1–3 and 21.0–1 pass. Subqueries resolve their own columns before consulting RETURNING registers. Outer references mark intervening SELECTs and FROM sources as correlated. Both name lookups accept the schema table spellings (resolve.c:228–250, 426–431, 522–596, 1368–1391, 1912–1938, trigger.c:953–1015). TestUpdateCorrelated passes 14/14 and TestExplainParity 1026/1026.
      - [X] **9.4.8.f.3.b** `returning1.test` passes 84/84 and joins tcl-feature / pas-strict. The internal `affinity(X)` reads the resolved expression without evaluating X (func.c:3270, sqliteInt.h:2152, expr.c:4666–4681). Cases 15.0–2 report real for INSERT, UPDATE and DELETE. TestRegistration passes 75/75 and TestExplainParity 1026/1026.
      - [ ] **9.4.8.f.3.c** Additional RETURNING probes match C results but EXPLAIN still differs for a scalar `count(*)` (aggregate scan vs OP_Count), a correlated CTE (materialization) and multi-row INSERT (VALUES staging and register numbers).
      - [X] **9.4.8.f.3.d** `selectB.test` passes 170/170 and joins tcl-feature / pas-strict. Materialised subqueries use the shared SELECT loop for OFFSET, LIMIT and row delivery (select.c:1172, 1441–1453, 1523, 8089–8128, 8245). With FROM coroutines disabled, INSERT now reads an open cursor and writes exactly one row for LIMIT 1. TestLimitOffset passes 20/20 and TestExplainParity 1026/1026.
      - [X] **9.4.8.f.3.e** A non-aggregate SELECT without FROM applies OFFSET after WHERE and before evaluating ordinary result expressions. Skipped scalars stay NULL, including in INSERT. DISTINCT evaluates first and copies only a surviving row (select.c:1169–1176, 1293–1301, 1429–1434, expr.c:3911–3926). TestLimitOffset passes 27/27 and TestExplainParity 1026/1026.
      - [X] **9.4.8.f.3.f** The WHERE loop calls the FROM fill routine after LIMIT and independent WHERE terms, including in aggregate and GROUP BY scans (select.c:8043–8128, 8245, where.c:7439–7452). With coroutines disabled, LIMIT 0 and WHERE 0 skip the fill, LIMIT NULL reports a datatype mismatch and LIMIT 1 still raises the source overflow. All 210 callback, error and write probes match C. TestLimitOffset passes 41/41 and TestExplainParity 1026/1026.
      - [X] **9.4.8.f.3.g** Resolve the WHERE break label after every RIGHT and FULL JOIN unmatched-row scan (where.c:7746,7892). With `t(y)` holding 1 and 2, `empty(z)` holding no rows and a Tcl function tap that logs and returns its argument, `SELECT a FROM empty RIGHT JOIN (SELECT tap(y) AS a FROM t LIMIT 2) ON a=z LIMIT 0` returns no rows and never calls tap. LIMIT 1 stops after a matched or unmatched row, including under INSERT. TestLimitOffset passes 50/50, join8.test 105/105, join9.test 150/150 and TestExplainParity 1026/1026.
      - [X] **9.4.8.f.3.h** DISTINCT and joins use the WHERE scan to drive eligible FROM coroutines. With the two-row t from 9.4.8.f.3.g, `SELECT DISTINCT a FROM (SELECT tap(y) AS a FROM t LIMIT 2) LIMIT 1` calls tap once. An overflow on the unused second row no longer aborts INSERT or its trigger. GROUP BY and UNION ALL estimates guide join order and automatic indexes (select.c:3035–3041, 7257–7288, 8043–8062, 8374). All 84 write probes and 8,640 join probes match C. TestLimitOffset passes 112/112 and TestExplainParity 1026/1026.
        - Query plans report the actual materialisation for self-joined CTEs, nest temporary B-trees under their SELECT and show the unmatched-row scan under RIGHT-JOIN (select.c:1647–1649, 8553, 8906, wherecode.c:2855, 2942). `with6.test` passes 29/29 and `bloom1.test` 21/21.
      - [X] **9.4.8.f.3.i** Aggregates read each enclosing SELECT over VALUES through the WHERE scan. Expressions, filters, window results and the selected column survive grouping. Sorted rows for an ephemeral destination reach that cursor. Coroutine generation propagates the row estimate and clears the temporary register cache (select.c:8043–8062, 8518–8521, 8871–8877). The grouped INSERT and its trigger both store 20, 30 and 50 for `column1*10` over `VALUES(2),(3),(5)`. TestGroupOrder passes 151/151 and TestExplainParity 1026/1026.
      - [X] **9.4.8.f.3.j** Preserve the subquery ORDER BY for the SELECT that owns an order-sensitive aggregate. Both forms of count, min and max can still skip the sort. Windows keep the original input order through the rewrite (func.c:3301–3304,3353–3357, resolve.c:1347–1353,1961–1964, select.c:7687,7826–7832, window.c:1084). `SELECT group_concat(a) FROM (SELECT a FROM t ORDER BY a DESC) ORDER BY 1` returns `2,1` for inputs 1 and 2. All 32 write probes match C. TestGroupOrder passes 176/176, TestExplainParity 1026/1026, aggorderby.test 29/29 and widetab1.test 17/17.
      - [X] **9.4.8.f.3.k** Offer the only FROM term of an aggregate SELECT to flattenSubquery with isAgg set (select.c:7866–7871). The old GROUP BY path hid a materialised scan and the shared WHERE scan exposed it in widetab1-110. The corrected plan searches covering indexes a1 and b1 before the GROUP BY sort. widetab1 passes 17/17. TestGroupOrder T152 exercises matching, duplicate and null-extended rows.
      - [X] **9.4.8.f.3.l** GROUP BY uses nSortingColumn for OP_SorterOpen P2 (select.c:8491–8492). On widetab1-110 both engines use 4 and all 80 EXPLAIN rows match.
      - [X] **9.4.8.f.3.m** `IN (VALUES((SELECT 2)),(1),(3))` compiles the entire UNION ALL chain. The scalar row and the coroutine feed the same index and Bloom filter (insert.c:724–729, expr.c:3715–3731, select.c:1394–1405, 2998–3050). All 33 write probes match C with Bloom filtering enabled and disabled. TestRowidIn passes 25/25 and TestExplainParity 1026/1026.
      - [ ] **9.4.8.f.3.n** For `CREATE TABLE q(g PRIMARY KEY,x); EXPLAIN SELECT x FROM q WHERE x IN (VALUES((SELECT 2)),(1),(3));`, the shells still differ in register numbers, OP_Copy vs OP_SCopy for the scalar result and OP_Explain rows. Compare select.c:1180–1215. The query plans agree.
      - [X] **9.4.8.f.3.o** Window results in the nonrecursive term now enter the same FIFO or ordered queue as ordinary SELECT rows (select.c:1307–1351, 1463–1504, 2777–2784). With `VALUES(1),(row_number() OVER ())` and `UNION ALL SELECT v+1 FROM a WHERE v<2`, INSERT writes 1,1,2,2. Internal window and aggregate queries leave RETURNING column names and counts to the outer statement (select.c:7682–7684). TestGroupOrder T153–163 cover duplicate seeds, multi-column queues, triggers, RETURNING and rejected recursive windows. All 656 write probes match C. TestExplainParity passes 1026/1026.
      - [X] **9.4.8.f.3.p** Sorted SELECTs read matching result columns from the key or copy the key from a complete result row. The LIMIT sorter defers other expressions until a row qualifies (select.c:778–787,1216–1285,1817–1823, expr.c:5971–5985). With four inputs and tap returning its call count, `INSERT INTO saved SELECT tap(y) AS a FROM t ORDER BY a DESC` and its trigger store 4,3,2,1. All 200 original callback and write probes and 1,296 duplicate-expression probes match C. TestLimitOffset passes 67/67, TestGroupOrder 176/176 and TestExplainParity 1026/1026.
      - [X] **9.4.8.f.3.q** With t from 9.4.8.f.3.g, `SELECT (SELECT DISTINCT y FROM t ORDER BY y DESC LIMIT 1 OFFSET 1)` returns 1. DISTINCT copies only a surviving row, including after a GROUP BY rewrite. Plain groups apply OFFSET after HAVING and before evaluating results. Sorted scalars clear the candidate before reading the sorter. Ordered DISTINCT counts a leading NULL once (expr.c:3911–3926, select.c:1172,1299,1422–1438,1735, vdbe.c:1518,1620,2326). All 3,542 scalar and write probes match C. TestLimitOffset passes 88/88 and TestExplainParity 1026/1026.
        - Both engines retain a second column in one row-value edge case. With `t(y)` holding 2,3,1,1 in that order, `UPDATE pair SET (a,b)=(SELECT DISTINCT y,quote(y) FROM t ORDER BY 1 LIMIT 1 OFFSET 11) RETURNING a,b` returns NULL and the text '1'. The last duplicate bypasses OP_Move and select.c:1736 clears only the first register.
      - [X] **9.4.8.f.3.r** Only single-row lookups imply DISTINCT in `whereShortCut`. The planner handles DISTINCT over rowid ranges and IN lists, including descending scans (where.c:6185–6203, 6377–6427, 7079–7121). With y values 2,2,4,5 at keys 1–4, `SELECT DISTINCT y FROM t WHERE k<=4` returns 2,4,5. All 720 correlated probes match C, including UPDATE and trigger rows. The sample database bytes match. TestUpdateCorrelated passes 67/67 and TestExplainParity 1026/1026.
      - [X] **9.4.8.f.3.s** EXPLAIN reports temporary indexes for aggregate DISTINCT and ORDER BY (select.c:6682,6714). All 92 aggregate input-order probes match C. TestExplainParity passes 1028/1028 including the new count(DISTINCT) and group_concat(ORDER BY) cases. The correlated CTE’s missing CO-ROUTINE line remains open under 9.4.8.f.4.g.
      - [X] **9.4.8.f.3.t** Grouped queries that still need ORDER BY read referenced results from the sort key (select.c:1210–1285,1817–1823,8151–8188,8624–8664,8736). With tap returning its call count, `SELECT DISTINCT tap(1) AS a WHERE tap(1) ORDER BY 1 LIMIT 1 OFFSET 0` returns 3 and INSERT and its trigger store 3. All 576 no-FROM probes and 4,032 grouped query and write probes match C. TestLimitOffset passes 119/119, TestGroupOrder 176/176 and TestExplainParity 1026/1026.
      - [X] **9.4.8.f.3.u** SRT_Set keeps ORDER BY through the DISTINCT to GROUP BY rewrite even without LIMIT (select.c:7625–7643,8151–8188 and sqliteInt.h:3733–3744). With the same tap, `SELECT 2 IN (SELECT DISTINCT tap(1) AS k ORDER BY k)` returns 1 after two calls. Direct inserts into the IN index also populate any Bloom filter. A sorter clears the filter register, including for window results (select.c:1384–1405,1837–1843,3191–3206). All 1,640 grouping probes, 1,380 IN and NOT IN query and write probes and 42 filter instruction and plan checks match C. TestLimitOffset passes 129/129, TestRowidIn 30/30 and TestExplainParity 1026/1026.
        - Window results share the GROUP BY sorter and read referenced columns from the ORDER BY keys (select.c:1210–1285,1817–1823,8304–8331). For two rows in q, `SELECT 2 IN (SELECT tap(row_number() OVER ()) AS k FROM q ORDER BY tap(3),k)` returns 1 after four calls. All 4,320 window query and write probes and 792 recursive checks match C. TestLimitOffset passes 134/134.
      - [X] **9.4.8.f.3.v** OP_Blob expands a zero-filled buffer for nil P4 and borrows literal bytes otherwise (vdbe.c:1556–1567). DiagPubApi compares rows and FILTER_HIT/MISS with C after rebinding a mixed VALUES subquery under a 1000-byte length limit. The shell reports 1/3 bypasses for VALUES, SELECT and window inputs. All 1,328 mixed-affinity probes and 37 upstream Tcl files pass, including bloom1.test 21/21. DiagPubApi passes 403/403 and TestExplainParity 1026/1026.
      - [X] **9.4.8.f.3.w** Expansion sets SF_ComplexResult from the original result list. One FROM loop now checks the remaining ORDER BY before flattening and restarts on success. Predicate push-down runs on the surviving sources (select.c:6107,6123,6333–6335,7826–7876,7981–8036). With `dup(k,v)` holding (2,−2⁶³),(4,444), `SELECT (SELECT abs(v) FROM (SELECT v FROM dup ORDER BY k DESC))` returns 444. The three-row INSERT and its trigger match C byte for byte. All 720 focused probes, 149 call-order checks and 39 upstream Tcl files pass. DiagScalarFunc passes 91/91, TestLimitOffset 139/139 and TestExplainParity 1026/1026.
        - Compound flattening now updates pSubitem only when enlarging the FROM list (select.c:4574,4595–4599,4617). A CROSS JOIN over UNION ALL with LIMIT 1 now inserts (2,202) instead of overflowing in abs(). The query plan and 20,480-byte database match C. All 12,964 focused write probes and 37 upstream Tcl files pass. DiagScalarFunc passes 92/92.
      - [X] **9.4.8.f.3.x** The rewritten window source uses the shared FROM coroutine or correlated materialization routine (window.c:1082–1086, select.c:8043–8128,8240–8277,8315–8331). On 4,3,2,−2⁶³, `SELECT row_number() OVER () FROM q WHERE abs(y)>0 LIMIT 2` returns 1,2 and INSERT and its trigger store both rows. Trigger SELECTs evaluate discarded results and EXISTS skips result expressions. All 13,952 comparisons match C. DiagWindow passes 56/56, TestLimitOffset 145/145 and TestExplainParity 1026/1026.
      - [X] **9.4.8.f.3.y** Grouped and ungrouped SELECTs collect aggregates from the result list, ORDER BY and HAVING in that order before choosing the count or min/max shortcut (select.c:5432–5463,8420–8438,8758,8896–8899). An overflow in `ORDER BY sum(abs(-9223372036854775808))` aborts INSERT before the trigger fires. The 16,384-byte database, 4,918 focused probes and 21 EXPLAIN programs match C. All 37 targeted Tcl files pass, along with DiagSumOverflow 17/17, TestLimitOffset 154/154 and TestGroupOrder 176/176.
        - Trigger SELECTs evaluate grouped and ungrouped aggregates before discarding their results (select.c:1202,1505–1522,8736,8898). An overflowing sum now rolls back both the target and audit writes. Both 16,384-byte databases and all 845 focused trigger probes match C. DiagSumOverflow passes 20/20 and TestLimitOffset 155/155.
      - [X] **9.4.8.f.3.z** Apply the residual equality estimate to each candidate scan unless STAT4 sets TERM_HIGHTRUTH (whereInt.h:315–320, where.c:3087–3102). With a NOCASE index on (b,a DESC), `WHERE b='A' COLLATE BINARY GROUP BY abs(a)>0` scans the covering index. The grouped sum now overflows and rolls back INSERT and its trigger. Both 20,480-byte databases and all 2,240 grouped and ungrouped probes match C. All 68 focused Tcl files pass, along with DiagSumOverflow 23/23, TestWherePlanner 680/680 and TestExplainParity 1028/1028.
      - [X] **9.4.8.f.3.aa** BEFORE INSERT checks the supplied rowid or INTEGER PRIMARY KEY and substitutes −1 for omitted and NULL keys (insert.c:953–958,1120–1236,1346–1374,1442–1542,2295). A single VALUES row evaluates its key again after BEFORE. SELECT and multi-row VALUES reuse their materialized input. The 16,384-byte database and all 6,246 runtime probes match C. DiagTrig passes 11/11, triggerC.test 119/119 and TestExplainParity 1030/1030.
        - Four of 18 additional trigger EXPLAIN programs still differ. Multi-row VALUES places the SCAN marker later and uses different register numbers. UNION ALL omits compound query annotations.
        - INSERT rejects a named VIRTUAL or STORED generated column before compiling the source or firing a trigger (insert.c:1088–1095). All 818 rejections match C, including the column names and the empty target and audit tables.
        - A single VALUES tuple discards its SELECT wrapper and any WITH attached to it (insert.c:953–958). A WITH on INSERT or SELECT remains visible. For a table c holding 7, `INSERT INTO t WITH c AS (SELECT 2) VALUES((SELECT * FROM c),1)` now gives the trigger and the target key 7. All 13,514 review probes and the 16,384-byte database match C. DiagTrig passes 16/16, TestExplainParity 1030/1030 and all 52 focused Tcl files pass.
      - [X] **9.4.8.f.3.ab** RETURNING on a view skips expansion of its already bound target (select.c:6005, trigger.c:1050–1064). DROP now releases the base table and its implicit and named indexes. Recreating the UNIQUE table succeeds, including after rollback. DiagTrig passes 19/19, 540 schema and RETURNING probes match C, and the reopened 16,384-byte database matches byte for byte.
        - INSERT on a view skips allocation of table and index record registers (insert.c:1273–1287). TestBytecodeParity passes 34/34 including the INSTEAD OF trigger with and without RETURNING. TestExplainParity passes 1030/1030.
      - [X] **9.4.8.f.3.ac** A partially ordered scan sorts the remaining keys one block at a time (where.c:75, select.c:703–865,1225–1228,1718–1892,8295–8304). With (2,202),(4,−2⁶³),(3,303),(2,201), both the indexed INSERT and the window over an ordered subquery stop before overflow and store (2,201). The trigger and both databases match C byte for byte. All 35,806 focused comparisons and 41 active Tcl files pass, including orderby6.test. TestLimitOffset passes 163/163, TestBytecodeParity 37/37 and TestExplainParity 1030/1030.
        - Of 117 additional Tcl EXPLAIN comparisons, 63 now match. The 54 remaining differences also occurred before block sorting. They include separate Copy instructions after DISTINCT becomes GROUP BY and register allocation for row-value IN subqueries.
      - [X] **9.4.8.f.3.ad** Both VDBE string setters forward SQLITE_TOOBIG to the current parser (vdbemem.c:1323,1409, util.c:273, vdbeaux.c:2891, select.c:2173–2200). At a 1000-byte limit, `SELECT typeof(x'…')` with 501 BLOB bytes fails at prepare unless given a short alias. All 1,572 focused comparisons match C, including the target and trigger rows after failed RETURNING. DiagPubApi passes 422/422, TestExplainParity 1030/1030 and sqllimits1.test 3116/3116.
        - Oversized text and blob bindings set the connection error to SQLITE_TOOBIG and clear the parameter (vdbeapi.c:1696–1744). The shared bindText also handles zero-terminated UTF-8. All 321 bind and recovery checks, 96 nested callback and reprepare checks, and 1,120 RETURNING checks match C. DiagPubApi passes 435/435 and all 37 focused Tcl files pass.
      - [X] **9.4.8.f.3.ae** Internal printf uses StrAccum and reports failed growth to the parser (printf.c:129–133,1084–1129,1347–1362). CREATE uses the nested schema UPDATE and INSERT (build.c:2903,4460, insert.c:1430, vdbe.c:7152). At limit 128 the rejected ADD COLUMN leaves q and its trigger intact. All 2,044 original comparisons and 1,692 additional DDL cases match C. The database is byte-identical after recovery and reopen.
        - Generated names, duplicate suffixes, text defaults and UNIQUE messages use the reference buffers (select.c:2191,2306, vdbemem.c:1867, build.c:5480). The Tcl oracle agrees on all 312 constraint and 45 duplicate-name probes. DiagPubApi passes 469/469, TestExplainParity 1030/1030 and sqllimits1.test 3116/3116.
        - A filtered OP_ParseSchema must find a row (vdbe.c:7165–7170). Ignoring sqlite_master.tbl_name during CREATE now rolls back the incomplete schema entry. All 168 authorizer cases and 84 disk recovery cases match C, including main and attached database bytes after reopen. DiagPubApi passes 471/471.
      - [X] **9.4.8.f.3.af** Use one checkSchema flag for lookup errors and prepare (sqliteInt.h:3906, prepare.c:797–804, update.c:501, select.c:5484, build.c:1392). After another client changes the schema, UPDATE, INDEXED BY and CREATE retry on a stale schema cookie. schema3.test passes 44/44, DiagPubApi 487/487 and TestExplainParity 1030/1030. All 162 reopened databases match C byte for byte.
        - [ ] Denying every SQLITE_READ on `SELECT * FROM t` for `t(a,b,c)` reports t.c instead of t.a. Pascal's expandStar calls the authorizer for b and c after a is denied (resolve.c:842,2229). This also occurs without a schema change and accounts for six of 162 callback and result comparisons. Both engines reject the statement.
      - [X] **9.4.8.f.3.ag** The SQLITE_TEST Tcl variable `sqlite_found_count` counts Found, NotFound and IfNoHope probes, excluding NoConflict (vdbe.c:116,5348–5373, test1.c:9368). IfNoHope now skips the lookup when seekHit covers the prefix. On an index over (a,b), a matching first IN value needs zero prefix probes and an initial miss needs one. All 19 EXPLAIN programs, counters and results match C, including the deferred delete in 15.1.7. fkey2.test passes 1216/1216, without_rowid3.test 1197/1197, in6.test 10/10 and TestExplainParity 1030/1030.
    - [ ] **9.4.8.f.4** sweep shard 4/5 — rows 139–184
      - [ ] **9.4.8.f.4.a** `subquery.test` passes 80/81, including all 13 affinity checks in 11.*. Case 10.2 still differs in EXPLAIN QUERY PLAN. Pascal scans v2 then searches t1 using x12. C searches t1 using x11 then v2 using an automatic covering index.
      - [X] **9.4.8.f.4.b** Compound SELECTs preserve compatible column affinities. `sqlite3ExprDataType` now accounts for column and subquery affinities, CASE results, concatenation and numeric operators (expr.c:97–165, select.c:2377–2398). For example, the integer 1 still equals '01' after a UNION with a REAL column. All 372 focused UNION affinity probes match C. TestGroupOrder passes 49/49 and TestExplainParity 1026/1026.
      - [X] **9.4.8.f.4.c** `subquery.test` 10.4 keeps the recursive CTE as the outer loop after the affinity correction. SELECT propagates the planner’s row estimate and reduces it for recursive UNION queues that discard duplicates (select.c:8283–8291). The plan scans deltasof and searches blob by rowid.
      - [X] **9.4.8.f.4.d** `with3.test` 3.1.2–3 and `subquery.test` 10.4 preserve the expected join order. Full scans use the planner’s row estimate and filter adjustments (where.c:3037–3126, 4172, 6417–6440, 7079). The old four-row estimate hid the difference between LIMIT 1 and LIMIT 1000000. All 76 focused recursive plans match C. TestWhereSimple passes 46/46, TestWherePlanner 679/679 and TestExplainParity 1026/1026.
      - [X] **9.4.8.f.4.e** Count pre-bound outer columns in every intervening name context. Nested scalar, IN and EXISTS subqueries see each outer row, independent IN subqueries stay cached and only independent CTEs share materialisations (resolve.c:845–852, 1368–1391, 1929–1938, select.c:8122–8128). TestUpdateCorrelated passes 49/49, TestCteOuterID 30/30, subquery2.test 30/30 and TestExplainParity 1026/1026.
      - [X] **9.4.8.f.4.f** Local and outer SELECTs use the same bare column lookup. Ambiguous references fail at prepare time, including in arguments to table-valued functions. RIGHT and FULL JOIN preserve unmatched keys through nested subqueries (resolve.c:437–469, 752–784). All 90 focused join probes match C. TestUpdateCorrelated passes 53/53 and TestExplainParity 1026/1026.
      - [ ] **9.4.8.f.4.g** For `INSERT INTO dst SELECT (SELECT (SELECT * FROM (SELECT v))) FROM src z ORDER BY z.k`, both scalar subqueries are correlated and the database bytes match C. Tcl EXPLAIN still omits the CO-ROUTINE line and estimates 216 for the subquery scan instead of 64 (select.c:8054–8056).
      - [X] **9.4.8.f.4.h** `sqlite3GetVdbe` checks `SQLITE_FactorOutConst` before enabling constant factoring (select.c:2472–2482, sqliteInt.h:1902). With `optimization_control db factor-constants 0`, all five focused SELECT programs match C. Upstream `tkt-80ba201079.test` now passes 14/14 including the EXPLAIN comparison in 150. `triggerC.test` passes 119/119 including 14.2.
        - [ ] With `factor-constants 1` the Tcl command disables other optimizations (test1.c:8338–8356). Pascal still emits ReleaseReg for `SELECT n+42 FROM q` on `q(n)` (vdbeaux.c:1508). The trigger program in triggerC-14 also differs in coroutine addresses with either setting. Both engines insert (1,2,3).
    - [ ] **9.4.8.f.5** sweep shard 5/5 — rows 185–229. `windowpushd.test` passes 35/35 under `--category tcl-internal`. Promoted `window1.test` to tcl-feature and pas-strict (see **9.4.divbug.97.a**).
    - [ ] **9.4.8.f.6** re-probe long-running skips `writecrash.test` + `securedel2.test` — still 240 s watchdog timeouts with 0 subtests in the 2026-06-09 sweep (ex-divbug.84, closed; siblings select4/printf now PASS and were promoted to pas-strict)
  - [ ] **9.4.8.g** PORTED-but-UNTESTED features. The historical `tcl-failed-tests.md` includes 91 pas-strict files with zero reported subtests, now counted as SKIP. Some exit before their first `do_test` because `tester_min.tcl` mirrors an oracle without the matching `ENABLE_*` option. Build oracle and port variants with the option, enable the capability, sweep the gated tests and review their STATUS.txt rows. Engine gaps where the current oracle already has the feature are tracked under **6.41**.
    - [ ] **9.4.8.g.1** **stat4** — opt in with `STAT4=1` in build.sh (10.1.42.b.7). The planner sets SQLITE_BLDF2_2NDPASS when STAT4 revises an equality estimate. sqlite3WhereBegin still needs to rebuild the candidate loops in that case (where.c:3518–3524,7083–7102). Build a `-DSQLITE_ENABLE_STAT4` oracle, flip `stat4=1`, sweep analyze3/5/6/8/D/E/F/G, skipscan5/6, tkt-cbd054fa6b (11 currently-empty files).
    - [ ] **9.4.8.g.2** **icu** — ported (6.40.2 DONE) but `icu=0` / `icu_collations=0` because the oracle lacks libicu.  Build an `-DSQLITE_ENABLE_ICU` oracle linked against libicu, flip the flags, sweep icu.test (449 subtests) + fts3expr4.test (881).
    - [ ] **9.4.8.g.3** **preupdate hook + snapshot API** — engine code ported (6.40.3 DONE) but `preupdate=0`/`snapshot=0` mirror the oracle (no ENABLE_PREUPDATE_HOOK / ENABLE_SNAPSHOT) and the snapshot Tcl trampolines are deliberately NOT registered (6.40.7).  Build an oracle with both options, register the trampolines, flip the flags, sweep hook2.test (568 subtests), preupdate.test, snapshot*.test (6 files).

#### 9.4 — Missing routines still to port (engine + harness gaps)

> First-class list of the genuinely-unported code behind the remaining
> live FAILs. The `divbug.*` bullets below track *symptoms*; these track
> the *routine to port*. (See also fts5 `divbug.68.a` and FTS3/4 merge perf `12.4`.)

- [X] **9.4.port.coroutine-from** Single-source FROM-subquery coroutine consumer routed through sqlite3WhereBegin (b66e4b4, ba81bb8, select.c:8043/8265). Fixed autoindex5-1.1, with5-310, update-21.12 and pushdown-6.1/6.2/6.3. TestExplainParity 1026/1026. Subsequent fixes covered with1-19.1b/22.1 (82d56a4, cc4c3ca). Fresh runs also pass autoindex5-3.0.
- [X] **9.4.port.cte-selid-reuse** with1-19.1b FIXED (82d56a4) — copied CTE-body selId wasn't renumbered (resolveFromTermToCte SelectDup retains def selId; C renumbers under Walker.eCode select.c:5976), so isSelfJoinView merged two same-name CTEs (v2/v3 `t4`). Added gViewBodyExpandDepth + selId renumber when depth>0; re-added flatten restart loop (bDidSingleFlatten flag, full SF_Aggregate/pGroupBy/pHaving/SF_HasAgg/pWin guards). TestExplainParity 1026/1026, with1 0 errors, no regressions (with2/4/5,pushdown,update,view,trigger2,tkt* green).
- [X] **9.4.port.intarray-addr** Ported intarray_addr + siblings int64array_addr/doublearray_addr/textarray_addr Tcl cmds (TestModuleTest1.pas, test1.c:3836..3962/9110..9113); tabfunc01 now 1 err/140 (residual 1370 stale newer-version expectation — 3.53 oracle also returns 0 for generate_series(0,0,0)).
- [X] **9.4.port.fs-schema-vtab** DONE — both modules ported+registered+load: TestModuleSchema.pas (test_schema.c, vtab2 0/18, vtabH 0/26) + TestModuleFs.pas fs/fsdir/fstree (test_fs.c, fts4content 0/128, no more "no such module: fs").

#### 9.4 divergence buckets (canonical ledger — STATUS.txt/SKIP.md cites resolve here)

- [X] **9.4.divbug.1** `select1.test select1-4.4`
- [X] **9.4.divbug.2** SQL error messages drop their format-arg tails
- [X] **9.4.divbug.3** Schema introspection result columns reordered / missing
- [X] **9.4.divbug.4** `update.test` sub-test `update-10.1` reported spurious
- [X] **9.4.divbug.5** `numcast.test` 0/51 → 51/51 Ok
- [X] **9.4.divbug.6** Doubled error string in `db1 eval`'s error return
- [X] **9.4.divbug.7** `insert.test` hangs
- [X] **9.4.divbug.8** `index.test` segfaults at `index-3.3`
- [X] **9.4.divbug.9** `lastinsert.test` segfaults right after
- [X] **9.4.divbug.10** `boundary1.test` SELECTs returned `{}`
- [X] **9.4.divbug.11** Compound
- [X] **9.4.divbug.12** `update-17.10` segfault
- [X] **9.4.divbug.13** Inequality-scan row ordering
- [X] **9.4.divbug.14** SQL errors drop object name
- [X] **9.4.divbug.15** `no such function` not raised at prepare
- [X] **9.4.divbug.16** `affinity3.test` segfault
- [X] **9.4.divbug.17** Subquery-nested aggregate evaluated row-wise
  - [X] **9.4.divbug.17.a** `sqlite3ReferencesSrcList` excludes only the cursors introduced by each argument subquery. Correlated columns in any compound arm, aggregate ORDER BY or FILTER bind to the nearest enclosing source (expr.c:7088–7212, resolve.c:1307–1352). TestGroupOrder covers SELECT and INSERT. TestUpdateCorrelated checks that a target-only aggregate leaves UPDATE rows unchanged.
  - [ ] **9.4.divbug.17.b** EXPLAIN still differs for a scalar compound and a final positional ORDER BY. With `q(g,x)`, `t(y)` and `saved(v)`, `SELECT (SELECT q.x AS c UNION SELECT y FROM t ORDER BY c) FROM q` emits 72 opcodes vs 78 in C. `INSERT INTO saved SELECT (SELECT sum((SELECT q.x)) FROM t) FROM q ORDER BY 1` emits 43 vs 56 (select.c:8198, 8420–8421). Both differences reproduce at 99a47d7.
  - [X] **9.4.divbug.17.c** Read `NC_HasAgg` after resolving the result list. A nested aggregate reached later through WHERE or ORDER BY keeps its owner without making the query aggregate. The EXISTS join rewrite checks the aggregate's depth (resolve.c:1953–1966, select.c:7336–7341). TestGroupOrder covers stored rows, misuse errors and grouped HAVING.
  - [X] **9.4.divbug.17.d** Grouped EXISTS tests HAVING and skips result expressions (select.c:1202, 8736). TestGroupOrder 70–72 cover a skipped overflow, ORDER BY and INSERT with a correlated aggregate. TestGroupOrder passes 72/72 and TestExplainParity 1026/1026.
  - [X] **9.4.divbug.17.e** Use `IsWindowFunc` to distinguish FILTER from OVER when attaching an aggregate ORDER BY (sqliteInt.h:3205, expr.c:1203–1257). Scalar calls report FILTER first in SELECT and standalone expressions (resolve.c:1280–1290). TestGroupOrder 105–120 cover DISTINCT, aliases, skipped sort keys, stored rows, triggers and invalid writes.
    - Multi-row VALUES emits result expressions directly unless a window requires compound SELECT processing (select.c:2853–2885). TestGroupOrder 121–132 cover missing aggregate accumulators, skipped rows, triggers, scalar subqueries, explicit UNION ALL and the coroutine fallback (insert.c:690–699).
  - [X] **9.4.divbug.17.f** Resolve aggregate ownership through the name context before copying a result alias. Only direct aggregates gain depth when referenced in a HAVING subquery (resolve.c:39–46, 91, 1330–1352, 1912–1941, expr.c:7455). TestGroupOrder 83–90 cover rejected inserts, trigger effects, shadowing and valid outer aliases. All 828 focused comparisons match C. TestExplainParity passes 1,026/1,026.
  - [ ] **9.4.divbug.17.g** On `q(g,x)` and `t(y)`, EXPLAIN for `SELECT count(*) AS v FROM q HAVING (SELECT v FROM t)=4` uses SCopy at opcode 15 instead of Copy. The same scalar output difference occurs on 7da6802 for `SELECT (SELECT sum(q.x) FROM t) AS v FROM q HAVING v>0` (select.c:1209–1213). The grouped form `SELECT (SELECT sum(q.x+y) FROM t) AS v FROM q GROUP BY g HAVING (SELECT v)>0` still uses SorterOpen P2=1 vs 2 in C.
  - [X] **9.4.divbug.17.h** Validate result aliases against their own name context while resolving aggregate arguments, ORDER BY and FILTER (resolve.c:674–683, 1292–1334, 2191–2229). TestGroupOrder 91–99 cover rejected writes, window FILTER and the crash in `SELECT sum(sum(x)) OVER () AS v FROM q GROUP BY g ORDER BY sum(x ORDER BY v)`. The 1,568 review cases and 336 additional cases match C for stored rows and trigger effects.
  - [ ] **9.4.divbug.17.i** Thirteen mixed-error cases retain different diagnostics. On `q(g,x)`, `SELECT count(*) AS v FROM q GROUP BY g HAVING max(y) FILTER(WHERE (SELECT v))` reports the missing column y before the invalid alias. C reports `misuse of aliased aggregate v`. Both versions reject the statement.
  - [X] **9.4.divbug.17.j** Check literal positions before resolving names in GROUP BY and ORDER BY (resolve.c:1797–1824). `SELECT 2 AS k,x FROM q GROUP BY k` forms one group even when x varies. TestGroupOrder 100–104 cover inserted rows, trigger calls, constant aliases and explicit column positions.
- [X] **9.4.divbug.18** WITHOUT ROWID vtab `xUpdate`
- [X] **9.4.divbug.19** `autoindex5.test` passes 8/8 on fcc4d3c, including 1.1 and 3.0. See **9.4.port.coroutine-from**.
- [X] **9.4.divbug.20** BETWEEN-on-indexed-column planner
- [X] **9.4.divbug.21** Cross-connection EXCLUSIVE lock detection +
- [X] **9.4.divbug.22** page_size=65536 overflow — bigrow+btree01 PASS
- [X] **9.4.divbug.23** Correlated FROM-subquery EQP shape
- [X] **9.4.divbug.24** sqlite_sequence AUTOINCREMENT — aggnested PASS
- [X] **9.4.divbug.24.b** aggnested-3.3 wrong scalar-subquery value +
- [X] **9.4.divbug.24.b.4** aggnested-3.11 "misuse of aggregate: max()"
- [X] **9.4.divbug.25** `update-19.10
- [X] **9.4.divbug.26** Echo vtab INSERT fails
- [X] **9.4.divbug.27** Engine OOM-recovery path segfaults under an injected
- [X] **9.4.divbug.28** EXPLAIN QUERY PLAN segfaults on multi-table queries
- [X] **9.4.divbug.41** EQP LAST-N-TERMS-OF — eqp2/cost/fordelete/delete2 PASS
- [X] **9.4.divbug.29** TEXT-affinity column stores `'0x119'` literal as
- [X] **9.4.divbug.30** ORDER BY NOCASE mis-order — collate4/collate8 PASS
- [X] **9.4.divbug.31** "malformed" on non-corrupt — collate3/count PASS (btree fixed)
- [X] **9.4.divbug.32** Readonly-DB DELETE returns `unknown error` instead of
- [X] **9.4.divbug.33** `count(DISTINCT …)` returns 1 instead of 0 for an
- [X] **9.4.divbug.34** `PRAGMA page_size` reports build default
- [X] **9.4.divbug.35** Float-to-text precision artefacts: `-1.11` →
- [X] **9.4.divbug.36** `PRAGMA journal_mode=off` silently ignored
- [X] **9.4.divbug.37** WAL `wal_hook` callback reports 0 frames where
- [X] **9.4.divbug.38.a** Malformed `REFERENCES … ON` parser error message
- [X] **9.4.divbug.38.b** FK-cascade picks wrong target row
- [X] **9.4.divbug.39** `CREATE TABLE AS SELECT`
- [X] **9.4.divbug.40** `DEFAULT` clause: error text drops column-name
- [X] **9.4.divbug.42** Mis-triaged: root was an engine SIGSEGV on
- [X] **9.4.divbug.43** `ORDER BY
- [X] **9.4.divbug.44** Misclassified cluster
- [X] **9.4.divbug.45** `HAVING` with non-aggregate predicate over-filters
- [X] **9.4.divbug.46** `LIMIT N` combined with subquery / DESC clamps wrong
- [X] **9.4.divbug.47** Numeric `_` digit-separator literals not parsed
- [X] **9.4.divbug.48** Hex-literal overflow detection: error text drops the
- [X] **9.4.divbug.49** Generated-column
- [X] **9.4.divbug.50** JSON output float formatting: integer-valued JSON
- [X] **9.4.divbug.51** JSON error-message text divergences
- [X] **9.4.divbug.52** JSON `subtype()` / `sqlite_subtype()` function
- [X] **9.4.divbug.53** Parser error reports `near token: syntax error`
- [X] **9.4.divbug.54** ORDER BY DESC + LIMIT+OFFSET on a partially-satisfied
- [X] **9.4.divbug.55** EQP detail-string divergences
- [X] **9.4.divbug.56** Default `LIKE` collation matches both cases when
- [X] **9.4.divbug.57** `sqlite3_open_v2(..., SQLITE_OPEN_READONLY, ...)` not
- [X] **9.4.divbug.58** `CREATE INDEX …
- [X] **9.4.divbug.59** JOIN USING/NATURAL: prefix-qualified column reference
- [X] **9.4.divbug.60** Tcl bridge coerces integer values bound through
- [X] **9.4.divbug.61** Harness gap: `fts3_common.tcl` not staged in
- [X] **9.4.divbug.62** test1.c `sqlite3_*` Tcl trampolines
  - [X] **9.4.divbug.62.a** `sqlite3_mprintf_*` family
  - [X] **9.4.divbug.62.b** Statement-level introspection
  - [X] **9.4.divbug.62.c** Binding API
  - [X] **9.4.divbug.62.d** Resource accounting: `sqlite3_status`
  - [X] **9.4.divbug.62.e** Function/extension management
  - [X] **9.4.divbug.62.f** Config & legacy: `sqlite3_config_pmasz`
- [X] **9.4.divbug.63** tcl-shim helper cmds
- [X] **9.4.divbug.63.sweep** Full live-driver bridge sweep
- [X] **9.4.divbug.64** `db func` and `db format` subcommands unported
- [X] **9.4.divbug.65** Tester Tcl globals `::DB` / `::STMT`
- [X] **9.4.divbug.66** SQL functions/extensions unregistered
  - [X] **9.4.divbug.66.a** Register `randstr(N,M)` from test_func.c:40 +
- [X] **9.4.divbug.67** `stmtrand` SQL extension unported
- [X] **9.4.divbug.68** PRAGMA module_list fts5 row — pragma5 PASS
  - [ ] **9.4.divbug.68.a** Port fts5 vtab module (ext/fts5/*.c) — XL, ~29 kLOC C.  REFRAMED: the oracle `/home/bpsa/app/sqlite3/sqlite3` is built WITHOUT fts5 (compile_options = ENABLE_FTS3/FTS4 only; `CREATE VIRTUAL TABLE..USING fts5` → "no such module: fts5" on BOTH engines; `nm -D` has no fts5 syms).  So module_list must NOT contain fts5 to stay faithful — current state (cap `fts5=0`, module absent) already matches; pragma5's fts5 row is gated behind `ifcapable fts5` and skipped.  Do NOT register an fts5 module while the oracle lacks it (would cause a module_list divergence and there is no oracle to verify any fts5 behaviour against).  Component/LOC map + port-order in memory project_fts5_port_map.md.
    - [X] **9.4.divbug.68.a.1** Port fts5_varint.c (344 LoC, zero deps) → src/passqlite3fts5varint.pas; bench src/tests/TestFts5Varint.pas (self-check + `dump` mode) byte-parity vs verbatim-C ref over 20020 values incl. all 1..9-byte boundaries: 60060/60060 lines identical.
    - [ ] **9.4.divbug.68.a.2** Port fts5_buffer.c (411 LoC) — Fts5Buffer grow/append/varint helpers + poslist iterators; deps: fts5_varint, sqlite3 malloc.
    - [ ] **9.4.divbug.68.a.3** Port fts5_hash.c (590 LoC) — in-memory term hash (Fts5Hash); deps: fts5_buffer, fts5_varint.
    - [ ] **9.4.divbug.68.a.4** Port fts5_config.c (1125 LoC) — CREATE-arg parser, Fts5Config; deps: tokenizer registry, fts5Int.h structs.
    - [ ] **9.4.divbug.68.a.5** Port fts5_tokenize.c (1490 LoC) + fts5_unicode2.c (780 LoC tables) — unicode61/ascii/porter/trigram tokenizers; deps: fts5_config.
    - [ ] **9.4.divbug.68.a.6** Port fts5_index.c (9545 LoC, BIGGEST) — segment b-tree / doclist storage; deps: fts5_buffer, fts5_hash, fts5_config, sqlite3 btree. Split into structmap/segwrite/segread/iter/merge sub-passes.
    - [ ] **9.4.divbug.68.a.7** Port fts5_storage.c (1530 LoC) — %_content/%_docsize/%_config shadow-table I/O; deps: fts5_index, fts5_config.
    - [ ] **9.4.divbug.68.a.8** Port fts5parse.y (lemon) → fts5parse + fts5_expr.c (3286 LoC) — MATCH query parser/evaluator; deps: fts5_index iterators, fts5_config. (fts5parse.c lemon-generated, excluded from diff.)
    - [ ] **9.4.divbug.68.a.9** Port fts5_main.c (3900 LoC) — the vtab module xConnect/xBestIndex/xFilter/xColumn/xUpdate + sqlite3Fts5Init; deps: ALL above. ONLY THIS registers the `fts5` module (gate on oracle gaining fts5 first).
    - [ ] **9.4.divbug.68.a.10** Port fts5_aux.c (821 LoC: bm25/highlight/snippet) + fts5_vocab.c (819 LoC: fts5vocab module); deps: fts5_main, fts5_index.
- [X] **9.4.divbug.69** `PRAGMA temp.<header_value>` SIGSEGV
- [X] **9.4.divbug.70** parser/resolver error-text — parser1/tokenize/quote/select1 PASS
- [X] **9.4.divbug.71** STRICT-typed table mis-error path
- [X] **9.4.divbug.71.b** PRAGMA quick_check/integrity_check single-table form
- [X] **9.4.divbug.71.c** ALTER ADD COLUMN error wrapper
- [X] **9.4.divbug.72** row-value misuse detection — rowvalue PASS
- [X] **9.4.divbug.73** `rowid` post-INSERT resolution returns 0
- [X] **9.4.divbug.74** UPSERT `ON CONFLICT DO UPDATE` increments target row
  - [X] **9.4.divbug.74.a** Reject unknown `excluded` columns, honor visible rowids and local aliases, bind correlated scalar expressions per proposed row and preserve column tokens during ALTER. `upsert1`–`upsert5`, `upsertfault` and `gencol1` pass.
  - [X] **9.4.divbug.74.b** Pass the UPSERT name context through SELECT preparation so derived tables and CTEs can read each proposed row. `TestUpdateCorrelated` checks `excluded` in SET and WHERE, local aliases, invalid columns and the independent LIMIT scope. It also checks that a subquery aggregate referencing only the UPDATE target reports misuse and leaves the rows unchanged.
  - [X] **9.4.divbug.74.c** Resolve qualified references in each expanded SELECT scope, testing both the qualifier and the column before stopping. Count matching columns before implicit rowids and propagate correlation through nested and compound SELECTs. `TestUpdateCorrelated` covers alias reuse, ambiguity, rowids and DELETE RETURNING.
  - [X] **9.4.divbug.74.d** Resolve qualified columns in trigger UPSERT subqueries during ALTER. `TestUpdateCorrelated` checks the stored trigger SQL and fires the trigger after both column and table renames. The same alias names different tables in SET and WHERE, so only references to the renamed column change.
- [X] **9.4.divbug.75** select7 correlated `no such column: P.pk`
- [X] **9.4.divbug.76** View-column resolution / no-FROM-inside-FROM-subquery
- [X] **9.4.divbug.77** Cross-schema trigger validation error text
- [X] **9.4.divbug.78** Wide-table SCAN+predicate mis-count
- [X] **9.4.divbug.79** windowE ROWS-framing permute — windowE PASS
- [X] **9.4.divbug.80** `ORDER BY without LIMIT on DELETE/UPDATE` not detected
- [X] **9.4.divbug.80.a** STALE — UDL parser+codegen already fully ported & enabled; wherelimit/e_delete/upfrom2 all 0-err, semantics verified.
- [X] **9.4.divbug.80.b** wherelimit3 planner EQP — wherelimit3 PASS
- [X] **9.4.divbug.81** Attached / `query_only` DB readonly enforcement
- [X] **9.4.divbug.82** INSERT…RETURNING / scalar-function eval returns empty
- [X] **9.4.divbug.83** where* row-order — whereA/whereC/whereD/whereG PASS
- [X] **9.4.divbug.84** Long-running tests hit the 20 s per-test driver
- [X] **9.4.divbug.85** `collate5.test`
- [X] **9.4.divbug.86** Sibling-of-.84 driver-timeout family
- [X] **9.4.divbug.87** result-divergence cluster — in2/in7/index9/insert/joinC/nulls1 PASS; residual mmapwarm (resolved — doctored local expectation restored to upstream 507; see .056) + savepoint6 (timeout)
  - [X] **9.4.divbug.87.001** `backup4`
  - [X] **9.4.divbug.87.002** `backup5`
  - [X] **9.4.divbug.87.003** `badutf`
  - [X] **9.4.divbug.87.004** `capi2`
  - [X] **9.4.divbug.87.005** `colmeta`
  - [X] **9.4.divbug.87.006** `corruptC`
  - [X] **9.4.divbug.87.007** `corruptM`
  - [X] **9.4.divbug.87.008** `delete4`
  - [X] **9.4.divbug.87.009** `descidx1`
  - [X] **9.4.divbug.87.010** `diskfull`
  - [X] **9.4.divbug.87.011** `eval`
  - [X] **9.4.divbug.87.012** `exec`
  - [X] **9.4.divbug.87.013** `exprfault`
  - [X] **9.4.divbug.87.014** `exprfault2`
  - [X] **9.4.divbug.87.015** `func3`
  - [X] **9.4.divbug.87.016** `fuzz-oss1`
  - [X] **9.4.divbug.87.017** `gcfault`
  - [X] **9.4.divbug.87.018** `gencol1`
  - [X] **9.4.divbug.87.019** `having`
  - [X] **9.4.divbug.87.020** `hexlit`
  - [X] **9.4.divbug.87.021** in2 PASS
  - [X] **9.4.divbug.87.022** `in5`
  - [X] **9.4.divbug.87.023** `in6`
  - [X] **9.4.divbug.87.024** in7 PASS
  - [X] **9.4.divbug.87.025** `index`
  - [X] **9.4.divbug.87.026** `index3`
  - [X] **9.4.divbug.87.027** `index8`
  - [X] **9.4.divbug.87.028** index9 PASS
  - [X] **9.4.divbug.87.029** `indexA`
  - [X] **9.4.divbug.87.030** `indexedby`
  - [X] **9.4.divbug.87.031** `indexexpr3-1.1`
  - [X] **9.4.divbug.87.032** insert PASS
  - [X] **9.4.divbug.87.033** `insert2`
  - [X] **9.4.divbug.87.034** `insert3`
  - [X] **9.4.divbug.87.035** `insertfault`
  - [X] **9.4.divbug.87.036** `instrfault`
  - [X] **9.4.divbug.87.037** `intpkey`
  - [X] **9.4.divbug.87.038** `intreal`
  - [X] **9.4.divbug.87.039** `istrue`
  - [X] **9.4.divbug.87.040** `join5`
  - [X] **9.4.divbug.87.041** `join7`
  - [X] **9.4.divbug.87.042** `join9`
  - [X] **9.4.divbug.87.043** joinC PASS
  - [X] **9.4.divbug.87.044** `joinI`
  - [X] **9.4.divbug.87.045** `limit`
  - [X] **9.4.divbug.87.046** `limit2`
  - [X] **9.4.divbug.87.047** `lock`
  - [X] **9.4.divbug.87.048** `lock7`
  - [X] **9.4.divbug.87.049** `minmax`
  - [X] **9.4.divbug.87.050** `minmax2`
  - [X] **9.4.divbug.87.051** `minmax3`
  - [X] **9.4.divbug.87.052** `misc2`
  - [X] **9.4.divbug.87.053** `misc3`
  - [X] **9.4.divbug.87.054** `misc4`
  - [X] **9.4.divbug.87.055** `misc5`
  - [X] **9.4.divbug.87.056** mmapwarm PASS 7/7 — root cause: local copy of ../sqlite3/test/mmapwarm.test had been edited 1.0 expectation 507→506 based on a shell-only repro (shells run with default PENDING_BYTE 0x40000000, so the pending-byte page never lands inside the 506-page db). Under the real harness (tester.tcl:102 / tester_min.tcl:1040 set pending byte 0x10000; page_size 1024 ⇒ locking page = page 65 is skipped by allocateBtreePage, btree.c:6764) BOTH the C testfixture and the Pascal port produce 507 — verified by building the stock testfixture (`make testfixture`, -DSQLITE_DEFAULT_PAGE_SIZE=1024): it also returned 507 and failed the doctored 506. Upstream mmapwarm.test has expected 507 since its 2017 introduction. Fix: restored ../sqlite3/test/mmapwarm.test 1.0 expectation to {507}. No engine or harness change; port==oracle==507 == upstream expectation.
  - [X] **9.4.divbug.87.057** `notnullfault`
  - [X] **9.4.divbug.87.058** `null`
  - [X] **9.4.divbug.87.059** nulls1 PASS
  - [X] **9.4.divbug.87.060** `orderby5`
  - [X] **9.4.divbug.87.061** `orderbyA`
  - [X] **9.4.divbug.87.062** `quickcheck`
  - [X] **9.4.divbug.87.063** `resolver01` 5.1
  - [X] **9.4.divbug.87.064** `rowhash`
  - [ ] **9.4.divbug.87.065** savepoint6 live FAIL — TIMEOUT (~60s watchdog), 0 real subtest failures; perf/timeout class, not correctness.
  - [X] **9.4.divbug.87.066** `securedel`
  - [X] **9.4.divbug.87.067** `tkt2920`
  - [X] **9.4.divbug.87.068** `tkt3442` `no such column: 5000`
  - [X] **9.4.divbug.87.069** `tkt3718`
  - [X] **9.4.divbug.87.070** `transitive1`
  - [X] **9.4.divbug.87.071** `upfrom1`
  - [X] **9.4.divbug.87.072** `upsert1`
  - [X] **9.4.divbug.87.073** `upsert4`
- [X] **9.4.divbug.88** Tcl-bridge command long-tail — cited tests PASS (cksumvfs etc.); no live bridge FAILs remain
  - [X] **9.4.divbug.88.001** `badutf2`
  - [X] **9.4.divbug.88.002** `bindxfer`
  - [X] **9.4.divbug.88.003** `cacheflush`
  - [X] **9.4.divbug.88.004** `capi3d`
  - [X] **9.4.divbug.88.005** `capi3e`
  - [X] **9.4.divbug.88.006** `chunksize`
  - [X] **9.4.divbug.88.007** `cksumvfs`
  - [X] **9.4.divbug.88.008** `close`
  - [X] **9.4.divbug.88.009** `collate7`
  - [X] **9.4.divbug.88.010** `colname`
  - [X] **9.4.divbug.88.011** `corrupt`
  - [X] **9.4.divbug.88.012** `corrupt2`
      - [X] **`{SQLITE_CORRUPT}` symbolic vs `11` numeric** (10.2)
  - [X] **9.4.divbug.88.013** `corrupt3`
  - [X] **9.4.divbug.88.014** `corrupt4`
  - [X] **9.4.divbug.88.015** `corrupt6`
  - [X] **9.4.divbug.88.016** `corrupt7`
  - [X] **9.4.divbug.88.017** `corruptE`
  - [X] **9.4.divbug.88.018** `corruptG`
  - [X] **9.4.divbug.88.019** `corruptH`
  - [X] **9.4.divbug.88.020** `corruptI`
  - [X] **9.4.divbug.88.021** `corruptJ`
  - [X] **9.4.divbug.88.022** `corruptK`
  - [X] **9.4.divbug.88.023** `corruptN`
  - [X] **9.4.divbug.88.024** `dataversion1`
  - [X] **9.4.divbug.88.025** `delete_db`
  - [X] **9.4.divbug.88.026** `e_createtable`
  - [X] **9.4.divbug.88.027** `e_dropview`
  - [X] **9.4.divbug.88.028** `e_reindex`
  - [X] **9.4.divbug.88.029** `e_select2`
  - [X] **e_select-0.2.0001.1 family** no-FROM GROUP BY admitted by aggregate
  - [X] **9.4.divbug.88.030** `e_update`
  - [X] **9.4.divbug.88.031** `e_uri`
  - [X] **9.4.divbug.88.032** `e_wal`
  - [X] **9.4.divbug.88.033** `e_walauto`
  - [X] **9.4.divbug.88.034** `enc3`
  - [X] **9.4.divbug.88.035** `errmsg`
  - [X] **9.4.divbug.88.036** `fallocate`
  - [X] **9.4.divbug.88.037** `filectrl`
  - [X] **9.4.divbug.88.038** `filefmt`
  - [X] **9.4.divbug.88.039** `hook`
  - [X] **9.4.divbug.88.040** `indexexpr1`
  - [X] **9.4.divbug.88.041** `interrupt2`
  - [X] **9.4.divbug.88.042** `ioerr`
  - [X] **9.4.divbug.88.043** `join`
  - [X] **9.4.divbug.88.044** `joinH`
  - [X] **9.4.divbug.88.045** `json102`
  - [X] **9.4.divbug.88.046** `json502`
  - [X] **9.4.divbug.88.047** `laststmtchanges`
  - [X] **9.4.divbug.88.048** `lock5`
  - [X] **9.4.divbug.88.049** `main`
  - [X] **9.4.divbug.88.050** `memsubsys1`
  - [X] **9.4.divbug.88.051** `memsubsys2`
  - [X] **9.4.divbug.88.052** `misc6`
  - [X] **9.4.divbug.88.053** `misuse`
  - [X] **9.4.divbug.88.054** `mjournal`
  - [X] **9.4.divbug.88.055** `multiplex4`
  - [X] **9.4.divbug.88.056** `nan`
  - [X] **9.4.divbug.88.057** `nolock`
  - [X] **9.4.divbug.88.058** `normalize`
  - [X] **9.4.divbug.88.059** `notnull2`
  - [X] **9.4.divbug.88.060** `trans3`
  - [X] **9.4.divbug.88.061** `upfrom4`
  - [X] **9.4.divbug.88.062** `varint`
  - [X] **9.4.divbug.88.063** `capi3d` follow-up
  - [X] **9.4.divbug.88.064** `capi3d` engine bug
  - [X] **9.4.divbug.88.065** `filectrl` follow-ups
  - [X] **9.4.divbug.88.066** `varint` engine bug
  - [X] **9.4.divbug.88.067** `filectrl` follow-up
  - [X] **9.4.divbug.88.068** cksumvfs full port — cksumvfs PASS
    - [X] **9.4.divbug.88.068.a** `PRAGMA <unknown>` must dispatch to
    - [X] **9.4.divbug.88.068.b** multi-overflow reopen SIGSEGV — fixed (cksumvfs PASS, btree byte-identical at 1M rows)
  - [X] **9.4.divbug.88.069** multiplex full port — landed, not in live FAIL set
    - [X] **9.4.divbug.88.069.a** `SQLITE_ENABLE_8_3_NAMES` arms in
    - [X] **9.4.divbug.88.069.b** `sqlite3_delete_database` Tcl command
- [X] **9.4.divbug.89** empty-driver-diagnostic cluster — corruptB/e_changes/e_totalchanges/index4/index5/joinB PASS; residual fuzz = timeout
  - [X] **9.4.divbug.89.001** `corruptB`
  - [X] **9.4.divbug.89.002** `e_changes`
  - [X] **9.4.divbug.89.003** `e_totalchanges`
  - [X] **9.4.divbug.89.004** `fuzz`
  - [X] **9.4.divbug.89.005** `index4`
  - [X] **9.4.divbug.89.006** `index5`
  - [X] **9.4.divbug.89.007** `join6`
  - [X] **9.4.divbug.89.008** `joinA`
  - [X] **9.4.divbug.89.009** `joinB`
  - [X] **9.4.divbug.89.010** `joinD`
  - [X] **9.4.divbug.89.011** `manydb`
  - [X] **9.4.divbug.89.012** `tkt3080`
  - [X] **9.4.divbug.89.013** `joinA`
  - [X] **9.4.divbug.89.014** joinB PASS
  - [X] **9.4.divbug.89.015** `joinD`
  - [X] **9.4.divbug.89.016** `fuzz` residual
- [X] **9.4.divbug.90** extension/VFS registration residue — io PASS; no live FAILs
  - [X] **9.4.divbug.90.001** `btree02`
  - [X] **9.4.divbug.90.002** `extension01`
  - [X] **9.4.divbug.90.003** `func4`
  - [X] **9.4.divbug.90.004** `func9`
  - [X] **9.4.divbug.90.005** `indexexpr2` PASS 126/126
  - [X] **9.4.divbug.90.006** io devsym VFS — io.test PASS
  - [X] **9.4.divbug.90.007** `memdb`
  - [X] **9.4.divbug.90.008** `misc8-3.0` SIGSEGV
- [ ] **9.4.divbug.91** Tcl harness follow-up. Recheck the three pas-soft citations still here (`avtrans`, `backup`, `backup_ioerr`) before closing. The historical log shows passes for the first two and a watchdog timeout for the third. The QRF suites below pass.
  - [X] a4 2026-06-05: strftime/sqlite3_libversion_number/save_prng_state/reset_
  - [X] **9.4.divbug.92** incrvacuum `no such column: t2.oid`
  - [X] **9.4.divbug.91.001** `avtrans`
  - [X] **9.4.divbug.91.002** `backup`
  - [X] **9.4.divbug.91.003** `backup_ioerr`
  - [X] **9.4.divbug.91.004** `bind`
  - [X] **9.4.divbug.91.005** `capi3b`
  - [X] **9.4.divbug.91.006** `fuzz3`
  - [X] **9.4.divbug.91.007** `interrupt`
  - [X] **9.4.divbug.91.008** `join3`
  - [X] **9.4.divbug.91.009** `mallocAll`
  - [X] **9.4.divbug.91.010** `memleak`
  - [X] **9.4.divbug.91.011** qrf01 passes 106/106 on fcc4d3c. Ported ext/qrf/qrf.c to src/tests/tcl/PasQrf.pas with DbFormatArm dispatch in PasTclSqlite.pas.
  - [X] **9.4.divbug.91.012** qrf02–06 pass all 4, 9, 1, 4 and 5 checks respectively on fcc4d3c.
  - [X] **9.4.divbug.91.013** `savepoint2`
  - [X] **9.4.divbug.91.014** `tkt3992`
  - [X] **9.4.divbug.91.015** `trans2`
  - [X] **9.4.divbug.91.016** `types`
  - [X] **9.4.divbug.92.001** `filter1-3.3/3.5`
  - [X] **9.4.divbug.92.002** `json101-19.3`
  - [X] **9.4.divbug.92.003** `gencol1-23.5`
  - [X] **9.4.divbug.92.004** `gencol1-20.2`
  - [X] **9.4.divbug.92.005** `gencol1-8.20`
  - [X] **9.4.divbug.92.006** gencol1 virtual-gencol auto-index — gencol1 PASS
  - [X] **9.4.divbug.92.007** `vtab2-5.3`
  - [X] **9.4.divbug.92.008** `with1-22.1`
  - [X] **9.4.divbug.92.009** `with5.test` passes 15/15 on fcc4d3c, including the recursive CTE ordering check at 310. See **9.4.port.coroutine-from**.
- [X] **9.4.divbug.93** shell-family live FAILs (stale-cite re-triage: formerly cited closed **divbug.63**) — shell1 (194 subtests run before FAIL) / shell2 / shell3 / shell4 / shell5 / shellA / shellB all FAIL in the 2026-06-09 sweep.  Root-cause anew; do not reuse the closed bucket.  NOTE (2026-06-10, **divbug.98**): until now the shell family was spawning the *system* `/usr/bin/sqlite3` (TESTFIXTURE_HOME fallback bug); the CLI under test is now `bin/passqlite3` — re-triage against it (shell3 already flipped to PASS 16/16; shell2 still FAIL at 21 subtests).
  RESOLVED (2026-06-10, commits c891da0 / 1198aab / +2): the remaining failures were genuine Phase-10 CLI-port divergences vs shell.c.in, fixed line-by-line.  **shell1 (194), shell2 (21), shell4 (21), shell8 (19), shellA (26), shellB scripts 9/10 now PASS**; shell1/shell2/shell4/shellA promoted to pas-strict (shell8 already was).  Root causes (all ported faithfully): dot-arg tokenizer (parseDotCmdArgs quoting/backslash-octal, quoted azArg[0]), C-ordered prefix-match dispatcher with per-arm length guards, booleanValue (integers + stderr complaint), dotCmdMode port (options, dotCmdError caret messages, `.mode` display incl. modeTitleDsply), exact usage-error arg counts (.echo/.headers/.timer/.nullvalue/.separator/.changes), .import (rc for .bail, dotCmdError messages, popen pipes, -v formats, heredoc line offset), .indexes (pragma_table_list query in split mode), modeDefault (BATCH/TTY with modeFree zeroing), QRF renderer gaps (x'<lowerhex>' blobs, --textjsonb jsonb()/json display, qbox/psql/split modes incl. -screenwidth flow, .width wrap + multi-line rows + mid-row separators, --border off, --escape ascii/symbol/off + VT100 zero-width, %#Q unistr() literals, relaxed quoting, --titlelimit, --wrap, multiinsert packing, SQLITE_LIMIT_LENGTH 'string or blob too big'), .testcase/.check capture of stderr + --error-prefix, .fullschema stat dump via insert renderer, edit() UDF, CLI -version/-help/-interactive/--/--escape, sqlite_log() nArg=2 (was 0, codegen), SQLITE_SOURCE_ID mirrors the oracle.
  - [X] **9.4.divbug.93.a** shell5-5.1 (1 of 52) — ENGINE bug, not shell: a recursive CTE whose recursive-step WHERE is a *lone* EXISTS with deeply-nested correlated refs (zRenameRank's Lzn loop, shell.c.in:7218..7249) stops one step early (max(nlz)=0; oracle=1), so .import auto-rename emits `x_2` instead of `x_02`.  Repro: /tmp-style script in commit msg 1198aab; adding any direct `nlz` conjunct (`nlz<3 AND EXISTS(...)`) makes it agree.  Data/plan dependent (8-row ColNames + COLLATE NOCASE or printf-chain variants fail; smaller tables pass).  RECHECK after the WHERE/EXISTS planner work.
    RESOLVED (2026-06-10): not planner/EXISTS codegen — name RESOLUTION.  In `SELECT nlz+1 AS nlz FROM Lzn WHERE EXISTS(... printf(...,nlz+1,...) ...)` the bare `nlz` inside the EXISTS was swapped by the ResolveOuterAliasIDs pre-pass for a copy of the outer result alias `nlz+1`, double-incrementing (`(nlz+1)+1` — EXPLAIN showed two Adds per branch vs the oracle's one) so the dup-test ran at depth nlz+1 and the recursion stopped one step early.  C's lookupName scans the alias-owning NameContext's pSrcList (resolve.c:445..620) BEFORE that NC's NC_UEList alias arm (resolve.c:658..698), so `nlz` binds Lzn.nlz.  Fixed by threading the alias-owner's FROM (pAliasSrc) through ResolveOuterAliasIDsDepth/WalkAliasDeepFromSubqueries and gating the alias swap on `BareColMaybeInner(pAliasSrc,...)`.  The `nlz<3 AND ...` variant agreed only by accident (both sides off-by-one symmetrically).  **shell5 PASS 52/52, promoted to pas-strict**; with1/with2/with3/resolver01/subquery2/having/select7/aggnested PASS; TestExplainParity 1026/1026.
  - [X] **9.4.divbug.93.b** shellB fptest01.sql (9 of 13 checks) — ENGINE float parity, not shell: sqlite3AtoF/dtoa rounding differs from C (e.g. `'-.2e+127'+0.0` → ours dtostr -2.00000000000000000000000000e+126, oracle -1.99999999999999984973552324e+126; shell strtod() disagrees with the cast also).  Same family as TestFuzzDiff red.  RECHECK with the AtoF/dtoa parity work.
    RESOLVED (2026-06-10): misdiagnosed — the engine's AtoF/dtoa were fine; the divergence was the *harness* `dtostr()`/`strtod()` UDFs.  Those UDFs exist precisely to compare SQLite against the C library (shell.c.in:1285..1315, test1.c:1031..1061), but the Pas port implemented them with FPC `StrToFloat`/`Format()` (~16 significant digits, zero-padded).  Rebound them to libc `strtod()`/`snprintf("%#+.*e")` in both passqlite3shell.pas and TestModuleTest1.pas.  **shellB PASS (9/9 scripts), promoted to pas-strict.**  Fixing the test-module dtostr also unmasked the real fpconv1-2.0 blocker (sweep line `FAIL fpconv1.test 6`): the two single-source flatten call sites in codegen were missing C's MATERIALIZED-CTE optimisation fence (select.c:7782..7788, flattener restriction 28), so `fp(y) AS MATERIALIZED (...random()...)` was flattened and each reference to `y` re-evaluated random() (pas EQP lacked the oracle's `MATERIALIZE fp` node); the multi-source loop and restart scan already had the fence — added it to both single-source sites.  **fpconv1 PASS (6/6)** — the AtoF/FpDecode round-trip subtests fpconv1-1.x/3.0 were already byte-parity.  with1/with2/with3/aggnested/upfrom1/select4/crash2 PASS; TestExplainParity 1026/1026.
- [ ] **9.4.divbug.94** 240 s watchdog timeouts, 0 subtests, formerly cited to closed buckets — sort4 (ex-63), e_fkey (ex-38), e_walauto (ex-87), fuzz (ex-89).  Timeout class: root-cause per-test slowness or raise the per-test budget knob before re-tagging.
  - [X] **9.4.divbug.94.e_walauto** CLOSED 2026-06-10: PASS 42/42 (~0.5 s warm).  Three stacked causes.  (1) Missing testfixture command: `sqlite3_wal_autocheckpoint` (test1.c:7745..7776, registered at test1.c:9289) was never ported — added to TestModuleTest1.pas (all 1.2.x "invalid command name" errors).  (2) ENGINE: the PragTyp_WAL_AUTOCHECKPOINT arm in codegen re-derived zRight from the raw pValue token, dropping the minusFlag sign restored at the top of sqlite3Pragma (pragma.c:463..467), so `PRAGMA wal_autocheckpoint = -4` parsed as +4 and installed a 4-frame default hook instead of disabling autocheckpoint (e_walauto-1.1.9, R-26993-43540) — now uses the function-level zRight, matching pragma.c:2421..2429.  (3) HARNESS/BUILD: the upstream testfixture links with `-DSQLITE_NO_SYNC=1` (main.mk:1797) so full_fsync is an fstat-only no-op (os_unix.c:3810..3814), but our Tcl test .so did real fsync()s (~19 ms each on this ext4 /tmp) — the test's 4×10000-insert WAL loops then blew the 240 s watchdog (timed: 355 s; oracle testfixture does the same loops in ~2 s).  Added pas_full_fsync to passqlite3os.pas ({$ifdef SQLITE_NO_SYNC} → FpFStat validate, else real fsync; SQLITE_TEST sync counters still bump at the call sites as in C) and -dSQLITE_NO_SYNC to build_tcl_lib.sh only — build.sh/production unaffected.  Collateral: e_fkey PASS 940/19 s (same fsync slowness — promoted to pas-strict); e_wal/e_walhook/io/sync/sync2/wal64k/wal7/8/9/walbig/walhook/walnoshm/waloverwrite/walshared/backup/crash8/ioerr/journal1/jrnlmode/select1/insert/update/tempdb all PASS on the NO_SYNC build.
  - [X] **9.4.divbug.94.e_fkey** CLOSED 2026-06-10 with the NO_SYNC fix above: PASS 940 subtests / ~19 s; promoted to pas-strict.
  - [X] **9.4.divbug.94.sort4** CLOSED 2026-06-10: PASS 10 subtests / ~204 s.  NOT a slowness bug — sort4 died at `SOURCE-ERROR: missing operand at _@_` in `expr 0-_@_`: its `clock_seconds` proc is `db one {SELECT strftime('%s')}` (single-arg), and the Pas datetime family diverged from date.c isDate: (a) strftimeFunc returned NULL for `argc < 2`, but C (date.c:1422..1424) calls `isDate(context, argc-1, argv+1)` so argc==1 hits isDate's argc==0 current-time path (date.c:1117..1119) — clock_seconds returned empty and Tcl `expr` blew up; (b) date/time/datetime/julianday/unixepoch treated a NULL first arg as "read current time", but C only reads current time for argc==0 — a NULL arg flows to `z = sqlite3_value_text(argv[0]) == 0 → return 1 →` NULL result (date.c:1121..1128).  Fixed all six funcs to mirror isDate, reducing date.test from 66 to 53 errors. See 9.4.divbug.94.date for the remaining cases. sort4 legitimately needs ~204 s → added to PER_TEST_TIMEOUT_OVERRIDES (300 s).  date2/date3/date4 PASS.
  - [X] **9.4.divbug.94.date** Closed all 53 remaining failures in `date.test`. Ported the localtime fault callback and UTC/local flags (date-6, `main.c`, `date.c`, `test1.c`), shared the time parser for standalone and compound offsets (date-11), and applied `computeFloor` to input dates and calendar shifts (date-19). Numeric modifiers now round each adjustment to milliseconds, and localtime uses the same fallback date as C for missing or invalid fields. Promoted to tcl-feature and pas-strict. Fresh TclTestDriver passes all 1,683 checks in the host timezone, UTC and Asia/Kathmandu. date2–5 and 20 related suites including timediff1 pass. TestExplainParity passes 1,026/1,026.
- [X] **9.4.divbug.95** windowE regression (stale cite: closed **divbug.79** claims "windowE PASS") — sweep line read "9 errors" but that column is the subtest COUNT: only windowE-2.1 failed (1 of 9).  Root cause: `reportWindowMisuse` (codegen.pas:9037, the NC_AllowWin-cleared shim reached via the lean resolver when resolving a named WINDOW's PARTITION BY list) emitted "misuse of window function NAME()" unconditionally, but C's resolveExprStep checks the `pDef->xValue==0 && pWin` arm FIRST (resolve.c:1240..1244, before the misuse arm and regardless of NC_AllowWin): a step+finalize-only aggregate (x_count via sqlite3_create_aggregate) or scalar used with OVER must say "NAME() may not be used as a window function".  Fixed by adding the FuncDef lookup (exact-nArg then -2 fallback, mirroring resolve.c) inside reportWindowMisuse and selecting the arm-1 wording when xValue is nil.  windowE PASS (9/9); windowA/windowB/windowerr/window5/filter1 PASS; TestExplainParity 1026/1026.
- [X] **9.4.divbug.96** ioerr.test live FAIL (stale cite: closed **divbug.90** claims "io PASS; no live FAILs") — FAILs after 3041 subtests in the 2026-06-09 sweep.  I/O-error-injection family; re-triage independently of the closed bucket.
  - [X] **9.4.divbug.96.001** ioerr-2.172.3 (single live FAIL, expected 1 got 0): VACUUM with persist=1 hit the injected fault on its final I/O op (the `pager_end_transaction` db-shrink truncate, pager.c:2152) yet returned SQLITE_OK.  Root cause: `sqlite3_backup_step` (passqlite3backup.pas:495..497) compared the `sqlite3BtreeCommitPhaseTwo(p^.pDest, 0)` result against SQLITE_OK without assigning it into `rc` — C backup.c:535..538 does `SQLITE_OK==(rc = sqlite3BtreeCommitPhaseTwo(...))` — so commit-phase-two I/O errors on the VACUUM (BtreeCopyFile) path were swallowed and the step reported success.  Fixed to capture rc; ioerr.test now PASS 3041/3041 (~87 s).
- [X] **9.4.divbug.97** window1-61.1 prepare-time runaway — `sqlite3ResolveSelectNames` now enables `NC_UEList` after resolving each arm's result list (resolve.c:1948–1979), preventing recursive substitution of `x` inside its own definition. Three NULL rows match C. All eight 61.x cases pass, DiagWindow 43/43 and TestExplainParity 1026/1026.
  - [X] **9.4.divbug.97.a** `window1.test` passes 347/347 and joins tcl-feature and pas-strict. Resolving window expressions in their SELECT scope fixed 73.1–4. Recomputing `iOrderByCol` against the window subquery's result list (resolve.c:1818) fixed 64.3–4 and silent grouping by the wrong column. Cases 71.0 and 75.1 already pass at 006aec3.
    - [X] **9.4.divbug.97.a.1** Case 68.0 now rejects an ordinary aggregate in the final ORDER BY of a non-aggregate window query. Only GROUP BY or an ordinary aggregate in the result list establishes aggregate scope (resolve.c:1314–1353, 1956–1985, window.c:942–949, 988–992). Both invalid INSERT probes leave the destination empty. The result-list walk skips scalar subqueries and continues to later columns. TestGroupOrder passes 38/38, DiagWindow 52/52, TestExplainParity 1026/1026 and all 81 focused strict Tcl files pass.
    - [X] **9.4.divbug.97.a.2** Case 63.3 returns one NULL row. Aggregate scope now includes references from every arm of a compound argument without FROM (expr.c:7106–7185, resolve.c:1337–1352). A reference to a nearer source in any arm keeps the aggregate at that level. TestGroupOrder passes 42/42, including populated tables and mixed scopes.
    - [X] **9.4.divbug.97.a.3** Cases 67.1–2 report missing tables in named windows before matching compound ORDER BY terms. The source check walks subqueries and window definitions with their WITH scope (select.c:5996–6040, 6369–6382, walker.c:133–151). All 17 window suites pass 2,953 checks. C testfixture also passes every named case in window1.
  - [ ] **9.4.divbug.97.b** After **9.4.8.f.3.x**, window1-61.1 EXPLAIN starts the coroutine at opcode 8 in both engines. Pascal emits 2962 opcodes vs 2957 in C. Differences include extra Copy and ClrSubtype instructions and missing Explain and Noop instructions.
    - [ ] **9.4.divbug.97.b.1** On `g(grp TEXT,val INTEGER)`, EXPLAIN for `SELECT sum(sum(val)) OVER () FROM g` and `SELECT sum(val) FILTER(WHERE max(val)>0) OVER () FROM g` now uses InitCoroutine at opcode 2. Pascal omits the CO-ROUTINE Explain and inner-loop Noop (vdbeaux.c:517–543, select.c:8054,8324).
    - [ ] **9.4.divbug.97.b.2** EXPLAIN for the INSERT in **97.f** now uses InitCoroutine at opcode 3 vs 5 in C. Pascal emits 72 vs 77 opcodes, omitting the same two as **97.b.1** plus the COMPOUND QUERY, LEFT-MOST SUBQUERY and UNION ALL Explain instructions.
  - [X] **9.4.divbug.97.c** Nested SELECTs check local columns and visible result aliases before outer names (resolve.c:619–700, 1948–1979). `SELECT 2 AS z WHERE (SELECT 1 AS z WHERE z=1)` returns 2 and `z=2` returns no rows. FROM subqueries and CTEs inherit the enclosing name context and resolve outer aliases and rowids after their own sources expand. TestCteOuterID passes 30/30, DiagWindow 48/48 and TestExplainParity 1026/1026. At 90d6d1b, 59 of 65 focused Tcl files passed, with unchanged failures in altercol, altertab, selectB, selectD, subquery and window1. The first two now pass under **9.4.8.f.1.c**. All eight window1-61 cases pass.
  - [X] **9.4.divbug.97.d** Aggregates without FROM use the general no-GROUP-BY path (where.c:6941–6955, select.c:8420–8430, 8893–8901). WHERE filters the implicit input row. HAVING tests the finalized result before OFFSET and output. `INSERT INTO dst SELECT count(*)` inserts one row containing 1 with or without `HAVING count(*)=1`. The INSERT shortcuts preserve SELECT processing for aggregates and filtered UNION ALL arms (insert.c:953, 1139–1156). TestGroupOrder passes 24/24, the alias comparison matches C on 1,080/1,080 queries and TestExplainParity passes 1,026/1,026.
  - [X] **9.4.divbug.97.e** The window subquery checks HAVING before it inherits SF_Aggregate. Only newly resolved aggregates and GROUP BY qualify it. Already resolved window arguments, FILTER expressions, specifications and scalar subqueries no longer qualify invalid INSERTs (resolve.c:1292–1352, 1854–1856, 1953–1985, window.c:797–805, 1085–1086). TestGroupOrder passes 82/82, the 17 window suites pass 2,953 checks and TestExplainParity passes 1,026/1,026.
  - [X] **9.4.divbug.97.f** `INSERT INTO dst SELECT max(1) OVER () UNION ALL SELECT 2` inserts 1 and 2. Both no-FROM INSERT shortcuts inspect the result expressions for OVER before name resolution links the windows to their SELECT (insert.c:953–958, 1139–1156). TestGroupOrder 133–141 cover inline and named windows, mixed arms, VALUES, rejected writes and trigger order. TestExplainParity passes 1,026/1,026.
- [X] **9.4.divbug.98** recover.test FAIL (2026-06-09 sweep, 1 subtest) — NOT an engine bug: harness measured the wrong CLI.  `test_find_cli` resolves `[file join $cmdlinearg(TESTFIXTURE_HOME) sqlite3]`; the driver never exported TESTFIXTURE_HOME, so tester_min.tcl's fallback `[file dirname [info nameofexec]]` = `/usr/bin` (plain tclsh) and recover.test spawned the *system* `/usr/bin/sqlite3` (3.45.1 — rejects `-noinit`), dying with `SOURCE-ERROR: unknown option: -noinit` after recover-1.1.1.  Fix (harness, 2 parts): (1) TclTestDriver.pas SetupChildEnvironment now exports `TESTFIXTURE_HOME=<binDir>` to the child tclsh (parent env wins if set), matching upstream tester.tcl:497 where TESTFIXTURE_HOME is the build-output dir; (2) tester_min.tcl test_binary_name maps the upstream binary name `sqlite3` → `passqlite3` (in an upstream checkout the CLI is built next to testfixture under the same name; ours is bin/passqlite3, whose `.recover` is the ported ext/recover).  recover.test PASS 20/20.  Collateral: shell3.test now PASS 16/16 and promoted to pas-strict (was FAIL in divbug.93 — it was measuring /usr/bin/sqlite3); shell2.test unchanged (still FAIL at 21 subtests, stays in divbug.93); sqldiff1.test unchanged (vacuous skip, no sqldiff binary); shell6/7/8/9 + analyzer1 stay PASS against the real CLI.  Flipping the CLI exposed two genuine Phase-10 shell gaps via avfs.test (was a false pas-strict PASS against the system shell): (a) shell.c.in:13289 `sqlite3_appendvfs_init(0,0,0)` runs in main BEFORE the db open, so `-append` can hand 'apndvfs' to sqlite3_open_v2 — the Pascal shell only registered it per-connection after a successful open ("no such vfs: apndvfs"); ported the main-startup call before the openDb arm in shellMain; (b) `.q` — shell.c.in:10448 dispatches quit via `cli_strncmp(azArg[0],"quit",n)`, any non-empty prefix matches; doMetaCommand only accepted the exact spellings — ported quit-prefix (and exit-prefix at length>=2, since C's exit arm at shell.c.in:9507 sits after echo/eqp).  avfs.test PASS 16/16; TestShellMeta 60/60, TestShellMisc 30/30, TestShellEcho 5/5, TestShellRepl 8/8; TestExplainParity 1026/1026.
- [X] **9.4.divbug.99** soak.test deferral — CLOSED 2026-06-10: PASS 175 subtests / 34.8 s, promoted to pas-strict.  Harness gap, not an engine divergence.  Fixes: (a) ported the test_thread.c clock commands — `clock_seconds` (thread-interp spelling, test_thread.c:119) plus `clock_second`/`clock_milliseconds` (main-interp spellings, test_thread.c:643..644) — into Sqlite3_Init (PasTclSqlite.pas, Tcl_GetTime-backed like clock_seconds_proc at test_thread.c:368..395; sqlthread itself stays unported); (b) driver grew PER_TEST_ARGV_OVERRIDES — soak.test gets `::argv {-timeout 1}`, mirroring `testfixture test/soak.test -timeout N` (soak.test:27..38), so the run loop (soak.test:75) executes exactly one iteration: fuzz.test in quick mode (`G(isquick)=1` → REPEATS 20, fuzz.test:30..32), which sidesteps (c) fuzz.test's full-REPEATS slowness (divbug.94 still open for standalone fuzz.test).  Per-test watchdog override 300 s (measured 35 s > 30 s default).
- [X] **9.4.divbug.100** walcrash / walcrash3 stale pas-strict — CLOSED 2026-06-10: walcrash PASS 2970 subtests / 517 s (/tmp/run_walcrash.log); walcrash3 PASS 20996 subtests / 1278 s (/tmp/run_walcrash3.log), oracle parity (C testfixture baseline /tmp/owc3/out.log: "0 errors out of 20997 tests", 20996 Ok lines).  Three stacked causes.  (1) HARNESS root cause — the crash VFS (TestModuleCrash.pas) left xShmMap/xShmLock/xShmBarrier/xShmUnmap nil, so in the child `sqlite3PagerWalSupported()` silently refused `PRAGMA journal_mode=WAL`: the crash-armed test.db-wal was never created, cfSync never fired, and the child exited NORMALLY (`expected [1 {child process exited abnormally}] got [0 {}]` + follow-on `expected wal got delete`).  Ported the test6.c:548..592 pass-throughs (dispatch on pReal->pMethods->xShm*, as in C); also env-gated CRASHTRACE debug prints mirroring TRACE_CRASHTEST.  (2) HARNESS — tester_min.tcl `crashsql` wrote `catch { sqlite3_test_control_pending_byte \$::sqlite_pending_byte }` into the child script: deferred `\$` + catch made the child silently keep the default PENDING_BYTE 0x40000000 while the parent uses 0x10000, so child-written pages at the parent's locking page read back as corruption (walcrash-5/6).  Upstream tester.tcl:1794 interpolates the value with no catch — now we do too.  (3) ENGINE — unixLockSharedMemory carried a local "only truncate when -shm <= 3 bytes" guard; os_unix.c:4906 truncates UNCONDITIONALLY, because a leftover -shm from a crashed process holds an internally-valid wal-index header — skipping the truncate skips WAL recovery and trusts stale frame counts.  The guard existed to protect same-process second connections, but those never reach this path in C or Pas: unixOpenSharedMemory reuses pInode^.pShmNode.  Removed the guard.  Per-test watchdog overrides added (walcrash 1200 s, walcrash3 7200 s); both tests promoted back to pas-strict. (discovered 2026-06-10 during divbug.94 e_walauto triage; pre-existing at HEAD f4c05d1, verified with BOTH the old real-fsync build and the new NO_SYNC build — identical failures, so NOT caused by the NO_SYNC change).  Two layers: (a) at HEAD both tests blow the 240 s watchdog (real fsyncs); (b) with NO_SYNC walcrash completes (230 s) but 1683 of 2970 subtests fail — the `crashsql` child process exits NORMALLY instead of crashing (`expected [1 {child process exited abnormally}] got [0 {}]`, e.g. walcrash-1.1.1/1.1.4, and follow-on `expected wal got delete` journal-mode checks).  The crash-VFS cfSync trigger (TestModuleCrash.pas, port of test6.c:469..496) is apparently never reached for the WAL-file sync the test arms (`-file test.db-wal -delay N`) — suspect the Pas WAL/pager sync-path gating or the crash-VFS wiring in the child; root-cause against test6.c + wal.c sync arms.  walcrash/walcrash3 STATUS flipped pas-strict → pas-soft citing this bucket.

---

## Phase 10 — CLI tool (`shell.c`, ~12k lines → `passqlite3shell.pas`)

Each chunk lands with a scripted parity gate that diffs `bin/passqlite3`
against the upstream `sqlite3` binary.  Unported dot-commands must return
the upstream `Error: unknown command or invalid arguments: ".foo"` so
partial landings cannot silently no-op.

### 10.1a Skeleton + arg parsing + REPL loop

- [X] **10.1a** Skeleton landed
- [X] **10.1.1** ShellState record + global state
- [X] **10.1.2** processInput / oneInputLine REPL core
- [X] **10.1.3** main + process_command_line two-pass arg parser
- [X] **10.1.4** Line reader
- [X] **10.1.5** Exit-code mapping + interrupt_handler + SIGINT wiring
- [X] **10.1.6** do_meta_command dispatcher skeleton
- [X] **10.1a.G** Gate `src/tests/TestShellRepl.pas` 8/8 PASS

### 10.1b Output modes + formatting controls

- [X] **10.1b** Output modes + formatting controls
- [X] **10.1.7..10.1.14** `.mode` dispatcher, shell_callback row dispatcher

### 10.1c Schema introspection dot-commands

- [~] **10.1c** Gate: `bin/TestShellSchema`. Multi-result `.tables` / `.indexes`-no-arg / temp-schema side-effects on `.databases` after `.indexes` are pre-existing port divergences and stay out of the gate.
  - [X] **10.1c.1** `.schema`
  - [X] **10.1c.2** `.tables`
  - [X] **10.1c.3** `.indexes`
  - [X] **10.1c.4** `.databases`
  - [X] **10.1c.5** `.fullschema`
  - [X] **10.1c.6** `.lint fkey-indexes`
  - [X] **10.1c.7** `.expert`
- [X] **10.1.15..10.1.21** `.schema --indent`, `.tables`, `.indexes`

### 10.1d Data I/O dot-commands

- [X] **10.1d** Subcommands 10.1.22..10.1.27 landed
  - [X] **10.1d.1** `.read`
  - [X] **10.1d.2** `.dump`
  - [X] **10.1d.3** `.import`
  - [X] **10.1d.4** `.output` / `.once`
  - [X] **10.1d.5** `.save`
  - [X] **10.1d.6** `.open`
- [X] **10.1.22..10.1.27** `.read`, `.dump`, `.import`, `.output`/`.once`

### 10.1e Meta / diagnostic dot-commands

- [X] **10.1e** Gate: src/tests/TestShellMeta.pas
- [X] **10.1.28..10.1.35, 10.1.37** `.stats`, `.timer`, `.eqp`, `.explain`
- [X] **10.1.36** `.log`
- [X] **10.1.38** `.iotrace`
- [~] **10.1.39** `.scanstats` — basic per-loop dump landed via 8.2.1 (NAME/EXPLAIN/EST/SELECTID/PARENTID emitted). Sub-arms a..e all closed:
  - [X] **10.1.39.a** TWhereLevel.addrVisit field added
  - [X] **10.1.39.b** NLOOP/nExec confirmed
  - [X] **10.1.39.c** qrfEqpStats EQP-tree formatter ported
  - [X] **10.1.39.d** NCYCLE / hwtime sampling
  - [X] **10.1.39.e** EXPLAIN text re-enabled: SCANSTAT_EXPLAIN gates on
- [X] **10.1.40** `.testcase NAME` / `.check ANSWER`
- [X] **10.1.41** `.testctrl`
- [~] **10.1.42** `.selecttrace`/`.wheretrace`/`.treetrace` — TRACEFLAGS toggle landed (via sqlite3_test_control). Mask-hint convention: subtask hints are bundle IDs, **always verify against** `sqliteInt.h:TREETRACE_*` / `whereInt.h:WHERETRACE_*`. Subtasks:
  - [X] **10.1.42.a** TREETRACE batch 1: begin/end
    - [X] **10.1.42.a.1** UNION ALL left/right
    - [X] **10.1.42.a.2** Post-flatten
    - [~] **10.1.42.a.3** EXISTS-to-JOIN (7368, 0x100000) + aggregate analysis (8442, 0x20). havingToWhere/countOfView/AggInfo-adjusted prints closed under a.6. Archive.
    - [X] **10.1.42.a.4** "after window rewrite"
    - [~] **10.1.42.a.5** Outer-join + FROM-subquery (verified masks 0x1000/0x800/0x4000/0x8000/0x20); landed via a.7/a.8/a.9/a.10/a.6.5. Remaining: flattenSubquery + IgnorableOrderby drop. Archive.
    - [X] **10.1.42.a.6** All 5 sub-arms
  - [~] **10.1.42.b** WHERETRACE batch 1: addBtreeIdx (0x800), addVirtual (0x800), OR-clause Begin/End (0x400). Subtasks:
    - [~] **10.1.42.b.1** Range-scan cost estimate — landed `Range scan lowers nOut` (where.c:2247, 0x20) in `whereRangeScanEst`. Other 4 arms STAT4-only, gated on b.7. Archive.
    - [X] **10.1.42.b.2** Subset-cost in `whereLoopAdjustCost`
    - [X] **10.1.42.b.3** Vtab constraint enumeration
    - [X] **10.1.42.b.4** Solver progress in `wherePathSolver`
    - [X] **10.1.42.b.5** OR-vs-AND per-subterm in `whereLoopAddOr`
    - [X] **10.1.42.b.6** DISTINCT reduction
    - [X] **10.1.42.b.7** Port the STAT4 cost-estimator helpers gating the 4
    - [X] **10.1.42.b.7.prereq** Port sqlite3Stat4ProbeSetValue +
    - [X] **10.1.42.b.7.prereq.a** Record-shape + scaffolding
    - [X] **10.1.42.b.7.prereq.b** analyze.c STAT4 collection
    - [X] **10.1.42.b.7.prereq.c** Consumers
    - [X] **10.1.42.b.7.prereq.c.1** Port `ValueNewStat4Ctx` struct
    - [X] **10.1.42.b.7.prereq.c.2** Port `valueFromFunction` STAT4 arm
    - [X] **10.1.42.b.7.prereq.c.3** Port `valueFromExpr` STAT4 branches +
    - [X] **10.1.42.b.7.prereq.c.4** Port public entries
    - [X] **10.1.42.b.7.prereq.c.5** Replace `sqlite3Stat4Column`
    - [X] **10.1.42.b.7.prereq.c.6** Port `loadStat4` / `loadStatTbl`
    - [X] **10.1.42.b.7.prereq.c.7** Port `whereKeyStats`
    - [X] **10.1.42.b.7.prereq.c.8** Port `whereRangeSkipScanEst`
    - [X] **10.1.42.b.7.prereq.c.9** Port `whereEqualScanEst`
    - [X] **10.1.42.b.8** Port `wherePathName` +
    - [X] **10.1.42.a.6.1** `havingToWhere` + `havingToWhereExprCb`
    - [X] **10.1.42.a.6.2** `countOfViewOptimization`
    - [X] **10.1.42.a.6.3** `optimizeAggregateUseOfIndexedExpr`
    - [X] **10.1.42.a.6.4** `aggregateConvertIndexedExprRefToColumn` + walker
    - [X] **10.1.42.a.6.5** "Finished with AggInfo" at sqlite3Select tail
    - [X] **10.1.42.a.7** Outer-join strength-reduction loop
    - [X] **10.1.42.a.8** FROM-subquery superfluous-ORDER-BY drop
    - [X] **10.1.42.a.9** `pushDownWhereTerms`
    - [X] **10.1.42.a.10** all-FROM snapshot
    - [X] **10.1.42.a.11** top-level ORDER-BY drop
    - [X] **10.1.42.a.12** DISTINCT→GROUP BY
  - [X] **10.1.42.c** `sqlite3DebugPrintf`
  - [X] **10.1.42.d** Build-flag gating: `build.sh` honours `SQLITE_DEBUG=1` →

### 10.1f Long-tail / specialised dot-commands

- [X] **10.1f** Closed 2026-05-13
  - [X] **10.1f.0..10.1f.2** `.backup` / `.restore` / `.clone`
  - [X] **10.1f.3** `.archive`/`.ar`
  - [X] **10.1f.4** `.session`
  - [X] **10.1f.5** `.recover`
  - [X] **10.1f.6** `.dbinfo`
  - [X] **10.1f.7** `.dbconfig`
  - [X] **10.1f.8** `.filectrl`
  - [X] **10.1f.9** `.sha3sum`
  - [X] **10.1f.10..10.1f.13** `.crnl`/`.binary`/`.connection`/`.unmodule`
  - [X] **10.1f.14..10.1f.16** `.vfsinfo`/`.vfslist`/`.vfsname`

- [X] **10.1.43..10.1.45** `.backup`, `.restore`, `.clone` all landed
- [X] **10.1.46** `.archive`/`.ar`
- [X] **10.1.47** `.session`
- [X] **10.1.48** `.recover`
- [X] **10.1.49** `.dbinfo`
- [X] **10.1.50** `.dbconfig`
- [X] **10.1.51..10.1.59** `.filectrl`, `.sha3sum`, `.crnl`, `.binary`

### 10.1.60..10.1.100 — ext/misc and ext/* extension ports (all landed)

All ported as new units under `src/`. Wired via per-unit `sqlite3<Name>Init`
in shell `openDb` unless noted. Common caveat across many eponymous-vtab
ports: bare table-valued or MATCH-style invocations are blocked by bug 6.13
(now closed via 6.13.B); the modules themselves are faithful end-to-end.

- [X] **10.1.60** sha1.c → passqlite3sha1.pas
- [X] **10.1.61** uuid.c → passqlite3uuid.pas
- [X] **10.1.62** ieee754.c → passqlite3ieee754.pas
- [X] **10.1.63** percentile.c → passqlite3percentile.pas
- [X] **10.1.64** rot13.c + uint.c + base64.c
- [X] **10.1.65** totype.c → passqlite3totype.pas
- [X] **10.1.66** base85.c + eval.c + urifuncs.c
- [X] **10.1.67** anycollseq.c + blobio.c + nextchar.c + remember.c +
- [X] **10.1.68** noop.c + zorder.c + randomjson.c
- [X] **10.1.69** wholenumber.c + templatevtab.c + showauth.c + mmapwarm.c
- [X] **10.1.70** prefixes.c + memstat.c
- [X] **10.1.71** series.c → passqlite3series.pas
- [X] **10.1.72** completion.c → passqlite3completion.pas
- [X] **10.1.73** decimal.c → passqlite3decimal.pas
- [X] **10.1.74** normalize.c → passqlite3normalize.pas
- [X] **10.1.75** regexp.c → passqlite3regexp.pas
- [X] **10.1.76** stmt.c + explain.c
- [X] **10.1.77** qpvtab.c + memtrace.c + pcachetrace.c
- [X] **10.1.78** btreeinfo.c + vtablog.c
- [X] **10.1.79** scrub.c → passqlite3scrub.pas
- [X] **10.1.80** fossildelta.c → passqlite3fossildelta.pas
- [X] **10.1.81** dbdump.c → passqlite3dbdump.pas
- [X] **10.1.82** csv.c → passqlite3csv.pas
- [X] **10.1.83** closure.c → passqlite3closure.pas
- [X] **10.1.84** appendvfs.c → passqlite3appendvfs.pas
- [X] **10.1.85** vfslog.c → passqlite3vfslog.pas
- [X] **10.1.86** fileio.c → passqlite3fileio.pas
- [X] **10.1.87** vfsstat.c → passqlite3vfsstat.pas
- [X] **10.1.88** vfstrace.c → passqlite3vfstrace.pas
- [X] **10.1.89** vtshim.c → passqlite3vtshim.pas
- [X] **10.1.90** cksumvfs.c → passqlite3cksumvfs.pas
- [X] **10.1.91** unionvtab.c → passqlite3unionvtab.pas
- [X] **10.1.92** fuzzer.c → passqlite3fuzzer.pas
- [X] **10.1.93** tmstmpvfs.c → passqlite3tmstmpvfs.pas
- [X] **10.1.94** amatch.c → passqlite3amatch.pas
- [X] **10.1.95** compress.c + sqlar.c
- [X] **10.1.96** ext/intck/sqlite3intck.c → passqlite3intck.pas
- [X] **10.1.97** ext/recover/dbdata.c → passqlite3dbdata.pas
- [X] **10.1.98** zipfile.c → passqlite3zipfile.pas
- [X] **10.1.99** spellfix.c → passqlite3spellfix.pas
- [X] **10.1.100** Built-in shell SQL UDFs: strtod, dtostr, shell_add_schema
- [X] **10.1.101** `ext/expert/sqlite3expert.c` → `passqlite3expert.pas`
- [X] **10.1.102** `.open --zip` / `--deserialize` / `--hexdb` shell glue +

- [~] **10.1a.1** Residual dot-command coverage gap surfaced by 2026-05-16 audit (Outcome B).  C `shell.c.in` help table (lines 3711..3962) lists 67 dot-commands; `doMetaCommand` in `src/passqlite3shell.pas:10342` routed 56 of them.  The 11 missing handlers all have working backing APIs in the engine and live entries in the Pas `azHelp[]` table (3704..3958).  Decomposed into bite-sized sub-arms 10.1a.1.1..10.1a.1.11; the 5 trivially-small ones (≤25 LOC each) landed inline 2026-05-16; the 6 medium ones are queued.  Gates: `bin/TestShellRepl` 8/8, `bin/TestShellModes` 2/2, `bin/TestShellSchema` 10/10, `bin/TestShellIO` 11/11, `bin/TestShellMeta` 60/60, `bin/TestCliParity` 20/1S/0 (== baseline).
  - [X] **10.1a.1.1** `.bail on|off`
  - [X] **10.1a.1.2** `.timeout MS`
  - [X] **10.1a.1.3** `.version`
  - [X] **10.1a.1.4** `.prompt MAIN ?CONTINUE?`
  - [X] **10.1a.1.5** `.nonce STRING`
  - [X] **10.1a.1.6** `.limit ?NAME? ?VAL?`
  - [X] **10.1a.1.7** `.imposter INDEX IMPOSTER` / `.imposter off`
  - [X] **10.1a.1.8** `.progress N`

  - [X] **10.1a.1.9** `.load FILE ?ENTRY?`
  - [X] **10.1a.1.10** `.auth ON|OFF`
  - [X] **10.1a.1.11** `.intck ?STEPS_PER_UNLOCK?`

### 10.1.bug.* — fixed bug ledger (kept as ticked stubs only)

> Closed bugs: history is in git. Each line below records the slot for
> regression-tracking purposes — re-open the slot if the symptom returns.

- [X] **10.1.bug.1** Header row leak in `.mode list`
- [X] **10.1.bug.103** strftime('%u') ISO weekday off-by-one
- [X] **10.1.bug.105** ISO 8601 `[+-]HH:MM` timezone suffix dropped
- [X] **10.1.bug.106** `'localtime'` / `'utc'` date modifiers were no-ops
- [X] **10.1.bug.107** CREATE UNIQUE INDEX on pre-populated dups silently
- [X] **10.1.bug.108** UNIQUE INDEX with COLLATE NOCASE ignored collation
- [X] **10.1.bug.109** `SELECT * FROM v ORDER BY a,b` with covering UNIQUE
- [X] **10.1.bug.110** current_date / current_time / current_timestamp not
- [X] **10.1.bug.111** AUTOINCREMENT counter not consulted
- [X] **10.1.bug.112** Star expansion skipped in prior arms of compound
- [X] **10.1.bug.113** FROM-subquery coroutine in compound MERGE arms
- [X] **10.1.bug.114** Numeric-prefix coercion lost decimal/exponent
- [X] **10.1.bug.115** WITH RECURSIVE … LIMIT inside body: ran forever / no
- [X] **10.1.bug.116** Correlated subqueries with qualified outer refs failed
- [X] **10.1.bug.117** min(x)/max(x) over all-NULL returned blob "0.0"
- [X] **10.1.bug.118** shellEPutZ stderr/stdout interleave order
- [X] **10.1.bug.119** replace(s,p,r) with NULL p or r returned s instead of
- [X] **10.1.bug.120** Result-set column aliases not visible in WHERE
- [X] **10.1.bug.121** LIMIT/OFFSET ignored on eponymous-vtab fast-arm
- [X] **10.1.bug.122** Aggregates over eponymous-vtab returned empty
- [X] **10.1.bug.123** WITH RECURSIVE … ORDER BY dropped
- [X] **10.1.bug.124** CLI `near line N` off-by-one with comment-interleaved
- [X] **10.1.bug.125** Step-error rc was extended code, missing "
- [X] **10.1.bug.126** JSON-function malformed-input errors silently swallowed
- [X] **10.1.bug.127** ORDER BY+LIMIT silently dropped sort on coroutine FROM
- [X] **10.1.bug.128** CLI step-error prefix should be `Error near line N:`
- [X] **10.1.bug.129** CLI openDb missed
- [X] **10.1.bug.130** `UPDATE T AS t SET col=(SELECT … WHERE inner.col=t.col)`
- [X] **10.1.bug.131** Bare-TK_ID outer ref from inside a correlated subquery
- [X] **10.1.bug.132** CLI `processInput` cut-gate required `zSql[end]=';'`
- [X] **10.1.bug.133** CLI `.echo on` was a silent no-op
- [X] **10.1.bug.134** CLI `.parameter set` populated temp.sqlite_parameters
- [X] **10.1.bug.135** `.changes` / `.show` defects: per-SQL emission
- [X] **10.1.bug.136** Meta dot-command dispatcher sweep

---

## Known regression-test failures (auto-discovered by `run_regression.sh`)

> Ledger entries: when a binary returns to all-green, mark `[X]` and leave
> in place as a fixed-bug record (matching the convention used by 10.1.bug.*).
> Numbering is scoped to the phase that owns the root cause.

- [X] **3.B.regbug.1** TestPagerReadOnly
- [X] **6.regbug.1** TestWhereExpr
- [X] **trigger1.regbug.1** trigger1 same-name trigger 13→1 fail
- [X] **trigger1.regbug.2** trigger1-22.10 + trigger2 1.x.x cleared

---

## Phase 10.2 — CLI integration parity

- [X] **10.2** Integration parity: `bin/passqlite3 foo.db` ↔ `sqlite3 foo.db`

### Phase 10.3 — Interactive line-editor follow-ups

Baseline raw-mode editor with arrow-key history landed in
`src/passqlite3lineedit.pas` (Left/Right/Home/End/Up/Down,
Backspace/Delete, Ctrl-A/E/B/F/N/P/U/K/W/L/C/D, in-memory history
capped at 1000).  Optional enhancements on top of that baseline:

- [X] **10.3.a** On-disk history persistence at `~/.passqlite3_history`
- [ ] **10.3.b** Tab completion for `.dot` commands and for table /
  column names visible in the currently-open database (query
  `sqlite_schema` + `PRAGMA table_info`).
- [ ] **10.3.c** Multi-line wrap-aware rendering — current refresh
  assumes the line fits on one terminal row; long lines smear.  Needs
  column-count probe (`TIOCGWINSZ`) and a multi-row redraw that
  positions the cursor with `ESC[<n>A` / `ESC[<n>B`.
- [ ] **10.3.d** Reverse-incremental search (Ctrl-R) over the in-memory
  history, matching readline's `(reverse-i-search)`'pat': hit` UX.

---

## Phase 11 — Benchmarks (Pascal-on-Pascal speedtest1 port)

Output format must be byte-identical to upstream `speedtest1` so the
existing `speedtest.tcl` diff workflow keeps working.  Lives in
`src/bench/passpeedtest1.pas`; the same binary swaps backends
(passqlite3 vs system libsqlite3) by `--backend`.

- [X] **11.1** Harness port

- [X] **11.2** `testset_main` port

- [X] **11.3** Small / focused testsets

- [X] **11.4** Schema-heavy testsets: `testset_star`

- [X] **11.5** Optional/extension-gated testsets: testset_debug1, testset_json

- [X] **11.6** Differential driver `bench/SpeedtestDiff.pas`

- [X] **11.7** Regression gate: commit `bench/baseline.json`
  - [X] **11.7.repin** 2026-05-16: re-pinned baseline from MAX-of-9 local runs

- [X] **11.8** Pragma / config matrix

- [X] **11.9** Profiling hand-off to Phase 9

---

## Phase 12 — Performance optimisation (enter only after Phase 9 green)

Changes here must preserve byte-for-byte on-disk parity.  Compile
flags: `-dAVX2 -CfAVX2 -CpCOREAVX -OpCOREAVX`.  Note: in FPC,
functions with `asm` content cannot be inlined.

- [X] **12.1** `perf record` on benchmark workloads
  - [ ] **12.1.followup.bigger-sample** Re-run callgrind at
        `--size 5` once `--testset main --size 5` SQLITE_CORRUPT
        note in `profile_perf.sh` is cleared, to confirm
        ranking holds on larger tables.

- [~] **12.2** Aggressive `inline` on VDBE opcode helpers, varint
  codecs, and page cell accessors.  Headline candidate.2 landed
  (xRecordCompare fast-path dispatch); secondary inline candidates
  (1, 3..11) still open.
  - [ ] **12.2.candidate.1** Inline `sqlite3VdbeSerialGet`
        (passqlite3vdbe.pas:2050) — 1.20 % self, called from
        every `OP_Column` step.
  - [X] **12.2.candidate.2** Specialise sqlite3VdbeRecordCompare on int-key +
  - [ ] **12.2.candidate.3** Cache `pPage^.aData` / `aCellIdx` /
        `maskPage` in locals at the top of
        `sqlite3BtreeIndexMoveto` (passqlite3btree.pas:3452) —
        4.95 % self.
  - [ ] **12.2.candidate.4** Same field-cache trick on
        `sqlite3BtreeTableMoveto` (passqlite3btree.pas:2909) —
        1.95 % self.
  - [ ] **12.2.candidate.5** Investigate the **two** definitions
        of `patternCompare` at passqlite3codegen.pas:54136 and
        :58452; dead-code-drop the duplicate, then evaluate
        AVX2 byte-search for the `noCase=0, esc=0` arm —
        combined 2.29 %.
  - [ ] **12.2.candidate.6** Reduce zero-fill churn: audit
        `sqlite3DbMallocZero` / `VdbeMakeReady` /
        `pcache1FetchNoMutex` for FillChar calls that could be
        replaced by reuse (low priority, ~1.5 %).
  - [ ] **12.2.candidate.7** Inline `sqlite3VdbeRecordUnpack`
        (passqlite3vdbe.pas:2263) and hoist `pKeyInfo^.nAllField`
        — 1.10 % self.
  - [ ] **12.2.candidate.8** Inline `btreeParseCellPtr`
        (passqlite3btree.pas:918) — 0.80 % self, called from
        every cell access.
  - [ ] **12.2.candidate.9** Audit `fillInCell` / `insertCellFast`
        for redundant payload Move calls (low priority).
  - [ ] **12.2.candidate.10** Inline `freeSpace`
        (passqlite3btree.pas:1284) — 0.98 % self.
  - [ ] **12.2.candidate.11** Hand-tune `sqlite3GetVarint`
        (passqlite3util.pas) — varint decode is in many hot
        paths, ~0.46 % self plus inclusive presence in #2/#10.

- [ ] **12.3** Consider replacing the VDBE big `case` with threaded
  dispatch (computed-goto-style) using `{$GOTO ON}`.  Land only if
  profiling shows the switch is a real bottleneck.
  - [ ] **12.3.candidate.1** Strip UnicodeString round-tripping
        in `passpeedtest1.pas` glue (DefaultUnicode2AnsiMove +
        DefaultAnsi2UnicodeMove + fpc_unicodestr_* together
        ~6 %).  Likely a *harness* fix, not engine — but it
        skews benchmarks vs C and should land before
        threaded-dispatch comparison.
  - [ ] **12.3.candidate.2** `{$GOTO ON}` jump-table dispatch
        for the top-10 hottest VDBE opcodes (`OP_Column`,
        `OP_Next`, `OP_Goto`, `OP_Integer`, `OP_AggStep`,
        `OP_ResultRow`, `OP_IdxGT`, `OP_SeekGE`, `OP_IfNot`,
        `OP_MakeRecord`) — sqlite3VdbeExec is 17.94 % self;
        even a 20 % cut here is ~3.5 % total.  Gate landing on
        measured cycle-level improvement, not Ir.

- [X] **12.4** FTS3/4 segment-merge build perf — DIAGNOSED, no engine fix needed. The "~28 ms/row" premise does not reproduce: port runs ~2 ms/row and is already ≤3× the oracle (the slowness is fsync/autocommit-bound and SHARED with the C oracle, not a port regression). All 3 hypotheses measured FALSE (12.4.2). On-disk same-binary build: oracle 109 s vs port 120 s (~1.1×) for 1533 prefix-fts4 rows; both >200 s for 30040 rows. Heavy files (fts4merge/fts4opt/fts4check/fts4growth2/fts3corrupt6) time out on BOTH engines → stay pas-soft with measured cite; this is the task's escape-hatch (fundamentally slow, not fixable to ≤3× without changing the faithful test's per-row autocommit/sync). On-disk parity verified (integrity-check + fts4aux content == oracle).
  - [X] **12.4.1** `src/tests/TestFts3BuildPerf.pas` committed (wired into build.sh; perf counters `gFts3Perf*`/`fts3PerfReset` added to passqlite3fts3.pas). Baseline (in-memory; port = in-process insert loop, oracle = full sqlite3 process so its ms/row is startup-amortised at high N):

    | N | port ms/row | oracle ms/row | flushes/row | segdir-ops/row | prepares (total) |
    |---|---|---|---|---|---|
    | 100 | ~2.0 | ~3.0 | 1.000 | 2.12 | 11 |
    | 1000 | ~2.0 | ~0.8–1.0 | 1.000 | 2.13 | 12 |

    Fairest comparison (both binaries, on-disk, via stdin): 1533-row prefix-fts4 autocommit build = oracle 108.7 s vs port ~120 s (~1.1×); 30040-row build = both >200 s.
  - [X] **12.4.2** (a) flush per-row not at `nMaxPendingData`? **NO** — flushes=1.000/row is autocommit-driven (xSync flushes at each commit, identical to oracle); `nMaxPendingData`=1 MB threshold IS honoured (code matches fts3_write.c:906). (b) re-prepares vs `aStmt[]`? **NO** — only 11 (N=100)/12 (N=1000) total prepares for the whole build (~0.012/row); cache works. (c) rewrites whole segdir per flush? **NO** — segdir-ops/row is CONSTANT at 2.12–2.13 regardless of table size (a wholesale rewrite would grow O(#segments)); incremental level-0 append, matches C.
  - [X] **12.4.3** No hypothesis confirmed → no engine fix applicable; DoD met as-is (port ≤3× oracle: 0.68–3.0× in-memory, ~1.1× on-disk). Slowness is fsync/autocommit-bound, shared with the oracle (oracle >200 s on the same 30040-row on-disk autocommit build) — only "fix" would be transaction-wrapping or `synchronous=OFF`, which diverges from the faithful test; STOP per escape hatch.
  - [X] **12.4.4** Re-ran all 10. PASS/<30 s already pas-strict: fts4merge4, fts4merge5, fts4growth, fts4langid, fts3corrupt2. Pure 30001 ms timeouts (0 correctness errors, oracle equally slow): fts4merge, fts4opt, fts4check, fts4growth2, fts3corrupt6 → stay pas-soft, STATUS.txt cites updated with measured cause (cannot promote: fts4merge.test exceeds even 360 s; one 30040-row build alone >200 s on the oracle). Also added `genesis.tcl` to the run_one_tcl shim dir (harness gap, unrelated to perf).

---

## Phase 13 — Coverage-guided fuzzing (AFL)

Enter after Phase 9 green; independent of Phase 12.  9.3.1 +
9.3.2 already provide the one-shot differential harness and an
8-seed clean sweep — this phase adds coverage-guided mutation on
top.  **FPC-AFL gotcha:** FPC has no `afl-clang-fast` equivalent
(no LLVM instrumentation pass).  Three viable instrumentation
routes — pick in this order:

1. **`afl-as` assembler wedge (preferred).**  Tell FPC to emit
   text assembly and route it through AFL's GAS wrapper:
   `fpc -al -Aas -FD<afl-bin-dir> ...`.  `-al` keeps `.s` files,
   `-Aas` selects GNU `as`, `-FD` points at the directory holding
   `afl-as`.  `afl-as` rewrites every branch site with the AFL
   tramp + shared-memory bitmap update — same mechanism `afl-gcc`
   used before `afl-clang-fast` existed.  ~2x slowdown.  May need
   minor tweaks if FPC's GAS dialect trips the wrapper's pattern
   matcher (older AFL versions assume gcc-style local labels).
2. **QEMU mode (`afl-fuzz -Q`).**  No compiler cooperation;
   instruments at translation time inside patched user-mode QEMU.
   ~5–10x slowdown but bulletproof.  Fallback if (1) fails.
3. **Black-box `afl-fuzz -n`.**  No instrumentation, dumb-fuzz
   only.  Last resort; documented for completeness.

Not viable: pure C shim with `afl-clang-fast` — the shim gets
instrumented but the Pascal callee doesn't, so the bitmap is
empty for the code under test.

Persistent-mode `__AFL_LOOP` is orthogonal to the choice above
and can be added later via a small C entry stub.

- [~] **13.1** AFL wiring.  `src/tests/fuzz/afl-driver.pas` wraps
  9.3.1 for `afl-fuzz` (read input from stdin, write to a tmp
  file, invoke the in-process harness, return AFL-compatible exit
  codes).  Stand up instrumentation route (1), (2), or (3) above;
  document the choice in `src/tests/fuzz/README.md`.  Skip
  gracefully if AFL isn't installed — script must self-report.
  Landed: src/tests/fuzz/afl-driver.pas (slurps stdin, mkstemp-equiv
  in /tmp, FpFork+FpExecv into bin/TestFuzzDiff, propagates rc /
  re-raises signal-death as 128+N for AFL crash bucketing), build-afl.sh
  (route-1 → route-2 → route-3 fallback chain, AFL-missing self-report
  → exit 0), README.md (route table + install + run recipe + 9.3.2
  smoke baseline citation).  Smoke verified on dev host (no AFL):
  default run prints self-report and exits 0; FORCE_BUILD=1 picks
  route (3) and compiles; driver returns rc=3 on empty stdin and
  rc=0 (PASS) on 4 KiB of fuzzdata1.db.  Tmp files cleaned up
  post-exec.  Cite: src/tests/fuzz/afl-driver.pas, build-afl.sh,
  README.md.
  - [ ] **13.1.unverified** Re-run build-afl.sh on a host with afl-fuzz
    installed and confirm route (1) `afl-as` wedge actually completes
    a smoke-fuzz iteration (`AFL_BENCH_JUST_ONE=1 afl-fuzz …`).  Today
    untested — dev host lacks afl-fuzz; only the AFL-missing self-report
    and the route-3 fallback compile path were exercised.

- [X] **13.2** Crash-vs-divergence classifier
  - [ ] **13.2.unverified** No real-world AFL crash corpus has hit
    the classifier yet — the four-bucket smoke used synthetic
    bash stubs.  Once 13.3's 24h soak surfaces an actual finding,
    re-run `classify-crash.sh` on the AFL crashes/ dir and
    confirm the side-disambiguation heuristic holds (FPC RTL
    Runtime-error preamble is present on every Pascal SIGSEGV
    AFL surfaces).

- [~] **13.3** ≥24 h soak target.  Wrapper script `fuzz-soak.sh`
  with `--duration` (default 24h) and stop-on-first-divergence.
  Not a CI gate — a manual gate documented in README.  Each
  clean soak bumps a counter in `src/tests/fuzz/SOAK_LOG.md` so
  we can prove the wallclock budget over time.
  Landed: src/tests/fuzz/fuzz-soak.sh (--duration / --no-stop /
  --quiet), src/tests/fuzz/SOAK_LOG.md (header + empty ledger).
  Pre-flights via build-afl.sh, picks route from .afl-route, polls
  findings/default/{crashes,hangs}/ every 5 min, hands findings to
  classify-crash.sh on first detection.  Self-reports + exits 0
  when afl-fuzz is missing.  README "Soak workflow" section added.
  - [ ] **13.3.unverified** This host has no AFL install; the
    real-soak path (afl-fuzz launch, bitmap-driven mutation, ledger
    row from a non-trivial run) wasn't exercised — only the AFL-
    missing self-report path was smoke-verified locally.  Re-run
    on an AFL-equipped host with `--duration 30m` once to confirm
    the polling loop, classify-crash hand-off, and SOAK_LOG.md
    row format all behave as advertised.

- [~] **13.4** Coverage-guided seed minimisation.  `afl-cmin` +
  `afl-tmin` pipeline pruning the seed set to the smallest input
  set that still hits every covered branch.  Re-commit the
  minimised seeds when they shrink.
  Landed: src/tests/fuzz/minimize-corpus.sh (--commit / --quiet).
  Runs afl-cmin → seeds.cmin/, then afl-tmin per survivor; prints
  before/after counts + bytes; --commit swaps seeds.cmin/ over
  seeds/, stages, and emits the suggested `git commit` line (never
  auto-commits).  Self-reports + exits 0 when afl-cmin/afl-tmin
  are missing.  README "Seed minimisation" section added.
  - [ ] **13.4.unverified** AFL not installed on this host; only
    the missing-tools self-report path was smoke-verified.  On an
    AFL-equipped host (route 1 or 2 — route 3's empty bitmap makes
    the pipeline a no-op), run the pipeline against the current
    8-seed corpus and re-commit the minimised set when it shrinks.

---

## Per-function porting checklist (apply to every new function)

- [ ] Signature matches the C source (same argument order, same
  types — `u8` stays `u8`, not `Byte`).
- [ ] Field names inside structs match C exactly.
- [ ] No substitution of Pascal `Boolean` for C `int` flags — use
  `Int32` / `u8`.
- [ ] `static` C locals moved to unit-level `var` (thread-unsafe
  in C too — OK).
- [ ] `const` arrays moved verbatim; values unchanged.
- [ ] Macros expanded inline OR replaced with `inline` procedures
  of identical semantics.
- [ ] `assert()` calls retained; `AssertH` logs file/line and halts.
- [ ] Compiles `-O3` clean (no warnings in new code).
- [ ] A differential test exercises the function's layer.

---

## Design decisions

1. **Prefix convention.** Pascal port keeps `sqlite3_*` for public API
   (drop-in readable for anyone who knows the C API); C reference in
   `csqlite3.pas` is declared as `csq_*`. Tests are the only code that uses
   `csq_*`.

2. **No C-callable `.so` produced by the port.** Pascal consumers only. If
   someone later wants an ABI-compatible `.so`, revisit — it would constrain
   record layout and force `cdecl` / `export` everywhere for no current user
   demand.

3. **Split sources as the single source of truth.** `../sqlite3/src/*.c` is
   the authoritative reference **and** the oracle build input. The
   amalgamation is not generated, not checked in, not referenced. Reasons:
   (a) our Pascal unit split mirrors the C file split 1:1, so "port
   `btree.c` lines 2400–2600" is a natural commit unit; (b) grep in a 5 k-line
   file beats grep in a 250 k-line one; (c) upstream patches land in specific
   files — tracking what needs re-porting is trivial with split, painful with
   amalgamation. (d) Upstream `configure --disable-amalgamation` and
   `make libsqlite3.so` handle generated headers and link order. The default
   `all` target would also build the amalgamation for the regular shell.

4. **`{$MODE OBJFPC}`, not `{$MODE DELPHI}`.** Matches pas-core-math and
   pas-bzip2. Enables `inline`, operator overloading, and modern syntax.

5. **`{$GOTO ON}` project-wide.** Enabled in `passqlite3.inc`. Used (if at
   all) by the parser and possibly the VDBE dispatch. Enabling unit-by-unit
   adds noise.

6. **Differential testing is a first-class deliverable, not a QA afterthought.**
   The test harness is built before any non-trivial porting. See "The
   differential-testing foundation" above.

7. **The per-function checklist doubles as a PR template** (same convention
   as pas-core-math and pas-bzip2 — copy into each PR description).

---

## Key rules for the developer

1. **Do not change the algorithm.** This is a faithful port. The C source in
   `../sqlite3/` is the specification. If a `.db` file differs by one byte, it
   is a bug in the Pascal port, never an improvement.

2. **Port line-by-line.** Resist refactoring while porting. Refactor in a
   separate pass, after on-disk parity is proven.

3. **Every phase ends with a test that passes.** Do not advance to the next
   phase until the gating test (1.6, 2.10, 3.A.5, 3.B.4, 4.6, 5.10, 6.9, 7.4, 9.1–9.4)
   is green.

4. **Work sequentially within each phase.** Ordering is deliberate. Phase 3
   gates Phase 4 which gates Phase 5 which gates Phase 6.

5. **`libsqlite3.so` is the oracle, not a dependency.** The Pascal library
   does not link against it. Only the test binaries do, to compare outputs.

6. **No Pascal `Boolean` inside this port.** Use `Int32` or `u8`.

7. **Commit per function or per task.** Small commits with clear messages make
   bisecting an on-disk parity regression tractable.

8. **A faithful port is a multi-year effort.** The existing FPC bindings
   (`sqlite3dyn`, `sqlite3conn`) cover 99% of what most users need. This port
   is a learning and hardening exercise — scope accordingly.

---

## Architectural notes and known pitfalls

1. **No Pascal `Boolean`.** SQLite uses `int` or `u8` for flags. Pascal's
   `Boolean` is 1 byte but its canonical `True` is 255 on x86 — incompatible
   with C's `1`. Always use `Int32` or `u8` with explicit `0`/`1` literals.

2. **Overflow wrap is required.** Varint codec, hash functions, CRC, random
   number generation — all rely on unsigned 32-bit wrap. Keep `{$Q-}` and
   `{$R-}` on project-wide.

3. **Pointer arithmetic is everywhere.** Every page, cell, record, and varint
   is navigated via `u8*`. `{$POINTERMATH ON}` is required. `*p++` becomes
   `tmp := p^; Inc(p);`.

4. **UTF-8 vs UTF-16.** SQLite supports both internally. The encoding is a
   per-column property (text affinity) and a per-connection setting
   (`PRAGMA encoding`). Port the full encoding machinery; do not shortcut to
   UTF-8-only.

5. **Float formatting differs.** `printf("%g", x)` and FPC's `FloatToStr` can
   produce different strings for the same double (e.g. `1e-5` vs `0.00001`).
   Port SQLite's own `sqlite3_snprintf` (Phase 2.3) and use it; never use
   FPC's `Format`.

6. **Endianness.** SQLite stores multi-byte integers on disk in big-endian.
   FPC on x86_64 is little-endian. The varint codec handles this, but any
   direct cast `PInt32(p)^` is a portability bug on a big-endian target.
   Always go through the helpers.

7. **`longjmp` / `setjmp` absence.** SQLite does not use them. Good.

8. **Function pointers need `cdecl`.** The `sqlite3_vfs`, `sqlite3_io_methods`,
   `sqlite3_module` (virtual tables), and application-registered
   `sqlite3_create_function` / `sqlite3_create_collation` callbacks all need
   `cdecl` on their Pascal procedural types, so a C user of the port (if we
   ever ship one) can pass a C callback.

9. **`.db` header mtime.** Bytes 24–27 of the SQLite database file are a
   "change counter" updated on every write. Two binary-identical DBs from
   independent runs can differ in this field. The diff harness must
   normalise these bytes before comparing, OR (better) both runs must perform
   exactly the same number of writes, in which case the counters will match.

10. **Schema-cookie mismatch will cascade.** Bytes 40–59 of the header (the
    "schema cookie", "user version", "application ID", "text encoding", etc.)
    must be written in exactly the same order and with the same default values
    on connection open. A one-byte diff here invalidates every subsequent
    parity check.

11. **`sqlite3_randomness()` determinism.** Many corpora rely on random values
    (ROWID assignment, temp table names). The oracle must seed both the
    Pascal and C PRNGs identically for differential output to match.

12. **Algorithmic determinism is load-bearing.** Query-plan choice depends on
    `ANALYZE` statistics and on tie-breaking constants in `where.c`. If those
    constants differ by even 1%, the planner can pick a different index and
    every downstream EXPLAIN diff fails even though the result sets are
    correct. **Port the constants exactly.**

13. **Large records must be heap-allocated.** `sqlite3` (the connection),
    `Vdbe`, `Pager`, and `BtShared` are multi-KB records. Never stack-allocate.

14. **Thread safety.** Default SQLite build is serialized (full mutex).
    The Pascal port inherits the same model — every API entry point acquires
    the connection mutex. Do not try to port `SQLITE_THREADSAFE=0` first "for
    simplicity"; it changes too many code paths.

15. **`SizeOf` shadowed by same-named pointer local (Pascal case-insensitivity).**
    If a function has `var pGroup: PPGroup`, then `SizeOf(PGroup)` inside that
    function returns `SizeOf(PPGroup) = 8` (pointer) instead of the record size.
    Pascal is case-insensitive; the identifier lookup finds the local variable
    first. **Rule**: local pointer variables must NOT share their name with any
    type. Convention: use `pGrp`, `pTmp`, `pHdr`, never exactly `PPGroup → PGroup`.
    After porting any function, grep for `SizeOf(P` and verify the named type has
    no same-named local in scope.

16. **Unsigned for-loop underflow.** `for i := 0 to N - 1` is safe only when N > 0.
    When `i` or `N` is `u32` and `N = 0`, `N - 1 = $FFFFFFFF` → 4 billion
    iterations → instant crash. In C, `for(i=0; i<N; i++)` skips cleanly.
    **Rule**: always guard with `if N > 0 then` before such a loop, or rewrite
    as `i := 0; while i < N do begin ... Inc(i); end`.

17. **`external 'c'` scalar params use the `ctypes` aliases, not ad-hoc Pascal
    widths.** Map C scalar types to the canonical aliases: `cint` ← `int`,
    `clong` ← `long`, `csize_t` ← `size_t`, `coff_t` ← `off_t`. Do NOT reach for
    `NativeInt`/`NativeUInt`/`i32`/`Integer` — on x86_64 LP64 they happen to be
    width-equivalent so it compiles, but it (a) silently drifts when the same C
    function is bound in two places and (b) is a portability bug off LP64.
    Concentrate shared libc bindings in **one** unit so there is a single source
    of truth — the FILE* stdio family (`fopen`/`fclose`/`fread`/`fwrite`/`fseek`/
    `ftell`/`fflush`/`rewind`/`fprintf`, plus `PFILE`/`stdout`) lives in
    `passqlite3os.pas` (interface), shared by the csv/fileio/zipfile/vfslog/
    tmstmpvfs extensions and the shell. `UnixType` (already used by os.pas)
    exports `cint`/`clong`/`csize_t`; do not add `ctypes` alongside it (the two
    units both define those names and will clash).

---

## Finding code duplication (port-introduced vs. upstream)

Goal: identify Pascal blocks that repeat without an equivalent repetition in
the upstream C reference. The faithful-port rule means any duplication present
in C is allowed (it lives there for a reason), but duplication that exists
*only* in the Pascal tree is a refactor candidate.

Tooling: `jscpd` (Node-based, token-aware, supports Pascal and C). Requires
`node` + `npm`; no install needed if invoked via `npx`.

### Step 1 — generate JSON reports for both trees

Run from any directory; outputs land in `/tmp/jscpd-out/`.

```
npx --yes jscpd /home/bpsa/app/pas-sqlite3/src \
  --pattern "**/*.pas" \
  --min-tokens 50 --reporters json --output /tmp/jscpd-out/pas

npx --yes jscpd /home/bpsa/app/sqlite3 \
  --pattern "{src,ext}/**/*.{c,h}" \
  --ignore "**/sqlite3.c,**/sqlite3.h,**/tsrc/**,**/parse.c,**/opcodes.c,**/fts5.c,**/fts5parse.c,**/keywordhash.h" \
  --min-tokens 50 --reporters json --output /tmp/jscpd-out/c
```

Notes on the C invocation:
- The amalgamation (`sqlite3.c/h`, `tsrc/`) is excluded — it is a concatenation
  of the split sources and inflates duplication artificially.
- Lemon/awk-generated files (`parse.c`, `opcodes.c`, `fts5.c`, `fts5parse.c`,
  `keywordhash.h`) are excluded — their repetition is mechanical, not human.
- `--min-tokens 50` matches roughly 6–10 lines of body code; raise it to 80–100
  to focus only on substantial clones.

### Step 2 — cross-reference Pascal clones against C

A Pascal file `passqlite3<stem>.pas` is considered to have a C analogue at
`<stem>.c` or `<stem>.h`. A Pascal clone pair `(A.pas, B.pas)` has a "C
analogue" if the corresponding C files also clone with each other (or, for
intra-file clones, if the same C file clones against itself).

Script (paste into `python3 -`):

```python
import json, os, re
from collections import defaultdict

c = json.load(open('/tmp/jscpd-out/c/jscpd-report.json'))
p = json.load(open('/tmp/jscpd-out/pas/jscpd-report.json'))

c_pairs = defaultdict(set)
for d in c['duplicates']:
    a = os.path.basename(d['firstFile']['name'])
    b = os.path.basename(d['secondFile']['name'])
    c_pairs[a].add(b); c_pairs[b].add(a)

def pas_to_c(n):
    m = re.match(r'passqlite3(.+)\.pas$', n)
    return {m.group(1)+'.c', m.group(1)+'.h'} if m else set()

def is_test(path): return '/tests/' in path

tests_only=[]; port_only=[]; cross=[]
for d in p['duplicates']:
    fa, fb = d['firstFile']['name'], d['secondFile']['name']
    a, b   = os.path.basename(fa), os.path.basename(fb)
    ln     = d['lines']
    ta, tb = is_test(fa), is_test(fb)
    if ta and tb:        tests_only.append((ln,a,b)); continue
    if ta or tb:         cross.append((ln,a,b));      continue
    ca, cb = pas_to_c(a), pas_to_c(b)
    hit = any(y in c_pairs.get(x,set()) for x in ca for y in cb)
    if not hit: port_only.append((ln,a,b))

for lst in (tests_only, port_only, cross): lst.sort(reverse=True)
print("test<->test :", len(tests_only), "clones,", sum(x[0] for x in tests_only), "lines")
print("port<->port :", len(port_only),  "clones,", sum(x[0] for x in port_only),  "lines  (no C analogue)")
print("test<->port :", len(cross),      "clones,", sum(x[0] for x in cross),      "lines")
print("\nTop 20 port<->port (port-introduced):")
for ln,a,b in port_only[:20]: print(f"  {ln:3}  {a} <-> {b}")
print("\nTop 20 test<->test (refactor candidates):")
for ln,a,b in tests_only[:20]: print(f"  {ln:3}  {a} <-> {b}")
```

### Step 3 — interpret the output

Three buckets, each with a different meaning:

1. **`port <-> port` with no C analogue** — genuine port-introduced
   duplication. Open the listed line ranges (`jscpd` JSON has `firstFile.start`
   / `firstFile.end`) and check the corresponding C function. Common causes:
   - C used a macro that the Pascal port inlined two or three times.
   - C used a `static inline` helper that the port copy-pasted instead of
     hoisting into a top-level routine.
   Fix by extracting a shared procedure inside the same unit, mirroring the C
   macro/helper.

2. **`test <-> test`** — the test harness has no upstream counterpart, so any
   clone here is by definition port-only. These are the biggest deletion wins.
   Look for families that share boilerplate (open `:memory:`, prep, step,
   compare against `csq_*`); collapse them into a common unit under
   `src/tests/` (e.g. a `DiagCommon.pas` exposing `ProbeOne` / `ProbeRows`).

3. **`test <-> port`** — should be empty. If non-empty, a test is probably
   inlining production code rather than calling it; fix the test.

### Step 4 — don't refactor blindly

Before extracting a helper:

- Confirm the upstream C really has no equivalent repetition. Sometimes the C
  source uses a macro that `jscpd` did not flag because it expands at compile
  time; a Pascal extraction is still correct, but the framing changes from
  "port-introduced" to "missing macro analogue."
- Avoid eliminating duplication that exists because the two Pascal sites are
  intentionally allowed to diverge later (e.g. an extension VFS that may grow
  features the core VFS will not). When in doubt, leave a `// see also <other
  site>` comment instead of extracting.
- Never refactor across the port↔test boundary: tests must stay independent of
  internal helpers to remain a useful oracle.

### Current snapshot (informational, recompute before acting)

At the time this section was written:

| Bucket                              | Clones | Dup lines |
| ----------------------------------- | -----: | --------: |
| Pascal total (`src/**/*.pas`)       |    319 |     6 143 |
| C total (split sources, no amalg.)  |    166 |       — (2.73% of 83k) |
| Pascal `test <-> test`              |    256 |     5 725 |
| Pascal `port <-> port` (no C analog)|     22 |       259 |
| Pascal `test <-> port`              |      0 |         0 |

Headline: ~96% of Pascal's excess duplication lives in the test harness; core
port code only carries ~259 unjustified duplicated lines out of 67 k.
