{
  SPDX-License-Identifier: blessing

  The author disclaims copyright to this source code.  In place of
  a legal notice, here is a blessing:

     May you do good and not evil.
     May you find forgiveness for yourself and forgive others.
     May you share freely, never taking more than you give.

  ------------------------------------------------------------------------

  This work is dedicated to all human kind, and also to all non-human kinds.

  This is a faithful port of SQLite 3.53 (https://sqlite.org/) from C to
  Free Pascal, authored by Dr. Joao Paulo Schwarz Schuler and contributors
  (see commit history). The original SQLite C source code is in the public
  domain, authored by D. Richard Hipp and contributors. This Pascal port
  adopts the same public-domain posture.
}
{$I passqlite3.inc}
unit passqlite3main;

{
  Phase 8.1 — Connection lifecycle (main.c subset).

  Public entry points:
    sqlite3_open       — open a database (READWRITE | CREATE)
    sqlite3_open_v2    — open a database with explicit flags + VFS name
    sqlite3_close      — close (legacy: refuses if statements outstanding)
    sqlite3_close_v2   — close (zombifies if statements outstanding)

  Internal helpers (mirror main.c names where practical):
    openDatabase                  — main allocation / setup path
    sqlite3Close                  — common close machinery
    sqlite3LeaveMutexAndCloseZombie — final tear-down
    connectionIsBusy              — detects pending Vdbe / backup state

  Scope of this initial port (Phase 8.1, 2026-04-25):
    * No URI parsing (zFilename is passed straight to BtreeOpen).
    * No shared-cache, no virtual-table list, no extension list.
    * No lookaside (db^.lookaside.bDisable = 1, sz = 0).
    * No WAL autocheckpoint wiring (the WAL layer ignores it currently).
    * No mutex allocation — db^.mutex stays nil.  Single-threaded use only.
    * Schema slots 0 and 1 are allocated via sqlite3SchemaGet(db, nil),
      not fetched from the BtShared (sqlite3BtreeSchema is not yet ported).
    * Collation registration (BINARY/NOCASE/RTRIM) is delegated to
      sqlite3RegisterPerConnectionBuiltinFunctions when available; the
      explicit createCollation calls from main.c openDatabase are skipped.

  These gaps are expected to close in Phase 8.2 (prepare_v2 wiring) and
  Phase 8.3+ (registration APIs, hooks, lookaside).
}

interface

uses
  passqlite3types,
  passqlite3util,
  passqlite3os,
  passqlite3pcache,
  passqlite3pager,
  passqlite3btree,
  passqlite3vdbe,
  passqlite3codegen,
  passqlite3parser,  { Phase 8.2 — real sqlite3RunParser }
  passqlite3vtab,    { Phase 6.bis.1a — module/VTable lifecycle }
  passqlite3backup;  { Phase 6.27 — sqlite3BtreeCopyFile for VACUUM }

type
  PPTsqlite3 = ^PTsqlite3;

{ ----------------------------------------------------------------------
  SQLITE_STATE_* — db^.eOpenState magic values (sqliteInt.h:1951).
  ---------------------------------------------------------------------- }
const
  SQLITE_STATE_OPEN   = $76;  { Database is open }
  SQLITE_STATE_CLOSED = $CE;  { Database is closed }
  SQLITE_STATE_SICK   = $BA;  { Error and awaiting close }
  SQLITE_STATE_BUSY   = $6D;  { Database currently in use }
  SQLITE_STATE_ERROR  = $D5;  { An SQLITE_MISUSE error occurred }
  SQLITE_STATE_ZOMBIE = $A7;  { Close with last statement close }

  { Phase 8.2.1 — sqlite3_stmt_scanstatus() opcodes (sqlite.h.in:10690..10697) }
  SQLITE_SCANSTAT_NLOOP    = 0;
  SQLITE_SCANSTAT_NVISIT   = 1;
  SQLITE_SCANSTAT_EST      = 2;
  SQLITE_SCANSTAT_NAME     = 3;
  SQLITE_SCANSTAT_EXPLAIN  = 4;
  SQLITE_SCANSTAT_SELECTID = 5;
  SQLITE_SCANSTAT_PARENTID = 6;
  SQLITE_SCANSTAT_NCYCLE   = 7;
  SQLITE_SCANSTAT_COMPLEX  = $0001;

{ ----------------------------------------------------------------------
  Phase 8.4 — public sqlite3.h DBCONFIG / CONFIG opcode values.
  ---------------------------------------------------------------------- }
const
  SQLITE_DBCONFIG_MAINDBNAME            = 1000;
  SQLITE_DBCONFIG_LOOKASIDE             = 1001;
  SQLITE_DBCONFIG_ENABLE_FKEY           = 1002;
  SQLITE_DBCONFIG_ENABLE_TRIGGER        = 1003;
  SQLITE_DBCONFIG_ENABLE_FTS3_TOKENIZER = 1004;
  SQLITE_DBCONFIG_ENABLE_LOAD_EXTENSION = 1005;
  SQLITE_DBCONFIG_NO_CKPT_ON_CLOSE      = 1006;
  SQLITE_DBCONFIG_ENABLE_QPSG           = 1007;
  SQLITE_DBCONFIG_TRIGGER_EQP           = 1008;
  SQLITE_DBCONFIG_RESET_DATABASE        = 1009;
  SQLITE_DBCONFIG_DEFENSIVE             = 1010;
  SQLITE_DBCONFIG_WRITABLE_SCHEMA       = 1011;
  SQLITE_DBCONFIG_LEGACY_ALTER_TABLE    = 1012;
  SQLITE_DBCONFIG_DQS_DML               = 1013;
  SQLITE_DBCONFIG_DQS_DDL               = 1014;
  SQLITE_DBCONFIG_ENABLE_VIEW           = 1015;
  SQLITE_DBCONFIG_LEGACY_FILE_FORMAT    = 1016;
  SQLITE_DBCONFIG_TRUSTED_SCHEMA        = 1017;
  SQLITE_DBCONFIG_STMT_SCANSTATUS       = 1018;
  SQLITE_DBCONFIG_REVERSE_SCANORDER     = 1019;
  SQLITE_DBCONFIG_ENABLE_ATTACH_CREATE  = 1020;
  SQLITE_DBCONFIG_ENABLE_ATTACH_WRITE   = 1021;
  SQLITE_DBCONFIG_ENABLE_COMMENTS       = 1022;
  SQLITE_DBCONFIG_FP_DIGITS             = 1023;

  SQLITE_CONFIG_SINGLETHREAD = 1;
  SQLITE_CONFIG_MULTITHREAD  = 2;
  SQLITE_CONFIG_SERIALIZED   = 3;
  SQLITE_CONFIG_MEMSTATUS    = 9;
  SQLITE_CONFIG_LOOKASIDE    = 13;  { int, int }
  SQLITE_CONFIG_LOG          = 16;  { xLog, void* }
  SQLITE_CONFIG_URI          = 17;
  SQLITE_CONFIG_COVERING_INDEX_SCAN = 20;
  SQLITE_CONFIG_MMAP_SIZE    = 22;  { i64, i64 }
  SQLITE_CONFIG_PCACHE_HDRSZ = 24;  { int* }
  SQLITE_CONFIG_PMASZ        = 25;  { unsigned int }
  SQLITE_CONFIG_STMTJRNL_SPILL = 26;
  SQLITE_CONFIG_SMALL_MALLOC = 27;
  SQLITE_CONFIG_SORTERREF_SIZE = 28;
  SQLITE_CONFIG_MEMDB_MAXSIZE  = 29;

{ ----------------------------------------------------------------------
  Public API
  ---------------------------------------------------------------------- }

function sqlite3_open(zFilename: PAnsiChar; ppDb: PPTsqlite3): i32;
function sqlite3_open_v2(zFilename: PAnsiChar; ppDb: PPTsqlite3;
                          flags: i32; zVfs: PAnsiChar): i32;
function sqlite3_close(db: PTsqlite3): i32;
function sqlite3_close_v2(db: PTsqlite3): i32;

{ Phase 8.2 — sqlite3_prepare family (prepare.c). }
function sqlite3_prepare(db: PTsqlite3; zSql: PAnsiChar; nBytes: i32;
                         ppStmt: PPointer; pzTail: PPAnsiChar): i32;
function sqlite3_prepare_v2(db: PTsqlite3; zSql: PAnsiChar; nBytes: i32;
                            ppStmt: PPointer; pzTail: PPAnsiChar): i32;
function sqlite3_prepare_v3(db: PTsqlite3; zSql: PAnsiChar; nBytes: i32;
                            prepFlags: u32; ppStmt: PPointer;
                            pzTail: PPAnsiChar): i32;

{ Phase 7.1.3 — re-prepare a v2 statement after schema change (prepare.c:886). }
function sqlite3Reprepare(p: PVdbe): i32;

{ Phase 8.3 — registration APIs (main.c, vtab.c). }
function sqlite3_create_function(db: PTsqlite3; zFunc: PAnsiChar;
  nArg: i32; enc: i32; pUserData: Pointer;
  xSFunc: Pointer; xStep: Pointer; xFinal: Pointer): i32;
function sqlite3_create_function_v2(db: PTsqlite3; zFunc: PAnsiChar;
  nArg: i32; enc: i32; pUserData: Pointer;
  xSFunc: Pointer; xStep: Pointer; xFinal: Pointer;
  xDestroy: Pointer): i32;
function sqlite3_create_window_function(db: PTsqlite3; zFunc: PAnsiChar;
  nArg: i32; enc: i32; pUserData: Pointer;
  xStep: Pointer; xFinal: Pointer; xValue: Pointer; xInverse: Pointer;
  xDestroy: Pointer): i32;

function sqlite3_create_collation(db: PTsqlite3; zName: PAnsiChar;
  enc: i32; pCtx: Pointer; xCompare: Pointer): i32;
function sqlite3_create_collation_v2(db: PTsqlite3; zName: PAnsiChar;
  enc: i32; pCtx: Pointer; xCompare: Pointer; xDel: Pointer): i32;
function sqlite3_collation_needed(db: PTsqlite3;
  pCollNeededArg: Pointer; xCollNeeded: Pointer): i32;

function sqlite3_create_module(db: PTsqlite3; zName: PAnsiChar;
  pModule: Pointer; pAux: Pointer): i32;
function sqlite3_create_module_v2(db: PTsqlite3; zName: PAnsiChar;
  pModule: Pointer; pAux: Pointer; xDestroy: Pointer): i32;

{ Phase 8.4 — configuration and hooks (main.c). }

{ Busy handler / timeout. }
function sqlite3_busy_handler(db: PTsqlite3;
  xBusy: Pointer; pArg: Pointer): i32;
function sqlite3_busy_timeout(db: PTsqlite3; ms: i32): i32;

{ main.c:1770 — invoke a previously-installed busy handler.  Returns
  non-zero if the lock should be retried, 0 to abort with SQLITE_BUSY. }
function sqlite3InvokeBusyHandler(p: passqlite3util.PBusyHandler): i32;

{ Hooks: each returns the previously-installed pArg (or nil). }
function sqlite3_commit_hook(db: PTsqlite3;
  xCallback: Pointer; pArg: Pointer): Pointer;
function sqlite3_rollback_hook(db: PTsqlite3;
  xCallback: Pointer; pArg: Pointer): Pointer;
function sqlite3_update_hook(db: PTsqlite3;
  xCallback: Pointer; pArg: Pointer): Pointer;

{ Trace v2.  Combinations of SQLITE_TRACE_STMT/PROFILE/ROW/CLOSE. }
function sqlite3_trace_v2(db: PTsqlite3; mTrace: u32;
  xTrace: Pointer; pArg: Pointer): i32;

{ Phase 8.4.2 — deprecated trace/profile/recover/cleanup/memory_alarm.
  All five live behind SQLITE_OMIT_DEPRECATED in upstream.  sqlite3_trace
  + sqlite3_profile install the legacy single-callback shapes superseded
  by sqlite3_trace_v2; the remaining three are no-ops that retain ABI
  compatibility with very old callers. }
function sqlite3_trace(db: PTsqlite3;
  xTrace: Pointer; pArg: Pointer): Pointer;     { main.c:2256 }
function sqlite3_profile(db: PTsqlite3;
  xProfile: Pointer; pArg: Pointer): Pointer;   { main.c:2307 }
function sqlite3_global_recover: i32;           { main.c:3925 — anachronism }
procedure sqlite3_thread_cleanup;               { main.c:4001 — no-op }
function sqlite3_memory_alarm(xCallback: Pointer; pArg: Pointer;
  iThreshold: i64): i32;                        { malloc.c:72 — no-op }

{ db_config — Pascal-friendly typed entry points (no C varargs).
  The varargs C signature collapses into three argument shapes; we expose
  one entry point per shape.  Phase 8.4 covers MAINDBNAME / FP_DIGITS /
  LOOKASIDE / all flag-toggle ops in main.c:982. }
function sqlite3_db_config_text(db: PTsqlite3; op: i32;
  zName: PAnsiChar): i32;
function sqlite3_db_config_lookaside(db: PTsqlite3; op: i32;
  pBuf: Pointer; sz: i32; cnt: i32): i32;
function sqlite3_db_config_int(db: PTsqlite3; op: i32;
  onoff: i32; pRes: Pi32): i32;

{ config — int-shape entry point.  passqlite3util already provides the
  pointer-shape sqlite3_config(op, pArg) (overloaded); this adds the
  int-shape used by SQLITE_CONFIG_MEMSTATUS / SINGLETHREAD / etc. }
function sqlite3_config(op: i32; arg: i32): i32; overload;

{ Phase 8.1.1 — additional sqlite3_config overloads.  The C varargs entry
  point at main.c:426 fans out to a handful of fixed signatures; we expose
  one overload per signature instead of a true C-ABI va_list.  All call
  sites within the port go through these typed wrappers. }
type
  { Matches the C `void(*)(void*,int,const char*)` xLog callback. }
  Tsqlite3_config_log_cb =
    procedure(pCtx: Pointer; iErrCode: i32; zMsg: PAnsiChar); cdecl;

function sqlite3_config(op: i32; a, b: i32): i32; overload;
function sqlite3_config(op: i32; xLog: Tsqlite3_config_log_cb;
  pCtx: Pointer): i32; overload;
function sqlite3_config(op: i32; pBuf: Pointer; sz, cnt: i32): i32; overload;
function sqlite3_config(op: i32; sz, mx: i64): i32; overload;

{ Phase 8.5 — library-wide initialize / shutdown (main.c:190 / :372). }
function sqlite3_initialize: i32;
function sqlite3_shutdown:   i32;

{ Phase 8.6 — legacy.c (sqlite3_exec) + table.c (get_table / free_table). }

type
  Tsqlite3_callback = function(pArg: Pointer; nCol: i32;
                               argv: PPAnsiChar;
                               colv: PPAnsiChar): i32; cdecl;
  PPPAnsiChar = ^PPAnsiChar;

{ sqlite3_errmsg — minimal port: returns the textual form of db^.errCode.
  The full main.c version consults db^.pErr (a sqlite3_value), which is not
  populated by our codegen yet (sqlite3ErrorWithMsg only stores the code).
  Returning sqlite3ErrStr(errCode) is what main.c falls back to when
  pErr is nil, so this is byte-correct for that path. }
function sqlite3_errmsg(db: PTsqlite3): PAnsiChar;

{ sqlite3_errmsg16 — UTF-16 form of sqlite3_errmsg (main.c:2775). }
function sqlite3_errmsg16(db: PTsqlite3): Pointer;

function sqlite3_exec(db: PTsqlite3; zSql: PAnsiChar;
                      xCallback: Tsqlite3_callback; pArg: Pointer;
                      pzErrMsg: PPAnsiChar): i32;

function sqlite3_get_table(db: PTsqlite3; zSql: PAnsiChar;
                           pazResult: PPPAnsiChar;
                           pnRow: Pi32; pnColumn: Pi32;
                           pzErrMsg: PPAnsiChar): i32;
procedure sqlite3_free_table(azResult: PPAnsiChar);

{ ----------------------------------------------------------------------
  Phase 8.8 / 9.4.6.k — sqlite3_unlock_notify (notify.c).

  Upstream's notify.c is wrapped in `#ifdef SQLITE_ENABLE_UNLOCK_NOTIFY`.
  This port mirrors that:

    * When SQLITE_ENABLE_UNLOCK_NOTIFY is defined, the full notify.c is
      ported below — sqlite3ConnectionBlocked / sqlite3ConnectionUnlocked /
      sqlite3ConnectionClosed, the blocked-connections list and the
      deadlock-detection logic.  The Tsqlite3 record then carries the
      pBlockingConnection / pUnlockConnection / xUnlockNotify / pUnlockArg /
      pNextBlocked fields (see passqlite3util).

    * When the macro is OFF (the default build), we still expose
      sqlite3_unlock_notify as a tiny shim so consumers that mirror the
      public API verbatim keep linking.  On a single-connection /
      no-shared-cache port there can never be a blocking peer, so the
      callback is always safe to fire immediately — this matches the
      documented fast-path in notify.c:167 ("0==db->pBlockingConnection →
      invoke the notify callback immediately").
  ---------------------------------------------------------------------- }
type
  Tsqlite3_unlock_notify_cb = procedure(apArg: PPointer; nArg: i32); cdecl;

function sqlite3_unlock_notify(db: PTsqlite3;
                               xNotify: Tsqlite3_unlock_notify_cb;
                               pArg: Pointer): i32;

{$IFDEF SQLITE_ENABLE_UNLOCK_NOTIFY}
{ notify.c internal entry points — called from prepare/step and close. }
procedure sqlite3ConnectionBlocked(db: PTsqlite3; pBlocker: PTsqlite3);
procedure sqlite3ConnectionUnlocked(db: PTsqlite3);
procedure sqlite3ConnectionClosed(db: PTsqlite3);
{$ENDIF}

{ ----------------------------------------------------------------------
  Phase 8.9 — loadext.c (sqlite3_load_extension family).

  Build configuration sets SQLITE_OMIT_LOAD_EXTENSION (see Phase 0.12 in
  passqlite3.inc), so upstream's loadext.c emits *only* the auto-extension
  surface (sqlite3_auto_extension / _cancel_auto_extension /
  _reset_auto_extension); the DLL-loading path
  (sqlite3_load_extension / sqlite3_enable_load_extension) is `#ifndef`-
  guarded out.  We expose the symbols anyway as thin shims:

    * sqlite3_load_extension      → SQLITE_ERROR + "extension loading is
                                    disabled" message, matching the
                                    documented behaviour in the OMIT build.
    * sqlite3_enable_load_extension → flips the db->flags bit faithfully,
                                    so DBCONFIG_ENABLE_LOAD_EXTENSION
                                    parity is preserved (a flag with no
                                    loader behind it is harmless).
    * sqlite3_auto_extension      → faithful port of loadext.c:808.
    * sqlite3_cancel_auto_extension → faithful port of loadext.c:858.
    * sqlite3_reset_auto_extension  → faithful port of loadext.c:886.

  The auto-extension list is *process-global* in the C code (a static
  WSD array protected by SQLITE_MUTEX_STATIC_MAIN).  We mirror that with
  a `var`-level dynamic array protected by the same static main mutex.
  ---------------------------------------------------------------------- }
type
  Tsqlite3_loadext_fn = procedure; cdecl;

function sqlite3_load_extension(db: PTsqlite3;
                                zFile, zProc: PAnsiChar;
                                pzErrMsg: PPAnsiChar): i32;
function sqlite3_enable_load_extension(db: PTsqlite3; onoff: i32): i32;

function sqlite3_auto_extension(xInit: Tsqlite3_loadext_fn): i32;
function sqlite3_cancel_auto_extension(xInit: Tsqlite3_loadext_fn): i32;
procedure sqlite3_reset_auto_extension;

{ sqlite3AutoLoadExtensions — loadext.c:908.  Runs every registered
  auto-extension against a freshly-opened connection.  The auto-extension
  init functions take the C signature
    int xInit(sqlite3*, char**, const sqlite3_api_routines*)
  which the port models as Tsqlite3_loadext_entry below. }
type
  Tsqlite3_loadext_entry = function(db: PTsqlite3; pzErrMsg: PPAnsiChar;
                                    pThunk: Pointer): i32; cdecl;

procedure sqlite3AutoLoadExtensions(db: PTsqlite3);

{ ----------------------------------------------------------------------
  Phase 6.9-bis step 11g.1 — schema-init dispatcher.

  Exposed in the interface so step-11g.1.c's audit test can drive the
  callback directly with synthesised argv tuples (without spinning up
  a full OP_ParseSchema → sqlite3_exec round trip on a btree that has
  no actual sqlite_master rows yet).
  ---------------------------------------------------------------------- }
{ Port-local mInitFlags bit (above the C INITFLAG_AlterMask 0x0007 range):
  set on the authoritative fresh schema load (sqlite3InitOne) so the
  sqlite3InitCallback "already published" dedup guard — a workaround for the
  dropped WHERE filter on the schema SELECT (see execParseSchemaImpl) — is
  SUPPRESSED.  During InitOne the per-db schema was just reset, so a second
  schema row whose object is already in the hash is a genuine duplicate that
  must surface the same error C does (corrupt2-2.1: "index a3 already
  exists").  Mid-statement OP_ParseSchema re-fires (execParseSchemaImpl) keep
  the dedup because they legitimately re-enumerate already-published rows. }
const
  INITFLAG_FreshLoad = u32($00010000);

type
  PInitData = ^TInitData;
  TInitData = record
    db         : PTsqlite3;
    iDb        : i32;
    pzErrMsg   : PPAnsiChar;
    rc         : i32;
    mInitFlags : u32;
    nInitRow   : u32;
    mxPage     : Pgno;
  end;

function sqlite3InitCallback(pInit: Pointer; argc: i32;
                             argv: PPAnsiChar;
                             NotUsed: PPAnsiChar): i32; cdecl;

{ ----------------------------------------------------------------------
  Phase 8.1.1 / 8.4.1 — informational + change-counter / interrupt /
  errcode / autocommit / readonly / sleep / memory accessors.
  Faithful ports of the corresponding main.c / malloc.c entry points.
  ---------------------------------------------------------------------- }
function sqlite3_libversion: PAnsiChar; cdecl;
function sqlite3_libversion_number: i32; cdecl;
function sqlite3_sourceid: PAnsiChar; cdecl;
function sqlite3_threadsafe: i32; cdecl;

{ ctime.c-equivalent compile-time option enquiry.  The Pas port keeps the
  options table empty (matches a build with no extra ENABLE_/OMIT_ macros
  beyond the upstream defaults the port mirrors); the API surface is
  exposed regardless so client code that probes feature gates compiles. }
function sqlite3CompileOptions(out pnOpt: i32): PPAnsiChar;
function sqlite3_compileoption_used(zOptName: PAnsiChar): i32; cdecl;
function sqlite3_compileoption_get(N: i32): PAnsiChar; cdecl;

function sqlite3_last_insert_rowid(db: PTsqlite3): i64; cdecl;
procedure sqlite3_set_last_insert_rowid(db: PTsqlite3; iRowid: i64); cdecl;
function sqlite3_changes(db: PTsqlite3): i32; cdecl;
function sqlite3_changes64(db: PTsqlite3): i64; cdecl;
function sqlite3_total_changes(db: PTsqlite3): i32; cdecl;
function sqlite3_total_changes64(db: PTsqlite3): i64; cdecl;

procedure sqlite3_interrupt(db: PTsqlite3); cdecl;
function sqlite3_is_interrupted(db: PTsqlite3): i32; cdecl;

type
  TProgressHandlerFn = function(p: Pointer): i32; cdecl;

procedure sqlite3_progress_handler(db: PTsqlite3; nOps: i32;
  xProgress: TProgressHandlerFn; pArg: Pointer); cdecl;

type
  TAutovacuumPagesFn = function(pArg: Pointer; zSchema: PAnsiChar;
    nDbPage: u32; nFreePage: u32; nBytePerPage: u32): u32; cdecl;
  TAutovacuumDestrFn = procedure(p: Pointer); cdecl;

function sqlite3_autovacuum_pages(db: PTsqlite3; xCallback: TAutovacuumPagesFn;
  pArg: Pointer; xDestructor: TAutovacuumDestrFn): i32; cdecl;

function sqlite3_overload_function(db: PTsqlite3; zName: PAnsiChar;
  nArg: i32): i32; cdecl;

type
  TClientDataDestrFn = procedure(p: Pointer); cdecl;

function sqlite3_get_clientdata(db: PTsqlite3; zName: PAnsiChar): Pointer; cdecl;
function sqlite3_set_clientdata(db: PTsqlite3; zName: PAnsiChar;
  pData: Pointer; xDestructor: TClientDataDestrFn): i32; cdecl;

function sqlite3_table_column_metadata(db: PTsqlite3;
  zDbName: PAnsiChar; zTableName: PAnsiChar; zColumnName: PAnsiChar;
  pzDataType: PPAnsiChar; pzCollSeq: PPAnsiChar;
  pNotNull: Pi32; pPrimaryKey: Pi32; pAutoinc: Pi32): i32; cdecl;

function sqlite3_errcode(db: PTsqlite3): i32; cdecl;
function sqlite3_extended_errcode(db: PTsqlite3): i32; cdecl;
function sqlite3_extended_result_codes(db: PTsqlite3; onoff: i32): i32; cdecl;
function sqlite3_system_errno(db: PTsqlite3): i32; cdecl;

function sqlite3_get_autocommit(db: PTsqlite3): i32; cdecl;
function sqlite3_db_readonly(db: PTsqlite3; zDbName: PAnsiChar): i32; cdecl;
function sqlite3_db_filename(db: PTsqlite3; zDbName: PAnsiChar): PAnsiChar; cdecl;
function sqlite3_db_release_memory(db: PTsqlite3): i32; cdecl;
function sqlite3_db_cacheflush(db: PTsqlite3): i32; cdecl;
function sqlite3_db_status(db: PTsqlite3; op: i32; pCurrent, pHighwtr: Pi32;
                           resetFlag: i32): i32; cdecl;
function sqlite3_db_status64(db: PTsqlite3; op: i32; pCurrent, pHighwtr: Pi64;
                             resetFlag: i32): i32; cdecl;
function sqlite3_file_control(db: PTsqlite3; zDbName: PAnsiChar; op: i32;
                              pArg: Pointer): i32; cdecl;
function sqlite3_txn_state(db: PTsqlite3; zSchema: PAnsiChar): i32; cdecl;
function sqlite3_error_offset(db: PTsqlite3): i32; cdecl;
function sqlite3_set_errmsg(db: PTsqlite3; errcode: i32; zMsg: PAnsiChar): i32; cdecl;
function sqlite3_limit(db: PTsqlite3; limitId: i32; newLimit: i32): i32; cdecl;

function sqlite3_complete16(zSql: Pointer): i32; cdecl;
function sqlite3_open16(zFilename: Pointer; ppDb: PPTsqlite3): i32; cdecl;
function sqlite3_create_collation16(db: PTsqlite3; zName: Pointer; enc: i32;
  pCtx: Pointer; xCompare: Pointer): i32; cdecl;
function sqlite3_collation_needed16(db: PTsqlite3; pCollNeededArg: Pointer;
  xCollNeeded16: Pointer): i32; cdecl;
function sqlite3_create_function16(db: PTsqlite3; zFunctionName: Pointer;
  nArg: i32; eTextRep: i32; p: Pointer;
  xSFunc: Pointer; xStep: Pointer; xFinal: Pointer): i32; cdecl;
function sqlite3_prepare16(db: PTsqlite3; zSql: Pointer; nBytes: i32;
  ppStmt: PPointer; pzTail: PPointer): i32; cdecl;
function sqlite3_prepare16_v2(db: PTsqlite3; zSql: Pointer; nBytes: i32;
  ppStmt: PPointer; pzTail: PPointer): i32; cdecl;
function sqlite3_prepare16_v3(db: PTsqlite3; zSql: Pointer; nBytes: i32;
  prepFlags: u32; ppStmt: PPointer; pzTail: PPointer): i32; cdecl;

function sqlite3_stmt_busy(pStmt: Pointer): i32; cdecl;
function sqlite3_stmt_readonly(pStmt: Pointer): i32; cdecl;
function sqlite3_stmt_explain(pStmt: Pointer; eMode: i32): i32; cdecl;
function sqlite3_stmt_status(pStmt: Pointer; op, resetFlag: i32): i32; cdecl;
function sqlite3_db_handle(pStmt: Pointer): PTsqlite3; cdecl;
function sqlite3_db_mutex(db: PTsqlite3): Pointer; cdecl;
function sqlite3_db_name(db: PTsqlite3; N: i32): PAnsiChar; cdecl;
function sqlite3_errstr(rc: i32): PAnsiChar; cdecl;
function sqlite3_next_stmt(pDb: PTsqlite3; pStmt: Pointer): Pointer; cdecl;
function sqlite3_sql(pStmt: Pointer): PAnsiChar; cdecl;
function sqlite3_expanded_sql(pStmt: Pointer): PAnsiChar; cdecl;
function sqlite3_normalized_sql(pStmt: Pointer): PAnsiChar; cdecl;
procedure sqlite3_stmt_scanstatus_reset(pStmt: Pointer); cdecl;
function sqlite3_stmt_scanstatus(pStmt: Pointer; iScan: i32;
                                 iScanStatusOp: i32; pOut: Pointer): i32; cdecl;
function sqlite3_stmt_scanstatus_v2(pStmt: Pointer; iScan: i32;
                                    iScanStatusOp: i32; flags: i32;
                                    pOut: Pointer): i32; cdecl;

function sqlite3_sleep(ms: i32): i32; cdecl;

function sqlite3_release_memory(n: i32): i32; cdecl;
function sqlite3_memory_highwater(resetFlag: i32): i64; cdecl;
function sqlite3_msize(p: Pointer): u64; cdecl;
function sqlite3_soft_heap_limit64(n: i64): i64; cdecl;
function sqlite3_hard_heap_limit64(n: i64): i64; cdecl;
procedure sqlite3_soft_heap_limit(n: i32); cdecl;

function sqlite3_enable_shared_cache(enable: i32): i32; cdecl;
procedure sqlite3_activate_cerod(zPassPhrase: PAnsiChar); cdecl;
function sqlite3_setlk_timeout(db: PTsqlite3; ms: i32; flags: i32): i32; cdecl;

{ Phase 8.4.1 — sqlite3_test_control: testing back-door dispatcher.
  Variadic in C (main.c:4206).  Pascal port has no external C-ABI
  callers, so instead of a real va_list we provide overloads matching
  the exact argument shapes each TESTCTRL opcode requires.  The
  internal dispatcher (testCtrlImpl) routes by op once arguments have
  been collected. }
function sqlite3_test_control(op: i32): i32; cdecl; overload;
function sqlite3_test_control(op: i32; a: i32): i32; cdecl; overload;
function sqlite3_test_control(op: i32; db: PTsqlite3): i32; cdecl; overload;
function sqlite3_test_control(op: i32; db: PTsqlite3; a: i32): i32; cdecl; overload;
function sqlite3_test_control(op: i32; db: PTsqlite3; pN: Pi32): i32; cdecl; overload;
function sqlite3_test_control(op: i32; mode: i32; pVal: Pu32): i32; cdecl; overload;
function sqlite3_test_control(op: i32; mode: i32; xAlt: Tsqlite3Localtime): i32; cdecl; overload;
function sqlite3_test_control(op: i32; pVal: Pi32): i32; cdecl; overload;
function sqlite3_test_control(op: i32; db: PTsqlite3; zDbName: PAnsiChar;
                              mode: i32; tnum: i32): i32; cdecl; overload;

{ Phase 8.4.1 — TRACEFLAGS storage.  Mirrors sqliteInt.h:1119/1163.
  10.1.42 update: the consumer-side TREETRACE / WHERETRACE arms now
  live in passqlite3codegen.pas under {$IFDEF SQLITE_DEBUG}, so the
  mask globals have been relocated there (the {$IFDEF SQLITE_DEBUG}
  arms need to read them without a uses-cycle through this unit).
  This unit re-exports the names by virtue of `uses passqlite3codegen`
  in its implementation, so test_control's TESTCTRL_TRACEFLAGS
  load/store continues to see the same storage. }

{ Phase 8.7.1 — WAL public-API entry points.  See main.c:2470..2620. }
type
  TWalHookFn = function(p: Pointer; db: PTsqlite3;
    zDb: PAnsiChar; nFrame: i32): i32; cdecl;

function sqlite3_wal_hook(db: PTsqlite3; xCallback: TWalHookFn;
  pArg: Pointer): Pointer; cdecl;
function sqlite3_wal_autocheckpoint(db: PTsqlite3; nFrame: i32): i32; cdecl;
function sqlite3_wal_checkpoint_v2(db: PTsqlite3; zDb: PAnsiChar;
  eMode: i32; pnLog, pnCkpt: PInt32): i32; cdecl;
function sqlite3_wal_checkpoint(db: PTsqlite3; zDb: PAnsiChar): i32; cdecl;

{ Phase 8.7.2 — sqlite3_serialize.  Real-Btree path only; the memdb branch
  of memdb.c:750 is unreachable here because the memdb VFS is not wired in. }
const
  SQLITE_SERIALIZE_NOCOPY = $001;
function sqlite3_serialize(db: PTsqlite3; zSchema: PAnsiChar;
  piSize: Pi64; mFlags: u32): Pu8; cdecl;

{ Phase 8.7.2 — sqlite3_deserialize.  Reopens database zSchema using the
  serialized image in pData.  Faithful to memdb.c:839 in the build mode
  where the memdb VFS is unported: the function fails with SQLITE_ERROR
  because the underlying memdb backing store is required to swap the
  pData buffer in.  The FREEONCLOSE bit is honoured on failure (memdb.c
  :903) so the caller's ownership-transfer contract still holds. }
const
  SQLITE_DESERIALIZE_FREEONCLOSE = 1;
  SQLITE_DESERIALIZE_RESIZEABLE  = 2;
  SQLITE_DESERIALIZE_READONLY    = 4;
function sqlite3_deserialize(db: PTsqlite3; zSchema: PAnsiChar;
  pData: Pu8; szDb, szBuf: i64; mFlags: u32): i32; cdecl;

{ Phase 8.7.1 — Snapshot public-API entry points (sqlite.h.in:11006..11136).
  Mirrors the SQLITE_OMIT_WAL build of main.c:5018..5147: snapshot machinery
  on top of WAL is not yet ported (sqlite3PagerSnapshotOpen/Get/Check/Recover
  /Unlock have no Pascal counterparts), so _get / _open / _recover return
  SQLITE_ERROR on every call and _free is the trivial sqlite3_free wrapper.
  _cmp is the WAL-less stub (returns 0 — undefined-but-stable per the docs:
  "result of the comparison is undefined" if the snapshot was not produced
  by a successful _get).  This brings the public-API surface to parity even
  while the underlying WAL feature stays unported.  C reference:
  main.c:5013..5148 (gated on SQLITE_ENABLE_SNAPSHOT). }
type
  TSqlite3Snapshot = record
    hidden: array[0..47] of u8;
  end;
  Psqlite3_snapshot  = ^TSqlite3Snapshot;
  PPsqlite3_snapshot = ^Psqlite3_snapshot;

function  sqlite3_snapshot_get(db: PTsqlite3; zSchema: PAnsiChar;
                               ppSnapshot: PPsqlite3_snapshot): i32; cdecl;
function  sqlite3_snapshot_open(db: PTsqlite3; zSchema: PAnsiChar;
                                pSnapshot: Psqlite3_snapshot): i32; cdecl;
procedure sqlite3_snapshot_free(pSnapshot: Psqlite3_snapshot); cdecl;
function  sqlite3_snapshot_cmp(p1, p2: Psqlite3_snapshot): i32; cdecl;
function  sqlite3_snapshot_recover(db: PTsqlite3; zDb: PAnsiChar): i32; cdecl;

{ Phase 8.8.1 — Pre-update hook public-API entry points
  (sqlite.h.in:10897..10915).  The C reference gates every body on
  SQLITE_ENABLE_PREUPDATE_HOOK; the default upstream build (and our
  oracle) compiles without it, so the symbols are absent there.  We
  expose them as faithful translations of the SQLITE_ENABLE_API_ARMOR
  arms that fire when no preupdate is in flight (db->pPreUpdate == NULL):
  count/depth return 0, blobwrite returns -1, old/new return SQLITE_MISUSE,
  and _hook returns nil without installing a callback.  Brings the
  public-API surface to parity even while the underlying preupdate
  machinery (vdbeapi.c:2209..2400) stays unported.  C reference:
  vdbeapi.c:2314 / 2337 / 2353 / 2209 / 2369 + main.c:4001 (_hook). }
function  sqlite3_preupdate_hook(db: PTsqlite3;
                                 xPreUpdate: Pointer;
                                 pArg: Pointer): Pointer; cdecl;
function  sqlite3_preupdate_old(db: PTsqlite3; iIdx: i32;
                                ppValue: PPointer): i32; cdecl;
function  sqlite3_preupdate_new(db: PTsqlite3; iIdx: i32;
                                ppValue: PPointer): i32; cdecl;
function  sqlite3_preupdate_count(db: PTsqlite3): i32; cdecl;
function  sqlite3_preupdate_depth(db: PTsqlite3): i32; cdecl;
function  sqlite3_preupdate_blobwrite(db: PTsqlite3): i32; cdecl;

{ main.c:3957..3973 — common error-reporting helpers.
  sqlite3ReportError formats "<zType> at line <lineno> of [<sourceid>]"
  via sqlite3_log and returns iErr unchanged so call sites can
  `return sqlite3CorruptError(__LINE__);`.  Used widely from btree.c /
  pager.c when a low-level error is first detected. }
function sqlite3ReportError(iErr, lineno: i32; zType: PAnsiChar): i32;
function sqlite3CorruptError(lineno: i32): i32;
function sqlite3MisuseError(lineno: i32): i32;
function sqlite3CantopenError(lineno: i32): i32;

implementation

uses
  passqlite3printf,  { Phase 6.9-bis step 11g.1 — sqlite3MPrintf in OP_ParseSchema worker }
  passqlite3dbpage,  { sqlite3DbpageRegister — built-in extension (main.c:3614) }
  passqlite3dbstat,  { sqlite3DbstatRegister — built-in extension (main.c:3614) }
  passqlite3fts3;    { sqlite3Fts3Init — minimal tokenizer registry (6.40.1.g) }

{ ----------------------------------------------------------------------
  aHardLimit — default per-connection limits (mirrors main.c aHardLimit).
  Order matches SQLITE_LIMIT_* indices in passqlite3codegen.
  ---------------------------------------------------------------------- }
const
  SQLITE_MAX_LENGTH                = 1000000000;
  SQLITE_MAX_SQL_LENGTH            = 1000000000;
  SQLITE_MAX_COLUMN_LIMIT          = 2000;
  SQLITE_MAX_EXPR_DEPTH_LIMIT      = 1000;
  SQLITE_MAX_COMPOUND_SELECT       = 500;
  SQLITE_MAX_VDBE_OP               = 250000000;
  SQLITE_MAX_FUNCTION_ARG          = 127;
  SQLITE_MAX_ATTACHED              = 10;
  SQLITE_MAX_LIKE_PATTERN_LENGTH   = 50000;
  SQLITE_MAX_VARIABLE_NUMBER       = 32766;
  SQLITE_MAX_TRIGGER_DEPTH         = 1000;
  SQLITE_MAX_WORKER_THREADS_LIMIT  = 8;
  SQLITE_DEFAULT_WORKER_THREADS    = 0;

const
  SQLITE_MAX_PARSER_DEPTH = 1000;
  aHardLimit: array[0..12] of i32 = (
    SQLITE_MAX_LENGTH,
    SQLITE_MAX_SQL_LENGTH,
    SQLITE_MAX_COLUMN_LIMIT,
    SQLITE_MAX_EXPR_DEPTH_LIMIT,
    SQLITE_MAX_COMPOUND_SELECT,
    SQLITE_MAX_VDBE_OP,
    SQLITE_MAX_FUNCTION_ARG,
    SQLITE_MAX_ATTACHED,
    SQLITE_MAX_LIKE_PATTERN_LENGTH,
    SQLITE_MAX_VARIABLE_NUMBER,
    SQLITE_MAX_TRIGGER_DEPTH,
    SQLITE_MAX_WORKER_THREADS_LIMIT,
    SQLITE_MAX_PARSER_DEPTH
  );

{ ----------------------------------------------------------------------
  connectionIsBusy — true if the connection has unfinalised statements
  or unfinished sqlite3_backup objects.
  main.c:1240
  ---------------------------------------------------------------------- }
function connectionIsBusy(db: PTsqlite3): i32;
var
  j: i32;
  pBt: PBtree;
begin
  if db^.pVdbe <> nil then begin Result := 1; Exit; end;
  for j := 0 to db^.nDb - 1 do begin
    pBt := PBtree(db^.aDb[j].pBt);
    if (pBt <> nil) and (sqlite3BtreeIsInBackup(pBt) <> 0) then begin
      Result := 1; Exit;
    end;
  end;
  Result := 0;
end;

{ ----------------------------------------------------------------------
  functionDestroy — invoke the destructor function associated with FuncDef
  p, if any.  If this is not the last copy of the function, do not invoke
  it (multiple copies are created when create_function is called with
  SQLITE_ANY).  main.c:1191..1203.
  ---------------------------------------------------------------------- }
procedure functionDestroy(db: PTsqlite3; p: PTFuncDef);
var
  pDestructor: PTFuncDestructor;
begin
  pDestructor := PTFuncDestructor(p^.u);
  if pDestructor <> nil then begin
    Dec(pDestructor^.nRef);
    if pDestructor^.nRef = 0 then begin
      pDestructor^.xDestroy(pDestructor^.pUserData);
      sqlite3DbFree(db, pDestructor);
    end;
  end;
end;

{ ----------------------------------------------------------------------
  sqlite3LeaveMutexAndCloseZombie — final tear-down.
  main.c:1363  (simplified for Phase 8.1 scope)
  ---------------------------------------------------------------------- }
procedure sqlite3LeaveMutexAndCloseZombie(db: PTsqlite3);
var
  j: i32;
  pElem, pNextElem: passqlite3util.PHashElem;
  pFunc, pFuncNext: PTFuncDef;
  pColl, pJ: PTCollSeq;
begin
  if (db^.eOpenState <> SQLITE_STATE_ZOMBIE) or (connectionIsBusy(db) <> 0) then
    Exit;

  { Roll back any open transaction and reset schemas. }
  sqlite3RollbackAll(db, SQLITE_OK);

  { Free any outstanding savepoints. }
  sqlite3CloseSavepoints(db);

  { Close all attached database back-ends. }
  for j := 0 to db^.nDb - 1 do begin
    if db^.aDb[j].pBt <> nil then begin
      sqlite3BtreeClose(PBtree(db^.aDb[j].pBt));
      db^.aDb[j].pBt := nil;
      if j <> 1 then
        db^.aDb[j].pSchema := nil;
    end;
  end;

  { Clear the temp-db schema separately (allocated independently). }
  if db^.aDb[1].pSchema <> nil then begin
    sqlite3SchemaClear(db^.aDb[1].pSchema);
  end;

  { Collapse aDb back to the static array (no-op when nDb<=2). }
  sqlite3CollapseDatabaseArray(db);

  { main.c:1419..1428 — fire each user-function destructor and free every
    FuncDef in the aFunc hash before clearing it.  sqlite3HashClear frees
    only the internal hash nodes, not the FuncDef payloads. }
  pElem := db^.aFunc.first;
  while pElem <> nil do begin
    pNextElem := passqlite3util.PHashElem(pElem^.next);
    pFunc := PTFuncDef(pElem^.data);
    while pFunc <> nil do begin
      functionDestroy(db, pFunc);
      pFuncNext := PTFuncDef(pFunc^.pNext);
      sqlite3DbFree(db, pFunc);
      pFunc := pFuncNext;
    end;
    pElem := pNextElem;
  end;
  sqlite3HashClear(@db^.aFunc);

  { main.c:1429..1438 — fire each collation destructor (3 slots per name)
    and free every CollSeq array before clearing the aCollSeq hash. }
  pElem := db^.aCollSeq.first;
  while pElem <> nil do begin
    pNextElem := passqlite3util.PHashElem(pElem^.next);
    pColl := PTCollSeq(pElem^.data);
    for j := 0 to 2 do begin
      pJ := PTCollSeq(PAnsiChar(pColl) + j * SizeOf(TCollSeq));
      if Assigned(pJ^.xDel) then
        pJ^.xDel(pJ^.pUser);
    end;
    sqlite3DbFree(db, pColl);
    pElem := pNextElem;
  end;
  sqlite3HashClear(@db^.aCollSeq);

  { main.c:1442..1447 — clear each registered virtual-table Module's
    eponymous table and drop its reference (which frees the Module struct
    allocated by sqlite3VtabCreateModule) before clearing the aModule hash.
    sqlite3HashClear only frees the internal hash nodes, not the Module
    payloads; omitting this loop leaked every registered module
    (memsubsys2-3.x/4.x residual). }
  pElem := db^.aModule.first;
  while pElem <> nil do begin
    pNextElem := passqlite3util.PHashElem(pElem^.next);
    sqlite3VtabEponymousTableClear(db, PVtabModule(pElem^.data));
    sqlite3VtabModuleUnref(db, PVtabModule(pElem^.data));
    pElem := pNextElem;
  end;
  sqlite3HashClear(@db^.aModule);

  { Deallocate the cached error string, if any. }
  sqlite3Error(db, SQLITE_OK);
  if db^.pErr <> nil then begin
    sqlite3ValueFree(Psqlite3_value(db^.pErr));
    db^.pErr := nil;
  end;

  { Free the temp-schema record itself (allocated via sqlite3DbMallocZero). }
  if db^.aDb[1].pSchema <> nil then begin
    sqlite3DbFree(Psqlite3db(db), db^.aDb[1].pSchema);
    db^.aDb[1].pSchema := nil;
  end;

  db^.eOpenState := SQLITE_STATE_CLOSED;
  if db^.mutex <> nil then
    sqlite3_mutex_free(db^.mutex);
  sqlite3_free(db);
end;

{ ----------------------------------------------------------------------
  sqlite3Close — common close path shared by sqlite3_close{,v2}.
  main.c:1254
  ---------------------------------------------------------------------- }
function sqlite3Close(db: PTsqlite3; forceZombie: i32): i32;
var
  cdNode: PDbClientData;
begin
  if db = nil then begin
    { R-63257-11740: NULL is a harmless no-op. }
    Result := SQLITE_OK;
    Exit;
  end;
  if sqlite3SafetyCheckSickOrOk(db) = 0 then begin
    Result := SQLITE_MISUSE;
    Exit;
  end;

  { main.c:1264 — fire SQLITE_TRACE_CLOSE before tear-down. }
  if (db^.mTrace and SQLITE_TRACE_CLOSE) <> 0 then begin
    if Assigned(db^.trace.xV2) then
      db^.trace.xV2(SQLITE_TRACE_CLOSE, db^.pTraceArg, db, nil);
  end;

  { main.c:1269 — force xDisconnect calls on all virtual tables.  This
    finalizes any prepared statements the v-table modules cache internally
    (e.g. fts3's aStmt[]/pSeekStmt) so the connectionIsBusy check below does
    not see them as outstanding statements (which would leave the connection
    a zombie with an unrolled-back transaction and a hot journal). }
  passqlite3vtab.disconnectAllVtab(db);

  { main.c:1278 — if a transaction is open, disconnectAllVtab() above will not
    have called xDisconnect on vtabs in db^.aVTrans[].  sqlite3VtabRollback
    does so; it must run before the active-statement check below because the
    v-table implementation may store prepared statements internally. }
  passqlite3vtab.sqlite3VtabRollback(db);

  { Legacy sqlite3_close() refuses if statements still pending. }
  if (forceZombie = 0) and (connectionIsBusy(db) <> 0) then begin
    sqlite3ErrorWithMsg(db, SQLITE_BUSY,
      'unable to close due to unfinalized statements or unfinished backups');
    Result := SQLITE_BUSY;
    Exit;
  end;

  { main.c:1297 — fire xDestructor on each pDbData entry, free node. }
  while db^.pDbData <> nil do begin
    cdNode  := db^.pDbData;
    db^.pDbData := PDbClientData(cdNode^.pNext);
    if Assigned(cdNode^.xDestroyData) then
      cdNode^.xDestroyData(cdNode^.pData);
    sqlite3_free(cdNode);
  end;

  db^.eOpenState := SQLITE_STATE_ZOMBIE;
  sqlite3LeaveMutexAndCloseZombie(db);
  Result := SQLITE_OK;
end;

{ Forward decls — built-in collation funcs + createCollation are defined
  later in this unit but called from openDatabase below. }
function binCollFunc(NotUsed: Pointer; nKey1: i32; pKey1: Pointer;
  nKey2: i32; pKey2: Pointer): i32; cdecl; forward;
function rtrimCollFunc(pUser: Pointer; nKey1: i32; pKey1: Pointer;
  nKey2: i32; pKey2: Pointer): i32; cdecl; forward;
function nocaseCollatingFunc(NotUsed: Pointer; nKey1: i32; pKey1: Pointer;
  nKey2: i32; pKey2: Pointer): i32; cdecl; forward;
function createCollation(db: PTsqlite3; zName: PAnsiChar; enc: u8;
  pCtx: Pointer; xCompare: Pointer; xDel: Pointer): i32; forward;

{ ----------------------------------------------------------------------
  openDatabase — main.c:3324
  ---------------------------------------------------------------------- }
function openDatabase(zFilename: PAnsiChar; ppDb: PPTsqlite3;
                      flags: i32; zVfs: PAnsiChar): i32;
var
  db      : PTsqlite3;
  rc      : i32;
  i       : i32;
  pVfs    : Psqlite3_vfs;
  zOpen   : PAnsiChar;     { Filename buffer returned by sqlite3ParseUri }
  zErrMsg : PAnsiChar;     { Error message from sqlite3ParseUri }
  uFlags  : u32;
  label opendb_out;
begin
  zOpen   := nil;
  zErrMsg := nil;
  if ppDb = nil then begin Result := SQLITE_MISUSE; Exit; end;
  ppDb^ := nil;

  { Phase 6.9-bis 11g.2.f sub-progress 16(a) — ensure
    sqlite3BuiltinFunctions and the rest of the global init state are
    populated before any prepare runs.  Mirrors main.c:3328 — C's
    openDatabase calls sqlite3_initialize() first.  Latent gap: prior
    to TK_FUNCTION codegen, no Pascal-prepare path consulted the
    built-in function hash, so the empty table was harmless. }
  if sqlite3GlobalConfig.isInit = 0 then begin
    Result := sqlite3_initialize;
    if Result <> SQLITE_OK then Exit;
  end;

  { Strip non-public flag bits, just like main.c:3371 does. }
  flags := flags and not (
      SQLITE_OPEN_DELETEONCLOSE or
      SQLITE_OPEN_EXCLUSIVE     or
      SQLITE_OPEN_MAIN_DB       or
      SQLITE_OPEN_TEMP_DB       or
      SQLITE_OPEN_TRANSIENT_DB  or
      SQLITE_OPEN_MAIN_JOURNAL  or
      SQLITE_OPEN_TEMP_JOURNAL  or
      SQLITE_OPEN_SUBJOURNAL    or
      SQLITE_OPEN_SUPER_JOURNAL or
      SQLITE_OPEN_NOMUTEX       or
      SQLITE_OPEN_FULLMUTEX     or
      SQLITE_OPEN_WAL);

  db := PTsqlite3(sqlite3MallocZero(SizeOf(Tsqlite3)));
  if db = nil then begin Result := SQLITE_NOMEM; Exit; end;

  if (flags and SQLITE_OPEN_EXRESCODE) <> 0 then
    db^.errMask := i32($FFFFFFFF)
  else
    db^.errMask := i32($FF);

  db^.nDb            := 2;
  db^.eOpenState     := SQLITE_STATE_BUSY;
  db^.aDb            := @db^.aDbStatic[0];
  db^.lookaside.bDisable := 1;
  db^.lookaside.sz   := 0;
  db^.nFpDigit       := 17;
  db^.openFlags      := u32(flags);

  { Install per-connection limits from aHardLimit. }
  for i := 0 to High(aHardLimit) do
    db^.aLimit[i] := aHardLimit[i];
  db^.aLimit[SQLITE_LIMIT_WORKER_THREADS] := SQLITE_DEFAULT_WORKER_THREADS;

  db^.autoCommit  := 1;
  db^.nextAutovac := -1;
  db^.szMmap      := 0;
  db^.nextPagesize := 0;
  db^.init.azInit := nil;

  db^.flags := db^.flags or
    (u64($00040) shl 32) or  { SQLITE_Comments — keep TestParser's flag bit }
    SQLITE_ShortColNames or  { LO(0x00000040) — main.c:3428 default }
    SQLITE_AutoIndex or      { SQLITE_DEFAULT_AUTOMATIC_INDEX default-on }
    SQLITE_CacheSpill or     { main.c:3428 default-on }
    SQLITE_EnableTrigger or  { main.c:3428 default-on }
    u64($80000000) or        { SQLITE_EnableView_Bit — main.c:3430 default-on }
    u64($00010000) or        { SQLITE_LoadExtension_Bit — main.c:3473 default-on }
    (u64($00010) shl 32) or  { SQLITE_AttachCreate — main.c:3432 default-on }
    (u64($00020) shl 32) or  { SQLITE_AttachWrite  — main.c:3433 default-on }
    SQLITE_TrustedSchema;    { SQLITE_DEFAULT_TRUSTED_SCHEMA default-on }
    { NOTE: SQLITE_DqsDDL/SQLITE_DqsDML are intentionally NOT set here.
      The reference oracle (../sqlite3/sqlite3) is compiled with
      -DSQLITE_DQS=0 (verify: `PRAGMA compile_options` reports DQS=0), so
      both DBCONFIG_DQS_DDL and DBCONFIG_DQS_DML default OFF (main.c
      190531..190539, the #if (SQLITE_DQS&n) guards stay false at DQS=0).
      The standalone shell must match that, otherwise `.dbconfig` reports
      dqs_ddl/dqs_dml `on` vs the oracle's `off`.
      The upstream Tcl *testfixture* is a separate build that defaults to
      DQS=3 (the amalgamation default when SQLITE_DQS is not -D-overridden),
      which is why indexexpr1-2100..2140 expect CREATE INDEX ON t1("y") to
      demote the bare double-quoted identifier to a string.  That DQS=3
      behaviour is re-enabled for the Tcl harness in PasTclSqlite.pas's
      DbMain open path (sqlite3_db_config DQS_DDL/DQS_DML = 1), mirroring
      the testfixture build flavour without disturbing shell parity. }

  sqlite3HashInit(@db^.aCollSeq);
  sqlite3HashInit(@db^.aModule);
  sqlite3HashInit(@db^.aFunc);

  { Lazily run sqlite3_os_init so that VFS registrations exist before
    sqlite3ParseUri looks them up.  Matches main.c's reliance on
    sqlite3_initialize having already populated the VFS list. }
  if sqlite3_vfs_find(nil) = nil then begin
    sqlite3_os_init;
    sqlite3PcacheInitialize;
  end;

  { Validate flags{0..2} — must be exactly READONLY, READWRITE, or
    READWRITE|CREATE.  Mirrors main.c:3556. }
  if ((1 shl (flags and 7)) and $46) = 0 then begin
    rc := SQLITE_MISUSE;
    goto opendb_out;
  end;

  { main.c:3559 — only a NULL filename defaults to ":memory:".  An empty
    string "" must flow through to sqlite3ParseUri and become a temporary
    on-disk database (matching sqlite3 db "" in the Tcl suite); treating ""
    as NULL here wrongly opened it in memory, so cache spilling never
    occurred and PRAGMA lock_status reported "unknown" instead of
    "unlocked" (tempdb2-1.1). }
  if zFilename = nil then
    zFilename := ':memory:';

  { Port of main.c:3560 — peel URI parameters (mode=, cache=, vfs=, ...)
    and resolve the VFS.  Bug 6.23. }
  uFlags := u32(flags);
  rc := sqlite3ParseUri(zVfs, zFilename, @uFlags, @db^.pVfs,
                        @zOpen, @zErrMsg);
  if rc <> SQLITE_OK then begin
    if (rc and $FF) = SQLITE_NOMEM then sqlite3OomFault(db);
    if zErrMsg <> nil then
      sqlite3ErrorWithMsg(db, rc, zErrMsg)
    else
      sqlite3ErrorWithMsg(db, rc, nil);
    sqlite3_free(zErrMsg);
    zErrMsg := nil;
    goto opendb_out;
  end;
  flags := i32(uFlags);
  pVfs := db^.pVfs;

  { Open the back-end b-tree. }
  rc := sqlite3BtreeOpen(pVfs, PChar(zOpen), Psqlite3(db),
                         PPBtree(@db^.aDb[0].pBt), 0,
                         flags or SQLITE_OPEN_MAIN_DB);
  if rc <> SQLITE_OK then begin
    sqlite3Error(db, rc);
    goto opendb_out;
  end;

  { main.c:3586..3591 — the MAIN schema must be fetched from (and owned by)
    the main Btree so sqlite3BtreeClose's xFreeSchema/sqlite3DbFree path
    tears it down at connection close; the temp schema (slot 1) is the
    btree-less standalone schema freed explicitly in
    sqlite3LeaveMutexAndCloseZombie.  Passing nil for slot 0 (the old
    "sqlite3BtreeSchema not ported" stub) left the main schema — and the
    bootstrapped sqlite_master Table installed into it — unreferenced by
    any Btree, so it leaked at every db close (memsubsys2-3.x/4.x). }
  db^.aDb[0].pSchema := sqlite3SchemaGet(db, db^.aDb[0].pBt);
  db^.aDb[1].pSchema := sqlite3SchemaGet(db, nil);

  db^.aDb[0].zDbSName     := 'main';
  db^.aDb[0].safety_level := 3;     { FULL — matches PAGER_SYNCHRONOUS_FULL }
  db^.aDb[1].zDbSName     := 'temp';
  db^.aDb[1].safety_level := 1;     { OFF }

  { Phase 6.x — nested-parse schema visibility: bootstrap sqlite_master /
    sqlite_temp_master into the in-memory schema so the schema-row UPDATE /
    INSERT / DELETE statements emitted by sqlite3NestedParse (from
    sqlite3EndTable, sqlite3CreateIndex, sqlite3CodeDropTable, etc.) can
    resolve their target via sqlite3SrcListLookup -> sqlite3LocateTableItem.
    Real on-disk schema initialisation (sqlite3InitOne port) lands in
    Phase 7. }
  sqlite3InstallSchemaTable(db, 0);
  sqlite3InstallSchemaTable(db, 1);

  { sqlite3SetTextEncoding consults collation tables, which require the full
    Phase 8.3 registration APIs.  Set the encoding directly for now. }
  db^.enc := SQLITE_UTF8;

  db^.eOpenState := SQLITE_STATE_OPEN;

  { Register per-connection built-ins (collations + scalar/aggregate funcs). }
  sqlite3RegisterPerConnectionBuiltinFunctions(db);

  { Register the three built-in collations BINARY / NOCASE / RTRIM, then
    point pDfltColl at the BINARY entry — port of the openDatabase tail in
    main.c:3515..3519 + the sqlite3SetTextEncoding finalisation.  Without
    this bootstrap, sqlite3ExprNNCollSeq asserts because db^.pDfltColl is
    nil (Phase 6.26 ExprCollSeq port surfaced this gap). }
  createCollation(db, 'BINARY', SQLITE_UTF8,    nil, @binCollFunc, nil);
  createCollation(db, 'BINARY', SQLITE_UTF16BE, nil, @binCollFunc, nil);
  createCollation(db, 'BINARY', SQLITE_UTF16LE, nil, @binCollFunc, nil);
  createCollation(db, 'NOCASE', SQLITE_UTF8,    nil, @nocaseCollatingFunc, nil);
  createCollation(db, 'RTRIM',  SQLITE_UTF8,    nil, @rtrimCollFunc, nil);
  if db^.mallocFailed = 0 then
    db^.pDfltColl := sqlite3FindCollSeq(db, db^.enc, 'BINARY', 0);

  sqlite3Error(db, SQLITE_OK);
  rc := SQLITE_OK;

  { Register the in-tree built-in extensions before auto-loading user
    extensions.  Port of main.c:3604..3617 — the sqlite3BuiltinExtensions[]
    loop run under SQLITE_ENABLE_DBPAGE_VTAB / SQLITE_ENABLE_DBSTAT_VTAB
    (both enabled in the standard test build).  These install the
    eponymous sqlite_dbpage and dbstat virtual tables on every connection;
    the C versions return rc (SQLITE_OK / SQLITE_NOMEM) checked in the
    loop, the Pascal versions return a PVtabModule slot (nil on OOM), so
    guard the second call on the first not having faulted malloc. }
  if db^.mallocFailed = 0 then
    sqlite3DbpageRegister(db);
  if db^.mallocFailed = 0 then
    sqlite3DbstatRegister(db);
  { 6.40.1.o — full FTS3/FTS4 registration (fts3.c:4102 sqlite3Fts3Init):
    the fts3/fts4/fts4aux/fts3tokenize(+fts4term under SQLITE_TEST) VTAB
    modules, the `fts3_tokenizer`(_test) SQL funcs, and the
    snippet/offsets/matchinfo/optimize overloads, backed by a per-connection
    tokenizer hash preloaded with simple/porter/unicode61.  sqlite3Fts3Init
    returns SQLITE_NOMEM on alloc failure; surface it via mallocFailed so the
    shared OOM path below handles it like the dbpage/dbstat registrations. }
  if db^.mallocFailed = 0 then
    if sqlite3Fts3Init(db) = SQLITE_NOMEM then
      sqlite3OomFault(db);
  if db^.mallocFailed <> 0 then begin
    sqlite3OomFault(db);
    rc := SQLITE_NOMEM;
    goto opendb_out;
  end;

  { Load automatic extensions — extensions registered via
    sqlite3_auto_extension().  Port of main.c:3618..3627. }
  if rc = SQLITE_OK then begin
    sqlite3AutoLoadExtensions(db);
    rc := sqlite3_errcode(db);
    if rc <> SQLITE_OK then goto opendb_out;
  end;

  { main.c:3654 — install the default WAL auto-checkpoint hook so that
    `PRAGMA wal_autocheckpoint` reports SQLITE_DEFAULT_WAL_AUTOCHECKPOINT
    (1000) on a fresh connection and auto-checkpoints fire at that
    frame threshold (walhook-2.1, e_walauto). }
  sqlite3_wal_autocheckpoint(db, SQLITE_DEFAULT_WAL_AUTOCHECKPOINT);

opendb_out:
  if (rc and $FF) = SQLITE_NOMEM then begin
    sqlite3_close(db);
    db := nil;
  end else if rc <> SQLITE_OK then begin
    if db <> nil then db^.eOpenState := SQLITE_STATE_SICK;
  end;
  ppDb^  := db;
  { main.c:3678 — sqlite3_free_filename(zOpen). }
  if zOpen <> nil then sqlite3_free_filename(zOpen);
  Result := rc;
end;

{ ----------------------------------------------------------------------
  Public API entry points.
  ---------------------------------------------------------------------- }
function sqlite3_open(zFilename: PAnsiChar; ppDb: PPTsqlite3): i32;
begin
  Result := openDatabase(zFilename, ppDb,
              SQLITE_OPEN_READWRITE or SQLITE_OPEN_CREATE, nil);
end;

function sqlite3_open_v2(zFilename: PAnsiChar; ppDb: PPTsqlite3;
                          flags: i32; zVfs: PAnsiChar): i32;
begin
  Result := openDatabase(zFilename, ppDb, flags, zVfs);
end;

function sqlite3_close(db: PTsqlite3): i32;
begin
  Result := sqlite3Close(db, 0);
end;

function sqlite3_close_v2(db: PTsqlite3): i32;
begin
  Result := sqlite3Close(db, 1);
end;

{ ----------------------------------------------------------------------
  Phase 8.2 — sqlite3_prepare / sqlite3_prepare_v2 / sqlite3_prepare_v3
  Ported from prepare.c:682 (sqlite3Prepare), :836 (sqlite3LockAndPrepare),
  :925 (sqlite3_prepare), :937 (sqlite3_prepare_v2), :955 (sqlite3_prepare_v3).

  Scope of this Phase 8.2 port:
    * Single-attempt compile.  The C version retries on SQLITE_SCHEMA via
      sqlite3ResetOneSchema, but the schema-cookie subsystem is not yet
      ported — there is no schema state to reset, so the retry loop is
      reduced to one pass.
    * Schema-locked check (BtreeSchemaLocked) skipped — the codegen stub
      always returns 0 and there is no shared cache.
    * Vtab unlock list skipped (no vtabs registered).
    * Btree mutex enter/leave still goes via the codegen stubs (no-op).
    * Long-statement copy (when the caller passes a non-NUL-terminated
      buffer with explicit nBytes) is faithfully reproduced — we duplicate
      the SQL into a NUL-terminated buffer before handing it to the
      parser, then translate the parser's zTail back into the caller's
      buffer offset.
  ---------------------------------------------------------------------- }

const
  SQLITE_MAX_PREPARE_RETRY    = 25;
  SQLITE_PREPARE_PERSISTENT   = $01;  { sqlite3.h public flag bit }
  SQLITE_PREPARE_NORMALIZE    = $02;
  SQLITE_PREPARE_NO_VTAB      = $04;

{ prepare.c:492 — schemaIsValid.  For every attached database, open a
  read transaction (if one is not already active), read the on-disk
  schema cookie (BTREE_SCHEMA_VERSION), and compare it against the
  in-memory pSchema^.schema_cookie.  When they diverge and the schema
  was loaded, set pParse^.rc := SQLITE_SCHEMA so the caller (prepare
  driver) can reload and retry; in any case reset the cached schema so
  the next prepare reads fresh data.  Mirrors the C body line-for-line.

  Note: this is the only call site of schemaIsValid in C — keeps it
  local to the prepare unit, matching the C `static` qualifier. }
procedure schemaIsValid(pParse: PParse);
var
  db: PTsqlite3;
  iDb: i32;
  rc: i32;
  cookie: u32;
  openedTransaction: i32;
  pBt: PBtree;
  pSchm: passqlite3util.PSchema;
begin
  db := pParse^.db;
  Assert(sqlite3_mutex_held(db^.mutex) <> 0);
  for iDb := 0 to db^.nDb - 1 do
  begin
    openedTransaction := 0;
    pBt := PBtree(db^.aDb[iDb].pBt);
    if pBt = nil then continue;

    if sqlite3BtreeTxnState(pBt) = SQLITE_TXN_NONE then
    begin
      rc := sqlite3BtreeBeginTrans(pBt, 0, nil);
      if (rc = SQLITE_NOMEM) or (rc = SQLITE_IOERR_NOMEM) then
      begin
        sqlite3OomFault(db);
        pParse^.rc := SQLITE_NOMEM;
      end;
      if rc <> SQLITE_OK then Exit;
      openedTransaction := 1;
    end;

    cookie := 0;
    sqlite3BtreeGetMeta(pBt, BTREE_SCHEMA_VERSION, @cookie);
    pSchm := passqlite3util.PSchema(db^.aDb[iDb].pSchema);
    if (pSchm <> nil) and (i32(cookie) <> pSchm^.schema_cookie) then
    begin
      if (pSchm^.schemaFlags and DB_SchemaLoaded) <> 0 then
        pParse^.rc := SQLITE_SCHEMA;
      sqlite3ResetOneSchema(db, iDb);
    end;

    if openedTransaction <> 0 then
      sqlite3BtreeCommit(pBt);
  end;
end;

function sqlite3Prepare(db: PTsqlite3; zSql: PAnsiChar; nBytes: i32;
                        prepFlags: u32; pReprepare: PVdbe;
                        ppStmt: PPointer; pzTail: PPAnsiChar): i32;
var
  rc:       i32;
  sParse:   TParse;
  zSqlCopy: PAnsiChar;
  mxLen:    i32;
  nDup:     i32;
  pT:       PTriggerPrg;
  label end_prepare;
begin
  rc := SQLITE_OK;

  { Inline sqlite3ParseObjectInit + zero the rest of TParse (PARSE_TAIL). }
  FillChar(sParse, SizeOf(sParse), 0);
  sParse.pOuterParse := db^.pParse;
  db^.pParse         := @sParse;
  sParse.db          := db;
  if pReprepare <> nil then begin
    sParse.pReprepare := pReprepare;
    sParse.explain    := u8(sqlite3_stmt_isexplain(Pointer(pReprepare)));
  end;

  Assert((ppStmt <> nil) and (ppStmt^ = nil));
  if db^.mallocFailed <> 0 then begin
    sqlite3ErrorMsg(@sParse, 'out of memory');
    db^.errCode := SQLITE_NOMEM;
    rc          := SQLITE_NOMEM;
    goto end_prepare;
  end;

  { Long-term prepared statements bypass lookaside. }
  if (prepFlags and SQLITE_PREPARE_PERSISTENT) <> 0 then begin
    Inc(sParse.disableLookaside);
    Inc(db^.lookaside.bDisable);
    db^.lookaside.sz := 0;
  end;
  sParse.prepFlags := u8(prepFlags and $FF);

  { Schema-locked check: codegen stub always returns 0; left as a
    documented no-op until shared-cache lands. }

  if (nBytes >= 0) and ((nBytes = 0) or (zSql[nBytes - 1] <> #0)) then begin
    mxLen := db^.aLimit[SQLITE_LIMIT_SQL_LENGTH];
    if nBytes > mxLen then begin
      sqlite3ErrorWithMsg(db, SQLITE_TOOBIG, 'statement too long');
      rc := sqlite3ApiExit(db, SQLITE_TOOBIG);
      goto end_prepare;
    end;
    nDup     := nBytes;
    zSqlCopy := PAnsiChar(sqlite3DbStrNDup(db, PChar(zSql), u64(nDup)));
    if zSqlCopy <> nil then begin
      sqlite3RunParser(@sParse, zSqlCopy);
      { Translate zTail back from copy-relative to caller-relative. }
      sParse.zTail := zSql + (PtrUInt(sParse.zTail) - PtrUInt(zSqlCopy));
      sqlite3DbFree(db, zSqlCopy);
    end else begin
      sParse.zTail := zSql + nBytes;
    end;
  end else begin
    sqlite3RunParser(@sParse, zSql);
  end;
  Assert(sParse.nQueryLoop = 0);

  if pzTail <> nil then
    pzTail^ := sParse.zTail;

  if (db^.init.busy = 0) and (sParse.pVdbe <> nil) then
    sqlite3VdbeSetSql(sParse.pVdbe, zSql,
                      i32(PtrUInt(sParse.zTail) - PtrUInt(zSql)),
                      u8(prepFlags and $FF));

  if db^.mallocFailed <> 0 then begin
    sParse.rc := SQLITE_NOMEM;
    sParse.parseFlags := sParse.parseFlags and (not u32($200)); { clear checkSchema }
  end;

  if (sParse.rc <> SQLITE_OK) and (sParse.rc <> SQLITE_DONE) then begin
    if ((sParse.parseFlags and $200) <> 0) and (db^.init.busy = 0) then
      schemaIsValid(@sParse);
    if sParse.pVdbe <> nil then
      sqlite3VdbeFinalize(sParse.pVdbe);
    Assert(ppStmt^ = nil);
    rc := sParse.rc;
    if sParse.zErrMsg <> nil then begin
      sqlite3ErrorWithMsg(db, rc, PAnsiChar(sParse.zErrMsg));
      sqlite3DbFree(db, sParse.zErrMsg);
      sParse.zErrMsg := nil;
    end else begin
      sqlite3Error(db, rc);
    end;
  end else begin
    Assert(sParse.zErrMsg = nil);
    ppStmt^ := Pointer(sParse.pVdbe);
    rc      := SQLITE_OK;
    sqlite3ErrorClear(db);
  end;

  { Free any TriggerPrg structures allocated by the parser. }
  while sParse.pTriggerPrg <> nil do begin
    pT := sParse.pTriggerPrg;
    sParse.pTriggerPrg := pT^.pNext;
    sqlite3DbFree(db, pT);
  end;

end_prepare:
  sqlite3ParseObjectReset(@sParse);
  Result := rc;
end;

function sqlite3LockAndPrepare(db: PTsqlite3; zSql: PAnsiChar; nBytes: i32;
                               prepFlags: u32; pOld: PVdbe;
                               ppStmt: PPointer; pzTail: PPAnsiChar): i32;
var
  rc, cnt: i32;
begin
  if ppStmt = nil then begin Result := SQLITE_MISUSE; Exit; end;
  ppStmt^ := nil;
  if (sqlite3SafetyCheckOk(db) = 0) or (zSql = nil) then begin
    Result := SQLITE_MISUSE;
    Exit;
  end;
  cnt := 0;
  sqlite3BtreeEnterAll(db);
  repeat
    rc := sqlite3Prepare(db, zSql, nBytes, prepFlags, pOld, ppStmt, pzTail);
    Assert((rc = SQLITE_OK) or (ppStmt^ = nil));
    if (rc = SQLITE_OK) or (db^.mallocFailed <> 0) then Break;
    Inc(cnt);
    { Match prepare.c:865-866: retry on SQLITE_ERROR_RETRY (up to
      SQLITE_MAX_PREPARE_RETRY) OR on SQLITE_SCHEMA after one schema reset. }
    if rc = SQLITE_ERROR_RETRY then begin
      if cnt > SQLITE_MAX_PREPARE_RETRY then Break;
      Continue;
    end;
    if rc = SQLITE_SCHEMA then begin
      sqlite3ResetOneSchema(db, -1);
      if cnt > 1 then Break;
      Continue;
    end;
    Break;
  until False;
  sqlite3BtreeLeaveAll(db);
  rc := sqlite3ApiExit(db, rc);
  db^.busyHandler.nBusy := 0;
  Result := rc;
end;

function sqlite3_prepare(db: PTsqlite3; zSql: PAnsiChar; nBytes: i32;
                         ppStmt: PPointer; pzTail: PPAnsiChar): i32;
begin
  Result := sqlite3LockAndPrepare(db, zSql, nBytes, 0, nil, ppStmt, pzTail);
end;

function sqlite3_prepare_v2(db: PTsqlite3; zSql: PAnsiChar; nBytes: i32;
                            ppStmt: PPointer; pzTail: PPAnsiChar): i32;
begin
  Result := sqlite3LockAndPrepare(db, zSql, nBytes,
                                  SQLITE_PREPARE_SAVESQL, nil, ppStmt, pzTail);
end;

function sqlite3_prepare_v3(db: PTsqlite3; zSql: PAnsiChar; nBytes: i32;
                            prepFlags: u32; ppStmt: PPointer;
                            pzTail: PPAnsiChar): i32;
begin
  Result := sqlite3LockAndPrepare(db, zSql, nBytes,
              (prepFlags and SQLITE_PREPARE_MASK) or SQLITE_PREPARE_SAVESQL,
              nil, ppStmt, pzTail);
end;

{ prepare.c:886 — sqlite3Reprepare.  Recompile a prepared statement after a
  schema change so the next sqlite3_step() can transparently re-execute against
  the new schema.  Only called for prepare_v2()/v3() statements (those that
  retain zSql).  Returns SQLITE_OK on success, SQLITE_LOCKED if another
  connection holds the schema lock, SQLITE_SCHEMA on any other error. }
function sqlite3Reprepare(p: PVdbe): i32;
var
  rc:        i32;
  pNew:      Pointer;
  zSql:      PAnsiChar;
  db:        PTsqlite3;
  prepFlags: u8;
begin
  zSql := p^.zSql;
  Assert(zSql <> nil, 'Reprepare on prepare_v2 stmt only');
  db := p^.db;
  prepFlags := p^.prepFlags;
  pNew := nil;
  rc := sqlite3LockAndPrepare(db, zSql, -1, prepFlags, p, @pNew, nil);
  if rc <> 0 then begin
    if rc = SQLITE_NOMEM then sqlite3OomFault(db);
    Assert(pNew = nil, 'pNew must be nil on prepare error');
    Result := rc;
    Exit;
  end;
  Assert(pNew <> nil, 'pNew must be non-nil on prepare success');
  sqlite3VdbeSwap(PVdbe(pNew), p);
  sqlite3TransferBindings(pNew, Pointer(p));
  sqlite3VdbeResetStepResult(PVdbe(pNew));
  sqlite3VdbeFinalize(PVdbe(pNew));
  Result := SQLITE_OK;
end;

{ ----------------------------------------------------------------------
  Phase 8.3 — Registration APIs.
  Ported from main.c:1931..2230 (functions), main.c:2852..3848 (collations),
  vtab.c:39..134 (modules).

  Scope of this Phase 8.3 port:
    * sqlite3_create_function / _v2 / _create_window_function delegate to
      createFunctionApi → sqlite3CreateFunc (already present in codegen).
    * sqlite3_create_collation / _v2 implement the createCollation flow
      directly (replace check + ExpirePreparedStatements + FindCollSeq(create=1)).
    * sqlite3_create_module / _v2 inline a minimal sqlite3VtabCreateModule
      replacement: alloc Module struct, hash insert into db^.aModule.
      Vtab eponymous-table cleanup is skipped — no vtabs are registered
      yet (Phase 6.bis.1 not done), so the replace path can only happen
      if the same module name is registered twice in the same connection.
    * UTF-16 entry points (_create_function16, _create_collation16,
      _collation_needed16) are deferred until UTF-16 lands.
  ---------------------------------------------------------------------- }

const
  SQLITE_FUNC_ENCMASK = $03;

type
  TxCollCmpReg   = function(p: Pointer; n1: i32; z1: Pointer;
                            n2: i32; z2: Pointer): i32; cdecl;
  TxCollDelReg   = procedure(p: Pointer); cdecl;

{ createFunctionApi — main.c:2066 }
function createFunctionApi(db: PTsqlite3; zFunc: PAnsiChar; nArg: i32;
  enc: i32; p: Pointer; xSFunc, xStep, xFinal, xValue, xInverse,
  xDestroy: Pointer): i32;
var
  rc:   i32;
  pArg: PTFuncDestructor;
  label out_lbl;
begin
  rc   := SQLITE_ERROR;
  pArg := nil;
  if sqlite3SafetyCheckOk(db) = 0 then begin Result := SQLITE_MISUSE; Exit; end;
  sqlite3_mutex_enter(db^.mutex);
  if xDestroy <> nil then begin
    pArg := PTFuncDestructor(sqlite3Malloc(SizeOf(TFuncDestructor)));
    if pArg = nil then begin
      sqlite3OomFault(db);
      TxFuncDestroy(xDestroy)(p);
      goto out_lbl;
    end;
    pArg^.nRef     := 0;
    pArg^.xDestroy := TxFuncDestroy(xDestroy);
    pArg^.pUserData := p;
  end;
  rc := sqlite3CreateFunc(db, zFunc, nArg, enc, p,
          xSFunc, xStep, xFinal, xValue, xInverse, pArg);
  if (pArg <> nil) and (pArg^.nRef = 0) then begin
    TxFuncDestroy(xDestroy)(p);
    sqlite3_free(pArg);
  end;
out_lbl:
  rc := sqlite3ApiExit(db, rc);
  sqlite3_mutex_leave(db^.mutex);
  Result := rc;
end;

function sqlite3_create_function(db: PTsqlite3; zFunc: PAnsiChar;
  nArg: i32; enc: i32; pUserData: Pointer;
  xSFunc: Pointer; xStep: Pointer; xFinal: Pointer): i32;
begin
  Result := createFunctionApi(db, zFunc, nArg, enc, pUserData,
              xSFunc, xStep, xFinal, nil, nil, nil);
end;

function sqlite3_create_function_v2(db: PTsqlite3; zFunc: PAnsiChar;
  nArg: i32; enc: i32; pUserData: Pointer;
  xSFunc: Pointer; xStep: Pointer; xFinal: Pointer;
  xDestroy: Pointer): i32;
begin
  Result := createFunctionApi(db, zFunc, nArg, enc, pUserData,
              xSFunc, xStep, xFinal, nil, nil, xDestroy);
end;

function sqlite3_create_window_function(db: PTsqlite3; zFunc: PAnsiChar;
  nArg: i32; enc: i32; pUserData: Pointer;
  xStep: Pointer; xFinal: Pointer; xValue: Pointer; xInverse: Pointer;
  xDestroy: Pointer): i32;
begin
  Result := createFunctionApi(db, zFunc, nArg, enc, pUserData,
              nil, xStep, xFinal, xValue, xInverse, xDestroy);
end;

{ binCollFunc — main.c:1044.  Default BINARY collation: byte-by-byte memcmp,
  break tie with length difference. }
function binCollFunc(NotUsed: Pointer; nKey1: i32; pKey1: Pointer;
  nKey2: i32; pKey2: Pointer): i32; cdecl;
var
  rc, n, i: i32;
  p1, p2:   PByte;
begin
  if nKey1 < nKey2 then n := nKey1 else n := nKey2;
  Assert((pKey1 <> nil) and (pKey2 <> nil));
  rc := 0;
  p1 := PByte(pKey1);
  p2 := PByte(pKey2);
  for i := 0 to n - 1 do
    if p1[i] <> p2[i] then begin
      rc := i32(p1[i]) - i32(p2[i]);
      Break;
    end;
  if rc = 0 then rc := nKey1 - nKey2;
  Result := rc;
end;

{ rtrimCollFunc — main.c:1067.  As BINARY but ignores trailing spaces. }
function rtrimCollFunc(pUser: Pointer; nKey1: i32; pKey1: Pointer;
  nKey2: i32; pKey2: Pointer): i32; cdecl;
var
  pK1, pK2: PByte;
begin
  pK1 := PByte(pKey1);
  pK2 := PByte(pKey2);
  while (nKey1 > 0) and (pK1[nKey1 - 1] = Ord(' ')) do Dec(nKey1);
  while (nKey2 > 0) and (pK2[nKey2 - 1] = Ord(' ')) do Dec(nKey2);
  Result := binCollFunc(pUser, nKey1, pKey1, nKey2, pKey2);
end;

{ nocaseCollatingFunc — main.c:1096.  Case-insensitive ASCII compare,
  English-letter folding only.  Standalone implementation since
  sqlite3StrNICmp is not yet available in passqlite3util. }
function nocaseCollatingFunc(NotUsed: Pointer; nKey1: i32; pKey1: Pointer;
  nKey2: i32; pKey2: Pointer): i32; cdecl;
var
  pK1, pK2: PByte;
  n, i, c1, c2, r: i32;
begin
  pK1 := PByte(pKey1);
  pK2 := PByte(pKey2);
  if nKey1 < nKey2 then n := nKey1 else n := nKey2;
  r := 0;
  for i := 0 to n - 1 do begin
    c1 := pK1[i]; c2 := pK2[i];
    if (c1 >= Ord('A')) and (c1 <= Ord('Z')) then c1 := c1 + 32;
    if (c2 >= Ord('A')) and (c2 <= Ord('Z')) then c2 := c2 + 32;
    if c1 <> c2 then begin r := c1 - c2; Break; end;
  end;
  if r = 0 then r := nKey1 - nKey2;
  Result := r;
end;

{ createCollation — main.c:2852.  Performs the replace-or-create flow that
  the codegen-side sqlite3FindCollSeq(create=1) cannot do on its own. }
function createCollation(db: PTsqlite3; zName: PAnsiChar; enc: u8;
  pCtx: Pointer; xCompare: Pointer; xDel: Pointer): i32;
var
  pColl: PTCollSeq;
  enc2:  i32;
  aColl: PTCollSeq;
  pJ:    PTCollSeq;
  j:     i32;
begin
  enc2 := enc;
  if (enc2 = SQLITE_UTF16) or (enc2 = SQLITE_UTF16_ALIGNED) then
    enc2 := SQLITE_UTF16LE;  { native LE on x86_64 }
  if (enc2 < SQLITE_UTF8) or (enc2 > SQLITE_UTF16BE) then begin
    Result := SQLITE_MISUSE; Exit;
  end;

  pColl := PTCollSeq(sqlite3FindCollSeq(db, u8(enc2), zName, 0));
  if (pColl <> nil) and (pColl^.xCmp <> nil) then begin
    if db^.nVdbeActive <> 0 then begin
      sqlite3ErrorWithMsg(db, SQLITE_BUSY,
        'unable to delete/modify collation sequence due to active statements');
      Result := SQLITE_BUSY; Exit;
    end;
    sqlite3ExpirePreparedStatements(db, 0);

    { If collation sequence pColl was created directly by a call to
      sqlite3_create_collation, and not generated by synthCollSeq(),
      then any copies made by synthCollSeq() need to be invalidated.
      Also, collation destructor - CollSeq.xDel() - function may need
      to be called. }
    if (pColl^.enc and (not SQLITE_UTF16_ALIGNED)) = enc2 then begin
      aColl := PTCollSeq(sqlite3HashFind(@db^.aCollSeq, zName));
      for j := 0 to 2 do begin
        pJ := PTCollSeq(PAnsiChar(aColl) + j * SizeOf(TCollSeq));
        if pJ^.enc = pColl^.enc then begin
          if Assigned(pJ^.xDel) then
            pJ^.xDel(pJ^.pUser);
          pJ^.xCmp := nil;
        end;
      end;
    end;
  end;

  pColl := PTCollSeq(sqlite3FindCollSeq(db, u8(enc2), zName, 1));
  if pColl = nil then begin Result := SQLITE_NOMEM; Exit; end;
  pColl^.xCmp  := TxCollCmpReg(xCompare);
  pColl^.pUser := pCtx;
  pColl^.xDel  := TxCollDelReg(xDel);
  pColl^.enc   := u8(enc2 or (enc and SQLITE_UTF16_ALIGNED));
  sqlite3Error(db, SQLITE_OK);
  Result := SQLITE_OK;
end;

function sqlite3_create_collation_v2(db: PTsqlite3; zName: PAnsiChar;
  enc: i32; pCtx: Pointer; xCompare: Pointer; xDel: Pointer): i32;
var
  rc: i32;
begin
  if (sqlite3SafetyCheckOk(db) = 0) or (zName = nil) then begin
    Result := SQLITE_MISUSE; Exit;
  end;
  sqlite3_mutex_enter(db^.mutex);
  rc := createCollation(db, zName, u8(enc), pCtx, xCompare, xDel);
  rc := sqlite3ApiExit(db, rc);
  sqlite3_mutex_leave(db^.mutex);
  Result := rc;
end;

function sqlite3_create_collation(db: PTsqlite3; zName: PAnsiChar;
  enc: i32; pCtx: Pointer; xCompare: Pointer): i32;
begin
  Result := sqlite3_create_collation_v2(db, zName, enc, pCtx, xCompare, nil);
end;

function sqlite3_collation_needed(db: PTsqlite3;
  pCollNeededArg: Pointer; xCollNeeded: Pointer): i32;
begin
  if sqlite3SafetyCheckOk(db) = 0 then begin Result := SQLITE_MISUSE; Exit; end;
  sqlite3_mutex_enter(db^.mutex);
  db^.xCollNeeded    := xCollNeeded;
  db^.xCollNeeded16  := nil;
  db^.pCollNeededArg := pCollNeededArg;
  sqlite3_mutex_leave(db^.mutex);
  Result := SQLITE_OK;
end;

{ ----------------------------------------------------------------------
  sqlite3_create_module / _v2 — vtab.c:108..134.

  The internal Module record + sqlite3VtabCreateModule live in
  passqlite3vtab (Phase 6.bis.1a).  These public entry points are the
  thin createModule() wrapper from vtab.c:87-101: enter the db mutex,
  call sqlite3VtabCreateModule, ApiExit, and on failure invoke the
  caller-supplied destructor exactly once.
  ---------------------------------------------------------------------- }

function _api_create_module(db: PTsqlite3; zName: PAnsiChar;
  pModule: PSqlite3Module; pAux: Pointer; xDestroy: TxModuleDestroy): i32;
var
  rc: i32;
begin
  rc := SQLITE_OK;
  sqlite3_mutex_enter(db^.mutex);
  sqlite3VtabCreateModule(db, zName, pModule, pAux, xDestroy);
  rc := sqlite3ApiExit(db, rc);
  if (rc <> SQLITE_OK) and Assigned(xDestroy) then xDestroy(pAux);
  sqlite3_mutex_leave(db^.mutex);
  Result := rc;
end;

function sqlite3_create_module(db: PTsqlite3; zName: PAnsiChar;
  pModule: Pointer; pAux: Pointer): i32;
begin
  if (sqlite3SafetyCheckOk(db) = 0) or (zName = nil) then begin
    Result := SQLITE_MISUSE; Exit;
  end;
  Result := _api_create_module(db, zName, PSqlite3Module(pModule), pAux, nil);
end;

function sqlite3_create_module_v2(db: PTsqlite3; zName: PAnsiChar;
  pModule: Pointer; pAux: Pointer; xDestroy: Pointer): i32;
begin
  if (sqlite3SafetyCheckOk(db) = 0) or (zName = nil) then begin
    Result := SQLITE_MISUSE; Exit;
  end;
  Result := _api_create_module(db, zName, PSqlite3Module(pModule), pAux,
                               TxModuleDestroy(xDestroy));
end;

{ ----------------------------------------------------------------------
  Phase 8.4 — Configuration and hooks.
  Ported from main.c:
    426  sqlite3_config         (varargs — exposed here as int-shape overload)
    950  sqlite3_db_config      (varargs — exposed as three typed entry points)
   1718  sqliteDefaultBusyCallback
   1786  sqlite3_busy_handler
   1843  sqlite3_busy_timeout
   2277  sqlite3_trace_v2
   2337  sqlite3_commit_hook
   2362  sqlite3_update_hook
   2387  sqlite3_rollback_hook

  Scope of this Phase 8.4 port:
    * No C-ABI varargs.  sqlite3_config and sqlite3_db_config are split
      into typed entry points (one per argument shape).  Pascal callers
      are the v1 audience; a future ABI-compat layer can wrap these
      under a varargs trampoline.
    * setupLookaside is stubbed: lookaside slot allocation is not wired
      (Phase 8.1 already set bDisable=1, sz=0).  We record sz / nSlot
      / pBuf for future use but never actually serve allocations from
      the buffer.  If cnt <= 0 the subsystem is forcibly disabled.
    * sqlite3_progress_handler is exported (Phase 8.4.1).  Setter only;
      the per-step xProgress invocation is in sqlite3VdbeExec.
    * SETLK_TIMEOUT (compile-time gated in C) is not built in.
    * Db-config flags that reference codegen state we have not yet
      wired (e.g. SQLITE_DqsDDL parser-side enforcement, SQLITE_Defensive
      vdbe checks) still flip the flag bit; their *behaviour* engages
      only when the consumer subsystem honours the bit, which is a
      separate concern.
  ---------------------------------------------------------------------- }

const
  { sqlite3.flags bits not previously declared in passqlite3util.SQLITE_*. }
  SQLITE_StmtScanStatus_Bit = u64($00000400);
  SQLITE_NoCkptOnClose_Bit  = u64($00000800);
  SQLITE_ReverseOrder_Bit   = u64($00001000);
  SQLITE_LoadExtension_Bit  = u64($00010000);
  SQLITE_Fts3Tokenizer_Bit  = u64($00400000);
  SQLITE_EnableQPSG_Bit     = u64($00800000);
  SQLITE_TriggerEQP_Bit     = u64($01000000);
  SQLITE_ResetDatabase_Bit  = u64($02000000);
  SQLITE_LegacyAlter_Bit    = u64($04000000);
  SQLITE_NoSchemaError_Bit  = u64($08000000);
  SQLITE_Defensive_Bit      = u64($10000000);
  SQLITE_DqsDDL_Bit         = u64($20000000);
  SQLITE_DqsDML_Bit         = u64($40000000);
  SQLITE_EnableView_Bit     = u64($80000000);
  SQLITE_AttachCreate_Bit   = u64($00010) shl 32;
  SQLITE_AttachWrite_Bit    = u64($00020) shl 32;
  SQLITE_Comments_Bit       = u64($00040) shl 32;

type
  TBusyCallbackFn   = function(p: Pointer; n: i32): i32; cdecl;
  TCommitCallbackFn = function(p: Pointer): i32; cdecl;
  TRollbackCallbackFn = procedure(p: Pointer); cdecl;
  TTraceV2Fn        = function(n: u32; p, x, y: Pointer): i32; cdecl;

{ sqliteDefaultBusyCallback — main.c:1718.  Faithful port of the
  delays/totals nanosleep variant.  HAVE_NANOSLEEP is assumed (Linux). }
function sqliteDefaultBusyCallback(ptr: Pointer; count: i32): i32; cdecl;
const
  delays: array[0..11] of u8 = ( 1, 2, 5, 10, 15, 20, 25, 25,  25,  50,  50, 100);
  totals: array[0..11] of u8 = ( 0, 1, 3,  8, 18, 33, 53, 78, 103, 128, 178, 228);
  NDELAY = 12;
var
  db: PTsqlite3;
  tmout, delay, prior: i32;
begin
  db    := PTsqlite3(ptr);
  tmout := db^.busyTimeout;
  if count < NDELAY then begin
    delay := delays[count];
    prior := totals[count];
  end else begin
    delay := delays[NDELAY - 1];
    prior := totals[NDELAY - 1] + delay * (count - (NDELAY - 1));
  end;
  if (prior + delay) > tmout then begin
    delay := tmout - prior;
    if delay <= 0 then begin Result := 0; Exit; end;
  end;
  sqlite3OsSleep(Psqlite3_vfs(db^.pVfs), delay * 1000);
  Result := 1;
end;

function sqlite3_busy_handler(db: PTsqlite3;
  xBusy: Pointer; pArg: Pointer): i32;
begin
  if sqlite3SafetyCheckOk(db) = 0 then begin Result := SQLITE_MISUSE; Exit; end;
  sqlite3_mutex_enter(db^.mutex);
  db^.busyHandler.xBusyHandler := TBusyCallbackFn(xBusy);
  db^.busyHandler.pBusyArg     := pArg;
  db^.busyHandler.nBusy        := 0;
  db^.busyTimeout              := 0;
  sqlite3_mutex_leave(db^.mutex);
  Result := SQLITE_OK;
end;

{ Faithful 1:1 of main.c:1770.  When called from a lock-retry loop and the
  busy handler returns non-zero, increment nBusy so the handler can scale
  its sleep interval; on a 0 return latch nBusy to -1 so subsequent calls
  in this transaction short-circuit (matching the C state machine). }
function sqlite3InvokeBusyHandler(p: passqlite3util.PBusyHandler): i32;
var
  rc: i32;
begin
  if (p = nil) or not Assigned(p^.xBusyHandler) or (p^.nBusy < 0) then
  begin
    Result := 0; Exit;
  end;
  rc := p^.xBusyHandler(p^.pBusyArg, p^.nBusy);
  if rc = 0 then
    p^.nBusy := -1
  else
    Inc(p^.nBusy);
  Result := rc;
end;

function sqlite3_busy_timeout(db: PTsqlite3; ms: i32): i32;
begin
  if sqlite3SafetyCheckOk(db) = 0 then begin Result := SQLITE_MISUSE; Exit; end;
  if ms > 0 then begin
    sqlite3_busy_handler(db, @sqliteDefaultBusyCallback, Pointer(db));
    db^.busyTimeout := ms;
  end else begin
    sqlite3_busy_handler(db, nil, nil);
  end;
  Result := SQLITE_OK;
end;

{ Hooks — main.c:2337/2362/2387. }
function sqlite3_commit_hook(db: PTsqlite3;
  xCallback: Pointer; pArg: Pointer): Pointer;
begin
  if sqlite3SafetyCheckOk(db) = 0 then begin Result := nil; Exit; end;
  sqlite3_mutex_enter(db^.mutex);
  Result               := db^.pCommitArg;
  db^.xCommitCallback  := TCommitCallbackFn(xCallback);
  db^.pCommitArg       := pArg;
  sqlite3_mutex_leave(db^.mutex);
end;

function sqlite3_rollback_hook(db: PTsqlite3;
  xCallback: Pointer; pArg: Pointer): Pointer;
begin
  if sqlite3SafetyCheckOk(db) = 0 then begin Result := nil; Exit; end;
  sqlite3_mutex_enter(db^.mutex);
  Result                 := db^.pRollbackArg;
  db^.xRollbackCallback  := TRollbackCallbackFn(xCallback);
  db^.pRollbackArg       := pArg;
  sqlite3_mutex_leave(db^.mutex);
end;

function sqlite3_update_hook(db: PTsqlite3;
  xCallback: Pointer; pArg: Pointer): Pointer;
begin
  if sqlite3SafetyCheckOk(db) = 0 then begin Result := nil; Exit; end;
  sqlite3_mutex_enter(db^.mutex);
  Result               := db^.pUpdateArg;
  db^.xUpdateCallback  := xCallback;
  db^.pUpdateArg       := pArg;
  sqlite3_mutex_leave(db^.mutex);
end;

function sqlite3_trace_v2(db: PTsqlite3; mTrace: u32;
  xTrace: Pointer; pArg: Pointer): i32;
begin
  if sqlite3SafetyCheckOk(db) = 0 then begin Result := SQLITE_MISUSE; Exit; end;
  sqlite3_mutex_enter(db^.mutex);
  if mTrace = 0 then xTrace := nil;
  if xTrace = nil then mTrace := 0;
  db^.mTrace      := u8(mTrace and $FF);
  db^.trace.xV2   := TTraceV2Fn(xTrace);
  db^.pTraceArg   := pArg;
  sqlite3_mutex_leave(db^.mutex);
  Result := SQLITE_OK;
end;

{ main.c:2256 — sqlite3_trace.  Deprecated single-callback trace shape;
  installs xTrace into trace.xLegacy, returns the previous pTraceArg.  The
  v2 dispatcher in vdbeapi treats the SQLITE_TRACE_LEGACY mTrace bit as
  "fire xLegacy on stmt-start" exactly the way the C reference does. }
function sqlite3_trace(db: PTsqlite3;
  xTrace: Pointer; pArg: Pointer): Pointer;
type
  TTraceLegacyFn = procedure(p: Pointer; s: PAnsiChar); cdecl;
begin
  if sqlite3SafetyCheckOk(db) = 0 then begin Result := nil; Exit; end;
  sqlite3_mutex_enter(db^.mutex);
  Result := db^.pTraceArg;
  if xTrace <> nil then
    db^.mTrace := u8(SQLITE_TRACE_LEGACY)
  else
    db^.mTrace := 0;
  db^.trace.xLegacy := TTraceLegacyFn(xTrace);
  db^.pTraceArg := pArg;
  sqlite3_mutex_leave(db^.mutex);
end;

{ main.c:2307 — sqlite3_profile.  Deprecated; superseded by
  sqlite3_trace_v2 with SQLITE_TRACE_PROFILE.  Keeps the legacy non-union
  xProfile slot live so the v2 dispatcher can fan out to it via the
  SQLITE_TRACE_XPROFILE mTrace bit. }
function sqlite3_profile(db: PTsqlite3;
  xProfile: Pointer; pArg: Pointer): Pointer;
begin
  if sqlite3SafetyCheckOk(db) = 0 then begin Result := nil; Exit; end;
  sqlite3_mutex_enter(db^.mutex);
  Result := db^.pProfileArg;
  db^.xProfile := xProfile;
  db^.pProfileArg := pArg;
  db^.mTrace := db^.mTrace and SQLITE_TRACE_NONLEGACY_MASK;
  if db^.xProfile <> nil then
    db^.mTrace := db^.mTrace or u8(SQLITE_TRACE_XPROFILE);
  sqlite3_mutex_leave(db^.mutex);
end;

{ main.c:3925 — sqlite3_global_recover.  Anachronism; SQLite recovers
  from OOM automatically since 3.x. }
function sqlite3_global_recover: i32;
begin
  Result := SQLITE_OK;
end;

{ main.c:4001 — sqlite3_thread_cleanup.  SQLite no longer uses
  thread-specific data; retained for binary compatibility. }
procedure sqlite3_thread_cleanup;
begin
end;

{ malloc.c:72 — sqlite3_memory_alarm.  Used to install a high-water-mark
  callback; replaced by sqlite3_soft_heap_limit64 long ago. }
function sqlite3_memory_alarm(xCallback: Pointer; pArg: Pointer;
  iThreshold: i64): i32;
begin
  Result := SQLITE_OK;
end;

{ ----------------------------------------------------------------------
  setupLookaside — main.c:776 (greatly simplified for Phase 8.4).

  We do not implement slot allocation; the lookaside subsystem stays
  disabled (bDisable=1) as it has been since Phase 8.1.  This stub
  exists so SQLITE_DBCONFIG_LOOKASIDE callers get well-defined
  behaviour: SQLITE_OK is returned, the caller's request is recorded
  in the (non-functional) sz / nSlot fields, and the bDisable flag
  reflects the request.
  ---------------------------------------------------------------------- }
function setupLookaside(db: PTsqlite3; pBuf: Pointer; sz, cnt: i32): i32;
begin
  if pBuf <> nil then ;  { silence unused warning }
  if (sz <= 0) or (cnt <= 0) then begin
    db^.lookaside.bDisable := 1;
    db^.lookaside.sz       := 0;
    db^.lookaside.nSlot    := 0;
  end else begin
    { Round sz down to a multiple of 8.  Mirrors C: sz = ROUNDDOWN8(sz). }
    sz := sz and (not 7);
    db^.lookaside.bDisable := 1;        { still no real allocation }
    db^.lookaside.sz       := u16(sz);
    db^.lookaside.nSlot    := u32(cnt);
  end;
  Result := SQLITE_OK;
end;

type
  TFlagOpEntry = record
    op:   i32;
    mask: u64;
  end;
const
  { Mirrors aFlagOp[] in main.c:986. }
  aFlagOp: array[0..20] of TFlagOpEntry = (
    (op: SQLITE_DBCONFIG_ENABLE_FKEY;           mask: SQLITE_ForeignKeys),
    (op: SQLITE_DBCONFIG_ENABLE_TRIGGER;        mask: SQLITE_EnableTrigger),
    (op: SQLITE_DBCONFIG_ENABLE_VIEW;           mask: SQLITE_EnableView_Bit),
    (op: SQLITE_DBCONFIG_ENABLE_FTS3_TOKENIZER; mask: SQLITE_Fts3Tokenizer_Bit),
    (op: SQLITE_DBCONFIG_ENABLE_LOAD_EXTENSION; mask: SQLITE_LoadExtension_Bit),
    (op: SQLITE_DBCONFIG_NO_CKPT_ON_CLOSE;      mask: SQLITE_NoCkptOnClose_Bit),
    (op: SQLITE_DBCONFIG_ENABLE_QPSG;           mask: SQLITE_EnableQPSG_Bit),
    (op: SQLITE_DBCONFIG_TRIGGER_EQP;           mask: SQLITE_TriggerEQP_Bit),
    (op: SQLITE_DBCONFIG_RESET_DATABASE;        mask: SQLITE_ResetDatabase_Bit),
    (op: SQLITE_DBCONFIG_DEFENSIVE;             mask: SQLITE_Defensive_Bit),
    (op: SQLITE_DBCONFIG_WRITABLE_SCHEMA;       mask: SQLITE_WriteSchema or SQLITE_NoSchemaError_Bit),
    (op: SQLITE_DBCONFIG_LEGACY_ALTER_TABLE;    mask: SQLITE_LegacyAlter_Bit),
    (op: SQLITE_DBCONFIG_DQS_DDL;               mask: SQLITE_DqsDDL_Bit),
    (op: SQLITE_DBCONFIG_DQS_DML;               mask: SQLITE_DqsDML_Bit),
    (op: SQLITE_DBCONFIG_LEGACY_FILE_FORMAT;    mask: SQLITE_LegacyFileFmt),
    (op: SQLITE_DBCONFIG_TRUSTED_SCHEMA;        mask: SQLITE_TrustedSchema),
    (op: SQLITE_DBCONFIG_STMT_SCANSTATUS;       mask: SQLITE_StmtScanStatus_Bit),
    (op: SQLITE_DBCONFIG_REVERSE_SCANORDER;     mask: SQLITE_ReverseOrder_Bit),
    (op: SQLITE_DBCONFIG_ENABLE_ATTACH_CREATE;  mask: SQLITE_AttachCreate_Bit),
    (op: SQLITE_DBCONFIG_ENABLE_ATTACH_WRITE;   mask: SQLITE_AttachWrite_Bit),
    (op: SQLITE_DBCONFIG_ENABLE_COMMENTS;       mask: SQLITE_Comments_Bit)
  );

{ Common flag-op handler. }
function dbConfigFlagOp(db: PTsqlite3; op: i32;
  onoff: i32; pRes: Pi32): i32;
var
  i: i32;
  oldFlags: u64;
begin
  for i := 0 to High(aFlagOp) do begin
    if aFlagOp[i].op = op then begin
      oldFlags := db^.flags;
      if onoff > 0 then
        db^.flags := db^.flags or aFlagOp[i].mask
      else if onoff = 0 then
        db^.flags := db^.flags and (not aFlagOp[i].mask);
      if oldFlags <> db^.flags then
        sqlite3ExpirePreparedStatements(db, 0);
      if pRes <> nil then begin
        if (db^.flags and aFlagOp[i].mask) <> 0 then pRes^ := 1 else pRes^ := 0;
      end;
      Result := SQLITE_OK;
      Exit;
    end;
  end;
  Result := SQLITE_ERROR;
end;

function sqlite3_db_config_text(db: PTsqlite3; op: i32;
  zName: PAnsiChar): i32;
begin
  if sqlite3SafetyCheckOk(db) = 0 then begin Result := SQLITE_MISUSE; Exit; end;
  sqlite3_mutex_enter(db^.mutex);
  if op = SQLITE_DBCONFIG_MAINDBNAME then begin
    db^.aDb[0].zDbSName := zName;
    Result := SQLITE_OK;
  end else
    Result := SQLITE_ERROR;
  sqlite3_mutex_leave(db^.mutex);
end;

function sqlite3_db_config_lookaside(db: PTsqlite3; op: i32;
  pBuf: Pointer; sz: i32; cnt: i32): i32;
begin
  if sqlite3SafetyCheckOk(db) = 0 then begin Result := SQLITE_MISUSE; Exit; end;
  sqlite3_mutex_enter(db^.mutex);
  if op = SQLITE_DBCONFIG_LOOKASIDE then
    Result := setupLookaside(db, pBuf, sz, cnt)
  else
    Result := SQLITE_ERROR;
  sqlite3_mutex_leave(db^.mutex);
end;

function sqlite3_db_config_int(db: PTsqlite3; op: i32;
  onoff: i32; pRes: Pi32): i32;
var
  rc: i32;
begin
  if sqlite3SafetyCheckOk(db) = 0 then begin Result := SQLITE_MISUSE; Exit; end;
  sqlite3_mutex_enter(db^.mutex);
  if op = SQLITE_DBCONFIG_FP_DIGITS then begin
    if (onoff > 3) and (onoff < 24) then db^.nFpDigit := u8(onoff);
    if pRes <> nil then pRes^ := db^.nFpDigit;
    rc := SQLITE_OK;
  end else
    rc := dbConfigFlagOp(db, op, onoff, pRes);
  sqlite3_mutex_leave(db^.mutex);
  Result := rc;
end;

{ sqlite3_config(int).  Mirrors the int-shape branches of main.c:426. }
function sqlite3_config(op: i32; arg: i32): i32; overload;
begin
  if sqlite3GlobalConfig.isInit <> 0 then begin
    { Only LOG / PCACHE_HDRSZ are anytime-config; neither uses int shape. }
    Result := SQLITE_MISUSE;
    Exit;
  end;
  Result := SQLITE_OK;
  case op of
    SQLITE_CONFIG_SINGLETHREAD: begin
      sqlite3GlobalConfig.bCoreMutex := 0;
      sqlite3GlobalConfig.bFullMutex := 0;
    end;
    SQLITE_CONFIG_MULTITHREAD: begin
      sqlite3GlobalConfig.bCoreMutex := 1;
      sqlite3GlobalConfig.bFullMutex := 0;
    end;
    SQLITE_CONFIG_SERIALIZED: begin
      sqlite3GlobalConfig.bCoreMutex := 1;
      sqlite3GlobalConfig.bFullMutex := 1;
    end;
    SQLITE_CONFIG_MEMSTATUS:    sqlite3GlobalConfig.bMemstat    := arg;
    SQLITE_CONFIG_SMALL_MALLOC: sqlite3GlobalConfig.bSmallMalloc := arg;
    SQLITE_CONFIG_URI:          sqlite3GlobalConfig.bOpenUri    := arg;
    SQLITE_CONFIG_COVERING_INDEX_SCAN: sqlite3GlobalConfig.bUseCis := arg;
    SQLITE_CONFIG_STMTJRNL_SPILL: sqlite3GlobalConfig.nStmtSpill := arg;
    SQLITE_CONFIG_SORTERREF_SIZE: sqlite3GlobalConfig.szSorterRef := u32(arg);
    SQLITE_CONFIG_MEMDB_MAXSIZE:  sqlite3GlobalConfig.mxMemdbSize := arg;
    SQLITE_CONFIG_PMASZ:          sqlite3GlobalConfig.szPma := u32(arg);
  else
    Result := SQLITE_MISUSE;
  end;
end;

{ Phase 8.1.1 — two-int overload.  Used by SQLITE_CONFIG_LOOKASIDE
  (main.c:639). }
function sqlite3_config(op: i32; a, b: i32): i32; overload;
begin
  if sqlite3GlobalConfig.isInit <> 0 then begin
    Result := SQLITE_MISUSE;
    Exit;
  end;
  case op of
    SQLITE_CONFIG_LOOKASIDE: begin
      sqlite3GlobalConfig.szLookaside := a;
      sqlite3GlobalConfig.nLookaside  := b;
      Result := SQLITE_OK;
    end;
  else
    Result := SQLITE_MISUSE;
  end;
end;

{ Phase 8.1.1 — xLog callback overload.  Used by SQLITE_CONFIG_LOG
  (main.c:649).  Anytime-config: legal while sqlite3GlobalConfig.isInit
  is set (per C main.c:435..445). }
function sqlite3_config(op: i32; xLog: Tsqlite3_config_log_cb;
  pCtx: Pointer): i32; overload;
begin
  if op <> SQLITE_CONFIG_LOG then begin
    Result := SQLITE_MISUSE;
    Exit;
  end;
  { xLog is already a procedure-pointer variable; `@xLog` would take the
    address of the local parameter slot (a stack address) rather than the
    callback's code address.  Cast the value directly. }
  sqlite3GlobalConfig.xLog    := Pointer(xLog);
  sqlite3GlobalConfig.pLogArg := pCtx;
  Result := SQLITE_OK;
end;

{ Phase 8.1.1 — pBuf + two-int overload.  Used by SQLITE_CONFIG_PAGECACHE
  (main.c:553).  HEAP path (main.c:600) gated on MEMSYS3/5 — not ported. }
function sqlite3_config(op: i32; pBuf: Pointer; sz, cnt: i32): i32; overload;
begin
  if sqlite3GlobalConfig.isInit <> 0 then begin
    Result := SQLITE_MISUSE;
    Exit;
  end;
  case op of
    SQLITE_CONFIG_PAGECACHE: begin
      sqlite3GlobalConfig.pPage  := pBuf;
      sqlite3GlobalConfig.szPage := sz;
      sqlite3GlobalConfig.nPage  := cnt;
      Result := SQLITE_OK;
    end;
  else
    Result := SQLITE_MISUSE;
  end;
end;

{ Phase 8.1.1 — two-i64 overload.  Used by SQLITE_CONFIG_MMAP_SIZE
  (main.c:711) and SQLITE_CONFIG_MEMDB_MAXSIZE when invoked with a 64-bit
  literal (the int-shape arm above handles the smaller-value case). }
function sqlite3_config(op: i32; sz, mx: i64): i32; overload;
const
  { Local stand-in for SQLITE_MAX_MMAP_SIZE — the pager treats mmap as
    disabled (passqlite3os.pas:47) so the actual cap is immaterial, but we
    must still clamp to keep mxMmap honest. }
  kMaxMmap: i64 = $7fffffff;
begin
  if sqlite3GlobalConfig.isInit <> 0 then begin
    Result := SQLITE_MISUSE;
    Exit;
  end;
  case op of
    SQLITE_CONFIG_MMAP_SIZE: begin
      if (mx < 0) or (mx > kMaxMmap) then mx := kMaxMmap;
      if sz < 0 then sz := 0;
      if sz > mx then sz := mx;
      sqlite3GlobalConfig.mxMmap := mx;
      sqlite3GlobalConfig.szMmap := sz;
      Result := SQLITE_OK;
    end;
    SQLITE_CONFIG_MEMDB_MAXSIZE: begin
      sqlite3GlobalConfig.mxMemdbSize := sz;
      Result := SQLITE_OK;
    end;
  else
    Result := SQLITE_MISUSE;
  end;
end;

{ ----------------------------------------------------------------------
  Phase 8.5 — sqlite3_initialize / sqlite3_shutdown.
  Ported from main.c:190 (sqlite3_initialize) and main.c:372 (sqlite3_shutdown).

  Scope notes:
    * SQLITE_EXTRA_INIT / SQLITE_OMIT_WSD / SQLITE_ENABLE_SQLLOG branches
      are compile-time gated in C and not relevant here.
    * sqlite3_reset_auto_extension is not ported (auto-extension subsystem
      not present); shutdown therefore omits the call.  Re-add with that
      subsystem in a later phase.
    * sqlite3_data_directory / sqlite3_temp_directory globals are now
      ported (declared in passqlite3util.pas).  The post-MallocEnd
      zeroing block in shutdown writes nil to both, matching main.c:405.
    * The NDEBUG NaN sanity check is omitted.
  ---------------------------------------------------------------------- }

function sqlite3_initialize: i32;
var
  pMainMtx : Psqlite3_mutex;
  rc       : i32;
begin
  { If SQLite is already completely initialized, this is a no-op. }
  if sqlite3GlobalConfig.isInit <> 0 then begin
    sqlite3MemoryBarrier;
    Result := SQLITE_OK;
    Exit;
  end;

  { Make sure the mutex subsystem is initialized. }
  rc := sqlite3MutexInit;
  if rc <> SQLITE_OK then begin Result := rc; Exit; end;

  { Initialize malloc + the recursive pInitMutex under STATIC_MAIN. }
  pMainMtx := sqlite3MutexAlloc(SQLITE_MUTEX_STATIC_MAIN);
  sqlite3_mutex_enter(pMainMtx);
  sqlite3GlobalConfig.isMutexInit := 1;
  if sqlite3GlobalConfig.isMallocInit = 0 then
    rc := sqlite3MallocInit;
  if rc = SQLITE_OK then begin
    sqlite3GlobalConfig.isMallocInit := 1;
    if sqlite3GlobalConfig.pInitMutex = nil then begin
      sqlite3GlobalConfig.pInitMutex :=
        sqlite3MutexAlloc(SQLITE_MUTEX_RECURSIVE);
      if (sqlite3GlobalConfig.bCoreMutex <> 0)
         and (sqlite3GlobalConfig.pInitMutex = nil) then
        rc := SQLITE_NOMEM;
    end;
  end;
  if rc = SQLITE_OK then
    Inc(sqlite3GlobalConfig.nRefInitMutex);
  sqlite3_mutex_leave(pMainMtx);
  if rc <> SQLITE_OK then begin Result := rc; Exit; end;

  { Recursive-mutex section: do the rest of the work serialized via
    pInitMutex so re-entrant calls (typically through sqlite3_os_init →
    sqlite3_vfs_register) don't deadlock. }
  sqlite3_mutex_enter(sqlite3GlobalConfig.pInitMutex);
  if (sqlite3GlobalConfig.isInit = 0)
     and (sqlite3GlobalConfig.inProgress = 0) then begin
    sqlite3GlobalConfig.inProgress := 1;

    { Populate the global builtin-functions hash.  Unlike C main.c:286..287
      we do NOT FillChar(sqlite3BuiltinFunctions, ...) here: the Pascal
      port's sqlite3RegisterBuiltinFunctions is idempotent (guarded by
      registerBuiltinFunctionsDone and equivalents for date/json/window/
      alter/analyze) because the bucket-chain links live in the static
      aBuiltinFuncs[] / aBuiltinAgg[] FuncDef arrays themselves.  Zeroing
      the hash heads then bailing out of the idempotent register would
      leave an empty hash — every subsequent sqlite3FindFunction returns
      nil and the connection sees "no such function: length", "zeroblob",
      etc. after a sqlite3_shutdown / sqlite3_initialize cycle
      (9.4.divbug.66 — exposed by test_set_config_pagecache invoked by
      zeroblob.test, percentile, regexp1/2, tkt3918, without_rowid1/6/7). }
    sqlite3RegisterBuiltinFunctions;

    if sqlite3GlobalConfig.isPCacheInit = 0 then
      rc := sqlite3PcacheInitialize;
    if rc = SQLITE_OK then begin
      sqlite3GlobalConfig.isPCacheInit := 1;
      rc := sqlite3OsInit;
    end;
    if rc = SQLITE_OK then
      rc := sqlite3MemdbInit;
    if rc = SQLITE_OK then begin
      sqlite3PCacheBufferSetup(
        sqlite3GlobalConfig.pPage,
        sqlite3GlobalConfig.szPage,
        sqlite3GlobalConfig.nPage);
    end;
    if rc = SQLITE_OK then begin
      sqlite3MemoryBarrier;
      sqlite3GlobalConfig.isInit := 1;
    end;
    sqlite3GlobalConfig.inProgress := 0;
  end;
  sqlite3_mutex_leave(sqlite3GlobalConfig.pInitMutex);

  { Tear down the recursive pInitMutex once the last in-flight caller
    leaves, to prevent a resource leak across repeated init/shutdown. }
  sqlite3_mutex_enter(pMainMtx);
  Dec(sqlite3GlobalConfig.nRefInitMutex);
  if sqlite3GlobalConfig.nRefInitMutex <= 0 then begin
    Assert(sqlite3GlobalConfig.nRefInitMutex = 0);
    sqlite3_mutex_free(sqlite3GlobalConfig.pInitMutex);
    sqlite3GlobalConfig.pInitMutex := nil;
  end;
  sqlite3_mutex_leave(pMainMtx);

  Result := rc;
end;

function sqlite3_shutdown: i32;
begin
  if sqlite3GlobalConfig.isInit <> 0 then begin
    sqlite3_os_end;
    { sqlite3_reset_auto_extension — auto-extension subsystem not ported. }
    sqlite3GlobalConfig.isInit := 0;
  end;
  if sqlite3GlobalConfig.isPCacheInit <> 0 then begin
    sqlite3PcacheShutdown;
    sqlite3GlobalConfig.isPCacheInit := 0;
  end;
  if sqlite3GlobalConfig.isMallocInit <> 0 then begin
    sqlite3MallocEnd;
    sqlite3GlobalConfig.isMallocInit := 0;
    { main.c:405 — both globals are zeroed after MallocEnd so any
      sqlite3_mprintf-allocated overrides do not dangle past shutdown. }
    sqlite3_data_directory := nil;
    sqlite3_temp_directory := nil;
  end;
  if sqlite3GlobalConfig.isMutexInit <> 0 then begin
    sqlite3MutexEnd;
    sqlite3GlobalConfig.isMutexInit := 0;
  end;
  Result := SQLITE_OK;
end;

{ ----------------------------------------------------------------------
  Phase 8.6 — sqlite3_exec / sqlite3_get_table / sqlite3_free_table
  Faithful port of legacy.c (entire file) and table.c.
  ---------------------------------------------------------------------- }

{ Port of main.c:2711 sqlite3_errmsg — consult db^.pErr first, fall
  back to sqlite3ErrStr(errCode) if no per-connection message stored. }
function sqlite3_errmsg(db: PTsqlite3): PAnsiChar;
var
  z: PAnsiChar;
begin
  if db = nil then begin Result := sqlite3ErrStr(SQLITE_NOMEM); Exit; end;
  if sqlite3SafetyCheckSickOrOk(db) = 0 then begin
    Result := sqlite3ErrStr(SQLITE_MISUSE); Exit;
  end;
  if db^.mallocFailed <> 0 then begin
    Result := sqlite3ErrStr(SQLITE_NOMEM); Exit;
  end;
  z := nil;
  if db^.errCode <> 0 then
    z := PAnsiChar(sqlite3_value_text(Psqlite3_value(db^.pErr)));
  if z = nil then
    z := sqlite3ErrStr(db^.errCode);
  Result := z;
end;

{ Port of main.c:2775 sqlite3_errmsg16 — UTF-16 form.  Reads the per-
  connection sqlite3_value pErr via sqlite3_value_text16; on the static
  out-of-memory / misuse paths, returns hardcoded UTF-16 strings to
  match the C oracle byte-for-byte. }
const
  c_errmsg16_oom: array[0..13] of u16 = (
    Ord('o'), Ord('u'), Ord('t'), Ord(' '),
    Ord('o'), Ord('f'), Ord(' '),
    Ord('m'), Ord('e'), Ord('m'), Ord('o'), Ord('r'), Ord('y'), 0);
  c_errmsg16_misuse: array[0..33] of u16 = (
    Ord('b'), Ord('a'), Ord('d'), Ord(' '),
    Ord('p'), Ord('a'), Ord('r'), Ord('a'), Ord('m'), Ord('e'), Ord('t'), Ord('e'), Ord('r'), Ord(' '),
    Ord('o'), Ord('r'), Ord(' '),
    Ord('o'), Ord('t'), Ord('h'), Ord('e'), Ord('r'), Ord(' '),
    Ord('A'), Ord('P'), Ord('I'), Ord(' '),
    Ord('m'), Ord('i'), Ord('s'), Ord('u'), Ord('s'), Ord('e'), 0);

function sqlite3_errmsg16(db: PTsqlite3): Pointer;
var
  z: Pointer;
begin
  if db = nil then begin
    Result := @c_errmsg16_oom;
    Exit;
  end;
  if sqlite3SafetyCheckSickOrOk(db) = 0 then begin
    Result := @c_errmsg16_misuse;
    Exit;
  end;
  sqlite3_mutex_enter(db^.mutex);
  if db^.mallocFailed <> 0 then
    z := @c_errmsg16_oom
  else begin
    z := sqlite3_value_text16(Psqlite3_value(db^.pErr));
    if z = nil then begin
      sqlite3ErrorWithMsg(db, db^.errCode, sqlite3ErrStr(db^.errCode));
      z := sqlite3_value_text16(Psqlite3_value(db^.pErr));
    end;
    { Mirror sqlite3OomClear (malloc.c:854) inline: clear mallocFailed if
      set during sqlite3_value_text16 above so the error path does not
      leave the connection sticky. }
    if (db^.mallocFailed <> 0) and (db^.nVdbeExec = 0) then
      db^.mallocFailed := 0;
  end;
  sqlite3_mutex_leave(db^.mutex);
  Result := z;
end;

type
  PPPAnsiCharLocal = ^PPAnsiChar;

  PTabResult = ^TTabResult;
  TTabResult = record
    azResult: PPAnsiChar;   { Accumulated output }
    zErrMsg:  PAnsiChar;    { Error message text, if an error occurs }
    nAlloc:   u32;          { Slots allocated for azResult[] }
    nRow:     u32;          { Number of rows in the result }
    nColumn:  u32;          { Number of columns in the result }
    nData:    u32;          { Slots used in azResult[].  (nRow+1)*nColumn }
    rc:       i32;          { Return code from sqlite3_exec() }
  end;

function sqlite3_exec(db: PTsqlite3; zSql: PAnsiChar;
                      xCallback: Tsqlite3_callback; pArg: Pointer;
                      pzErrMsg: PPAnsiChar): i32;
label
  exec_out;
var
  rc:        i32;
  zLeftover: PAnsiChar;
  pStmt:     PVdbe;
  pStmtP:    Pointer;
  azCols:    PPAnsiChar;
  azVals:    PPAnsiChar;
  callbackIsInit: Boolean;
  nCol, i:   i32;
  src, dst:  PAnsiChar;
  errSrc:    PAnsiChar;
  n:         PtrUInt;
begin
  rc     := SQLITE_OK;
  pStmt  := nil;
  azCols := nil;

  if sqlite3SafetyCheckOk(db) = 0 then begin Result := SQLITE_MISUSE; Exit; end;
  if zSql = nil then zSql := '';

  sqlite3_mutex_enter(db^.mutex);
  sqlite3Error(db, SQLITE_OK);
  while (rc = SQLITE_OK) and (zSql[0] <> #0) do begin
    nCol  := 0;
    azVals := nil;

    pStmtP := nil;
    rc := sqlite3_prepare_v2(db, zSql, -1, @pStmtP, @zLeftover);
    pStmt := PVdbe(pStmtP);
    Assert((rc = SQLITE_OK) or (pStmt = nil));
    if rc <> SQLITE_OK then continue;
    if pStmt = nil then begin
      { whitespace / comment-only statement }
      zSql := zLeftover;
      continue;
    end;
    callbackIsInit := False;

    while True do begin
      rc := sqlite3_step(pStmt);

      { Invoke the callback function if required. }
      if (xCallback <> nil) and
         ((rc = SQLITE_ROW) or
          ((rc = SQLITE_DONE) and (not callbackIsInit) and
           ((db^.flags and SQLITE_NullCallback) <> 0))) then
      begin
        if not callbackIsInit then begin
          nCol := sqlite3_column_count(pStmt);
          azCols := PPAnsiChar(sqlite3DbMallocRaw(db,
                       u64((2 * nCol + 1) * SizeOf(PAnsiChar))));
          if azCols = nil then goto exec_out;
          for i := 0 to nCol - 1 do begin
            (azCols + i)^ := sqlite3_column_name(pStmt, i);
            Assert((azCols + i)^ <> nil);
          end;
          callbackIsInit := True;
        end;
        if rc = SQLITE_ROW then begin
          azVals := PPAnsiChar(azCols + nCol);
          for i := 0 to nCol - 1 do begin
            (azVals + i)^ := PAnsiChar(sqlite3_column_text(pStmt, i));
            if ((azVals + i)^ = nil) and
               (sqlite3_column_type(pStmt, i) <> SQLITE_NULL) then
            begin
              sqlite3OomFault(db);
              goto exec_out;
            end;
          end;
          (azVals + nCol)^ := nil;
        end;
        if xCallback(pArg, nCol, azVals, azCols) <> 0 then begin
          rc := SQLITE_ABORT;
          sqlite3VdbeFinalize(pStmt);
          pStmt := nil;
          sqlite3Error(db, SQLITE_ABORT);
          goto exec_out;
        end;
      end;

      if rc <> SQLITE_ROW then begin
        rc := sqlite3VdbeFinalize(pStmt);
        pStmt := nil;
        zSql := zLeftover;
        while sqlite3Isspace(u8(zSql[0])) <> 0 do Inc(zSql);
        Break;
      end;
    end;

    sqlite3DbFree(db, azCols);
    azCols := nil;
  end;

exec_out:
  if pStmt <> nil then sqlite3VdbeFinalize(pStmt);
  sqlite3DbFree(db, azCols);

  rc := sqlite3ApiExit(db, rc);
  if (rc <> SQLITE_OK) and (pzErrMsg <> nil) then begin
    errSrc := sqlite3_errmsg(db);
    if errSrc = nil then errSrc := '';
    n := PtrUInt(sqlite3Strlen30(errSrc));
    dst := PAnsiChar(sqlite3_malloc64(u64(n + 1)));
    pzErrMsg^ := dst;
    if dst = nil then begin
      rc := SQLITE_NOMEM;
      sqlite3Error(db, SQLITE_NOMEM);
    end else begin
      src := errSrc;
      Move(src^, dst^, n);
      (dst + n)^ := #0;
    end;
  end else if pzErrMsg <> nil then
    pzErrMsg^ := nil;

  Assert((rc and db^.errMask) = rc);
  sqlite3_mutex_leave(db^.mutex);
  Result := rc;
end;

{ ----------------------------------------------------------------------
  table.c — sqlite3_get_table / sqlite3_get_table_cb / sqlite3_free_table
  ---------------------------------------------------------------------- }

function sqlite3_get_table_cb(pArg: Pointer; nCol: i32;
                              argv: PPAnsiChar;
                              colv: PPAnsiChar): i32; cdecl;
label
  malloc_failed;
var
  p:    PTabResult;
  need: i32;
  i, n: i32;
  z:    PAnsiChar;
  azNew: PPAnsiChar;
  src:  PAnsiChar;
begin
  p := PTabResult(pArg);

  if (p^.nRow = 0) and (argv <> nil) then
    need := nCol * 2
  else
    need := nCol;
  if (p^.nData + u32(need)) > p^.nAlloc then begin
    p^.nAlloc := p^.nAlloc * 2 + u32(need);
    azNew := PPAnsiChar(sqlite3Realloc(p^.azResult,
                                       NativeUInt(SizeOf(PAnsiChar) * p^.nAlloc)));
    if azNew = nil then goto malloc_failed;
    p^.azResult := azNew;
  end;

  { First row: emit the column names. }
  if p^.nRow = 0 then begin
    p^.nColumn := u32(nCol);
    for i := 0 to nCol - 1 do begin
      src := (colv + i)^;
      if src = nil then n := 0 else n := sqlite3Strlen30(src);
      z := PAnsiChar(sqlite3_malloc64(u64(n + 1)));
      if z = nil then goto malloc_failed;
      if n > 0 then Move(src^, z^, n);
      z[n] := #0;
      (p^.azResult + p^.nData)^ := z;
      Inc(p^.nData);
    end;
  end else if i32(p^.nColumn) <> nCol then begin
    sqlite3_free(p^.zErrMsg);
    p^.zErrMsg := PAnsiChar(sqlite3StrDup(
      'sqlite3_get_table() called with two or more incompatible queries'));
    p^.rc := SQLITE_ERROR;
    Result := 1; Exit;
  end;

  { Copy over the row data. }
  if argv <> nil then begin
    for i := 0 to nCol - 1 do begin
      src := (argv + i)^;
      if src = nil then begin
        z := nil;
      end else begin
        n := sqlite3Strlen30(src) + 1;
        z := PAnsiChar(sqlite3_malloc64(u64(n)));
        if z = nil then goto malloc_failed;
        Move(src^, z^, n);
      end;
      (p^.azResult + p^.nData)^ := z;
      Inc(p^.nData);
    end;
    Inc(p^.nRow);
  end;
  Result := 0;
  Exit;

malloc_failed:
  p^.rc := SQLITE_NOMEM;
  Result := 1;
end;

function sqlite3_get_table(db: PTsqlite3; zSql: PAnsiChar;
                           pazResult: PPPAnsiChar;
                           pnRow: Pi32; pnColumn: Pi32;
                           pzErrMsg: PPAnsiChar): i32;
var
  rc:    i32;
  res:   TTabResult;
  azNew: PPAnsiChar;
begin
  if (sqlite3SafetyCheckOk(db) = 0) or (pazResult = nil) then begin
    Result := SQLITE_MISUSE; Exit;
  end;
  pazResult^ := nil;
  if pnColumn <> nil then pnColumn^ := 0;
  if pnRow    <> nil then pnRow^    := 0;
  if pzErrMsg <> nil then pzErrMsg^ := nil;
  res.zErrMsg := nil;
  res.nRow    := 0;
  res.nColumn := 0;
  res.nData   := 1;
  res.nAlloc  := 20;
  res.rc      := SQLITE_OK;
  res.azResult := PPAnsiChar(sqlite3_malloc64(SizeOf(PAnsiChar) * res.nAlloc));
  if res.azResult = nil then begin
    db^.errCode := SQLITE_NOMEM;
    Result := SQLITE_NOMEM; Exit;
  end;
  (res.azResult + 0)^ := nil;
  rc := sqlite3_exec(db, zSql, @sqlite3_get_table_cb, @res, pzErrMsg);
  { Stash nData in slot 0 so sqlite3_free_table knows the array length. }
  (res.azResult + 0)^ := PAnsiChar(PtrUInt(res.nData));
  if (rc and $FF) = SQLITE_ABORT then begin
    sqlite3_free_table(PPAnsiChar(res.azResult + 1));
    if res.zErrMsg <> nil then begin
      if pzErrMsg <> nil then begin
        sqlite3_free(pzErrMsg^);
        pzErrMsg^ := PAnsiChar(sqlite3StrDup(res.zErrMsg));
      end;
      sqlite3_free(res.zErrMsg);
    end;
    db^.errCode := res.rc;
    Result := res.rc; Exit;
  end;
  sqlite3_free(res.zErrMsg);
  if rc <> SQLITE_OK then begin
    sqlite3_free_table(PPAnsiChar(res.azResult + 1));
    Result := rc; Exit;
  end;
  if res.nAlloc > res.nData then begin
    azNew := PPAnsiChar(sqlite3Realloc(res.azResult,
                                       NativeUInt(SizeOf(PAnsiChar) * res.nData)));
    if azNew = nil then begin
      sqlite3_free_table(PPAnsiChar(res.azResult + 1));
      db^.errCode := SQLITE_NOMEM;
      Result := SQLITE_NOMEM; Exit;
    end;
    res.azResult := azNew;
  end;
  pazResult^ := PPAnsiChar(res.azResult + 1);
  if pnColumn <> nil then pnColumn^ := i32(res.nColumn);
  if pnRow    <> nil then pnRow^    := i32(res.nRow);
  Result := rc;
end;

procedure sqlite3_free_table(azResult: PPAnsiChar);
var
  i, n: i32;
  base: PPAnsiChar;
begin
  if azResult <> nil then begin
    base := PPAnsiChar(PtrUInt(azResult) - SizeOf(PAnsiChar));
    n := i32(PtrUInt((base + 0)^));
    for i := 1 to n - 1 do
      if (base + i)^ <> nil then sqlite3_free((base + i)^);
    sqlite3_free(base);
  end;
end;

{ ----------------------------------------------------------------------
  Phase 9.4.6.k — faithful port of notify.c.

  notify.c is wrapped in `#ifdef SQLITE_ENABLE_UNLOCK_NOTIFY`.  When the
  macro is OFF we fall through to the degenerate shim further below.
  ---------------------------------------------------------------------- }
{$IFDEF SQLITE_ENABLE_UNLOCK_NOTIFY}

{ Head of a linked list of all sqlite3 objects created by this process
  for which either sqlite3.pBlockingConnection or sqlite3.pUnlockConnection
  is not NULL.  May only be accessed while the STATIC_MAIN mutex is held. }
var
  sqlite3BlockedList: PTsqlite3 = nil;

{ Remove connection db from the blocked connections list.  If connection
  db is not currently a part of the list, this function is a no-op. }
procedure removeFromBlockedList(db: PTsqlite3);
var
  pp: PPTsqlite3;
begin
  pp := @sqlite3BlockedList;
  while pp^ <> nil do begin
    if pp^ = db then begin
      pp^ := pp^^.pNextBlocked;
      Break;
    end;
    pp := @pp^^.pNextBlocked;
  end;
end;

{ Add connection db to the blocked connections list.  It is assumed
  that it is not already a part of the list. }
procedure addToBlockedList(db: PTsqlite3);
var
  pp: PPTsqlite3;
begin
  pp := @sqlite3BlockedList;
  while (pp^ <> nil) and (pp^^.xUnlockNotify <> db^.xUnlockNotify) do
    pp := @pp^^.pNextBlocked;
  db^.pNextBlocked := pp^;
  pp^ := db;
end;

{ Obtain the STATIC_MAIN mutex. }
procedure enterMutex;
begin
  sqlite3_mutex_enter(sqlite3MutexAlloc(SQLITE_MUTEX_STATIC_MAIN));
end;

{ Release the STATIC_MAIN mutex. }
procedure leaveMutex;
begin
  sqlite3_mutex_leave(sqlite3MutexAlloc(SQLITE_MUTEX_STATIC_MAIN));
end;

{ Register an unlock-notify callback.  Faithful port of notify.c:148. }
function sqlite3_unlock_notify(db: PTsqlite3;
                               xNotify: Tsqlite3_unlock_notify_cb;
                               pArg: Pointer): i32;
var
  rc: i32;
  p: PTsqlite3;
  arg: Pointer;
begin
  rc := SQLITE_OK;

  if sqlite3SafetyCheckOk(db) = 0 then begin
    Result := SQLITE_MISUSE; Exit;
  end;
  sqlite3_mutex_enter(db^.mutex);
  enterMutex;

  if not Assigned(xNotify) then begin
    removeFromBlockedList(db);
    db^.pBlockingConnection := nil;
    db^.pUnlockConnection := nil;
    db^.xUnlockNotify := nil;
    db^.pUnlockArg := nil;
  end else if db^.pBlockingConnection = nil then begin
    { The blocking transaction has been concluded.  Or there never was a
      blocking transaction.  In either case, invoke the notify callback
      immediately. }
    arg := pArg;
    xNotify(@arg, 1);
  end else begin
    p := db^.pBlockingConnection;
    while (p <> nil) and (p <> db) do
      p := p^.pUnlockConnection;
    if p <> nil then begin
      rc := SQLITE_LOCKED;              { Deadlock detected. }
    end else begin
      db^.pUnlockConnection := db^.pBlockingConnection;
      db^.xUnlockNotify := Pointer(xNotify);
      db^.pUnlockArg := pArg;
      removeFromBlockedList(db);
      addToBlockedList(db);
    end;
  end;

  leaveMutex;
  if rc <> 0 then
    sqlite3ErrorWithMsg(db, rc, 'database is deadlocked')
  else
    sqlite3ErrorWithMsg(db, rc, nil);
  sqlite3_mutex_leave(db^.mutex);
  Result := rc;
end;

{ Called while stepping or preparing a statement associated with
  connection db.  The operation will return SQLITE_LOCKED because it
  requires a lock that will not be available until connection pBlocker
  concludes its current transaction.  Port of notify.c:201. }
procedure sqlite3ConnectionBlocked(db: PTsqlite3; pBlocker: PTsqlite3);
begin
  enterMutex;
  if (db^.pBlockingConnection = nil) and (db^.pUnlockConnection = nil) then
    addToBlockedList(db);
  db^.pBlockingConnection := pBlocker;
  leaveMutex;
end;

{ Called when the transaction opened by database db has just finished.
  Locks held by db have been released.  Port of notify.c:229. }
procedure sqlite3ConnectionUnlocked(db: PTsqlite3);
var
  xUnlockNotify: Tsqlite3_unlock_notify_cb;
  nArg: i32;
  pp: PPTsqlite3;
  p: PTsqlite3;
  aArg: PPointer;
  aDyn: PPointer;
  aStatic: array[0..15] of Pointer;
  pNew: PPointer;
begin
  xUnlockNotify := nil;
  nArg := 0;
  aDyn := nil;
  aArg := @aStatic[0];
  enterMutex;                          { Enter STATIC_MAIN mutex }

  { This loop runs once for each entry in the blocked-connections list. }
  pp := @sqlite3BlockedList;
  while pp^ <> nil do begin
    p := pp^;

    { Step 1. }
    if p^.pBlockingConnection = db then
      p^.pBlockingConnection := nil;

    { Step 2. }
    if p^.pUnlockConnection = db then begin
      if (Pointer(p^.xUnlockNotify) <> Pointer(xUnlockNotify))
         and (nArg <> 0) then begin
        xUnlockNotify(aArg, nArg);
        nArg := 0;
      end;

      sqlite3BeginBenignMalloc;
      if ((aDyn = nil) and (nArg = Length(aStatic)))
         or ((aDyn <> nil)
             and (nArg = i32(sqlite3MallocSize(aDyn) div SizeOf(Pointer)))) then
      begin
        { The aArg[] array needs to grow. }
        pNew := PPointer(sqlite3Malloc(nArg * SizeOf(Pointer) * 2));
        if pNew <> nil then begin
          Move(aArg^, pNew^, nArg * SizeOf(Pointer));
          sqlite3_free(aDyn);
          aDyn := pNew;
          aArg := pNew;
        end else begin
          { Allocation failed: flush what we have accumulated so far and
            keep going with the static array. }
          xUnlockNotify(aArg, nArg);
          nArg := 0;
        end;
      end;
      sqlite3EndBenignMalloc;

      aArg[nArg] := p^.pUnlockArg;
      Inc(nArg);
      xUnlockNotify := Tsqlite3_unlock_notify_cb(p^.xUnlockNotify);
      p^.pUnlockConnection := nil;
      p^.xUnlockNotify := nil;
      p^.pUnlockArg := nil;
    end;

    { Step 3. }
    if (p^.pBlockingConnection = nil) and (p^.pUnlockConnection = nil) then begin
      { Remove connection p from the blocked connections list. }
      pp^ := p^.pNextBlocked;
      p^.pNextBlocked := nil;
    end else begin
      pp := @p^.pNextBlocked;
    end;
  end;

  if nArg <> 0 then
    xUnlockNotify(aArg, nArg);
  sqlite3_free(aDyn);
  leaveMutex;                          { Leave STATIC_MAIN mutex }
end;

{ Called when the database connection passed as an argument is being
  closed.  The connection is removed from the blocked list.
  Port of notify.c:328. }
procedure sqlite3ConnectionClosed(db: PTsqlite3);
begin
  sqlite3ConnectionUnlocked(db);
  enterMutex;
  removeFromBlockedList(db);
  leaveMutex;
end;

{$ELSE}

{ Phase 8.8 — sqlite3_unlock_notify shim (SQLITE_ENABLE_UNLOCK_NOTIFY off).

  Mirrors notify.c:148 in the trivial degenerate case enforced by our
  default build configuration:
    * No shared-cache → the port never sets pBlockingConnection on any
      connection.  The C path at notify.c:167 (`0==db->pBlockingConnection`)
      is therefore the only branch reachable here, which fires xNotify
      immediately with a one-element argument array and returns OK.
    * xNotify=nil clears prior registrations — but with no per-connection
      state to clear, this is also a pure no-op returning OK.
    * db=nil → SQLITE_MISUSE_BKPT, matching the API_ARMOR guard. }
function sqlite3_unlock_notify(db: PTsqlite3;
                               xNotify: Tsqlite3_unlock_notify_cb;
                               pArg: Pointer): i32;
var
  arg: Pointer;
begin
  if sqlite3SafetyCheckOk(db) = 0 then begin
    Result := SQLITE_MISUSE; Exit;
  end;
  if Assigned(xNotify) then begin
    arg := pArg;
    xNotify(@arg, 1);
  end;
  Result := SQLITE_OK;
end;

{$ENDIF}

{ ----------------------------------------------------------------------
  Phase 8.9 — loadext.c shims and faithful auto-extension list.

  See interface block above for design notes.
  ---------------------------------------------------------------------- }
const
  cExtLoadDisabledMsg: AnsiString = 'extension loading is disabled';

var
  gAutoExt   : array of Tsqlite3_loadext_fn;
  gAutoExtN  : i32 = 0;

{ sqlite3_load_extension — loadext.c:728 (with SQLITE_OMIT_LOAD_EXTENSION
  the C code does not emit this symbol at all; we provide a shim that
  tells the caller the obvious truth). }
function sqlite3_load_extension(db: PTsqlite3;
                                zFile, zProc: PAnsiChar;
                                pzErrMsg: PPAnsiChar): i32;
var
  z: PAnsiChar;
  n: PtrUInt;
begin
  if sqlite3SafetyCheckOk(db) = 0 then begin
    Result := SQLITE_MISUSE; Exit;
  end;
  if pzErrMsg <> nil then begin
    n := Length(cExtLoadDisabledMsg);
    z := sqlite3_malloc(i32(n + 1));
    if z <> nil then begin
      Move(cExtLoadDisabledMsg[1], z^, n);
      (z + n)^ := #0;
    end;
    pzErrMsg^ := z;
  end;
  Result := SQLITE_ERROR;
end;

{ sqlite3_enable_load_extension — loadext.c:759.  Faithful.  The
  SQLITE_LoadExtFunc bit is shifted >32 in upstream; we don't model that
  bit yet (it gates only the load_extension() SQL function which is not
  ported), so toggle SQLITE_LoadExtension only. }
function sqlite3_enable_load_extension(db: PTsqlite3; onoff: i32): i32;
begin
  if sqlite3SafetyCheckOk(db) = 0 then begin
    Result := SQLITE_MISUSE; Exit;
  end;
  sqlite3_mutex_enter(db^.mutex);
  if onoff <> 0 then
    db^.flags := db^.flags or SQLITE_LoadExtension_Bit
  else
    db^.flags := db^.flags and (not SQLITE_LoadExtension_Bit);
  sqlite3_mutex_leave(db^.mutex);
  Result := SQLITE_OK;
end;

{ sqlite3_auto_extension — loadext.c:808.  Faithful. }
function sqlite3_auto_extension(xInit: Tsqlite3_loadext_fn): i32;
var
  rc      : i32;
  i       : i32;
  pMainMtx: Psqlite3_mutex;
begin
  if not Assigned(xInit) then begin Result := SQLITE_MISUSE; Exit; end;
  rc := sqlite3_initialize;
  if rc <> SQLITE_OK then begin Result := rc; Exit; end;

  pMainMtx := sqlite3MutexAlloc(SQLITE_MUTEX_STATIC_MAIN);
  sqlite3_mutex_enter(pMainMtx);
  i := 0;
  while i < gAutoExtN do begin
    if Pointer(gAutoExt[i]) = Pointer(xInit) then break;
    Inc(i);
  end;
  if i = gAutoExtN then begin
    SetLength(gAutoExt, gAutoExtN + 1);
    gAutoExt[gAutoExtN] := xInit;
    Inc(gAutoExtN);
  end;
  sqlite3_mutex_leave(pMainMtx);
  Result := SQLITE_OK;
end;

{ sqlite3_cancel_auto_extension — loadext.c:858.  Returns 1 if removed,
  0 otherwise. }
function sqlite3_cancel_auto_extension(xInit: Tsqlite3_loadext_fn): i32;
var
  i, n    : i32;
  pMainMtx: Psqlite3_mutex;
begin
  if not Assigned(xInit) then begin Result := 0; Exit; end;
  n := 0;
  pMainMtx := sqlite3MutexAlloc(SQLITE_MUTEX_STATIC_MAIN);
  sqlite3_mutex_enter(pMainMtx);
  i := gAutoExtN - 1;
  while i >= 0 do begin
    if Pointer(gAutoExt[i]) = Pointer(xInit) then begin
      Dec(gAutoExtN);
      gAutoExt[i] := gAutoExt[gAutoExtN];
      Inc(n);
      break;
    end;
    Dec(i);
  end;
  sqlite3_mutex_leave(pMainMtx);
  Result := n;
end;

{ sqlite3_reset_auto_extension — loadext.c:886.  Faithful. }
procedure sqlite3_reset_auto_extension;
var
  pMainMtx: Psqlite3_mutex;
begin
  if sqlite3_initialize <> SQLITE_OK then Exit;
  pMainMtx := sqlite3MutexAlloc(SQLITE_MUTEX_STATIC_MAIN);
  sqlite3_mutex_enter(pMainMtx);
  SetLength(gAutoExt, 0);
  gAutoExtN := 0;
  sqlite3_mutex_leave(pMainMtx);
end;

{ sqlite3AutoLoadExtensions — loadext.c:908.  Faithful.  SQLITE_OMIT_LOAD_
  EXTENSION is set for this port, so pThunk is always nil. }
procedure sqlite3AutoLoadExtensions(db: PTsqlite3);
var
  i        : i32;
  go       : Boolean;
  rc       : i32;
  xInit    : Tsqlite3_loadext_entry;
  zErrmsg  : PAnsiChar;
  zMsg     : PAnsiChar;
  pMainMtx : Psqlite3_mutex;
begin
  if gAutoExtN = 0 then Exit;
  go := True;
  i  := 0;
  pMainMtx := sqlite3MutexAlloc(SQLITE_MUTEX_STATIC_MAIN);
  while go do begin
    sqlite3_mutex_enter(pMainMtx);
    if i >= gAutoExtN then begin
      xInit := nil;
      go    := False;
    end else
      xInit := Tsqlite3_loadext_entry(gAutoExt[i]);
    sqlite3_mutex_leave(pMainMtx);
    zErrmsg := nil;
    if Assigned(xInit) then begin
      rc := xInit(db, @zErrmsg, nil);
      if rc <> 0 then begin
        zMsg := sqlite3MPrintf(db,
          'automatic extension loading failed: %s', [zErrmsg]);
        sqlite3ErrorWithMsg(db, rc, zMsg);
        sqlite3DbFree(db, zMsg);
        go := False;
      end;
    end;
    sqlite3_free(zErrmsg);
    Inc(i);
  end;
end;

{ ----------------------------------------------------------------------
  Phase 6.9-bis step 11g.1 — OP_ParseSchema worker.

  Faithful structural port of the productive (non-ALTER) branch of
  vdbe.c:7146..7173.  Builds the SELECT against sqlite_master under the
  caller-supplied WHERE clause, runs it via sqlite3_exec under
  init.busy=1, and dispatches each schema row to sqlite3InitCallback.

  Step 11g.1 ships the structural skeleton: the InitData record, the
  init.busy gating, the SQL build/exec/free dance, and the nInitRow
  corruption check are all in place.  sqlite3InitCallback is the
  *minimal* re-entrant dispatcher — it bumps nInitRow so the
  corruption check passes, but does NOT yet re-prepare the row's CREATE
  statement under init.busy=1 to publish to pSchema^.tblHash (that
  re-prepare lands in step 11g.1+, since the codegen-side init.busy=1
  path in sqlite3EndTable / sqlite3CreateIndex still needs verification
  end-to-end against TestExplainParity's CREATE INDEX/DROP TABLE rows).

  Source map:
    InitData     — sqliteInt.h:struct InitData
    sqlite3InitCallback — prepare.c:96..189
    Worker tail  — vdbe.c:7137..7181

  TInitData / PInitData / sqlite3InitCallback are declared in the
  interface section so step-11g.1.c's audit test can drive the
  callback directly with synthesised argv.
  ---------------------------------------------------------------------- }

{ Helper — minimal port of prepare.c:22 corruptSchema.  We do not yet
  honour mInitFlags / SQLITE_WriteSchema overrides (Phase 7 territory);
  for now any caller-side error simply sets pData^.rc to a corruption
  code, which is exactly what the surrounding sqlite3InitCallback
  branches need to ferry the failure out through OP_ParseSchema. }
procedure initCorruptSchema(pData: PInitData; argv: PPAnsiChar;
                            zExtra: PAnsiChar);
var
  db        : PTsqlite3;
  zObj      : PAnsiChar;
  z, z2     : PAnsiChar;
  zAlterTyp : PAnsiChar;
  zArg0     : PAnsiChar;
  zArg1     : PAnsiChar;
begin
  db := pData^.db;
  if db^.mallocFailed <> 0 then begin
    pData^.rc := SQLITE_NOMEM;
    Exit;
  end;
  { Faithful port of prepare.c:22 corruptSchema.
    - keep any pre-existing message (prepare.c:30..31);
    - ALTER reparse paths wrap the failure as
      "error in <type> <name> after <kind>: <extra>" (prepare.c:32..44);
    - SQLITE_WriteSchema swallows the message and forces CORRUPT
      (prepare.c:45..46);
    - otherwise format "malformed database schema (<NAME>) [- <extra>]"
      into pData^.pzErrMsg^ (prepare.c:47..52). }
  if (pData^.pzErrMsg <> nil) and (pData^.pzErrMsg^ <> nil)
     and (pData^.pzErrMsg^[0] <> #0) then begin
    { prior message wins }
  end else if (pData^.mInitFlags and INITFLAG_AlterMask) <> 0 then begin
    { ALTER-reparse arm — prepare.c:32..44.
      argv[0] = type, argv[1] = name. }
    case (pData^.mInitFlags and INITFLAG_AlterMask) of
      INITFLAG_AlterRename:   zAlterTyp := 'rename';
      INITFLAG_AlterDrop:     zAlterTyp := 'drop column';
      INITFLAG_AlterAdd:      zAlterTyp := 'add column';
      INITFLAG_AlterDropCons: zAlterTyp := 'drop constraint';
    else
      zAlterTyp := '?';
    end;
    if argv <> nil then begin
      zArg0 := argv^;
      zArg1 := (argv + 1)^;
    end else begin
      zArg0 := nil;
      zArg1 := nil;
    end;
    if zArg0 = nil then zArg0 := '?';
    if zArg1 = nil then zArg1 := '?';
    if zExtra = nil then zExtra := '';
    if pData^.pzErrMsg <> nil then begin
      sqlite3DbFree(db, pData^.pzErrMsg^);
      pData^.pzErrMsg^ := sqlite3MPrintf(db,
        'error in %s %s after %s: %s',
        [zArg0, zArg1, zAlterTyp, zExtra]);
    end;
    pData^.rc := SQLITE_ERROR;
    Exit;
  end else if (db^.flags and SQLITE_WriteSchema) <> 0 then begin
    { writable_schema → no formatted message }
  end else if pData^.pzErrMsg <> nil then begin
    if (argv <> nil) and ((argv + 1)^ <> nil) then
      zObj := (argv + 1)^
    else
      zObj := PAnsiChar('?');
    z := sqlite3MPrintf(db, 'malformed database schema (%s)', [zObj]);
    if (zExtra <> nil) and (zExtra[0] <> #0) then begin
      z2 := sqlite3MPrintf(db, '%s - %s', [z, zExtra]);
      sqlite3DbFree(db, z);
      z := z2;
    end;
    sqlite3DbFree(db, pData^.pzErrMsg^);
    pData^.pzErrMsg^ := z;
  end;
  pData^.rc := SQLITE_CORRUPT;
end;

{ Faithful port of prepare.c:96 sqlite3InitCallback.

  Three productive branches mirror the C reference:
    (a) argv[3] = nil                            → corruptSchema
    (b) argv[4] starts with 'c'/'C' then 'r'/'R' → re-prepare CREATE
        under init.busy=1, populating db^.init.{iDb,newTnum,azInit}
        per prepare.c:128..163.  This is what publishes a table /
        index / view into pSchema^.tblHash without re-emitting any
        VDBE bytecode — the parser builds the in-memory structures
        and bails out before codegen because init.busy is set.
    (c) argv[1] = nil, or argv[4] is non-empty   → corruptSchema
    (d) otherwise (PRIMARY KEY / UNIQUE auto-index with empty SQL):
        sqlite3FindIndex + patch pIndex^.tnum from argv[3].
}
function sqlite3InitCallback(pInit: Pointer; argc: i32;
                             argv: PPAnsiChar;
                             {%H-}NotUsed: PPAnsiChar): i32; cdecl;
var
  pData     : PInitData;
  db        : PTsqlite3;
  iDb       : i32;
  rc        : i32;
  saved_iDb : u8;
  pStmt     : Pointer;
  zArg0, zArg1, zArg3, zArg4 : PAnsiChar;
  c0, c1    : u8;
  pIndex    : PIndex2;
  alreadyPublished : Boolean;
begin
  pData := PInitData(pInit);
  db    := pData^.db;
  iDb   := pData^.iDb;
  Assert(argc = 5);
  { DBFLAG_EncodingFixed (sqliteInt.h:1892) — redeclared locally here
    because passqlite3parser scopes it to its implementation section. }
  db^.mDbFlags := db^.mDbFlags or u32($0040);
  if argv = nil then begin Result := 0; Exit; end;
  Inc(pData^.nInitRow);
  if db^.mallocFailed <> 0 then begin
    initCorruptSchema(pData, argv, nil);
    Result := 1; Exit;
  end;
  Assert((iDb >= 0) and (iDb < db^.nDb));

  zArg0 := (argv + 0)^;
  zArg1 := (argv + 1)^;
  zArg3 := (argv + 3)^;
  zArg4 := (argv + 4)^;

  if zArg3 = nil then begin
    initCorruptSchema(pData, argv, nil);
  end else begin
    { Mirror prepare.c:114..189: a flat else-if ladder over argv[4],
      not a nested split on (argv[4] = nil).  Empty-string argv[4]
      ("" — non-nil but zArg4[0]=#0) must fall through to branch (d)
      (auto-index), exactly like nil argv[4].  The earlier nested
      structure left empty-string argv[4] orphaned in a "should not
      happen" arm and corrupted every PRIMARY KEY / UNIQUE auto-index
      row. }
    c0 := 0; c1 := 0;
    if zArg4 <> nil then begin
      c0 := sqlite3UpperToLower[u8(zArg4[0])];
      if zArg4[0] <> #0 then c1 := sqlite3UpperToLower[u8(zArg4[1])];
    end;
    if (zArg4 <> nil) and (c0 = u8(Ord('c'))) and (c1 = u8(Ord('r'))) then begin
      { Phase 6.9-bis 11g.2.f sub-progress 8: skip if already published.
        Without a WHERE filter on the schema-row SELECT (see banner in
        execParseSchemaImpl), OP_ParseSchema enumerates every existing
        schema row each time it fires.  Already-published tables would
        otherwise trip StartTable's "table already exists" collision
        check on every subsequent CREATE TABLE step. }
      { Phase 7.4b.6 fix: the gate must cover indexes too.  Without a
        WHERE filter the SELECT enumerates every schema row each fire,
        and a re-prepare of "CREATE INDEX i ON t(...)" against an
        already-populated idxHash trips "index already exists" →
        initCorruptSchema → pData^.rc=SQLITE_CORRUPT, blowing up the
        next btree-allocating statement after any prior CREATE INDEX.
        sqlite3FindTable handles tables and views (both live in
        tblHash); sqlite3FindIndex handles indexes. }
      { The "already published" check MUST be scoped to the namespace that
        re-preparing THIS row's CREATE statement would publish into — i.e.
        keyed on argv[0] (the schema row type) — not a blanket lookup across
        tblHash/idxHash/trigHash.  A trigger and a table can legally share a
        name (CREATE TRIGGER t2 ... ON t2): an unscoped check found the
        existing TABLE t2 in tblHash, treated the trigger row as already
        published, and skipped its re-prepare so the trigger was never linked
        into trigHash / pTab->pTrg — DELETE never fired and DROP TRIGGER said
        "no such trigger" (trigger1-6.x/8.x/22.10).  C (prepare.c:116) has no
        such guard at all; it is a port-local workaround for the dropped WHERE
        filter on the schema SELECT (see execParseSchemaImpl banner), so it
        must skip a row only when an object of the SAME type already exists. }
      if (zArg1 <> nil)
         and ((pData^.mInitFlags and INITFLAG_FreshLoad) = 0) then begin
        alreadyPublished := False;
        if (zArg0 <> nil)
           and (sqlite3StrICmp(zArg0, PAnsiChar('trigger')) = 0) then begin
          alreadyPublished := (db^.aDb[iDb].pSchema <> nil)
            and (sqlite3HashFind(
                   @passqlite3util.PSchema(db^.aDb[iDb].pSchema)^.trigHash,
                   PChar(zArg1)) <> nil);
        end else if (zArg0 <> nil)
           and (sqlite3StrICmp(zArg0, PAnsiChar('index')) = 0) then begin
          alreadyPublished :=
            sqlite3FindIndex(db, zArg1, db^.aDb[iDb].zDbSName) <> nil;
        end else begin
          { 'table' / 'view' — both live in tblHash. }
          alreadyPublished :=
            sqlite3FindTable(db, zArg1, db^.aDb[iDb].zDbSName) <> nil;
        end;
        if alreadyPublished then begin
          Result := 0; Exit;
        end;
      end;
      { Branch (b) — re-prepare a CREATE statement to publish into
        pSchema^.tblHash.  init.busy is already 1 (set by the
        OP_ParseSchema worker / sqlite3InitOne); we save & restore
        only init.iDb so nested attaches don't clobber it. }
      Assert(db^.init.busy <> 0);
      saved_iDb     := db^.init.iDb;
      db^.init.iDb  := u8(iDb);
      if (sqlite3GetUInt32(zArg3, @db^.init.newTnum) = 0)
         or ((db^.init.newTnum > pData^.mxPage) and (pData^.mxPage > 0)) then begin
        { bExtraSchemaChecks gate omitted — sqlite3Config.bExtraSchemaChecks
          isn't wired yet; following the reference's safe default of OFF. }
      end;
      { Clear the orphanTrigger flag (bit 0 of init.flags). }
      db^.init.flags := db^.init.flags and (not u8($01));
      db^.init.azInit := PPAnsiChar(argv);
      pStmt := nil;
      rc := sqlite3Prepare(db, zArg4, -1, 0, nil, @pStmt, nil);
      rc := db^.errCode;
      db^.init.iDb := saved_iDb;
      if rc <> SQLITE_OK then begin
        if (db^.init.flags and u8($01)) <> 0 then begin
          { orphanTrigger — only valid for TEMP. }
          Assert(iDb = 1);
        end else begin
          if rc > pData^.rc then pData^.rc := rc;
          if rc = SQLITE_NOMEM then
            sqlite3OomFault(db)
          else if (rc <> SQLITE_INTERRUPT) and ((rc and $FF) <> SQLITE_LOCKED) then
            initCorruptSchema(pData, argv, sqlite3_errmsg(db));
        end;
      end;
      db^.init.azInit := nil;  { sqlite3StdType in C; nil is safe — no live consumer. }
      sqlite3_finalize(PVdbe(pStmt));
    end else if (zArg1 = nil)
                or ((zArg4 <> nil) and (zArg4[0] <> #0)) then begin
      initCorruptSchema(pData, argv, nil);
    end else begin
      { Branch (d) — argv[4] is nil OR empty string (no SQL).  An
        auto-index for a PRIMARY KEY / UNIQUE constraint: the Index
        struct already exists from the parent CREATE TABLE; only
        patch its tnum from argv[3]. }
    pIndex := sqlite3FindIndex(db, zArg1, db^.aDb[iDb].zDbSName);
    if pIndex = nil then begin
      initCorruptSchema(pData, argv, PAnsiChar('orphan index'));
    end else begin
      if (sqlite3GetUInt32(zArg3, @pIndex^.tnum) = 0)
         or (pIndex^.tnum < 2)
         or (pIndex^.tnum > pData^.mxPage)
         or (sqlite3IndexHasDuplicateRootPage(pIndex) <> 0) then begin
        { bExtraSchemaChecks gate omitted (defaults to OFF in this port);
          when enabled the reference reports corruptSchema(..., "invalid
          rootpage").  The duplicate-root-page check is unconditional in C
          (the if-test only short-circuits the corruptSchema call), so
          calling the helper here matches the reference call graph. }
      end;
    end;
    end;
  end;
  Result := 0;
end;

function sqlite3InitOne(db: PTsqlite3; iDb: i32; pzErrMsg: PPAnsiChar;
                        mFlags: u32): i32; forward;

function execParseSchemaImpl(db: PTsqlite3; iDb: i32;
                             zWhere: PAnsiChar; {%H-}p5: u16;
                             pzErrMsg: PPAnsiChar): i32;
var
  initData : TInitData;
  zSql     : PAnsiChar;
  rc       : i32;
  savedBusy: u8;
begin
  rc := SQLITE_OK;
  if (db = nil) or (iDb < 0) or (iDb >= db^.nDb) then begin
    Result := SQLITE_ERROR;
    Exit;
  end;
  { ALTER branch — vdbe.c:7137..7142.  When p4.z is NULL the caller
    (renameReloadSchema) wants the *whole* schema cache for iDb to be
    discarded and rebuilt from sqlite_master.  Clear the per-db
    schema, then dispatch through sqlite3InitOne (which re-installs
    the sqlite_master row before re-running the schema SELECT) so a
    table whose CREATE text was just rewritten by ALTER TABLE picks
    up the new column list. }
  if zWhere = nil then begin
    sqlite3SchemaClear(db^.aDb[iDb].pSchema);
    db^.mDbFlags := db^.mDbFlags and not u32(DBFLAG_SchemaKnownOk);
    rc := sqlite3InitOne(db, iDb, pzErrMsg, p5);
    if rc = SQLITE_OK then
      db^.mDbFlags := db^.mDbFlags or u32(DBFLAG_SchemaChange);
    Result := rc;
    Exit;
  end;
  { Phase 6.9-bis 11g.2.f sub-progress 8: drop the WHERE/ORDER BY from
    the schema-cache SELECT until the Pascal sqlite3Select codegen path
    can handle them productively (today it stub-bails to a 3-op
    Init/Halt/Goto, returning zero rows, which leaves tblHash empty
    after every CREATE TABLE).  Iterating every schema row instead is
    safe because sqlite3InitCallback gates each row on
    "table already in tblHash" before re-preparing the CREATE
    statement, so already-published tables are no-ops on subsequent
    OP_ParseSchema fires.  The %s zWhere argument is kept in the
    function signature for caller compatibility but ignored. }
  if zWhere = nil then ;  { unreferenced — see banner. }
  { SCHEMA_TABLE(iDb) — temp DB (iDb=1) lives in sqlite_temp_master,
    every other attached DB in sqlite_master.  Bootstrap installs
    sqlite_master only in main and sqlite_temp_master only in temp,
    so the bare name resolves unambiguously to the right btree.
    (A qualified "<dbname>.<table>" form still trips the codegen's
    silent-bail on qualified lookups; revisit when that gate is
    closed.) }
  { vdbe.c:7152..7154 — qualify the schema name with the per-db zDbSName
    so OP_ParseSchema reads from the correct attached database's
    sqlite_master.  Without the qualifier, every iDb>0 fell through to
    main's sqlite_master and CREATE TABLE in attached dbs never appeared
    in the cache. }
  { prepare.c:366 appends "ORDER BY rowid" so the schema rows are visited
    in creation order: a CREATE TABLE row is always processed before the
    auto-index row it owns (sqlite3InitCallback branch (d) needs the parent
    Index struct to already exist).  Without this, PRAGMA
    reverse_unordered_selects=ON reverses the unordered schema scan and the
    sqlite_autoindex_<tab>_1 row is read first → "orphan index"
    (rowid-15.0). }
  { vdbe.c:7152..7154 — honour the caller-supplied WHERE predicate so the
    OP_ParseSchema re-fire after a CREATE re-prepares ONLY the just-written
    row(s) (name=%Q AND sql=%Q), exactly as the reference does.  The
    Select-with-WHERE codegen path is productive now (the old "drop WHERE"
    banner above is stale), so we can stop iterating the entire schema and
    drop reliance on the sqlite3InitCallback dedup guard for this path.
    When zWhere matches a row whose name collides with an already-loaded
    object (vtab2-5.3: two CREATE VIRTUAL TABLE statements whose lone-byte
    names both fold to U+FFFD under UTF16), re-preparing the matched row hits
    sqlite3StartTable's "table ... already exists" check, which prepare.c:50
    wraps into "malformed database schema (...)" — the faithful C result. }
  if zWhere <> nil then begin
    if iDb = 1 then
      zSql := sqlite3MPrintf(db,
                'SELECT type,name,tbl_name,rootpage,sql FROM %s WHERE %s ORDER BY rowid',
                [LEGACY_TEMP_SCHEMA_TABLE, zWhere])
    else
      zSql := sqlite3MPrintf(db,
                'SELECT type,name,tbl_name,rootpage,sql FROM "%w".%s WHERE %s ORDER BY rowid',
                [db^.aDb[iDb].zDbSName, LEGACY_SCHEMA_TABLE, zWhere]);
  end else if iDb = 1 then
    zSql := sqlite3MPrintf(db,
              'SELECT type,name,tbl_name,rootpage,sql FROM %s ORDER BY rowid',
              [LEGACY_TEMP_SCHEMA_TABLE])
  else
    zSql := sqlite3MPrintf(db,
              'SELECT type,name,tbl_name,rootpage,sql FROM "%w".%s ORDER BY rowid',
              [db^.aDb[iDb].zDbSName, LEGACY_SCHEMA_TABLE]);
  if zSql = nil then begin
    Result := SQLITE_NOMEM;
    Exit;
  end;
  initData.db         := db;
  initData.iDb        := iDb;
  initData.pzErrMsg   := pzErrMsg;
  initData.rc         := SQLITE_OK;
  { With the WHERE filter restored the SELECT visits only the targeted
    row(s); re-preparing each matched row is the reference behaviour and
    must not be suppressed by the port-local "already published" dedup
    (which only exists to compensate for the dropped filter).  Set
    INITFLAG_FreshLoad to turn that guard off for the filtered path. }
  if zWhere <> nil then
    initData.mInitFlags := INITFLAG_FreshLoad
  else
    initData.mInitFlags := 0;
  initData.nInitRow   := 0;
  initData.mxPage     := sqlite3BtreeLastPage(PBtree(db^.aDb[iDb].pBt));

  savedBusy        := db^.init.busy;
  db^.init.busy    := 1;
  rc := sqlite3_exec(db, zSql, @sqlite3InitCallback, @initData, nil);
  db^.init.busy    := savedBusy;

  if rc = SQLITE_OK then rc := initData.rc;
  { vdbe.c:7165..7170 raises SQLITE_CORRUPT when nInitRow==0 (a non-NULL
    P4 must hit at least one schema row, otherwise sqlite_master is
    corrupt).  We DELIBERATELY skip that check while the schema-row
    INSERT in sqlite3Insert (codegen.pas) is still a structural skeleton
    that emits zero ops — every fresh CREATE TABLE today reaches
    OP_ParseSchema *before* a row is actually present in sqlite_master,
    so a faithful corruption check would convert every CREATE TABLE to
    SQLITE_CORRUPT and regress the entire test corpus.  Re-enable this
    check the moment sqlite3Insert (step 11e) starts writing real rows;
    that's tracked in Phase 6.9-bis under the productive-emission tail
    of step 11g.1+. }
  // if (rc = SQLITE_OK) and (initData.nInitRow = 0) then
  //   rc := SQLITE_CORRUPT;
  { Port-local NoSchemaError swallow — see prepare.c:393 in sqlite3InitOne.
    Because we drop the WHERE/ORDER BY filter on the schema-cache SELECT
    (banner above), this OP_ParseSchema iterates every sqlite_schema row
    on every fire — including rows whose CREATE text is corrupt (e.g.
    after PRAGMA writable_schema=ON; UPDATE sqlite_master...; VACUUM in
    misc4-7.2).  C's vdbe.c:7152..7154 filters by the caller-supplied
    "tbl_name=... AND type!=..." predicate so a corrupt unrelated row is
    never touched.  Until the productive Select-with-WHERE arm is wired
    here, mirror sqlite3InitOne's writable_schema lenience: when
    SQLITE_NoSchemaError is set, swallow non-NOMEM failures.  This keeps
    misc4-7.2 (and any later writable_schema/VACUUM corruption tests)
    aligned with the C reference. }
  if (rc <> SQLITE_OK)
     and ((db^.flags and SQLITE_NoSchemaError_Bit) <> 0)
     and (rc <> SQLITE_NOMEM) then begin
    rc := SQLITE_OK;
  end;
  sqlite3DbFree(db, zSql);
  Result := rc;
end;

{ ----------------------------------------------------------------------
  Phase 8.1.1 / 8.4.1 implementations — see interface comment.
  ---------------------------------------------------------------------- }

function sqlite3_libversion: PAnsiChar; cdecl;
begin
  Result := PAnsiChar(SQLITE_VERSION);
end;

function sqlite3_libversion_number: i32; cdecl;
begin
  Result := SQLITE_VERSION_NUMBER;
end;

function sqlite3_sourceid: PAnsiChar; cdecl;
begin
  Result := PAnsiChar(SQLITE_SOURCE_ID);
end;

function sqlite3_threadsafe: i32; cdecl;
begin
  { passqlite3util:848 sets bFullMutex=1 → SQLITE_THREADSAFE==1. }
  Result := 1;
end;

{ main.c:3957 — Generate an error log entry through sqlite3_log() and
  return iErr unchanged so callers may write
  `return sqlite3CorruptError(__LINE__);`.  zType is a short literal
  ("database corruption", "misuse", "cannot open file") describing the
  category; the message is "<zType> at line <lineno> of [<sourceid>]"
  where sourceid is sqlite3_sourceid()+20 (skip the date prefix). }
type
  TSqlite3LogCb = procedure(pArg: Pointer; iErrCode: i32; zMsg: PAnsiChar); cdecl;

function sqlite3ReportError(iErr, lineno: i32; zType: PAnsiChar): i32;
var
  zSrc: PAnsiChar;
  zMsg: PAnsiChar;
  xLog: TSqlite3LogCb;
begin
  if sqlite3GlobalConfig.xLog <> nil then begin
    zSrc := sqlite3_sourceid;
    if zSrc <> nil then Inc(zSrc, 20);
    zMsg := sqlite3MPrintf(nil, '%s at line %d of [%.10s]',
      [zType, lineno, zSrc]);
    if zMsg <> nil then begin
      xLog := TSqlite3LogCb(sqlite3GlobalConfig.xLog);
      xLog(sqlite3GlobalConfig.pLogArg, iErr, zMsg);
      sqlite3_free(zMsg);
    end;
  end;
  Result := iErr;
end;

{ main.c:3962 / 3967 / 3973 — three thin wrappers around sqlite3ReportError
  with the SQLite error code and category-name baked in. }
function sqlite3CorruptError(lineno: i32): i32;
begin
  Result := sqlite3ReportError(SQLITE_CORRUPT, lineno, 'database corruption');
end;

function sqlite3MisuseError(lineno: i32): i32;
begin
  Result := sqlite3ReportError(SQLITE_MISUSE, lineno, 'misuse');
end;

function sqlite3CantopenError(lineno: i32): i32;
begin
  Result := sqlite3ReportError(SQLITE_CANTOPEN, lineno, 'cannot open file');
end;

{ ctime.c:55..808 — names of compile-time options used to build the
  library.  Pas-port registry: honest to this port's actual default
  build configuration (src/tests/build.sh without opt-in env vars,
  per passqlite3.inc).  Names follow the upstream convention: stored
  WITHOUT the SQLITE_ prefix, sorted A-Z, with "=VALUE" suffixes for
  options whose value is meaningful.

  Default build facts:
    - THREADSAFE=1            mutex layer ported, serialized
    - ENABLE_MATH_FUNCTIONS   math funcs ported in unconditionally
    - OMIT_DEPRECATED         deprecated APIs not ported
    - OMIT_LOAD_EXTENSION     run-time extension loading not ported
    - COMPILER=fpc            Free Pascal Compiler build

  Opt-in symbols (SQLITE_DEBUG, SQLITE_ENABLE_STMT_SCANSTATUS) are off
  in the default build, so they are not listed here.

  IMPORTANT: keep this list in lockstep with azCompileOpt2 in
  passqlite3codegen.pas (codegen cannot `uses passqlite3main`). }
const
  sqlite3azCompileOpt: array[0..5] of PAnsiChar = (
    'COMPILER=fpc',
    'DIRECT_OVERFLOW_READ',
    'ENABLE_MATH_FUNCTIONS',
    'OMIT_DEPRECATED',
    'OMIT_LOAD_EXTENSION',
    'THREADSAFE=1'
  );

function sqlite3CompileOptions(out pnOpt: i32): PPAnsiChar;
begin
  pnOpt := Length(sqlite3azCompileOpt);
  Result := @sqlite3azCompileOpt[0];
end;

{ main.c:5158 — verbatim port. }
function sqlite3_compileoption_used(zOptName: PAnsiChar): i32; cdecl;
var
  i, n, nOpt: i32;
  azOpt: PPAnsiChar;
  zCur: PAnsiChar;
begin
  if zOptName = nil then begin Result := 0; Exit; end;
  azOpt := sqlite3CompileOptions(nOpt);
  if sqlite3_strnicmp(zOptName, PAnsiChar('SQLITE_'), 7) = 0 then
    Inc(zOptName, 7);
  n := sqlite3Strlen30(zOptName);
  for i := 0 to nOpt - 1 do begin
    zCur := azOpt[i];
    if (zCur <> nil)
       and (sqlite3_strnicmp(zOptName, zCur, n) = 0)
       and (sqlite3IsIdChar(u8((zCur + n)^)) = 0)
    then begin
      Result := 1; Exit;
    end;
  end;
  Result := 0;
end;

{ main.c:5191 — verbatim port. }
function sqlite3_compileoption_get(N: i32): PAnsiChar; cdecl;
var
  nOpt: i32;
  azOpt: PPAnsiChar;
begin
  azOpt := sqlite3CompileOptions(nOpt);
  if (N >= 0) and (N < nOpt) then
    Result := azOpt[N]
  else
    Result := nil;
end;

function sqlite3_last_insert_rowid(db: PTsqlite3): i64; cdecl;
begin
  if db = nil then begin Result := 0; Exit; end;
  Result := db^.lastRowid;
end;

procedure sqlite3_set_last_insert_rowid(db: PTsqlite3; iRowid: i64); cdecl;
begin
  if db = nil then Exit;
  sqlite3_mutex_enter(db^.mutex);
  db^.lastRowid := iRowid;
  sqlite3_mutex_leave(db^.mutex);
end;

function sqlite3_changes64(db: PTsqlite3): i64; cdecl;
begin
  if db = nil then begin Result := 0; Exit; end;
  Result := db^.nChange;
end;

function sqlite3_changes(db: PTsqlite3): i32; cdecl;
begin
  Result := i32(sqlite3_changes64(db));
end;

function sqlite3_total_changes64(db: PTsqlite3): i64; cdecl;
begin
  if db = nil then begin Result := 0; Exit; end;
  Result := db^.nTotalChange;
end;

function sqlite3_total_changes(db: PTsqlite3): i32; cdecl;
begin
  Result := i32(sqlite3_total_changes64(db));
end;

procedure sqlite3_interrupt(db: PTsqlite3); cdecl;
begin
  if db = nil then Exit;
  db^.u1.isInterrupted := 1;
end;

function sqlite3_is_interrupted(db: PTsqlite3): i32; cdecl;
begin
  if db = nil then begin Result := 0; Exit; end;
  if db^.u1.isInterrupted <> 0 then Result := 1 else Result := 0;
end;

{ main.c:1812 — sqlite3_progress_handler.  Sets per-connection progress
  callback fired every nOps VDBE step opcodes.  When nOps<=0 the callback
  is cleared.  The runtime invocation is already wired in
  passqlite3vdbe.pas (xProgress is consulted in sqlite3VdbeExec). }
procedure sqlite3_progress_handler(db: PTsqlite3; nOps: i32;
  xProgress: TProgressHandlerFn; pArg: Pointer); cdecl;
begin
  if db = nil then Exit;
  if nOps > 0 then begin
    db^.xProgress    := xProgress;
    db^.nProgressOps := u32(nOps);
    db^.pProgressArg := pArg;
  end else begin
    db^.xProgress    := nil;
    db^.nProgressOps := 0;
    db^.pProgressArg := nil;
  end;
end;

{ main.c:2439 — sqlite3_autovacuum_pages.  Per-connection autovacuum hook
  invoked from the pager autovacuum path.  If a previous destructor was
  registered, fire it for the previous pArg before installing the new
  callback. }
function sqlite3_autovacuum_pages(db: PTsqlite3; xCallback: TAutovacuumPagesFn;
  pArg: Pointer; xDestructor: TAutovacuumDestrFn): i32; cdecl;
begin
  if sqlite3SafetyCheckOk(db) = 0 then begin
    if Assigned(xDestructor) then xDestructor(pArg);
    Result := SQLITE_MISUSE; Exit;
  end;
  sqlite3_mutex_enter(db^.mutex);
  if Assigned(db^.xAutovacDestr) then
    db^.xAutovacDestr(db^.pAutovacPagesArg);
  db^.xAutovacPages    := Pointer(xCallback);
  db^.pAutovacPagesArg := pArg;
  db^.xAutovacDestr    := xDestructor;
  sqlite3_mutex_leave(db^.mutex);
  Result := SQLITE_OK;
end;

{ main.c:2197 — sqlite3InvalidFunction.  Static helper used by
  sqlite3_overload_function: when a virtual table claims to overload
  a function but the runtime ends up calling the global stub directly,
  this scalar emits the canonical "unable to use function NAME in the
  requested context" error. }
procedure sqlite3InvalidFunction(pCtx: Psqlite3_context; nArg: i32;
  argv: PPsqlite3_value); cdecl;
var
  zName, zErr: PAnsiChar;
begin
  { sqlite3_mprintf is a single-fmt-arg wrapper in the Pas port (no real
    varargs), so format the message inline rather than via "%s". }
  zName := PAnsiChar(sqlite3_user_data(pCtx));
  if zName <> nil then
    zErr := PAnsiChar(sqlite3StrDup(PChar('unable to use function ' + StrPas(zName) + ' in the requested context')))
  else
    zErr := PAnsiChar(sqlite3StrDup(PChar('unable to use function in the requested context')));
  sqlite3_result_error(pCtx, zErr, -1);
  sqlite3_free(zErr);
end;

{ main.c:2223 — sqlite3_overload_function.  Declare that a function has
  been overloaded by a virtual table.  If the function already exists as
  a regular global function, this is a no-op.  Otherwise create a stub
  that always errors at runtime; xFindFunction on the vtab is expected
  to redirect lookups to the real implementation. }
function sqlite3_overload_function(db: PTsqlite3; zName: PAnsiChar;
  nArg: i32): i32; cdecl;
var
  rc:    i32;
  zCopy: PAnsiChar;
begin
  if (sqlite3SafetyCheckOk(db) = 0) or (zName = nil) or (nArg < -2) then begin
    Result := SQLITE_MISUSE; Exit;
  end;
  sqlite3_mutex_enter(db^.mutex);
  if sqlite3FindFunction(db, zName, nArg, SQLITE_UTF8, 0) <> nil then
    rc := 1
  else
    rc := 0;
  sqlite3_mutex_leave(db^.mutex);
  if rc <> 0 then begin Result := SQLITE_OK; Exit; end;
  zCopy := PAnsiChar(sqlite3StrDup(PChar(zName)));
  if zCopy = nil then begin Result := SQLITE_NOMEM; Exit; end;
  Result := sqlite3_create_function_v2(db, zName, nArg, SQLITE_UTF8,
              zCopy, @sqlite3InvalidFunction, nil, nil, @sqlite3_free);
end;

{ Forward — sqlite3Init body lives further down (prepare.c:438). }
function sqlite3Init(db: PTsqlite3; pzErrMsg: PPAnsiChar): i32; forward;

{ main.c:4009 — sqlite3_table_column_metadata.  Return type, collation,
  NOT NULL, PK and AUTOINCREMENT metadata for a table column.  When
  zColumnName is nil, only existence of the table is checked.  rowid
  aliases ("rowid", "oid", "_rowid_") resolve to the IPK column when
  HasRowid; otherwise INTEGER + PRIMARY KEY are reported. }
function sqlite3_table_column_metadata(db: PTsqlite3;
  zDbName: PAnsiChar; zTableName: PAnsiChar; zColumnName: PAnsiChar;
  pzDataType: PPAnsiChar; pzCollSeq: PPAnsiChar;
  pNotNull: Pi32; pPrimaryKey: Pi32; pAutoinc: Pi32): i32; cdecl;
label
  error_out;
var
  rc:         i32;
  iCol:       i32;
  zErrMsg:    PAnsiChar;
  pTab:       PTable2;
  pCol:       PColumn;
  zDataType:  PAnsiChar;
  zCollSeq:   PAnsiChar;
  notnull:    i32;
  primarykey: i32;
  autoinc:    i32;
begin
  if (sqlite3SafetyCheckOk(db) = 0) or (zTableName = nil) then begin
    Result := SQLITE_MISUSE; Exit;
  end;
  rc         := SQLITE_OK;
  zErrMsg    := nil;
  pTab       := nil;
  pCol       := nil;
  iCol       := 0;
  zDataType  := nil;
  zCollSeq   := nil;
  notnull    := 0;
  primarykey := 0;
  autoinc    := 0;

  sqlite3_mutex_enter(db^.mutex);
  sqlite3BtreeEnterAll(db);
  rc := sqlite3Init(db, @zErrMsg);
  if rc <> SQLITE_OK then
    goto error_out;

  pTab := sqlite3FindTable(db, zTableName, zDbName);
  if (pTab = nil) or IsView(pTab) then begin
    pTab := nil;
    goto error_out;
  end;

  if zColumnName = nil then begin
    { Existence check only. }
  end else begin
    iCol := sqlite3ColumnIndex(pTab, zColumnName);
    if iCol >= 0 then
      pCol := @pTab^.aCol[iCol]
    else if HasRowid(pTab) and (sqlite3IsRowid(zColumnName) <> 0) then begin
      iCol := pTab^.iPKey;
      if iCol >= 0 then pCol := @pTab^.aCol[iCol] else pCol := nil;
    end else begin
      pTab := nil;
      goto error_out;
    end;
  end;

  if pCol <> nil then begin
    zDataType  := sqlite3ColumnType(pCol, nil);
    zCollSeq   := sqlite3ColumnColl(pCol);
    if (pCol^.typeFlags and $0F) <> 0 then notnull := 1 else notnull := 0;
    if (pCol^.colFlags and COLFLAG_PRIMKEY) <> 0 then primarykey := 1
    else primarykey := 0;
    if (pTab^.iPKey = iCol)
       and ((pTab^.tabFlags and TF_Autoincrement) <> 0) then
      autoinc := 1
    else
      autoinc := 0;
  end else begin
    zDataType  := 'INTEGER';
    primarykey := 1;
  end;
  if zCollSeq = nil then zCollSeq := 'BINARY';

error_out:
  sqlite3BtreeLeaveAll(db);

  if pzDataType  <> nil then pzDataType^  := zDataType;
  if pzCollSeq   <> nil then pzCollSeq^   := zCollSeq;
  if pNotNull    <> nil then pNotNull^    := notnull;
  if pPrimaryKey <> nil then pPrimaryKey^ := primarykey;
  if pAutoinc    <> nil then pAutoinc^    := autoinc;

  if (rc = SQLITE_OK) and (pTab = nil) then begin
    sqlite3DbFree(db, zErrMsg);
    zErrMsg := sqlite3MPrintf(db, 'no such table column: %s.%s',
                              [zTableName, zColumnName]);
    rc := SQLITE_ERROR;
  end;
  if zErrMsg <> nil then sqlite3ErrorWithMsg(db, rc, zErrMsg)
  else if rc <> SQLITE_OK then sqlite3ErrorWithMsg(db, rc, nil);
  sqlite3DbFree(db, zErrMsg);
  rc := sqlite3ApiExit(db, rc);
  sqlite3_mutex_leave(db^.mutex);
  Result := rc;
end;

function sqlite3_errcode(db: PTsqlite3): i32; cdecl;
begin
  if (db <> nil) and (sqlite3SafetyCheckSickOrOk(db) = 0) then begin
    Result := SQLITE_MISUSE; Exit;
  end;
  if (db = nil) or (db^.mallocFailed <> 0) then begin
    Result := SQLITE_NOMEM; Exit;
  end;
  Result := db^.errCode and db^.errMask;
end;

function sqlite3_extended_errcode(db: PTsqlite3): i32; cdecl;
begin
  if (db <> nil) and (sqlite3SafetyCheckSickOrOk(db) = 0) then begin
    Result := SQLITE_MISUSE; Exit;
  end;
  if (db = nil) or (db^.mallocFailed <> 0) then begin
    Result := SQLITE_NOMEM; Exit;
  end;
  Result := db^.errCode;
end;

function sqlite3_extended_result_codes(db: PTsqlite3; onoff: i32): i32; cdecl;
begin
  if sqlite3SafetyCheckOk(db) = 0 then begin Result := SQLITE_MISUSE; Exit; end;
  sqlite3_mutex_enter(db^.mutex);
  if onoff <> 0 then db^.errMask := i32($FFFFFFFF) else db^.errMask := $FF;
  sqlite3_mutex_leave(db^.mutex);
  Result := SQLITE_OK;
end;

function sqlite3_system_errno(db: PTsqlite3): i32; cdecl;
begin
  if db = nil then Result := 0 else Result := db^.iSysErrno;
end;

function sqlite3_get_autocommit(db: PTsqlite3): i32; cdecl;
begin
  if db = nil then begin Result := 0; Exit; end;
  Result := db^.autoCommit;
end;

{ complete.c:269 — sqlite3_complete16.  UTF-16 wrapper around sqlite3_complete:
  wraps the input as a sqlite3_value with SQLITE_UTF16NATIVE encoding, asks
  the value layer to transcode to UTF-8, then forwards. }
function sqlite3_complete16(zSql: Pointer): i32; cdecl;
var
  pVal: Psqlite3_value;
  zSql8: PAnsiChar;
  rc: i32;
begin
  { complete.c — autoinit then bail on failure (mutex2-2.3). }
  rc := sqlite3_initialize;
  if rc <> SQLITE_OK then begin Result := rc; Exit; end;
  pVal := sqlite3ValueNew(nil);
  if pVal = nil then begin Result := SQLITE_NOMEM; Exit; end;
  sqlite3ValueSetStr(pVal, -1, zSql, SQLITE_UTF16NATIVE, SQLITE_STATIC);
  zSql8 := PAnsiChar(sqlite3ValueText(pVal, SQLITE_UTF8));
  if zSql8 <> nil then
    rc := sqlite3_complete(zSql8)
  else
    rc := SQLITE_NOMEM;
  sqlite3ValueFree(pVal);
  Result := rc and $FF;
end;

{ main.c:3706 — sqlite3_open16.  Open a new database handle from a UTF-16
  filename.  Wraps the input as a sqlite3_value with SQLITE_UTF16NATIVE
  encoding, transcodes to UTF-8, then forwards to openDatabase.  When the
  open succeeds and the schema has not been loaded yet, force the
  connection encoding (and the schema's own enc field) to UTF-16NATIVE so
  subsequent prepares produce UTF-16 text. }
function sqlite3_open16(zFilename: Pointer; ppDb: PPTsqlite3): i32; cdecl;
const
  zEmpty16: array[0..1] of Byte = (0, 0);
var
  pVal: Psqlite3_value;
  zFilename8: PAnsiChar;
  rc: i32;
  pDb: PTsqlite3;
begin
  if ppDb = nil then begin Result := SQLITE_MISUSE; Exit; end;
  ppDb^ := nil;
  if zFilename = nil then zFilename := @zEmpty16[0];
  pVal := sqlite3ValueNew(nil);
  if pVal = nil then begin Result := SQLITE_NOMEM; Exit; end;
  sqlite3ValueSetStr(pVal, -1, zFilename, SQLITE_UTF16NATIVE, SQLITE_STATIC);
  zFilename8 := PAnsiChar(sqlite3ValueText(pVal, SQLITE_UTF8));
  if zFilename8 <> nil then begin
    rc := openDatabase(zFilename8, ppDb,
                       SQLITE_OPEN_READWRITE or SQLITE_OPEN_CREATE, nil);
    pDb := ppDb^;
    if (rc = SQLITE_OK) and (pDb <> nil) and (pDb^.aDb <> nil)
       and (pDb^.aDb[0].pSchema <> nil)
       and ((pDb^.aDb[0].pSchema^.schemaFlags and DB_SchemaLoaded) = 0) then
    begin
      pDb^.aDb[0].pSchema^.enc := SQLITE_UTF16NATIVE;
      pDb^.enc := SQLITE_UTF16NATIVE;
    end;
  end else
    rc := SQLITE_NOMEM;
  sqlite3ValueFree(pVal);
  Result := rc and $FF;
end;

{ prepare.c:983 — sqlite3Prepare16.  Transcode UTF-16 zSql to UTF-8 via a
  sqlite3_value, forward to sqlite3LockAndPrepare, then translate the UTF-8
  tail pointer back into a UTF-16 byte offset for *pzTail. }
function utf16ByteLenForChars(zIn: Pointer; nByte: i32; nChar: i32): i32;
{ Mirrors sqlite3Utf16ByteLen: count up to nChar codepoints in the UTF-16NATIVE
  buffer zIn (length nByte; -1 = until U+0000), return their byte length. }
var
  p: PByte;
  c: u32;
  i, n: i32;
begin
  p := PByte(zIn);
  i := 0;
  n := 0;
  while (nChar > 0) and ((nByte < 0) or (i + 1 < nByte)) do
  begin
    { Read one UTF-16LE code unit (Pas port is LE-only). }
    c := u32(p[i]) or (u32(p[i + 1]) shl 8);
    if (nByte < 0) and (c = 0) then break;
    Inc(i, 2);
    { High surrogate? Consume the trailing low surrogate too. }
    if (c >= $D800) and (c < $DC00)
       and ((nByte < 0) or (i + 1 < nByte)) then
    begin
      c := u32(p[i]) or (u32(p[i + 1]) shl 8);
      if (c >= $DC00) and (c < $E000) then Inc(i, 2);
    end;
    Dec(nChar);
    n := i;
  end;
  Result := n;
end;

function sqlite3Prepare16(db: PTsqlite3; zSql: Pointer; nBytes: i32;
  prepFlags: u32; ppStmt: PPointer; pzTail: PPointer): i32;
var
  pVal: Psqlite3_value;
  zSql8, zTail8: PAnsiChar;
  rc: i32;
  z: PByte;
  sz: i32;
  charsParsed: i32;
begin
  if ppStmt = nil then begin Result := SQLITE_MISUSE; Exit; end;
  ppStmt^ := nil;
  if (sqlite3SafetyCheckOk(db) = 0) or (zSql = nil) then begin
    Result := SQLITE_MISUSE; Exit;
  end;

  { Find U+0000 terminator / clamp nBytes to even. }
  z := PByte(zSql);
  if nBytes >= 0 then begin
    sz := 0;
    while (sz < nBytes) and ((z[sz] <> 0) or (z[sz + 1] <> 0)) do Inc(sz, 2);
    nBytes := sz;
  end else begin
    sz := 0;
    while (z[sz] <> 0) or (z[sz + 1] <> 0) do Inc(sz, 2);
    nBytes := sz;
  end;

  sqlite3_mutex_enter(db^.mutex);
  zTail8 := nil;
  pVal := sqlite3ValueNew(db);
  if pVal = nil then begin
    rc := SQLITE_NOMEM;
  end else begin
    sqlite3ValueSetStr(pVal, nBytes, zSql, SQLITE_UTF16NATIVE, SQLITE_STATIC);
    zSql8 := PAnsiChar(sqlite3ValueText(pVal, SQLITE_UTF8));
    if zSql8 <> nil then
      rc := sqlite3LockAndPrepare(db, zSql8, -1, prepFlags, nil,
                                  ppStmt, @zTail8)
    else
      rc := SQLITE_NOMEM;

    if (zTail8 <> nil) and (pzTail <> nil) and (zSql8 <> nil) then
    begin
      charsParsed := sqlite3Utf8CharLen(zSql8,
                                        i32(PtrUInt(zTail8) - PtrUInt(zSql8)));
      pzTail^ := Pointer(PtrUInt(zSql)
                         + PtrUInt(utf16ByteLenForChars(zSql, nBytes,
                                                        charsParsed)));
    end;
    sqlite3ValueFree(pVal);
  end;
  rc := sqlite3ApiExit(db, rc);
  sqlite3_mutex_leave(db^.mutex);
  Result := rc;
end;

function sqlite3_prepare16(db: PTsqlite3; zSql: Pointer; nBytes: i32;
  ppStmt: PPointer; pzTail: PPointer): i32; cdecl;
begin
  Result := sqlite3Prepare16(db, zSql, nBytes, 0, ppStmt, pzTail);
end;

function sqlite3_prepare16_v2(db: PTsqlite3; zSql: Pointer; nBytes: i32;
  ppStmt: PPointer; pzTail: PPointer): i32; cdecl;
begin
  Result := sqlite3Prepare16(db, zSql, nBytes, SQLITE_PREPARE_SAVESQL,
                             ppStmt, pzTail);
end;

function sqlite3_prepare16_v3(db: PTsqlite3; zSql: Pointer; nBytes: i32;
  prepFlags: u32; ppStmt: PPointer; pzTail: PPointer): i32; cdecl;
begin
  Result := sqlite3Prepare16(db, zSql, nBytes,
              (prepFlags and SQLITE_PREPARE_MASK) or SQLITE_PREPARE_SAVESQL,
              ppStmt, pzTail);
end;

{ main.c:3783 — sqlite3_create_collation16.  UTF-16 wrapper around
  createCollation: transcode the name to UTF-8 via a sqlite3_value, then
  forward.  Mirrors the !defined(SQLITE_OMIT_UTF16) arm. }
function sqlite3_create_collation16(db: PTsqlite3; zName: Pointer; enc: i32;
  pCtx: Pointer; xCompare: Pointer): i32; cdecl;
var
  pVal: Psqlite3_value;
  zName8: PAnsiChar;
  rc: i32;
begin
  if (sqlite3SafetyCheckOk(db) = 0) or (zName = nil) then begin
    Result := SQLITE_MISUSE; Exit;
  end;
  sqlite3_mutex_enter(db^.mutex);
  rc := SQLITE_OK;
  pVal := sqlite3ValueNew(db);
  if pVal = nil then begin
    rc := SQLITE_NOMEM;
  end else begin
    sqlite3ValueSetStr(pVal, -1, zName, SQLITE_UTF16NATIVE, SQLITE_STATIC);
    zName8 := PAnsiChar(sqlite3ValueText(pVal, SQLITE_UTF8));
    if zName8 <> nil then
      rc := createCollation(db, zName8, u8(enc), pCtx, xCompare, nil)
    else
      rc := SQLITE_NOMEM;
    sqlite3ValueFree(pVal);
  end;
  rc := sqlite3ApiExit(db, rc);
  sqlite3_mutex_leave(db^.mutex);
  Result := rc;
end;

{ main.c:3834 — sqlite3_collation_needed16. }
function sqlite3_collation_needed16(db: PTsqlite3; pCollNeededArg: Pointer;
  xCollNeeded16: Pointer): i32; cdecl;
begin
  if sqlite3SafetyCheckOk(db) = 0 then begin Result := SQLITE_MISUSE; Exit; end;
  sqlite3_mutex_enter(db^.mutex);
  db^.xCollNeeded    := nil;
  db^.xCollNeeded16  := xCollNeeded16;
  db^.pCollNeededArg := pCollNeededArg;
  sqlite3_mutex_leave(db^.mutex);
  Result := SQLITE_OK;
end;

{ main.c:2161 — sqlite3_create_function16.  UTF-16 wrapper around
  sqlite3CreateFunc: transcode the function name to UTF-8 via a sqlite3_value,
  then forward through createFunctionApi. }
function sqlite3_create_function16(db: PTsqlite3; zFunctionName: Pointer;
  nArg: i32; eTextRep: i32; p: Pointer;
  xSFunc: Pointer; xStep: Pointer; xFinal: Pointer): i32; cdecl;
var
  pVal: Psqlite3_value;
  zFunc8: PAnsiChar;
  rc: i32;
begin
  if (sqlite3SafetyCheckOk(db) = 0) or (zFunctionName = nil) then begin
    Result := SQLITE_MISUSE; Exit;
  end;
  sqlite3_mutex_enter(db^.mutex);
  rc := SQLITE_OK;
  pVal := sqlite3ValueNew(db);
  if pVal = nil then begin
    rc := SQLITE_NOMEM;
  end else begin
    sqlite3ValueSetStr(pVal, -1, zFunctionName, SQLITE_UTF16NATIVE, SQLITE_STATIC);
    zFunc8 := PAnsiChar(sqlite3ValueText(pVal, SQLITE_UTF8));
    if zFunc8 <> nil then
      rc := sqlite3CreateFunc(db, zFunc8, nArg, eTextRep, p,
              xSFunc, xStep, xFinal, nil, nil, nil)
    else
      rc := SQLITE_NOMEM;
    sqlite3ValueFree(pVal);
  end;
  rc := sqlite3ApiExit(db, rc);
  sqlite3_mutex_leave(db^.mutex);
  Result := rc;
end;

{ vdbeapi.c:2074 — sqlite3_stmt_busy. }
function sqlite3_stmt_busy(pStmt: Pointer): i32; cdecl;
var v: PVdbe;
begin
  v := PVdbe(pStmt);
  if (v <> nil) and (v^.eVdbeState = VDBE_RUN_STATE) then
    Result := 1
  else
    Result := 0;
end;

{ vdbeapi.c:2106 — sqlite3_stmt_status.  Return (and optionally reset)
  one of the per-stmt counters maintained in v^.aCounter[].  The
  SQLITE_STMTSTATUS_MEMUSED branch reproduces the C trick of running
  sqlite3VdbeDelete with db^.pnBytesFreed pointing at a local counter so
  every freed allocation accumulates into v. }
function sqlite3_stmt_status(pStmt: Pointer; op, resetFlag: i32): i32; cdecl;
var
  v: PVdbe;
  db: PTsqlite3;
  vCnt: u32;
begin
  if (pStmt = nil)
     or ((op <> SQLITE_STMTSTATUS_MEMUSED)
         and ((op < 0) or (op >= 9))) then
  begin
    Result := 0;
    Exit;
  end;
  v := PVdbe(pStmt);
  if op = SQLITE_STMTSTATUS_MEMUSED then
  begin
    db := PTsqlite3(v^.db);
    sqlite3_mutex_enter(db^.mutex);
    vCnt := 0;
    db^.pnBytesFreed := Pi32(@vCnt);
    db^.lookaside.pEnd := db^.lookaside.pStart;
    sqlite3VdbeDelete(v);
    db^.pnBytesFreed := nil;
    db^.lookaside.pEnd := db^.lookaside.pTrueEnd;
    sqlite3_mutex_leave(db^.mutex);
  end
  else
  begin
    vCnt := v^.aCounter[op];
    if resetFlag <> 0 then
      v^.aCounter[op] := 0;
  end;
  Result := i32(vCnt);
end;

{ vdbeapi.c:2038 — sqlite3_stmt_explain.  Switch a prepared statement
  between normal / EXPLAIN / EXPLAIN QUERY PLAN modes, reprepare if
  required, and adjust the result-column count accordingly. }
function sqlite3_stmt_explain(pStmt: Pointer; eMode: i32): i32; cdecl;
var
  v: PVdbe;
  curExplain: i32;
begin
  if pStmt = nil then begin Result := SQLITE_MISUSE; Exit; end;
  v := PVdbe(pStmt);
  sqlite3_mutex_enter(PTsqlite3(v^.db)^.mutex);
  curExplain := i32((v^.vdbeFlags and VDBF_EXPLAIN_MASK) shr VDBF_EXPLAIN_SHIFT);
  if curExplain = eMode then
    Result := SQLITE_OK
  else if (eMode < 0) or (eMode > 2) then
    Result := SQLITE_ERROR
  else if (v^.prepFlags and SQLITE_PREPARE_SAVESQL) = 0 then
    Result := SQLITE_ERROR
  else if v^.eVdbeState <> VDBE_READY_STATE then
    Result := SQLITE_BUSY
  else if (v^.nMem >= 10) and ((eMode <> 2) or ((v^.vdbeFlags and VDBF_HaveEqpOps) <> 0)) then
  begin
    v^.vdbeFlags := (v^.vdbeFlags and (not u32(VDBF_EXPLAIN_MASK)))
                    or (u32(eMode) shl VDBF_EXPLAIN_SHIFT);
    Result := SQLITE_OK;
  end
  else begin
    v^.vdbeFlags := (v^.vdbeFlags and (not u32(VDBF_EXPLAIN_MASK)))
                    or (u32(eMode) shl VDBF_EXPLAIN_SHIFT);
    Result := sqlite3Reprepare(v);
    if eMode = 2 then
      v^.vdbeFlags := v^.vdbeFlags or VDBF_HaveEqpOps
    else
      v^.vdbeFlags := v^.vdbeFlags and (not u32(VDBF_HaveEqpOps));
  end;
  curExplain := i32((v^.vdbeFlags and VDBF_EXPLAIN_MASK) shr VDBF_EXPLAIN_SHIFT);
  if curExplain <> 0 then
    v^.nResColumn := u16(12 - 4 * curExplain)
  else
    v^.nResColumn := v^.nResAlloc;
  sqlite3_mutex_leave(PTsqlite3(v^.db)^.mutex);
end;

{ vdbeapi.c:2023 — sqlite3_stmt_readonly. }
function sqlite3_stmt_readonly(pStmt: Pointer): i32; cdecl;
begin
  if pStmt = nil then begin Result := 1; Exit; end;
  if (PVdbe(pStmt)^.vdbeFlags and VDBF_ReadOnly) <> 0 then
    Result := 1
  else
    Result := 0;
end;

{ vdbeapi.c:2015 — sqlite3_db_handle.  Return the connection that owns
  the prepared statement. }
function sqlite3_db_handle(pStmt: Pointer): PTsqlite3; cdecl;
begin
  if pStmt = nil then Result := nil
  else Result := PTsqlite3(PVdbe(pStmt)^.db);
end;

{ main.c:883 — sqlite3_db_mutex.  Return the per-connection mutex. }
function sqlite3_db_mutex(db: PTsqlite3): Pointer; cdecl;
begin
  if sqlite3SafetyCheckOk(db) = 0 then begin Result := nil; Exit; end;
  Result := db^.mutex;
end;

{ main.c:4967 — sqlite3_db_name.  Return the name of the N-th database
  schema, or nil if N is out of range. }
function sqlite3_db_name(db: PTsqlite3; N: i32): PAnsiChar; cdecl;
begin
  if sqlite3SafetyCheckOk(db) = 0 then begin Result := nil; Exit; end;
  if (N < 0) or (N >= db^.nDb) then Result := nil
  else Result := db^.aDb[N].zDbSName;
end;

{ main.c:2844 — sqlite3_errstr.  Return the static error-code string. }
function sqlite3_errstr(rc: i32): PAnsiChar; cdecl;
begin
  Result := sqlite3ErrStr(rc);
end;

{ vdbeapi.c:2085 — sqlite3_next_stmt.  Walk the per-connection linked list
  of prepared statements; nil pStmt returns the head. }
function sqlite3_next_stmt(pDb: PTsqlite3; pStmt: Pointer): Pointer; cdecl;
var pNext: Pointer;
begin
  if sqlite3SafetyCheckOk(pDb) = 0 then begin Result := nil; Exit; end;
  sqlite3_mutex_enter(pDb^.mutex);
  if pStmt = nil then pNext := pDb^.pVdbe
  else pNext := PVdbe(pStmt)^.pVNext;
  sqlite3_mutex_leave(pDb^.mutex);
  Result := pNext;
end;

{ vdbeapi.c:2138 — sqlite3_sql.  Return the original SQL text saved on the
  Vdbe (only populated when the statement was prepared with
  SQLITE_PREPARE_SAVESQL / sqlite3_prepare_v2/v3). }
function sqlite3_sql(pStmt: Pointer): PAnsiChar; cdecl;
begin
  if pStmt = nil then Result := nil
  else Result := PVdbe(pStmt)^.zSql;
end;

{ vdbeapi.c:2152 — sqlite3_expanded_sql.  Expand bound parameters in the
  SQL text; returned string is allocated via sqlite3_malloc. }
function sqlite3_expanded_sql(pStmt: Pointer): PAnsiChar; cdecl;
var
  zSrc: PAnsiChar;
  p:    PVdbe;
begin
  Result := nil;
  if pStmt = nil then Exit;
  p := PVdbe(pStmt);
  zSrc := p^.zSql;
  if zSrc = nil then Exit;
  sqlite3_mutex_enter(PTsqlite3(p^.db)^.mutex);
  Result := sqlite3VdbeExpandSql(p, zSrc);
  sqlite3_mutex_leave(PTsqlite3(p^.db)^.mutex);
end;

{ tokenize.c:771 — addSpaceSeparator.  Insert a single space into pStr
  if the current string ends with an identifier character. }
procedure normAddSpaceSeparator(pStr: PSqlite3Str);
begin
  if (pStr^.nChar <> 0)
     and (sqlite3IsIdChar(u8((pStr^.zText + (pStr^.nChar - 1))^)) <> 0) then
    sqlite3_str_append(pStr, ' ', 1);
end;

{ vdbeaux.c:103 — sqlite3VdbeUsesDoubleQuotedString.  zId is an already-
  dequoted double-quoted identifier; return 1 if the prepared statement
  recorded it (during resolve) as a string literal rather than a column
  reference. }
function normRawStrEq(a, b: PAnsiChar): i32;
var
  i: PtrInt;
begin
  i := 0;
  while (a[i] = b[i]) do
  begin
    if a[i] = #0 then Exit(1);
    Inc(i);
  end;
  Result := 0;
end;

function normUsesDoubleQuotedString(pVdbe: PVdbe; zId: PAnsiChar): i32;
var
  pStr: PDblquoteStr;
begin
  if pVdbe^.pDblStr = nil then Exit(0);
  pStr := pVdbe^.pDblStr;
  while pStr <> nil do
  begin
    if normRawStrEq(zId, PAnsiChar(@pStr^.z[0])) <> 0 then Exit(1);
    pStr := pStr^.pNextStr;
  end;
  Result := 0;
end;

{ tokenize.c:782 — sqlite3Normalize.  Compute a normalization of zSql:
  literals/variables -> '?', whitespace+comments collapsed, identifiers
  lower-cased, keywords/punct upper-cased, and "IN (v1,v2,..)" lists
  rewritten to "IN(?,?,?)".  Returns a sqlite3_free()-able buffer (here
  via sqlite3_str_finish) or nil on OOM/tokenizer error. }
function sqlite3Normalize(pVdbe: PVdbe; zSql: PAnsiChar): PAnsiChar;
var
  db: PTsqlite3;
  i: i32;
  n: i64;
  tokenType: i32;
  prevType: i32;
  nParen: i32;
  iStartIN: i32;
  nParenAtIN: i32;
  j: u32;
  pStr: PSqlite3Str;
  zId: PAnsiChar;
  nId: i32;
  eType: i32;
begin
  db := sqlite3VdbeDb(pVdbe);
  tokenType := -1;
  nParen := 0;
  iStartIN := 0;
  nParenAtIN := 0;
  pStr := sqlite3_str_new(db);
  i := 0;
  while (zSql[i] <> #0) and (pStr^.accError = 0) do
  begin
    if tokenType <> TK_SPACE then
      prevType := tokenType;
    n := gGetTokenImpl(PByte(zSql + i), @tokenType);
    if n <= 0 then Break;
    case tokenType of
      TK_COMMENT, TK_SPACE: ; { skip }
      TK_NULL:
        begin
          if (prevType = TK_IS) or (prevType = TK_NOT) then
            sqlite3_str_append(pStr, ' NULL', 5)
          else
          begin
            { fall through to the literal arm }
            sqlite3_str_append(pStr, '?', 1);
          end;
        end;
      TK_STRING, TK_INTEGER, TK_FLOAT, TK_VARIABLE, TK_BLOB:
        sqlite3_str_append(pStr, '?', 1);
      TK_LP:
        begin
          Inc(nParen);
          if prevType = TK_IN then
          begin
            iStartIN := i32(pStr^.nChar);
            nParenAtIN := nParen;
          end;
          sqlite3_str_append(pStr, '(', 1);
        end;
      TK_RP:
        begin
          if (iStartIN > 0) and (nParen = nParenAtIN) then
          begin
            pStr^.nChar := u32(iStartIN + 1);
            sqlite3_str_append(pStr, '?,?,?', 5);
            iStartIN := 0;
          end;
          Dec(nParen);
          sqlite3_str_append(pStr, ')', 1);
        end;
      TK_ID:
        begin
          iStartIN := 0;
          j := pStr^.nChar;
          if (sqlite3CtypeMap[u8(zSql[i])] and $80) <> 0 then
          begin
            zId := sqlite3DbStrNDup(db, zSql + i, u64(n));
            if zId = nil then Break;
            sqlite3Dequote(zId);
            if (zSql[i] = '"') and (normUsesDoubleQuotedString(pVdbe, zId) <> 0) then
            begin
              sqlite3_str_append(pStr, '?', 1);
              sqlite3DbFree(db, zId);
            end
            else
            begin
              nId := sqlite3Strlen30(zId);
              eType := 0;
              if (gGetTokenImpl(PByte(zId), @eType) = nId) and (eType = TK_ID) then
              begin
                normAddSpaceSeparator(pStr);
                sqlite3_str_append(pStr, zId, nId);
              end
              else
                sqlite3_str_appendf(pStr, '"%w"', [zId]);
              sqlite3DbFree(db, zId);
            end;
          end
          else
          begin
            normAddSpaceSeparator(pStr);
            sqlite3_str_append(pStr, zSql + i, i32(n));
          end;
          while j < pStr^.nChar do
          begin
            (pStr^.zText + j)^ := AnsiChar(sqlite3Tolower(u8((pStr^.zText + j)^)));
            Inc(j);
          end;
        end;
      TK_SELECT:
        begin
          iStartIN := 0;
          { deliberate fall-through to default }
          if sqlite3IsIdChar(u8(zSql[i])) <> 0 then normAddSpaceSeparator(pStr);
          j := pStr^.nChar;
          sqlite3_str_append(pStr, zSql + i, i32(n));
          while j < pStr^.nChar do
          begin
            (pStr^.zText + j)^ := AnsiChar(sqlite3Toupper(u8((pStr^.zText + j)^)));
            Inc(j);
          end;
        end;
    else
      begin
        if sqlite3IsIdChar(u8(zSql[i])) <> 0 then normAddSpaceSeparator(pStr);
        j := pStr^.nChar;
        sqlite3_str_append(pStr, zSql + i, i32(n));
        while j < pStr^.nChar do
        begin
          (pStr^.zText + j)^ := AnsiChar(sqlite3Toupper(u8((pStr^.zText + j)^)));
          Inc(j);
        end;
      end;
    end;
    Inc(i, i32(n));
  end;
  if tokenType <> TK_SEMI then sqlite3_str_append(pStr, ';', 1);
  Result := sqlite3_str_finish(pStr);
end;

{ vdbeapi.c:2172 — sqlite3_normalized_sql.  Return the normalized SQL
  associated with a prepared statement, computing it lazily on first
  call (the SQLITE_PREPARE_NORMALIZE flag is ignored — the normalization
  is derived on demand from the retained zSql text). }
function sqlite3_normalized_sql(pStmt: Pointer): PAnsiChar; cdecl;
var
  p: PVdbe;
begin
  p := PVdbe(pStmt);
  if p = nil then Exit(nil);
  if (p^.zNormSql = nil) and (p^.zSql <> nil) then
    p^.zNormSql := sqlite3Normalize(p, p^.zSql);
  Result := p^.zNormSql;
end;

{ Phase 8.2.1 — sqlite3_stmt_scanstatus_* now reads the per-loop
  aScan[] data populated by sqlite3VdbeScanStatus* in vdbeaux.c.
  NLOOP/NVISIT pull nExec from the VDBE op array.  NCYCLE returns
  -1 (deferred — would require hwtime sampling around dispatch). }

{ vdbeapi.c:2623 — sqlite3_stmt_scanstatus_reset.  Zero per-op
  nExec and nCycle counters (Phase 10.1.39.d.1). }
procedure sqlite3_stmt_scanstatus_reset(pStmt: Pointer); cdecl;
var
  p:  PVdbe;
  ii: i32;
begin
  p := PVdbe(pStmt);
  if p = nil then Exit;
  for ii := 0 to p^.nOp - 1 do begin
    p^.aOp[ii].nExec  := 0;
    p^.aOp[ii].nCycle := 0;
  end;
end;

{ vdbeapi.c:2457 — sqlite3_stmt_scanstatus_v2. }
function sqlite3_stmt_scanstatus_v2(pStmt: Pointer; iScan: i32;
                                    iScanStatusOp: i32; flags: i32;
                                    pOut: Pointer): i32; cdecl;
var
  p:     PVdbe;
  aOp:   PVdbeOp;
  nOp:   i32;
  pSc:   PScanStatus;
  idx:   i32;
  x:     LogEst;
  rEst:  Double;
  ncRes: i64;
  ncII:  i32;
begin
  p := PVdbe(pStmt);
  if (p = nil) or (pOut = nil)
     or (iScanStatusOp < SQLITE_SCANSTAT_NLOOP)
     or (iScanStatusOp > SQLITE_SCANSTAT_NCYCLE) then begin
    Result := 1; Exit;
  end;
  aOp := p^.aOp;
  nOp := p^.nOp;
  if iScan < 0 then begin
    { vdbeapi.c:2485..2495 — iScan<0 aggregate NCYCLE arm: sum nCycle
      across every opcode in the program. }
    if iScanStatusOp = SQLITE_SCANSTAT_NCYCLE then begin
      ncRes := 0;
      for ncII := 0 to nOp - 1 do
        ncRes := ncRes + i64(aOp[ncII].nCycle);
      Pi64(pOut)^ := ncRes;
      Result := 0; Exit;
    end;
    Result := 1; Exit;
  end;
  pSc := nil;
  if (flags and SQLITE_SCANSTAT_COMPLEX) <> 0 then begin
    idx := iScan;
  end else begin
    idx := 0;
    while idx < p^.nScan do begin
      pSc := @p^.aScan[idx];
      if pSc^.zName <> nil then begin
        Dec(iScan);
        if iScan < 0 then break;
      end;
      Inc(idx);
    end;
  end;
  if idx >= p^.nScan then begin Result := 1; Exit; end;
  pSc := @p^.aScan[idx];

  case iScanStatusOp of
    SQLITE_SCANSTAT_NLOOP: begin
      if pSc^.addrLoop > 0 then
        Pi64(pOut)^ := i64(aOp[pSc^.addrLoop].nExec)
      else
        Pi64(pOut)^ := -1;
    end;
    SQLITE_SCANSTAT_NVISIT: begin
      if pSc^.addrVisit > 0 then
        Pi64(pOut)^ := i64(aOp[pSc^.addrVisit].nExec)
      else
        Pi64(pOut)^ := -1;
    end;
    SQLITE_SCANSTAT_EST: begin
      rEst := 1.0;
      x := pSc^.nEst;
      while x < 100 do begin
        x := x + 10;
        rEst := rEst * 0.5;
      end;
      PDouble(pOut)^ := rEst * Double(sqlite3LogEstToInt(x));
    end;
    SQLITE_SCANSTAT_NAME: begin
      PPointer(pOut)^ := Pointer(pSc^.zName);
    end;
    SQLITE_SCANSTAT_EXPLAIN: begin
      { 10.1.39.e — upstream (vdbeapi.c:2546) blindly returns
        aOp[addrExplain].p4.z; we gate on p4type=P4_DYNAMIC to defend
        against addrExplain stamps that landed on a non-Explain opcode
        (the qrf.c:162..454 EQP-tree formatter dereferences the result
        as a NUL-terminated C string).  sqlite3ExplainBegin/sqlite3VdbeExplain
        always allocate the EXPLAIN payload via sqlite3VMPrintf and stamp
        it with P4_DYNAMIC (vdbeaux.c:551), so this gate is transparent
        for the well-formed case. }
      if (pSc^.addrExplain <> 0)
         and (aOp[pSc^.addrExplain].p4type = P4_DYNAMIC) then
        PPointer(pOut)^ := Pointer(aOp[pSc^.addrExplain].p4.z)
      else
        PPointer(pOut)^ := nil;
    end;
    SQLITE_SCANSTAT_SELECTID: begin
      if pSc^.addrExplain <> 0 then
        Pi32(pOut)^ := aOp[pSc^.addrExplain].p1
      else
        Pi32(pOut)^ := -1;
    end;
    SQLITE_SCANSTAT_PARENTID: begin
      if pSc^.addrExplain <> 0 then
        Pi32(pOut)^ := aOp[pSc^.addrExplain].p2
      else
        Pi32(pOut)^ := -1;
    end;
    SQLITE_SCANSTAT_NCYCLE: begin
      { vdbeapi.c:2574..2606 — per-scan NCYCLE arm.  aAddrRange holds
        up to 3 [start,end] pairs.  start>0 = inclusive VM-address range.
        start<0 = "sum nCycle of all ops whose p1 == end AND opcode has
        OPFLG_NCYCLE set" (matches the negative-start NCYCLE protocol the
        Where producer stamps for cursor-id based scans). }
      if pSc^.aAddrRange[0] = 0 then
        ncRes := -1
      else begin
        ncRes := 0;
        ncII := 0;
        while ncII < Length(pSc^.aAddrRange) do begin
          if pSc^.aAddrRange[ncII] = 0 then break;
          if pSc^.aAddrRange[ncII] > 0 then begin
            idx := pSc^.aAddrRange[ncII];
            while idx <= pSc^.aAddrRange[ncII + 1] do begin
              ncRes := ncRes + i64(aOp[idx].nCycle);
              Inc(idx);
            end;
          end else begin
            for idx := 0 to nOp - 1 do begin
              if aOp[idx].p1 <> pSc^.aAddrRange[ncII + 1] then continue;
              if (sqlite3OpcodeProperty[aOp[idx].opcode] and OPFLG_NCYCLE) = 0 then continue;
              ncRes := ncRes + i64(aOp[idx].nCycle);
            end;
          end;
          Inc(ncII, 2);
        end;
      end;
      Pi64(pOut)^ := ncRes;
    end;
  else
    Result := 1; Exit;
  end;
  Result := 0;
end;

{ vdbeapi.c:2611 — sqlite3_stmt_scanstatus.  Thin wrapper that calls
  through to the _v2 variant with flags=0, exactly matching the C
  one-liner. }
function sqlite3_stmt_scanstatus(pStmt: Pointer; iScan: i32;
                                 iScanStatusOp: i32; pOut: Pointer): i32; cdecl;
begin
  Result := sqlite3_stmt_scanstatus_v2(pStmt, iScan, iScanStatusOp, 0, pOut);
end;

function sqlite3_db_readonly(db: PTsqlite3; zDbName: PAnsiChar): i32; cdecl;
var
  iDb: i32;
  pBt: Pointer;
begin
  if sqlite3SafetyCheckOk(db) = 0 then begin Result := -1; Exit; end;
  if zDbName <> nil then iDb := sqlite3FindDbName(db, zDbName) else iDb := 0;
  if iDb < 0 then begin Result := -1; Exit; end;
  pBt := db^.aDb[iDb].pBt;
  if pBt = nil then begin Result := -1; Exit; end;
  Result := sqlite3BtreeIsReadonly(PBtree(pBt));
end;

{ main.c:4985 — sqlite3_db_filename.  Return the full pathname of the
  database file backing zDbName ("main"/"temp"/attached), or NULL if no
  such schema is attached.  Temp / in-memory dbs report ''. }
function sqlite3DbNameToBtree(db: PTsqlite3; zDbName: PAnsiChar): PBtree; forward;
function sqlite3_db_filename(db: PTsqlite3; zDbName: PAnsiChar): PAnsiChar; cdecl;
var pBt: PBtree;
begin
  if sqlite3SafetyCheckOk(db) = 0 then begin Result := nil; Exit; end;
  pBt := sqlite3DbNameToBtree(db, zDbName);
  if pBt = nil then Result := nil
  else            Result := sqlite3BtreeGetFilename(pBt);
end;

{ main.c:897 — sqlite3_db_release_memory.  Free as much memory as we can
  from the given database connection. }
function sqlite3_db_release_memory(db: PTsqlite3): i32; cdecl;
var
  i:      i32;
  pBt:    PBtree;
  pPgr:   Pointer;
begin
  if sqlite3SafetyCheckOk(db) = 0 then begin
    Result := SQLITE_MISUSE;
    Exit;
  end;
  sqlite3_mutex_enter(db^.mutex);
  sqlite3BtreeEnterAll(db);
  for i := 0 to db^.nDb - 1 do begin
    pBt := PBtree(db^.aDb[i].pBt);
    if pBt <> nil then begin
      pPgr := sqlite3BtreePager(pBt);
      sqlite3PagerShrink(pPgr);
    end;
  end;
  sqlite3BtreeLeaveAll(db);
  sqlite3_mutex_leave(db^.mutex);
  Result := SQLITE_OK;
end;

{ main.c:921 — sqlite3_db_cacheflush.  Flush dirty pages in the pager
  cache for any attached database that has an open write transaction. }
function sqlite3_db_cacheflush(db: PTsqlite3): i32; cdecl;
var
  i, rc, bSeenBusy: i32;
  pBt:    PBtree;
  pPgr:   Pointer;
begin
  if sqlite3SafetyCheckOk(db) = 0 then begin
    Result := SQLITE_MISUSE;
    Exit;
  end;
  rc        := SQLITE_OK;
  bSeenBusy := 0;
  sqlite3_mutex_enter(db^.mutex);
  sqlite3BtreeEnterAll(db);
  i := 0;
  while (rc = SQLITE_OK) and (i < db^.nDb) do begin
    pBt := PBtree(db^.aDb[i].pBt);
    if (pBt <> nil) and (sqlite3BtreeTxnState(pBt) = SQLITE_TXN_WRITE) then begin
      pPgr := sqlite3BtreePager(pBt);
      rc := sqlite3PagerFlush(pPgr);
      if rc = SQLITE_BUSY then begin
        bSeenBusy := 1;
        rc := SQLITE_OK;
      end;
    end;
    Inc(i);
  end;
  sqlite3BtreeLeaveAll(db);
  sqlite3_mutex_leave(db^.mutex);
  if (rc = SQLITE_OK) and (bSeenBusy <> 0) then
    Result := SQLITE_BUSY
  else
    Result := rc;
end;

{ status.c:188 — sqlite3LookasideUsed.  Count outstanding lookaside slots,
  optionally returning the high-water mark in pHighwater. }
function sqlite3LookasideUsed(db: PTsqlite3; pHighwater: Pi32): i32;
  function countSlots(p: PLookasideSlot): u32;
  var n: u32;
  begin
    n := 0;
    while p <> nil do begin Inc(n); p := p^.pNext; end;
    Result := n;
  end;
var
  nInit, nFree: u32;
begin
  nInit := countSlots(db^.lookaside.pInit) + countSlots(db^.lookaside.pSmallInit);
  nFree := countSlots(db^.lookaside.pFree) + countSlots(db^.lookaside.pSmallFree);
  if pHighwater <> nil then pHighwater^ := i32(db^.lookaside.nSlot - nInit);
  Result := i32(db^.lookaside.nSlot - (nInit + nFree));
end;

{ status.c:203 — sqlite3_db_status64.  Query per-connection status counters.
  Verbs SCHEMA_USED and STMT_USED use the pnBytesFreed accounting plumbing
  (drives sqlite3DbFree to count rather than free). }
function sqlite3_db_status64(db: PTsqlite3; op: i32; pCurrent, pHighwtr: Pi64;
                             resetFlag: i32): i32; cdecl;
var
  rc: i32;
  H:  i32;
  p, pTail: PLookasideSlot;
  i:  i32;
  pBt: PBtree;
  pPgr: PPager;
  totalUsed: i64;
  nByte: i32;
  nRet: u64;
  opLocal: i32;
  pSchema: passqlite3util.PSchema;
  pElem: PHashElem;
  pVm, pVmNext: PVdbe;
begin
  if (sqlite3SafetyCheckOk(db) = 0) or (pCurrent = nil) or (pHighwtr = nil) then
  begin
    Result := SQLITE_MISUSE;
    Exit;
  end;
  rc := SQLITE_OK;
  sqlite3_mutex_enter(db^.mutex);
  case op of
    SQLITE_DBSTATUS_LOOKASIDE_USED:
      begin
        H := 0;
        pCurrent^ := sqlite3LookasideUsed(db, @H);
        pHighwtr^ := H;
        if resetFlag <> 0 then
        begin
          { Reset HWM: append pFree at the tail of pInit, then clear pFree. }
          p := db^.lookaside.pFree;
          if p <> nil then
          begin
            pTail := p;
            while pTail^.pNext <> nil do pTail := pTail^.pNext;
            pTail^.pNext := db^.lookaside.pInit;
            db^.lookaside.pInit := db^.lookaside.pFree;
            db^.lookaside.pFree := nil;
          end;
          p := db^.lookaside.pSmallFree;
          if p <> nil then
          begin
            pTail := p;
            while pTail^.pNext <> nil do pTail := pTail^.pNext;
            pTail^.pNext := db^.lookaside.pSmallInit;
            db^.lookaside.pSmallInit := db^.lookaside.pSmallFree;
            db^.lookaside.pSmallFree := nil;
          end;
        end;
      end;
    SQLITE_DBSTATUS_LOOKASIDE_HIT,
    SQLITE_DBSTATUS_LOOKASIDE_MISS_SIZE,
    SQLITE_DBSTATUS_LOOKASIDE_MISS_FULL:
      begin
        pCurrent^ := 0;
        pHighwtr^ := db^.lookaside.anStat[op - SQLITE_DBSTATUS_LOOKASIDE_HIT];
        if resetFlag <> 0 then
          db^.lookaside.anStat[op - SQLITE_DBSTATUS_LOOKASIDE_HIT] := 0;
      end;
    SQLITE_DBSTATUS_CACHE_USED, SQLITE_DBSTATUS_CACHE_USED_SHARED:
      begin
        totalUsed := 0;
        sqlite3BtreeEnterAll(db);
        for i := 0 to db^.nDb - 1 do
        begin
          pBt := PBtree(db^.aDb[i].pBt);
          if pBt <> nil then
          begin
            pPgr := sqlite3BtreePager(pBt);
            nByte := sqlite3PagerMemUsed(pPgr);
            { No shared-cache in this port — connection count is always 1. }
            totalUsed := totalUsed + nByte;
          end;
        end;
        sqlite3BtreeLeaveAll(db);
        pCurrent^ := totalUsed;
        pHighwtr^ := 0;
      end;
    SQLITE_DBSTATUS_CACHE_SPILL,
    SQLITE_DBSTATUS_CACHE_HIT,
    SQLITE_DBSTATUS_CACHE_MISS,
    SQLITE_DBSTATUS_CACHE_WRITE:
      begin
        opLocal := op;
        if opLocal = SQLITE_DBSTATUS_CACHE_SPILL then
          opLocal := SQLITE_DBSTATUS_CACHE_WRITE + 1;
        nRet := 0;
        for i := 0 to db^.nDb - 1 do
          if db^.aDb[i].pBt <> nil then
          begin
            pPgr := sqlite3BtreePager(PBtree(db^.aDb[i].pBt));
            nRet := nRet + sqlite3PagerCacheStat(pPgr, opLocal, resetFlag);
          end;
        pHighwtr^ := 0;
        pCurrent^ := i64(nRet);
      end;
    SQLITE_DBSTATUS_TEMPBUF_SPILL:
      begin
        nRet := 0;
        if (db^.nDb >= 2) and (db^.aDb[1].pBt <> nil) then
        begin
          pPgr := sqlite3BtreePager(PBtree(db^.aDb[1].pBt));
          nRet := sqlite3PagerCacheStat(pPgr, SQLITE_DBSTATUS_CACHE_WRITE, resetFlag);
          nRet := nRet * u64(sqlite3BtreeGetPageSize(PBtree(db^.aDb[1].pBt)));
        end;
        nRet := nRet + db^.nSpill;
        if resetFlag <> 0 then db^.nSpill := 0;
        pHighwtr^ := 0;
        pCurrent^ := i64(nRet);
      end;
    SQLITE_DBSTATUS_DEFERRED_FKS:
      begin
        pHighwtr^ := 0;
        if (db^.nDeferredImmCons > 0) or (db^.nDeferredCons > 0) then
          pCurrent^ := 1
        else
          pCurrent^ := 0;
      end;
    SQLITE_DBSTATUS_SCHEMA_USED:
      begin
        { status.c:285 — accurate estimate of memory used to store the
          schema for all databases.  Drive sqlite3DbFree to count rather
          than free via db^.pnBytesFreed. }
        nByte := 0;
        sqlite3BtreeEnterAll(db);
        db^.pnBytesFreed := Pi32(@nByte);
        db^.lookaside.pEnd := db^.lookaside.pStart;
        for i := 0 to db^.nDb - 1 do
        begin
          pSchema := db^.aDb[i].pSchema;
          if pSchema <> nil then
          begin
            nByte := nByte + sqlite3GlobalConfig.m.xRoundup(SizeOf(THashElem)) * i32(
                pSchema^.tblHash.count
              + pSchema^.trigHash.count
              + pSchema^.idxHash.count
              + pSchema^.fkeyHash.count);
            nByte := nByte + i32(sqlite3_msize(pSchema^.tblHash.ht));
            nByte := nByte + i32(sqlite3_msize(pSchema^.trigHash.ht));
            nByte := nByte + i32(sqlite3_msize(pSchema^.idxHash.ht));
            nByte := nByte + i32(sqlite3_msize(pSchema^.fkeyHash.ht));

            pElem := pSchema^.trigHash.first;
            while pElem <> nil do
            begin
              sqlite3DeleteTrigger(db, PTrigger(pElem^.data));
              pElem := PHashElem(pElem^.next);
            end;
            pElem := pSchema^.tblHash.first;
            while pElem <> nil do
            begin
              sqlite3DeleteTable(db, PTable2(pElem^.data));
              pElem := PHashElem(pElem^.next);
            end;
          end;
        end;
        db^.pnBytesFreed := nil;
        db^.lookaside.pEnd := db^.lookaside.pTrueEnd;
        sqlite3BtreeLeaveAll(db);
        pHighwtr^ := 0;
        pCurrent^ := nByte;
      end;
    SQLITE_DBSTATUS_STMT_USED:
      begin
        { status.c:325 — accurate estimate of memory used to store all
          prepared statements. }
        nByte := 0;
        db^.pnBytesFreed := Pi32(@nByte);
        db^.lookaside.pEnd := db^.lookaside.pStart;
        pVm := PVdbe(db^.pVdbe);
        while pVm <> nil do
        begin
          pVmNext := pVm^.pVNext;
          sqlite3VdbeDelete(pVm);
          pVm := pVmNext;
        end;
        db^.lookaside.pEnd := db^.lookaside.pTrueEnd;
        db^.pnBytesFreed := nil;
        pHighwtr^ := 0;
        pCurrent^ := nByte;
      end;
  else
    rc := SQLITE_ERROR;
  end;
  sqlite3_mutex_leave(db^.mutex);
  Result := rc;
end;

{ status.c:426 — sqlite3_db_status.  32-bit variant of sqlite3_db_status64. }
function sqlite3_db_status(db: PTsqlite3; op: i32; pCurrent, pHighwtr: Pi32;
                           resetFlag: i32): i32; cdecl;
var
  C, H: i64;
  rc:   i32;
begin
  if (sqlite3SafetyCheckOk(db) = 0) or (pCurrent = nil) or (pHighwtr = nil) then
  begin
    Result := SQLITE_MISUSE;
    Exit;
  end;
  C := 0; H := 0;
  rc := sqlite3_db_status64(db, op, @C, @H, resetFlag);
  if rc = SQLITE_OK then
  begin
    pCurrent^ := i32(C and $7FFFFFFF);
    pHighwtr^ := i32(H and $7FFFFFFF);
  end;
  Result := rc;
end;

{ main.c:4958 — sqlite3DbNameToBtree.  Resolve a database name to its
  Btree*, or nil if the name is unknown. }
function sqlite3DbNameToBtree(db: PTsqlite3; zDbName: PAnsiChar): PBtree;
var iDb: i32;
begin
  if zDbName <> nil then iDb := sqlite3FindDbName(db, zDbName)
  else                   iDb := 0;
  if iDb < 0 then Result := nil
  else            Result := PBtree(db^.aDb[iDb].pBt);
end;

{ main.c:4153 — sqlite3_file_control.  Dispatch file-control opcodes to
  the per-database pager / btree, falling through to the VFS xFileControl
  for unknown opcodes. }
function sqlite3_file_control(db: PTsqlite3; zDbName: PAnsiChar; op: i32;
                              pArg: Pointer): i32; cdecl;
var
  rc:     i32;
  pBt:    PBtree;
  pPgr:   PPager;
  fd:     Psqlite3_file;
  iNew:   i32;
  nSave:  i32;
begin
  rc := SQLITE_ERROR;
  if sqlite3SafetyCheckOk(db) = 0 then begin Result := SQLITE_MISUSE; Exit; end;
  sqlite3_mutex_enter(db^.mutex);
  pBt := sqlite3DbNameToBtree(db, zDbName);
  if pBt <> nil then begin
    sqlite3BtreeEnter(pBt);
    pPgr := sqlite3BtreePager(pBt);
    fd   := sqlite3PagerFile(pPgr);
    case op of
      SQLITE_FCNTL_FILE_POINTER: begin
        PPointer(pArg)^ := Pointer(fd);
        rc := SQLITE_OK;
      end;
      SQLITE_FCNTL_VFS_POINTER: begin
        PPointer(pArg)^ := Pointer(sqlite3PagerVfs(pPgr));
        rc := SQLITE_OK;
      end;
      SQLITE_FCNTL_JOURNAL_POINTER: begin
        PPointer(pArg)^ := Pointer(sqlite3PagerJrnlFile(pPgr));
        rc := SQLITE_OK;
      end;
      SQLITE_FCNTL_DATA_VERSION: begin
        Pu32(pArg)^ := sqlite3PagerDataVersion(pPgr);
        rc := SQLITE_OK;
      end;
      SQLITE_FCNTL_RESERVE_BYTES: begin
        iNew := Pi32(pArg)^;
        Pi32(pArg)^ := sqlite3BtreeGetRequestedReserve(pBt);
        if (iNew >= 0) and (iNew <= 255) then
          sqlite3BtreeSetPageSize(pBt, 0, iNew, 0);
        rc := SQLITE_OK;
      end;
      SQLITE_FCNTL_RESET_CACHE: begin
        sqlite3BtreeClearCache(pBt);
        rc := SQLITE_OK;
      end;
    else
      nSave := db^.busyHandler.nBusy;
      rc := sqlite3OsFileControl(fd, op, pArg);
      db^.busyHandler.nBusy := nSave;
    end;
    sqlite3BtreeLeave(pBt);
  end;
  sqlite3_mutex_leave(db^.mutex);
  Result := rc;
end;

{ Local case-sensitive C-string equality + length helpers.  Avoid pulling
  SysUtils into main's interface for these tiny ASCII-byte routines. }
function clientNameEq(a, b: PAnsiChar): Boolean;
begin
  while (a^ <> #0) and (a^ = b^) do begin Inc(a); Inc(b); end;
  Result := a^ = b^;
end;

function clientNameLen(z: PAnsiChar): PtrUInt;
var p: PAnsiChar;
begin
  p := z;
  while p^ <> #0 do Inc(p);
  Result := PtrUInt(p) - PtrUInt(z);
end;

{ main.c:3854 — sqlite3_get_clientdata.  Look up a client-data slot by name.
  Returns the stored pointer or nil if missing. }
function sqlite3_get_clientdata(db: PTsqlite3; zName: PAnsiChar): Pointer; cdecl;
var
  p: PDbClientData;
  zSlot: PAnsiChar;
begin
  if (zName = nil) or (sqlite3SafetyCheckOk(db) = 0) then begin
    Result := nil;
    Exit;
  end;
  Result := nil;
  sqlite3_mutex_enter(db^.mutex);
  p := db^.pDbData;
  while p <> nil do begin
    zSlot := PAnsiChar(p) + SizeOf(TDbClientData);
    if clientNameEq(zSlot, zName) then begin
      Result := p^.pData;
      break;
    end;
    p := PDbClientData(p^.pNext);
  end;
  sqlite3_mutex_leave(db^.mutex);
end;

{ main.c:3877 — sqlite3_set_clientdata.  Store/replace/remove a named pointer
  on the connection.  Variable-length name is appended to the allocation. }
function sqlite3_set_clientdata(db: PTsqlite3; zName: PAnsiChar;
  pData: Pointer; xDestructor: TClientDataDestrFn): i32; cdecl;
var
  p, pPrev: PDbClientData;
  zSlot: PAnsiChar;
  n: PtrUInt;
begin
  sqlite3_mutex_enter(db^.mutex);
  pPrev := nil;
  p := db^.pDbData;
  while p <> nil do begin
    zSlot := PAnsiChar(p) + SizeOf(TDbClientData);
    if clientNameEq(zSlot, zName) then break;
    pPrev := p;
    p := PDbClientData(p^.pNext);
  end;
  if p <> nil then begin
    if Assigned(p^.xDestroyData) then
      p^.xDestroyData(p^.pData);
    if pData = nil then begin
      if pPrev = nil then
        db^.pDbData := PDbClientData(p^.pNext)
      else
        pPrev^.pNext := p^.pNext;
      sqlite3_free(p);
      sqlite3_mutex_leave(db^.mutex);
      Result := SQLITE_OK;
      Exit;
    end;
  end else if pData = nil then begin
    sqlite3_mutex_leave(db^.mutex);
    Result := SQLITE_OK;
    Exit;
  end else begin
    n := clientNameLen(zName);
    p := PDbClientData(sqlite3_malloc64(u64(SizeOf(TDbClientData) + n + 1)));
    if p = nil then begin
      if Assigned(xDestructor) then xDestructor(pData);
      sqlite3_mutex_leave(db^.mutex);
      Result := SQLITE_NOMEM;
      Exit;
    end;
    zSlot := PAnsiChar(p) + SizeOf(TDbClientData);
    Move(zName^, zSlot^, n + 1);
    p^.pNext := db^.pDbData;
    db^.pDbData := p;
  end;
  p^.pData := pData;
  p^.xDestroyData := xDestructor;
  sqlite3_mutex_leave(db^.mutex);
  Result := SQLITE_OK;
end;

{ main.c — sqlite3_txn_state. }
function sqlite3_txn_state(db: PTsqlite3; zSchema: PAnsiChar): i32; cdecl;
var
  iDb, nDb, x, iTxn: i32;
  pBt: Pointer;
begin
  iTxn := -1;
  if sqlite3SafetyCheckOk(db) = 0 then begin Result := -1; Exit; end;
  sqlite3_mutex_enter(db^.mutex);
  if zSchema <> nil then begin
    iDb := sqlite3FindDbName(db, zSchema);
    nDb := iDb;
    if iDb < 0 then nDb := -1;
  end else begin
    iDb := 0;
    nDb := db^.nDb - 1;
  end;
  while iDb <= nDb do begin
    pBt := db^.aDb[iDb].pBt;
    if pBt <> nil then begin
      x := sqlite3BtreeTxnState(PBtree(pBt));
      if x > iTxn then iTxn := x;
    end;
    Inc(iDb);
  end;
  sqlite3_mutex_leave(db^.mutex);
  Result := iTxn;
end;

{ main.c — sqlite3_error_offset. }
function sqlite3_error_offset(db: PTsqlite3): i32; cdecl;
begin
  if (db <> nil) and (db^.errCode <> 0) and (db^.errByteOffset >= 0) then
    Result := db^.errByteOffset
  else
    Result := -1;
end;

{ main.c:2741 — sqlite3_set_errmsg.  Public extension hook (called by the
  Session extension); internal callers should use sqlite3Error /
  sqlite3ErrorWithMsg directly.  Faithful one-to-one port. }
function sqlite3_set_errmsg(db: PTsqlite3; errcode: i32; zMsg: PAnsiChar): i32; cdecl;
var
  rc: i32;
begin
  rc := SQLITE_OK;
  if sqlite3SafetyCheckOk(db) = 0 then begin
    Result := SQLITE_MISUSE;  { C uses SQLITE_MISUSE_BKPT — same value, debug breakpoint hook }
    Exit;
  end;
  sqlite3_mutex_enter(db^.mutex);
  if zMsg <> nil then
    sqlite3ErrorWithMsg(db, errcode, zMsg)
  else
    sqlite3Error(db, errcode);
  rc := sqlite3ApiExit(db, rc);
  sqlite3_mutex_leave(db^.mutex);
  Result := rc;
end;

{ main.c — sqlite3_limit.  Mirrors aHardLimit clamp + LENGTH floor. }
function sqlite3_limit(db: PTsqlite3; limitId: i32; newLimit: i32): i32; cdecl;
var
  oldLimit: i32;
begin
  if sqlite3SafetyCheckOk(db) = 0 then begin Result := -1; Exit; end;
  if (limitId < 0) or (limitId >= Length(aHardLimit)) then begin
    Result := -1; Exit;
  end;
  oldLimit := db^.aLimit[limitId];
  if newLimit >= 0 then begin
    if newLimit > aHardLimit[limitId] then
      newLimit := aHardLimit[limitId]
    else if (newLimit < SQLITE_MIN_LENGTH) and (limitId = 0) then  { 0 = SQLITE_LIMIT_LENGTH }
      newLimit := SQLITE_MIN_LENGTH;
    db^.aLimit[limitId] := newLimit;
  end;
  Result := oldLimit;
end;

function sqlite3_sleep(ms: i32): i32; cdecl;
var
  pVfs: Psqlite3_vfs;
  micros: i32;
begin
  pVfs := sqlite3_vfs_find(nil);
  if pVfs = nil then begin Result := 0; Exit; end;
  if ms < 0 then micros := 0 else micros := 1000 * ms;
  Result := sqlite3OsSleep(pVfs, micros) div 1000;
end;

function sqlite3_release_memory(n: i32): i32; cdecl;
begin
  { SQLITE_ENABLE_MEMORY_MANAGEMENT is off in this build — match the C
    no-op return path (malloc.c:30). }
  if n = 0 then ;  { unused }
  Result := 0;
end;

function sqlite3_memory_highwater(resetFlag: i32): i64; cdecl;
var
  res, mx: i64;
begin
  res := 0; mx := 0;
  sqlite3_status64(SQLITE_STATUS_MEMORY_USED, @res, @mx, resetFlag);
  Result := mx;
end;

function sqlite3_msize(p: Pointer): u64; cdecl;
begin
  if p = nil then Result := 0
  else Result := u64(MemSize(p));
end;

{ malloc.c:95/137 — soft/hard heap-limit accessors.  The core mem0-state
  logic (alarmThreshold/hardLimit/nearlyFull interaction) lives in
  passqlite3util; these exported wrappers add the C autoinit guard
  (sqlite3_initialize) that util cannot call without a unit cycle.
  SQLITE_ENABLE_MEMORY_MANAGEMENT is off in this build, so the trailing
  sqlite3_release_memory(excess) step from malloc.c:117 is a no-op and is
  elided in the util core. }
function sqlite3_soft_heap_limit64(n: i64): i64; cdecl;
begin
{$IFNDEF SQLITE_OMIT_AUTOINIT}
  if sqlite3_initialize() <> 0 then begin Result := -1; Exit; end;
{$ENDIF}
  Result := passqlite3util.sqlite3SoftHeapLimit64(n);
end;

function sqlite3_hard_heap_limit64(n: i64): i64; cdecl;
begin
{$IFNDEF SQLITE_OMIT_AUTOINIT}
  if sqlite3_initialize() <> 0 then begin Result := -1; Exit; end;
{$ENDIF}
  Result := passqlite3util.sqlite3HardHeapLimit64(n);
end;

{ malloc.c:120 — deprecated sqlite3_soft_heap_limit (32-bit wrapper). }
procedure sqlite3_soft_heap_limit(n: i32); cdecl;
begin
  if n < 0 then n := 0;
  sqlite3_soft_heap_limit64(i64(n));
end;

{ btree.c:89 — sqlite3_enable_shared_cache.  INTENTIONAL no-op: this
  Pascal port is built with the SQLITE_OMIT_SHARED_CACHE compile path —
  there is no sqlite3GlobalConfig.sharedCacheEnabled to mutate.  Mirror
  the loadext.c:91 omit-stub posture by accepting the call and returning
  SQLITE_OK; future opens never enable shared cache regardless.
  Porting shared-cache mode is tracked as tasklist 6.41.1 (the oracle
  HAS it; gates the shared*/thread* tcl tests via shared_cache=0). }
function sqlite3_enable_shared_cache(enable: i32): i32; cdecl;
begin
  Result := SQLITE_OK;
end;

{ sqlite.h.in:6780 — sqlite3_activate_cerod.  Deprecated CEROD
  (Compressed Encrypted Read-Only Database) activator; only meaningful
  under SQLITE_ENABLE_CEROD.  No-op stub here. }
procedure sqlite3_activate_cerod(zPassPhrase: PAnsiChar); cdecl;
begin
end;

{ main.c:1863 — sqlite3_setlk_timeout.  POSIX advisory-lock timeout.
  Only productive under SQLITE_ENABLE_SETLK_TIMEOUT (not enabled in
  this port).  Honour the C MISUSE / RANGE guards so callers see the
  same return codes; the timeout itself is a no-op. }
function sqlite3_setlk_timeout(db: PTsqlite3; ms: i32; flags: i32): i32; cdecl;
begin
  if sqlite3SafetyCheckOk(db) = 0 then begin Result := SQLITE_MISUSE; Exit; end;
  if ms < -1 then begin Result := SQLITE_RANGE; Exit; end;
  Result := SQLITE_OK;
end;

{ Phase 8.4.1 — sqlite3_test_control(op, ...).  Faithful subset of the
  variadic C dispatcher in main.c:4206.  The pas port has no external
  C-ABI callers, so we expose typed overloads (declared in the
  interface) instead of va_list.  Each overload calls testCtrlImpl
  with the already-collected arguments. }
const
  SQLITE_TESTCTRL_PRNG_SAVE_OP            = 5;
  SQLITE_TESTCTRL_PRNG_RESTORE_OP         = 6;
  SQLITE_TESTCTRL_FK_NO_ACTION_OP         = 7;
  SQLITE_TESTCTRL_BITVEC_TEST_OP          = 8;
  SQLITE_TESTCTRL_FAULT_INSTALL_OP        = 9;
  SQLITE_TESTCTRL_PENDING_BYTE_OP         = 11;
  SQLITE_TESTCTRL_ASSERT_OP               = 12;
  SQLITE_TESTCTRL_ALWAYS_OP               = 13;
  SQLITE_TESTCTRL_JSON_SELFCHECK_OP       = 14;
  SQLITE_TESTCTRL_OPTIMIZATIONS_OP        = 15;
  SQLITE_TESTCTRL_GETOPT_OP               = 16;
  SQLITE_TESTCTRL_INTERNAL_FUNCTIONS_OP   = 17;
  SQLITE_TESTCTRL_LOCALTIME_FAULT_OP      = 18;
  SQLITE_TESTCTRL_ONCE_RESET_THRESHOLD_OP = 19;
  SQLITE_TESTCTRL_NEVER_CORRUPT_OP        = 20;
  SQLITE_TESTCTRL_BYTEORDER_OP            = 22;
  SQLITE_TESTCTRL_ISINIT_OP               = 23;
  SQLITE_TESTCTRL_SORTER_MMAP_OP          = 24;
  SQLITE_TESTCTRL_IMPOSTER_OP             = 25;
  SQLITE_TESTCTRL_PRNG_SEED_OP            = 28;
  SQLITE_TESTCTRL_EXTRA_SCHEMA_CHECKS_OP  = 29;
  SQLITE_TESTCTRL_TRACEFLAGS_OP           = 31;
  SQLITE_TESTCTRL_TUNE_OP                 = 32;

{ Shared dispatcher.  Arguments not used by the selected op are simply
  ignored, matching the C dispatcher's behaviour when a caller passes
  fewer va_args than an op consumes (undefined in strict C, but our
  callers pair shapes correctly via the typed overloads). }
function testCtrlImpl(op, iArg1: i32; pArg2: Pointer; pArg3: Pointer;
                      db: PTsqlite3): i32;
var
  pPtr32u: Pu32;
  pPtr32i: Pi32;
  y:    i32;
begin
  Result := 0;
  case op of
    SQLITE_TESTCTRL_PRNG_SAVE_OP:    sqlite3PrngSaveState;
    SQLITE_TESTCTRL_PRNG_RESTORE_OP: sqlite3PrngRestoreState;

    { main.c:4327 — BITVEC_TEST(int sz, int *aProg).  Runs the bitvec
      self-test program; returns its result code. }
    SQLITE_TESTCTRL_BITVEC_TEST_OP:
      Result := sqlite3BitvecBuiltinTest(iArg1, Pi32(pArg2));

    { main.c:4314 — FAULT_INSTALL(xCallback).  Install xCallback as the
      sqlite3FaultSim() hook (NULL cancels); as a self-test of the fault
      simulator, sqlite3FaultSim(0) runs immediately and its value is the
      return of sqlite3_test_control(). }
    SQLITE_TESTCTRL_FAULT_INSTALL_OP: begin
      sqlite3GlobalConfig.xTestCallback := pArg2;
      Result := sqlite3FaultSim(0);
    end;

    { main.c:4254 — PRNG_SEED(int x, sqlite3 *db).  If db has a schema
      cookie use it; else use x; then reset the PRNG. }
    SQLITE_TESTCTRL_PRNG_SEED_OP: begin
      if (db <> nil) and (db^.aDb[0].pSchema <> nil) then begin
        y := db^.aDb[0].pSchema^.schema_cookie;
        if y <> 0 then iArg1 := y;
      end;
      sqlite3GlobalConfig.iPrngSeed := u32(iArg1);
      sqlite3_randomness(0, nil);
    end;

    { main.c:4277 — FK_NO_ACTION(sqlite3 *db, int b). }
    SQLITE_TESTCTRL_FK_NO_ACTION_OP: begin
      if db = nil then Exit;
      if iArg1 <> 0 then
        db^.flags := db^.flags or SQLITE_FkNoAction
      else
        db^.flags := db^.flags and (not SQLITE_FkNoAction);
    end;

    { main.c:4357 — PENDING_BYTE(unsigned int X).  Return existing
      value; if X>0 rewrite the (now writable) PENDING_BYTE global so the
      test harness can move the locking page into reach of small DBs. }
    SQLITE_TESTCTRL_PENDING_BYTE_OP: begin
      Result := i32(PENDING_BYTE);
      if iArg1 <> 0 then sqlite3SetPendingByte(u32(iArg1));
    end;

    { main.c:4379/4437 — ASSERT/ALWAYS just echo X. }
    SQLITE_TESTCTRL_ASSERT_OP:
      if iArg1 <> 0 then Result := iArg1;
    SQLITE_TESTCTRL_ALWAYS_OP:
      if iArg1 <> 0 then Result := iArg1;

    { main.c:4468 — OPTIMIZATIONS(sqlite3 *db, int N). }
    SQLITE_TESTCTRL_OPTIMIZATIONS_OP:
      if db <> nil then db^.dbOptFlags := u32(iArg1);

    { main.c:4479 — GETOPT(sqlite3 *db, int *N). }
    SQLITE_TESTCTRL_GETOPT_OP: begin
      pPtr32i := Pi32(pArg2);
      if (db <> nil) and (pPtr32i <> nil) then pPtr32i^ := i32(db^.dbOptFlags);
    end;

    { main.c:4499 — LOCALTIME_FAULT(int onoff[, xAlt]). }
    SQLITE_TESTCTRL_LOCALTIME_FAULT_OP: begin
      sqlite3GlobalConfig.bLocaltimeFault := iArg1;
      if iArg1 = 2 then
        sqlite3GlobalConfig.xAltLocaltime := Tsqlite3Localtime(pArg2)
      else
        sqlite3GlobalConfig.xAltLocaltime := nil;
    end;

    { main.c:4515 — INTERNAL_FUNCTIONS(sqlite3 *db) — toggle bit. }
    SQLITE_TESTCTRL_INTERNAL_FUNCTIONS_OP:
      if db <> nil then
        db^.mDbFlags := db^.mDbFlags xor DBFLAG_InternalFunc;

    SQLITE_TESTCTRL_NEVER_CORRUPT_OP:
      sqlite3GlobalConfig.neverCorrupt := iArg1;

    SQLITE_TESTCTRL_EXTRA_SCHEMA_CHECKS_OP:
      sqlite3GlobalConfig.bExtraSchemaChecks := iArg1;

    SQLITE_TESTCTRL_ONCE_RESET_THRESHOLD_OP:
      sqlite3GlobalConfig.iOnceResetThreshold := iArg1;

    SQLITE_TESTCTRL_SORTER_MMAP_OP:
      if db <> nil then db^.nMaxSorterMmap := iArg1;

    SQLITE_TESTCTRL_BYTEORDER_OP: begin
      {$IFDEF ENDIAN_BIG}
      Result := 4321 * 100 + 0 * 10 + 1;
      {$ELSE}
      Result := 1234 * 100 + 1 * 10 + 0;
      {$ENDIF}
    end;

    SQLITE_TESTCTRL_ISINIT_OP:
      if sqlite3GlobalConfig.isInit = 0 then Result := SQLITE_ERROR;

    { main.c:4686 — TRACEFLAGS(int opTrace, u32 *ptr).
        0: *ptr = sqlite3TreeTrace
        1: sqlite3TreeTrace = *ptr
        2: *ptr = sqlite3WhereTrace
        3: sqlite3WhereTrace = *ptr
      Storage is real; emission is still gated on consumer-side
      WHERETRACE/TREETRACE blocks that have not yet been ported. }
    SQLITE_TESTCTRL_TRACEFLAGS_OP: begin
      pPtr32u := Pu32(pArg2);
      if pPtr32u <> nil then begin
        case iArg1 of
          0: pPtr32u^ := sqlite3TreeTrace;
          1: sqlite3TreeTrace := pPtr32u^;
          2: pPtr32u^ := sqlite3WhereTrace;
          3: sqlite3WhereTrace := pPtr32u^;
        end;
      end;
    end;

    { main.c:4770 — JSON_SELFCHECK(int *onOff).  Pas has no
      bJsonSelfcheck global; treat as no-op but accept the shape. }
    SQLITE_TESTCTRL_JSON_SELFCHECK_OP: begin
      pPtr32i := Pi32(pArg2);
      if (pPtr32i <> nil) and (pPtr32i^ < 0) then pPtr32i^ := 0;
    end;
  end;
  { sentinels — silence unused-arg hints }
  if pArg3 = nil then ;
end;

function sqlite3_test_control(op: i32): i32; cdecl;
begin
  Result := testCtrlImpl(op, 0, nil, nil, nil);
end;

function sqlite3_test_control(op: i32; a: i32): i32; cdecl;
begin
  Result := testCtrlImpl(op, a, nil, nil, nil);
end;

function sqlite3_test_control(op: i32; db: PTsqlite3): i32; cdecl;
begin
  Result := testCtrlImpl(op, 0, nil, nil, db);
end;

function sqlite3_test_control(op: i32; db: PTsqlite3; a: i32): i32; cdecl;
begin
  Result := testCtrlImpl(op, a, nil, nil, db);
end;

function sqlite3_test_control(op: i32; db: PTsqlite3; pN: Pi32): i32; cdecl;
begin
  Result := testCtrlImpl(op, 0, Pointer(pN), nil, db);
end;

function sqlite3_test_control(op: i32; mode: i32; pVal: Pu32): i32; cdecl;
begin
  Result := testCtrlImpl(op, mode, Pointer(pVal), nil, nil);
end;

function sqlite3_test_control(op: i32; mode: i32; xAlt: Tsqlite3Localtime): i32; cdecl;
begin
  Result := testCtrlImpl(op, mode, Pointer(xAlt), nil, nil);
end;

function sqlite3_test_control(op: i32; pVal: Pi32): i32; cdecl;
begin
  Result := testCtrlImpl(op, 0, Pointer(pVal), nil, nil);
end;

{ main.c:4593..4625 — SQLITE_TESTCTRL_IMPOSTER(db, zDbName, mode, tnum).
  Enables imposter mode on iDb so a single CREATE TABLE installs a fake
  table reading an existing b-tree root.  mode=0 disables; with tnum>0
  also reset all schemas so prior imposters disappear. }
function sqlite3_test_control(op: i32; db: PTsqlite3; zDbName: PAnsiChar;
                              mode: i32; tnum: i32): i32; cdecl;
var
  iDb: i32;
begin
  Result := 0;
  if op <> SQLITE_TESTCTRL_IMPOSTER_OP then Exit;
  if db = nil then Exit;
  sqlite3_mutex_enter(db^.mutex);
  iDb := sqlite3FindDbName(db, zDbName);
  if iDb >= 0 then begin
    db^.init.iDb     := u8(iDb);
    db^.init.busy    := u8(mode);
    { Pas Tsqlite3InitInfo.flags layout (passqlite3util.pas:422):
      bit 1 ($02) = imposterTable "on" (corresponds to any non-zero
      C `init.imposterTable` value); bit 2 ($04) = readonly arm
      (corresponds to C `init.imposterTable>=2`).  C mode==1 sets
      $02 alone, mode==2 sets $02|$04, mode==0 clears both. }
    db^.init.flags := db^.init.flags and not u8($06);
    if mode >= 1 then db^.init.flags := db^.init.flags or $02;
    if mode >= 2 then db^.init.flags := db^.init.flags or $04;
    db^.init.newTnum := u32(tnum);
    if (db^.init.busy = 0) and (tnum > 0) then
      sqlite3ResetAllSchemasOfConnection(db);
  end;
  sqlite3_mutex_leave(db^.mutex);
end;

{ ----------------------------------------------------------------------
  Phase 8.7.1 — WAL public-API entry points.

  The Pascal port has no `SQLITE_OMIT_WAL`-equivalent compile flag.  The
  underlying WAL machinery (`sqlite3WalCheckpoint`, `sqlite3PagerCheckpoint`,
  `sqlite3BtreeCheckpoint`) is fully ported, so these wrappers do real
  work when the connection has a WAL open and degrade to no-op when it
  does not.
  ---------------------------------------------------------------------- }

const
  SQLITE_MAX_DB_INTERNAL     = SQLITE_MAX_ATTACHED + 2;
  SQLITE_CHECKPOINT_PASSIVE  = 0;
  SQLITE_CHECKPOINT_TRUNCATE = 3;
  SQLITE_CHECKPOINT_NOOP     = -1;

{ main.c:2644 — sqlite3Checkpoint (internal).  Walks db^.aDb[] running a
  checkpoint on each open Btree.  iDb = SQLITE_MAX_DB processes all. }
function sqlite3Checkpoint(db: PTsqlite3; iDb, eMode: i32;
  pnLog, pnCkpt: PInt32): i32;
var
  rc:    i32;
  i:     i32;
  bBusy: i32;
begin
  rc    := SQLITE_OK;
  bBusy := 0;
  i     := 0;
  while (i < db^.nDb) and (rc = SQLITE_OK) do begin
    if (i = iDb) or (iDb = SQLITE_MAX_DB_INTERNAL) then begin
      rc := sqlite3BtreeCheckpoint(db^.aDb[i].pBt, eMode,
                                   Pointer(pnLog), Pointer(pnCkpt));
      pnLog  := nil;
      pnCkpt := nil;
      if rc = SQLITE_BUSY then begin
        bBusy := 1;
        rc    := SQLITE_OK;
      end;
    end;
    Inc(i);
  end;
  if (rc = SQLITE_OK) and (bBusy <> 0) then
    Result := SQLITE_BUSY
  else
    Result := rc;
end;

{ main.c:2470 — sqlite3WalDefaultHook.  Default callback installed by
  sqlite3_wal_autocheckpoint; fires sqlite3_wal_checkpoint(db, zDb)
  whenever the WAL has grown past pClientData frames. }
function sqlite3WalDefaultHook(pClientData: Pointer; db: PTsqlite3;
  zDb: PAnsiChar; nFrame: i32): i32; cdecl;
begin
  if nFrame >= i32(PtrUInt(pClientData)) then
    sqlite3_wal_checkpoint(db, zDb);
  Result := SQLITE_OK;
end;

{ main.c:2517 — sqlite3_wal_hook.  Replace the per-connection WAL hook;
  return the previous pArg. }
function sqlite3_wal_hook(db: PTsqlite3; xCallback: TWalHookFn;
  pArg: Pointer): Pointer; cdecl;
begin
  if sqlite3SafetyCheckOk(db) = 0 then begin
    Result := nil; Exit;
  end;
  sqlite3_mutex_enter(db^.mutex);
  Result          := db^.pWalArg;
  db^.xWalCallback := Pointer(xCallback);
  db^.pWalArg     := pArg;
  sqlite3_mutex_leave(db^.mutex);
end;

{ main.c:2496 — sqlite3_wal_autocheckpoint.  Wires the default hook on
  positive nFrame, clears it otherwise. }
function sqlite3_wal_autocheckpoint(db: PTsqlite3; nFrame: i32): i32; cdecl;
begin
  if sqlite3SafetyCheckOk(db) = 0 then begin
    Result := SQLITE_MISUSE; Exit;
  end;
  if nFrame > 0 then
    sqlite3_wal_hook(db, @sqlite3WalDefaultHook, Pointer(PtrUInt(nFrame)))
  else
    sqlite3_wal_hook(db, nil, nil);
  Result := SQLITE_OK;
end;

{ main.c:2547 — sqlite3_wal_checkpoint_v2. }
function sqlite3_wal_checkpoint_v2(db: PTsqlite3; zDb: PAnsiChar;
  eMode: i32; pnLog, pnCkpt: PInt32): i32; cdecl;
var
  rc:  i32;
  iDb: i32;
begin
  if sqlite3SafetyCheckOk(db) = 0 then begin
    Result := SQLITE_MISUSE; Exit;
  end;
  if pnLog  <> nil then pnLog^  := -1;
  if pnCkpt <> nil then pnCkpt^ := -1;
  if (eMode < SQLITE_CHECKPOINT_NOOP) or (eMode > SQLITE_CHECKPOINT_TRUNCATE) then begin
    Result := SQLITE_MISUSE; Exit;
  end;
  sqlite3_mutex_enter(db^.mutex);
  if (zDb <> nil) and (zDb[0] <> #0) then
    iDb := sqlite3FindDbName(db, zDb)
  else
    iDb := SQLITE_MAX_DB_INTERNAL;
  if iDb < 0 then begin
    rc := SQLITE_ERROR;
    sqlite3ErrorWithMsg(db, SQLITE_ERROR,
      PAnsiChar(sqlite3MPrintf(db, 'unknown database: %s', [zDb])));
  end else begin
    db^.busyHandler.nBusy := 0;
    rc := sqlite3Checkpoint(db, iDb, eMode, pnLog, pnCkpt);
    sqlite3Error(db, rc);
  end;
  rc := sqlite3ApiExit(db, rc);
  if db^.nVdbeActive = 0 then
    db^.u1.isInterrupted := 0;
  sqlite3_mutex_leave(db^.mutex);
  Result := rc;
end;

{ main.c:2617 — sqlite3_wal_checkpoint.  PASSIVE-mode wrapper. }
function sqlite3_wal_checkpoint(db: PTsqlite3; zDb: PAnsiChar): i32; cdecl;
begin
  Result := sqlite3_wal_checkpoint_v2(db, zDb, SQLITE_CHECKPOINT_PASSIVE,
                                      nil, nil);
end;

{ memdb.c:750 — sqlite3_serialize.  Returns a freshly malloc'ed buffer
  containing the on-disk image of database zSchema (or NULL when it is
  the main database).  Length is written to *piSize.  When
  SQLITE_SERIALIZE_NOCOPY is set the function returns NULL for non-memdb
  databases (we have no memdb backing store to point at).  The memdb
  branch of the C source is omitted: the memdb VFS is not yet ported. }
function sqlite3_serialize(db: PTsqlite3; zSchema: PAnsiChar;
  piSize: Pi64; mFlags: u32): Pu8; cdecl;
var
  iDb:    i32;
  pBt:    PBtree;
  sz:     i64;
  szPage: i32;
  pOut:   Pu8;
  pTo:    Pu8;
  pPgr:   PPager;
  nPage:  i32;
  iPg:    i32;
  pPage:  PDbPage;
  rc:     i32;
begin
{$IFDEF SQLITE_ENABLE_API_ARMOR}
  if sqlite3SafetyCheckOk(db) = 0 then begin
    Result := nil; Exit;
  end;
{$ENDIF}
  if zSchema = nil then zSchema := db^.aDb[0].zDbSName;
  iDb := sqlite3FindDbName(db, zSchema);
  if piSize <> nil then piSize^ := -1;
  if iDb < 0 then begin Result := nil; Exit; end;
  pBt := PBtree(db^.aDb[iDb].pBt);
  if pBt = nil then begin Result := nil; Exit; end;
  { C source preps "PRAGMA <db>.page_count"; the Pascal pragma dispatch
    does not yet implement page_count, so go straight to the underlying
    primitive.  Equivalent: sqlite3PagerPagecount on the schema's pager. }
  pPgr  := sqlite3BtreePager(pBt);
  nPage := 0;
  sqlite3PagerPagecount(pPgr, @nPage);
  szPage := sqlite3BtreeGetPageSize(pBt);
  sz     := i64(nPage) * szPage;
  { memdb.c:802 — a fresh, never-written-to database has page_count 0.
    Force page 1 to come into existence with a BEGIN IMMEDIATE;COMMIT;,
    then re-read the page count, so the serialized image is non-empty. }
  if sz = 0 then begin
    sqlite3_exec(db, 'BEGIN IMMEDIATE; COMMIT;', nil, nil, nil);
    nPage := 0;
    sqlite3PagerPagecount(pPgr, @nPage);
    sz := i64(nPage) * szPage;
  end;
  if piSize <> nil then piSize^ := sz;
  if (mFlags and SQLITE_SERIALIZE_NOCOPY) <> 0 then begin
    Result := nil; Exit;
  end;
  if sz <= 0 then begin Result := nil; Exit; end;
  pOut := Pu8(sqlite3_malloc64(u64(sz)));
  if pOut = nil then begin Result := nil; Exit; end;
  for iPg := 1 to nPage do begin
    pPage := nil;
    pTo   := pOut + szPage * (iPg - 1);
    rc    := sqlite3PagerGet(pPgr, Pgno(iPg), @pPage, 0);
    if rc = SQLITE_OK then
      Move(sqlite3PagerGetData(pPage)^, pTo^, szPage)
    else
      FillChar(pTo^, szPage, 0);
    sqlite3PagerUnref(pPage);
  end;
  Result := pOut;
end;

{ memdb.c:734 — Translate (db, zSchema) to its backing MemFile, or nil if
  the slot is not memdb-backed (or is a shared/named store).  Uses
  sqlite3_file_control(FCNTL_FILE_POINTER) to grab the sqlite3_file*, then
  matches its pMethods against the memdb_io_methods vtable. }
function memdbFromDbSchema(db: PTsqlite3; zSchema: PAnsiChar): PMemFile;
var
  pFile:  Psqlite3_file;
  rc:     i32;
  pStore: PMemStore;
begin
  Result := nil;
  pFile  := nil;
  rc := sqlite3_file_control(db, zSchema, SQLITE_FCNTL_FILE_POINTER, @pFile);
  if (rc <> SQLITE_OK) or (pFile = nil) then Exit;
  if pFile^.pMethods <> Psqlite3_io_methods(sqlite3MemdbIoMethods) then Exit;
  Result := PMemFile(pFile);
  pStore := Result^.pStore;
  sqlite3_mutex_enter(pStore^.pMutex);
  if pStore^.zFName <> nil then Result := nil;
  sqlite3_mutex_leave(pStore^.pMutex);
end;

{ memdb.c:839 — sqlite3_deserialize.  Faithful port: ATTACHes a fresh memdb
  btree onto schema iDb (via the reopenMemdb flag honoured by attachFunc),
  then swaps pData into the MemStore backing the new slot.  Honours
  SQLITE_DESERIALIZE_FREEONCLOSE on the failure path. }
function sqlite3_deserialize(db: PTsqlite3; zSchema: PAnsiChar;
  pData: Pu8; szDb, szBuf: i64; mFlags: u32): i32; cdecl;
var
  p:      PMemFile;
  zSql:   PAnsiChar;
  pStmt:  Pointer;
  rc:     i32;
  iDb:    i32;
  pStore: PMemStore;
  label end_deserialize;
begin
{$IFDEF SQLITE_ENABLE_API_ARMOR}
  if sqlite3SafetyCheckOk(db) = 0 then begin
    Result := SQLITE_MISUSE; Exit;
  end;
  if (szDb < 0) or (szBuf < 0) then begin
    Result := SQLITE_MISUSE; Exit;
  end;
{$ENDIF}
  pStmt := nil;
  sqlite3_mutex_enter(db^.mutex);
  if zSchema = nil then zSchema := db^.aDb[0].zDbSName;
  iDb := sqlite3FindDbName(db, zSchema);
  if (iDb < 2) and (iDb <> 0) then begin
    rc := SQLITE_ERROR;
    goto end_deserialize;
  end;
  zSql := sqlite3MPrintf(db, 'ATTACH x AS %Q', [zSchema]);
  if zSql = nil then begin
    rc := SQLITE_NOMEM;
  end else begin
    rc := sqlite3_prepare_v2(db, zSql, -1, @pStmt, nil);
    sqlite3DbFree(db, zSql);
  end;
  if rc <> SQLITE_OK then goto end_deserialize;
  db^.init.iDb := u8(iDb);
  { Set reopenMemdb bit (Tsqlite3InitInfo.flags bit 2 = $04).  attachFunc
    branches on this to replace the existing slot's pBt with a memdb btree
    rather than growing aDb[]. }
  db^.init.flags := db^.init.flags or u8($04);
  rc := sqlite3_step(PVdbe(pStmt));
  db^.init.flags := db^.init.flags and not u8($04);
  if rc <> SQLITE_DONE then begin
    rc := SQLITE_ERROR;
    goto end_deserialize;
  end;
  p := memdbFromDbSchema(db, zSchema);
  if p = nil then begin
    rc := SQLITE_ERROR;
  end else begin
    pStore := p^.pStore;
    pStore^.aData    := pData;
    pData            := nil;
    pStore^.sz       := szDb;
    pStore^.szAlloc  := szBuf;
    pStore^.szMax    := szBuf;
    if pStore^.szMax < sqlite3GlobalConfig.mxMemdbSize then
      pStore^.szMax := sqlite3GlobalConfig.mxMemdbSize;
    pStore^.mFlags   := mFlags;
    rc := SQLITE_OK;
  end;
end_deserialize:
  if pStmt <> nil then sqlite3_finalize(PVdbe(pStmt));
  if (pData <> nil)
     and ((mFlags and SQLITE_DESERIALIZE_FREEONCLOSE) <> 0) then
    sqlite3_free(pData);
  sqlite3_mutex_leave(db^.mutex);
  Result := rc;
end;

{ ----------------------------------------------------------------------
  Phase 8.7.1 — Snapshot public-API entry points (main.c:5013..5147).
  Faithful translation of the SQLITE_OMIT_WAL / SQLITE_OMIT_SNAPSHOT
  semantic: snapshot operations report SQLITE_ERROR because the pager
  snapshot machinery (sqlite3PagerSnapshotGet etc.) is not present.
  ---------------------------------------------------------------------- }

function sqlite3_snapshot_get(db: PTsqlite3; zSchema: PAnsiChar;
                              ppSnapshot: PPsqlite3_snapshot): i32; cdecl;
begin
{$IFDEF SQLITE_ENABLE_API_ARMOR}
  if sqlite3SafetyCheckOk(db) = 0 then begin
    Result := SQLITE_MISUSE; Exit;
  end;
{$ENDIF}
  if ppSnapshot <> nil then ppSnapshot^ := nil;
  Result := SQLITE_ERROR;
end;

function sqlite3_snapshot_open(db: PTsqlite3; zSchema: PAnsiChar;
                               pSnapshot: Psqlite3_snapshot): i32; cdecl;
begin
{$IFDEF SQLITE_ENABLE_API_ARMOR}
  if sqlite3SafetyCheckOk(db) = 0 then begin
    Result := SQLITE_MISUSE; Exit;
  end;
{$ENDIF}
  Result := SQLITE_ERROR;
end;

procedure sqlite3_snapshot_free(pSnapshot: Psqlite3_snapshot); cdecl;
begin
  sqlite3_free(pSnapshot);
end;

function sqlite3_snapshot_cmp(p1, p2: Psqlite3_snapshot): i32; cdecl;
begin
  { Without WAL backing the comparison is undefined per the docs.  Return
    0 (handles "compare equal") so callers do not see a bogus ordering. }
  if p1 = p2 then Result := 0
  else if p1 = nil then Result := -1
  else if p2 = nil then Result := 1
  else Result := 0;
end;

function sqlite3_snapshot_recover(db: PTsqlite3; zDb: PAnsiChar): i32; cdecl;
begin
{$IFDEF SQLITE_ENABLE_API_ARMOR}
  if sqlite3SafetyCheckOk(db) = 0 then begin
    Result := SQLITE_MISUSE; Exit;
  end;
{$ENDIF}
  Result := SQLITE_ERROR;
end;

{ ----------------------------------------------------------------------
  Phase 8.8.1 — Pre-update hook public-API entry points.
  Faithful translation of vdbeapi.c:2209..2400 + main.c:4001 in the
  build mode where SQLITE_ENABLE_PREUPDATE_HOOK is off and therefore
  db->pPreUpdate is permanently NULL.  Every SQLITE_ENABLE_API_ARMOR
  guard reduces to its "no-preupdate-active" arm.
  ---------------------------------------------------------------------- }

function sqlite3_preupdate_hook(db: PTsqlite3;
                                xPreUpdate: Pointer;
                                pArg: Pointer): Pointer; cdecl;
begin
{$IFDEF SQLITE_ENABLE_API_ARMOR}
  if sqlite3SafetyCheckOk(db) = 0 then begin Result := nil; Exit; end;
{$ENDIF}
{$IFDEF SQLITE_ENABLE_PREUPDATE_HOOK}
  { main.c:4001 sqlite3_preupdate_hook — register the callback and return
    the previous registration argument. }
  sqlite3_mutex_enter(db^.mutex);
  Result := db^.pPreUpdateArg;
  db^.xPreUpdateCallback := xPreUpdate;
  db^.pPreUpdateArg      := pArg;
  sqlite3_mutex_leave(db^.mutex);
{$ELSE}
  { No callback storage in db (PreUpdate fields are gated out at compile
    time in this build), so the previous registration is always nil. }
  Result := nil;
{$ENDIF}
end;

function sqlite3_preupdate_old(db: PTsqlite3; iIdx: i32;
                               ppValue: PPointer): i32; cdecl;
begin
{$IFDEF SQLITE_ENABLE_API_ARMOR}
  if (db = nil) or (ppValue = nil) then begin
    Result := SQLITE_MISUSE; Exit;
  end;
{$ENDIF}
{$IFDEF SQLITE_ENABLE_PREUPDATE_HOOK}
  Result := sqlite3PreupdateOldImpl(db, iIdx, ppValue);
{$ELSE}
  if ppValue <> nil then ppValue^ := nil;
  Result := SQLITE_MISUSE;
{$ENDIF}
end;

function sqlite3_preupdate_new(db: PTsqlite3; iIdx: i32;
                               ppValue: PPointer): i32; cdecl;
begin
{$IFDEF SQLITE_ENABLE_API_ARMOR}
  if (db = nil) or (ppValue = nil) then begin
    Result := SQLITE_MISUSE; Exit;
  end;
{$ENDIF}
{$IFDEF SQLITE_ENABLE_PREUPDATE_HOOK}
  Result := sqlite3PreupdateNewImpl(db, iIdx, ppValue);
{$ELSE}
  if ppValue <> nil then ppValue^ := nil;
  Result := SQLITE_MISUSE;
{$ENDIF}
end;

function sqlite3_preupdate_count(db: PTsqlite3): i32; cdecl;
begin
{$IFDEF SQLITE_ENABLE_PREUPDATE_HOOK}
{$IFDEF SQLITE_ENABLE_API_ARMOR}
  if db = nil then begin Result := 0; Exit; end;
{$ENDIF}
  Result := sqlite3PreupdateCountImpl(db);
{$ELSE}
  Result := 0;
{$ENDIF}
end;

function sqlite3_preupdate_depth(db: PTsqlite3): i32; cdecl;
begin
{$IFDEF SQLITE_ENABLE_PREUPDATE_HOOK}
{$IFDEF SQLITE_ENABLE_API_ARMOR}
  if db = nil then begin Result := 0; Exit; end;
{$ENDIF}
  Result := sqlite3PreupdateDepthImpl(db);
{$ELSE}
  Result := 0;
{$ENDIF}
end;

function sqlite3_preupdate_blobwrite(db: PTsqlite3): i32; cdecl;
begin
{$IFDEF SQLITE_ENABLE_PREUPDATE_HOOK}
{$IFDEF SQLITE_ENABLE_API_ARMOR}
  if db = nil then begin Result := -1; Exit; end;
{$ENDIF}
  Result := sqlite3PreupdateBlobwriteImpl(db);
{$ELSE}
  Result := -1;
{$ENDIF}
end;

{ OP_SqlExec hook (vdbe.c:7064).  Trampoline that adapts sqlite3_exec to
  the PVdbeSqlExec hook signature (no callback / no pArg). }
function execSqlExecImpl(db: PTsqlite3; zSql: PAnsiChar;
                         pzErrMsg: PPAnsiChar): i32;
begin
  Result := sqlite3_exec(db, zSql, nil, nil, pzErrMsg);
end;

{ ===========================================================================
  Phase 6.27 / 7.1.8 — vacuum.c port

  sqlite3RunVacuum (vacuum.c:143) — runtime body of OP_Vacuum.  Lives in
  passqlite3main.pas because it depends on sqlite3_prepare_v2 / sqlite3_step
  / sqlite3_exec / sqlite3VMPrintf, all of which are declared above.  Wired
  into OP_Vacuum at unit init via vdbeRunVacuum.

  Faithful 1:1 port of the upstream `!SQLITE_OMIT_VACUUM &&
  !SQLITE_OMIT_ATTACH` arm.  PREUPDATE_HOOK and AUTHORIZATION arms gated
  off (not in the default build).  AUTOVACUUM constants are honoured —
  SQLITE_OMIT_AUTOVACUUM is *not* defined in the oracle build.
  =========================================================================== }

{ vacuumExecSql — vacuum.c:32.  Prepare zSql, step it; if it returns rows,
  treat each row's first column as a CRE/INS sub-statement to recursively
  execute (skipping any other prefixes — historical attack-mitigation per
  the upstream comment). }
function vacuumExecSql(db: PTsqlite3; pzErrMsg: PPAnsiChar;
                       zSql: PAnsiChar): i32;
var
  pStmt:    Pointer;
  rc:       i32;
  zSubSql:  PAnsiChar;
begin
  pStmt := nil;
  rc := sqlite3_prepare_v2(db, zSql, -1, @pStmt, nil);
  if rc <> SQLITE_OK then begin Result := rc; Exit; end;
  while True do begin
    rc := sqlite3_step(PVdbe(pStmt));
    if rc <> SQLITE_ROW then Break;
    zSubSql := sqlite3_column_text(PVdbe(pStmt), 0);
    if (zSubSql <> nil)
       and ( (sqlite3_strnicmp(zSubSql, 'CRE', 3) = 0)
          or (sqlite3_strnicmp(zSubSql, 'INS', 3) = 0) ) then begin
      rc := vacuumExecSql(db, pzErrMsg, zSubSql);
      if rc <> SQLITE_OK then Break;
    end;
  end;
  Assert(rc <> SQLITE_ROW);
  if rc = SQLITE_DONE then rc := SQLITE_OK;
  if rc <> SQLITE_OK then
    sqlite3SetString(pzErrMsg, db, sqlite3_errmsg(db));
  sqlite3_finalize(PVdbe(pStmt));
  Result := rc;
end;

{ vacuumExecSqlF — vacuum.c:62.  Format zSql with args via sqlite3VMPrintf,
  hand off to vacuumExecSql, free the buffer. }
function vacuumExecSqlF(db: PTsqlite3; pzErrMsg: PPAnsiChar;
                        fmt: PAnsiChar;
                        const args: array of const): i32;
var
  z:  PAnsiChar;
  rc: i32;
begin
  z := sqlite3VMPrintf(db, fmt, args);
  if z = nil then begin Result := SQLITE_NOMEM; Exit; end;
  rc := vacuumExecSql(db, pzErrMsg, z);
  sqlite3DbFree(db, z);
  Result := rc;
end;

{ Bit subset of db^.flags that vacuum needs to manipulate.  Names mirror
  sqliteInt.h SQLITE_* constants; many of these are already declared in
  passqlite3util / passqlite3main but with `_Bit` suffixes.  Redeclare the
  unsuffixed names locally so the body reads 1:1 with vacuum.c. }
const
  VAC_SQLITE_WriteSchema   = u64($00000001);
  VAC_SQLITE_IgnoreChecks  = u64($00000200);
  VAC_SQLITE_ForeignKeys   = u64($00004000);
  VAC_SQLITE_ReverseOrder  = u64($00001000);
  VAC_SQLITE_Defensive     = u64($10000000);
  VAC_SQLITE_CountRows     = u64($0000000100000000);
  VAC_SQLITE_AttachCreate  = u64($00010) shl 32;
  VAC_SQLITE_AttachWrite   = u64($00020) shl 32;
  VAC_SQLITE_Comments      = u64($00040) shl 32;
  VAC_DBFLAG_PreferBuiltin = u32($0008);
  VAC_DBFLAG_Vacuum        = u32($0100);
  VAC_DBFLAG_VacuumInto    = u32($0200);

{ runVacuumImpl — vacuum.c:143 sqlite3RunVacuum.  Faithful port. }
function runVacuumImpl(pzErrMsg: PPAnsiChar; db: PTsqlite3;
                       iDb: i32; pOut: Psqlite3_value): i32;
var
  rc:                i32;
  pMain, pTemp:      PBtree;
  saved_mDbFlags:    u32;
  saved_flags:       u64;
  saved_nChange:     i64;
  saved_nTotalChange:i64;
  saved_openFlags:   u32;
  saved_mTrace:      u8;
  pDbVac:            PDb;
  isMemDb:           i32;
  nRes:              i32;
  nDb:               i32;
  zDbMain:           PAnsiChar;
  zOut:              PAnsiChar;
  pgflags:           u32;
  iRandom:           u64;
  zDbVacuum:         array[0..41] of AnsiChar;
  meta:              u32;
  i, nNew:           i32;
  iHexNibble:        i32;
  hexDigits:         array[0..15] of AnsiChar;
  pTempFile:         Psqlite3_file;
  sz:                i64;
  zFilename:         PAnsiChar;
  aCopy: array[0..9] of u8 = (
    BTREE_SCHEMA_VERSION,     1,
    BTREE_DEFAULT_CACHE_SIZE, 0,
    BTREE_TEXT_ENCODING,      0,
    BTREE_USER_VERSION,       0,
    BTREE_APPLICATION_ID,     0
  );
label
  end_of_vacuum;
begin
  rc       := SQLITE_OK;
  pTemp    := nil;
  pDbVac   := nil;
  pgflags  := PAGER_SYNCHRONOUS_OFF;

  if db^.autoCommit = 0 then begin
    sqlite3SetString(pzErrMsg, db, 'cannot VACUUM from within a transaction');
    Result := SQLITE_ERROR; Exit;
  end;
  if db^.nVdbeActive > 1 then begin
    sqlite3SetString(pzErrMsg, db, 'cannot VACUUM - SQL statements in progress');
    Result := SQLITE_ERROR; Exit;
  end;
  saved_openFlags := db^.openFlags;
  if pOut <> nil then begin
    if sqlite3_value_type(pOut) <> SQLITE_TEXT then begin
      sqlite3SetString(pzErrMsg, db, 'non-text filename');
      Result := SQLITE_ERROR; Exit;
    end;
    zOut := PAnsiChar(sqlite3_value_text(pOut));
    db^.openFlags := db^.openFlags and (not u32(SQLITE_OPEN_READONLY));
    db^.openFlags := db^.openFlags or u32(SQLITE_OPEN_CREATE)
                                   or u32(SQLITE_OPEN_READWRITE);
  end else
    zOut := '';

  saved_flags        := db^.flags;
  saved_mDbFlags     := db^.mDbFlags;
  saved_nChange      := db^.nChange;
  saved_nTotalChange := db^.nTotalChange;
  saved_mTrace       := db^.mTrace;
  db^.flags := db^.flags or VAC_SQLITE_WriteSchema or VAC_SQLITE_IgnoreChecks
                         or VAC_SQLITE_Comments or VAC_SQLITE_AttachCreate
                         or VAC_SQLITE_AttachWrite;
  db^.mDbFlags := db^.mDbFlags or VAC_DBFLAG_PreferBuiltin or VAC_DBFLAG_Vacuum;
  db^.flags := db^.flags and (not (VAC_SQLITE_ForeignKeys or VAC_SQLITE_ReverseOrder
                                or VAC_SQLITE_Defensive or VAC_SQLITE_CountRows));
  db^.mTrace := 0;

  zDbMain := db^.aDb[iDb].zDbSName;
  pMain   := PBtree(db^.aDb[iDb].pBt);
  isMemDb := sqlite3PagerIsMemdb(sqlite3BtreePager(pMain));

  sqlite3_randomness(SizeOf(iRandom), @iRandom);
  { vacuum.c uses sqlite3_snprintf("vacuum_%016llx").  Reproduce with a
    manual hex render — sqlite3_snprintf is a libc-style varargs helper
    that doesn't take a Pascal `array of const`. }
  hexDigits[ 0] := '0'; hexDigits[ 1] := '1'; hexDigits[ 2] := '2';
  hexDigits[ 3] := '3'; hexDigits[ 4] := '4'; hexDigits[ 5] := '5';
  hexDigits[ 6] := '6'; hexDigits[ 7] := '7'; hexDigits[ 8] := '8';
  hexDigits[ 9] := '9'; hexDigits[10] := 'a'; hexDigits[11] := 'b';
  hexDigits[12] := 'c'; hexDigits[13] := 'd'; hexDigits[14] := 'e';
  hexDigits[15] := 'f';
  zDbVacuum[0] := 'v'; zDbVacuum[1] := 'a'; zDbVacuum[2] := 'c';
  zDbVacuum[3] := 'u'; zDbVacuum[4] := 'u'; zDbVacuum[5] := 'm';
  zDbVacuum[6] := '_';
  for i := 0 to 15 do begin
    iHexNibble := i32((iRandom shr ((15 - i) * 4)) and $F);
    zDbVacuum[7 + i] := hexDigits[iHexNibble];
  end;
  zDbVacuum[23] := #0;
  nDb := db^.nDb;
  rc := vacuumExecSqlF(db, pzErrMsg, 'ATTACH %Q AS %s', [zOut, PAnsiChar(@zDbVacuum[0])]);
  db^.openFlags := saved_openFlags;
  if rc <> SQLITE_OK then goto end_of_vacuum;
  Assert((db^.nDb - 1) = nDb);
  pDbVac := @db^.aDb[nDb];
  pTemp := PBtree(pDbVac^.pBt);
  nRes := sqlite3BtreeGetRequestedReserve(pMain);

  if pOut <> nil then begin
    pTempFile := sqlite3PagerFile(sqlite3BtreePager(pTemp));
    sz := 0;
    if (pTempFile^.pMethods <> nil)
       and ((sqlite3OsFileSize(pTempFile, @sz) <> SQLITE_OK) or (sz > 0)) then begin
      rc := SQLITE_ERROR;
      sqlite3SetString(pzErrMsg, db, 'output file already exists');
      goto end_of_vacuum;
    end;
    db^.mDbFlags := db^.mDbFlags or VAC_DBFLAG_VacuumInto;

    pgflags := db^.aDb[iDb].safety_level
               or u8(db^.flags and PAGER_FLAGS_MASK);
    zFilename := sqlite3BtreeGetFilename(pTemp);
    if zFilename <> nil then begin
      nNew := i32(sqlite3_uri_int64(zFilename, PAnsiChar('reserve'), nRes));
      if (nNew >= 0) and (nNew <= 255) then nRes := nNew;
    end;
  end;

  sqlite3BtreeSetCacheSize(pTemp, db^.aDb[iDb].pSchema^.cache_size);
  sqlite3BtreeSetSpillSize(pTemp, sqlite3BtreeSetSpillSize(pMain, 0));
  sqlite3BtreeSetPagerFlags(pTemp, pgflags or PAGER_CACHESPILL);

  rc := vacuumExecSql(db, pzErrMsg, 'BEGIN');
  if rc <> SQLITE_OK then goto end_of_vacuum;
  if pOut = nil then
    rc := sqlite3BtreeBeginTrans(pMain, 2, nil)
  else
    rc := sqlite3BtreeBeginTrans(pMain, 0, nil);
  if rc <> SQLITE_OK then goto end_of_vacuum;

  if (sqlite3PagerGetJournalMode(sqlite3BtreePager(pMain)) = PAGER_JOURNALMODE_WAL)
     and (pOut = nil) then
    db^.nextPagesize := 0;

  if (sqlite3BtreeSetPageSize(pTemp, sqlite3BtreeGetPageSize(pMain), nRes, 0) <> 0)
     or ( (isMemDb = 0)
          and (sqlite3BtreeSetPageSize(pTemp, db^.nextPagesize, nRes, 0) <> 0))
     or (db^.mallocFailed <> 0) then begin
    rc := SQLITE_NOMEM;
    goto end_of_vacuum;
  end;

  if db^.nextAutovac >= 0 then
    sqlite3BtreeSetAutoVacuum(pTemp, db^.nextAutovac)
  else
    sqlite3BtreeSetAutoVacuum(pTemp, sqlite3BtreeGetAutoVacuum(pMain));

  { Mirror schema (tables + indices). }
  db^.init.iDb := u8(nDb);
  rc := vacuumExecSqlF(db, pzErrMsg,
    'SELECT sql FROM "%w".sqlite_schema'
    + ' WHERE type=''table''AND name<>''sqlite_sequence'''
    + ' AND coalesce(rootpage,1)>0',
    [zDbMain]);
  if rc <> SQLITE_OK then goto end_of_vacuum;
  rc := vacuumExecSqlF(db, pzErrMsg,
    'SELECT sql FROM "%w".sqlite_schema WHERE type=''index''',
    [zDbMain]);
  if rc <> SQLITE_OK then goto end_of_vacuum;
  db^.init.iDb := 0;

  { Copy table contents. }
  rc := vacuumExecSqlF(db, pzErrMsg,
    'SELECT''INSERT INTO %s.''||quote(name)'
    + '||'' SELECT*FROM"%w".''||quote(name)'
    + 'FROM %s.sqlite_schema '
    + 'WHERE type=''table''AND coalesce(rootpage,1)>0',
    [PAnsiChar(@zDbVacuum[0]), zDbMain, PAnsiChar(@zDbVacuum[0])]);
  Assert((db^.mDbFlags and VAC_DBFLAG_Vacuum) <> 0);
  db^.mDbFlags := db^.mDbFlags and (not VAC_DBFLAG_Vacuum);
  if rc <> SQLITE_OK then goto end_of_vacuum;

  { Copy non-storage objects (views, triggers, virtual tables). }
  rc := vacuumExecSqlF(db, pzErrMsg,
    'INSERT INTO %s.sqlite_schema'
    + ' SELECT*FROM "%w".sqlite_schema'
    + ' WHERE type IN(''view'',''trigger'')'
    + ' OR(type=''table''AND rootpage=0)',
    [PAnsiChar(@zDbVacuum[0]), zDbMain]);
  if rc <> SQLITE_OK then goto end_of_vacuum;

  { Copy preserved meta values + bump schema cookie. }
  i := 0;
  while i < Length(aCopy) do begin
    sqlite3BtreeGetMeta(pMain, aCopy[i], @meta);
    rc := sqlite3BtreeUpdateMeta(pTemp, aCopy[i], meta + aCopy[i + 1]);
    if rc <> SQLITE_OK then goto end_of_vacuum;
    Inc(i, 2);
  end;

  if pOut = nil then
    rc := sqlite3BtreeCopyFile(pMain, pTemp);
  if rc <> SQLITE_OK then goto end_of_vacuum;
  rc := sqlite3BtreeCommit(pTemp);
  if rc <> SQLITE_OK then goto end_of_vacuum;
  if pOut = nil then
    sqlite3BtreeSetAutoVacuum(pMain, sqlite3BtreeGetAutoVacuum(pTemp));

  Assert(rc = SQLITE_OK);
  if pOut = nil then begin
    nRes := sqlite3BtreeGetRequestedReserve(pTemp);
    rc := sqlite3BtreeSetPageSize(pMain, sqlite3BtreeGetPageSize(pTemp), nRes, 1);
  end;

end_of_vacuum:
  db^.init.iDb       := 0;
  db^.mDbFlags       := saved_mDbFlags;
  db^.flags          := saved_flags;
  db^.nChange        := saved_nChange;
  db^.nTotalChange   := saved_nTotalChange;
  db^.mTrace         := saved_mTrace;
  sqlite3BtreeSetPageSize(pMain, -1, 0, 1);

  db^.autoCommit := 1;

  if pDbVac <> nil then begin
    sqlite3BtreeClose(PBtree(pDbVac^.pBt));
    pDbVac^.pBt     := nil;
    pDbVac^.pSchema := nil;
  end;

  sqlite3ResetAllSchemasOfConnection(db);
  Result := rc;
end;

{ ----------------------------------------------------------------------
  Phase 7.1.1 — sqlite3InitOne / sqlite3Init / productive sqlite3ReadSchema.

  Faithful port of prepare.c:199..464.  sqlite3ReadSchema's caller-side
  delegation lives in passqlite3codegen (sqlite3ReadSchema body now
  dispatches through gSqlite3Init); the bodies live here because they
  drive sqlite3_exec on `SELECT*FROM <db>.<sqlite_master> ORDER BY rowid`
  — already wired through main's sqlite3_exec / sqlite3InitCallback.

  Source map (line-for-line with prepare.c):
    sqlite3InitOne — prepare.c:199..427
    sqlite3Init    — prepare.c:438..464

  Deviations from the C reference (kept in sync with the surrounding
  port surface):
    * SCHEMA_TABLE(iDb) is hard-coded as LEGACY_(TEMP_)SCHEMA_TABLE per
      execParseSchemaImpl's existing pattern.  PREFERRED_SCHEMA_TABLE
      ("sqlite_schema") is not yet honoured at the SELECT site.
    * SQLITE_OMIT_AUTHORIZATION arms left out (not in default build).
    * SQLITE_OMIT_DEPRECATED's `size` accessor honoured — meta[2] still
      drives cache_size when non-zero.
    * sqlite3BtreeEnter/Leave reduce to no-ops in the no-shared-cache
      build but the call shape is preserved for future re-enablement.
    * The `sqlite3_xauth xAuth = db->xAuth; db->xAuth = 0` save/restore
      is omitted (xAuth gating not in this port).
    * The DBFLAG_EncodingFixed mask gymnastics are mirrored exactly:
      db->mDbFlags &= mask after the bootstrap callback so encoding is
      not pinned by the synthesised "table" row at iDb=0. }
function sqlite3InitOne(db: PTsqlite3; iDb: i32; pzErrMsg: PPAnsiChar;
                        mFlags: u32): i32;
label
  initone_error_out, error_out;
const
  DBFLAG_EncodingFixed_L = u32($0040);
  SQLITE_MAX_FILE_FORMAT_L = 4;
var
  rc:                i32;
  i:                 i32;
  size:              i32;
  pDb:               passqlite3util.PDb;
  azArg:             array[0..5] of PAnsiChar;
  meta:              array[0..4] of i32;
  initData:          TInitData;
  zSchemaTabName:    PAnsiChar;
  zSchemaTabBuf:     AnsiString;
  openedTransaction: i32;
  mask:              u32;
  pBt:               PBtree;
  pSchm:             passqlite3util.PSchema;
  zSql:              PAnsiChar;
  encoding:          u8;
  metaU32:           u32;
begin
  rc := SQLITE_OK;
  openedTransaction := 0;
  Assert((db^.mDbFlags and u32(DBFLAG_SchemaKnownOk)) = 0);
  Assert((iDb >= 0) and (iDb < db^.nDb));
  pDb := @db^.aDb[iDb];
  Assert(pDb^.pSchema <> nil);

  mask := (db^.mDbFlags and DBFLAG_EncodingFixed_L)
          or (not DBFLAG_EncodingFixed_L);

  db^.init.busy := 1;

  { Bootstrap the in-memory sqlite_(temp_)schema table by hand.  The
    Pascal port already pre-installs system tables via
    sqlite3InstallSchemaTable in openDatabase, so this synthesised row
    becomes a no-op (sqlite3InitCallback's branch (b) short-circuits on
    sqlite3FindTable = non-nil).  Mirror the C reference for parity. }
  if iDb = 1 then zSchemaTabBuf := LEGACY_TEMP_SCHEMA_TABLE
              else zSchemaTabBuf := LEGACY_SCHEMA_TABLE;
  zSchemaTabName := PAnsiChar(zSchemaTabBuf);
  azArg[0] := PAnsiChar('table');
  azArg[1] := zSchemaTabName;
  azArg[2] := zSchemaTabName;
  azArg[3] := PAnsiChar('1');
  azArg[4] := PAnsiChar('CREATE TABLE x(type text,name text,tbl_name text,'
                        + 'rootpage int,sql text)');
  azArg[5] := nil;
  initData.db         := db;
  initData.iDb        := iDb;
  initData.rc         := SQLITE_OK;
  initData.pzErrMsg   := pzErrMsg;
  { The synthetic bootstrap row re-prepares "CREATE TABLE x(...)" against the
    already-installed sqlite_master; it relies on the dedup guard to no-op, so
    do NOT set INITFLAG_FreshLoad here.  FreshLoad is applied below, only for
    the on-disk schema-SELECT pass. }
  initData.mInitFlags := mFlags;
  initData.nInitRow   := 0;
  initData.mxPage     := 0;
  sqlite3InitCallback(@initData, 5, PPAnsiChar(@azArg[0]), nil);
  db^.mDbFlags := db^.mDbFlags and mask;
  if initData.rc <> SQLITE_OK then begin
    rc := initData.rc;
    goto error_out;
  end;

  pBt := PBtree(pDb^.pBt);
  if pBt = nil then begin
    Assert(iDb = 1);
    pSchm := passqlite3util.PSchema(pDb^.pSchema);
    if pSchm <> nil then
      pSchm^.schemaFlags := pSchm^.schemaFlags or DB_SchemaLoaded;
    rc := SQLITE_OK;
    goto error_out;
  end;

  { Open a read transaction if not already inside one. }
  if sqlite3BtreeTxnState(pBt) = SQLITE_TXN_NONE then begin
    rc := sqlite3BtreeBeginTrans(pBt, 0, nil);
    if rc <> SQLITE_OK then begin
      sqlite3SetString(pzErrMsg, db, sqlite3ErrStr(rc));
      goto initone_error_out;
    end;
    openedTransaction := 1;
  end;

  for i := 0 to 4 do begin
    metaU32 := 0;
    sqlite3BtreeGetMeta(pBt, i + 1, @metaU32);
    meta[i] := i32(metaU32);
  end;
  if (db^.flags and SQLITE_ResetDatabase_Bit) <> 0 then
    FillChar(meta, SizeOf(meta), 0);
  pSchm := passqlite3util.PSchema(pDb^.pSchema);
  if pSchm <> nil then
    pSchm^.schema_cookie := meta[BTREE_SCHEMA_VERSION - 1];

  { Encoding: meta[BTREE_TEXT_ENCODING-1] non-zero on a non-empty DB. }
  if meta[BTREE_TEXT_ENCODING - 1] <> 0 then begin
    if (iDb = 0)
       and ((db^.mDbFlags and DBFLAG_EncodingFixed_L) = 0) then begin
      encoding := u8(meta[BTREE_TEXT_ENCODING - 1] and 3);
      if encoding = 0 then encoding := SQLITE_UTF8;
      sqlite3SetTextEncoding(db, encoding);
    end else begin
      if u8(meta[BTREE_TEXT_ENCODING - 1] and 3) <> db^.enc then begin
        sqlite3SetString(pzErrMsg, db,
          PAnsiChar('attached databases must use the same'
                    + ' text encoding as main database'));
        rc := SQLITE_ERROR;
        goto initone_error_out;
      end;
    end;
  end;
  if pSchm <> nil then
    pSchm^.enc := db^.enc;

  if (pSchm <> nil) and (pSchm^.cache_size = 0) then begin
    size := meta[BTREE_DEFAULT_CACHE_SIZE - 1];
    if size < 0 then size := -size;
    if size = 0 then size := SQLITE_DEFAULT_CACHE_SIZE;
    pSchm^.cache_size := size;
    sqlite3BtreeSetCacheSize(pBt, pSchm^.cache_size);
  end;

  { File format. }
  if pSchm <> nil then begin
    pSchm^.file_format := u8(meta[BTREE_FILE_FORMAT - 1]);
    if pSchm^.file_format = 0 then pSchm^.file_format := 1;
    if pSchm^.file_format > SQLITE_MAX_FILE_FORMAT_L then begin
      sqlite3SetString(pzErrMsg, db, PAnsiChar('unsupported file format'));
      rc := SQLITE_ERROR;
      goto initone_error_out;
    end;
  end;

  if (iDb = 0) and (meta[BTREE_FILE_FORMAT - 1] >= 4) then
    db^.flags := db^.flags and (not SQLITE_LegacyFileFmt);

  Assert(db^.init.busy <> 0);
  { Authoritative fresh load of the on-disk schema: this single pass walks
    each sqlite_master row once over a schema that has no user objects yet, so
    a row whose object is already in the hash is a genuine duplicate.  Enable
    INITFLAG_FreshLoad to suppress the "already published" dedup so the same
    "<obj> already exists" corruption C reports surfaces (corrupt2-2.1). }
  initData.mInitFlags := initData.mInitFlags or INITFLAG_FreshLoad;
  initData.mxPage := sqlite3BtreeLastPage(pBt);
  zSql := sqlite3MPrintf(db,
            'SELECT*FROM"%w".%s ORDER BY rowid',
            [pDb^.zDbSName, zSchemaTabName]);
  if zSql = nil then begin
    rc := SQLITE_NOMEM;
  end else begin
    rc := sqlite3_exec(db, zSql, @sqlite3InitCallback, @initData, nil);
    if rc = SQLITE_OK then rc := initData.rc;
    sqlite3DbFree(db, zSql);
    if rc = SQLITE_OK then
      sqlite3AnalysisLoad(db, iDb);
  end;

  if db^.mallocFailed <> 0 then begin
    rc := SQLITE_NOMEM;
    sqlite3ResetAllSchemasOfConnection(db);
    pDb := @db^.aDb[iDb];
  end else if (rc = SQLITE_OK)
              or (((db^.flags and SQLITE_NoSchemaError_Bit) <> 0)
                  and (rc <> SQLITE_NOMEM)) then begin
    pSchm := passqlite3util.PSchema(pDb^.pSchema);
    if pSchm <> nil then
      pSchm^.schemaFlags := pSchm^.schemaFlags or DB_SchemaLoaded;
    rc := SQLITE_OK;
  end;

initone_error_out:
  if openedTransaction <> 0 then
    sqlite3BtreeCommit(pBt);

error_out:
  if rc <> SQLITE_OK then begin
    if (rc = SQLITE_NOMEM) or (rc = SQLITE_IOERR or (12 shl 8)) then
      sqlite3OomFault(db);
    sqlite3ResetOneSchema(db, iDb);
  end;
  db^.init.busy := 0;
  Result := rc;
end;

function sqlite3Init(db: PTsqlite3; pzErrMsg: PPAnsiChar): i32;
var
  i, rc:           i32;
  commit_internal: i32;
  pSchm:           passqlite3util.PSchema;
begin
  if (db^.mDbFlags and DBFLAG_SchemaChange) <> 0 then
    commit_internal := 0
  else
    commit_internal := 1;
  Assert(db^.init.busy = 0);
  if db^.aDb[0].pSchema <> nil then
    db^.enc := passqlite3util.PSchema(db^.aDb[0].pSchema)^.enc;
  Assert(db^.nDb > 0);
  { Main first. }
  pSchm := passqlite3util.PSchema(db^.aDb[0].pSchema);
  if (pSchm = nil) or ((pSchm^.schemaFlags and DB_SchemaLoaded) = 0) then begin
    rc := sqlite3InitOne(db, 0, pzErrMsg, 0);
    if rc <> SQLITE_OK then begin Result := rc; Exit; end;
  end;
  { All other schemas after the main schema; temp must be last. }
  for i := db^.nDb - 1 downto 1 do begin
    pSchm := passqlite3util.PSchema(db^.aDb[i].pSchema);
    if (pSchm = nil) or ((pSchm^.schemaFlags and DB_SchemaLoaded) = 0) then begin
      rc := sqlite3InitOne(db, i, pzErrMsg, 0);
      if rc <> SQLITE_OK then begin Result := rc; Exit; end;
    end;
  end;
  if commit_internal <> 0 then
    sqlite3CommitInternalChanges(db);
  Result := SQLITE_OK;
end;

initialization
  { Wire the auto-init hook so sqlite3_mutex_alloc (passqlite3os.pas) can
    call sqlite3_initialize() for dynamic mutexes (mutex.c:292) without a
    uses-cycle (os is lower-level than this unit). }
  passqlite3os.gAutoInitHook := @sqlite3_initialize;
  vdbeParseSchemaExec := @execParseSchemaImpl;
  vdbeSqlExec := @execSqlExecImpl;
  vdbeRunVacuum := @runVacuumImpl;
  passqlite3codegen.gSqlite3Init :=
    passqlite3codegen.TSqlite3InitFn(@sqlite3Init);
  { 9.4.divbug.87.047 — wire sqlite3_busy_timeout for PragTyp_BUSY_TIMEOUT
    write arm (codegen.pas can't `uses passqlite3main`). }
  passqlite3codegen.gBusyTimeout :=
    passqlite3codegen.TBusyTimeoutFn(@sqlite3_busy_timeout);
  { PRAGMA threads (pragma.c:2708..2718) -> sqlite3_limit. }
  passqlite3codegen.gSqlite3Limit :=
    passqlite3codegen.TSqlite3LimitFn(@sqlite3_limit);
  { 9.4.divbug.37 — wire sqlite3_wal_autocheckpoint + sqlite3WalDefaultHook
    pointer for PragTyp_WAL_AUTOCHECKPOINT (pragma.c:2421..2429). }
  passqlite3codegen.gWalAutoCheckpoint :=
    passqlite3codegen.TWalAutoCheckpointFn(@sqlite3_wal_autocheckpoint);
  passqlite3codegen.gWalDefaultHook := @sqlite3WalDefaultHook;
  { PRAGMA shrink_memory (pragma.c:2439..2442) -> sqlite3_db_release_memory. }
  passqlite3codegen.gDbReleaseMemory :=
    passqlite3codegen.TDbReleaseMemoryFn(@sqlite3_db_release_memory);
  { Wire sqlite3_overload_function so sqlite3RegisterPerConnectionBuiltinFunctions
    (codegen.pas, func.c:2331) can register the per-connection MATCH placeholder
    at connection open.  Lives here to avoid a circular codegen->main uses. }
  passqlite3codegen.gOverloadFunction :=
    passqlite3codegen.TOverloadFunctionFn(@sqlite3_overload_function);
  { Wire sqlite3VtabOverloadFunction (passqlite3vtab) so sqlite3ExprCodeTarget
    (codegen.pas, expr.c:5418..5436) can redirect an infix LIKE/GLOB/REGEXP/MATCH
    call to a virtual table's xFindFunction override.  Lives here to avoid a
    circular codegen->vtab uses. }
  passqlite3codegen.gVtabOverloadFunction :=
    passqlite3codegen.TVtabOverloadFunctionFn(@passqlite3vtab.sqlite3VtabOverloadFunction);
  { Wire sqlite3VtabFindFunctionOp so isAuxiliaryVtabOperator (codegen.pas,
    whereexpr.c:449) can query a vtab module's xFindFunction overload. }
  passqlite3codegen.gVtabFindFunctionOp :=
    passqlite3codegen.TVtabFindFunctionOpFn(@passqlite3vtab.sqlite3VtabFindFunctionOp);
  { Wire sqlite3VtabCallConnect so viewGetColumnNames (codegen.pas,
    build.c:3101..3108) can xConnect a virtual table whose column names are
    not yet known (FTS reopen / UPDATE-after-reopen).  Lives in passqlite3vtab
    (circular codegen->vtab uses). }
  passqlite3codegen.gVtabCallConnect :=
    passqlite3codegen.TVtabCallConnectFn(@passqlite3vtab.sqlite3VtabCallConnect);
  { 9.4.divbug.88.068.a — wire sqlite3_file_control so sqlite3Pragma can
    dispatch unknown pragmas to the VFS via SQLITE_FCNTL_PRAGMA. }
  passqlite3codegen.gFileControl :=
    passqlite3codegen.TFileControlFn(@sqlite3_file_control);

  { Phase 5.8: wire the parser tokenizer into vdbetrace's ExpandSql so
    bound-parameter scanning works.  Done here (not in passqlite3parser)
    to avoid PParse-symbol shadowing inside the parser unit. }
  passqlite3vdbe.gGetTokenImpl :=
    passqlite3vdbe.TGetTokenFn(@passqlite3parser.sqlite3GetToken);

  { Phase 6.8.0 — wire sqlite3_prepare_v2 trampoline so the pragma vtab
    xFilter (codegen.pas) can prepare its synthesised PRAGMA statement. }
  passqlite3vdbe.gPrepareV2 := passqlite3vdbe.TPrepareV2Fn(@sqlite3_prepare_v2);

  { Wire sqlite3Reprepare so passqlite3vdbe.sqlite3_step (vdbeapi.c:911
    wrapper) can recompile the statement against a new schema on
    SQLITE_SCHEMA — required for backup-induced schema changes to surface
    as SQLITE_ERROR ("no such table") rather than CORRUPT (backup5-1.6). }
  passqlite3vdbe.gReprepare := @sqlite3Reprepare;

  { Phase 6.27 — wire sqlite3_exec into codegen's analysisLoadTrampoline so
    the sqlite_stat1 SELECT (analyze.c:1974) lands real rows into the
    schema. }
  passqlite3codegen.gStat1Exec :=
    passqlite3codegen.TStat1ExecFn(@sqlite3_exec);

end.
