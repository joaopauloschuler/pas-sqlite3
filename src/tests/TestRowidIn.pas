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
{$I ../passqlite3.inc}
{
  TestRowidIn — runtime gate for the IPK-IN execution path
  (tasklist.md → 6.10 step 6.IPK-IN.c).

  Asserts end-to-end SELECT semantics for shapes that exercise the
  rowid-aliased PRIMARY KEY + ephemeral-index lookup path:

    1. WHERE rowid IN (1,2)
    2. WHERE rowid IN (1,2,3)
    3. WHERE rowid IN (1,2,3,4)        -- 4-entry list, 3 matching rows
    4. WHERE rowid=1 OR rowid=2        -- OR rewritten to IN by exprAnalyzeOrTerm
    5. WHERE rowid=1                   -- rowid-EQ shortcut (control)

  Regressions in any of these surface as missing rows or btree crashes
  during sqlite3_step.  Each shape maps to a tri-bug fixed at
  6.IPK-IN.a (hoist-gate / BtreePayloadFetch index offset) and
  6.IPK-IN.e (OR-to-IN verify-loop skipping the candidate term).
}
program TestRowidIn;

uses
  SysUtils,
  passqlite3types, passqlite3util, passqlite3vdbe,
  passqlite3codegen, passqlite3main,
  TestRowCollectCommon;

var
  db: PTsqlite3;
  failures: i32 = 0;

{ select.c:1384..1405. Each direct producer adds its rows to the
  filter. A sorter leaves the IN index as the only membership test. }
procedure CheckSetFilter(const rhs: AnsiString; expectedAdds: i32);
var
  stmt: PVdbe;
  sql: AnsiString;
  i, adds, probes: i32;
begin
  sql := 'SELECT x FROM q WHERE x IN (' + rhs + ')';
  stmt := nil;
  if sqlite3_prepare_v2(db, PAnsiChar(sql), -1, @stmt, nil) <> SQLITE_OK then
  begin
    WriteLn('FAIL  prepare ', sql);
    Inc(failures);
    Exit;
  end;
  adds := 0;
  probes := 0;
  for i := 0 to stmt^.nOp - 1 do
    case sqlite3VdbeGetOp(stmt, i)^.opcode of
      OP_FilterAdd: Inc(adds);
      OP_Filter: Inc(probes);
    end;
  sqlite3_finalize(stmt);
  if (adds = expectedAdds) and (probes = Ord(expectedAdds > 0)) then
    WriteLn('PASS  IN filter for ', rhs)
  else begin
    WriteLn('FAIL  ', sql, ' FilterAdd=', adds, ' Filter=', probes);
    Inc(failures);
  end;
end;

{ XFail — known-broken probe.  Surfaces the divergence each run but does
  NOT fail the gate; flips to a hard FAIL the day Pas catches up to C
  (the unexpected-PASS becomes a signal to remove the XFail wrapper). }
procedure XFail(const label_: AnsiString;
                const sql, wantC, gotPasNow: AnsiString);
var
  got: AnsiString;
begin
  got := RcCollectInts(db, sql);
  if got = gotPasNow then
    WriteLn('XFAIL ', label_, '  pas=[', got, ']  c=[', wantC, ']')
  else if got = wantC then begin
    WriteLn('UPASS ', label_, ' (now matches C; remove XFail) -> ', got);
    Inc(failures);
  end else
    WriteLn('XFAIL ', label_, '  pas=[', got, ']  c=[', wantC,
            ']  (drift from prior pas=[', gotPasNow, '])');
end;

begin
  db := nil;
  if sqlite3_open(':memory:', @db) <> 0 then begin
    WriteLn('FAIL  open :memory:');
    Halt(1);
  end;

  RcRunDdl(db,'CREATE TABLE t(a,b,c)');
  RcRunDdl(db,'INSERT INTO t VALUES(10,1,1)');
  RcRunDdl(db,'INSERT INTO t VALUES(20,2,2)');
  RcRunDdl(db,'INSERT INTO t VALUES(30,3,3)');

  RcExpect(db,'rowid IN (1,2)',
         'SELECT a FROM t WHERE rowid IN (1,2)', '10,20', failures);
  RcExpect(db,'rowid IN (1,2,3)',
         'SELECT a FROM t WHERE rowid IN (1,2,3)', '10,20,30', failures);
  RcExpect(db,'rowid IN (1,2,3,4) (3 matches)',
         'SELECT a FROM t WHERE rowid IN (1,2,3,4)', '10,20,30', failures);
  RcExpect(db,'rowid=1 OR rowid=2 (OR-to-IN)',
         'SELECT a FROM t WHERE rowid=1 OR rowid=2', '10,20', failures);
  RcExpect(db,'rowid=1 (control)',
         'SELECT a FROM t WHERE rowid=1', '10', failures);

  { ---- Hardening probes — edge cases of IPK-IN / OR-to-IN. }

  { Single-element IN list: degenerates to rowid=K shortcut in C. }
  RcExpect(db,'rowid IN (2) (singleton)',
         'SELECT a FROM t WHERE rowid IN (2)', '20', failures);

  { No-match IN list. }
  RcExpect(db,'rowid IN (99,100) (no match)',
         'SELECT a FROM t WHERE rowid IN (99,100)', '', failures);

  { Out-of-order IN keys — output should follow rowid scan order, not
    list order. }
  RcExpect(db,'rowid IN (3,1,2) (out of order)',
         'SELECT a FROM t WHERE rowid IN (3,1,2)', '10,20,30', failures);

  { Duplicate keys in IN list. }
  RcExpect(db,'rowid IN (1,1,1) (duplicates)',
         'SELECT a FROM t WHERE rowid IN (1,1,1)', '10', failures);

  { Negative rowids in list — must not match anything. }
  RcExpect(db,'rowid IN (-1,-2,1) (mixed sign)',
         'SELECT a FROM t WHERE rowid IN (-1,-2,1)', '10', failures);

  { 3-way OR-to-IN. }
  RcExpect(db,'rowid=1 OR rowid=2 OR rowid=3 (3-way OR)',
         'SELECT a FROM t WHERE rowid=1 OR rowid=2 OR rowid=3',
         '10,20,30', failures);

  { OR with one non-matching arm. }
  RcExpect(db,'rowid=1 OR rowid=99 (one miss)',
         'SELECT a FROM t WHERE rowid=1 OR rowid=99', '10', failures);

  { Combined IN + extra AND filter on non-rowid column. }
  RcExpect(db,'rowid IN (1,2,3) AND b>=2',
         'SELECT a FROM t WHERE rowid IN (1,2,3) AND b>=2', '20,30', failures);

  { NOT IN — full-scan exclusion path. }
  RcExpect(db,'rowid NOT IN (2)',
         'SELECT a FROM t WHERE rowid NOT IN (2)', '10,30', failures);

  { IN with a SELECT subquery — fixed by 6.IPK-IN.f
    (sqlite3BtreeIndexMoveto skip-to-root short-circuit was firing on any
    cursor cell, not just the last cell — masked all but the first IN
    membership probe). }
  RcExpect(db,'rowid IN (SELECT b FROM t)',
         'SELECT a FROM t WHERE rowid IN (SELECT b FROM t)',
         '10,20,30', failures);
  RcExpect(db,'a IN (SELECT b*10 FROM t) (general column)',
         'SELECT a FROM t WHERE a IN (SELECT b*10 FROM t)',
         '10,20,30', failures);

  { insert.c:679..755 — a scalar subquery starts a UNION ALL chain.
    A later pair of constants can still start a VALUES coroutine. Both
    arms must reach the same IN index and Bloom filter (select.c:1394..1405). }
  RcRunDdl(db,'CREATE TABLE q(g PRIMARY KEY,x)');
  RcRunDdl(db,'INSERT INTO q VALUES(1,2),(2,5),(3,3)');
  CheckSetFilter('SELECT b FROM t ORDER BY b', 0);
  CheckSetFilter('SELECT b FROM t ORDER BY rowid', 1);
  CheckSetFilter('SELECT row_number() OVER () FROM t ORDER BY 1', 0);
  CheckSetFilter('SELECT row_number() OVER () FROM t ORDER BY 1 LIMIT 2', 0);
  CheckSetFilter('SELECT 1 UNION ALL SELECT row_number() OVER ()+1', 2);
  RcRunDdl(db,'CREATE TABLE saved(v)');
  RcRunDdl(db,'CREATE TABLE audit(v)');
  RcRunDdl(db,'CREATE TRIGGER ins AFTER INSERT ON saved BEGIN ' +
              'INSERT INTO audit VALUES(new.v); END');
  RcRunDdl(db,'CREATE TRIGGER del AFTER DELETE ON q BEGIN ' +
              'INSERT INTO audit VALUES(old.x); END');
  RcRunDdl(db,'INSERT INTO saved SELECT x FROM q ' +
              'WHERE x IN (VALUES((SELECT 2)),(1),(3))');
  RcExpect(db,'IN reads both the scalar and coroutine arms',
         'SELECT v FROM saved ORDER BY rowid', '2,3', failures);
  RcExpect(db,'INSERT trigger observes each match once',
         'SELECT v FROM audit ORDER BY rowid', '2,3', failures);
  RcExpect(db,'IN reads both constant rows after a scalar',
         'SELECT x FROM q WHERE x IN (VALUES((SELECT 2)),(5),(3)) ORDER BY rowid',
         '2,5,3', failures);
  RcExpect(db,'NOT IN excludes the scalar and coroutine matches',
         'SELECT x FROM q WHERE x NOT IN (VALUES((SELECT 2)),(1),(3))',
         '5', failures);
  RcExpect(db,'IN reads the scalar after a VALUES coroutine',
         'SELECT x FROM q WHERE x IN (VALUES(5),(3),((SELECT 2))) ORDER BY rowid',
         '2,5,3', failures);
  RcExpect(db,'IN reads a standalone VALUES coroutine',
         'SELECT x FROM q WHERE x IN (VALUES(2),(1),(3)) ORDER BY rowid',
         '2,3', failures);
  db^.dbOptFlags := SQLITE_BloomFilter;
  RcExpect(db,'IN reads both arms with Bloom filtering disabled',
         'SELECT x FROM q WHERE x IN (VALUES((SELECT 2)),(1),(3)) ORDER BY rowid',
         '2,3', failures);
  db^.dbOptFlags := 0;
  RcRunDdl(db,'DELETE FROM q WHERE (g,x) IN (VALUES(1,(SELECT 2)),(2,1),(3,3))');
  RcExpect(db,'row-value IN deletes only the matching pairs',
         'SELECT x FROM q ORDER BY rowid', '5', failures);
  RcExpect(db,'INSERT and DELETE triggers observe the same matches',
         'SELECT v FROM audit ORDER BY rowid', '2,3,2,3', failures);

  sqlite3_close(db);

  WriteLn;
  if failures = 0 then begin
    WriteLn('TestRowidIn: ALL PASS');
    Halt(0);
  end else begin
    WriteLn('TestRowidIn: ', failures, ' FAILURE(S)');
    Halt(1);
  end;
end.
