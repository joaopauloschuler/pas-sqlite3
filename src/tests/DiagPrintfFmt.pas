{
  SPDX-License-Identifier: blessing

  DiagPrintfFmt — exploratory probe for SQL printf() format-specifier
  edge cases not covered by DiagFunctions / TestPrintf.  Goal: surface
  any divergence between the Pas port and the C reference for less-
  common conversions, width/precision, flags, and signed/unsigned arms.

  Build by adding to src/tests/build.sh; run with
    LD_LIBRARY_PATH=$PWD/src bin/DiagPrintfFmt
}
{$I ../passqlite3.inc}

program DiagPrintfFmt;

uses
  SysUtils,
  passqlite3types, passqlite3util, passqlite3vdbe,
  passqlite3codegen, passqlite3main, csqlite3;

var
  diverged: i32 = 0;

procedure PasRun1(const sql: AnsiString; limit: i32; out prepRc, stepRc: i32;
                  out asText: AnsiString);
var
  db: PTsqlite3;
  pStmt: PVdbe;
  rcs: i32;
  zT: PAnsiChar;
begin
  prepRc := -1; stepRc := -1; asText := '';
  db := nil;
  if sqlite3_open(':memory:', @db) <> 0 then Exit;
  pStmt := nil;
  prepRc := sqlite3_prepare_v2(db, PAnsiChar(sql), -1, @pStmt, nil);
  if pStmt <> nil then begin
    if limit > 0 then sqlite3_limit(db, SQLITE_LIMIT_LENGTH, limit);
    rcs := sqlite3_step(pStmt);
    stepRc := rcs;
    if rcs = SQLITE_ROW then begin
      zT := PAnsiChar(sqlite3_column_text(pStmt, 0));
      if zT <> nil then asText := AnsiString(zT);
    end;
    sqlite3_finalize(pStmt);
  end;
  sqlite3_close(db);
end;

procedure CRun1(const sql: AnsiString; limit: i32; out prepRc, stepRc: i32;
                out asText: AnsiString);
var
  db: Pcsq_db;
  pStmt: Pcsq_stmt;
  pTail: PChar;
  rcs: Int32;
  zT: PChar;
begin
  prepRc := -1; stepRc := -1; asText := '';
  db := nil;
  if csq_open(':memory:', db) <> 0 then Exit;
  pStmt := nil; pTail := nil;
  prepRc := csq_prepare_v2(db, PAnsiChar(sql), -1, pStmt, pTail);
  if pStmt <> nil then begin
    if limit > 0 then csq_limit(db, SQLITE_LIMIT_LENGTH, limit);
    rcs := csq_step(pStmt);
    stepRc := rcs;
    if rcs = SQLITE_ROW then begin
      zT := csq_column_text(pStmt, 0);
      if zT <> nil then asText := AnsiString(zT);
    end;
    csq_finalize(pStmt);
  end;
  csq_close(db);
end;

procedure Probe(const lbl, sql: AnsiString; limit: i32 = 0);
var
  pPrep, pStep, cPrep, cStep: i32;
  pTxt, cTxt: AnsiString;
begin
  PasRun1(sql, limit, pPrep, pStep, pTxt);
  CRun1  (sql, limit, cPrep, cStep, cTxt);
  if (pPrep = cPrep) and (pStep = cStep) and (pTxt = cTxt) then
    WriteLn('PASS    ', lbl, ' -> [', cTxt, ']')
  else
  begin
    Inc(diverged);
    WriteLn('DIVERGE ', lbl);
    WriteLn('   sql =', sql);
    WriteLn('   Pas: prep=', pPrep, ' step=', pStep, ' txt="', pTxt, '"');
    WriteLn('   C  : prep=', cPrep, ' step=', cStep, ' txt="', cTxt, '"');
  end;
end;

begin
  // --- width / padding ---
  Probe('width pad',     'SELECT printf(''[%5d]'', 42)');
  Probe('width zero',    'SELECT printf(''[%05d]'', 42)');
  Probe('width left',    'SELECT printf(''[%-5d]'', 42)');
  Probe('width plus',    'SELECT printf(''[%+d]'', 42)');
  Probe('width space',   'SELECT printf(''[% d]'', 42)');
  Probe('precision int', 'SELECT printf(''[%.5d]'', 42)');
  Probe('width text',    'SELECT printf(''[%-10s]'', ''hi'')');
  Probe('prec text',     'SELECT printf(''[%.3s]'', ''hello'')');
  Probe('prec wide',     'SELECT printf(''[%10.3s]'', ''hello'')');

  // --- hex / oct / unsigned ---
  Probe('hex lower',     'SELECT printf(''%x'', 255)');
  Probe('hex upper',     'SELECT printf(''%X'', 255)');
  Probe('hex with #',    'SELECT printf(''%#x'', 255)');
  Probe('octal',         'SELECT printf(''%o'', 8)');
  Probe('octal #',       'SELECT printf(''%#o'', 8)');
  Probe('unsigned',      'SELECT printf(''%u'', -1)');

  // fts3corrupt6.test 3.0 uses these missing numeric arguments.
  Probe('large radix', 'SELECT length(printf(''%8.1280000X''))');
  Probe('large mixed fields', 'SELECT length(printf(''%1280000.1280000X'
        + '%#1280000.1280000E%8.1280000X''))');
  // printf.c:334..337,466..526. Precision pads before the radix prefix.
  Probe('radix negative precision', 'SELECT format(''%#.*x|%#.*X|%#.*o|%#.*p'','
        + '-5,171,-5,171,-5,171,-5,171)');
  Probe('decimal zeroes with star precision', 'SELECT printf(''%08.*d|%08.*i|%08.*u'','
        + '-5,171,-5,-11,-5,171)');
  Probe('group after zero padding', 'SELECT printf(''%,08d|%,.8u'',123,45)');
  Probe('radix width and prefix', 'SELECT printf(''[%#08.4X][%-#8.4x][%#.6o]'',171,171,0)');
  Probe('radix temp fits', 'SELECT length(printf(''%.118X'',1))', 128);
  Probe('radix temp too big', 'SELECT typeof(printf(''%.119X'',1))', 128);
  Probe('radix result too big', 'SELECT typeof(printf(''%.80x%.80X'',1,2))', 128);
  Probe('empty field', 'SELECT typeof(printf(''%.0s'', ''abc''))');
  Probe('empty format', 'SELECT typeof(printf(''''))');
  Probe('padded text fits', 'SELECT length(printf(''%30s'',''hi''))', 30);
  Probe('padded UTF-8 fits', 'SELECT length(printf(''%!29z'',char(241)))', 30);
  Probe('missing escape precision', 'SELECT printf(''[%.0q][%6.2Q][%!.2w]'')');
  Probe('NULL escape precision', 'SELECT printf(''[%.0q][%6.2Q][%!.2w]'',NULL,NULL,NULL)');

  // --- char ---
  Probe('char A',        'SELECT printf(''%c'', 65)');
  Probe('char zero',     'SELECT printf(''[%c]'', 0)');

  // --- floats ---
  Probe('e small',       'SELECT printf(''%e'', 0.000123)');
  Probe('E upper',       'SELECT printf(''%E'', 1234.5)');
  Probe('g small',       'SELECT printf(''%g'', 0.0001)');
  Probe('g large',       'SELECT printf(''%g'', 1234567.0)');
  Probe('f neg',         'SELECT printf(''%.2f'', -3.14)');
  Probe('f zero pad',    'SELECT printf(''[%08.2f]'', 3.14)');
  // printf.c:603..630 reserves only the digits needed by the chosen notation.
  Probe('exponent fits', 'SELECT printf(''%e'',1.125e15)', 30);
  Probe('generic exponent fits', 'SELECT printf(''%g'',1.125e15)', 30);
  Probe('generic fixed too big', 'SELECT typeof(printf(''%.18g'',0.0001))', 30);
  Probe('grouped fixed too big', 'SELECT typeof(printf(''%,.1f'',1.125e15))', 30);

  // --- percent / literal ---
  Probe('percent lit',   'SELECT printf(''100%%'')');
  Probe('no args',       'SELECT printf(''hello'')');

  // --- SQLite-specific %q %Q %w %s NULL ---
  Probe('q simple',      'SELECT printf(''%q'', ''it''''s'')');
  Probe('Q simple',      'SELECT printf(''%Q'', ''it''''s'')');
  Probe('Q null',        'SELECT printf(''%Q'', NULL)');
  Probe('q null',        'SELECT printf(''%q'', NULL)');
  Probe('s null',        'SELECT printf(''[%s]'', NULL)');
  Probe('w identifier',  'SELECT printf(''%w'', ''ab"cd'')');

  // --- explicit positional / star width ---
  Probe('star width',    'SELECT printf(''[%*d]'', 6, 42)');
  Probe('star prec',     'SELECT printf(''[%.*f]'', 3, 3.14159)');

  // --- !g (alternative-form g, sqlite extension) ---
  Probe('!g full',       'SELECT printf(''%!g'', 3.14159265358979)');

  // --- big int / negative formats ---
  Probe('lld max',       'SELECT printf(''%lld'', 9223372036854775807)');
  Probe('lld min',       'SELECT printf(''%lld'', -9223372036854775808)');
  Probe('hex big',       'SELECT printf(''%llx'', 4294967295)');

  // --- multi-arg ---
  Probe('three',         'SELECT printf(''%d-%s-%g'', 1, ''x'', 2.5)');

  WriteLn;
  WriteLn('Total divergences: ', diverged);
  if diverged > 0 then Halt(1);
end.
