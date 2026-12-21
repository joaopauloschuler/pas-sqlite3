{
  SPDX-License-Identifier: blessing

  TestShellModes — phase 10.1b gate.  Drives the passqlite3 CLI through
  every output mode (.mode list/line/column/csv/tabs/html/insert/quote/
  json/markdown/table/box/tcl/ascii) plus .headers / .separator /
  .nullvalue / .width / .print, and diffs the byte stream against the
  upstream sqlite3 binary (the same canon used by all other 10.1 gates).

  Fixed regressions:
    * MODE_Column / MODE_Table / MODE_Box left-aligned every cell.
      qrf.c:1514 right-aligns numeric (INTEGER/FLOAT) columns by
      default; mixing in any TEXT/BLOB cell flips the column back to
      left-align.  A negative .width N forces right-align regardless
      of types (qrf.c:1696).

  Skips cleanly with PASS if the upstream sqlite3 binary is unavailable
  on PATH or at $UPSTREAM_SQLITE3 — keeps build green on stripped CI
  while still gating locally.
}
{$I ../passqlite3.inc}
program TestShellModes;

uses
  SysUtils, BaseUnix, Unix,
  passqlite3types, passqlite3util,
  TestShellCommon;

var
  failCount: i32 = 0;
  passCount: i32 = 0;

procedure DiffCase(const name, sql: AnsiString; upstream: AnsiString);
begin
  ShellDiffCase('pas_modes_', name, sql, upstream, passCount, failCount);
end;

const
  { Exercises every column-mode renderer plus .headers/.separator/
    .nullvalue/.width and .print formatting controls.  Three rows with
    INTEGER / TEXT / REAL columns so numeric right-align vs text
    left-align is visible in MODE_Column/Table/Box. }
  SCRIPT_AllModes =
    'CREATE TABLE t(a INTEGER, b TEXT, c REAL);'#10 +
    'INSERT INTO t VALUES(1,''one'',1.5),(2,''two'',NULL),'+
                       '(3,''three'',3.14);'#10 +
    '.headers on'#10 +
    '.mode list'#10     + 'SELECT * FROM t;'#10 +
    '.mode line'#10     + 'SELECT * FROM t;'#10 +
    '.mode column'#10   + 'SELECT * FROM t;'#10 +
    '.mode csv'#10      + 'SELECT * FROM t;'#10 +
    '.mode tabs'#10     + 'SELECT * FROM t;'#10 +
    '.mode html'#10     + 'SELECT * FROM t;'#10 +
    '.mode insert tt'#10+ 'SELECT * FROM t;'#10 +
    '.mode quote'#10    + 'SELECT * FROM t;'#10 +
    '.mode json'#10     + 'SELECT * FROM t;'#10 +
    '.mode markdown'#10 + 'SELECT * FROM t;'#10 +
    '.mode table'#10    + 'SELECT * FROM t;'#10 +
    '.mode box'#10      + 'SELECT * FROM t;'#10 +
    '.mode tcl'#10      + 'SELECT * FROM t;'#10 +
    '.mode ascii'#10    + 'SELECT * FROM t;'#10 +
    '.headers off'#10 +
    '.nullvalue NIL'#10 +
    '.separator |~| @'#10 +
    '.mode list'#10     + 'SELECT * FROM t;'#10 +
    '.separator | @'#10 +
    '.width 5 10 5'#10 +
    '.mode column'#10 +
    '.headers on'#10 +
    'SELECT * FROM t;'#10 +
    '.width -5 -10 -5'#10 +
    'SELECT * FROM t;'#10 +
    '.print Hello, World'#10;

  { Right-align is type-driven: a TEXT cell in the second column forces
    that column to left-align even though the first row's value would
    parse as a number on its own.  Catches the regression where the
    type-tracking only checked the first row. }
  SCRIPT_MixedTypes =
    'CREATE TABLE m(x);'#10 +
    'INSERT INTO m VALUES(1),(2),(''abc'');'#10 +
    '.mode column'#10 +
    '.headers on'#10 +
    'SELECT * FROM m;'#10;

  { QRF splits one column only when titles are off. Its statement
    reset must preserve errors for the shell (qrf.c:460, 2056). }
  SCRIPT_Split =
    '.mode split --sw 14'#10 +
    'CREATE TABLE t(name TEXT NOT NULL);'#10 +
    'INSERT INTO t VALUES(''books''),(''sales''),(''t'');'#10 +
    'SELECT name FROM t;'#10 +
    '.mode split --quote relaxed'#10 +
    'SELECT x''4243'';'#10 +
    '.headers on'#10 +
    'SELECT name FROM t;'#10 +
    'INSERT INTO t VALUES(NULL);'#10;

  { Price lookup in demo/cli-demo.sql. The plan overrides column mode
    and pinned headers only for the current statement. }
  SCRIPT_PricePlan =
    '.mode column'#10 +
    '.headers on'#10 +
    'CREATE TABLE books(title TEXT, usd INTEGER);'#10 +
    'EXPLAIN QUERY PLAN SELECT title FROM books WHERE usd < 15;'#10 +
    'CREATE INDEX by_price ON books(usd);'#10 +
    'EXPLAIN QUERY PLAN SELECT title FROM books WHERE usd < 15;'#10 +
    'SELECT 6 AS id, 1 AS qty;'#10;

  SCRIPT_NestedPlan =
    'CREATE TABLE t(x);'#10 +
    '.mode json'#10 +
    '/* plan */ EXPLAIN QUERY PLAN SELECT x FROM t UNION ALL SELECT x FROM t; ' +
    'SELECT ''ok'' AS result;'#10 +
    '.mode split'#10 +
    'EXPLAIN QUERY PLAN SELECT x FROM t;'#10 +
    'SELECT ''done'';'#10;

  { shell.c.in:1572..1581 preserves autoExplain when resetting a mode. }
  SCRIPT_ExplainModes =
    '.explain off'#10 +
    '.mode batch'#10 +
    'EXPLAIN QUERY PLAN SELECT 1;'#10 +
    '.mode tty'#10 +
    'EXPLAIN QUERY PLAN SELECT 1;'#10 +
    '.mode list --reset'#10 +
    'EXPLAIN QUERY PLAN SELECT 1;'#10 +
    '.explain on'#10 +
    'EXPLAIN QUERY PLAN SELECT 1; SELECT 1;'#10 +
    '.explain off'#10 +
    '.explain auto'#10 +
    'EXPLAIN QUERY PLAN SELECT 1; SELECT 1;'#10;

  { Check the two layouts without depending on optional opcode comments
    (SQLITE_ENABLE_EXPLAIN_COMMENTS, vdbeaux.c:2472). }
  SCRIPT_Explain =
    '.mode list'#10 +
    '.testcase opcodes'#10 +
    'EXPLAIN SELECT 1;'#10 +
    '.check --glob "addr  opcode         p1    p2*comment*----  -------------*0     Init *ResultRow *Goto *"'#10 +
    '.explain off'#10 +
    '.testcase raw-opcodes'#10 +
    'EXPLAIN SELECT 1;'#10 +
    '.check --glob "0|Init|0|*|ResultRow|*|Goto|"'#10;

var
  upstream: AnsiString;

begin
  upstream := FindUpstreamSqlite3;
  if upstream = '' then begin
    WriteLn('SKIP    TestShellModes: no upstream sqlite3 binary found');
    WriteLn('        Set UPSTREAM_SQLITE3=/path/to/sqlite3 to enable.');
    Halt(0);
  end;
  WriteLn('Using upstream: ', upstream);

  DiffCase('all modes parity',  SCRIPT_AllModes,   upstream);
  DiffCase('mixed-type column', SCRIPT_MixedTypes, upstream);
  DiffCase('split mode',        SCRIPT_Split,      upstream);
  DiffCase('indexed plans',     SCRIPT_PricePlan,    upstream);
  DiffCase('nested plan',       SCRIPT_NestedPlan,   upstream);
  DiffCase('explain modes',     SCRIPT_ExplainModes, upstream);
  DiffCase('opcode layouts',    SCRIPT_Explain,      upstream);

  WriteLn;
  WriteLn(Format('TestShellModes: %d PASS / %d FAIL',
                 [passCount, failCount]));
  if failCount > 0 then Halt(1);
end.
