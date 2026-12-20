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
program TestRegistration;

{
  Phase 8.3 gate — exercise sqlite3_create_function / _create_collation /
  _create_module wiring against an open db.

  These tests verify that registration succeeds, MISUSE is returned for
  bad inputs, and that re-registering replaces the previous entry without
  leaking destructor calls.
}

uses
  SysUtils,
  passqlite3types,
  passqlite3util,
  passqlite3vdbe,
  passqlite3codegen,
  passqlite3main;

var
  gPass, gFail: i32;
  gDestroyCallCount: i32;

procedure Expect(cond: Boolean; const msg: AnsiString);
begin
  if cond then begin Inc(gPass); WriteLn('  PASS ', msg); end
  else        begin Inc(gFail); WriteLn('  FAIL ', msg); end;
end;

procedure ExpectEq(a, b: i32; const msg: AnsiString);
begin
  Expect(a = b, msg + ' (got ' + IntToStr(a) + ', expected ' + IntToStr(b) + ')');
end;

{ Dummy callbacks for registration. }
procedure DummySFunc(ctx: Pointer; n: i32; argv: Pointer); cdecl;
begin
end;

function DummyCollate(p: Pointer; n1: i32; z1: Pointer; n2: i32; z2: Pointer): i32; cdecl;
begin Result := 0; end;

procedure DummyDestroy(p: Pointer); cdecl;
begin Inc(gDestroyCallCount); end;

{ Exercise both sqlite3_context.argc and OP_AggStep.P5 with counts that
  would overflow a signed or unsigned byte. }
procedure LastArg(ctx: Psqlite3_context; argc: i32; argv: PPMem); cdecl;
begin
  if argc > 0 then sqlite3_result_value(ctx, argv[argc-1]);
end;

procedure CountArgsStep(ctx: Psqlite3_context; argc: i32; argv: PPMem); cdecl;
var
  total: Pi32;
begin
  total := sqlite3_aggregate_context(ctx, SizeOf(i32));
  if total <> nil then Inc(total^, argc);
end;

procedure CountArgsFinal(ctx: Psqlite3_context); cdecl;
var
  total: Pi32;
begin
  total := sqlite3_aggregate_context(ctx, 0);
  if total <> nil then sqlite3_result_int(ctx, total^);
end;

procedure TestFunctionArgs(db: PTsqlite3);
const
  counts: array[0..3] of i32 = (33, 128, 256, 1000);
var
  args, sql, label_: AnsiString;
  n, rc: i32;
  stmt: Pointer;

  function Arguments(count: i32; const last: AnsiString): AnsiString;
  var
    i: i32;
  begin
    Result := '';
    for i := 1 to count - 1 do Result := Result + '0,';
    Result := Result + last;
  end;

begin
  ExpectEq(sqlite3_limit(db, SQLITE_LIMIT_FUNCTION_ARG, -1), 1000,
    'default argument limit');
  ExpectEq(sqlite3_create_function(db, 'last_arg', 1001, SQLITE_UTF8, nil,
    @LastArg, nil, nil), SQLITE_MISUSE, 'registration over hard limit');
  ExpectEq(sqlite3_create_function(db, 'count_args', -1, SQLITE_UTF8, nil,
    nil, @CountArgsStep, @CountArgsFinal), SQLITE_OK, 'variadic aggregate');
  ExpectEq(sqlite3_exec(db, 'CREATE TABLE t(x); INSERT INTO t VALUES(7),(9)',
    nil, nil, nil), SQLITE_OK, 'argument fixture');
  for n in counts do begin
    label_ := IntToStr(n) + ' arguments';
    { Registration uses the compile-time maximum even if this connection
      has a lower limit for SQL statements. }
    sqlite3_limit(db, SQLITE_LIMIT_FUNCTION_ARG, n - 1);
    ExpectEq(sqlite3_create_function(db, 'last_arg', n, SQLITE_UTF8, nil,
      @LastArg, nil, nil), SQLITE_OK, 'register ' + label_);
    { A column after 32 constant arguments must still vary per row. }
    args := Arguments(n, 'x');
    sql := 'SELECT sum(last_arg(' + args + ')), count_args(' + args + ') FROM t';
    rc := sqlite3_prepare_v2(db, PAnsiChar(sql), -1, @stmt, nil);
    ExpectEq(rc, SQLITE_ERROR, 'lowered limit rejects ' + label_);
    sqlite3_finalize(stmt);
    ExpectEq(sqlite3_limit(db, SQLITE_LIMIT_FUNCTION_ARG, n), n - 1,
      'raise limit to ' + label_);
    rc := sqlite3_prepare_v2(db, PAnsiChar(sql), -1, @stmt, nil);
    ExpectEq(rc, SQLITE_OK, 'prepare ' + label_);
    if rc = SQLITE_OK then begin
      ExpectEq(sqlite3_step(stmt), SQLITE_ROW, 'execute ' + label_);
      ExpectEq(sqlite3_column_int(stmt, 0), 16, 'scalar ' + label_);
      ExpectEq(sqlite3_column_int(stmt, 1), 2*n, 'aggregate ' + label_);
      sqlite3_finalize(stmt);
    end;
  end;
  sqlite3_limit(db, SQLITE_LIMIT_FUNCTION_ARG, 1001);
  ExpectEq(sqlite3_limit(db, SQLITE_LIMIT_FUNCTION_ARG, -1), 1000,
    'hard argument limit');
  sql := 'SELECT count_args(' + Arguments(1001, '0') + ')';
  rc := sqlite3_prepare_v2(db, PAnsiChar(sql), -1, @stmt, nil);
  ExpectEq(rc, SQLITE_ERROR, '1001 arguments rejected');
  Expect(AnsiString(sqlite3_errmsg(db)) = 'too many arguments on function count_args',
    'over-limit error message');
  sqlite3_finalize(stmt);
end;

var
  auxDeleted: AnsiString;

procedure AuxDestroy(p: Pointer); cdecl;
begin
  auxDeleted := auxDeleted + PAnsiChar(p)^;
end;

{ Argument 0 is constant, argument 1 varies by row. A negative key is
  shared by both calls in the statement, as used by stmtrand and JSON. }
procedure AuxProbe(ctx: Psqlite3_context; argc: i32; argv: PPMem); cdecl;
var
  hits: i32;
begin
  hits := 0;
  if sqlite3_get_auxdata(ctx, 0) <> nil then hits := hits or 1;
  if sqlite3_get_auxdata(ctx, 1) <> nil then hits := hits or 2;
  if sqlite3_get_auxdata(ctx, -10) <> nil then hits := hits or 4
  else sqlite3_set_auxdata(ctx, -10, PAnsiChar('S'), @AuxDestroy);
  sqlite3_set_auxdata(ctx, 1, PAnsiChar('D'), @AuxDestroy);
  sqlite3_set_auxdata(ctx, 0, PAnsiChar('C'), @AuxDestroy);
  if sqlite3_value_int(argv[0]) < 0 then
    sqlite3_result_error(ctx, 'aux error', -1)
  else
    sqlite3_result_int(ctx, hits);
end;

procedure TestAuxData(db: PTsqlite3);
const
  sql = 'WITH q(x) AS (VALUES(7),(9)) SELECT aux_probe(?1,x),aux_probe(2,x) FROM q';
var
  stmt: PVdbe;
  rc: i32;

  procedure CheckRow(first, second: i32; const deleted: AnsiString);
  begin
    ExpectEq(sqlite3_step(stmt), SQLITE_ROW, 'auxdata row');
    ExpectEq(sqlite3_column_int(stmt, 0), first, 'first opcode cache hits');
    ExpectEq(sqlite3_column_int(stmt, 1), second, 'second opcode cache hits');
    Expect(auxDeleted = deleted, 'destructors before row returned: ' + deleted);
    auxDeleted := '';
  end;

begin
  ExpectEq(sqlite3_create_function(db, 'aux_probe', 2, SQLITE_UTF8, nil,
    @AuxProbe, nil, nil), SQLITE_OK, 'register auxdata probe');
  rc := sqlite3_prepare_v2(db, sql, -1, @stmt, nil);
  ExpectEq(rc, SQLITE_OK, 'prepare auxdata probe');
  if rc <> SQLITE_OK then Exit;
  auxDeleted := '';
  ExpectEq(sqlite3_bind_int(stmt, 1, 1), SQLITE_OK, 'bind constant');
  CheckRow(0, 4, 'DD');
  CheckRow(5, 5, 'CDCD');  { Each replacement destroys the old constant. }
  ExpectEq(sqlite3_step(stmt), SQLITE_DONE, 'finish auxdata probe');
  Expect(auxDeleted = 'CCS', 'halt frees both constants and the shared value');
  ExpectEq(sqlite3_reset(stmt), SQLITE_OK, 'reset after DONE');
  auxDeleted := '';
  CheckRow(0, 4, 'DD');
  ExpectEq(sqlite3_reset(stmt), SQLITE_OK, 'reset at ROW');
  Expect(auxDeleted = 'CCS', 'early reset releases remaining auxdata');
  auxDeleted := '';
  ExpectEq(sqlite3_bind_int(stmt, 1, -1), SQLITE_OK, 'bind error case');
  ExpectEq(sqlite3_step(stmt), SQLITE_ERROR, 'auxdata callback error');
  Expect(AnsiString(sqlite3_errmsg(db)) = 'aux error', 'preserve callback error');
  Expect(auxDeleted = 'DCS', 'discard dynamic argument before error halt');
  ExpectEq(sqlite3_reset(stmt), SQLITE_ERROR, 'reset after callback error');
  ExpectEq(sqlite3_finalize(stmt), SQLITE_OK, 'finalize auxdata probe');
  Expect(auxDeleted = 'DCS', 'reset and finalize do not repeat destructors');
end;

{ Record result (upper case), auxdata (lower case) and binding (B)
  destructors separately. The two triggers use distinct tags so an
  aborted subprogram cannot leak one frame and release another twice. }
procedure HaltProbe(ctx: Psqlite3_context; argc: i32; argv: PPMem); cdecl;
begin
  if sqlite3_value_int(argv[0]) = 1 then begin
    sqlite3_set_auxdata(ctx, 0, PAnsiChar('o'), @AuxDestroy);
    sqlite3_result_text(ctx, 'O', -1, @AuxDestroy);
  end else begin
    sqlite3_set_auxdata(ctx, 0, PAnsiChar('i'), @AuxDestroy);
    sqlite3_result_text(ctx, 'I', -1, @AuxDestroy);
  end;
end;

procedure TestHaltDestructors(db: PTsqlite3);
var
  stmt: PVdbe;
  rc: i32;
begin
  ExpectEq(sqlite3_create_function(db, 'halt_probe', 1, SQLITE_UTF8, nil,
    @HaltProbe, nil, nil), SQLITE_OK, 'register halt probe');
  rc := sqlite3_prepare_v2(db, 'SELECT halt_probe(1), ?1', -1, @stmt, nil);
  ExpectEq(rc, SQLITE_OK, 'prepare halt probe');
  if rc <> SQLITE_OK then Exit;
  auxDeleted := '';
  ExpectEq(sqlite3_bind_text(stmt, 1, 'B', -1, @AuxDestroy), SQLITE_OK, 'bind text');
  ExpectEq(sqlite3_step(stmt), SQLITE_ROW, 'halt probe row');
  Expect(sqlite3_stmt_status(stmt, SQLITE_STMTSTATUS_MEMUSED, 1) > 0,
    'measure statement at ROW');
  Expect((auxDeleted = '') and (AnsiString(sqlite3_column_text(stmt, 0)) = 'O'),
    'measurement preserves live results');
  ExpectEq(sqlite3_step(stmt), SQLITE_DONE, 'finish halt probe');
  Expect(auxDeleted = 'Oo', 'DONE releases result then auxdata');
  ExpectEq(sqlite3_reset(stmt), SQLITE_OK, 'reset halted probe');
  ExpectEq(sqlite3Reprepare(stmt), SQLITE_OK, 'reprepare with binding');
  ExpectEq(sqlite3_step(stmt), SQLITE_ROW, 'reprepared probe row');
  Expect((auxDeleted = 'Oo') and (AnsiString(sqlite3_column_text(stmt, 1)) = 'B'),
    'binding survives reset and reprepare');
  ExpectEq(sqlite3_reset(stmt), SQLITE_OK, 'reset live probe');
  Expect(auxDeleted = 'OoOo', 'reset at ROW releases only runtime values');
  ExpectEq(sqlite3_finalize(stmt), SQLITE_OK, 'finalize halt probe');
  Expect(auxDeleted = 'OoOoB', 'finalize releases binding once');

  ExpectEq(sqlite3_exec(db,
    'CREATE TABLE halt_a(x); CREATE TABLE halt_b(x);' +
    'CREATE TRIGGER halt_t AFTER INSERT ON halt_a BEGIN ' +
      'SELECT halt_probe(1); INSERT INTO halt_b VALUES(new.x); END;' +
    'CREATE TRIGGER halt_u AFTER INSERT ON halt_b BEGIN ' +
      'SELECT halt_probe(2); SELECT RAISE(ABORT,''stopped'') WHERE new.x<0; END;',
    nil, nil, nil), SQLITE_OK, 'create nested triggers');
  rc := sqlite3_prepare_v2(db, 'INSERT INTO halt_a VALUES(?1)', -1, @stmt, nil);
  ExpectEq(rc, SQLITE_OK, 'prepare nested triggers');
  if rc <> SQLITE_OK then Exit;
  auxDeleted := '';
  ExpectEq(sqlite3_bind_int(stmt, 1, -1), SQLITE_OK, 'bind abort case');
  ExpectEq(sqlite3_step(stmt), SQLITE_CONSTRAINT, 'abort in inner trigger');
  Expect(AnsiString(sqlite3_errmsg(db)) = 'stopped', 'trigger message survives halt');
  { Abort restores the main program directly. The outer auxdata is
    still saved in the inner frame until its registers are released. }
  Expect(auxDeleted = 'iOIo', 'abort releases both frames and saved auxdata');
  Expect((stmt^.pFrame = nil) and (stmt^.nFrame = 0) and (stmt^.pDelFrame = nil),
    'abort restores main program and drains pending frames');
  ExpectEq(sqlite3_reset(stmt), SQLITE_CONSTRAINT, 'reset after nested abort');
  ExpectEq(sqlite3_bind_int(stmt, 1, 1), SQLITE_OK, 'bind success case');
  ExpectEq(sqlite3_step(stmt), SQLITE_DONE, 'reuse after nested abort');
  Expect(auxDeleted = 'iOIoioOI', 'normal trigger returns release auxdata before results');
  ExpectEq(sqlite3_finalize(stmt), SQLITE_OK, 'finalize nested triggers');
  Expect(auxDeleted = 'iOIoioOI', 'finalize does not repeat frame destructors');
end;

procedure TestLikelihood(db: PTsqlite3);
const
  badProbability = 'second argument to likelihood() must be a constant between 0.0 and 1.0';
var
  stmt: Pointer;
  rc: i32;

  procedure CheckError(const sql, expected: AnsiString; offset: i32);
  begin
    rc := sqlite3_prepare_v2(db, PAnsiChar(sql), -1, @stmt, nil);
    Expect((rc = SQLITE_ERROR) and (AnsiString(sqlite3_errmsg(db)) = expected),
      sql + ' -> ' + expected);
    ExpectEq(sqlite3_error_offset(db), offset, sql + ' error offset');
    sqlite3_finalize(stmt);
  end;

begin
  { altertab.test 21.1–2. A failed trial in a compound ORDER BY discards
    both the function diagnostic and its offset. }
  CheckError('SELECT likelihood(NULL, (d, (SELECT c)))', badProbability, 7);
  CheckError('SELECT NULL INTERSECT SELECT NULL ORDER BY likelihood(NULL, (d, (SELECT c)))',
    '1st ORDER BY term does not match any column in the result set', -1);
  { resolve.c:1130..1149,1306. Check the original probability before an
    alias can become a literal. The first argument still gets a lookup. }
  CheckError('SELECT 0.5 AS p WHERE likelihood(1,p)', badProbability, 22);
  CheckError('SELECT likelihood(missing, invalid)', 'no such column: missing', 18);
  CheckError('SELECT likelihood(abs(0), missing)', 'no such column: missing', 26);
  CheckError('SELECT likelihood((SELECT missing), invalid)', 'no such column: missing', 26);
  CheckError('SELECT likelihood(1, (SELECT x FROM missing))', 'no such table: missing', -1);
  CheckError('SELECT likelihood(1, (WITH q(x) AS (SELECT 1) SELECT x FROM q))', badProbability, 7);
  CheckError('SELECT likelihood((WITH q(x) AS (SELECT 1) SELECT x FROM q), invalid)', badProbability, 7);
  { select.c:5793..5840,6040..6073 — only referenced CTEs and views
    expand before a function error can stop the argument walk. }
  CheckError('SELECT likelihood(1,(WITH v AS (SELECT * FROM absent) SELECT * FROM v))',
    'no such table: absent', -1);
  CheckError('SELECT likelihood(1,(WITH v AS (SELECT * FROM absent) SELECT 1))', badProbability, 7);
  CheckError('WITH v AS (SELECT * FROM absent) SELECT likely(1,(SELECT * FROM v))',
    'no such table: absent', -1);
  CheckError('SELECT likelihood(1,(WITH v AS (SELECT 1 FROM v) SELECT * FROM v))',
    'circular reference: v', -1);
  CheckError('SELECT likelihood(1,(WITH v(x,y) AS (SELECT 1) SELECT * FROM v))',
    'table v has 1 values for 2 columns', -1);
  { 9.4.8.f.1.g. Direct C prepare probes (select.c:6369..6382,
    resolve.c:1306,1917..1953). Expansion checks tables and CTE widths
    before the call, but the literal first argument stops the name walk. }
  ExpectEq(sqlite3_exec(db, 'CREATE TABLE q(x); INSERT INTO q VALUES(22)',
    nil, nil, nil), SQLITE_OK, 'nested argument fixture');
  CheckError('SELECT likelihood(1,(WITH v AS (SELECT missing FROM q) SELECT * FROM v))',
    badProbability, 7);
  CheckError('SELECT likelihood(1,(SELECT * FROM (SELECT missing FROM q)))', badProbability, 7);
  CheckError('SELECT likelihood(1,(SELECT * FROM (SELECT missing FROM q) JOIN absent))',
    'no such table: absent', -1);
  CheckError('SELECT likelihood(1,(SELECT * FROM json_each((SELECT * FROM absent))))',
    'no such table: absent', -1);
  { walker.c:205..219 — expand the rightmost term's expressions before
    visiting the FROM clause of the next compound term. }
  CheckError('SELECT likelihood(1,(SELECT 1 FROM absent1 UNION ALL SELECT (SELECT 1 FROM absent2)))',
    'no such table: absent2', -1);
  { select.c:6316..6333 — a wildcard error still allows the next lookup. }
  CheckError('SELECT likelihood(1,(SELECT 1 FROM absent1 UNION ALL SELECT *))',
    'no such table: absent1', -1);
  CheckError('SELECT likelihood(1,(WITH v(a,b) AS (SELECT missing FROM q) SELECT * FROM v))',
    'table v has 1 values for 2 columns', -1);
  { A visited subquery resolves the first FROM body before stopping
    on the pending error. A nested call can also reach argument two. }
  CheckError('SELECT likelihood((WITH v AS (SELECT missing FROM q) SELECT * FROM v),invalid)',
    'no such column: missing', 37);
  CheckError('SELECT likelihood(abs(0),(SELECT * FROM (SELECT missing FROM q)))',
    'no such column: missing', 48);
  CheckError('SELECT likelihood((SELECT * FROM (SELECT x,missing FROM q)),invalid)',
    badProbability, 7);
  CheckError('SELECT likelihood((SELECT * FROM (SELECT missing FROM q) LIMIT 1),invalid)',
    badProbability, 7);
  { 9.4.8.f.1.i. Direct C prepare probes (select.c:6369..6382,
    resolve.c:1882..1953). Expand every source before resolving LIMIT,
    then resolve the FROM bodies before the result list. }
  CheckError('SELECT likelihood((SELECT * FROM (SELECT z) LIMIT y),0.5)',
    'no such column: y', 50);
  CheckError('SELECT * FROM (SELECT missing FROM q) LIMIT 1 OFFSET wrong',
    'no such column: wrong', 53);
  CheckError('SELECT * FROM (SELECT missing FROM q) WHERE (SELECT 1 FROM absent)',
    'no such table: absent', -1);
  CheckError('SELECT * FROM (SELECT missing FROM q) JOIN q USING(y)',
    'cannot join using column y - column not present in both tables', -1);
  CheckError('SELECT abs((WITH v AS (SELECT missing FROM q) SELECT * FROM v JOIN absent))',
    'no such table: absent', -1);
  CheckError('SELECT likelihood((SELECT 1 FROM absent1 UNION ALL SELECT (SELECT 1 FROM absent2)),0.5)',
    'no such table: absent2', -1);
  CheckError('SELECT (WITH v(a,b) AS (SELECT * FROM (SELECT missing FROM q)) SELECT * FROM v)',
    'table v has 1 values for 2 columns', -1);
  { Adapt with1.test 13.3 (select.c:5796..5839). A missing setup table
    aborts expansion. A wildcard error still allows a width check and,
    when the width matches, lookup of the recursive term's sources. }
  CheckError('WITH RECURSIVE v(a,b) AS (SELECT * FROM (SELECT 1 FROM absent)'
    + ' UNION ALL SELECT * FROM v WHERE 0) SELECT * FROM v', 'no such table: absent', -1);
  CheckError('WITH RECURSIVE v(a,b) AS (SELECT 5,* UNION ALL SELECT a+1,11 FROM v WHERE a<10)'
    + ' SELECT a FROM v', 'table v has 1 values for 2 columns', -1);
  CheckError('WITH RECURSIVE v(a) AS (SELECT 5,* UNION ALL SELECT 2 FROM v JOIN absent WHERE 0)'
    + ' SELECT * FROM v', 'no such table: absent', -1);
  { expr.c:3495, util.c:248..252. On the same connection, each width
    error must clear the byte offset from the preceding failed prepare. }
  CheckError('SELECT likelihood((SELECT 1,2),invalid)', badProbability, 7);
  CheckError('SELECT likelihood((SELECT 1,2),0.5)',
    'sub-select returns 2 columns - expected 1', -1);
  CheckError('SELECT missing', 'no such column: missing', 7);
  CheckError('SELECT (1,2) IN (SELECT 3,4,5)',
    'sub-select returns 3 columns - expected 2', -1);
  rc := sqlite3_prepare_v2(db,
    'SELECT likelihood((WITH v AS (SELECT x FROM q) SELECT * FROM (SELECT * FROM v)),0.5)',
    -1, @stmt, nil);
  if rc = SQLITE_OK then rc := sqlite3_step(stmt);
  Expect((rc = SQLITE_ROW) and (sqlite3_column_int(stmt, 0) = 22),
    'valid probability preserves the nested argument');
  sqlite3_finalize(stmt);
  ExpectEq(sqlite3_exec(db, 'CREATE VIEW bad AS SELECT * FROM absent',
    nil, nil, nil), SQLITE_OK, 'deferred view fixture');
  CheckError('SELECT likelihood(1,(SELECT * FROM bad))', 'no such table: main.absent', -1);
  { Adapt view.test 3.3.6 to a failed call. The declared column count is
    checked during code generation (select.c:7773..7779). }
  ExpectEq(sqlite3_exec(db, 'CREATE VIEW v_err(a,b) AS SELECT x FROM q',
    nil, nil, nil), SQLITE_OK, 'view width fixture');
  CheckError('SELECT likelihood(1,(SELECT * FROM v_err))', badProbability, 7);
  CheckError('SELECT likelihood((SELECT * FROM v_err JOIN (SELECT missing FROM q)),invalid)',
    badProbability, 7);
  CheckError('SELECT abs((SELECT * FROM v_err))',
    'sub-select returns 2 columns - expected 1', -1);
  CheckError('SELECT (SELECT * FROM v_err LIMIT 1)',
    'sub-select returns 2 columns - expected 1', -1);
  CheckError('SELECT * FROM v_err', 'expected 2 columns for ''v_err'' but got 1', -1);
  ExpectEq(sqlite3_exec(db, 'CREATE VIEW v_outer AS SELECT b FROM v_err;'
    + 'CREATE VIEW "v%s"(a,b) AS SELECT x FROM q',
    nil, nil, nil), SQLITE_OK, 'nested and quoted views');
  CheckError('SELECT * FROM q JOIN v_outer ON q.x=v_outer.a', 'no such column: v_outer.a', -1);
  CheckError('SELECT * FROM v_outer WHERE a=1', 'no such column: a', 28);
  CheckError('SELECT * FROM q JOIN "v%s"', 'expected 2 columns for ''v%s'' but got 1', -1);
  CheckError('SELECT likely(1, missing)', 'wrong number of arguments to function likely()', 7);
  CheckError('SELECT likelihood(1, missing, 0)',
    'wrong number of arguments to function likelihood()', 7);
  CheckError('SELECT abs(1, missing) OVER ()', 'abs() may not be used as a window function', 7);
  CheckError('SELECT count(1, missing)', 'wrong number of arguments to function count()', 7);

  ExpectEq(sqlite3_create_function(db, 'likelihood', 2, SQLITE_UTF8, nil,
    @LastArg, nil, nil), SQLITE_OK, 'override likelihood');
  CheckError('SELECT likelihood(1, missing)', 'no such column: missing', 21);
  rc := sqlite3_prepare_v2(db, 'SELECT likelihood(1, 42)', -1, @stmt, nil);
  if rc = SQLITE_OK then rc := sqlite3_step(stmt);
  Expect((rc = SQLITE_ROW) and (sqlite3_column_int(stmt, 0) = 42),
    'user-defined likelihood returns its second argument');
  sqlite3_finalize(stmt);
end;

procedure TestBlobFormatting(db: PTsqlite3);

  procedure CheckBlob(const expr, digits, literal: AnsiString);
  var
    sql: AnsiString;
    stmt: Pointer;
    rc: i32;
  begin
    sql := 'SELECT hex(v), quote(v), unistr_quote(v) FROM (SELECT ' + expr + ' AS v)';
    rc := sqlite3_prepare_v2(db, PAnsiChar(sql), -1, @stmt, nil);
    if rc = SQLITE_OK then rc := sqlite3_step(stmt);
    if rc = SQLITE_ROW then begin
      { Both NULL and the empty blob produce empty text in hex(). }
      Expect((sqlite3_column_type(stmt, 0) = SQLITE_TEXT) and
        (AnsiString(sqlite3_column_text(stmt, 0)) = digits), 'hex(' + expr + ')');
      Expect(AnsiString(sqlite3_column_text(stmt, 1)) = literal, 'quote(' + expr + ')');
      Expect(AnsiString(sqlite3_column_text(stmt, 2)) = literal, 'unistr_quote(' + expr + ')');
    end else
      Expect(False, sql + ' -> ' + AnsiString(sqlite3_errmsg(db)));
    sqlite3_finalize(stmt);
  end;

begin
  CheckBlob('x''008fac''', '008FAC', 'X''008FAC''');
  CheckBlob('x''''', '', 'X''''');
  CheckBlob('NULL', '', 'NULL');
end;

procedure TestQuoteReal(db: PTsqlite3);

  procedure CheckReal(const expr, literal, display: AnsiString);
  var
    sql, quoted: AnsiString;
    stmt: Pointer;
    rc: i32;
  begin
    sql := 'SELECT quote(x), unistr_quote(x), CAST(x AS TEXT) FROM (SELECT ' +
           expr + ' AS x)';
    rc := sqlite3_prepare_v2(db, PAnsiChar(sql), -1, @stmt, nil);
    if rc = SQLITE_OK then rc := sqlite3_step(stmt);
    if rc <> SQLITE_ROW then begin
      Expect(False, sql + ' -> ' + AnsiString(sqlite3_errmsg(db)));
      sqlite3_finalize(stmt);
      Exit;
    end;
    quoted := AnsiString(sqlite3_column_text(stmt, 0));
    Expect((quoted = literal) and
      (AnsiString(sqlite3_column_text(stmt, 1)) = literal) and
      (AnsiString(sqlite3_column_text(stmt, 2)) = display),
      'quote and unistr_quote of ' + expr + ' -> ' + literal + ', text -> ' + display);
    sqlite3_finalize(stmt);

    sql := 'SELECT typeof(x) = ''real'' AND x IS (' + expr + ') FROM (SELECT ' +
           quoted + ' AS x)';
    rc := sqlite3_prepare_v2(db, PAnsiChar(sql), -1, @stmt, nil);
    if rc = SQLITE_OK then rc := sqlite3_step(stmt);
    Expect((rc = SQLITE_ROW) and (sqlite3_column_int(stmt, 0) = 1),
      'reparse ' + quoted + ' as the real value of ' + expr);
    sqlite3_finalize(stmt);
  end;

begin
  { func.test 16.2. Infinity needs a numeric SQL literal even though
    ordinary text conversion still displays Inf. }
  CheckReal('4.2e+859', '9.0e+999', 'Inf');
  CheckReal('-7.8e+904', '-9.0e+999', '-Inf');
  CheckReal('1e999+0.0', '9.0e+999', 'Inf');
  CheckReal('0.0', '0.0', '0.0');
  CheckReal('-0.0', '0.0', '0.0');
  CheckReal('5e-324', '4.9406564584124654e-324', '4.9406564584124654e-324');
  CheckReal('1.7976931348623157e308', '1.7976931348623157e+308', '1.7976931348623157e+308');
end;

{$ifndef SQLITE_UNTESTABLE}
procedure TestInternalAffinity(db: PTsqlite3);
const
  SQLITE_TESTCTRL_INTERNAL_FUNCTIONS = 17;
  listed = 'SELECT count(*) FROM pragma_function_list ' +
           'WHERE name=''affinity'' AND builtin=1';
var
  other: PTsqlite3;

  procedure CheckValue(const sql, expected: AnsiString);
  var
    stmt: Pointer;
    rc: i32;
  begin
    rc := sqlite3_prepare_v2(db, PAnsiChar(sql), -1, @stmt, nil);
    if rc = SQLITE_OK then rc := sqlite3_step(stmt);
    Expect((rc = SQLITE_ROW) and (AnsiString(sqlite3_column_text(stmt, 0)) = expected),
      sql + ' -> ' + expected);
    sqlite3_finalize(stmt);
  end;

  procedure CheckError(conn: PTsqlite3; const sql, expected: AnsiString);
  var
    stmt: Pointer;
    rc: i32;
  begin
    rc := sqlite3_prepare_v2(conn, PAnsiChar(sql), -1, @stmt, nil);
    Expect((rc = SQLITE_ERROR) and (AnsiString(sqlite3_errmsg(conn)) = expected),
      sql + ' -> ' + expected);
    sqlite3_finalize(stmt);
  end;

begin
  ExpectEq(sqlite3_exec(db, 'CREATE TABLE a(x); INSERT INTO a VALUES(7)',
    nil, nil, nil), SQLITE_OK, 'affinity fixture');
  CheckValue(listed, '0');
  CheckError(db, 'SELECT affinity(1)', 'no such function: affinity');
  CheckError(db, 'INSERT INTO a VALUES(affinity(1))', 'no such function: affinity');
  CheckError(db, 'DELETE FROM a RETURNING affinity(x)', 'no such function: affinity');
  sqlite3_test_control(SQLITE_TESTCTRL_INTERNAL_FUNCTIONS, db);
  CheckValue(listed, '1');
  ExpectEq(sqlite3_open(':memory:', @other), SQLITE_OK, 'second connection');
  CheckError(other, 'SELECT affinity(1)', 'no such function: affinity');
  sqlite3_close(other);

  CheckError(db, 'SELECT affinity()', 'wrong number of arguments to function affinity()');
  CheckError(db, 'SELECT affinity(missing)', 'no such column: missing');
  { Evaluating abs() would raise integer overflow. }
  CheckValue('SELECT affinity(abs(-9223372036854775808))', 'none');
  CheckValue('SELECT affinity(x) FROM a', 'blob');
  CheckValue('SELECT affinity(rowid) FROM a', 'integer');
  CheckValue('SELECT affinity(CAST(1 AS TEXT) COLLATE nocase)', 'text');
  CheckValue('SELECT affinity(CAST(1 AS NUMERIC))', 'numeric');
  CheckValue('SELECT affinity((SELECT CAST(1 AS REAL)))', 'real');
  CheckValue('SELECT affinity(x) FROM (SELECT CAST(1 AS INT) x UNION SELECT 2)', 'flexnum');
  sqlite3_test_control(SQLITE_TESTCTRL_INTERNAL_FUNCTIONS, db);
  CheckError(db, 'SELECT affinity(1)', 'no such function: affinity');
  ExpectEq(sqlite3_create_function(db, 'affinity', 1, SQLITE_UTF8, nil,
    @LastArg, nil, nil), SQLITE_OK, 'override internal function');
  CheckValue('SELECT affinity(40+2)', '42');
  sqlite3_test_control(SQLITE_TESTCTRL_INTERNAL_FUNCTIONS, db);
  CheckValue('SELECT affinity(40+3)', '43');
  sqlite3_test_control(SQLITE_TESTCTRL_INTERNAL_FUNCTIONS, db);
end;
{$endif}

var
  db:  PTsqlite3;
  rc:  i32;
  dummyModule: array[0..31] of Byte;  { fake sqlite3_module — content irrelevant }

begin
  gPass := 0; gFail := 0; gDestroyCallCount := 0;
  WriteLn('TestRegistration — Phase 8.3 gate');

  rc := sqlite3_open_v2(':memory:', @db,
          SQLITE_OPEN_READWRITE or SQLITE_OPEN_CREATE, nil);
  ExpectEq(rc, SQLITE_OK, 'T1 open :memory:');
  Expect(db <> nil, 'T1b db non-nil');

  { ---------------- create_function ---------------- }
  rc := sqlite3_create_function(db, 'myfunc', 1, SQLITE_UTF8, nil,
          @DummySFunc, nil, nil);
  ExpectEq(rc, SQLITE_OK, 'T2 create_function ok');

  { Bad nArg → MISUSE }
  rc := sqlite3_create_function(db, 'myfunc', -2, SQLITE_UTF8, nil,
          @DummySFunc, nil, nil);
  ExpectEq(rc, SQLITE_MISUSE, 'T3 create_function bad nArg');

  TestFunctionArgs(db);
  TestAuxData(db);
  TestHaltDestructors(db);
  TestLikelihood(db);
  TestBlobFormatting(db);
  TestQuoteReal(db);
{$ifndef SQLITE_UNTESTABLE}
  TestInternalAffinity(db);
{$endif}

  { Re-registering with v2 + xDestroy: prior call had no destructor. }
  rc := sqlite3_create_function_v2(db, 'myfunc', 1, SQLITE_UTF8, nil,
          @DummySFunc, nil, nil, @DummyDestroy);
  ExpectEq(rc, SQLITE_OK, 'T4 create_function_v2 with destructor');

  { Re-registering same name+nArg+enc: previous destructor must fire. }
  gDestroyCallCount := 0;
  rc := sqlite3_create_function(db, 'myfunc', 1, SQLITE_UTF8, nil,
          @DummySFunc, nil, nil);
  ExpectEq(rc, SQLITE_OK, 'T5 create_function replace');
  ExpectEq(gDestroyCallCount, 1, 'T5b prior destructor fired exactly once');

  { create_function on null db → MISUSE }
  rc := sqlite3_create_function(nil, 'x', 0, SQLITE_UTF8, nil,
          @DummySFunc, nil, nil);
  ExpectEq(rc, SQLITE_MISUSE, 'T6 create_function nil db');

  { ---------------- create_collation ---------------- }
  rc := sqlite3_create_collation(db, 'mycoll', SQLITE_UTF8, nil, @DummyCollate);
  ExpectEq(rc, SQLITE_OK, 'T7 create_collation ok');

  { Re-registering same name → also OK (no active vms). }
  rc := sqlite3_create_collation_v2(db, 'mycoll', SQLITE_UTF8, nil,
          @DummyCollate, nil);
  ExpectEq(rc, SQLITE_OK, 'T8 create_collation_v2 replace');

  { Bogus encoding → MISUSE. }
  rc := sqlite3_create_collation(db, 'badenc', 99, nil, @DummyCollate);
  ExpectEq(rc, SQLITE_MISUSE, 'T9 create_collation bad encoding');

  { zName nil → MISUSE. }
  rc := sqlite3_create_collation(db, nil, SQLITE_UTF8, nil, @DummyCollate);
  ExpectEq(rc, SQLITE_MISUSE, 'T10 create_collation nil name');

  { collation_needed sets db hooks; no observable side effects in this
    Phase 8.3 cut, just verify it returns OK. }
  rc := sqlite3_collation_needed(db, nil, nil);
  ExpectEq(rc, SQLITE_OK, 'T11 collation_needed clears hook');

  { ---------------- create_module ---------------- }
  FillChar(dummyModule, SizeOf(dummyModule), 0);
  rc := sqlite3_create_module(db, 'mymod', @dummyModule, nil);
  ExpectEq(rc, SQLITE_OK, 'T12 create_module ok');

  { Re-register same name with destructor: should replace and leave
    previous one disposed.  No destructor on the first registration, so
    gDestroyCallCount stays the same. }
  gDestroyCallCount := 0;
  rc := sqlite3_create_module_v2(db, 'mymod', @dummyModule, nil, @DummyDestroy);
  ExpectEq(rc, SQLITE_OK, 'T13 create_module_v2 replace');

  { Re-register same name a third time: the previous module's xDestroy
    is invoked exactly once with pAux (=nil here).  Phase 6.bis.1a swaps
    the inline pAux-guarded stub for the faithful sqlite3VtabModuleUnref
    path, which always calls xDestroy regardless of pAux.  DummyDestroy
    increments gDestroyCallCount unconditionally. }
  rc := sqlite3_create_module(db, 'mymod', @dummyModule, nil);
  ExpectEq(rc, SQLITE_OK, 'T14 create_module replace v2 entry');
  ExpectEq(gDestroyCallCount, 1,
    'T14b destructor called once (faithful vtab.c behaviour)');

  { create_module nil name → MISUSE. }
  rc := sqlite3_create_module(db, nil, @dummyModule, nil);
  ExpectEq(rc, SQLITE_MISUSE, 'T15 create_module nil name');

  rc := sqlite3_close_v2(db);
  ExpectEq(rc, SQLITE_OK, 'T16 close_v2');

  WriteLn;
  WriteLn('TestRegistration: ', gPass, ' PASS, ', gFail, ' FAIL');
  if gFail <> 0 then Halt(1);
end.
