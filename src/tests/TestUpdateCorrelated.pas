{
  SPDX-License-Identifier: blessing

  TestUpdateCorrelated — regression for 10.1.bug.130: UPDATE T AS t
  SET col=(SELECT … WHERE inner.col=t.col) used to fail with
  "no such column: t.col" because sqlite3ResolveExprNames (the resolver
  entry point used by UPDATE / DELETE / nested clauses) did not pre-
  resolve outer-alias TK_DOTs inside SET-expression subqueries.

  Cover qualification in SELECT and DML, including repeated aliases
  where the nearest source has a different set of columns.
}
{$I ../passqlite3.inc}
program TestUpdateCorrelated;

uses
  SysUtils,
  passqlite3types, passqlite3util, passqlite3main, passqlite3vdbe,
  passqlite3os, passqlite3codegen,
  TestSqlOracleCommon, TestRowJoinCommon;

var
  db: PTsqlite3;

procedure CheckRows(const label_, sql, want: AnsiString);
var
  oldFailures: i32;
begin
  oldFailures := gOracleFail;
  RjExpect(db, label_, sql, want, gOracleFail);
  if gOracleFail = oldFailures then Inc(gOraclePass);
end;

procedure CheckPrepareError(const sql, want: AnsiString);
var
  stmt: PVdbe;
  rc: i32;
begin
  stmt := nil;
  rc := sqlite3_prepare_v2(db, PAnsiChar(sql), -1, @stmt, nil);
  if (rc = SQLITE_ERROR) and (AnsiString(sqlite3_errmsg(db)) = want) then
  begin
    WriteLn('PASS  ', want);
    Inc(gOraclePass);
  end
  else
  begin
    WriteLn('FAIL  ', sql, ' expected "', want, '" got "', sqlite3_errmsg(db), '"');
    Inc(gOracleFail);
  end;
  sqlite3_finalize(stmt);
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

  { 9.4.divbug.74.c — a qualifier can name a different source in
    each scope. Two outer rows expose incorrect Once caching. }
  OracleRun(db, 'CREATE TABLE u(v); INSERT INTO u(rowid,v) VALUES(5,54),(9,87);' +
                'CREATE TABLE w(x); INSERT INTO w(rowid,x) VALUES(7,3);' +
                'CREATE TABLE d(v); INSERT INTO d VALUES(100);' +
                'CREATE TABLE k(x PRIMARY KEY) WITHOUT ROWID; INSERT INTO k VALUES(11);' +
                'CREATE TABLE r(rowid); INSERT INTO r VALUES(50);');
  CheckRows('Qualified names bind to the nearest matching column',
    'SELECT (SELECT z.v FROM w AS z),(SELECT z.x FROM w AS z),' +
    '(SELECT z.v+z.x FROM w z) FROM u z ORDER BY v',
    '54|3|57;87|3|90');
  CheckRows('An intervening scope or derived table can supply the column',
    'SELECT (SELECT (SELECT z.v FROM w z) FROM d z),' +
    '(SELECT * FROM (SELECT z.v FROM d z)),' +
    '(SELECT (SELECT z.v FROM w z) FROM w z) FROM u z ORDER BY v',
    '100|100|54;100|100|87');
  CheckRows('Each compound arm uses its own sources',
    'SELECT (SELECT z.v FROM w z UNION ALL SELECT z.v FROM d z),' +
    '(SELECT 0 WHERE 0 UNION ALL SELECT z.v FROM w z) FROM u z ORDER BY v',
    '54|54;87|87');
  CheckRows('Declared columns precede visible rowids in each scope',
    'SELECT (SELECT z.rowid FROM w z),(SELECT z.rowid FROM k z),' +
    '(SELECT z.rowid FROM w z,r z),(SELECT z.rowid FROM (SELECT x FROM w) z)' +
    ' FROM u z ORDER BY v', '7|5|50|5;7|9|50|9');
  CheckRows('Search every outer source with the same alias',
    'SELECT (SELECT z.v FROM w z) FROM w z,u z ORDER BY v', '54;87');

  { resolve.c:845..852,1368..1391,1929..1938 — the only reference to
    u.v is inside a FROM subquery below two expression subqueries. }
  OracleRun(db, 'CREATE TABLE copied(v); INSERT INTO copied ' +
    'SELECT (SELECT (SELECT * FROM (SELECT v))) FROM u z ORDER BY z.v');
  CheckRows('INSERT reads each outer value through both scalar subqueries',
    'SELECT v FROM copied ORDER BY rowid', '54;87');
  OracleRun(db, 'DELETE FROM copied; INSERT INTO copied VALUES(54),(87);' +
    'UPDATE copied SET v=(SELECT (SELECT * FROM (SELECT v+1)))');
  CheckRows('UPDATE reads each target through both scalar subqueries',
    'SELECT v FROM copied ORDER BY rowid', '55;88');
  CheckRows('An outer reference can cross a compound, a CTE or another scalar',
    'SELECT (SELECT (SELECT * FROM (SELECT v UNION ALL SELECT 99))),' +
    '(SELECT (WITH c(n) AS (SELECT v) SELECT n FROM c)),' +
    '(SELECT (SELECT (SELECT * FROM (SELECT v+1 LIMIT 1)))) FROM u ORDER BY v',
    '54|54|55;87|87|88');
  CheckRows('Repeated uses of a correlated CTE get the current outer value',
    'SELECT (SELECT (WITH c(n) AS (SELECT v) SELECT a.n+b.n FROM c a,c b)),' +
    '(SELECT (WITH c(n) AS (SELECT v) SELECT n+(SELECT n FROM c) FROM c))' +
    ' FROM u ORDER BY v', '108|108;174|174');
  CheckRows('A table-valued function argument resolves after expansion',
    'SELECT (SELECT (SELECT * FROM (SELECT value FROM json_each(json_array(v)))))' +
    ' FROM u ORDER BY v', '54;87');
  CheckRows('IN and EXISTS see each outer value through a derived table',
    'SELECT (SELECT 87 IN (SELECT * FROM (SELECT v))),' +
    '(SELECT EXISTS(SELECT * FROM (SELECT v) WHERE v=87)) FROM u ORDER BY v',
    '0|0;1|1');
  CheckRows('The nearest matching column still hides the outer column',
    'SELECT (SELECT (SELECT * FROM (SELECT v FROM d))),' +
    '(SELECT (SELECT * FROM (SELECT v)) FROM (SELECT 42 AS v)),' +
    '(SELECT (SELECT * FROM (SELECT z.v))) FROM u z ORDER BY v',
    '100|42|54;100|42|87');
  { Only the left operand depends on u. Re-running the independent
    right-hand SELECT after inserting row 88 would change 87 to 88. }
  OracleRun(db, 'DELETE FROM copied; INSERT INTO copied(rowid,v) VALUES(87,0);' +
    'INSERT INTO copied SELECT (SELECT v IN (SELECT * FROM ' +
    '(SELECT last_insert_rowid()))) FROM u ORDER BY rowid');
  CheckRows('An independent IN subquery reads last_insert_rowid once',
    'SELECT rowid,v FROM copied WHERE rowid>87 ORDER BY rowid', '88|0;89|1');

  { resolve.c:437..469,761..784 — bare names in an enclosing join must
    observe the same ambiguity and USING rules as local columns. }
  CheckPrepareError('INSERT INTO copied SELECT (SELECT (SELECT value FROM ' +
    'json_each(json_array(v)))) FROM u JOIN d ON u.v<>d.v',
    'ambiguous column name: v');
  CheckPrepareError('SELECT (SELECT (SELECT * FROM (SELECT v))) FROM u,d',
    'ambiguous column name: v');
  OracleRun(db, 'DELETE FROM copied; INSERT INTO copied SELECT ' +
    '(SELECT (SELECT v FROM json_each(''[0]''))) FROM u RIGHT JOIN d USING(v)');
  CheckRows('RIGHT JOIN supplies its unmatched outer value to INSERT',
    'SELECT v FROM copied', '100');
  CheckRows('FULL JOIN merges the outer column at either nesting depth',
    'SELECT (SELECT (SELECT v FROM json_each(''[0]''))),' +
    '(SELECT (SELECT * FROM (SELECT v))) FROM u FULL JOIN d USING(v) ORDER BY v',
    '54|54;87|87;100|100');

  CheckRows('Qualified USING columns share one match',
    'SELECT (SELECT z.v FROM w z) FROM u z JOIN u z USING(v) ORDER BY 1', '54;87');
  CheckRows('FULL JOIN coalesces qualified USING matches',
    'SELECT (SELECT z.v FROM w z) FROM u z FULL JOIN d z USING(v) ORDER BY 1',
    '54;87;100');
  CheckPrepareError('SELECT (SELECT z.v FROM w z) FROM u z,d z',
                    'ambiguous column name: z.v');
  CheckPrepareError('SELECT (SELECT z.rowid FROM w z,w z) FROM u z',
                    'ambiguous column name: z.rowid');
  CheckPrepareError('SELECT (SELECT z.missing FROM w z) FROM u z',
                    'no such column: z.missing');

  OracleRun(db, 'UPDATE u AS z SET v=(SELECT z.v+z.x FROM w AS z)');
  CheckRows('UPDATE resolves qualified source and target per row',
    'SELECT v FROM u ORDER BY rowid', '57;90');
  OracleRun(db, 'UPDATE u AS z SET v=(SELECT * FROM (SELECT z.v+1 FROM w z))');
  CheckRows('UPDATE sees its target through a derived table',
    'SELECT v FROM u ORDER BY rowid', '58;91');

  { A target-only aggregate has no accumulator in UPDATE. Adding an
    inner column makes the aggregate local to the SELECT. }
  OracleRun(db, 'INSERT INTO w VALUES(5)');
  CheckPrepareError('UPDATE u AS z SET v=(SELECT sum(z.v) FROM w AS z)',
                    'misuse of aggregate: sum()');
  CheckPrepareError('UPDATE u AS z SET v=(SELECT sum((SELECT z.v FROM w z)) FROM w AS z)',
                    'misuse of aggregate: sum()');
  CheckPrepareError('UPDATE u AS z SET v=(SELECT (SELECT sum(z.v) FROM w AS z) FROM d q)',
                    'misuse of aggregate: sum()');
  CheckRows('A different qualifier at an intervening level cannot own the aggregate',
    'SELECT (SELECT (SELECT sum(z.v) FROM w z) FROM d q) FROM u z', '149');
  CheckRows('Failed aggregate UPDATE leaves both rows unchanged',
    'SELECT v FROM u ORDER BY rowid', '58;91');
  OracleRun(db, 'UPDATE u AS z SET v=(SELECT sum(z.v+z.x) FROM w AS z)');
  CheckRows('Local aggregate reads the target row on each iteration',
    'SELECT v FROM u ORDER BY rowid', '124;190');

  { 9.4.divbug.74.b — FROM and WITH must inherit the UPSERT context,
    including correlation to the proposed row through nested SELECTs. }
  OracleRun(db, 'CREATE TABLE dst(k INT PRIMARY KEY,v); INSERT INTO dst VALUES(1,1),(2,2);' +
    'INSERT INTO dst VALUES(1,42),(2,99) ON CONFLICT(k) DO UPDATE ' +
    'SET v=(SELECT * FROM (SELECT excluded.v))');
  CheckRows('Derived table reads each proposed row',
    'SELECT * FROM dst ORDER BY k', '1|42;2|99');
  OracleRun(db, 'INSERT INTO dst VALUES(1,10),(2,20) ON CONFLICT(k) DO UPDATE ' +
    'SET v=(WITH c AS (SELECT dst.v+excluded.v AS n) SELECT n FROM c) ' +
    'WHERE (SELECT * FROM (SELECT excluded.v>10))');
  CheckRows('CTE and WHERE share the UPSERT context',
    'SELECT * FROM dst ORDER BY k', '1|42;2|119');
  OracleRun(db, 'INSERT INTO dst VALUES(1,10),(2,20) ON CONFLICT(k) DO UPDATE ' +
    'SET v=(SELECT (SELECT excluded.v FROM w AS excluded) FROM d AS excluded)');
  CheckRows('Nearer matching alias hides the proposed row',
    'SELECT * FROM dst ORDER BY k', '1|100;2|100');
  CheckPrepareError('INSERT INTO dst VALUES(1,42) ON CONFLICT(k) DO UPDATE ' +
    'SET v=(SELECT * FROM (SELECT excluded.missing))', 'no such column: excluded.missing');
  CheckPrepareError('INSERT INTO dst VALUES(1,42) ON CONFLICT(k) DO UPDATE ' +
    'SET v=(SELECT * FROM (SELECT 1 LIMIT excluded.k))', 'no such column: excluded.k');

  { 9.4.divbug.74.d — the alias a refers to dst in SET and d in WHERE.
    Only the first a.v tracks dst.v. Both aliases survive a table rename. }
  OracleRun(db, 'UPDATE dst SET v=10*k; CREATE TABLE src(id,y);' +
    'CREATE TRIGGER tr AFTER INSERT ON src BEGIN INSERT INTO dst ' +
    'VALUES(new.id,new.y) ON CONFLICT(k) DO UPDATE ' +
    'SET v=(SELECT a.v FROM dst AS a WHERE a.k=new.y) ' +
    'WHERE (SELECT dst.v < a.v FROM dst,d AS a WHERE dst.k=new.id); END;' +
    'ALTER TABLE dst RENAME COLUMN v TO "new v";');
  OracleCheckScalar(db, 'SELECT sql FROM sqlite_schema WHERE name=''tr''',
    'CREATE TRIGGER tr AFTER INSERT ON src BEGIN INSERT INTO dst ' +
    'VALUES(new.id,new.y) ON CONFLICT(k) DO UPDATE ' +
    'SET "new v"=(SELECT a."new v" FROM dst AS a WHERE a.k=new.y) ' +
    'WHERE (SELECT dst."new v" < a.v FROM dst,d AS a WHERE dst.k=new.id); END',
    'RENAME COLUMN updates qualified references to dst in the stored trigger');
  OracleRun(db, 'INSERT INTO src VALUES(1,2)');
  CheckRows('Trigger copies the selected value after RENAME COLUMN',
    'SELECT * FROM dst ORDER BY k', '1|20;2|20');
  OracleRun(db, 'ALTER TABLE dst RENAME TO target');
  OracleCheckScalar(db, 'SELECT sql FROM sqlite_schema WHERE name=''tr''',
    'CREATE TRIGGER tr AFTER INSERT ON src BEGIN INSERT INTO "target" ' +
    'VALUES(new.id,new.y) ON CONFLICT(k) DO UPDATE ' +
    'SET "new v"=(SELECT a."new v" FROM "target" AS a WHERE a.k=new.y) ' +
    'WHERE (SELECT "target"."new v" < a.v FROM "target",d AS a WHERE "target".k=new.id); END',
    'RENAME TABLE preserves aliases in the stored trigger');
  OracleRun(db, 'UPDATE target SET "new v"=96 WHERE k=2; INSERT INTO src VALUES(1,2)');
  CheckRows('Trigger copies the selected value after RENAME TABLE',
    'SELECT * FROM target ORDER BY k', '1|96;2|96');

  { returning1.test 20.1–3, reduced to three rows. The aggregate reads
    the surviving rows and t1.a in the aliased query reads the deleted row. }
  OracleRun(db, 'CREATE TABLE t1(a INTEGER PRIMARY KEY, b INT);' +
                'INSERT INTO t1 VALUES(1,10),(2,20),(3,30); BEGIN;');
  CheckRows('DELETE reads the remaining rows',
    'DELETE FROM t1 RETURNING a,(SELECT min(a) FROM t1),' +
    '(SELECT max(a) FROM t1),(SELECT avg(a) FROM t1),(SELECT count(*) FROM t1)',
    '1|2|3|2.5|2;2|3|3|3.0|1;3|NULL|NULL|NULL|0');
  OracleRun(db, 'ROLLBACK; BEGIN;');
  CheckRows('DELETE distinguishes local alias and outer row',
    'DELETE FROM t1 RETURNING a,(SELECT min(t2.a)+t1.a*100 FROM t1 AS t2)',
    '1|102;2|203;3|NULL');
  OracleRun(db, 'ROLLBACK;');
  CheckRows('UPDATE distinguishes local and outer rowids',
    'UPDATE t1 SET b=b+1 RETURNING a,(SELECT max(b) FROM t1),' +
    '(SELECT min(rowid) FROM t1),(SELECT rowid)',
    '1|30|1|1;2|30|1|2;3|31|1|3');
  CheckRows('INSERT reads each new table total',
    'INSERT INTO t1 VALUES(4,40),(5,50) RETURNING a,(SELECT sum(a) FROM t1)',
    '4|10;5|15');

  { returning1.test 5.5 and 8.4 with more than one modified row. }
  OracleRun(db, 'CREATE TABLE t2(x,y); INSERT INTO t2 VALUES(1,111),(2,222);');
  CheckRows('UPDATE re-evaluates references through SELECT and WITH',
    'UPDATE t1 SET b=b+1 WHERE a<=2 RETURNING a,(SELECT b FROM t2),' +
    '(SELECT y FROM t2 WHERE t2.x=t1.a),(WITH u AS (SELECT b) SELECT * FROM u)',
    '1|12|111|12;2|22|222|22');
  CheckRows('A local OLD alias is an ordinary source',
    'UPDATE t1 SET b=b+1 WHERE a<=2 RETURNING a,(SELECT min(old.a) FROM t1 AS old)',
    '1|1;2|1');

  CheckRows('DELETE resolves the inner alias and modified row separately',
    'DELETE FROM t1 WHERE a<=2 RETURNING a,(SELECT y FROM t2 AS t1 WHERE t1.x=t1.a)',
    '1|111;2|222');

  { returning1.test 21.0–1. Roll back the writable-schema probes. }
  OracleRun(db, 'PRAGMA writable_schema=ON; BEGIN;');
  CheckRows('Main schema target',
    'INSERT INTO sqlite_schema DEFAULT VALUES RETURNING sqlite_schema.name', 'NULL');
  CheckRows('Temporary schema target',
    'INSERT INTO sqlite_temp_schema DEFAULT VALUES RETURNING sqlite_temp_schema.name', 'NULL');
  OracleRun(db, 'ROLLBACK; PRAGMA writable_schema=OFF;');

  { where.c:6377..6427,7079 — only single-row lookups imply DISTINCT.
    Each correlated scan must deduplicate values before applying LIMIT. }
  OracleRun(db, 'CREATE TABLE readings(k INTEGER PRIMARY KEY,y);' +
    'INSERT INTO readings VALUES(1,2),(2,2),(3,4),(4,5),(5,NULL),(6,NULL),(7,4);' +
    'CREATE TABLE totals(k INTEGER PRIMARY KEY,v);' +
    'INSERT INTO totals VALUES(1,9),(3,4),(6,2);' +
    'CREATE TABLE audit(k,v); CREATE TRIGGER record_total AFTER UPDATE ON totals ' +
    'BEGIN INSERT INTO audit VALUES(new.k,new.v); END;');
  CheckRows('DISTINCT over an upper bound on the primary key',
    'SELECT DISTINCT y FROM readings WHERE k<=4', '2;4;5');
  CheckRows('A lower bound leaves one NULL and one copy of each value',
    'SELECT DISTINCT y FROM readings WHERE rowid>2', '4;5;NULL');
  CheckRows('OFFSET counts distinct values within a bounded range',
    'SELECT DISTINCT y FROM readings WHERE k BETWEEN 1 AND 6 LIMIT 3 OFFSET 1',
    '4;5;NULL');
  CheckRows('Descending scan keeps the last occurrence of each value',
    'SELECT DISTINCT y FROM readings WHERE k<=7 ORDER BY k DESC', '4;NULL;5;2');
  db^.dbOptFlags := SQLITE_DistinctOpt;
  CheckRows('Descending scan with the DISTINCT optimization disabled',
    'SELECT DISTINCT y FROM readings WHERE k<=7 ORDER BY k DESC', '4;NULL;5;2');
  db^.dbOptFlags := 0;
  CheckRows('DISTINCT with a single primary key lookup',
    'SELECT DISTINCT y FROM readings WHERE k=3', '4');
  CheckRows('DISTINCT over multiple rowid lookups',
    'SELECT DISTINCT y FROM readings WHERE rowid IN (1,2,2,3,5,6)', '2;4;NULL');
  CheckRows('A DISTINCT aggregate ignores duplicates and NULLs in the range',
    'SELECT count(DISTINCT y) FROM readings WHERE k<=6', '3');
  CheckRows('An aggregate reads distinct rows from the subquery',
    'SELECT sum(y) FROM (SELECT DISTINCT y FROM readings WHERE k<=4)', '11');
  CheckRows('UPDATE sums the first three distinct values for each bound',
    'UPDATE totals SET v=(WITH c AS (SELECT DISTINCT y FROM readings ' +
    'WHERE readings.k<=totals.k LIMIT 3) SELECT sum(y) FROM c) RETURNING k,v',
    '1|2;3|6;6|11');
  CheckRows('Stored totals match the correlated results',
    'SELECT k,v FROM totals ORDER BY k', '1|2;3|6;6|11');
  CheckRows('The AFTER UPDATE trigger sees each distinct sum',
    'SELECT k,v FROM audit ORDER BY rowid', '1|2;3|6;6|11');
  OracleRun(db, 'CREATE INDEX readings_y ON readings(y)');
  CheckRows('A secondary index preserves DISTINCT over a rowid list',
    'SELECT DISTINCT y FROM readings WHERE rowid IN (1,2,3,5,6)', '2;4;NULL');

  sqlite3_close(db);
  WriteLn;
  WriteLn(Format('TestUpdateCorrelated: %d PASS / %d FAIL',
                 [gOraclePass, gOracleFail]));
  if gOracleFail > 0 then Halt(1);
end.
