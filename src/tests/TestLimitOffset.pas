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
  TestLimitOffset — runtime gate for the LIMIT/OFFSET execution path.

  EXPLAIN parity for `SELECT a FROM t LIMIT 5 OFFSET 2` was closed in
  commit 2d2a0f3 (Phase 6.10 step 6, OFFSET arm of computeLimitRegisters).
  This test verifies the runtime executes the program correctly — i.e.
  bytecode parity translates to result parity.
}
program TestLimitOffset;

uses
  SysUtils,
  passqlite3types, passqlite3util, passqlite3vdbe,
  passqlite3codegen, passqlite3main,
  TestRowCollectCommon, TestRowJoinCommon;

const
  FailingSource = '(SELECT abs(-9223372036854775808) AS n FROM t LIMIT 2)';
  CountingSource = '(SELECT call_number(a) AS n FROM t LIMIT 2)';
  FilteredSum =
    'SELECT sum(y) FILTER(WHERE (SELECT call_number(a)%2 FROM t WHERE a=q.y)) AS k FROM q ';
  RepeatedAggregate =
    'SELECT (SELECT sum(n) FROM (SELECT call_number(a) AS n FROM t LIMIT 2) ' +
    'WHERE n>=o.a) FROM t o WHERE o.a<=2 ORDER BY o.a';

var
  db: PTsqlite3;
  failures: i32 = 0;
  calls: i32 = 0;
  i: i32;

procedure CallNumber(ctx: Psqlite3_context; argc: i32; argv: PPMem); cdecl;
begin
  Inc(calls);
  sqlite3_result_int(ctx, calls);
end;

procedure ExpectCalls(const label_, sql, want: AnsiString; n: i32);
begin
  calls := 0;
  RjExpect(db, label_, sql, want, failures);
  if calls <> n then
  begin
    WriteLn('FAIL  ', label_, ' expected ', n, ' calls, got ', calls);
    Inc(failures);
  end;
end;

begin
  if sqlite3_open(':memory:', @db) <> SQLITE_OK then begin
    WriteLn('open failed');
    Halt(2);
  end;

  RcRunDdl(db,'CREATE TABLE t(a INTEGER PRIMARY KEY, b)');
  for i := 1 to 10 do
    RcRunDdl(db,'INSERT INTO t VALUES(' + IntToStr(i) + ',' + IntToStr(i*10) + ')');

  RcExpect(db,'LIMIT 5 OFFSET 2', 'SELECT a FROM t LIMIT 5 OFFSET 2', '3,4,5,6,7', failures);
  RcExpect(db,'LIMIT 3',          'SELECT a FROM t LIMIT 3',           '1,2,3', failures);
  RcExpect(db,'LIMIT 3 OFFSET 0', 'SELECT a FROM t LIMIT 3 OFFSET 0',  '1,2,3', failures);
  RcExpect(db,'LIMIT 100',        'SELECT a FROM t LIMIT 100',         '1,2,3,4,5,6,7,8,9,10', failures);
  RcExpect(db,'LIMIT 0',          'SELECT a FROM t LIMIT 0',           '', failures);
  RcExpect(db,'LIMIT 5 OFFSET 8', 'SELECT a FROM t LIMIT 5 OFFSET 8',  '9,10', failures);
  RcExpect(db,'LIMIT 5 OFFSET 20','SELECT a FROM t LIMIT 5 OFFSET 20', '', failures);
  RcExpect(db,'LIMIT -1',         'SELECT a FROM t LIMIT -1',          '1,2,3,4,5,6,7,8,9,10', failures);
  RcExpect(db,'LIMIT -1 OFFSET 7','SELECT a FROM t LIMIT -1 OFFSET 7', '8,9,10', failures);

  { Extend limit.test limit-14.1/14.2 to scalar destinations and skipped
    expressions.  RjExpect distinguishes no rows, NULL and step errors. }
  RjExpect(db, 'OFFSET leaves a no-FROM scalar NULL',
    'SELECT (SELECT 123 LIMIT 1 OFFSET 1)', 'NULL', failures);
  RcExpect(db, 'negative OFFSET keeps a no-FROM scalar',
    'SELECT (SELECT 123 LIMIT 1 OFFSET -1)', '123', failures);
  RjExpect(db, 'OFFSET skips a failing no-FROM expression',
    'SELECT abs(-9223372036854775808) LIMIT 1 OFFSET 1', '', failures);
  RcExpect(db, 'OFFSET skips the first UNION ALL expression',
    'SELECT abs(-9223372036854775808) UNION ALL SELECT 7 LIMIT 1 OFFSET 1',
    '7', failures);
  RjExpect(db, 'DISTINCT evaluates expressions before OFFSET',
    'SELECT DISTINCT abs(-9223372036854775808) LIMIT 1 OFFSET 1',
    '<step-failed rc=' + IntToStr(SQLITE_ERROR) + '>', failures);
  RjExpect(db, 'DISTINCT copies only the surviving scalar',
    'SELECT (SELECT DISTINCT 123 LIMIT 1 OFFSET 0), (SELECT DISTINCT 123 LIMIT 1 OFFSET 1)',
    '123|NULL', failures);

  { A nested LIMIT prevents flattening.  Materialising the middle query
    must stop after the requested number of qualifying rows. }
  RcExpect(db, 'nested UNION ALL row count',
    'SELECT count(*) FROM (SELECT * FROM (SELECT 1 UNION ALL SELECT 2 LIMIT 2) LIMIT 1)',
    '1', failures);
  RcExpect(db, 'empty materialisation',
    'SELECT count(*) FROM (SELECT * FROM (SELECT a FROM t LIMIT 3) LIMIT 0)',
    '0', failures);
  RcExpect(db, 'filter before OFFSET in a materialised join',
    'SELECT a FROM (SELECT a FROM (SELECT a FROM t LIMIT 6) WHERE a>2 LIMIT 2 OFFSET 1), (SELECT 1)',
    '4,5', failures);
  RcRunDdl(db, 'CREATE TABLE x(a)');
  RcRunDdl(db, 'INSERT INTO x SELECT (SELECT CASE WHEN 1 THEN abs(-9223372036854775808) END LIMIT 1 OFFSET 1)');
  RcExpect(db, 'INSERT stores NULL for a skipped scalar', 'SELECT a IS NULL FROM x', '1', failures);
  RcRunDdl(db, 'DELETE FROM x');
  RcRunDdl(db, 'INSERT INTO x SELECT a FROM (SELECT * FROM (SELECT a FROM t LIMIT 3) LIMIT 1), (SELECT 1)');
  RcExpect(db, 'INSERT from a limited join', 'SELECT a FROM x', '1', failures);
  RcRunDdl(db, 'DELETE FROM x');

  { selectB-5.17/5.18 run with "optimization_control db query-flattener
    on".  This disables FROM-subquery coroutines.  INSERT still consumes
    the outer SELECT via Yield and needs an open materialised cursor. }
  db^.dbOptFlags := not SQLITE_QueryFlattener;
  RcRunDdl(db, 'INSERT INTO x SELECT * FROM (SELECT 1 UNION ALL SELECT 2 LIMIT 2) LIMIT 1');
  RcExpect(db, 'INSERT from a materialised UNION ALL', 'SELECT a FROM x', '1', failures);
  RcRunDdl(db, 'INSERT INTO x SELECT a FROM (SELECT a FROM t LIMIT 5) WHERE a>1 ORDER BY a DESC LIMIT 2 OFFSET 1');
  RcExpect(db, 'sorted INSERT with OFFSET', 'SELECT a FROM x ORDER BY rowid', '1,4,3', failures);
  RcExpect(db, 'outer OFFSET after inner OFFSET',
    'SELECT a FROM (SELECT a FROM t LIMIT 4 OFFSET 1) LIMIT -1 OFFSET 2',
    '4,5', failures);
  RcExpect(db, 'OFFSET skips result expression evaluation',
    'SELECT CASE WHEN a=1 THEN abs(-9223372036854775808) ELSE a END ' +
    'FROM (SELECT a FROM t LIMIT 2) LIMIT 1 OFFSET 1',
    '2', failures);
  RcExpect(db, 'scalar subquery with OFFSET',
    'SELECT (SELECT a FROM (SELECT a FROM t LIMIT 5) WHERE a>1 LIMIT 2 OFFSET 1)',
    '3', failures);
  RcExpect(db, 'EXISTS skips all qualifying rows',
    'SELECT EXISTS (SELECT a FROM (SELECT a FROM t LIMIT 5) WHERE a>1 LIMIT 1 OFFSET 4)',
    '0', failures);
  RcExpect(db, 'sorted IN subquery with OFFSET',
    'SELECT a FROM t WHERE a IN (SELECT a FROM (SELECT a FROM t LIMIT 5) WHERE a>1 ORDER BY a DESC LIMIT 2 OFFSET 1) ORDER BY a',
    '3,4', failures);

  { select.c:8089..8128 and where.c:7439..7452.  An overflow in the
    source distinguishes a skipped scan from discarded output rows. }
  RjExpect(db, 'LIMIT 0 skips the fill',
    'SELECT n FROM ' + FailingSource + ' LIMIT 0', '', failures);
  RjExpect(db, 'LIMIT validation precedes the fill',
    'SELECT n FROM ' + FailingSource + ' LIMIT NULL',
    '<step-failed rc=' + IntToStr(SQLITE_MISMATCH) + '>', failures);
  RjExpect(db, 'LIMIT 1 runs the fill',
    'SELECT n FROM ' + FailingSource + ' LIMIT 1',
    '<step-failed rc=' + IntToStr(SQLITE_ERROR) + '>', failures);
  RjExpect(db, 'false WHERE skips the fill in INSERT',
    'INSERT INTO x SELECT n FROM ' + FailingSource + ' WHERE 1=2', '', failures);
  RjExpect(db, 'skipped INSERT leaves the target unchanged',
    'SELECT a FROM x ORDER BY rowid', '1;4;3', failures);
  RjExpect(db, 'scalar and EXISTS skip their fills',
    'SELECT (SELECT n FROM ' + FailingSource + ' LIMIT (SELECT 0)), ' +
    'EXISTS(SELECT n FROM ' + FailingSource + ' WHERE 0)', 'NULL|0', failures);
  RjExpect(db, 'empty outer loop skips the inner fill',
    'SELECT n FROM (SELECT a FROM t LIMIT 0) CROSS JOIN ' + FailingSource, '', failures);
  RjExpect(db, 'aggregate over a skipped scan still returns one row',
    'SELECT sum(n) FROM ' + FailingSource + ' WHERE 0', 'NULL', failures);
  RjExpect(db, 'GROUP BY over a skipped scan returns no rows',
    'SELECT n FROM ' + FailingSource + ' WHERE 1=2 GROUP BY n', '', failures);

  if sqlite3_create_function(db, 'call_number', 1, SQLITE_UTF8, nil,
                             @CallNumber, nil, nil) <> SQLITE_OK then Halt(2);
  RjExpect(db, 'independent fill runs once inside a correlated scalar',
    'SELECT o.a, (SELECT n FROM (SELECT call_number(a) AS n FROM t LIMIT 2) ' +
    'WHERE n>=o.a LIMIT 1) FROM t o WHERE o.a<=2 ORDER BY o.a', '1|1;2|2', failures);
  RjExpect(db, 'correlated fill sees the current outer row',
    'SELECT o.a, (SELECT n FROM (SELECT a+o.a AS n FROM t LIMIT 2) LIMIT 1) ' +
    'FROM t o WHERE o.a<=2 ORDER BY o.a', '1|2;2|3', failures);
  calls := 0;
  RjExpect(db, 'aggregate reuses an independent materialisation',
    RepeatedAggregate, '3;2', failures);
  db^.dbOptFlags := 0;
  calls := 0;
  RjExpect(db, 'aggregate restarts a coroutine for each outer row',
    RepeatedAggregate, '3;7', failures);
  calls := 0;
  RjExpect(db, 'two aggregates share a materialised CTE',
    'WITH c AS MATERIALIZED (SELECT call_number(a) AS n FROM t LIMIT 2) ' +
    'SELECT (SELECT max(n) FROM c), (SELECT min(n) FROM c)', '2|1', failures);

  { A WHERE break must skip every RIGHT/FULL JOIN unmatched-row scan.
    LIMIT 0 can take that branch before any join cursor is open. }
  RcRunDdl(db, 'CREATE TABLE u(z)');
  RcRunDdl(db, 'DELETE FROM x');
  calls := 0;
  RjExpect(db, 'LIMIT 0 skips the right source',
    'SELECT n FROM u RIGHT JOIN ' + CountingSource + ' ON n=z LIMIT 0',
    '', failures);
  RjExpect(db, 'computed LIMIT 0 skips both sides of a FULL JOIN',
    'INSERT INTO x SELECT n FROM ' + CountingSource +
    ' FULL JOIN t ON n=a LIMIT (SELECT 0)', '', failures);
  RjExpect(db, 'false WHERE skips the unmatched CTE rows',
    'WITH c AS MATERIALIZED ' + CountingSource +
    ' SELECT n FROM u FULL JOIN c ON n=z WHERE 0', '', failures);
  RjExpect(db, 'skipped joins made no calls or writes',
    'SELECT call_number(0), (SELECT count(*) FROM x)', '1|0', failures);
  RjExpect(db, 'LIMIT 1 stops after the first unmatched right row',
    'SELECT z,a FROM u RIGHT JOIN t ON z=a LIMIT 1', 'NULL|1', failures);
  RcRunDdl(db, 'INSERT INTO u VALUES(1)');
  RjExpect(db, 'LIMIT 1 stops after the first unmatched left row',
    'SELECT a,z FROM t FULL JOIN u ON z=a+1 LIMIT 1', '1|NULL', failures);
  RjExpect(db, 'LIMIT 1 stops an INSERT after the first match',
    'INSERT INTO x SELECT a FROM u FULL JOIN t ON z=a LIMIT 1', '', failures);
  RjExpect(db, 'no unmatched rows were inserted',
    'SELECT a FROM x', '1', failures);
  RjExpect(db, 'LIMIT 1 exits both RIGHT JOIN scans',
    'SELECT z,l.a,r.a FROM u RIGHT JOIN t l ON z=l.a ' +
    'RIGHT JOIN t r ON l.a=r.a LIMIT 1', '1|1|1', failures);

  RcRunDdl(db, 'CREATE TABLE q(y)');
  RcRunDdl(db, 'INSERT INTO q VALUES(3),(2),(1),(4)');

  { select.c:7857..7867. Count calls and pair each one with the
    yielded value to distinguish source scan order from result order. }
  ExpectCalls('ordered source yields before the function runs',
    'SELECT call_number(y),y FROM (SELECT y FROM q ORDER BY y DESC LIMIT 2)',
    '1|4;2|3', 2);
  ExpectCalls('OFFSET skips calls after sorting',
    'SELECT call_number(y),y FROM (SELECT y FROM q ORDER BY y) LIMIT 1 OFFSET 2',
    '1|3', 1);
  ExpectCalls('scalar result consumes one sorted row',
    'SELECT (SELECT call_number(y)) FROM (SELECT y FROM q ORDER BY y DESC) LIMIT 1',
    '1', 1);
  ExpectCalls('outer ORDER BY supersedes the source order',
    'SELECT call_number(y) FROM (SELECT y FROM q ORDER BY y DESC) ORDER BY y LIMIT 1',
    '3', 3);
  ExpectCalls('a pass-through result stays simple after substituting the CTE',
    'WITH w AS (SELECT call_number(y) FROM (SELECT y FROM q ORDER BY y DESC)) ' +
    'SELECT * FROM w LIMIT 1', '2', 2);

  { select.c:1216..1285,1817. A volatile ORDER BY result must have
    the same value in the output as in the sorter, including in INSERT. }
  ExpectCalls('ordinal key with LIMIT',
    'SELECT call_number(y) FROM q ORDER BY 1 LIMIT 1', '1', 4);
  ExpectCalls('payload on both sides of the key',
    'SELECT y*2, call_number(y) AS k, y FROM q ORDER BY k DESC LIMIT 2 OFFSET 1',
    '2|3|1;4|2|2', 4);
  ExpectCalls('only the referenced result is omitted',
    'SELECT call_number(y) AS k, call_number(y) FROM q ORDER BY k',
    '2|1;4|3;6|5;8|7', 8);
  ExpectCalls('repeated references use the last key field',
    'SELECT call_number(y) AS k FROM q ORDER BY k,k', '2;4;6;8', 8);
  ExpectCalls('LIMIT defers non-key results until the row is accepted',
    'SELECT call_number(y) AS k, call_number(y) FROM q ORDER BY k LIMIT 1',
    '1|2', 5);
  RjExpect(db, 'rejected rows skip failing result expressions',
    'SELECT CASE WHEN y=4 THEN abs(-9223372036854775808) ELSE y END ' +
    'FROM q ORDER BY y LIMIT 1', '1', failures);
  ExpectCalls('DISTINCT supplies the key from the complete row',
    'SELECT DISTINCT call_number(y) AS k,y FROM q ORDER BY k DESC LIMIT 2',
    '4|4;3|1', 4);
  ExpectCalls('scalar reuses its sorted result after OFFSET',
    'SELECT (SELECT call_number(y) AS k FROM q ORDER BY k DESC LIMIT 1 OFFSET 2)',
    '2', 4);
  ExpectCalls('sorted set contains the selected keys',
    'SELECT 3 IN (SELECT call_number(y) AS k FROM q ORDER BY k DESC LIMIT 2)',
    '1', 4);
  { select.c:7625..7643,8151..8188. Even without LIMIT, an IN subquery
    can evaluate a group key and then return a different ORDER BY key. }
  ExpectCalls('IN uses the sorted DISTINCT key',
    'SELECT 2 IN (SELECT DISTINCT call_number(1) AS k ORDER BY k)', '1', 2);
  ExpectCalls('unordered DISTINCT evaluates the result once',
    'SELECT 2 IN (SELECT DISTINCT call_number(1) AS k)', '0', 1);
  ExpectCalls('row-value IN reads both keys after grouping',
    'SELECT (3,4) IN (SELECT DISTINCT call_number(1) AS k,call_number(2) AS j ' +
    'ORDER BY k,j DESC)', '1', 4);
  ExpectCalls('NOT IN uses the last of two sort keys for each group',
    'SELECT 3 NOT IN (SELECT call_number(y) AS k FROM q GROUP BY 1 ORDER BY k,k)',
    '1', 12);
  ExpectCalls('IN evaluates a sort expression outside the result list',
    'SELECT 1 IN (SELECT y FROM q ORDER BY call_number(y))', '1', 4);
  ExpectCalls('materialised rows supply their sort keys',
    'WITH c AS MATERIALIZED (SELECT call_number(y) AS k FROM q ORDER BY k DESC LIMIT 2) ' +
    'SELECT k FROM c', '4;3', 4);
  RcRunDdl(db, 'CREATE TABLE saved(v)');
  RcRunDdl(db, 'CREATE TABLE audit(v)');
  RcRunDdl(db, 'CREATE TRIGGER tr AFTER INSERT ON saved BEGIN INSERT INTO audit VALUES(new.v); END');

  { select.c:8420..8438,8896..8899 and expr.c:7454..7475. The C
    oracle reuses a plain aggregate alias. A FILTER with a subquery
    has separate accumulators for the result, ORDER BY and HAVING.
    Alternating the predicate makes the evaluation order observable. }
  ExpectCalls('plain aggregate alias reuses the result',
    'SELECT sum(call_number(y)) AS k FROM q ORDER BY k', '10', 4);
  ExpectCalls('ORDER BY aggregate prevents the min shortcut',
    'SELECT min(a) FROM t ORDER BY sum(call_number(a))+call_number(0)', '1', 10);
  ExpectCalls('LIMIT 0 skips the single count row',
    'SELECT count(*) FROM q ORDER BY count(*)+call_number(0) LIMIT 0', '', 0);
  ExpectCalls('LIMIT 0 skips the ORDER BY steps',
    'SELECT count(*) FROM q ORDER BY sum(call_number(y)) LIMIT 0', '', 0);
  RjExpect(db, 'overflow in an ORDER BY aggregate aborts INSERT',
    'INSERT INTO saved SELECT sum(y) FROM q ORDER BY sum(abs(-9223372036854775808))',
    '<step-failed rc=' + IntToStr(SQLITE_ERROR) + '>', failures);
  ExpectCalls('ORDER BY evaluates its copy of a filtered aggregate',
    'INSERT INTO saved ' + FilteredSum + 'ORDER BY k RETURNING v', '10', 8);
  ExpectCalls('grouped ORDER BY steps precede HAVING steps',
    'INSERT INTO saved ' + FilteredSum +
    'GROUP BY (y-1)/2 HAVING k>0 ORDER BY k RETURNING v', '1;4', 12);
  RjExpect(db, 'only successful aggregates reach the target',
    'SELECT v FROM saved ORDER BY rowid', '10;1;4', failures);
  RjExpect(db, 'trigger sees each successful aggregate',
    'SELECT v FROM audit ORDER BY rowid', '10;1;4', failures);
  { select.c:1202,1505..1522. The trigger calls the function once
    for the aggregate and once for the group selected by OFFSET. }
  RcRunDdl(db, 'CREATE TRIGGER consume AFTER INSERT ON saved BEGIN ' +
    'SELECT call_number(count(*)) FROM q; ' +
    'SELECT call_number(sum(y)) FROM q GROUP BY y LIMIT 1 OFFSET 1; END');
  ExpectCalls('trigger evaluates discarded aggregate results',
    'INSERT INTO saved VALUES(0)', '', 2);
  RcRunDdl(db, 'DROP TRIGGER consume');
  RcRunDdl(db, 'DELETE FROM saved');
  RcRunDdl(db, 'DELETE FROM audit');

  ExpectCalls('INSERT coroutine yields sorted keys',
    'INSERT INTO saved SELECT call_number(y) AS k FROM q ORDER BY k DESC', '', 4);
  RjExpect(db, 'stored keys', 'SELECT v FROM saved ORDER BY rowid', '4;3;2;1', failures);
  RjExpect(db, 'trigger sees the same keys', 'SELECT v FROM audit ORDER BY rowid',
    '4;3;2;1', failures);
  { select.c:8151..8188,8624..8664,8736. With no FROM, DISTINCT
    becomes GROUP BY but leaves a separate ORDER BY. Its key is the
    returned value, even when the group key is already in a register. }
  ExpectCalls('DISTINCT sorts the group after WHERE',
    'SELECT DISTINCT call_number(1) AS k WHERE call_number(1) ORDER BY 1 LIMIT 1 OFFSET 0',
    '3', 3);
  ExpectCalls('the sort evaluates both keys in order',
    'SELECT DISTINCT call_number(1) AS k,call_number(2) AS j ORDER BY k,j DESC',
    '3|4', 4);
  ExpectCalls('OFFSET skips the sorted group after evaluating its key',
    'SELECT (SELECT DISTINCT call_number(1) AS k ORDER BY k LIMIT 1 OFFSET 1)',
    'NULL', 2);
  ExpectCalls('INSERT and trigger get the ORDER BY value',
    'INSERT INTO saved SELECT DISTINCT call_number(1) AS k WHERE call_number(1) ' +
    'ORDER BY k DESC LIMIT 1 RETURNING v', '3', 3);
  RjExpect(db, 'trigger stored the sorted group',
    'SELECT v FROM audit ORDER BY rowid DESC LIMIT 1', '3', failures);
  ExpectCalls('INSERT matches the sorted IN key without LIMIT',
    'INSERT INTO saved SELECT y FROM q WHERE y IN ' +
    '(SELECT DISTINCT call_number(1) AS k ORDER BY 1) RETURNING v', '2', 2);
  RjExpect(db, 'trigger stored the matching row',
    'SELECT v FROM audit ORDER BY rowid DESC LIMIT 1', '2', failures);
  ExpectCalls('the group sort already orders table results',
    'SELECT DISTINCT call_number(y) AS k FROM q ORDER BY k DESC LIMIT 2',
    '4;3', 4);
  ExpectCalls('grouped LIMIT defers the payload for rejected groups',
    'SELECT call_number(y) AS k,call_number(y) FROM q GROUP BY y ORDER BY k LIMIT 1',
    '1|2', 5);
  ExpectCalls('grouped result supplies the key',
    'SELECT call_number(y) AS k FROM q GROUP BY y ORDER BY k DESC LIMIT 2',
    '4;3', 4);
  ExpectCalls('window result supplies the key',
    'SELECT call_number(y) AS k,row_number() OVER () FROM q ORDER BY k DESC LIMIT 2',
    '4|4;3|3', 4);
  { select.c:1210..1285,1817..1823,8304..8331. The window output
    subroutine sorts the referenced expressions in ORDER BY order. }
  ExpectCalls('window IN evaluates the sort expression before the key',
    'SELECT 2 IN (SELECT call_number(row_number() OVER ()) AS k FROM q ' +
    'WHERE y<3 ORDER BY call_number(3),k)', '1', 4);
  ExpectCalls('window NOT IN uses the last occurrence of the key',
    'SELECT 3 NOT IN (SELECT call_number(row_number() OVER ()) AS k FROM q ' +
    'ORDER BY k,k)', '1', 8);
  ExpectCalls('window IN combines a sort key with its payload after OFFSET',
    'SELECT (6,1) IN (SELECT call_number(row_number() OVER ()) AS k,y FROM q ' +
    'ORDER BY k DESC,k LIMIT 1 OFFSET 1)', '1', 8);
  ExpectCalls('window LIMIT skips the payload for rejected rows',
    'SELECT call_number(row_number() OVER ()) AS k,call_number(y) FROM q ' +
    'ORDER BY k LIMIT 1', '1|2', 5);
  ExpectCalls('window DISTINCT preserves the complete row',
    'SELECT DISTINCT call_number(row_number() OVER ()) AS k FROM q ORDER BY k,k',
    '1;2;3;4', 4);

  { window.c:2784..2990, select.c:8043..8062,8315..8331. For this
    frame the input yields one row ahead of the output subroutine. }
  ExpectCalls('window input and output interleave',
    'INSERT INTO saved SELECT call_number(row_number() OVER ()) FROM q ' +
    'WHERE call_number(y)>0 LIMIT 2 RETURNING v', '3;5', 5);
  RjExpect(db, 'trigger sees the interleaved results',
    'SELECT v FROM audit ORDER BY rowid DESC LIMIT 2', '5;3', failures);
  ExpectCalls('EXISTS skips the window result expression',
    'SELECT EXISTS(SELECT call_number(row_number() OVER ()) FROM q ' +
    'WHERE call_number(y)>0)', '1', 2);
  RcRunDdl(db, 'CREATE TRIGGER consume AFTER INSERT ON saved BEGIN ' +
    'SELECT call_number(row_number() OVER ()) FROM q WHERE call_number(y)>0 LIMIT 2; END');
  ExpectCalls('trigger SELECT discards values after evaluation',
    'INSERT INTO saved VALUES(0)', '', 5);
  RcRunDdl(db, 'DROP TRIGGER consume');
  db^.dbOptFlags := SQLITE_Coroutines;
  ExpectCalls('disabled coroutines materialise the window input',
    'SELECT call_number(row_number() OVER ()) FROM q WHERE call_number(y)>0 LIMIT 2',
    '5;6', 6);
  ExpectCalls('LIMIT 0 skips even a materialised window input',
    'SELECT row_number() OVER () FROM q WHERE call_number(y)>0 ORDER BY y LIMIT 0',
    '', 0);
  db^.dbOptFlags := 0;

  ExpectCalls('VALUES coroutine supplies the key',
    'SELECT call_number(column1) AS k FROM (VALUES(3),(2),(1),(4)) ORDER BY k DESC LIMIT 2',
    '4;3', 4);
  RcRunDdl(db, 'CREATE INDEX qy ON q(y)');
  ExpectCalls('an ordered index scan evaluates only the returned rows',
    'SELECT call_number(y),y FROM q ORDER BY 2 LIMIT 2 OFFSET 1',
    '1|2;2|3', 2);

  { expr.c:3911..3926, select.c:1172,1299,1429..1434. DISTINCT stages
    each candidate separately, including after a rewrite to GROUP BY. }
  RcRunDdl(db, 'CREATE TABLE s(y)');
  RcRunDdl(db, 'INSERT INTO s VALUES(1),(2),(2),(NULL),(NULL),(3)');
  RjExpect(db, 'ordered IN and NOT IN handle duplicates and NULL',
    'SELECT 2 IN (SELECT DISTINCT y FROM s ORDER BY 1), ' +
    '4 NOT IN (SELECT y FROM s ORDER BY y DESC)', '1|NULL', failures);
  RjExpect(db, 'ordered aggregate keys include NULL and the sum of both twos',
    'SELECT 2 IN (SELECT sum(y) FROM s GROUP BY y ORDER BY 1), ' +
    '4 NOT IN (SELECT sum(y) FROM s GROUP BY y ORDER BY 1)', 'NULL|0', failures);
  RjExpect(db, 'window sort supplies the limited IN set',
    'SELECT y FROM q WHERE y IN (SELECT row_number() OVER () FROM s ' +
    'ORDER BY 1 DESC LIMIT 3) ORDER BY y', '4', failures);
  RjExpect(db, 'scalar DISTINCT rewritten to GROUP BY',
    'SELECT (SELECT DISTINCT y FROM s WHERE y<=2 ORDER BY y DESC LIMIT 1 OFFSET 1)',
    '1', failures);
  RjExpect(db, 'duplicates consume no OFFSET',
    'SELECT (SELECT DISTINCT y FROM s WHERE y IS NOT NULL LIMIT (SELECT 2) OFFSET 2)',
    '3', failures);
  RjExpect(db, 'DISTINCT after grouping counts only different results',
    'SELECT (SELECT DISTINCT count(*) FROM s GROUP BY y LIMIT 1 OFFSET 1)',
    '1', failures);
  ExpectCalls('DISTINCT evaluates candidates before OFFSET',
    'SELECT (SELECT DISTINCT call_number(y) FROM s LIMIT 1 OFFSET 1)', '2', 2);
  ExpectCalls('plain GROUP BY skips expressions after HAVING',
    'SELECT (SELECT call_number(y) FROM s GROUP BY y HAVING count(*)=1 LIMIT 1 OFFSET 1)',
    '1', 1);
  ExpectCalls('no surviving group leaves the scalar NULL',
    'SELECT (SELECT call_number(max(y)) FROM s GROUP BY y LIMIT 1 OFFSET 99)',
    'NULL', 0);
  RjExpect(db, 'a skipped group cannot raise an overflow',
    'SELECT (SELECT CASE WHEN y IS NULL THEN abs(-9223372036854775808) ELSE y END ' +
    'FROM s GROUP BY y LIMIT 1 OFFSET 1)', '1', failures);
  ExpectCalls('secondary sort uses the alias and clears skipped candidates',
    'SELECT (SELECT call_number(y) AS k FROM s GROUP BY y ORDER BY k DESC LIMIT 1 OFFSET 99)',
    'NULL', 4);
  RjExpect(db, 'window DISTINCT returns only a surviving row',
    'SELECT (SELECT DISTINCT rank() OVER (ORDER BY y) FROM s LIMIT 1 OFFSET 1), ' +
    '(SELECT DISTINCT rank() OVER (ORDER BY y) FROM s ORDER BY 1 DESC LIMIT 1 OFFSET 1)',
    '3|4', failures);
  ExpectCalls('window OFFSET skips the result expression',
    'SELECT (SELECT call_number(row_number() OVER ()) FROM s LIMIT 1 OFFSET 99)',
    'NULL', 0);

  { An ordered DISTINCT scan must count a leading NULL exactly once.
    The cleared previous-row register is different from any data NULL. }
  RcRunDdl(db, 'CREATE INDEX sy ON s(y)');
  RjExpect(db, 'ordered DISTINCT keeps the first NULL',
    'SELECT DISTINCT y FROM s INDEXED BY sy', 'NULL;1;2;3', failures);
  RjExpect(db, 'ordered DISTINCT counts one NULL before OFFSET',
    'SELECT (SELECT DISTINCT y FROM s INDEXED BY sy LIMIT 1 OFFSET 1)', '1', failures);
  RjExpect(db, 'indexed GROUP BY cannot leak the last row',
    'SELECT (SELECT y FROM s GROUP BY y LIMIT 1 OFFSET 99)', 'NULL', failures);
  RcRunDdl(db, 'DELETE FROM saved');
  RcRunDdl(db, 'DELETE FROM audit');
  RjExpect(db, 'correlated DISTINCT returns a value then missing rows',
    'INSERT INTO saved SELECT (SELECT DISTINCT y FROM s WHERE y>=o.a ' +
    'ORDER BY y LIMIT 1 OFFSET 1) FROM t o WHERE o.a<=4 ORDER BY o.a RETURNING v',
    '2;3;NULL;NULL', failures);
  RjExpect(db, 'correlated GROUP BY resets the scalar for each row',
    'INSERT INTO saved SELECT (SELECT sum(y) FROM s WHERE y>=o.a ' +
    'GROUP BY y LIMIT 1 OFFSET 1) FROM t o WHERE o.a<=4 ORDER BY o.a RETURNING v',
    '4;3;NULL;NULL', failures);
  RjExpect(db, 'INSERT stores the surviving scalars',
    'SELECT v FROM saved ORDER BY rowid', '2;3;NULL;NULL;4;3;NULL;NULL', failures);
  RjExpect(db, 'trigger sees each scalar including NULL',
    'SELECT v FROM audit ORDER BY rowid', '2;3;NULL;NULL;4;3;NULL;NULL', failures);
  RcRunDdl(db, 'CREATE TABLE pair(a,b)');
  RcRunDdl(db, 'INSERT INTO pair VALUES(0,0)');
  RjExpect(db, 'UPDATE copies both DISTINCT columns',
    'UPDATE pair SET (a,b)=(SELECT DISTINCT y,y*10 FROM s WHERE y IS NOT NULL ' +
    'LIMIT 1 OFFSET 1) RETURNING a,b', '2|20', failures);
  RjExpect(db, 'UPDATE clears both columns when the sort has no survivor',
    'UPDATE pair SET (a,b)=(SELECT y,y*10 FROM s GROUP BY y ORDER BY 2 DESC ' +
    'LIMIT 1 OFFSET 99) RETURNING a,b', 'NULL|NULL', failures);
  RjExpect(db, 'moving a text result to the sorter leaves NULL behind',
    'UPDATE pair SET (a,b)=(SELECT DISTINCT y,quote(y) FROM s NOT INDEXED ' +
    'ORDER BY 1 LIMIT 1 OFFSET 99) RETURNING a,b', 'NULL|NULL', failures);
  RcRunDdl(db, 'INSERT INTO pair VALUES(NULL,NULL),(1,2)');
  RcRunDdl(db, 'CREATE INDEX pair_ab ON pair(a,b)');
  RjExpect(db, 'ordered DISTINCT keeps one all-NULL pair',
    'SELECT DISTINCT a,b FROM pair INDEXED BY pair_ab', 'NULL|NULL;1|2', failures);

  { select.c:7257..7288,8043..8062.  Count source evaluations as well
    as rows.  Each of these LIMITs can stop after the first yield. }
  ExpectCalls('DISTINCT stops its source at LIMIT',
    'SELECT DISTINCT n FROM ' + CountingSource + ' LIMIT 1', '1', 1);
  ExpectCalls('CROSS JOIN offset stays on the first source row',
    'SELECT n FROM ' + CountingSource + ' CROSS JOIN t LIMIT 1 OFFSET 1', '1', 1);
  ExpectCalls('LEFT JOIN stops at a computed LIMIT',
    'SELECT n FROM ' + CountingSource + ' LEFT JOIN u ON n=z LIMIT (SELECT 1)', '1', 1);
  ExpectCalls('a later INNER JOIN source can drive the scan',
    'SELECT n FROM u JOIN ' + CountingSource + ' ON n=z LIMIT 1', '1', 1);
  RcRunDdl(db, 'CREATE TABLE empty(z)');
  ExpectCalls('empty inner table ends the join',
    'SELECT n FROM ' + CountingSource + ' JOIN empty ON n=z LIMIT 1', '', 1);
  ExpectCalls('a single-use CTE yields one row',
    'WITH c AS ' + CountingSource + ' SELECT DISTINCT n FROM c LIMIT 1', '1', 1);
  ExpectCalls('a correlated coroutine restarts on each outer row',
    'SELECT o.a,(SELECT DISTINCT n FROM (SELECT o.a+call_number(a) AS n FROM t LIMIT 2) ' +
    'LIMIT 1) FROM t o WHERE o.a<=2 ORDER BY o.a', '1|2;2|4', 2);

  { The same source must be materialised when ineligible. }
  db^.dbOptFlags := SQLITE_Coroutines;
  ExpectCalls('disabled coroutines fill before DISTINCT',
    'SELECT DISTINCT n FROM ' + CountingSource + ' LIMIT 1', '1', 2);
  db^.dbOptFlags := 0;
  ExpectCalls('right side of CROSS JOIN',
    'SELECT n FROM u CROSS JOIN ' + CountingSource + ' LIMIT 1', '1', 2);
  ExpectCalls('right side of LEFT JOIN',
    'SELECT n FROM u LEFT JOIN ' + CountingSource + ' ON n=z LIMIT 1', '1', 2);
  ExpectCalls('left side of RIGHT JOIN',
    'SELECT n FROM ' + CountingSource + ' RIGHT JOIN u ON n=z LIMIT 1', '1', 2);
  ExpectCalls('left side of FULL JOIN',
    'SELECT n FROM ' + CountingSource + ' FULL JOIN u ON n=z LIMIT 1', '1', 2);
  ExpectCalls('explicit materialisation',
    'WITH c AS MATERIALIZED ' + CountingSource + ' SELECT DISTINCT n FROM c LIMIT 1', '1', 2);
  ExpectCalls('self-join shares a NOT MATERIALIZED CTE',
    'WITH c AS NOT MATERIALIZED ' + CountingSource +
    ' SELECT l.n,r.n FROM c l,c r LIMIT 1', '1|1', 2);
  RcRunDdl(db, 'CREATE VIEW counted AS SELECT call_number(a) AS n FROM t LIMIT 2');
  ExpectCalls('self-join with an unused column on the second view',
    'SELECT l.n FROM counted l,counted r LIMIT 1', '1', 2);
  ExpectCalls('UPDATE FROM reads its materialised source',
    'UPDATE x SET a=n FROM ' + CountingSource + ' WHERE a=n RETURNING a', '1', 2);

  { A join may build an index from the coroutine or restart the source
    for each outer row.  The estimates for GROUP BY and UNION ALL matter. }
  ExpectCalls('automatic index consumes all groups',
    'SELECT n FROM (SELECT call_number(a) AS n FROM t GROUP BY a) JOIN u ON n=z LIMIT 1',
    '1', 10);
  ExpectCalls('a smaller group LIMIT avoids the index',
    'SELECT n FROM (SELECT call_number(a) AS n FROM t GROUP BY a LIMIT 2) ' +
    'JOIN u ON n=z LIMIT 1', '1', 1);
  ExpectCalls('UNION ALL restarts for both outer rows',
    'SELECT n FROM (SELECT call_number(a) AS n FROM t UNION ALL SELECT 0 LIMIT 3) ' +
    'JOIN (SELECT a AS x FROM t LIMIT 2) ON n=x', '1', 6);
  ExpectCalls('DISTINCT source also tests the pushed predicate',
    'SELECT n FROM (SELECT DISTINCT call_number(a) AS n FROM t) WHERE n>0 LIMIT 1', '2', 2);

  RcRunDdl(db, 'DELETE FROM saved');
  RcRunDdl(db, 'DELETE FROM audit');
  RjExpect(db, 'an unused second row cannot abort a DISTINCT insert',
    'INSERT INTO saved SELECT DISTINCT n FROM (SELECT CASE WHEN a=1 THEN a ELSE ' +
    'abs(-9223372036854775808) END AS n FROM t LIMIT 2) LIMIT 1 RETURNING v', '1', failures);
  ExpectCalls('limited join feeds the INSERT coroutine',
    'INSERT INTO saved SELECT n FROM ' + CountingSource +
    ' LEFT JOIN u ON n=z LIMIT 1 RETURNING v', '1', 1);
  RjExpect(db, 'both limited inserts succeed', 'SELECT v FROM saved ORDER BY rowid',
    '1;1', failures);
  RjExpect(db, 'trigger sees both inserts', 'SELECT v FROM audit ORDER BY rowid',
    '1;1', failures);

  { select.c:789..865,1718..1761. The first row of the next block
    exposes the boundary. LIMIT must stop before the third block. }
  RcRunDdl(db, 'CREATE TABLE blocks(k INT,v)');
  RcRunDdl(db, 'INSERT INTO blocks VALUES(2,202),(4,-9223372036854775808),(3,303),(2,201)');
  RcRunDdl(db, 'CREATE INDEX bk ON blocks(k)');
  RcRunDdl(db, 'DELETE FROM saved');
  RcRunDdl(db, 'DELETE FROM audit');
  RjExpect(db, 'index prefix stops the INSERT before overflow',
    'INSERT INTO saved SELECT abs(v) FROM blocks INDEXED BY bk ORDER BY k,v LIMIT 1',
    '', failures);
  RjExpect(db, 'ordered subquery supplies the window partition prefix',
    'INSERT INTO saved SELECT sum(abs(v)) OVER (PARTITION BY k ORDER BY v) ' +
    'FROM (SELECT k,v FROM blocks NOT INDEXED ORDER BY k) LIMIT 1', '', failures);
  RjExpect(db, 'both block sorts insert the first value',
    'SELECT v FROM saved ORDER BY rowid', '201;201', failures);
  RjExpect(db, 'the trigger sees both sorted values',
    'SELECT v FROM audit ORDER BY rowid', '201;201', failures);
  ExpectCalls('the boundary row is evaluated before the OFFSET result',
    'SELECT call_number(v),k,v FROM blocks INDEXED BY bk ORDER BY k,v LIMIT 1 OFFSET 1',
    '1|2|202', 3);
  RjExpect(db, 'sorted DISTINCT set stops before overflow',
    'SELECT 201 IN (SELECT DISTINCT abs(v) FROM blocks INDEXED BY bk ORDER BY k,v LIMIT 1)',
    '1', failures);
  RjExpect(db, 'the boundary expression itself may still fail',
    'SELECT abs(v) FROM blocks INDEXED BY bk ORDER BY k,v LIMIT 1 OFFSET 2',
    '<step-failed rc=' + IntToStr(SQLITE_ERROR) + '>', failures);
  RcRunDdl(db, 'CREATE TABLE names(k TEXT COLLATE NOCASE,v)');
  RcRunDdl(db, 'INSERT INTO names VALUES(''A'',2),(''a'',1),(''B'',4),(''b'',3),(NULL,5),(''0'',7)');
  RcRunDdl(db, 'CREATE INDEX nk ON names(k)');
  ExpectCalls('collated prefix groups aliases but preserves their spelling',
    'SELECT k AS x,v AS y,call_number(v) FROM names INDEXED BY nk ' +
    'ORDER BY x DESC NULLS LAST,y DESC LIMIT 2 OFFSET 1', 'b|3|1;A|2|4', 5);

  sqlite3_close(db);

  if failures = 0 then begin
    WriteLn;
    WriteLn('TestLimitOffset: ALL PASS');
    Halt(0);
  end else begin
    WriteLn;
    WriteLn('TestLimitOffset: ', failures, ' failure(s)');
    Halt(1);
  end;
end.
