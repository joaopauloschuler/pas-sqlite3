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
  TestGroupOrder — runtime gate for GROUP BY / ORDER BY / HAVING combinations.

  These were exercised only by Diag* probes (DiagGroupOrder, DiagOps) and
  by recent Phase 10.1 bug fixes that did not have a pass/fail Test* gate:

    - bug.51  HAVING by SELECT-list column alias
    - bug.52  HAVING in non-GROUP-BY aggregate query
    - bug.73  agg-no-GROUP-BY allows ORDER BY
    - bug.74  HAVING on non-aggregate must error
    - DiagGroupOrder: GROUP BY ... ORDER BY {ASC,DESC}

  This binary makes them part of the formal regression gate.

  RunDdl/CollectRows/Expect hoisted to TestRowJoinCommon (shared with
  TestJoinNatural — jscpd 55-line clone).  ExpectError stays inline (no
  second consumer).
}
program TestGroupOrder;

uses
  SysUtils,
  passqlite3types, passqlite3util, passqlite3vdbe,
  passqlite3codegen, passqlite3main,
  TestRowJoinCommon;

var
  db: PTsqlite3;
  failures: i32 = 0;

{ ExpectError: prepare or step must fail (rc <> OK and <> ROW/DONE). }
procedure ExpectError(const label_, sql: AnsiString);
var
  pStmt: PVdbe;
  pTail: PAnsiChar;
  rcs: i32;
  errored: Boolean;
begin
  pStmt := nil;
  pTail := nil;
  errored := False;
  rcs := sqlite3_prepare_v2(db, PAnsiChar(sql), -1, @pStmt, @pTail);
  if rcs <> SQLITE_OK then errored := True;
  if pStmt <> nil then begin
    repeat
      rcs := sqlite3_step(pStmt);
      if (rcs <> SQLITE_ROW) and (rcs <> SQLITE_DONE) then errored := True;
    until (rcs <> SQLITE_ROW);
    sqlite3_finalize(pStmt);
  end;
  if errored then
    WriteLn('PASS  ', label_, ' (rejected as expected)')
  else begin
    WriteLn('FAIL  ', label_, ' (expected error, statement succeeded)');
    WriteLn('      sql:  ', sql);
    Inc(failures);
  end;
end;

begin
  if sqlite3_open(':memory:', @db) <> SQLITE_OK then begin
    WriteLn('open failed');
    Halt(2);
  end;

  RjRunDdl(db, 'CREATE TABLE g(grp TEXT, val INTEGER)');
  RjRunDdl(db, 'INSERT INTO g VALUES (''a'',1),(''a'',2),(''b'',10),(''b'',20),(''c'',100)');

  { --- GROUP BY + ORDER BY (DiagGroupOrder cases) --- }
  RjExpect(db, 'T1  GROUP BY grp ORDER BY grp ASC',
           'SELECT grp, sum(val) FROM g GROUP BY grp ORDER BY grp ASC',
           'a|3;b|30;c|100', failures);

  RjExpect(db, 'T2  GROUP BY grp ORDER BY grp DESC',
           'SELECT grp, sum(val) FROM g GROUP BY grp ORDER BY grp DESC',
           'c|100;b|30;a|3', failures);

  RjExpect(db, 'T3  GROUP BY grp ORDER BY sum(val) DESC',
           'SELECT grp, sum(val) FROM g GROUP BY grp ORDER BY sum(val) DESC',
           'c|100;b|30;a|3', failures);

  RjExpect(db, 'T4  GROUP BY grp ORDER BY 2 ASC (positional)',
           'SELECT grp, sum(val) FROM g GROUP BY grp ORDER BY 2 ASC',
           'a|3;b|30;c|100', failures);

  { --- bug.73: aggregate w/o GROUP BY + ORDER BY --- }
  RjExpect(db, 'T5  SELECT count(*)/sum(val) FROM g ORDER BY 1',
           'SELECT count(*), sum(val) FROM g ORDER BY 1',
           '5|133', failures);

  { --- bug.52: HAVING in non-GROUP-BY aggregate query --- }
  RjExpect(db, 'T6  HAVING on non-GROUP-BY aggregate (true)',
           'SELECT sum(val) FROM g HAVING sum(val) > 100',
           '133', failures);

  RjExpect(db, 'T7  HAVING on non-GROUP-BY aggregate (false → no rows)',
           'SELECT sum(val) FROM g HAVING sum(val) > 1000',
           '', failures);

  { --- HAVING with GROUP BY (sanity) --- }
  RjExpect(db, 'T8  GROUP BY ... HAVING count(*) >= 2',
           'SELECT grp, count(*) FROM g GROUP BY grp HAVING count(*) >= 2 ORDER BY grp',
           'a|2;b|2', failures);

  { --- bug.51: HAVING by SELECT-list column alias --- }
  RjExpect(db, 'T9  HAVING references SELECT-list alias',
           'SELECT grp AS x, sum(val) AS s FROM g GROUP BY x HAVING s >= 30 ORDER BY x',
           'b|30;c|100', failures);

  { --- bug.74: HAVING on non-aggregate must error --- }
  ExpectError('T10 HAVING on non-aggregate, no GROUP BY',
              'SELECT grp FROM g HAVING grp = ''a''');

  { 9.4.divbug.97.d — without FROM, WHERE filters the implicit input
    row and HAVING filters the finalized aggregate result. }
  RjExpect(db, 'T11 HAVING accepts the aggregate row',
           'SELECT count(*) HAVING count(*)=1', '1', failures);
  RjExpect(db, 'T12 false HAVING rejects the row',
           'SELECT count(*) HAVING count(*)=0', '', failures);
  RjExpect(db, 'T13 NULL HAVING rejects the row',
           'SELECT count(*) HAVING NULL', '', failures);
  RjExpect(db, 'T14 HAVING reads the alias after WHERE rejects the input',
           'SELECT count(*) AS z WHERE 0 HAVING z=0', '0', failures);
  RjExpect(db, 'T15 aggregate used only in HAVING',
           'SELECT sum(3) HAVING count(*)=1 LIMIT 1', '3', failures);
  RjExpect(db, 'T16 LIMIT 0 suppresses the aggregate row',
           'SELECT count(*) HAVING 1 LIMIT 0', '', failures);
  RjExpect(db, 'T17 OFFSET skips the aggregate row',
           'SELECT count(*) HAVING 1 LIMIT 1 OFFSET 1', '', failures);
  RjExpect(db, 'T18 scalar subqueries with and without a result',
           'SELECT (SELECT count(*) AS z HAVING z=1), ' +
           '(SELECT count(*) HAVING count(*)=0)', '1|NULL', failures);
  RjExpect(db, 'T19 EXISTS tests the filtered aggregate row',
           'SELECT EXISTS(SELECT count(*) HAVING 1), ' +
           'EXISTS(SELECT count(*) HAVING NULL)', '1|0', failures);
  RjRunDdl(db, 'CREATE TABLE dst(v)');
  RjRunDdl(db, 'INSERT INTO dst SELECT count(*) HAVING count(*)=1');
  RjExpect(db, 'T20 INSERT receives the aggregate row',
           'SELECT count(*),sum(v) FROM dst', '1|1', failures);
  RjRunDdl(db, 'DELETE FROM dst');
  RjRunDdl(db, 'INSERT INTO dst SELECT count(*)');
  RjExpect(db, 'T21 bare aggregate INSERT keeps its SELECT',
           'SELECT v FROM dst', '1', failures);
  RjRunDdl(db, 'DELETE FROM dst');
  RjRunDdl(db, 'INSERT INTO dst SELECT 2 UNION ALL SELECT sum(3)+1');
  RjExpect(db, 'T22 INSERT recognizes an aggregate in a UNION ALL arm',
           'SELECT v FROM dst ORDER BY v', '2;4', failures);
  RjRunDdl(db, 'DELETE FROM dst');
  RjRunDdl(db, 'INSERT INTO dst SELECT count(*) UNION ALL SELECT sum(7) HAVING 0');
  RjExpect(db, 'T23 INSERT honors HAVING in a UNION ALL arm',
           'SELECT v FROM dst', '1', failures);
  RjRunDdl(db, 'DELETE FROM dst');
  RjRunDdl(db, 'INSERT INTO dst SELECT 2 UNION ALL SELECT 1 WHERE 0');
  RjExpect(db, 'T24 INSERT honors WHERE in a UNION ALL arm',
           'SELECT v FROM dst', '2', failures);

  sqlite3_close(db);

  if failures = 0 then begin
    WriteLn;
    WriteLn('TestGroupOrder: ALL PASS');
    Halt(0);
  end else begin
    WriteLn;
    WriteLn('TestGroupOrder: ', failures, ' failure(s)');
    Halt(1);
  end;
end.
