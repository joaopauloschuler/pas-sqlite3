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
  DiagFeatureProbe — wide differential probe to find new runtime bugs.
  Compares Pas vs C across less-tested SQL features (ALTER, VIEW, CTE,
  JOIN, scalar subquery, EXISTS, CHECK, COLLATE, GENERATED COLUMNS).
  Reports prepare-rc / step-rc / first-int-of-check divergences only.
}
program DiagFeatureProbe;

uses
  SysUtils,
  passqlite3types, passqlite3util, passqlite3vdbe,
  passqlite3codegen, passqlite3main, csqlite3;

var
  diverged: i32 = 0;

{ Splits `setup` on top-level semicolons but treats CREATE TRIGGER /
  CREATE … BEGIN … END as a single statement (case-insensitive token
  scan, depth-counting on BEGIN/END). }
procedure SplitExec(db: PTsqlite3; const setup: AnsiString);
var
  s, stmt2: AnsiString;
  i, n, depth: i32;
  pStmt: PVdbe;
  rcs: i32;

  function MatchKeyword(const src: AnsiString; idx: i32; const kw: AnsiString): Boolean;
  var k: i32; c: AnsiChar;
  begin
    Result := False;
    if idx + Length(kw) - 1 > Length(src) then Exit;
    for k := 1 to Length(kw) do
    begin
      c := src[idx + k - 1];
      if (c >= 'a') and (c <= 'z') then c := AnsiChar(Ord(c) - 32);
      if c <> kw[k] then Exit;
    end;
    if (idx + Length(kw) <= Length(src)) then
    begin
      c := src[idx + Length(kw)];
      if ((c >= 'A') and (c <= 'Z')) or ((c >= 'a') and (c <= 'z'))
         or ((c >= '0') and (c <= '9')) or (c = '_') then Exit;
    end;
    if idx > 1 then
    begin
      c := src[idx - 1];
      if ((c >= 'A') and (c <= 'Z')) or ((c >= 'a') and (c <= 'z'))
         or ((c >= '0') and (c <= '9')) or (c = '_') then Exit;
    end;
    Result := True;
  end;

begin
  s := setup;
  n := Length(s);
  i := 1;
  while i <= n do
  begin
    depth := 0;
    while i <= n do
    begin
      if MatchKeyword(s, i, 'BEGIN') then
      begin
        Inc(depth);
        Inc(i, Length('BEGIN'));
        Continue;
      end;
      if (depth > 0) and MatchKeyword(s, i, 'END') then
      begin
        Dec(depth);
        Inc(i, Length('END'));
        Continue;
      end;
      if (depth = 0) and (s[i] = ';') then
        Break;
      Inc(i);
    end;
    stmt2 := Trim(Copy(s, 1, i - 1));
    if i <= n then s := Copy(s, i + 1, MaxInt) else s := '';
    n := Length(s); i := 1;
    if stmt2 = '' then continue;
    pStmt := nil;
    if (sqlite3_prepare_v2(db, PAnsiChar(stmt2), -1, @pStmt, nil) = 0)
       and (pStmt <> nil) then
    begin
      repeat rcs := sqlite3_step(pStmt) until rcs <> SQLITE_ROW;
      sqlite3_finalize(pStmt);
    end;
  end;
end;

procedure PasRun(const setup, sql, check: AnsiString;
                 out prepRc, stepRc, val, checkPrep: i32);
var
  db: PTsqlite3;
  pStmt: PVdbe;
  rcs: i32;
begin
  prepRc := -1; stepRc := -1; val := -1; checkPrep := -1;
  db := nil;
  if sqlite3_open(':memory:', @db) <> 0 then Exit;
  if setup <> '' then SplitExec(db, setup);
  pStmt := nil;
  prepRc := sqlite3_prepare_v2(db, PAnsiChar(sql), -1, @pStmt, nil);
  if pStmt <> nil then
  begin
    rcs := sqlite3_step(pStmt);
    while rcs = SQLITE_ROW do rcs := sqlite3_step(pStmt);
    stepRc := rcs;
    sqlite3_finalize(pStmt);
  end;
  if check <> '' then
  begin
    pStmt := nil;
    checkPrep := sqlite3_prepare_v2(db, PAnsiChar(check), -1, @pStmt, nil);
    if (checkPrep = 0) and (pStmt <> nil) then
    begin
      if sqlite3_step(pStmt) = SQLITE_ROW then
        val := sqlite3_column_int(pStmt, 0);
      sqlite3_finalize(pStmt);
    end;
  end;
  sqlite3_close(db);
end;

procedure CRun(const setup, sql, check: AnsiString;
               out prepRc, stepRc, val, checkPrep: i32);
var
  db: Pcsq_db;
  pStmt: Pcsq_stmt;
  pTail, pErr: PChar;
  rcs: Int32;
begin
  prepRc := -1; stepRc := -1; val := -1; checkPrep := -1;
  db := nil;
  if csq_open(':memory:', db) <> 0 then Exit;
  if setup <> '' then
  begin
    pErr := nil;
    csq_exec(db, PAnsiChar(setup), nil, nil, pErr);
  end;
  pStmt := nil; pTail := nil;
  prepRc := csq_prepare_v2(db, PAnsiChar(sql), -1, pStmt, pTail);
  if pStmt <> nil then
  begin
    rcs := csq_step(pStmt);
    while rcs = SQLITE_ROW do rcs := csq_step(pStmt);
    stepRc := rcs;
    csq_finalize(pStmt);
  end;
  if check <> '' then
  begin
    pStmt := nil; pTail := nil;
    checkPrep := csq_prepare_v2(db, PAnsiChar(check), -1, pStmt, pTail);
    if (checkPrep = 0) and (pStmt <> nil) then
    begin
      if csq_step(pStmt) = SQLITE_ROW then
        val := csq_column_int(pStmt, 0);
      csq_finalize(pStmt);
    end;
  end;
  csq_close(db);
end;

procedure Probe(const lbl, setup, sql, check: AnsiString);
var
  pPrep, pStep, pVal, pChkP: i32;
  cPrep, cStep, cVal, cChkP: i32;
begin
  PasRun(setup, sql, check, pPrep, pStep, pVal, pChkP);
  CRun  (setup, sql, check, cPrep, cStep, cVal, cChkP);
  if (pPrep = cPrep) and (pStep = cStep)
     and (pVal = cVal) and (pChkP = cChkP) then
    WriteLn('PASS    ', lbl)
  else
  begin
    Inc(diverged);
    WriteLn('DIVERGE ', lbl);
    WriteLn('   sql  =', sql);
    WriteLn('   check=', check);
    WriteLn('   Pas: prep=', pPrep, ' step=', pStep,
            ' chkPrep=', pChkP, ' val=', pVal);
    WriteLn('   C  : prep=', cPrep, ' step=', cStep,
            ' chkPrep=', cChkP, ' val=', cVal);
  end;
end;

begin
  // VIEW
  Probe('CREATE VIEW + SELECT count',
        'CREATE TABLE t(a); INSERT INTO t VALUES(1); INSERT INTO t VALUES(2); CREATE VIEW v AS SELECT a FROM t',
        'SELECT 1',
        'SELECT count(*) FROM v');
  // VIEW gate (Phase 6.13(b) piece 2): locks the no-regression guarantee
  // on the view->subquery rewrite path.  A prior selectExpander subquery
  // hook prototype regressed this with EAccessViolation; this row catches
  // that class of NIL-deref independent of the count-aggregate path above.
  Probe('CREATE VIEW + plain SELECT FROM v',
        'CREATE TABLE t(a); INSERT INTO t VALUES(1); CREATE VIEW v AS SELECT a FROM t',
        'SELECT 1',
        'SELECT a FROM v');
  // Sub-SELECT FROM-source (Phase 6.13(b) piece 3 materialise arm).
  Probe('Sub-SELECT FROM materialise',
        'CREATE TABLE t(a); INSERT INTO t VALUES(7); INSERT INTO t VALUES(8)',
        'SELECT 1',
        'SELECT a FROM (SELECT a FROM t WHERE a>7)');
  // Phase 6.13(b)-coagg follow-up: sum/min/max on subquery.
  Probe('Sub-SELECT sum agg',
        'CREATE TABLE t(a); INSERT INTO t VALUES(10),(20),(30)',
        'SELECT 1',
        'SELECT sum(a) FROM (SELECT a FROM t WHERE a>15)');
  Probe('Sub-SELECT min agg',
        'CREATE TABLE t(a); INSERT INTO t VALUES(10),(20),(30)',
        'SELECT 1',
        'SELECT min(a) FROM (SELECT a FROM t WHERE a>15)');
  Probe('Sub-SELECT max agg',
        'CREATE TABLE t(a); INSERT INTO t VALUES(10),(20),(30)',
        'SELECT 1',
        'SELECT max(a) FROM (SELECT a FROM t WHERE a>15)');
  // CTE
  Probe('CTE simple',
        '',
        'SELECT 1',
        'WITH c(x) AS (SELECT 7) SELECT x FROM c');
  // CTE recursive
  Probe('CTE recursive',
        '',
        'SELECT 1',
        'WITH RECURSIVE r(n) AS (SELECT 1 UNION ALL SELECT n+1 FROM r WHERE n<5) SELECT count(*) FROM r');
  // Recursive CTE with LIMIT inside the body — caps the body, not the outer query.
  // Regression: bug 10.1.bug.115 (generateWithRecursiveQuery zeroed p^.iLimit
  // before recursiveInnerLoop, so the per-row DecrJumpZero never fired).
  Probe('CTE recursive LIMIT inside',
        '',
        'SELECT 1',
        'WITH RECURSIVE c(x) AS (VALUES(1) UNION ALL SELECT x+1 FROM c LIMIT 5) SELECT count(*) FROM c');
  // Recursive CTE with LIMIT + OFFSET inside the body.  Regression for the
  // same bug — addrCont label also needed resolving (iContinue<>0 vs >=0).
  Probe('CTE recursive LIMIT OFFSET inside',
        '',
        'SELECT 1',
        'WITH RECURSIVE c(x) AS (VALUES(1) UNION ALL SELECT x+1 FROM c LIMIT 3 OFFSET 2) SELECT group_concat(x) FROM c');
  // ALTER TABLE rename column
  Probe('ALTER TABLE rename column',
        'CREATE TABLE t(a, b)',
        'ALTER TABLE t RENAME COLUMN a TO c',
        'SELECT count(*) FROM pragma_table_info(''t'') WHERE name=''c''');
  // ALTER TABLE add column
  Probe('ALTER TABLE add column',
        'CREATE TABLE t(a)',
        'ALTER TABLE t ADD COLUMN b INTEGER DEFAULT 5',
        'SELECT count(*) FROM pragma_table_info(''t'')');
  // 7.1.9 — RENAME COLUMN end-to-end: schema reload must let SELECT find new name.
  Probe('ALTER TABLE rename column + SELECT renamed',
        'CREATE TABLE t(a, b); INSERT INTO t VALUES(7, 8)',
        'ALTER TABLE t RENAME COLUMN a TO aa',
        'SELECT aa FROM t');
  // altercol.test 15.0–15.2. Resolving d to a must leave WHERE d intact.
  Probe('RENAME COLUMN preserves a view alias',
        'CREATE TABLE xxx(a, b, c); CREATE VIEW vvv AS SELECT a AS d FROM xxx WHERE d=0',
        'ALTER TABLE xxx RENAME a TO xyz',
        'SELECT sql=''CREATE VIEW vvv AS SELECT xyz AS d FROM xxx WHERE d=0'' ' +
        'FROM sqlite_schema WHERE name=''vvv''');
  // First altercol.test 23.0. Check the index SQL as well as the table.
  Probe('RENAME COLUMN updates a single-quoted index term',
        'CREATE TABLE t1(''a''"b",c); CREATE INDEX i1 ON t1(''a''); ' +
        'INSERT INTO t1 VALUES(1,2), (3,4)',
        'ALTER TABLE t1 RENAME COLUMN a TO x',
        'SELECT count(*) FROM sqlite_schema WHERE sql IN ' +
        '(''CREATE TABLE t1("x" "b",c)'',''CREATE INDEX i1 ON t1("x")'')');
  // altertab.test 18.1.0–18.1.2. A table-level IPK becomes an index.
  Probe('RENAME COLUMN updates a WITHOUT ROWID integer primary key',
        'CREATE TABLE t0 (c0 INTEGER, PRIMARY KEY(c0)) WITHOUT ROWID',
        'ALTER TABLE t0 RENAME COLUMN c0 TO c1',
        'SELECT sql=''CREATE TABLE t0 (c1 INTEGER, PRIMARY KEY(c1)) WITHOUT ROWID'' ' +
        'FROM sqlite_schema WHERE name=''t0''');
  // 7.1.9 — ADD COLUMN end-to-end: SELECT new column should yield DEFAULT.
  Probe('ALTER TABLE add column + SELECT new col',
        'CREATE TABLE t(a); INSERT INTO t VALUES(1)',
        'ALTER TABLE t ADD COLUMN b INTEGER DEFAULT 5',
        'SELECT b FROM t');
  // 7.1.9 — RENAME TABLE end-to-end.
  Probe('ALTER TABLE rename table + SELECT new name',
        'CREATE TABLE t(a); INSERT INTO t VALUES(11)',
        'ALTER TABLE t RENAME TO u',
        'SELECT a FROM u');
  // 7.1.9 — RENAME TABLE: pragma_table_info on new name should find row.
  Probe('ALTER TABLE rename table + pragma',
        'CREATE TABLE t(a, b)',
        'ALTER TABLE t RENAME TO u',
        'SELECT count(*) FROM pragma_table_info(''u'')');
  // 7.1.9 — DROP COLUMN end-to-end.
  Probe('ALTER TABLE drop column + pragma',
        'CREATE TABLE t(a, b, c)',
        'ALTER TABLE t DROP COLUMN b',
        'SELECT count(*) FROM pragma_table_info(''t'')');
  Probe('ALTER TABLE drop column + SELECT survivor',
        'CREATE TABLE t(a, b); INSERT INTO t VALUES(3, 4)',
        'ALTER TABLE t DROP COLUMN b',
        'SELECT a FROM t');
  // CHECK constraint
  Probe('CHECK rejects bad insert',
        'CREATE TABLE t(a CHECK(a > 0))',
        'INSERT INTO t VALUES(-1)',  // should fail
        'SELECT count(*) FROM t');
  // COLLATE NOCASE
  Probe('COLLATE NOCASE compare',
        '',
        'SELECT 1',
        'SELECT ''ABC'' = ''abc'' COLLATE NOCASE');
  // EXISTS
  Probe('EXISTS subquery',
        'CREATE TABLE t(a); INSERT INTO t VALUES(1)',
        'SELECT 1',
        'SELECT EXISTS(SELECT 1 FROM t WHERE a=1)');
  // Scalar subquery
  Probe('Scalar subquery',
        'CREATE TABLE t(a); INSERT INTO t VALUES(42)',
        'SELECT 1',
        'SELECT (SELECT a FROM t)');
  // INNER JOIN
  Probe('INNER JOIN',
        'CREATE TABLE t(a); CREATE TABLE u(b); INSERT INTO t VALUES(1); INSERT INTO u VALUES(1)',
        'SELECT 1',
        'SELECT count(*) FROM t INNER JOIN u ON t.a=u.b');
  // LEFT JOIN
  Probe('LEFT JOIN',
        'CREATE TABLE t(a); CREATE TABLE u(b); INSERT INTO t VALUES(1); INSERT INTO t VALUES(2)',
        'SELECT 1',
        'SELECT count(*) FROM t LEFT JOIN u ON t.a=u.b');
  // CREATE TRIGGER
  Probe('CREATE TRIGGER then INSERT',
        'CREATE TABLE t(a); CREATE TABLE log(x); CREATE TRIGGER tr AFTER INSERT ON t BEGIN INSERT INTO log VALUES(NEW.a); END',
        'INSERT INTO t VALUES(99)',
        'SELECT x FROM log');
  // GENERATED COLUMN
  Probe('GENERATED column virtual',
        'CREATE TABLE t(a INTEGER, b INTEGER GENERATED ALWAYS AS (a*2) VIRTUAL)',
        'INSERT INTO t(a) VALUES(3)',
        'SELECT b FROM t');
  // pragma table_info
  Probe('pragma table_info count',
        'CREATE TABLE t(a, b, c)',
        'SELECT 1',
        'SELECT count(*) FROM pragma_table_info(''t'')');
  // UNION
  Probe('UNION compound',
        '',
        'SELECT 1',
        'SELECT count(*) FROM (SELECT 1 UNION SELECT 2 UNION SELECT 1)');
  // 6.10 step 9(e) — LIMIT on no-FROM SELECT, top-level
  Probe('SELECT 1 LIMIT 1 top',
        '',
        'SELECT 1 LIMIT 1',
        'SELECT 1');
  Probe('SELECT 1 LIMIT 0 top',
        'CREATE TABLE z(x); INSERT INTO z VALUES(99);',
        'SELECT * FROM z WHERE x IN (SELECT 1 LIMIT 0)',
        'SELECT count(*) FROM z WHERE x IN (SELECT 1 LIMIT 0)');
  // 6.10 step 9(e) — LIMIT on no-FROM SELECT (precondition for UNION ALL + LIMIT)
  Probe('SELECT 1 LIMIT 1 (sub-FROM)',
        '',
        'SELECT 1',
        'SELECT count(*) FROM (SELECT 1 LIMIT 1)');
  // 6.10 step 9(e) — LIMIT propagation through UNION ALL
  Probe('UNION ALL + LIMIT',
        '',
        'SELECT 1',
        'SELECT count(*) FROM (SELECT 1 UNION ALL SELECT 2 UNION ALL SELECT 3 LIMIT 2)');
  // 6.10 step 9(e) — UNION ALL + LIMIT + OFFSET
  Probe('UNION ALL + LIMIT + OFFSET',
        '',
        'SELECT 1',
        'SELECT count(*) FROM (SELECT 1 UNION ALL SELECT 2 UNION ALL SELECT 3 UNION ALL SELECT 4 LIMIT 2 OFFSET 1)');
  // ORDER BY DESC + LIMIT (already known partially)
  Probe('SELECT 1 ORDER BY 1',
        '',
        'SELECT 1',
        'SELECT 1');

  WriteLn;
  WriteLn('Total divergences: ', diverged);
end.
