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

{ Invalid queries must fail during preparation, before any write. }
procedure ExpectError(const label_, sql, want: AnsiString);
var
  pStmt: PVdbe;
  pTail: PAnsiChar;
  rcs: i32;
  msg: AnsiString;
begin
  pStmt := nil;
  pTail := nil;
  rcs := sqlite3_prepare_v2(db, PAnsiChar(sql), -1, @pStmt, @pTail);
  msg := AnsiString(sqlite3_errmsg(db));
  if (rcs = SQLITE_ERROR) and (pStmt = nil) and (msg = want) then
    WriteLn('PASS  ', label_, ' -> ', msg)
  else begin
    WriteLn('FAIL  ', label_, ' (prepare rc=', rcs, ')');
    WriteLn('      sql:  ', sql);
    WriteLn('      want: ', want);
    WriteLn('      got:  ', msg);
    Inc(failures);
  end;
  if pStmt <> nil then sqlite3_finalize(pStmt);
end;

{ The shell reads the column count before the first sqlite3_step.
  OP_ResultRow can hide incorrect metadata by resetting that count. }
procedure ExpectColumnCount(const label_, sql: AnsiString; want: i32);
var
  pStmt: PVdbe;
  rcs, got: i32;
begin
  pStmt := nil;
  rcs := sqlite3_prepare_v2(db, PAnsiChar(sql), -1, @pStmt, nil);
  got := sqlite3_column_count(pStmt);
  if (rcs = SQLITE_OK) and (got = want) then
    WriteLn('PASS  ', label_, ' -> ', got)
  else begin
    WriteLn('FAIL  ', label_, ' (prepare rc=', rcs, ', want=', want, ', got=', got, ')');
    WriteLn('      sql:  ', sql);
    Inc(failures);
  end;
  if pStmt <> nil then sqlite3_finalize(pStmt);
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
              'SELECT grp FROM g HAVING grp = ''a''',
              'HAVING clause on a non-aggregate query');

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

  { window1-68.0. An ordinary aggregate in the final ORDER BY requires
    GROUP BY or an aggregate in the result list. }
  RjRunDdl(db, 'DELETE FROM dst');
  ExpectError('T25 window sum with aggregate ORDER BY',
              'INSERT INTO dst SELECT sum(val) OVER () FROM g ORDER BY count(val)',
              'misuse of aggregate: count()');
  ExpectError('T26 row_number with aggregate ORDER BY',
              'INSERT INTO dst SELECT row_number() OVER () FROM g ORDER BY sum(val)',
              'misuse of aggregate: sum()');
  RjExpect(db, 'T27 rejected window inserts leave dst empty',
           'SELECT count(*) FROM dst', '0', failures);
  ExpectError('T28 aggregate in window used only in ORDER BY',
              'SELECT row_number() OVER () FROM g ORDER BY count(val) OVER (ORDER BY sum(val))',
              'misuse of aggregate: sum()');
  RjExpect(db, 'T29 window in ORDER BY',
           'SELECT sum(val) OVER () FROM g ORDER BY count(val) OVER ()',
           '133;133;133;133;133', failures);
  RjExpect(db, 'T30 aggregate in the result window specification',
           'SELECT row_number() OVER (ORDER BY sum(val)) FROM g ORDER BY count(*)',
           '1', failures);
  RjExpect(db, 'T31 window and ordinary aggregate',
           'SELECT row_number() OVER (),sum(val) FROM g ORDER BY count(*)',
           '1|133', failures);
  RjExpect(db, 'T32 grouped window with aggregate ORDER BY',
           'SELECT row_number() OVER (ORDER BY grp) FROM g GROUP BY grp ORDER BY sum(val) DESC',
           '3;2;1', failures);
  RjExpect(db, 'T33 scalar subquery before an ordinary aggregate',
           'SELECT (SELECT 1),sum(val) FROM g', '1|133', failures);
  ExpectError('T34 HAVING alone cannot make an aggregate query',
              'SELECT 1 HAVING count(*)', 'HAVING clause on a non-aggregate query');
  ExpectError('T35 window alone cannot qualify HAVING',
              'SELECT sum(val) OVER () FROM g HAVING count(*)',
              'HAVING clause on a non-aggregate query');
  { window1-75.1. The inner count refers to the outer query. }
  ExpectError('T36 aggregate argument with an outer aggregate',
              'SELECT count((SELECT count(g.val) ORDER BY sum(0) OVER (PARTITION BY 0))) FROM g',
              'misuse of aggregate: count()');
  ExpectError('T37 FILTER without OVER is an ordinary aggregate',
              'SELECT row_number() OVER () FROM g ORDER BY sum(val) FILTER (WHERE val>1)',
              'misuse of aggregate: sum()');
  RjExpect(db, 'T38 ORDER BY subquery has its own aggregate scope',
           'SELECT sum(val) OVER () FROM g ORDER BY (SELECT count(*) FROM g)',
           '133;133;133;133;133', failures);

  { window1-63.3. A reference in either arm can bind the aggregate.
    A nearer source in any arm takes precedence over the outer one. }
  RjExpect(db, 'T39 outer column in first arm of an aggregate argument',
           'SELECT (SELECT sum((SELECT val AS c UNION SELECT 1234 ORDER BY c))) FROM g',
           '133', failures);
  RjExpect(db, 'T40 outer column in last arm of an aggregate argument',
           'SELECT (SELECT sum((SELECT 1234 AS c UNION SELECT val ORDER BY c))) FROM g',
           '133', failures);
  RjRunDdl(db, 'INSERT INTO dst VALUES (3),(5)');
  RjExpect(db, 'T41 local aggregate with a correlated arm',
           'SELECT (SELECT sum((SELECT val UNION SELECT v)) FROM g) FROM dst ORDER BY v',
           '12;18', failures);
  RjExpect(db, 'T42 aggregate belongs to the intermediate SELECT',
           'SELECT (SELECT (SELECT sum((SELECT v UNION SELECT val))) FROM g) FROM dst ORDER BY v',
           '12;18', failures);

  { window1-67.1/2. Table lookup precedes compound ORDER BY matching. }
  ExpectError('T43 missing source in a named window',
              'SELECT grp FROM g UNION SELECT val FROM g ORDER BY ' +
              '(SELECT row_number() OVER w WINDOW w AS (ORDER BY (SELECT 1 FROM missing)))',
              'no such table: missing');
  ExpectError('T44 named window sees the local CTE',
              'SELECT grp FROM g UNION SELECT val FROM g ORDER BY ' +
              '(WITH t AS (SELECT 1) SELECT row_number() OVER w ' +
              'WINDOW w AS (ORDER BY (SELECT 1 FROM t)))',
              '1st ORDER BY term does not match any column in the result set');
  ExpectError('T45 CTE scope ends before the next ORDER BY term',
              'SELECT grp FROM g UNION SELECT val FROM g ORDER BY ' +
              '(WITH t AS (SELECT 1) SELECT 1 FROM t), (SELECT 1 FROM t)',
              'no such table: t');

  { select.c:2377..2398 — a compound column's affinity controls how
    the comparisons inside sum() convert the right-hand operands. }
  RjRunDdl(db, 'CREATE TABLE q(i INTEGER, r REAL, s TEXT)');
  RjRunDdl(db, 'INSERT INTO q VALUES (1,2.0,''3'')');
  RjExpect(db, 'T46 numeric columns and text concatenation retain affinity',
           'SELECT sum(x=''01''),sum(y=3) FROM ' +
           '(SELECT i x,s y FROM q UNION SELECT r,s||s FROM q)',
           '1|1', failures);
  RjExpect(db, 'T47 unary minus and a numeric scalar subquery',
           'SELECT sum(x=''01''),sum(y=''01'') FROM ' +
           '(SELECT i x,i y FROM q UNION SELECT -2,(SELECT r FROM q))',
           '1|1', failures);
  RjExpect(db, 'T48 CASE considers all result branches and ignores the condition',
           'SELECT sum(x=''01''),sum(y=''01'') FROM ' +
           '(SELECT i x,i y FROM q UNION SELECT CASE WHEN s THEN 3 ELSE r END,' +
           ' CASE WHEN i THEN r ELSE s END FROM q)',
           '1|0', failures);
  RjExpect(db, 'T49 BLOB cast and unknown function result discard numeric affinity',
           'SELECT sum(x=''01''),sum(y=''01'') FROM ' +
           '(SELECT i x,i y FROM q UNION SELECT CAST(2 AS BLOB),abs(r) FROM q)',
           '0|0', failures);

  { selectA-5.1..5.3 — a qualified ORDER BY term may match a later
    arm. Different terms in the same list can match different arms. }
  RjRunDdl(db, 'CREATE TABLE t8(a,b)');
  RjRunDdl(db, 'CREATE TABLE t9(c,d)');
  RjRunDdl(db, 'INSERT INTO t8 VALUES(3,''a''),(1,''b''),(2,''b''),(5,''a'')');
  RjRunDdl(db, 'INSERT INTO t9 VALUES(1,''b''),(3,''a''),(4,''a'')');
  RjExpect(db, 'T50 INTERSECT matches the right source',
           'SELECT a,b FROM t8 INTERSECT SELECT c,d FROM t9 ORDER BY t9.c',
           '1|b;3|a', failures);
  RjExpect(db, 'T51 UNION preserves COLLATE and resolves each term separately',
           'SELECT a,b FROM t8 UNION SELECT c,d FROM t9 ' +
           'ORDER BY t9.d COLLATE NOCASE,t8.a DESC',
           '5|a;4|a;3|a;2|b;1|b', failures);
  RjExpect(db, 'T52 EXCEPT uses the expanded right result set',
           'SELECT a,b FROM t8 EXCEPT SELECT * FROM t9 ORDER BY t9.d,c COLLATE NOCASE',
           '5|a;2|b', failures);
  RjExpect(db, 'T53 Reused aliases can refer to different output positions',
           'SELECT a,b FROM t8 z UNION SELECT d,c FROM t9 z ORDER BY z.c,z.a',
           'b|1;a|3;a|4;3|a;5|a;1|b;2|b', failures);
  ExpectError('T54 A qualifier and column from different arms cannot match',
              'SELECT a,b FROM t8 UNION SELECT c,d FROM t9 ORDER BY t9.c,t9.a',
              '2nd ORDER BY term does not match any column in the result set');

  { 9.4.divbug.17.a — sqlite3ReferencesSrcList (expr.c:7106..7212).
    The argument's own cursors are local, but its correlated columns
    determine which enclosing SELECT collects the aggregate. }
  RjExpect(db, 'T55 scalar argument with its own FROM reads the outer column',
           'SELECT (SELECT sum((SELECT g.val FROM dst))) FROM g',
           '133', failures);
  RjExpect(db, 'T56 reused alias binds each column at its nearest source',
           'SELECT (SELECT sum((SELECT z.val+z.v FROM dst z)) FROM dst z) FROM g z',
           '148', failures);
  RjExpect(db, 'T57 a local table shadows the outer table',
           'SELECT (SELECT sum((SELECT g.val FROM g)) FROM dst) FROM g',
           '2;2;2;2;2', failures);
  RjExpect(db, 'T58 a nearer reference in a different arm takes precedence',
           'SELECT (SELECT (SELECT sum((SELECT d.v FROM dst UNION ' +
           'SELECT g.val FROM dst ORDER BY 1))) FROM dst d) FROM g',
           '2;4;8;8;8', failures);
  RjExpect(db, 'T59 aggregate ORDER BY references the outer SELECT',
           'SELECT (SELECT sum(1 ORDER BY (SELECT g.val FROM dst)) FROM dst) FROM g',
           '5', failures);
  RjExpect(db, 'T60 FILTER references an intermediate SELECT',
           'SELECT (SELECT (SELECT sum(1) FILTER(WHERE ' +
           '(SELECT g.val>d.v FROM dst))) FROM dst d) FROM g',
           'NULL;NULL;2;2;2', failures);
  ExpectError('T61 two nested aggregates belong to the same SELECT',
              'SELECT (SELECT max((SELECT sum((SELECT g.val FROM dst)))) FROM dst) FROM g',
              'misuse of aggregate: sum()');
  RjRunDdl(db, 'CREATE TABLE saved(v)');
  RjRunDdl(db, 'INSERT INTO saved SELECT (SELECT sum((SELECT g.val AS c ' +
               'UNION SELECT v FROM dst ORDER BY c)) FROM dst) FROM g ORDER BY 1');
  RjExpect(db, 'T62 INSERT receives one result from the compound argument',
           'SELECT v FROM saved', '12', failures);
  RjExpect(db, 'T63 aggregate to the left of IN stays in the enclosing SELECT',
           'SELECT (SELECT sum((SELECT g.val FROM dst)) IN (SELECT 133)) FROM g',
           '1', failures);

  { resolve.c:1953..1966 — a correlated aggregate in a result expression
    makes g aggregate. The same expression in WHERE or ORDER BY cannot
    change the number of rows. EXISTS skips its result expression. }
  RjRunDdl(db, 'DELETE FROM saved');
  RjRunDdl(db, 'INSERT INTO saved SELECT val FROM g WHERE ' +
               'EXISTS(SELECT sum((SELECT g.val FROM dst)))');
  RjExpect(db, 'T64 WHERE EXISTS preserves each inserted row',
           'SELECT v FROM saved ORDER BY rowid', '1;2;10;20;100', failures);
  RjExpect(db, 'T65 nested EXISTS in ORDER BY preserves each row',
           'SELECT val FROM g ORDER BY ' +
           '(SELECT EXISTS(SELECT sum((SELECT g.val FROM dst)))),val',
           '1;2;10;20;100', failures);
  RjExpect(db, 'T66 EXISTS in the result list establishes aggregate scope',
           'SELECT EXISTS(SELECT sum((SELECT g.val FROM dst))) FROM g',
           '1', failures);
  ExpectError('T67 evaluated scalar in WHERE lacks an accumulator',
              'SELECT val FROM g WHERE (SELECT sum((SELECT g.val FROM dst)))',
              'misuse of aggregate: sum()');
  ExpectError('T68 evaluated scalar in ORDER BY lacks an accumulator',
              'SELECT val FROM g ORDER BY (SELECT sum((SELECT g.val FROM dst))),val',
              'misuse of aggregate: sum()');
  RjExpect(db, 'T69 GROUP BY supplies the accumulator for HAVING',
           'SELECT grp,count(*) FROM g GROUP BY grp ' +
           'HAVING (SELECT sum((SELECT g.val FROM dst)))>10 ORDER BY grp',
           'b|2;c|1', failures);

  { select.c:1202,8736 — EXISTS needs a surviving group, but never
    reads its result expressions, even when they refer to an outer row. }
  RjExpect(db, 'T70 grouped EXISTS skips a failing result expression',
           'SELECT EXISTS(SELECT abs(-9223372036854775808) FROM dst GROUP BY v)',
           '1', failures);
  RjExpect(db, 'T71 grouped EXISTS in ORDER BY still checks HAVING',
           'SELECT val FROM g ORDER BY EXISTS(SELECT sum((SELECT g.val FROM dst)) ' +
           'FROM dst GROUP BY v HAVING max(v)=g.val+1),val',
           '1;10;20;100;2', failures);
  RjRunDdl(db, 'DELETE FROM saved');
  RjRunDdl(db, 'INSERT INTO saved SELECT val FROM g WHERE EXISTS(' +
               'SELECT sum((SELECT g.val FROM dst)) FROM dst WHERE v=g.val+1 GROUP BY v)');
  RjExpect(db, 'T72 grouped EXISTS inserts only the matching row',
           'SELECT v FROM saved', '2', failures);

  { window.c:797..805,1018..1044,1085..1086 — the rewritten SELECT
    resolves HAVING before it inherits the original aggregate flag. }
  RjRunDdl(db, 'DELETE FROM saved');
  ExpectError('T73 aggregate in a named window cannot qualify HAVING',
              'INSERT INTO saved SELECT row_number() OVER w FROM g ' +
              'HAVING count(*)>0 WINDOW w AS (ORDER BY sum(val))',
              'HAVING clause on a non-aggregate query');
  ExpectError('T74 aggregate in a window argument cannot qualify HAVING',
              'INSERT INTO saved SELECT sum(sum(val)) OVER () FROM g HAVING count(*)>0',
              'HAVING clause on a non-aggregate query');
  ExpectError('T75 a copied scalar subquery cannot qualify HAVING again',
              'INSERT INTO saved SELECT sum((SELECT sum(g.val) FROM dst)) OVER () ' +
              'FROM g HAVING 1', 'HAVING clause on a non-aggregate query');
  ExpectError('T76 aggregate in a window FILTER cannot qualify HAVING',
              'INSERT INTO saved SELECT sum(val) FILTER(WHERE max(val)>0) OVER () ' +
              'FROM g HAVING 1', 'HAVING clause on a non-aggregate query');
  RjExpect(db, 'T77 rejected HAVING inserts leave saved empty',
           'SELECT count(*) FROM saved', '0', failures);
  RjExpect(db, 'T78 an independent aggregate qualifies HAVING',
           'SELECT row_number() OVER (ORDER BY sum(val)),sum(val) FROM g HAVING count(*)>0',
           '1|133', failures);
  RjRunDdl(db, 'INSERT INTO saved SELECT sum(sum(val)) OVER () FROM g ' +
               'GROUP BY grp HAVING count(*)=2');
  RjExpect(db, 'T79 the window sees both surviving groups',
           'SELECT v FROM saved', '33;33', failures);
  RjExpect(db, 'T80 ungrouped window inherits the aggregate flag',
           'SELECT sum(sum(val)) OVER () FROM g', '133', failures);
  RjExpect(db, 'T81 window FILTER accepts aggregates',
           'SELECT sum(val) FILTER(WHERE max(val)>0) OVER () FROM g', '100', failures);
  RjExpect(db, 'T82 window argument retains the correlated aggregate',
           'SELECT sum((SELECT sum(g.val) FROM dst)) OVER () FROM g', '133', failures);

  { resolve.c:39..46,91,1330..1352 — copying an alias to another
    SELECT increases the depth of direct aggregates only. The walker
    skips aggregates inside a scalar subquery in the copied expression. }
  RjRunDdl(db, 'DELETE FROM saved');
  RjRunDdl(db, 'CREATE TABLE audit(v)');
  RjRunDdl(db, 'CREATE TRIGGER tr AFTER INSERT ON saved BEGIN ' +
               'INSERT INTO audit VALUES(new.v); END');
  ExpectError('T83 copied scalar sum has no accumulator at its new depth',
              'INSERT INTO saved SELECT (SELECT sum(g.val) FROM dst) AS s ' +
              'FROM g HAVING (SELECT s)>0', 'misuse of aggregate: sum()');
  ExpectError('T84 a deeper reference preserves the original max depth',
              'SELECT (SELECT max(g.val) FROM dst)+1 AS m FROM g GROUP BY grp ' +
              'HAVING (SELECT (SELECT m FROM dst))>0', 'misuse of aggregate: max()');
  RjRunDdl(db, 'INSERT INTO saved SELECT (SELECT sum(g.val) FROM dst) AS s ' +
               'FROM g GROUP BY grp HAVING (SELECT s FROM dst)>0');
  RjExpect(db, 'T85 rejected inserts leave both tables empty',
           'SELECT (SELECT count(*) FROM saved), (SELECT count(*) FROM audit)',
           '0|0', failures);
  RjRunDdl(db, 'INSERT INTO saved SELECT count(*) AS n FROM g ' +
               'HAVING (SELECT n FROM dst)=5');
  RjExpect(db, 'T86 direct count alias reads the outer count and fires the trigger',
           'SELECT saved.v,audit.v FROM saved,audit', '5|5', failures);
  RjExpect(db, 'T87 inner column shadows the outer alias',
           'SELECT (SELECT sum(g.val) FROM dst) AS v FROM g ' +
           'HAVING (SELECT v FROM dst ORDER BY v)=3', '133', failures);
  RjExpect(db, 'T88 direct FILTER aggregate alias is visible in an inner WHERE',
           'SELECT sum(val) FILTER(WHERE grp=''a'') AS s FROM g ' +
           'HAVING EXISTS(SELECT 1 FROM dst WHERE v=s)', '3', failures);
  RjExpect(db, 'T89 a direct alias already refers to an enclosing SELECT',
           'SELECT (SELECT sum(g.val) AS s FROM dst GROUP BY v ' +
           'HAVING (SELECT s)>2) FROM g', '133', failures);
  ExpectError('T90 the outer sum does not qualify the inner HAVING',
              'SELECT (SELECT sum(g.val) AS s FROM dst HAVING (SELECT s)>2) FROM g',
              'HAVING clause on a non-aggregate query');

  { resolve.c:674..683,1292..1334 — aggregate arguments, ORDER BY and
    FILTER all use the alias owner's NC_AllowAgg and NC_AllowWin. }
  RjRunDdl(db, 'DELETE FROM saved');
  RjRunDdl(db, 'DELETE FROM audit');
  ExpectError('T91 an aggregate FILTER cannot read an aggregate alias',
              'INSERT INTO saved SELECT count(*) AS s FROM g ' +
              'ORDER BY sum(val) FILTER(WHERE s=2)', 'misuse of aliased aggregate s');
  ExpectError('T92 short-circuiting WHERE cannot hide an invalid FILTER',
              'INSERT INTO saved SELECT count(*) AS s FROM g ' +
              'WHERE 1 OR sum(val) FILTER(WHERE s=2)', 'misuse of aliased aggregate s');
  RjRunDdl(db, 'INSERT INTO saved SELECT max(val) FILTER(WHERE grp=''a'') AS s ' +
               'FROM g WHERE 1 OR sum(s)');
  RjExpect(db, 'T93 invalid aggregate arguments cannot insert or fire a trigger',
           'SELECT (SELECT count(*) FROM saved), (SELECT count(*) FROM audit)',
           '0|0', failures);
  ExpectError('T94 aggregate ORDER BY has the same alias restrictions',
              'SELECT count(*) AS s FROM g ORDER BY sum(val ORDER BY s)',
              'misuse of aliased aggregate s');
  ExpectError('T95 alias owner remains inside an aggregate across a subquery',
              'SELECT (SELECT sum(g.val) FROM dst) AS s FROM g HAVING sum((SELECT s))',
              'misuse of aliased aggregate s');
  ExpectError('T96 invalid aggregate still resolves its argument',
              'SELECT sum(sum(val)) OVER () AS s FROM g WHERE (SELECT 1 WHERE sum(s))',
              'misuse of aliased window function s');
  ExpectError('T97 invalid aggregate skips its FILTER',
              'SELECT sum(sum(val)) OVER () AS s FROM g ' +
              'WHERE (SELECT 1 WHERE sum(val) FILTER(WHERE s=2))',
              'misuse of aggregate function sum()');
  RjExpect(db, 'T98 a window FILTER can read an aggregate alias',
           'SELECT count(*) AS s FROM g ORDER BY sum(val) FILTER(WHERE s>0) OVER ()',
           '5', failures);

  ExpectError('T99 aggregate ORDER BY rejects a window alias containing a sum',
              'INSERT INTO saved SELECT sum(sum(val)) OVER () AS s FROM g ' +
              'GROUP BY grp ORDER BY sum(val ORDER BY s)',
              'misuse of aliased aggregate s');

  { resolve.c:1797..1824 — test for a result position before expanding
    names. A constant alias groups every input row together. }
  RjRunDdl(db, 'INSERT INTO saved SELECT val FROM ' +
               '(SELECT 2 AS k,val FROM g GROUP BY k)');
  RjExpect(db, 'T100 a constant alias produces one insert and one trigger call',
           'SELECT (SELECT count(*) FROM saved), (SELECT count(*) FROM audit)',
           '1|1', failures);
  RjExpect(db, 'T101 an alias can exceed the number of result columns',
           'SELECT 99 AS k,count(*) FROM g GROUP BY k', '99|5', failures);
  RjExpect(db, 'T102 positions still identify the second result column',
           'SELECT 2 AS k,grp,count(*) FROM g GROUP BY 2 ORDER BY 2 DESC',
           '2|c|1;2|b|2;2|a|2', failures);
  RjExpect(db, 'T103 a constant in an ORDER BY expression leaves the next key decisive',
           'SELECT 2 AS k,grp,count(*) FROM g GROUP BY grp ORDER BY +k DESC,grp',
           '2|a|2;2|b|2;2|c|1', failures);
  ExpectError('T104 a literal GROUP BY position is range checked',
              'SELECT 99 AS k FROM g GROUP BY 99',
              '1st GROUP BY term out of range - should be between 1 and 1');

  { 9.4.divbug.17.e — FILTER and OVER share EP_WinFunc. An aggregate
    with just FILTER can still sort the rows that pass its predicate. }
  RjExpect(db, 'T105 ordered sum filters the input rows',
           'SELECT sum(1 ORDER BY val) FILTER(WHERE val=2) FROM g',
           '1', failures);
  RjExpect(db, 'T106 filtered ordered aggregates with no matching rows',
           'SELECT sum(val ORDER BY grp) FILTER(WHERE 0), ' +
           'count(val ORDER BY grp) FILTER(WHERE 0) FROM g',
           'NULL|0', failures);
  RjExpect(db, 'T107 DISTINCT removes repeated keys after filtering',
           'SELECT group_concat(DISTINCT grp ORDER BY grp DESC) ' +
           'FILTER(WHERE val<100) FROM g', 'b,a', failures);
  RjExpect(db, 'T108 HAVING subquery reads the ordered aggregate alias',
           'SELECT sum(val ORDER BY val) FILTER(WHERE val<20) AS s ' +
           'FROM g HAVING (SELECT s)=13', '13', failures);
  RjRunDdl(db, 'DELETE FROM saved');
  RjRunDdl(db, 'DELETE FROM audit');
  RjRunDdl(db, 'INSERT INTO saved SELECT group_concat(val,'':'' ORDER BY val DESC) ' +
               'FILTER(WHERE val<>10) AS s FROM g GROUP BY grp ' +
               'HAVING s IS NOT NULL ORDER BY grp');
  RjExpect(db, 'T109 grouped insert and trigger preserve the ordered values',
           'SELECT saved.v,audit.v FROM saved JOIN audit USING(v) ORDER BY saved.rowid',
           '2:1|2:1;20|20;100|100', failures);
  ExpectError('T110 scalar FILTER takes precedence over ORDER BY',
              'INSERT INTO saved SELECT abs(val ORDER BY grp) FILTER(WHERE val>1) FROM g',
              'FILTER may not be used with non-aggregate abs()');
  ExpectError('T111 scalar ORDER BY identifies the function',
              'SELECT abs(val ORDER BY grp) FROM g',
              'ORDER BY may not be used with non-aggregate abs()');
  ExpectError('T112 an ordered aggregate cannot use FILTER with OVER',
              'INSERT INTO saved SELECT sum(val ORDER BY grp) ' +
              'FILTER(WHERE val>1) OVER () FROM g',
              'ORDER BY may not be used with non-aggregate sum()');
  ExpectError('T113 named window reports the original function name',
              'SELECT sUm(val ORDER BY grp) OVER w FROM g WINDOW w AS ()',
              'ORDER BY may not be used with non-aggregate sUm()');
  ExpectError('T114 ordered FILTER rejects an aggregate alias',
              'INSERT INTO saved SELECT count(*) AS s FROM g ' +
              'ORDER BY sum(val ORDER BY grp) FILTER(WHERE s>1)',
              'misuse of aliased aggregate s');
  ExpectError('T115 quoted window function name is literal',
              'SELECT "x%sf"(val ORDER BY grp) OVER () FROM g',
              'ORDER BY may not be used with non-aggregate x%sf()');
  ExpectError('T116 VALUES rejects a scalar with FILTER and ORDER BY',
              'INSERT INTO saved VALUES(abs(1 ORDER BY 1) FILTER(WHERE 1))',
              'FILTER may not be used with non-aggregate abs()');
  ExpectError('T117 UPDATE cannot use an ordered aggregate directly',
              'UPDATE g SET val=sum(val ORDER BY grp) FILTER(WHERE val>1)',
              'misuse of aggregate function sum()');
  ExpectError('T118 DELETE validates a short-circuited scalar call',
              'DELETE FROM g WHERE 1 OR abs(val ORDER BY grp) FILTER(WHERE val>1)',
              'FILTER may not be used with non-aggregate abs()');
  RjExpect(db, 'T119 invalid calls leave both tables unchanged',
           'SELECT (SELECT count(*) FROM saved), (SELECT count(*) FROM audit)',
           '3|3', failures);
  RjExpect(db, 'T120 skipped rows never evaluate the sort key',
           'SELECT sum(val ORDER BY CASE WHEN val=10 THEN abs(-9223372036854775808) END) ' +
           'FILTER(WHERE val<>10) FROM g', '123', failures);

  { select.c:2853..2885 — a multi-row VALUES emits each result list
    without allocating accumulators for its aggregate expressions. }
  RjRunDdl(db, 'DELETE FROM saved');
  RjRunDdl(db, 'DELETE FROM audit');
  ExpectError('T121 first VALUES row has no accumulator',
              'INSERT INTO saved VALUES(sum(1 ORDER BY 1) FILTER(WHERE 1)),(7)',
              'misuse of aggregate: sum()');
  ExpectError('T122 second VALUES row has no accumulator',
              'INSERT INTO saved VALUES(7),(count(1 ORDER BY 1) FILTER(WHERE 1))',
              'misuse of aggregate: count()');
  ExpectError('T123 unused branch in a VALUES expression still compiles',
              'INSERT INTO saved VALUES(CASE WHEN 0 THEN ' +
              'group_concat(1 ORDER BY 1) FILTER(WHERE 1) ELSE 9 END),(7)',
              'misuse of aggregate: group_concat()');
  ExpectError('T124 WITH keeps all three rows in the VALUES loop',
              'INSERT INTO saved WITH a AS (SELECT 1) ' +
              'VALUES(7),(8),(sum(1 ORDER BY 1) FILTER(WHERE 1))',
              'misuse of aggregate: sum()');
  ExpectError('T125 VALUES in FROM also has no accumulator',
              'INSERT INTO saved SELECT * FROM ' +
              '(VALUES(sum(1 ORDER BY 1) FILTER(WHERE 1)),(7))',
              'misuse of aggregate: sum()');
  RjExpect(db, 'T126 invalid VALUES writes never fire the trigger',
           'SELECT (SELECT count(*) FROM saved), (SELECT count(*) FROM audit)',
           '0|0', failures);
  { insert.c:690..699 — a nonconstant row added to a coroutine starts
    a regular UNION ALL arm. A scalar SELECT also has its own accumulator. }
  RjRunDdl(db, 'INSERT INTO saved VALUES(7),(8),(sum(1 ORDER BY 1) FILTER(WHERE 1))');
  RjRunDdl(db, 'INSERT INTO saved VALUES((SELECT sum(2 ORDER BY 1) FILTER(WHERE 1))),(3)');
  RjRunDdl(db, 'INSERT INTO saved SELECT sum(4 ORDER BY 1) FILTER(WHERE 1) ' +
               'UNION ALL SELECT 5');
  RjExpect(db, 'T127 coroutine fallback, scalar subquery and explicit UNION ALL',
           'SELECT v FROM saved ORDER BY rowid', '7;8;1;2;3;4;5', failures);
  RjExpect(db, 'T128 trigger observes each accepted row',
           'SELECT v FROM audit ORDER BY rowid', '7;8;1;2;3;4;5', failures);
  RjExpect(db, 'T129 scalar VALUES compiles only the first row',
           'SELECT (VALUES(9),(sum(1 ORDER BY 1) FILTER(WHERE 1)))', '9', failures);
  RjExpect(db, 'T130 EXISTS skips VALUES expressions',
           'SELECT EXISTS(VALUES(sum(1 ORDER BY 1) FILTER(WHERE 1)),(7))', '1', failures);
  RjExpect(db, 'T131 a window in the first row requires regular compound processing',
           'SELECT * FROM (VALUES(max(2) OVER ()),(sum(1 ORDER BY 1) FILTER(WHERE 1)))',
           '2;1', failures);
  RjExpect(db, 'T132 a window in the last row also affects the first row',
           'SELECT * FROM (VALUES(sum(1 ORDER BY 1) FILTER(WHERE 1)),(max(2) OVER ()))',
           '1;2', failures);

  { 9.4.divbug.97.f — insert.c:953..958,1139..1156. Each no-FROM
    SELECT must retain its windows until the SELECT is resolved. }
  RjRunDdl(db, 'DELETE FROM saved');
  RjRunDdl(db, 'DELETE FROM audit');
  RjExpect(db, 'T133 single window SELECT without FROM',
           'INSERT INTO dst SELECT max(6) OVER () RETURNING v', '6', failures);
  RjExpect(db, 'T134 inline window in the first arm',
           'INSERT INTO saved SELECT max(1) OVER () UNION ALL SELECT 2 RETURNING v',
           '1;2', failures);
  RjExpect(db, 'T135 named window inside a scalar call in the middle arm',
           'INSERT INTO saved SELECT 3 UNION ALL SELECT abs(max(-4) OVER w) ' +
           'WINDOW w AS (ORDER BY 1) UNION ALL SELECT 5 RETURNING v',
           '3;4;5', failures);
  RjExpect(db, 'T136 each arm evaluates its own window',
           'INSERT INTO saved SELECT count(*) FILTER(WHERE 0) OVER () UNION ALL ' +
           'SELECT row_number() OVER w WINDOW w AS () RETURNING v', '0;1', failures);
  RjRunDdl(db, 'CREATE TABLE pair_insert(a,b)');
  RjExpect(db, 'T137 window follows a scalar subquery in a later column',
           'INSERT INTO pair_insert(b,a) SELECT (SELECT 7),2 + row_number() OVER () ' +
           'RETURNING a,b', '3|7', failures);
  ExpectError('T138 missing window in the last arm prevents the whole insert',
              'INSERT INTO saved SELECT 8 UNION ALL SELECT max(9) OVER missing',
              'no such window: missing');
  ExpectError('T139 single-row VALUES still rejects a window',
              'INSERT INTO saved VALUES(max(8) OVER ())',
              'misuse of window function max()');
  RjRunDdl(db, 'INSERT INTO saved VALUES(7),(max(8) OVER ())');
  RjExpect(db, 'T140 accepted SELECT and multi-row VALUES writes reach the table',
           'SELECT v FROM saved ORDER BY rowid', '1;2;3;4;5;0;1;7;8', failures);
  RjExpect(db, 'T141 trigger observes exactly the accepted rows in order',
           'SELECT v FROM audit ORDER BY rowid', '1;2;3;4;5;0;1;7;8', failures);

  { A VALUES coroutine supplies rows to its immediate SELECT.  The
    aggregate must read that SELECT's result, including any expressions
    and the order in which the source delivers the rows. }
  RjRunDdl(db, 'DELETE FROM saved');
  RjRunDdl(db, 'DELETE FROM audit');
  RjExpect(db, 'T142 GROUP BY reads the projected VALUES expression',
           'INSERT INTO saved SELECT sum(a) FROM ' +
           '(SELECT column1*10 AS a FROM (VALUES(2),(3),(5))) ' +
           'GROUP BY a ORDER BY 1 RETURNING v', '20;30;50', failures);
  RjExpect(db, 'T143 trigger sees the projected groups',
           'SELECT v FROM audit ORDER BY rowid', '20;30;50', failures);
  RjExpect(db, 'T144 GROUP BY reads the selected column',
           'SELECT sum(a) FROM (SELECT column2 AS a FROM (VALUES(2,7),(3,7),(5,9))) ' +
           'GROUP BY a ORDER BY 1', '9;14', failures);
  RjExpect(db, 'T145 ungrouped aggregate reads the projected expression',
           'SELECT sum(a) FROM (SELECT abs(column1) AS a FROM (VALUES(-2),(-3),(-5)))',
           '10', failures);
  RjExpect(db, 'T146 preserve the input order within a group',
           'SELECT group_concat(a) FROM (SELECT column1 AS a FROM ' +
           '(VALUES(2),(3),(5)) ORDER BY 1 DESC LIMIT 3) GROUP BY a%2 ORDER BY 1',
           '2;5,3', failures);
  RjExpect(db, 'T147 GROUP BY reads window results',
           'SELECT sum(a) FROM (SELECT row_number() OVER (ORDER BY column1 DESC) AS a ' +
           'FROM (VALUES(2),(3),(5))) GROUP BY a ORDER BY 1', '1;2;3', failures);
  RjExpect(db, 'T148 false WHERE rejects projected VALUES before grouping',
           'SELECT sum(a) FROM (SELECT column1*10 AS a FROM (VALUES(2),(3),(5))) ' +
           'WHERE 0 GROUP BY a', '', failures);
  RjExpect(db, 'T149 false WHERE rejects bare VALUES before grouping',
           'SELECT sum(column1) FROM (VALUES(2),(3),(5)) WHERE 0 GROUP BY column1',
           '', failures);
  RjExpect(db, 'T150 WHERE filters bare VALUES before grouping',
           'SELECT sum(column1) FROM (VALUES(2),(3),(5)) WHERE column1>2 GROUP BY column1',
           '3;5', failures);
  db^.dbOptFlags := u32(not SQLITE_QueryFlattener);
  RjExpect(db, 'T151 materialised VALUES projection respects the outer WHERE',
           'SELECT sum(a) FROM (SELECT column1*10 AS a FROM (VALUES(2),(3),(5))) ' +
           'WHERE a>20 GROUP BY a ORDER BY 1', '30;50', failures);
  db^.dbOptFlags := 0;

  { widetab1-110 checks the plan. Exercise the flattened LEFT JOIN with
    matching, duplicate and null-extended rows and a filtered-out key. }
  RjRunDdl(db, 'CREATE TABLE ga(pd,bn,vb,bc,cn)');
  RjRunDdl(db, 'CREATE INDEX ga1 ON ga(pd,bn,vb,bc,cn)');
  RjRunDdl(db, 'CREATE TABLE gb(bg,bn,iv)');
  RjRunDdl(db, 'CREATE INDEX gb1 ON gb(bn,iv,bg)');
  RjRunDdl(db, 'INSERT INTO ga VALUES(3,2,1,100,1),(4,1,NULL,200,NULL),' +
           '(5,1,0,100,3),(3,3,1,300,4),(20,2,NULL,500,5)');
  RjRunDdl(db, 'INSERT INTO gb VALUES(10,2,1),(10,1,1),(20,1,0),(30,1,0)');
  RjExpect(db, 'T152 GROUP BY uses the projected key of a flattened LEFT JOIN',
           'SELECT dc,count(cn) FROM (SELECT coalesce(gb.bg,ga.bc) AS dc,cn ' +
           'FROM ga LEFT JOIN gb ON ga.bn=gb.bn AND ' +
           'CASE WHEN ga.vb IS NOT NULL THEN 1 ELSE 0 END=gb.iv ' +
           'WHERE pd BETWEEN 0 AND 10) GROUP BY dc ORDER BY dc',
           '10|2;20|0;30|0;300|1', failures);

  { 9.4.8.f.3.o — A window in the nonrecursive term feeds the same
    queue as the recursive SELECT. Check both queue orders with
    UNION ALL and UNION, including the rows seen by the trigger. }
  RjRunDdl(db, 'DELETE FROM saved');
  RjRunDdl(db, 'DELETE FROM audit');
  RjExpect(db, 'T153 a window seeds the recursive FIFO without emitting rows',
           'INSERT INTO saved WITH RECURSIVE a(v) AS (' +
           'SELECT row_number() OVER () UNION ALL SELECT v+1 FROM a WHERE v<3) ' +
           'SELECT v FROM a ORDER BY v', '', failures);
  RjExpect(db, 'T154 the window seed and its descendants reach the table',
           'SELECT v FROM saved ORDER BY rowid', '1;2;3', failures);
  RjExpect(db, 'T155 UNION ALL preserves both matching VALUES seeds',
           'INSERT INTO saved WITH RECURSIVE a(v) AS (' +
           'VALUES(1),(row_number() OVER ()) UNION ALL SELECT v+1 FROM a WHERE v<2) ' +
           'SELECT v FROM a ORDER BY v RETURNING v,rowid',
           '1|4;1|5;2|6;2|7', failures);
  RjExpect(db, 'T156 UNION checks the window seed against the recursive rows',
           'INSERT INTO saved WITH RECURSIVE a(v) AS (' +
           'SELECT 2 UNION ALL SELECT row_number() OVER () ' +
           'UNION SELECT v+1 FROM a WHERE v<3) SELECT v FROM a ORDER BY v RETURNING v',
           '1;2;3', failures);
  RjExpect(db, 'T157 ordered recursion prioritizes the highest window result',
           'INSERT INTO pair_insert WITH RECURSIVE q(k,v) AS (' +
           'SELECT column1,row_number() OVER (ORDER BY column1) FROM (VALUES(''B''),(''A'')) ' +
           'UNION ALL SELECT k,v+1 FROM q WHERE v<3 ORDER BY 2 DESC) ' +
           'SELECT k,v FROM q RETURNING a,b', 'B|2;B|3;A|1;A|2;A|3', failures);
  RjExpect(db, 'T158 ordered UNION discards duplicate rows with the same rank',
           'INSERT INTO pair_insert WITH RECURSIVE q(k,v) AS (' +
           'SELECT column1,rank() OVER (ORDER BY 1) FROM (VALUES(''B''),(''A''),(''B'')) ' +
           'UNION SELECT k,v+1 FROM q WHERE v<3 ORDER BY 2,1) ' +
           'SELECT k,v FROM q RETURNING a,b', 'A|1;B|1;A|2;B|2;A|3;B|3', failures);
  ExpectError('T159 the recursive term still rejects windows',
              'INSERT INTO saved WITH RECURSIVE a(v) AS (' +
              'SELECT 1 UNION SELECT row_number() OVER () FROM a) SELECT v FROM a',
              'cannot use window functions in recursive queries');
  RjExpect(db, 'T160 the trigger sees each accepted recursive row once',
           'SELECT v FROM audit ORDER BY rowid', '1;2;3;1;1;2;2;1;2;3', failures);

  { Neither the window nor the aggregate subquery introduced by the
    rewrite should set the INSERT's output column count. }
  ExpectColumnCount('T161 a window seed adds no result columns to INSERT',
           'INSERT INTO dst WITH RECURSIVE a(v) AS (' +
           'SELECT row_number() OVER () UNION ALL SELECT v+1 FROM a WHERE v<3) ' +
           'SELECT v FROM a', 0);
  ExpectColumnCount('T162 aggregate window input preserves both RETURNING columns',
           'INSERT INTO dst WITH RECURSIVE a(v) AS (' +
           'SELECT row_number() OVER () + min(val) FROM g ' +
           'UNION ALL SELECT v+1 FROM a WHERE v<3) SELECT v FROM a RETURNING v,rowid', 2);
  ExpectColumnCount('T163 grouped window input preserves both RETURNING columns',
           'INSERT INTO dst WITH RECURSIVE a(v) AS (' +
           'SELECT row_number() OVER () FROM g GROUP BY grp ' +
           'UNION SELECT v+1 FROM a WHERE v<4) SELECT v FROM a RETURNING v,rowid', 2);

  { 9.4.8.f.3.j — the outer ORDER BY sorts results after aggregation.
    A join can also make the inner sort a candidate for omission. }
  RjExpect(db, 'T164 preserve input order for group_concat',
           'SELECT group_concat(a) FROM (SELECT val AS a FROM g ' +
           'WHERE grp=''a'' ORDER BY a DESC) ORDER BY 1', '2,1', failures);
  RjExpect(db, 'T165 a filtered aggregate among min, max and count needs ordered input',
           'SELECT min(a),group_concat(a) FILTER(WHERE a>=2) AS seq,max(a),count(*) ' +
           'FROM (SELECT val AS a FROM g ORDER BY val DESC) ORDER BY seq',
           '1|100,20,10,2|100|5', failures);
  RjExpect(db, 'T166 aggregate ORDER BY changes only its own inputs',
           'SELECT group_concat(a ORDER BY a),json_group_array(a) ' +
           'FROM (SELECT val AS a FROM g ORDER BY val DESC) ORDER BY 1',
           '1,2,10,20,100|[100,20,10,2,1]', failures);
  RjExpect(db, 'T167 the outer SELECT owns the correlated aggregate',
           'SELECT (SELECT group_concat(a)) AS seq FROM ' +
           '(SELECT val AS a FROM g ORDER BY val DESC) ORDER BY seq',
           '100,20,10,2,1', failures);
  RjExpect(db, 'T168 preserve input order through a join without outer ORDER BY',
           'SELECT group_concat(a) FROM (SELECT val AS a FROM g ORDER BY val DESC) ' +
           'CROSS JOIN (SELECT 1)', '100,20,10,2,1', failures);
  { An unnecessary sort would evaluate abs() and raise integer overflow.
    The independent subquery owns its own order-sensitive aggregate. }
  RjExpect(db, 'T169 both forms of count, min and max can omit the input sort',
           'SELECT count(*),count(a),min(a),max(a),(SELECT group_concat(val) FROM g) ' +
           'FROM (SELECT val AS a FROM g ORDER BY abs(-9223372036854775808)) ORDER BY 1',
           '5|5|1|100|1,2,10,20,100', failures);
  RjExpect(db, 'T170 ordered summation avoids intermediate integer overflow',
           'SELECT sum(a) FROM (SELECT column1 AS a FROM ' +
           '(VALUES(9223372036854775807),(1),(-1)) ORDER BY 1) ORDER BY 1',
           '9223372036854775807', failures);
  RjExpect(db, 'T171 the window sees ordered rows before the result sort',
           'SELECT a,group_concat(a) OVER () FROM (SELECT val AS a FROM g ' +
           'WHERE grp=''a'' ORDER BY a DESC) ORDER BY a', '1|2,1;2|2,1', failures);
  RjExpect(db, 'T172 aggregate input order survives the window rewrite',
           'SELECT group_concat(a),row_number() OVER () FROM (SELECT val AS a FROM g ' +
           'WHERE grp=''a'' ORDER BY a DESC) ORDER BY 1', '2,1|1', failures);
  RjRunDdl(db, 'DELETE FROM saved');
  RjRunDdl(db, 'DELETE FROM audit');
  RjExpect(db, 'T173 string_agg reads sorted VALUES during INSERT',
           'INSERT INTO saved SELECT string_agg(a,'':'') FROM ' +
           '(SELECT column1 AS a FROM (VALUES(1),(2)) ORDER BY 1 DESC) ' +
           'ORDER BY 1 RETURNING v', '2:1', failures);
  RjExpect(db, 'T174 grouped INSERT preserves order within JSON arrays',
           'INSERT INTO saved SELECT json_group_array(a) FROM ' +
           '(SELECT grp,val AS a FROM g ORDER BY val DESC) ' +
           'GROUP BY grp ORDER BY grp RETURNING v', '[2,1];[20,10];[100]', failures);
  RjExpect(db, 'T175 table stores the ordered aggregate results',
           'SELECT v FROM saved ORDER BY rowid', '2:1;[2,1];[20,10];[100]', failures);
  RjExpect(db, 'T176 trigger sees the ordered aggregate results',
           'SELECT v FROM audit ORDER BY rowid', '2:1;[2,1];[20,10];[100]', failures);

  { 9.4.8.f.1.i.4 — grouped setup rows feed the recursive queue.
    Expected rows and order from split SQLite (select.c:2779..2783,8736). }
  RjExpect(db, 'T177 each group seeds the recursive FIFO',
           'WITH RECURSIVE r(n) AS (SELECT val FROM g WHERE grp=''a'' GROUP BY val ' +
           'UNION ALL SELECT n+1 FROM r WHERE n<3) SELECT n FROM r',
           '1;2;2;3;3', failures);
  RjExpect(db, 'T178 UNION skips duplicate groups and recursive rows',
           'WITH RECURSIVE r(n) AS (SELECT count(*) FROM g GROUP BY grp ' +
           'UNION SELECT n+1 FROM r WHERE n<3) SELECT n FROM r',
           '2;1;3', failures);
  RjExpect(db, 'T179 LIMIT and OFFSET apply when ordered groups leave the queue',
           'WITH RECURSIVE r(k,n) AS (SELECT grp,count(*) FROM g GROUP BY grp ' +
           'HAVING sum(val)<100 UNION ALL SELECT k,n+1 FROM r WHERE n<4 ' +
           'ORDER BY 2 DESC LIMIT 4 OFFSET 1) SELECT k,n FROM r',
           'a|3;a|4;b|2;b|3', failures);
  RjExpect(db, 'T180 ordered UNION shares the distinct index with the setup groups',
           'WITH RECURSIVE r(n) AS (SELECT count(*) FROM g GROUP BY grp ' +
           'UNION SELECT n+1 FROM r WHERE n<3 ORDER BY 1 DESC) SELECT n FROM r',
           '2;3;1', failures);
  RjExpect(db, 'T181 correlated grouping rebuilds the queue for each outer row',
           'SELECT val,(WITH RECURSIVE r(n) AS (' +
           'SELECT i.val FROM g i WHERE i.val<=o.val GROUP BY i.val ' +
           'UNION ALL SELECT n+1 FROM r WHERE n<3) SELECT sum(n) FROM r) ' +
           'FROM g o WHERE grp=''a''', '1|6;2|11', failures);
  ExpectError('T182 the recursive term still rejects grouping',
              'WITH RECURSIVE r(n) AS (SELECT 1 UNION SELECT n+1 FROM r ' +
              'WHERE n<3 GROUP BY n) SELECT n FROM r',
              'recursive aggregate queries not supported');

  { 9.4.8.f.1.i.8 — split SQLite rewrites compounds with ORDER BY COLLATE
    before the expansion walk attaches CTEs and views (select.c:6373..6381). }
  RjExpect(db, 'T183 COLLATE orders the recursive queue as rows arrive',
           'WITH RECURSIVE r(k,d) AS (SELECT 1,0 ' +
           'UNION SELECT k,d+1 FROM r WHERE d<1 ORDER BY 1 COLLATE BINARY,2 DESC) ' +
           'SELECT k,d FROM r', '1|0;1|1', failures);
  RjExpect(db, 'T184 LIMIT and OFFSET count rows leaving the grouped UNION queue',
           'WITH RECURSIVE r(k,d) AS (SELECT grp,0 FROM g GROUP BY grp ' +
           'UNION SELECT k,d+1 FROM r WHERE d<1 ' +
           'ORDER BY 2 DESC,1 COLLATE NOCASE LIMIT 2 OFFSET 1) SELECT k,d FROM r',
           'a|1;b|0', failures);
  RjExpect(db, 'T185 only the visible FROM compound gets an outer sort',
           'WITH c AS (SELECT * FROM (SELECT ''A'' UNION SELECT ''a'' ORDER BY 1 COLLATE NOCASE)) ' +
           'SELECT (SELECT count(*) FROM c), (SELECT count(*) FROM ' +
           '(SELECT ''A'' UNION SELECT ''a'' ORDER BY 1 COLLATE NOCASE))',
           '1|2', failures);
  RjExpect(db, 'T186 a scalar compound inside a CTE keeps its own ordering',
           'WITH c AS (SELECT (SELECT ''A'' UNION SELECT ''a'' ' +
           'ORDER BY 1 COLLATE NOCASE LIMIT 1 OFFSET 1) k) SELECT k FROM c',
           'NULL', failures);
  RjRunDdl(db, 'CREATE VIEW vc(k) AS SELECT ''A'' UNION SELECT ''a'' ' +
               'ORDER BY 1 COLLATE NOCASE LIMIT 1 OFFSET 1');
  RjExpect(db, 'T187 an outer UNION leaves the view compound intact',
           'SELECT k FROM vc UNION SELECT ''z''', 'z', failures);

  { 9.4.8.f.1.i.9 — split C probes. The compound ORDER BY resolves
    names in each arm, without an outer context (resolve.c:1514..1549). }
  RjExpect(db, 'T188 a named window leaves the compound alias local',
           'SELECT k,row_number() OVER w FROM (SELECT ''a'' k UNION ALL SELECT ''b'') ' +
           'WINDOW w AS (ORDER BY k=(SELECT ''b'' k UNION SELECT ''a'' ' +
           'ORDER BY k COLLATE NOCASE LIMIT 1))', 'b|1;a|2', failures);
  RjExpect(db, 'T189 a converted compound can order by a later alias',
           'SELECT (SELECT ''A'' UNION SELECT ''a'' k ORDER BY k COLLATE NOCASE ' +
           'LIMIT 1 OFFSET 1) FROM (SELECT 1 k)', 'a', failures);
  ExpectError('T190 a compound ORDER BY cannot borrow an outer column',
              'SELECT (SELECT k UNION ALL SELECT 2 ORDER BY k) FROM (SELECT 1 k)',
              '1st ORDER BY term does not match any column in the result set');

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
