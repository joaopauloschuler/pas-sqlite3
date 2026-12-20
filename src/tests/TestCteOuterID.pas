{
  SPDX-License-Identifier: blessing

  TestCteOuterID — regressions for 10.1.bug.131 and 9.4.divbug.97.c.

  Bare-TK_ID (unqualified column) outer references from inside a
  correlated EXISTS / scalar subquery used to fail with
  "no such column: X" because the SELECT-prep correlation walker
  only handled qualified TK_DOT outer refs.  Mirrors C SQLite's
  lookupName NameContext.pNext climb (resolve.c:393..489).

  The hero case is the .import duplicate-column-rename path
  (shell.c.in:7219..7250): a WITH RECURSIVE step references the
  recursive CTE column from inside an EXISTS subquery nested inside
  printf().  Without this fix, the EXISTS subselect's inner resolver
  saw only `FROM T t` and rejected the outer CTE column reference.
}
{$I ../passqlite3.inc}
program TestCteOuterID;

uses
  SysUtils,
  passqlite3types, passqlite3util, passqlite3main, passqlite3vdbe,
  passqlite3os,
  TestSqlOracleCommon;

var
  db: PTsqlite3;
begin
  db := nil;
  if sqlite3_open(':memory:', @db) <> SQLITE_OK then begin
    WriteLn('FAIL open'); Halt(1);
  end;

  OracleRun(db,
    'CREATE TABLE T(a INT, b INT);' +
    'INSERT INTO T VALUES(1,10),(2,20);');

  { Baseline: outer-FROM bare-ID inside a correlated EXISTS. }
  OracleCheckScalar(db,
    'SELECT count(*) FROM T t WHERE EXISTS(SELECT 1 FROM T u WHERE u.b=10*a)',
    '2', 'EXISTS sees outer bare-ID `a`');

  { Inner FROM has same column name → inner scope wins (resolve.c
    lookupName climbs only when innermost is empty). }
  OracleCheckScalar(db,
    'SELECT (SELECT count(*) FROM T u WHERE u.a<>a) FROM T t WHERE a=1',
    '0', 'inner u.a shadows outer t.a (inner wins, count=0)');
  OracleCheckScalar(db,
    'SELECT (SELECT count(*) FROM T u WHERE a=u.a) FROM T t WHERE t.a=1',
    '2', 'inner `a` shadows outer (inner-scope wins, all rows)');

  { resolve.c:658..700 — consult the current result aliases before
    advancing to either the columns or the aliases of an outer SELECT. }
  OracleCheckScalar(db,
    'SELECT 2 AS z WHERE (SELECT 1 AS z WHERE z=1)',
    '2', 'scalar WHERE uses inner alias');
  OracleCheckScalar(db,
    'SELECT 2 AS z WHERE (SELECT 1 AS z WHERE z=2)',
    '', 'scalar WHERE does not see shadowed alias');
  OracleCheckScalar(db,
    'SELECT 2 AS z WHERE EXISTS(SELECT 1 AS Z WHERE z=1)',
    '2', 'EXISTS matches inner alias case-insensitively');
  OracleCheckScalar(db,
    'SELECT sum(a) FROM T WHERE EXISTS(SELECT 1 AS a WHERE a=1)',
    '3', 'inner alias shadows outer column');
  OracleCheckScalar(db,
    'SELECT 3 AS a WHERE EXISTS(SELECT 1 AS a FROM T WHERE a=2)',
    '3', 'local column precedes both aliases');
  OracleCheckScalar(db,
    'SELECT 3 AS z WHERE (SELECT count(*) AS z FROM T HAVING z=2)',
    '3', 'HAVING sees inner aggregate alias');
  OracleCheckScalar(db,
    'SELECT 2 AS z WHERE (SELECT a AS z FROM T GROUP BY z+0 HAVING z=1)',
    '2', 'GROUP BY expression sees inner alias');
  OracleCheckScalar(db,
    'SELECT 3 AS z WHERE (SELECT b AS z FROM T ORDER BY z DESC LIMIT 1)=20',
    '3', 'ORDER BY uses inner result position');
  OracleCheckScalar(db,
    'SELECT sum(a) FROM T WHERE (SELECT 1 AS rowid WHERE rowid=1)',
    '3', 'inner alias shadows outer rowid');
  OracleCheckScalar(db,
    'SELECT 2 AS rowid WHERE (SELECT 2 AS rowid FROM T WHERE rowid=1)',
    '2', 'visible local rowid precedes alias');
  OracleCheckScalar(db,
    'SELECT 3 AS z WHERE (SELECT 1 AS z WHERE (SELECT z)=1)',
    '3', 'nearest visible alias wins across three SELECTs');
  OracleCheckScalar(db,
    'SELECT 3 AS a WHERE (SELECT (SELECT a) AS a FROM T WHERE a=2)=2',
    '3', 'middle column shadows outer alias inside result expression');
  OracleCheckScalar(db,
    'SELECT 2 AS z WHERE (SELECT 1 AS z WHERE (SELECT z FROM (SELECT z))=1)',
    '2', 'FROM subquery sees nearest visible alias');
  OracleCheckScalar(db,
    'SELECT 3 AS z WHERE (SELECT 1 AS z WHERE 0 UNION ALL SELECT 1 WHERE z=3)',
    '3', 'alias visibility is separate for each compound arm');
  OracleCheckScalar(db,
    'SELECT sum(a) FROM T WHERE (SELECT 1 AS a WHERE (SELECT a)=1)',
    '3', 'middle alias shadows outermost column');
  OracleCheckScalar(db,
    'SELECT sum(a) FROM T WHERE (SELECT 1 AS a WHERE a=1 AND b=20)',
    '2', 'unshadowed column still correlates each outer row');
  OracleCheckScalar(db,
    'SELECT sum(a) FROM T WHERE (SELECT a+1 AS a WHERE a=3)',
    '2', 'alias definition can still reference outer column');
  OracleCheckScalar(db,
    'SELECT 3 AS z WHERE (SELECT z-1 AS z WHERE z=2)',
    '3', 'alias definition can still reference outer alias');

  { Local names in a FROM subquery or CTE may be unknown until expansion. }
  OracleCheckScalar(db,
    'SELECT 9 AS rowid WHERE (SELECT 1 FROM (SELECT rowid AS y FROM T) WHERE y=2)',
    '9', 'FROM subquery sees local rowid');
  OracleCheckScalar(db,
    'SELECT 9 AS rowid WHERE (SELECT 1 FROM (SELECT rowid AS y FROM T) WHERE y=9)',
    '', 'FROM subquery ignores shadowed outer rowid alias');
  OracleCheckScalar(db,
    'SELECT 9 AS a WHERE (SELECT 1 FROM (SELECT a AS y FROM (SELECT * FROM T)) WHERE y=2)',
    '9', 'expanded star supplies local column');
  { 9.4.8.f.1.i. Direct split C probes (select.c:6463..6467,
    resolve.c:1917..1953). With a real outer column named a, the
    unexpanded star used to make the inner a bind to the outer T. }
  OracleCheckScalar(db,
    'SELECT sum(a) FROM T WHERE (SELECT 1 FROM (SELECT a AS y FROM'
    + ' (SELECT * FROM T)) WHERE y=2)',
    '3', 'expanded local a shadows outer column in both rows');
  OracleCheckScalar(db,
    'SELECT sum((WITH k AS (SELECT a AS y FROM (SELECT * FROM T) WHERE b=20)'
    + ' SELECT y FROM k)) FROM T',
    '4', 'CTE reads inner a and b after wildcard expansion');
  OracleCheckScalar(db,
    'SELECT 9 AS a WHERE (SELECT 1 FROM (SELECT a AS y FROM'
    + ' (SELECT a FROM T UNION ALL SELECT 1 AS c)) WHERE y=2)',
    '9', 'leftmost compound arm supplies local name');
  OracleCheckScalar(db,
    'SELECT 9 AS rowid WHERE (WITH k AS (SELECT rowid AS y FROM T) SELECT 1 FROM k WHERE y=2)',
    '9', 'CTE sees local rowid');
  OracleCheckScalar(db,
    'SELECT sum(a) FROM T WHERE (SELECT 1 FROM (SELECT rowid AS y FROM T) WHERE y=2)',
    '3', 'local rowid shadows outer table rowid');
  OracleCheckScalar(db,
    'SELECT sum(a) FROM T WHERE (SELECT rowid)=2',
    '2', 'unshadowed rowid still correlates each outer row');

  { Hero case: WITH RECURSIVE … step references the CTE column from
    inside an EXISTS nested inside printf().  The recursion fires only
    when printf('%d', nlz)='1', which never matches for nlz=0, so the
    iterator yields only the base row and count=1. }
  OracleCheckScalar(db,
    'WITH RECURSIVE Lzn(nlz) AS (SELECT 0 UNION SELECT nlz+1 FROM Lzn'
    + ' WHERE EXISTS(SELECT 1 FROM T t WHERE printf(''%d'',nlz)=''1''))'
    + ' SELECT count(*) FROM Lzn',
    '1', 'recursive CTE: EXISTS sees outer CTE column nlz');

  { Variation: arithmetic on the outer CTE column inside EXISTS. }
  OracleCheckScalar(db,
    'WITH RECURSIVE C(i) AS (SELECT 1 UNION ALL SELECT i+1 FROM C'
    + ' WHERE EXISTS(SELECT 1 FROM T t WHERE i<3))'
    + ' SELECT count(*) FROM C',
    '3', 'recursive CTE: bare-ID `i` inside EXISTS WHERE');

  sqlite3_close(db);
  WriteLn;
  WriteLn(Format('TestCteOuterID: %d PASS / %d FAIL',
                 [gOraclePass, gOracleFail]));
  if gOracleFail > 0 then Halt(1);
end.
