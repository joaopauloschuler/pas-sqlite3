{$IFDEF FPC}
  {$MODE OBJFPC}
  {$H+}
  {$INLINE ON}
  {$GOTO ON}           // VDBE dispatch may benefit; parser definitely will
  {$COPERATORS ON}
  {$MACRO ON}
  {$CODEPAGE UTF8}
  {$POINTERMATH ON}    // u8* / PByte arithmetic everywhere
  {$ASMMODE INTEL}
  {$Q-}                // disable overflow checking — SQLite relies on wrap
  {$R-}                // disable range checking for the same reason
  {$IFDEF CPU32BITS} {$DEFINE CPU32} {$ENDIF}
  {$IFDEF CPU64BITS} {$DEFINE CPU64} {$ENDIF}
  {$IFDEF CPUARM}     {$DEFINE NOTAVX} {$ENDIF}
  {$IFDEF CPUAARCH64} {$DEFINE NOTAVX} {$ENDIF}
  // Performance optimisations (Phase 11)
  {$OPTIMIZATION REGVAR}
  {$OPTIMIZATION CSE}
  {$OPTIMIZATION DFA}
  {$OPTIMIZATION CONSTPROP}
{$ELSE}
  {$IFDEF CPU32BITS} {$DEFINE CPU32} {$ENDIF}
  {$IFDEF CPU64BITS} {$DEFINE CPU64} {$ENDIF}
{$ENDIF}

{
  See passqlite3ctime.pas for the Pascal engine's compile options,
  including the defaults implemented unconditionally in the port.
  src/tests/build_oracle.sh sets the C library flags independently.
}

{
  10.1.42.d — SQLITE_DEBUG gate for the Pascal port.

  Default builds (src/tests/build.sh without SQLITE_DEBUG=1 in the
  environment) leave SQLITE_DEBUG *undefined*, so every
  `{$IFDEF SQLITE_DEBUG} ... {$ENDIF}` consumer block compiles out to a
  silent no-op — preserving non-debug parity with upstream's plain
  `./configure && make` build of the C reference.

  To opt in (e.g. for the future 10.1.42.a/b TREETRACE/WHERETRACE
  consumer arms, or for `OSTRACE` / `IOTRACE` if those land), run:

      SQLITE_DEBUG=1 ./src/tests/build.sh

  build.sh forwards that to fpc as `-dSQLITE_DEBUG`, which makes
  `{$IFDEF SQLITE_DEBUG}` blocks active for *all* Pascal units in the
  port (so emission lights up in codegen / where / vdbe alike, just
  like upstream's `-DSQLITE_DEBUG` flips the same switch across the
  whole C tree).

  This gate mirrors upstream sqliteInt.h:1127/1166 where TREETRACE /
  WHERETRACE bodies are themselves `#ifdef SQLITE_DEBUG`; defining the
  macro here flips them on, leaving it undefined leaves them inert.
}

{
  10.1.42.b.7.prereq.a — SQLITE_ENABLE_STAT4 gate for the Pascal port.

  Default builds (src/tests/build.sh without STAT4=1 in the environment)
  leave SQLITE_ENABLE_STAT4 *undefined*, so every
  `{$IFDEF SQLITE_ENABLE_STAT4} ... {$ENDIF}` consumer block compiles
  out to a silent no-op — preserving non-STAT4 parity with upstream's
  plain `./configure && make` build.  In particular TIndex stays
  exactly 112 bytes and TestWhereBasic's T28 assertion still passes.

  To opt in, run:

      STAT4=1 ./src/tests/build.sh

  build.sh forwards that to fpc as `-dSQLITE_ENABLE_STAT4`, which
  flips on the IndexSample-aware TIndex layout plus (once landed in
  prereq.b/.c) the analyze.c collection arms and where.c estimators.

  Mirrors upstream sqliteInt.h:2819..2825 (TIndex STAT4 tail) and
  analyze.c:2856..2862 (IndexSample record).
}
