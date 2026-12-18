{
  SPDX-License-Identifier: blessing

  TestUpdateCorrelated — regression for 10.1.bug.130: UPDATE T AS t
  SET col=(SELECT … WHERE inner.col=t.col) used to fail with
  "no such column: t.col" because sqlite3ResolveExprNames (the resolver
  entry point used by UPDATE / DELETE / nested clauses) did not pre-
  resolve outer-alias TK_DOTs inside SET-expression subqueries.

  The SELECT path works because it routes through the heavier
  sqlite3ResolveSelectNames walker which performs the bCorr +
  ResolveOuterRefs pass.  This regression exercises both arms.
}
{$I ../passqlite3.inc}
program TestUpdateCorrelated;

uses
  SysUtils,
  passqlite3types, passqlite3util, passqlite3main, passqlite3vdbe,
  passqlite3os,
  TestSqlOracleCommon, TestRowJoinCommon;

var
  db: PTsqlite3;

procedure CheckReturning(const label_, sql, want: AnsiString);
var
  oldFailures: i32;
begin
  oldFailures := gOracleFail;
  RjExpect(db, label_, sql, want, gOracleFail);
  if gOracleFail = oldFailures then Inc(gOraclePass);
end;

begin
  db := nil;
  if sqlite3_open(':memory:', @db) <> SQLITE_OK then begin
    WriteLn('FAIL open'); Halt(1);
  end;

  OracleRun(db,
    'CREATE TABLE T(a INT, b INT);' +
    'INSERT INTO T VALUES(1,10),(2,20),(2,30),(3,40);');

  { Baseline: SELECT path with the same correlation already works. }
  OracleCheckScalar(db,
    'SELECT (SELECT count(*) FROM T d WHERE d.a=t.a) FROM T AS t WHERE t.b=10',
    '1', 'select-correlated baseline');

  { Regression: UPDATE … AS t SET … (SELECT … WHERE d.a=t.a). }
  OracleRun(db, 'UPDATE T AS t SET b=(SELECT count(*) FROM T d WHERE d.a=t.a)');
  OracleCheckScalar(db, 'SELECT b FROM T WHERE a=1', '1',
              'update-correlated a=1 → count=1');
  OracleCheckScalar(db, 'SELECT count(*) FROM T WHERE a=2 AND b=2', '2',
              'update-correlated a=2 → count=2 (two rows)');
  OracleCheckScalar(db, 'SELECT b FROM T WHERE a=3', '1',
              'update-correlated a=3 → count=1');

  { Nested expression form — subquery inside an iif() inside SET. }
  OracleRun(db, 'UPDATE T AS t SET b=iif(t.a=1,' +
          ' (SELECT max(d.b) FROM T d WHERE d.a<>t.a), t.b)');
  OracleCheckScalar(db, 'SELECT b FROM T WHERE a=1', '2',
              'iif-wrapped subquery sees t.a');

  { Outer alias visible across two levels of subquery nesting. }
  OracleRun(db, 'UPDATE T AS t SET b=' +
          '(SELECT (SELECT count(*) FROM T e WHERE e.a=t.a) FROM T d' +
          ' WHERE d.a=t.a LIMIT 1)');
  OracleCheckScalar(db, 'SELECT b FROM T WHERE a=1', '1',
              'two-level nested subquery sees t.a');

  { returning1.test 20.1–3, reduced to three rows. The aggregate reads
    the surviving rows and t1.a in the aliased query reads the deleted row. }
  OracleRun(db, 'CREATE TABLE t1(a INTEGER PRIMARY KEY, b INT);' +
                'INSERT INTO t1 VALUES(1,10),(2,20),(3,30); BEGIN;');
  CheckReturning('DELETE reads the remaining rows',
    'DELETE FROM t1 RETURNING a,(SELECT min(a) FROM t1),' +
    '(SELECT max(a) FROM t1),(SELECT avg(a) FROM t1),(SELECT count(*) FROM t1)',
    '1|2|3|2.5|2;2|3|3|3.0|1;3|NULL|NULL|NULL|0');
  OracleRun(db, 'ROLLBACK; BEGIN;');
  CheckReturning('DELETE distinguishes local alias and outer row',
    'DELETE FROM t1 RETURNING a,(SELECT min(t2.a)+t1.a*100 FROM t1 AS t2)',
    '1|102;2|203;3|NULL');
  OracleRun(db, 'ROLLBACK;');
  CheckReturning('UPDATE distinguishes local and outer rowids',
    'UPDATE t1 SET b=b+1 RETURNING a,(SELECT max(b) FROM t1),' +
    '(SELECT min(rowid) FROM t1),(SELECT rowid)',
    '1|30|1|1;2|30|1|2;3|31|1|3');
  CheckReturning('INSERT reads each new table total',
    'INSERT INTO t1 VALUES(4,40),(5,50) RETURNING a,(SELECT sum(a) FROM t1)',
    '4|10;5|15');

  { returning1.test 5.5 and 8.4 with more than one modified row. }
  OracleRun(db, 'CREATE TABLE t2(x,y); INSERT INTO t2 VALUES(1,111),(2,222);');
  CheckReturning('UPDATE re-evaluates references through SELECT and WITH',
    'UPDATE t1 SET b=b+1 WHERE a<=2 RETURNING a,(SELECT b FROM t2),' +
    '(SELECT y FROM t2 WHERE t2.x=t1.a),(WITH u AS (SELECT b) SELECT * FROM u)',
    '1|12|111|12;2|22|222|22');
  CheckReturning('A local OLD alias is an ordinary source',
    'UPDATE t1 SET b=b+1 WHERE a<=2 RETURNING a,(SELECT min(old.a) FROM t1 AS old)',
    '1|1;2|1');

  { returning1.test 21.0–1. Roll back the writable-schema probes. }
  OracleRun(db, 'PRAGMA writable_schema=ON; BEGIN;');
  CheckReturning('Main schema target',
    'INSERT INTO sqlite_schema DEFAULT VALUES RETURNING sqlite_schema.name', 'NULL');
  CheckReturning('Temporary schema target',
    'INSERT INTO sqlite_temp_schema DEFAULT VALUES RETURNING sqlite_temp_schema.name', 'NULL');
  OracleRun(db, 'ROLLBACK; PRAGMA writable_schema=OFF;');

  sqlite3_close(db);
  WriteLn;
  WriteLn(Format('TestUpdateCorrelated: %d PASS / %d FAIL',
                 [gOraclePass, gOracleFail]));
  if gOracleFail > 0 then Halt(1);
end.
