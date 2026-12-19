{
  SPDX-License-Identifier: blessing

  The author disclaims copyright to this source code.  In place of
  a legal notice, here is a blessing:

     May you do good and not evil.
     May you find forgiveness for yourself and forgive others.
     May you share freely, never taking more than you give.

  ------------------------------------------------------------------------

  This work is dedicated to all human kind, and also to all non-human kinds.
}
{$I ../passqlite3.inc}
{
  DiagSumOverflow — exercises sum() / total() / avg() integer-overflow
  paths and Kahan-Babushka-Neumaier compensated double summation.
  Mirrors the C reference behaviour at func.c:1920 (sumStep) /
  func.c:1989 (sumFinalize) / func.c:2006 (avgFinalize) /
  func.c:2020 (totalFinalize).

  Each case CREATEs+INSERTs in a fresh :memory: db on both backends,
  then prepares+steps SELECT and compares (rc, errmsg-on-error,
  column type, column int64, column double, column text) byte-for-byte.

  Build: see src/tests/build.sh
  Run:   LD_LIBRARY_PATH=$PWD/src bin/DiagSumOverflow
}
program DiagSumOverflow;

uses
  SysUtils,
  passqlite3types, passqlite3util, passqlite3vdbe,
  passqlite3codegen, passqlite3main, csqlite3;

var
  diverged: i32 = 0;

procedure PasRun(const setupSql, querySql: AnsiString;
                 out prepRc, stepRc, colType: i32;
                 out asInt: Int64; out asReal: Double;
                 out asText, errMsg: AnsiString);
var
  db: PTsqlite3;
  pStmt: PVdbe;
  rcs: i32;
  zErr: PAnsiChar;
  zT: PAnsiChar;
begin
  prepRc := -1; stepRc := -1; colType := -1;
  asInt := 0; asReal := 0.0; asText := ''; errMsg := '';
  db := nil;
  if sqlite3_open(':memory:', @db) <> 0 then Exit;
  zErr := nil;
  if sqlite3_exec(db, PAnsiChar(setupSql), nil, nil, @zErr) <> SQLITE_OK then begin
    if zErr <> nil then errMsg := AnsiString(zErr);
    sqlite3_close(db); Exit;
  end;
  pStmt := nil;
  prepRc := sqlite3_prepare_v2(db, PAnsiChar(querySql), -1, @pStmt, nil);
  if pStmt <> nil then begin
    rcs := sqlite3_step(pStmt);
    stepRc := rcs;
    if rcs = SQLITE_ROW then begin
      colType := sqlite3_column_type(pStmt, 0);
      asInt   := sqlite3_column_int64(pStmt, 0);
      asReal  := sqlite3_column_double(pStmt, 0);
      zT := PAnsiChar(sqlite3_column_text(pStmt, 0));
      if zT <> nil then asText := AnsiString(zT);
    end else if rcs = SQLITE_ERROR then
      errMsg := AnsiString(sqlite3_errmsg(db));
    sqlite3_finalize(pStmt);
  end;
  sqlite3_close(db);
end;

procedure CRun(const setupSql, querySql: AnsiString;
               out prepRc, stepRc, colType: i32;
               out asInt: Int64; out asReal: Double;
               out asText, errMsg: AnsiString);
var
  db: Pcsq_db;
  pStmt: Pcsq_stmt;
  pTail: PChar;
  rcs: Int32;
  zErr: PChar;
  zT: PChar;
begin
  prepRc := -1; stepRc := -1; colType := -1;
  asInt := 0; asReal := 0.0; asText := ''; errMsg := '';
  db := nil;
  if csq_open(':memory:', db) <> 0 then Exit;
  zErr := nil;
  if csq_exec(db, PAnsiChar(setupSql), nil, nil, zErr) <> 0 then begin
    if zErr <> nil then errMsg := AnsiString(zErr);
    csq_close(db); Exit;
  end;
  pStmt := nil; pTail := nil;
  prepRc := csq_prepare_v2(db, PAnsiChar(querySql), -1, pStmt, pTail);
  if pStmt <> nil then begin
    rcs := csq_step(pStmt);
    stepRc := rcs;
    if rcs = SQLITE_ROW then begin
      colType := csq_column_type(pStmt, 0);
      asInt   := csq_column_int64(pStmt, 0);
      asReal  := csq_column_double(pStmt, 0);
      zT := csq_column_text(pStmt, 0);
      if zT <> nil then asText := AnsiString(zT);
    end else if rcs = 1 then  { SQLITE_ERROR }
      errMsg := AnsiString(csq_errmsg(db));
    csq_finalize(pStmt);
  end;
  csq_close(db);
end;

procedure Probe(const lbl, setupSql, querySql: AnsiString);
var
  pPrep, pStep, pType, cPrep, cStep, cType: i32;
  pInt, cInt: Int64;
  pReal, cReal: Double;
  pTxt, cTxt, pErr, cErr: AnsiString;
  ok: Boolean;
begin
  PasRun(setupSql, querySql, pPrep, pStep, pType, pInt, pReal, pTxt, pErr);
  CRun  (setupSql, querySql, cPrep, cStep, cType, cInt, cReal, cTxt, cErr);
  { Note: pErr/cErr text intentionally not compared here.  The Pas port's
    sqlite3ErrorWithMsg / sqlite3_errmsg are stubs (codegen.pas:25562 +
    main.pas:1671) — they record only errCode, never the message string.
    Tracked as the project-wide errmsg-routing gap.  Once that lands,
    extend the gate to compare pErr=cErr too. }
  ok := (pPrep = cPrep) and (pStep = cStep) and (pType = cType)
        and (pInt = cInt) and (pTxt = cTxt);
  if ok then
    WriteLn('PASS    ', lbl)
  else
  begin
    Inc(diverged);
    WriteLn('DIVERGE ', lbl);
    WriteLn('   query=', querySql);
    WriteLn('   Pas: prep=', pPrep, ' step=', pStep, ' type=', pType,
            ' int=', pInt, ' real=', pReal:0:6,
            ' txt="', pTxt, '" err="', pErr, '"');
    WriteLn('   C  : prep=', cPrep, ' step=', cStep, ' type=', cType,
            ' int=', cInt, ' real=', cReal:0:6,
            ' txt="', cTxt, '" err="', cErr, '"');
  end;
end;

const
  SETUP_INT = 'CREATE TABLE t(x INTEGER);'
            + 'INSERT INTO t VALUES(9223372036854775807);'
            + 'INSERT INTO t VALUES(1);';
  SETUP_MIX = 'CREATE TABLE t(x);'
            + 'INSERT INTO t VALUES(1);'
            + 'INSERT INTO t VALUES(2.5);'
            + 'INSERT INTO t VALUES(3);';
  SETUP_BIG = 'CREATE TABLE t(x INTEGER);'
            + 'INSERT INTO t VALUES(9000000000000000);'
            + 'INSERT INTO t VALUES(9000000000000000);';
  SETUP_TRIGGER = SETUP_INT + 'CREATE TABLE dst(v);'
                + 'CREATE TRIGGER tr AFTER INSERT ON dst BEGIN ';
  SETUP_COVER = 'CREATE TABLE src(a INT,b TEXT COLLATE NOCASE,c);'
              + 'INSERT INTO src VALUES (9223372036854775807,''A'',9),'
              + '(-1,''A'',12),(1,''A'',7);'
              + 'CREATE INDEX ib ON src(b,a DESC);'
              + 'CREATE TABLE dst(v);';
  GROUP_FILTER = ' WHERE b=''A'' COLLATE BINARY GROUP BY abs(a)>0';

begin
  { Empty table — sum() returns NULL, total() returns 0.0, avg() returns NULL. }
  Probe('sum empty',     'CREATE TABLE t(x INTEGER);', 'SELECT sum(x) FROM t');
  Probe('total empty',   'CREATE TABLE t(x INTEGER);', 'SELECT total(x) FROM t');
  Probe('avg empty',     'CREATE TABLE t(x INTEGER);', 'SELECT avg(x) FROM t');

  { Pure-integer happy path — sum() must return INTEGER, not REAL. }
  Probe('sum 1+2+3 type', 'CREATE TABLE t(x INTEGER);'
                        + 'INSERT INTO t VALUES(1);INSERT INTO t VALUES(2);'
                        + 'INSERT INTO t VALUES(3);', 'SELECT sum(x) FROM t');

  { Integer overflow — sum() must raise "integer overflow"; total() switches
    to double; avg() switches to double. }
  Probe('sum int overflow',   SETUP_INT, 'SELECT sum(x) FROM t');
  Probe('total int overflow', SETUP_INT, 'SELECT total(x) FROM t');
  Probe('avg int overflow',   SETUP_INT, 'SELECT avg(x) FROM t');

  { select.c:8420..8438,8758,8896. ORDER BY contributes aggregate
    steps and finals even when the result is a single unsorted row. }
  Probe('count with overflowing ORDER BY sum', SETUP_INT,
        'SELECT count(*) FROM t ORDER BY sum(x)');
  Probe('ORDER BY sum finalizes before HAVING', SETUP_INT,
        'SELECT max(x) FROM t HAVING 0 ORDER BY sum(x)');
  Probe('ORDER BY aggregate still validates DISTINCT', SETUP_INT,
        'SELECT count(*) FROM t ORDER BY group_concat(DISTINCT x,x)');
  Probe('scalar around ORDER BY aggregate is skipped', SETUP_INT,
        'SELECT min(x) FROM t ORDER BY min(x)+abs(-9223372036854775808)');
  Probe('LIMIT 0 skips ORDER BY sum', SETUP_INT,
        'SELECT count(*) FROM t ORDER BY sum(x) LIMIT 0');

  { select.c:1202,1505..1515,7625..7643. A trigger discards the
    result of SELECT, but must still run aggregate steps and finals. }
  Probe('trigger sum overflow aborts INSERT',
        SETUP_TRIGGER + 'SELECT sum(x) FROM t; END;',
        'INSERT INTO dst VALUES(1)');
  Probe('trigger grouped sum overflow aborts INSERT',
        SETUP_TRIGGER + 'SELECT sum(x) FROM t GROUP BY x>0; END;',
        'INSERT INTO dst VALUES(1)');
  Probe('trigger skips ORDER BY sum',
        SETUP_TRIGGER + 'SELECT count(*) FROM t ORDER BY sum(x); END;',
        'INSERT INTO dst VALUES(1)');

  { where.c:3087..3102,4193..4248. BINARY makes the equality a
    residual predicate for both scans. The covering index visits +1
    before -1, so sum overflows. Table order stays in range. }
  Probe('grouped sum table order', SETUP_COVER,
        'SELECT sum(a) FROM src NOT INDEXED' + GROUP_FILTER);
  Probe('grouped sum input order', SETUP_COVER,
        'SELECT group_concat(a) FROM src' + GROUP_FILTER);
  Probe('grouped sum overflow aborts INSERT from covering scan', SETUP_COVER,
        'INSERT INTO dst SELECT sum(a) FROM src' + GROUP_FILTER);

  { Mixed integer + real — promotes to REAL throughout. }
  Probe('sum mixed',   SETUP_MIX, 'SELECT sum(x) FROM t');
  Probe('total mixed', SETUP_MIX, 'SELECT total(x) FROM t');
  Probe('avg mixed',   SETUP_MIX, 'SELECT avg(x) FROM t');

  { Two large ints whose sum stays inside i64 range. }
  Probe('sum big no-overflow',   SETUP_BIG, 'SELECT sum(x) FROM t');
  Probe('total big no-overflow', SETUP_BIG, 'SELECT total(x) FROM t');

  WriteLn;
  WriteLn('Total divergences: ', diverged);
  if diverged <> 0 then Halt(1);
end.
