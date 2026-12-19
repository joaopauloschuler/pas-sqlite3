{$I passqlite3.inc}
program DiagPubApi;
{
  Smoke test for the Phase 8.1.1 / 8.4.1 public-API additions:
    sqlite3_libversion / _libversion_number / _sourceid / _threadsafe
    sqlite3_changes / _changes64 / _total_changes / _total_changes64
    sqlite3_last_insert_rowid / _set_last_insert_rowid
    sqlite3_get_autocommit / _db_readonly
    sqlite3_errstr / _errcode / _extended_errcode / _extended_result_codes
    sqlite3_interrupt / _is_interrupted
    sqlite3_sleep, _release_memory, _memory_highwater, _msize, _system_errno
}
uses
  SysUtils,
  passqlite3types,
  passqlite3util,
  passqlite3printf,
  passqlite3os,
  passqlite3pcache,
  passqlite3pager,
  passqlite3wal,
  passqlite3btree,
  passqlite3vdbe,
  passqlite3codegen,
  passqlite3parser,
  passqlite3vtab,
  passqlite3main,
  TestRowJoinCommon,
  TestVectorCommon,
  csqlite3;

var
  pass: i32 = 0;
  fail: i32 = 0;
  progressCalls: i32 = 0;
  schemaAuthCalls: i32 = 0;
  stmtDestructors: i32 = 0;
  pA, pB, got: Pointer;
  destrFires: i32 = 0;

function ProgressCb(p: Pointer): i32; cdecl;
begin
  Inc(progressCalls);
  Result := 0;
end;

procedure ClientDataDestrCb(p: Pointer); cdecl;
begin
  Inc(destrFires);
end;

function WalHookCb(p: Pointer; db: PTsqlite3;
  zDb: PAnsiChar; nFrame: i32): i32; cdecl;
begin
  Result := 0;
end;

procedure Open16Test; forward;
procedure Utf16WrappersTest; forward;

procedure Check(name: string; cond: Boolean);
begin
  if cond then begin
    Inc(pass); Writeln('  PASS ', name);
  end else begin
    Inc(fail); Writeln('  FAIL ', name);
  end;
end;

{ main.c:1648–1707. Only the exact ROW, DONE and ABORT_ROLLBACK
  values bypass the primary result code lookup. }
procedure ErrorStringTest;
var
  code: i32;

  procedure CompareCode(rc: i32);
  begin
{$IFDEF SQLITE_DISABLE_LFS}
    { The linked C library is built independently with large file support. }
    if (rc and $FF) = SQLITE_NOLFS then begin
      Check('errstr(NOLFS) with SQLITE_DISABLE_LFS',
            AnsiString(sqlite3_errstr(rc)) = 'large file support is disabled');
      Exit;
    end;
{$ENDIF}
    Check('errstr(' + IntToStr(rc) + ') matches C',
          AnsiString(sqlite3_errstr(rc)) = AnsiString(csq_errstr(rc)));
  end;

begin
  for code := SQLITE_OK to SQLITE_WARNING do
    CompareCode(code);
  CompareCode(SQLITE_WARNING + 1);
  CompareCode(SQLITE_ABORT_ROLLBACK);
  CompareCode(SQLITE_ROW);
  CompareCode(SQLITE_DONE);
  CompareCode(SQLITE_IOERR_READ);
  CompareCode(SQLITE_NOTFOUND or $100);
  CompareCode(SQLITE_ROW or $100);
  CompareCode(SQLITE_DONE or $100);
  CompareCode(-1);
end;

{ During INSERT ... RETURNING the temp trigger hash also contains the
  parser's embedded Returning.retTrig (trigger.c:640). }
function SchemaAuthCb(p: Pointer; code: i32; a1,a2,a3,a4: PAnsiChar): i32; cdecl;
var
  cur, hi: i32;
begin
  Inc(schemaAuthCalls);
  cur := -1; hi := -1;
  if (sqlite3_db_status(PTsqlite3(p), SQLITE_DBSTATUS_SCHEMA_USED, @cur, @hi, 0) = SQLITE_OK)
     and (cur > 0) and (hi = 0) then
    Result := SQLITE_OK
  else
    Result := SQLITE_DENY;
end;

{ Extend the schema cases in ../sqlite3/test/dbstatus.test with repeated
  reads and fresh prepares. The allocator's byte totals differ between
  builds, but measuring the same schema twice must give the same total. }
procedure SchemaStatusTest;
var
  conn: PTsqlite3;
  cur, hi, i: i32;
  cur64, hi64: i64;
begin
  Check('schema status open', sqlite3_open(':memory:', @conn) = SQLITE_OK);
  if conn = nil then Exit;
  Check('schema status setup', sqlite3_exec(conn,
    'PRAGMA foreign_keys=ON;' +
    'CREATE TABLE q(g PRIMARY KEY,x INTEGER DEFAULT 10 CHECK(x>0));' +
    'CREATE INDEX by_x ON q(x);' +
    'CREATE TABLE child(g REFERENCES q ON DELETE CASCADE);' +
    'CREATE TRIGGER ai AFTER INSERT ON q BEGIN INSERT INTO child SELECT new.g; END;' +
    'CREATE VIEW v AS SELECT g,x FROM q;' +
    'INSERT INTO q VALUES(1,2),(2,5),(3,3); DELETE FROM q WHERE g=2;',
    nil, nil, nil) = SQLITE_OK);
  for i := 1 to 3 do begin
    cur := -1; hi := -1;
    Check('SCHEMA_USED counts live schema',
          (sqlite3_db_status(conn, SQLITE_DBSTATUS_SCHEMA_USED, @cur, @hi, 0) = SQLITE_OK)
          and (cur > 0) and (hi = 0));
    cur64 := -1; hi64 := -1;
    Check('SCHEMA_USED stable across reset and status64',
          (sqlite3_db_status64(conn, SQLITE_DBSTATUS_SCHEMA_USED, @cur64, @hi64, 1) = SQLITE_OK)
          and (cur64 = cur) and (hi64 = 0));
    Check('view after SCHEMA_USED ' + IntToStr(i),
          RjCollectRows(conn, 'SELECT g,x FROM v ORDER BY g') = '1|2;3|3');
  end;
  { Adapt default-2.1 and view-1.11 from ../sqlite3/test. The literal
    reduces to a token-only Expr and x is the last column of the view. }
  Check('default span after SCHEMA_USED',
        RjCollectRows(conn, 'PRAGMA table_info(q)') =
        '0|g||0|NULL|1;1|x|INTEGER|0|10|0');
  Check('view inherits type but no default',
        RjCollectRows(conn, 'PRAGMA table_info(v)') =
        '0|g|BLOB|0|NULL|0;1|x|INTEGER|0|NULL|0');
  Check('REINDEX still finds by_x',
        sqlite3_exec(conn, 'REINDEX by_x', nil, nil, nil) = SQLITE_OK);
  Check('install schema status authorizer',
        sqlite3_set_authorizer(conn, @SchemaAuthCb, conn) = SQLITE_OK);
  Check('RETURNING and default after SCHEMA_USED',
        RjCollectRows(conn, 'INSERT INTO q(g) VALUES(5) RETURNING g,x') = '5|10');
  sqlite3_set_authorizer(conn, nil, nil);
  Check('authorizer read schema status', schemaAuthCalls > 0);
  Check('delete after SCHEMA_USED',
        sqlite3_exec(conn, 'DELETE FROM q WHERE g=1', nil, nil, nil) = SQLITE_OK);
  Check('trigger and cached cascade after SCHEMA_USED',
        RjCollectRows(conn, 'SELECT g FROM child ORDER BY g') = '3;5');
  Check('measure and drop by_x',
        (sqlite3_db_status(conn, SQLITE_DBSTATUS_SCHEMA_USED, @cur, @hi, 0) = SQLITE_OK)
        and (sqlite3_exec(conn, 'DROP INDEX by_x', nil, nil, nil) = SQLITE_OK));
  Check('SCHEMA_USED decreases after DROP INDEX',
        (sqlite3_db_status64(conn, SQLITE_DBSTATUS_SCHEMA_USED, @cur64, @hi64, 0) = SQLITE_OK)
        and (cur64 > 0) and (cur64 < cur));
  Check('integrity after SCHEMA_USED', RjCollectRows(conn, 'PRAGMA integrity_check') = 'ok');
  Check('schema status close', sqlite3_close(conn) = SQLITE_OK);
end;

{ Adapt ../sqlite3/test/schema3.test 1.*.9 and 1.*.15. Client 2 caches
  the old schema before each DDL on client 1. Only a changed cookie
  warrants a retry at prepare.c:802,866. }
procedure SchemaReloadTest;
var
  db: array[1..2] of PTsqlite3;
  ref: array[1..2] of Pcsq_db;
  path, refPath: AnsiString;
  i: i32;

  procedure Run(client: i32; const sql: AnsiString; expect: i32 = SQLITE_OK);
  var
    rc, refRc: i32;
    rows, refRows: AnsiString;
    msg: PAnsiChar;
  begin
    rows := '';
    refRows := '';
    rc := sqlite3_exec(db[client], PAnsiChar(sql), @PasRowCb, @rows, nil);
    refRc := csq_exec(ref[client], PAnsiChar(sql), @CRowCb, @refRows, msg);
    Check('schema client ' + IntToStr(client) + ' ' + sql,
          (refRc = expect) and (rc = refRc) and (rows = refRows)
          and (AnsiString(sqlite3_errmsg(db[client])) = csq_errmsg(ref[client]))
          and (sqlite3_changes(db[client]) = csq_changes(ref[client])));
    csq_free(msg);
  end;

begin
  path := GetTempFileName('', 'pas-schema-' + IntToStr(GetProcessID));
  refPath := GetTempFileName('', 'c-schema-' + IntToStr(GetProcessID));
  FillChar(db, SizeOf(db), 0);
  FillChar(ref, SizeOf(ref), 0);
  try
    for i := 1 to 2 do
      if (sqlite3_open(PAnsiChar(path), @db[i]) <> SQLITE_OK)
         or (csq_open(PAnsiChar(refPath), ref[i]) <> SQLITE_OK) then begin
        Check('open schema client ' + IntToStr(i), False);
        Exit;
      end;
    Run(1, 'CREATE TABLE t(a,b,c); INSERT INTO t VALUES(2,3,4)');
    Run(2, 'SELECT * FROM t; BEGIN');
    Run(1, 'ALTER TABLE t ADD COLUMN d');
    Run(2, 'UPDATE t SET d=c');
    Run(2, 'UPDATE t SET missing=c', SQLITE_ERROR);
    Run(2, 'COMMIT');
    Run(1, 'CREATE INDEX i4 ON t(a)');
    Run(2, 'SELECT * FROM t INDEXED BY i4 ORDER BY a');
    Run(2, 'SELECT * FROM t INDEXED BY absent', SQLITE_ERROR);
    Run(1, 'CREATE INDEX i5 ON t(b)');
    Run(2, 'UPDATE t INDEXED BY i5 SET a=b');
    Run(1, 'CREATE INDEX i6 ON t(c)');
    Run(2, 'DELETE FROM t INDEXED BY i6 WHERE a=3');
    Run(1, 'DROP TABLE t');
    Run(2, 'CREATE TABLE t(x)');
    Run(2, 'CREATE TABLE t(x)', SQLITE_ERROR);
  finally
    for i := 1 to 2 do begin
      sqlite3_close(db[i]);
      csq_close(ref[i]);
    end;
    DeleteFile(path);
    DeleteFile(refPath);
  end;
end;

procedure StatementDestructor(p: Pointer); cdecl;
begin
  Inc(stmtDestructors);
end;

procedure LiveValue(ctx: Psqlite3_context; argc: i32; argv: PPMem); cdecl;
begin
  sqlite3_set_auxdata(ctx, 0, @stmtDestructors, @StatementDestructor);
  sqlite3_result_text(ctx, 'live', -1, @StatementDestructor);
end;

procedure TriggerMemory(ctx: Psqlite3_context; argc: i32; argv: PPMem); cdecl;
var
  cur, hi: i32;
begin
  if sqlite3_db_status(sqlite3_context_db_handle(ctx), SQLITE_DBSTATUS_STMT_USED,
                       @cur, @hi, 0) = SQLITE_OK then
    sqlite3_result_int(ctx, cur);
end;

{ build.c:2903 and vdbe.c:7165. Ignore the assignment used by
  OP_ParseSchema to find a newly created table. }
function IgnoreSchemaTableName(p: Pointer; code: i32; tab, col, db, ctx: PAnsiChar): i32; cdecl;
begin
  if (code = SQLITE_UPDATE_AUTH) and (AnsiString(tab) = 'sqlite_master')
     and (AnsiString(col) = 'tbl_name') then
    Result := SQLITE_IGNORE
  else
    Result := SQLITE_OK;
end;

{ vdbemem.c:1323,1409 and select.c:2173–2200. A column name can
  exceed the length limit even when the value fits. }
procedure PrepareLengthTest(conn: PTsqlite3; ref: Pcsq_db);
const
  limit = 1000;
var
  oldLimit, oldRefLimit: i32;
  name, expr, blob, ddl: AnsiString;
  err: PAnsiChar;

  procedure Probe(const title, sql: AnsiString; prepLimit: i32 = limit;
                  expect: i32 = -1);
  var
    stmt: PVdbe;
    oracle: Pcsq_stmt;
    tail: PAnsiChar;
    rc, refRc: i32;
  begin
    sqlite3_limit(conn, SQLITE_LIMIT_LENGTH, prepLimit);
    csq_limit(ref, SQLITE_LIMIT_LENGTH, prepLimit);
    rc := sqlite3_prepare_v2(conn, PAnsiChar(sql), -1, @stmt, nil);
    refRc := csq_prepare_v2(ref, PAnsiChar(sql), -1, oracle, tail);
    Check('prepare ' + title, ((expect < 0) or (refRc = expect))
          and (rc = refRc) and ((stmt = nil) = (oracle = nil))
          and (sqlite3_errcode(conn) = csq_errcode(ref))
          and (AnsiString(sqlite3_errmsg(conn)) = csq_errmsg(ref)));
    if (stmt <> nil) and (oracle <> nil) then begin
      sqlite3_limit(conn, SQLITE_LIMIT_LENGTH, limit);
      csq_limit(ref, SQLITE_LIMIT_LENGTH, limit);
      Check(title + ' name and row',
            (AnsiString(sqlite3_column_name(stmt, 0)) = csq_column_name(oracle, 0))
            and (sqlite3_step(stmt) = SQLITE_ROW) and (csq_step(oracle) = SQLITE_ROW)
            and (AnsiString(sqlite3_column_text(stmt, 0)) = csq_column_text(oracle, 0)));
    end;
    sqlite3_finalize(stmt);
    csq_finalize(oracle);
  end;

  { vdbeapi.c:1696..1744. A failed bind clears the parameter, updates
    the connection error and releases the rejected value immediately. }
  procedure BindLength;
  const
    sql = 'SELECT typeof(?1),length(?1)';
  var
    stmt: PVdbe;
    oracle: Pcsq_stmt;
    tail: PAnsiChar;
    data: AnsiString;
    z: PAnsiChar;
    before, rc, refRc: i32;

    procedure CompareBind(const title: AnsiString; rc, refRc: i32);
    begin
      Check(title + ' connection error', (rc = refRc)
            and (sqlite3_errcode(conn) = csq_errcode(ref))
            and (AnsiString(sqlite3_errmsg(conn)) = csq_errmsg(ref)));
      Check(title + ' parameter', (sqlite3_step(stmt) = SQLITE_ROW)
            and (csq_step(oracle) = SQLITE_ROW)
            and (AnsiString(sqlite3_column_text(stmt, 0)) = csq_column_text(oracle, 0))
            and (sqlite3_column_int(stmt, 1) = csq_column_int(oracle, 1)));
      sqlite3_reset(stmt);
      csq_reset(oracle);
    end;

  begin
    data := StringOfChar('x', limit + 1);
    z := PAnsiChar(data);
    rc := sqlite3_prepare_v2(conn, sql, -1, @stmt, nil);
    refRc := csq_prepare_v2(ref, sql, -1, oracle, tail);
    Check('prepare bind length', (rc = SQLITE_OK) and (refRc = SQLITE_OK));
    if (stmt = nil) or (oracle = nil) then begin
      sqlite3_finalize(stmt);
      csq_finalize(oracle);
      Exit;
    end;
    CompareBind('text at limit',
      sqlite3_bind_text(stmt, 1, z, limit, SQLITE_TRANSIENT),
      csq_bind_text(oracle, 1, z, limit, Pointer(-1)));
    before := destrFires;
    rc := sqlite3_bind_text(stmt, 1, z, -1, @ClientDataDestrCb);
    Check('oversized text released during bind', destrFires = before + 1);
    refRc := csq_bind_text(oracle, 1, z, -1, @ClientDataDestrCb);
    CompareBind('oversized text', rc, refRc);
    CompareBind('oversized blob64',
      sqlite3_bind_blob64(stmt, 1, z, limit + 1, SQLITE_TRANSIENT),
      csq_bind_blob64(oracle, 1, z, limit + 1, Pointer(-1)));
    CompareBind('oversized zero-terminated UTF-8',
      sqlite3_bind_text64(stmt, 1, z, limit + 1, SQLITE_STATIC, SQLITE_UTF8_ZT),
      csq_bind_text64(oracle, 1, z, limit + 1, nil, SQLITE_UTF8_ZT));
    CompareBind('short text after bind errors',
      sqlite3_bind_text64(stmt, 1, 'abc', 3, SQLITE_STATIC, SQLITE_UTF8_ZT),
      csq_bind_text64(oracle, 1, 'abc', 3, nil, SQLITE_UTF8_ZT));
    sqlite3_finalize(stmt);
    csq_finalize(oracle);
    Check('oversized text released exactly once per engine', destrFires = before + 2);
  end;

  { printf.c:1332–1361, build.c:304,3436 and alter.c:417. A short
    statement can need a much longer internal schema update. }
  procedure FormatLength;
  const
    addColumn = 'ALTER TABLE q ADD COLUMN y DEFAULT ''x''';
  var
    col69, col70, uniqueTable: AnsiString;
    acc: PSqlite3Str;
    cAcc: Pcsq_str;

    procedure Run(const title, sql: AnsiString; cap: i32 = limit;
                  expect: i32 = SQLITE_OK);
    var
      rc, refRc: i32;
      msg: PAnsiChar;
    begin
      sqlite3_limit(conn, SQLITE_LIMIT_LENGTH, cap);
      csq_limit(ref, SQLITE_LIMIT_LENGTH, cap);
      rc := sqlite3_exec(conn, PAnsiChar(sql), nil, nil, nil);
      refRc := csq_exec(ref, PAnsiChar(sql), nil, nil, msg);
      Check(title, (refRc = expect) and (rc = refRc)
            and (sqlite3_errcode(conn) = csq_errcode(ref))
            and (AnsiString(sqlite3_errmsg(conn)) = csq_errmsg(ref)));
      csq_free(msg);
    end;

  begin
    col69 := StringOfChar('a', 67);
    col70 := StringOfChar('b', 68);
    Run('create tables for formatted SQL',
        'CREATE TABLE q(x); INSERT INTO q VALUES(2); CREATE TABLE audit(x);' +
        'CREATE TRIGGER q_ai AFTER INSERT ON q BEGIN INSERT INTO audit VALUES(new.x); END;' +
        'CREATE TABLE f(' + col69 + ',' + col70 + ',s DEFAULT ''' +
        StringOfChar('c', 128) + '''); INSERT INTO f DEFAULT VALUES');
    Run('DROP exceeds the nested SQL limit', 'DROP TABLE q', 30, SQLITE_TOOBIG);
    Run('ADD COLUMN exceeds the nested SQL limit', addColumn, 128, SQLITE_TOOBIG);
    Run('CREATE with automatic index', 'CREATE TABLE u(y TEXT PRIMARY KEY)', 128, SQLITE_TOOBIG);
    Run('CREATE VIEW needs another growth', 'CREATE VIEW v AS SELECT x FROM q', 128, SQLITE_TOOBIG);
    Run('CREATE INDEX exceeds the nested SQL limit', 'CREATE INDEX tt ON q(x)', 64, SQLITE_TOOBIG);
    Check('install schema update authorizer',
          (sqlite3_set_authorizer(conn, @IgnoreSchemaTableName, nil) = SQLITE_OK)
          and (csq_set_authorizer(ref, @IgnoreSchemaTableName, nil) = SQLITE_OK));
    Run('ignored schema update rolls back CREATE', 'CREATE TABLE u(y)', limit, SQLITE_CORRUPT);
    sqlite3_set_authorizer(conn, nil, nil);
    csq_set_authorizer(ref, nil, nil);
    Probe('no extra schema rows',
          'SELECT count(*) FROM sqlite_schema WHERE name IS NULL OR name IN (''u'',''v'',''tt'')');
    Run('CREATE INDEX with room for schema reload', 'CREATE INDEX tt ON q(x)', 96);
    Probe('unchanged schema', 'SELECT sql FROM sqlite_schema WHERE name=''q''');
    Probe('unchanged row', 'SELECT x FROM q');
    Run('retry ADD COLUMN and fire original trigger', addColumn + '; INSERT INTO q(x) VALUES(3)');
    Probe('added default', 'SELECT y FROM q WHERE x=2');
    Probe('trigger after rejected schema changes', 'SELECT x FROM audit');
    Run('duplicate column needs suffix',
        'INSERT INTO q(x) SELECT 1 FROM (SELECT 2 AS ' + col70 + ',3 AS ' + col70 + ')', 70, SQLITE_TOOBIG);
    Probe('no trigger after oversized column suffix', 'SELECT count(*) FROM audit');
    { build.c:5480. Exceed the cap on the first append, independent
      of the C library's lookaside slot size. }
    uniqueTable := StringOfChar('k', 30);
    Run('long UNIQUE table name', 'CREATE TABLE ' + uniqueTable + '(n UNIQUE)');
    Run('UNIQUE constraint message without stack buffer',
        'INSERT INTO ' + uniqueTable + ' VALUES(1)', 30, SQLITE_TOOBIG);
    Probe('row count after oversized constraint', 'SELECT count(*) FROM ' + uniqueTable);
    Run('enable full names', 'PRAGMA full_column_names=ON');
    Probe('full name fits stack buffer', 'SELECT ' + col69 + ' FROM f', 69, SQLITE_OK);
    Probe('full name needs space for NUL', 'SELECT ' + col70 + ' FROM f', 70, SQLITE_TOOBIG);
    Probe('full name with space for NUL', 'SELECT ' + col70 + ' FROM f', 71, SQLITE_OK);
    Probe('text default at length limit', 'SELECT s FROM f', 128, SQLITE_NOMEM);
    Run('disable full names', 'PRAGMA full_column_names=OFF', 128);
    acc := sqlite3_str_new(conn);
    cAcc := csq_str_new(ref);
    sqlite3_limit(conn, SQLITE_LIMIT_LENGTH, limit);
    csq_limit(ref, SQLITE_LIMIT_LENGTH, limit);
    sqlite3_str_appendchar(acc, 128, 'x');
    csq_str_appendchar(cAcc, 128, 'x');
    Check('sqlite3_str_new keeps the original limit',
          (sqlite3_str_errcode(acc) = csq_str_errcode(cAcc))
          and (sqlite3_str_length(acc) = csq_str_length(cAcc)));
    sqlite3_free(sqlite3_str_finish(acc));
    csq_free(csq_str_finish(cAcc));
  end;

begin
  oldLimit := sqlite3_limit(conn, SQLITE_LIMIT_LENGTH, -1);
  oldRefLimit := csq_limit(ref, SQLITE_LIMIT_LENGTH, -1);
  { ALTER reloads the whole schema. Run before creating len with its
    deliberately oversized default. }
  FormatLength;
  sqlite3_limit(conn, SQLITE_LIMIT_LENGTH, oldLimit);
  csq_limit(ref, SQLITE_LIMIT_LENGTH, oldRefLimit);
  name := StringOfChar('n', limit);
  expr := 'typeof(x''' + StringOfChar('F', limit + 2) + ''')';
  blob := 'x''' + StringOfChar('F', 2 * (limit + 1)) + '''';
  ddl := 'CREATE TABLE len(k, b DEFAULT ' + blob + ')';
  err := nil;
  Check('prepare length setup', (sqlite3_exec(conn, PAnsiChar(ddl), nil, nil, nil) = SQLITE_OK)
        and (csq_exec(ref, PAnsiChar(ddl), nil, nil, err) = SQLITE_OK));
  csq_free(err);
  Probe('generated name too long', 'SELECT ' + expr);
  Probe('short alias', 'SELECT ' + expr + ' AS n');
  Probe('alias at limit', 'SELECT 1 AS ' + name);
  Probe('alias over limit', 'SELECT 1 AS ' + name + 'n');
  Probe('nested alias', 'SELECT (SELECT 1 AS ' + name + 'n) AS n');
  Probe('oversized blob with alias', 'SELECT typeof(' + blob + ') AS n');
  Probe('blob before lowering limit', 'SELECT typeof(' + blob + ')', oldLimit);
  Probe('oversized blob default', 'SELECT b FROM len');
  Probe('RETURNING name too long', 'INSERT INTO len VALUES(1,2) RETURNING ' + expr);
  Probe('row count after failed RETURNING', 'SELECT count(*) FROM len');
  Probe('short RETURNING alias', 'INSERT INTO len VALUES(1,2) RETURNING ' + expr + ' AS n');
  BindLength;
  sqlite3_limit(conn, SQLITE_LIMIT_LENGTH, oldLimit);
  csq_limit(ref, SQLITE_LIMIT_LENGTH, oldRefLimit);
end;

{ vdbe.c:1556,8955,8991. Rebinding the scalar arm must clear the old
  filter bits. The IN index alone would still give the right rows. }
procedure BloomStatusTest(conn: PTsqlite3; ref: Pcsq_db);
const
  sql = 'WITH q(x) AS (VALUES(2),(5),(3),(NULL)) ' +
        'SELECT group_concat(x),quote(x''00FF''),typeof(x'''') FROM q ' +
        'WHERE x IN (VALUES((SELECT ?1)),(1),(3))';
  keys: array[0..2] of i32 = (2, 5, 4);
var
  stmt: PVdbe;
  oracle: Pcsq_stmt;
  tail: PAnsiChar;
  key, col, hits, misses, oldLimit, oldRefLimit: i32;
begin
  stmt := nil;
  oracle := nil;
  Check('prepare Bloom filter', sqlite3_prepare_v2(conn, sql, -1, @stmt, nil) = SQLITE_OK);
  Check('prepare C Bloom filter', csq_prepare_v2(ref, sql, -1, oracle, tail) = SQLITE_OK);
  { The internal 10000-byte filter is independent of the SQL value limit. }
  oldLimit := sqlite3_limit(conn, SQLITE_LIMIT_LENGTH, 1000);
  oldRefLimit := csq_limit(ref, SQLITE_LIMIT_LENGTH, 1000);
  if (stmt <> nil) and (oracle <> nil) then
    for key in keys do begin
      Check('bind filter key ' + IntToStr(key),
            (sqlite3_bind_int(stmt, 1, key) = SQLITE_OK)
            and (csq_bind_int(oracle, 1, key) = SQLITE_OK));
      Check('filter result row', (sqlite3_step(stmt) = SQLITE_ROW)
            and (csq_step(oracle) = SQLITE_ROW));
      for col := 0 to 2 do
        Check('filter result column ' + IntToStr(col),
              AnsiString(sqlite3_column_text(stmt, col)) = csq_column_text(oracle, col));
      Check('filter done', (sqlite3_step(stmt) = SQLITE_DONE)
            and (csq_step(oracle) = SQLITE_DONE));
      hits := csq_stmt_status(oracle, SQLITE_STMTSTATUS_FILTER_HIT, 1);
      misses := csq_stmt_status(oracle, SQLITE_STMTSTATUS_FILTER_MISS, 1);
      Check('FILTER_HIT for ' + IntToStr(key), (hits > 0) and
            (sqlite3_stmt_status(stmt, SQLITE_STMTSTATUS_FILTER_HIT, 1) = hits));
      Check('FILTER_MISS for ' + IntToStr(key), (misses > 0) and
            (sqlite3_stmt_status(stmt, SQLITE_STMTSTATUS_FILTER_MISS, 1) = misses));
      Check('reset filter', (sqlite3_reset(stmt) = SQLITE_OK)
            and (csq_reset(oracle) = SQLITE_OK));
    end;
  sqlite3_limit(conn, SQLITE_LIMIT_LENGTH, oldLimit);
  csq_limit(ref, SQLITE_LIMIT_LENGTH, oldRefLimit);
  Check('finalize filter', sqlite3_finalize(stmt) = SQLITE_OK);
  Check('finalize C filter', csq_finalize(oracle) = SQLITE_OK);
end;

{ Extend ../sqlite3/test/dbstatus.test cases 3 and 5.4 with suspended VMs.
  Allocator sizes differ, so compare stability, ownership and rows with C. }
procedure StatementStatusTest;
const
  sql = 'WITH q(x) AS (VALUES(2),(5),(3)) ' +
        'SELECT :prefix||x AS value FROM q ORDER BY x';
var
  conn: PTsqlite3;
  ref: Pcsq_db;
  stmt, other: PVdbe;
  oracle: Pcsq_stmt;
  tail: PAnsiChar;
  beforeBind, bytes, refBytes, otherBytes, cur, hi, i: i32;
begin
  Check('statement status open', sqlite3_open(':memory:', @conn) = SQLITE_OK);
  Check('statement status C open', csq_open(':memory:', ref) = SQLITE_OK);
  PrepareLengthTest(conn, ref);
  BloomStatusTest(conn, ref);
  Check('register live_value', sqlite3_create_function(conn, 'live_value', 1,
        SQLITE_UTF8, nil, @LiveValue, nil, nil) = SQLITE_OK);
  Check('prepare suspended VM', sqlite3_prepare_v2(conn,
        'SELECT live_value(:tag)', -1, @other, nil) = SQLITE_OK);
  Check('bind with destructor',
        sqlite3_bind_text(other, 1, 'tag', -1, @StatementDestructor) = SQLITE_OK);
  Check('suspend with live result and auxdata', sqlite3_step(other) = SQLITE_ROW);
  otherBytes := sqlite3_stmt_status(other, SQLITE_STMTSTATUS_MEMUSED, 0);

  Check('prepare sorted query', sqlite3_prepare_v2(conn, sql, -1, @stmt, nil) = SQLITE_OK);
  Check('prepare C query', csq_prepare_v2(ref, sql, -1, oracle, tail) = SQLITE_OK);
  beforeBind := sqlite3_stmt_status(stmt, SQLITE_STMTSTATUS_MEMUSED, 0);
  Check('bind transient prefix', sqlite3_bind_text(stmt, 1, 'test', -1,
        SQLITE_TRANSIENT) = SQLITE_OK);
  Check('bind C prefix', csq_bind_text(oracle, 1, 'test', -1, Pointer(-1)) = SQLITE_OK);
  bytes := sqlite3_stmt_status(stmt, SQLITE_STMTSTATUS_MEMUSED, 1);
  refBytes := csq_stmt_status(oracle, SQLITE_STMTSTATUS_MEMUSED, 1);
  Check('MEMUSED includes transient binding', (beforeBind > 0) and (bytes > beforeBind));
  for i := 1 to 3 do begin
    cur := -1; hi := -1;
    Check('STMT_USED sums both VMs',
          (sqlite3_db_status(conn, SQLITE_DBSTATUS_STMT_USED, @cur, @hi, 1) = SQLITE_OK)
          and (cur = bytes + otherBytes) and (hi = 0) and (otherBytes > 0));
    Check('MEMUSED stable across steps',
          (sqlite3_stmt_status(stmt, SQLITE_STMTSTATUS_MEMUSED, 0) = bytes)
          and (csq_stmt_status(oracle, SQLITE_STMTSTATUS_MEMUSED, 0) = refBytes));
    Check('names survive measurement',
          (AnsiString(sqlite3_bind_parameter_name(stmt, 1)) = csq_bind_parameter_name(oracle, 1))
          and (AnsiString(sqlite3_column_name(stmt, 0)) = csq_column_name(oracle, 0)));
    Check('step after measurement ' + IntToStr(i),
          (csq_step(oracle) = SQLITE_ROW) and (sqlite3_step(stmt) = SQLITE_ROW)
          and (AnsiString(sqlite3_column_text(stmt, 0)) = csq_column_text(oracle, 0)));
    if i = 2 then
      Check('reset with binding', (sqlite3_reset(stmt) = SQLITE_OK)
            and (csq_reset(oracle) = SQLITE_OK));
  end;
  Check('finalize sorted query', sqlite3_finalize(stmt) = SQLITE_OK);
  Check('finalize C query', csq_finalize(oracle) = SQLITE_OK);
  Check('statement status C close', csq_close(ref) = SQLITE_OK);
  Check('only suspended VM remains',
        (sqlite3_db_status(conn, SQLITE_DBSTATUS_STMT_USED, @cur, @hi, 0) = SQLITE_OK)
        and (cur = otherBytes) and (sqlite3_next_stmt(conn, nil) = other));
  Check('measurement preserves result and callbacks',
        (stmtDestructors = 0) and (AnsiString(sqlite3_column_text(other, 0)) = 'live'));
  Check('finalize releases binding, result and auxdata once each',
        (sqlite3_finalize(other) = SQLITE_OK) and (stmtDestructors = 3));

  Check('register trigger memory', sqlite3_create_function(conn, 'stmt_memory', 0,
        SQLITE_UTF8, nil, @TriggerMemory, nil, nil) = SQLITE_OK);
  Check('create trigger', sqlite3_exec(conn,
        'CREATE TABLE t(x); CREATE TABLE log(n, msg);' +
        'CREATE TRIGGER ai AFTER INSERT ON t BEGIN ' +
        'INSERT INTO log VALUES(stmt_memory(), upper(new.x)||''!''); END;',
        nil, nil, nil) = SQLITE_OK);
  Check('prepare triggered INSERT', sqlite3_prepare_v2(conn,
        'INSERT INTO t VALUES(''ok'')', -1, @stmt, nil) = SQLITE_OK);
  bytes := sqlite3_stmt_status(stmt, SQLITE_STMTSTATUS_MEMUSED, 0);
  for i := 1 to 2 do begin
    Check('execute measured trigger', sqlite3_step(stmt) = SQLITE_DONE);
    Check('reset measured trigger', sqlite3_reset(stmt) = SQLITE_OK);
  end;
  Check('finalize trigger', sqlite3_finalize(stmt) = SQLITE_OK);
  Check('trigger counts parent and its own program once',
        RjCollectRows(conn, 'SELECT n,msg FROM log') =
        IntToStr(bytes) + '|OK!;' + IntToStr(bytes) + '|OK!');
  Check('STMT_USED after finalize',
        (sqlite3_db_status(conn, SQLITE_DBSTATUS_STMT_USED, @cur, @hi, 0) = SQLITE_OK)
        and (cur = 0));
  Check('statement status close', sqlite3_close(conn) = SQLITE_OK);
end;

procedure HeapLimitsTest;
const
  MiB = 1 shl 20;
var
  savedSoft, savedHard: i64;
begin
  savedSoft := sqlite3_soft_heap_limit64(-1);
  savedHard := sqlite3_hard_heap_limit64(-1);
  Check('soft_heap_limit64 init = 0', savedSoft = 0);
  Check('hard_heap_limit64 init = 0', savedHard = 0);
  try
    Check('soft_heap_limit64 set 1 MiB', sqlite3_soft_heap_limit64(MiB) = 0);
    Check('soft_heap_limit64 read back', sqlite3_soft_heap_limit64(-1) = MiB);
    sqlite3_soft_heap_limit(0);
    Check('soft_heap_limit(0) clears without a hard limit',
          sqlite3_soft_heap_limit64(-1) = 0);

    { malloc.c:109 — a zero request adopts the active hard limit. }
    Check('soft_heap_limit64 set 1 MiB again', sqlite3_soft_heap_limit64(MiB) = 0);
    Check('hard_heap_limit64 set 2 MiB', sqlite3_hard_heap_limit64(2 * MiB) = 0);
    Check('hard limit preserves lower soft limit', sqlite3_soft_heap_limit64(-1) = MiB);
    sqlite3_soft_heap_limit(0);
    Check('soft_heap_limit(0) adopts the 2 MiB hard limit',
          sqlite3_soft_heap_limit64(-1) = 2 * MiB);
    Check('hard_heap_limit64 clear returns 2 MiB',
          sqlite3_hard_heap_limit64(0) = 2 * MiB);
    Check('hard limit cleared', sqlite3_hard_heap_limit64(-1) = 0);
    Check('clearing hard limit clears soft limit', sqlite3_soft_heap_limit64(-1) = 0);
  finally
    sqlite3_hard_heap_limit64(savedHard);
    sqlite3_soft_heap_limit64(savedSoft);
  end;
end;

procedure Open16Test;
const
  fname8: AnsiString = ':memory:';
var
  db16: PTsqlite3;
  cdb16: Pcsq_db;
  buf16: array[0..31] of Byte;
  i, rc: i32;
begin
  FillChar(buf16, SizeOf(buf16), 0);
  for i := 1 to Length(fname8) do
    buf16[(i - 1) * 2] := Byte(fname8[i]);
  rc := sqlite3_open16(@buf16[0], @db16);
  Check('open16 :memory: OK', rc = SQLITE_OK);
  Check('open16 db non-nil', db16 <> nil);
  Check('open16 enc=UTF16LE', (db16 <> nil) and (db16^.enc = SQLITE_UTF16LE));
  if db16 <> nil then sqlite3_close(db16);

  rc := csq_open16(@buf16[0], cdb16);
  Check('csq_open16 :memory: OK', rc = SQLITE_OK);
  Check('csq_open16 db non-nil', cdb16 <> nil);
  if cdb16 <> nil then csq_close(cdb16);

  rc := sqlite3_open16(nil, @db16);
  Check('open16(nil) OK', rc = SQLITE_OK);
  if db16 <> nil then sqlite3_close(db16);

  rc := sqlite3_open16(@buf16[0], nil);
  Check('open16(nil ppDb) MISUSE', rc = SQLITE_MISUSE);
end;

{ ASCII string -> UTF-16LE byte buffer (NUL-terminated). }
procedure Ascii16(const s: AnsiString; out buf: array of Byte);
var i: i32;
begin
  FillChar(buf[0], Length(buf), 0);
  for i := 1 to Length(s) do
    if (i - 1) * 2 + 1 < Length(buf) then
      buf[(i - 1) * 2] := Byte(s[i]);
end;

function CollAlwaysEq(pUser: Pointer; n1: i32; p1: Pointer;
  n2: i32; p2: Pointer): i32; cdecl;
begin
  Result := 0;
end;

procedure FuncReturn42(ctx: Pointer; argc: i32; argv: Pointer); cdecl;
begin
  sqlite3_result_int(ctx, 42);
end;

var collNeededFires: i32 = 0;

procedure CollNeeded16Cb(pArg: Pointer; pDb: Pointer; eEnc: i32;
  zName16: Pointer); cdecl;
begin
  Inc(collNeededFires);
end;

procedure Utf16WrappersTest;
var
  db2: PTsqlite3;
  buf: array[0..63] of Byte;
  rc: i32;
  pStmt2: Pointer;
begin
  rc := sqlite3_open(':memory:', @db2);
  Check('utf16 wrappers: open', rc = SQLITE_OK);
  if rc <> SQLITE_OK then Exit;

  { sqlite3_create_collation16 }
  Ascii16('myc16', buf);
  rc := sqlite3_create_collation16(db2, @buf[0], SQLITE_UTF8, nil,
                                   @CollAlwaysEq);
  Check('create_collation16 OK', rc = SQLITE_OK);
  rc := sqlite3_create_collation16(nil, @buf[0], SQLITE_UTF8, nil,
                                   @CollAlwaysEq);
  Check('create_collation16(nil db) MISUSE', rc = SQLITE_MISUSE);
  rc := sqlite3_create_collation16(db2, nil, SQLITE_UTF8, nil,
                                   @CollAlwaysEq);
  Check('create_collation16(nil name) MISUSE', rc = SQLITE_MISUSE);

  { sqlite3_create_function16 }
  Ascii16('answer16', buf);
  rc := sqlite3_create_function16(db2, @buf[0], 0, SQLITE_UTF8, nil,
                                  @FuncReturn42, nil, nil);
  Check('create_function16 OK', rc = SQLITE_OK);
  rc := sqlite3_prepare_v2(db2, 'SELECT answer16()', -1, @pStmt2, nil);
  Check('prepare answer16()', rc = SQLITE_OK);
  if rc = SQLITE_OK then begin
    rc := sqlite3_step(pStmt2);
    Check('step answer16() ROW', rc = SQLITE_ROW);
    Check('answer16() = 42', sqlite3_column_int(pStmt2, 0) = 42);
    sqlite3_finalize(pStmt2);
  end;
  rc := sqlite3_create_function16(nil, @buf[0], 0, SQLITE_UTF8, nil,
                                  @FuncReturn42, nil, nil);
  Check('create_function16(nil db) MISUSE', rc = SQLITE_MISUSE);
  rc := sqlite3_create_function16(db2, nil, 0, SQLITE_UTF8, nil,
                                  @FuncReturn42, nil, nil);
  Check('create_function16(nil name) MISUSE', rc = SQLITE_MISUSE);

  { sqlite3_collation_needed16 }
  rc := sqlite3_collation_needed16(db2, nil, @CollNeeded16Cb);
  Check('collation_needed16 OK', rc = SQLITE_OK);
  Check('collation_needed16 installs xCollNeeded16',
        db2^.xCollNeeded16 = Pointer(@CollNeeded16Cb));
  Check('collation_needed16 clears xCollNeeded',
        db2^.xCollNeeded = nil);
  rc := sqlite3_collation_needed16(nil, nil, @CollNeeded16Cb);
  Check('collation_needed16(nil db) MISUSE', rc = SQLITE_MISUSE);

  sqlite3_close(db2);
end;

var
  db: PTsqlite3;
  rc: i32;
  rcs: i32;
  pStmt: Pointer;
  highwater: i64;
  zType, zColl: PAnsiChar;
  nn, pk, ai, mrc: i32;
  pPrev: Pointer;
  dsCur, dsHi, ccur, chi: i32;
  dsCur64, dsHi64: i64;
begin
  Check('libversion_number = 3053000',
        sqlite3_libversion_number = 3053000);
  Check('libversion non-nil',
        sqlite3_libversion <> nil);
  Check('sourceid non-nil',
        sqlite3_sourceid <> nil);
  Check('threadsafe = 1', sqlite3_threadsafe = 1);
  ErrorStringTest;
  { Compile-option enquiry — compare options shared with the linked
    C library, including the main.c:5178 identifier-boundary check. }
  Check('compileoption_used("sqlite_default_cache_size=-2000") matches C',
        sqlite3_compileoption_used('sqlite_default_cache_size=-2000') =
        csq_compileoption_used('sqlite_default_cache_size=-2000'));
  Check('compileoption_used("MAX_PAGE_COUNT=0xfffffffe") matches C',
        sqlite3_compileoption_used('MAX_PAGE_COUNT=0xfffffffe') =
        csq_compileoption_used('MAX_PAGE_COUNT=0xfffffffe'));
  Check('compileoption_used("MAX_PAGE") matches C',
        sqlite3_compileoption_used('MAX_PAGE') = csq_compileoption_used('MAX_PAGE'));
  Check('compileoption_used(nil) = 0',
        sqlite3_compileoption_used(nil) = 0);
  Check('compileoption_used("BOGUS_FLAG_XYZ") = 0',
        sqlite3_compileoption_used('BOGUS_FLAG_XYZ') = 0);
  Check('compileoption_used("SQLITE_BOGUS_FLAG_XYZ") = 0',
        sqlite3_compileoption_used('SQLITE_BOGUS_FLAG_XYZ') = 0);
  Check('compileoption_get(-1) = nil',
        sqlite3_compileoption_get(-1) = nil);
  Check('compileoption_get(0) <> nil',
        sqlite3_compileoption_get(0) <> nil);
  Check('compileoption_get(99999) = nil',
        sqlite3_compileoption_get(99999) = nil);
  Check('compileoption_used("THREADSAFE") = 1',
        sqlite3_compileoption_used('THREADSAFE') = 1);
  { The first option can vary by build, but out-of-range probes return nil. }
  Check('csq_compileoption_get(-1) = nil',
        csq_compileoption_get(-1) = nil);
  Check('csq_compileoption_used(nil) = 0',
        csq_compileoption_used(nil) = 0);
  Check('sleep(1) returns >= 0', sqlite3_sleep(1) >= 0);
  Check('release_memory(0) = 0', sqlite3_release_memory(0) = 0);
  highwater := sqlite3_memory_highwater(0);
  Check('memory_highwater >= 0', highwater >= 0);
  Check('msize(nil) = 0', sqlite3_msize(nil) = 0);

  { Connection-level. }
  rc := sqlite3_open(':memory:', @db);
  Check('open :memory:', rc = SQLITE_OK);

  Check('autocommit=1 fresh', sqlite3_get_autocommit(db) = 1);
  Check('errcode=OK fresh', sqlite3_errcode(db) = SQLITE_OK);
  Check('extended_errcode=OK', sqlite3_extended_errcode(db) = SQLITE_OK);
  Check('system_errno=0', sqlite3_system_errno(db) = 0);
  Check('changes=0 fresh', sqlite3_changes(db) = 0);
  Check('total_changes=0 fresh', sqlite3_total_changes(db) = 0);
  Check('last_insert_rowid=0 fresh', sqlite3_last_insert_rowid(db) = 0);
  Check('is_interrupted=0', sqlite3_is_interrupted(db) = 0);
  sqlite3_interrupt(db);
  Check('is_interrupted=1 after interrupt',
        sqlite3_is_interrupted(db) = 1);
  db^.u1.isInterrupted := 0;

  { progress_handler — set, verify db fields, then clear. }
  sqlite3_progress_handler(db, 50, @ProgressCb, Pointer(PtrUInt($BEEF)));
  Check('progress nProgressOps=50', db^.nProgressOps = 50);
  Check('progress xProgress set', db^.xProgress = @ProgressCb);
  Check('progress pProgressArg set',
        db^.pProgressArg = Pointer(PtrUInt($BEEF)));
  sqlite3_progress_handler(db, 0, nil, nil);
  Check('progress cleared (nOps=0)', db^.xProgress = nil);
  Check('progress nProgressOps=0', db^.nProgressOps = 0);
  Check('progress pProgressArg=nil', db^.pProgressArg = nil);
  sqlite3_progress_handler(nil, 1, @ProgressCb, nil);  { nil-db no-op }

  sqlite3_set_last_insert_rowid(db, 1234);
  Check('set_last_insert_rowid stores',
        sqlite3_last_insert_rowid(db) = 1234);

  rc := sqlite3_extended_result_codes(db, 1);
  Check('extended_result_codes(on)', rc = SQLITE_OK);
  rc := sqlite3_extended_result_codes(db, 0);
  Check('extended_result_codes(off)', rc = SQLITE_OK);

  Check('db_readonly main = 0', sqlite3_db_readonly(db, 'main') = 0);
  Check('db_readonly nil = 0', sqlite3_db_readonly(db, nil) = 0);
  Check('db_readonly bogus = -1',
        sqlite3_db_readonly(db, 'no_such_db') = -1);

  { db_filename — :memory: db reports empty path; bogus name returns nil. }
  Check('db_filename main not nil',
        sqlite3_db_filename(db, 'main') <> nil);
  Check('db_filename main = ""',
        (sqlite3_db_filename(db, 'main') <> nil) and
        (sqlite3_db_filename(db, 'main')^ = #0));
  Check('db_filename nil = ""',
        (sqlite3_db_filename(db, nil) <> nil) and
        (sqlite3_db_filename(db, nil)^ = #0));
  Check('db_filename bogus = nil',
        sqlite3_db_filename(db, 'no_such_db') = nil);

  { txn_state — fresh connection has no transaction on any attached db. }
  Check('txn_state main = NONE',
        sqlite3_txn_state(db, 'main') = 0);
  Check('txn_state nil(any) = NONE',
        sqlite3_txn_state(db, nil) = 0);
  Check('txn_state bogus = -1',
        sqlite3_txn_state(db, 'no_such_db') = -1);
  Check('txn_state(nil db) = -1',
        sqlite3_txn_state(nil, nil) = -1);

  { error_offset — no error pending → -1. }
  Check('error_offset fresh = -1',
        sqlite3_error_offset(db) = -1);
  Check('error_offset(nil) = -1',
        sqlite3_error_offset(nil) = -1);

  { sqlite3_limit — get current, set, reread, clamp behaviour. }
  Check('limit LENGTH default = 1e9',
        sqlite3_limit(db, 0, -1) = 1000000000);
  Check('limit LENGTH set 50000',
        sqlite3_limit(db, 0, 50000) = 1000000000);
  Check('limit LENGTH read back',
        sqlite3_limit(db, 0, -1) = 50000);
  { ../sqlite3/test/sqllimits1.test 5.20-21 at the limit above. The
    expanded date and final literal must leave room for the terminator. }
  Check('strftime literal fits below LENGTH',
        sqlite3_exec(db, 'SELECT strftime(''%Y-%m-%d '' || printf(''%049988d'',0),''2008-01-02'')',
                     nil, nil, nil) = SQLITE_OK);
  Check('strftime literal needs a terminator at LENGTH',
        sqlite3_exec(db, 'SELECT strftime(''%Y-%m-%d '' || printf(''%049989d'',0),''2008-01-02'')',
                     nil, nil, nil) = SQLITE_TOOBIG);
  { sqliteLimit.h:26, main.c:3035 — SQLITE_MIN_LENGTH is 30. }
  Check('limit LENGTH set 1 returns previous value',
        sqlite3_limit(db, 0, 1) = 50000);
  Check('limit LENGTH read back minimum = 30',
        sqlite3_limit(db, 0, -1) = 30);
  { Out-of-range limitId. }
  Check('limit bogus id = -1',
        sqlite3_limit(db, 999, -1) = -1);
  Check('limit nil db = -1',
        sqlite3_limit(nil, 0, -1) = -1);
  { Hard-cap: passing huge value clamps to aHardLimit. }
  Check('limit LENGTH clamp big returns previous minimum',
        sqlite3_limit(db, 0, $7FFFFFFF) = 30);
  Check('limit LENGTH clamped read',
        sqlite3_limit(db, 0, -1) = 1000000000);

  HeapLimitsTest;

  { Misuse / nil paths. }
  Check('errcode(nil) = NOMEM', sqlite3_errcode(nil) = SQLITE_NOMEM);
  Check('changes(nil) = 0', sqlite3_changes(nil) = 0);
  Check('autocommit(nil) = 0', sqlite3_get_autocommit(nil) = 0);

  { Phase 8.2.1 — sqlite3_stmt_busy / _readonly. }
  Check('stmt_busy(nil) = 0',     sqlite3_stmt_busy(nil) = 0);
  Check('stmt_readonly(nil) = 1', sqlite3_stmt_readonly(nil) = 1);
  pStmt := nil;
  rcs := sqlite3_prepare_v2(db, 'SELECT 1', -1, @pStmt, nil);
  Check('prepare SELECT 1', rcs = SQLITE_OK);
  Check('stmt_readonly(SELECT 1) = 1', sqlite3_stmt_readonly(pStmt) = 1);
  Check('stmt_busy fresh = 0',         sqlite3_stmt_busy(pStmt) = 0);
  rcs := sqlite3_step(pStmt);
  Check('step -> ROW',                 rcs = SQLITE_ROW);
  Check('stmt_busy mid-run = 1',       sqlite3_stmt_busy(pStmt) = 1);
  rcs := sqlite3_step(pStmt);
  Check('step -> DONE',                rcs = SQLITE_DONE);
  Check('stmt_busy after DONE = 0',    sqlite3_stmt_busy(pStmt) = 0);
  sqlite3_finalize(pStmt);

  { Phase 8.2.1 — sqlite3_stmt_status. }
  Check('stmt_status(nil) = 0', sqlite3_stmt_status(nil, 0, 0) = 0);
  pStmt := nil;
  rcs := sqlite3_prepare_v2(db, 'SELECT 1', -1, @pStmt, nil);
  Check('stmt_status prepare', rcs = SQLITE_OK);
  Check('stmt_status bad op = 0',
        sqlite3_stmt_status(pStmt, -1, 0) = 0);
  Check('stmt_status RUN fresh = 0',
        sqlite3_stmt_status(pStmt, SQLITE_STMTSTATUS_RUN, 0) = 0);
  rcs := sqlite3_step(pStmt);
  Check('stmt_status step ROW', rcs = SQLITE_ROW);
  rcs := sqlite3_step(pStmt);
  Check('stmt_status step DONE', rcs = SQLITE_DONE);
  Check('stmt_status RUN after step >= 1',
        sqlite3_stmt_status(pStmt, SQLITE_STMTSTATUS_RUN, 0) >= 1);
  Check('stmt_status VM_STEP after step >= 1',
        sqlite3_stmt_status(pStmt, SQLITE_STMTSTATUS_VM_STEP, 0) >= 1);
  Check('stmt_status VM_STEP reset returns >=1 then 0',
        (sqlite3_stmt_status(pStmt, SQLITE_STMTSTATUS_VM_STEP, 1) >= 1)
        and (sqlite3_stmt_status(pStmt, SQLITE_STMTSTATUS_VM_STEP, 0) = 0));
  sqlite3_finalize(pStmt);

  { Phase 8.2.1 — sqlite3_stmt_explain. }
  Check('stmt_explain(nil) = MISUSE', sqlite3_stmt_explain(nil, 0) = SQLITE_MISUSE);
  pStmt := nil;
  rcs := sqlite3_prepare_v2(db, 'SELECT 1', -1, @pStmt, nil);
  Check('stmt_explain prepare', rcs = SQLITE_OK);
  Check('stmt_explain bad mode -1 = ERROR',
        sqlite3_stmt_explain(pStmt, -1) = SQLITE_ERROR);
  Check('stmt_explain bad mode 3 = ERROR',
        sqlite3_stmt_explain(pStmt, 3) = SQLITE_ERROR);
  Check('stmt_explain mode 0 (already 0) = OK',
        sqlite3_stmt_explain(pStmt, 0) = SQLITE_OK);
  sqlite3_finalize(pStmt);

  { Phase 8.3.2 — sqlite3_value_numeric_type / _encoding. }
  pStmt := nil;
  rcs := sqlite3_prepare_v2(db, 'SELECT ''42''', -1, @pStmt, nil);
  Check('prepare ''42''', rcs = SQLITE_OK);
  rcs := sqlite3_step(pStmt);
  Check('step text 42 -> ROW', rcs = SQLITE_ROW);
  Check('value_type text = TEXT',
        sqlite3_value_type(sqlite3_column_value(pStmt, 0)) = SQLITE_TEXT);
  Check('value_numeric_type text(''42'') = INTEGER',
        sqlite3_value_numeric_type(sqlite3_column_value(pStmt, 0))
          = SQLITE_INTEGER);
  Check('value_encoding = UTF8',
        sqlite3_value_encoding(sqlite3_column_value(pStmt, 0)) = SQLITE_UTF8);
  Check('value_encoding(nil) = UTF8',
        sqlite3_value_encoding(nil) = SQLITE_UTF8);
  sqlite3_finalize(pStmt);

  { Phase 8.3.1 — sqlite3_bind_zeroblob / _zeroblob64. }
  Check('bind_zeroblob(nil) = MISUSE',
        sqlite3_bind_zeroblob(nil, 1, 8) = SQLITE_MISUSE);
  Check('bind_zeroblob64(nil) = MISUSE',
        sqlite3_bind_zeroblob64(nil, 1, 8) = SQLITE_MISUSE);
  pStmt := nil;
  rcs := sqlite3_prepare_v2(db, 'SELECT 1', -1, @pStmt, nil);
  Check('bind_zeroblob no-params = RANGE',
        sqlite3_bind_zeroblob(pStmt, 1, 8) = SQLITE_RANGE);
  Check('bind_zeroblob64 over-LENGTH = TOOBIG',
        sqlite3_bind_zeroblob64(pStmt, 1, u64(2) shl 40) = SQLITE_TOOBIG);
  sqlite3_finalize(pStmt);

  { Phase 8.3.1 — sqlite3_bind_blob64 / _text64 / _text16 round-trips. }
  pStmt := nil;
  rcs := sqlite3_prepare_v2(db, 'SELECT ?', -1, @pStmt, nil);
  Check('prep SELECT ? for blob64', rcs = SQLITE_OK);
  Check('bind_blob64 rc=OK',
        sqlite3_bind_blob64(pStmt, 1, PAnsiChar('xyz'), 3, SQLITE_TRANSIENT)
          = SQLITE_OK);
  Check('step blob64 ROW', sqlite3_step(pStmt) = SQLITE_ROW);
  Check('column_bytes(blob64) = 3', sqlite3_column_bytes(pStmt, 0) = 3);
  Check('value_type(blob64) = BLOB',
        sqlite3_value_type(sqlite3_column_value(pStmt, 0)) = SQLITE_BLOB);
  sqlite3_finalize(pStmt);

  pStmt := nil;
  rcs := sqlite3_prepare_v2(db, 'SELECT ?', -1, @pStmt, nil);
  Check('prep SELECT ? for text64', rcs = SQLITE_OK);
  Check('bind_text64 utf8 rc=OK',
        sqlite3_bind_text64(pStmt, 1, 'hello', 5, SQLITE_TRANSIENT,
                            SQLITE_UTF8) = SQLITE_OK);
  Check('step text64 ROW', sqlite3_step(pStmt) = SQLITE_ROW);
  Check('column_bytes(text64) = 5', sqlite3_column_bytes(pStmt, 0) = 5);
  Check('value_type(text64) = TEXT',
        sqlite3_value_type(sqlite3_column_value(pStmt, 0)) = SQLITE_TEXT);
  sqlite3_finalize(pStmt);

  { bind_blob64 nil-stmt MISUSE guard. }
  Check('bind_blob64(nil) = MISUSE',
        sqlite3_bind_blob64(nil, 1, PAnsiChar('z'), 1, SQLITE_STATIC)
          = SQLITE_MISUSE);
  Check('bind_text64(nil) = MISUSE',
        sqlite3_bind_text64(nil, 1, 'z', 1, SQLITE_STATIC, SQLITE_UTF8)
          = SQLITE_MISUSE);
  Check('bind_text16(nil) = MISUSE',
        sqlite3_bind_text16(nil, 1, PAnsiChar('z'), 2, SQLITE_STATIC)
          = SQLITE_MISUSE);

  { Host-parameter round-trip — verifies sqlite3VdbeMakeReady aVar/nVar
    propagation (vdbeaux.c:2714/2737-2738).  Single `?`, indexed `?N`,
    and named `:`/`@`/`$` forms all flow through OP_Variable. }
  pStmt := nil;
  rcs := sqlite3_prepare_v2(db, 'SELECT ?', -1, @pStmt, nil);
  Check('prep SELECT ?', rcs = SQLITE_OK);
  Check('bind_parameter_count(SELECT ?) = 1',
        sqlite3_bind_parameter_count(pStmt) = 1);
  Check('bind_int rc=OK', sqlite3_bind_int(pStmt, 1, 42) = SQLITE_OK);
  Check('step ROW',       sqlite3_step(pStmt) = SQLITE_ROW);
  Check('column_int = 42', sqlite3_column_int(pStmt, 0) = 42);
  sqlite3_finalize(pStmt);

  pStmt := nil;
  rcs := sqlite3_prepare_v2(db, 'SELECT :a + :b', -1, @pStmt, nil);
  Check('prep SELECT :a + :b', rcs = SQLITE_OK);
  Check('bind_parameter_count(:a,:b) = 2',
        sqlite3_bind_parameter_count(pStmt) = 2);
  sqlite3_bind_int(pStmt, 1, 3);
  sqlite3_bind_int(pStmt, 2, 4);
  Check('step :a+:b ROW', sqlite3_step(pStmt) = SQLITE_ROW);
  Check('column_int(:a+:b) = 7', sqlite3_column_int(pStmt, 0) = 7);
  { Phase 8.3.1 — sqlite3_bind_parameter_name / _index round-trip. }
  Check('parameter_name(:a)',
        StrComp(sqlite3_bind_parameter_name(pStmt, 1), ':a') = 0);
  Check('parameter_name(:b)',
        StrComp(sqlite3_bind_parameter_name(pStmt, 2), ':b') = 0);
  Check('parameter_name(out-of-range)',
        sqlite3_bind_parameter_name(pStmt, 3) = nil);
  Check('parameter_index(:a) = 1',
        sqlite3_bind_parameter_index(pStmt, ':a') = 1);
  Check('parameter_index(:b) = 2',
        sqlite3_bind_parameter_index(pStmt, ':b') = 2);
  Check('parameter_index(:zzz) = 0 (absent)',
        sqlite3_bind_parameter_index(pStmt, ':zzz') = 0);
  Check('parameter_name(nil stmt) = nil',
        sqlite3_bind_parameter_name(nil, 1) = nil);
  Check('parameter_index(nil stmt) = 0',
        sqlite3_bind_parameter_index(nil, ':a') = 0);
  sqlite3_finalize(pStmt);

  { De-duplication: ":x + :x" should resolve to 1 wildcard slot. }
  pStmt := nil;
  rcs := sqlite3_prepare_v2(db, 'SELECT :x + :x', -1, @pStmt, nil);
  Check('prep SELECT :x + :x', rcs = SQLITE_OK);
  Check('bind_parameter_count(:x dedup) = 1',
        sqlite3_bind_parameter_count(pStmt) = 1);
  Check('parameter_index(:x dedup) = 1',
        sqlite3_bind_parameter_index(pStmt, ':x') = 1);
  Check('parameter_name(:x dedup)',
        StrComp(sqlite3_bind_parameter_name(pStmt, 1), ':x') = 0);
  sqlite3_bind_int(pStmt, 1, 5);
  Check('step :x+:x ROW', sqlite3_step(pStmt) = SQLITE_ROW);
  Check('column_int(:x+:x) = 10', sqlite3_column_int(pStmt, 0) = 10);
  sqlite3_finalize(pStmt);

  { ?N anonymous wildcards: name should be NULL. }
  pStmt := nil;
  rcs := sqlite3_prepare_v2(db, 'SELECT ?, ?', -1, @pStmt, nil);
  Check('prep SELECT ?, ?', rcs = SQLITE_OK);
  Check('parameter_name(?) = nil',
        sqlite3_bind_parameter_name(pStmt, 1) = nil);
  sqlite3_finalize(pStmt);

  { Phase 8.3.2 — sqlite3_value_bytes16 / sqlite3_column_bytes16.
    For an N-char ASCII text source, the UTF-16 byte count is 2*N.  The
    helper converts in place via valueToText, so a follow-up
    sqlite3_value_bytes (UTF-8) reflects the new in-memory encoding. }
  pStmt := nil;
  rcs := sqlite3_prepare_v2(db, 'SELECT ''hi''', -1, @pStmt, nil);
  Check('prep SELECT ''hi''', rcs = SQLITE_OK);
  rcs := sqlite3_step(pStmt);
  Check('step ''hi'' ROW', rcs = SQLITE_ROW);
  Check('column_bytes(''hi'') = 2',
        sqlite3_column_bytes(pStmt, 0) = 2);
  Check('column_bytes16(''hi'') = 4',
        sqlite3_column_bytes16(pStmt, 0) = 4);
  Check('value_bytes16 on column = 4',
        sqlite3_value_bytes16(sqlite3_column_value(pStmt, 0)) = 4);
  sqlite3_finalize(pStmt);

  { Phase 8.4.1 — sqlite3_autovacuum_pages.  Setter only; verify the
    callback / arg / destructor slots populate, then clear via nil/nil. }
  Check('autovacuum_pages set = OK',
        sqlite3_autovacuum_pages(db, nil, Pointer(PtrUInt($DEAD)), nil)
          = SQLITE_OK);
  Check('autovacuum_pages pArg stored',
        db^.pAutovacPagesArg = Pointer(PtrUInt($DEAD)));
  Check('autovacuum_pages clear = OK',
        sqlite3_autovacuum_pages(db, nil, nil, nil) = SQLITE_OK);
  Check('autovacuum_pages pArg cleared',
        db^.pAutovacPagesArg = nil);
  Check('autovacuum_pages(nil db) = MISUSE',
        sqlite3_autovacuum_pages(nil, nil, nil, nil) = SQLITE_MISUSE);

  { Phase 8.4.1 — sqlite3_overload_function.  Registering an unknown
    name installs a stub; calling it via SQL yields a runtime error
    "unable to use function NAME ...". }
  Check('overload_function ok',
        sqlite3_overload_function(db, 'my_overload', 1) = SQLITE_OK);
  pStmt := nil;
  rcs := sqlite3_prepare_v2(db, 'SELECT my_overload(1)', -1, @pStmt, nil);
  Check('prep SELECT my_overload(1)', rcs = SQLITE_OK);
  rcs := sqlite3_step(pStmt);
  Check('step my_overload -> ERROR', rcs = SQLITE_ERROR);
  sqlite3_finalize(pStmt);
  Check('overload_function(nil db) = MISUSE',
        sqlite3_overload_function(nil, 'x', 1) = SQLITE_MISUSE);
  Check('overload_function(nil name) = MISUSE',
        sqlite3_overload_function(db, nil, 1) = SQLITE_MISUSE);
  Check('overload_function(nArg=-3) = MISUSE',
        sqlite3_overload_function(db, 'x', -3) = SQLITE_MISUSE);

  { Phase 8.9.2 — sqlite3_enable_shared_cache (omit-stub: always OK). }
  Check('enable_shared_cache(0) = OK',
        sqlite3_enable_shared_cache(0) = SQLITE_OK);
  Check('enable_shared_cache(1) = OK',
        sqlite3_enable_shared_cache(1) = SQLITE_OK);

  { Phase 8.9.2 — sqlite3_activate_cerod is a deprecated no-op stub. }
  sqlite3_activate_cerod(nil);
  sqlite3_activate_cerod('test-key');
  Check('activate_cerod no-op survived', 1 = 1);

  { Phase 8.4.1 — sqlite3_setlk_timeout.  No-op under OMIT_SETLK_TIMEOUT,
    but the C MISUSE / RANGE guards still apply. }
  Check('setlk_timeout(db, 100) = OK',
        sqlite3_setlk_timeout(db, 100, 0) = SQLITE_OK);
  Check('setlk_timeout(db, -1) = OK',
        sqlite3_setlk_timeout(db, -1, 0) = SQLITE_OK);
  Check('setlk_timeout(db, -2) = RANGE',
        sqlite3_setlk_timeout(db, -2, 0) = SQLITE_RANGE);
  Check('setlk_timeout(nil, 1) = MISUSE',
        sqlite3_setlk_timeout(nil, 1, 0) = SQLITE_MISUSE);

  { Phase 8.1.1 — sqlite3_db_release_memory / sqlite3_db_cacheflush. }
  Check('db_release_memory = OK',  sqlite3_db_release_memory(db)   = SQLITE_OK);
  Check('db_release_memory(nil) = MISUSE',
        sqlite3_db_release_memory(nil)  = SQLITE_MISUSE);
  Check('db_cacheflush = OK',      sqlite3_db_cacheflush(db)       = SQLITE_OK);
  Check('db_cacheflush(nil) = MISUSE',
        sqlite3_db_cacheflush(nil)      = SQLITE_MISUSE);

  { Phase 8.1.1 — sqlite3_db_status / sqlite3_db_status64. }
  begin
    Check('db_status(nil, …) = MISUSE',
          sqlite3_db_status(nil, SQLITE_DBSTATUS_LOOKASIDE_USED,
                            @dsCur, @dsHi, 0) = SQLITE_MISUSE);
    Check('db_status(db, …, nil, nil) = MISUSE',
          sqlite3_db_status(db, SQLITE_DBSTATUS_LOOKASIDE_USED,
                            nil, nil, 0) = SQLITE_MISUSE);
    Check('db_status(db, BAD_OP) = ERROR',
          sqlite3_db_status(db, 999, @dsCur, @dsHi, 0) = SQLITE_ERROR);
    dsCur := -1; dsHi := -1;
    Check('db_status LOOKASIDE_USED OK',
          sqlite3_db_status(db, SQLITE_DBSTATUS_LOOKASIDE_USED,
                            @dsCur, @dsHi, 0) = SQLITE_OK);
    Check('db_status LOOKASIDE_USED current >= 0', dsCur >= 0);
    dsCur := -1; dsHi := -1;
    Check('db_status DEFERRED_FKS OK',
          sqlite3_db_status(db, SQLITE_DBSTATUS_DEFERRED_FKS,
                            @dsCur, @dsHi, 0) = SQLITE_OK);
    Check('db_status DEFERRED_FKS = 0', dsCur = 0);
    Check('db_status DEFERRED_FKS hwm = 0', dsHi = 0);
    dsCur := -1; dsHi := -1;
    Check('db_status CACHE_USED OK',
          sqlite3_db_status(db, SQLITE_DBSTATUS_CACHE_USED,
                            @dsCur, @dsHi, 0) = SQLITE_OK);
    Check('db_status CACHE_USED hwm = 0', dsHi = 0);
    dsCur := -1; dsHi := -1;
    Check('db_status CACHE_HIT OK',
          sqlite3_db_status(db, SQLITE_DBSTATUS_CACHE_HIT,
                            @dsCur, @dsHi, 0) = SQLITE_OK);
    Check('db_status CACHE_HIT hwm = 0', dsHi = 0);
    dsCur64 := -1; dsHi64 := -1;
    Check('db_status64 LOOKASIDE_USED OK',
          sqlite3_db_status64(db, SQLITE_DBSTATUS_LOOKASIDE_USED,
                              @dsCur64, @dsHi64, 0) = SQLITE_OK);
    { Differential parity vs C reference for op + nil-arg shape. }
    ccur := 0; chi := 0;
    Check('csq_db_status nil = MISUSE',
          csq_db_status(nil, SQLITE_DBSTATUS_LOOKASIDE_USED,
                        @ccur, @chi, 0) = SQLITE_MISUSE);
  end;

  { Phase 8.4.1 — sqlite3_table_column_metadata.  Create a table with
    a known schema, then inspect column metadata.  The Pas port has no
    on-disk schema reload, but in-process pTab is populated by
    CREATE TABLE so the lookup goes through sqlite3FindTable. }
  begin
    Check('exec CREATE TABLE',
          sqlite3_exec(db,
            'CREATE TABLE tcm(' +
              'a INTEGER PRIMARY KEY AUTOINCREMENT, ' +
              'b TEXT NOT NULL COLLATE NOCASE, ' +
              'c REAL)',
            nil, nil, nil) = SQLITE_OK);
    zType := nil; zColl := nil; nn := -1; pk := -1; ai := -1;
      mrc := sqlite3_table_column_metadata(db, nil,
               'tcm', 'a', @zType, @zColl, @nn, @pk, @ai);
      Check('metadata a OK', mrc = SQLITE_OK);
      Check('metadata a type=INTEGER',
            (zType <> nil) and (StrComp(zType, 'INTEGER') = 0));
      Check('metadata a coll=BINARY',
            (zColl <> nil) and (StrComp(zColl, 'BINARY') = 0));
      Check('metadata a primarykey=1', pk = 1);
      Check('metadata a autoinc=1',    ai = 1);

      zType := nil; zColl := nil; nn := -1; pk := -1; ai := -1;
      mrc := sqlite3_table_column_metadata(db, nil,
               'tcm', 'b', @zType, @zColl, @nn, @pk, @ai);
      Check('metadata b OK', mrc = SQLITE_OK);
      Check('metadata b type=TEXT',
            (zType <> nil) and (StrComp(zType, 'TEXT') = 0));
      Check('metadata b coll=NOCASE',
            (zColl <> nil) and (StrComp(zColl, 'NOCASE') = 0));
      Check('metadata b notnull=1', nn = 1);
      Check('metadata b primarykey=0', pk = 0);
      Check('metadata b autoinc=0',    ai = 0);

      zType := nil;
      mrc := sqlite3_table_column_metadata(db, nil,
               'tcm', 'rowid', @zType, nil, nil, @pk, nil);
      Check('metadata rowid OK', mrc = SQLITE_OK);
      Check('metadata rowid type=INTEGER',
            (zType <> nil) and (StrComp(zType, 'INTEGER') = 0));
      Check('metadata rowid pk=1', pk = 1);

      mrc := sqlite3_table_column_metadata(db, nil,
               'tcm', 'nosuch', nil, nil, nil, nil, nil);
      Check('metadata nosuch col = ERROR', mrc = SQLITE_ERROR);

      mrc := sqlite3_table_column_metadata(db, nil,
               'nosuch_tbl', nil, nil, nil, nil, nil, nil);
      Check('metadata nosuch tbl = ERROR', mrc = SQLITE_ERROR);

      mrc := sqlite3_table_column_metadata(nil, nil,
               'tcm', 'a', nil, nil, nil, nil, nil);
      Check('metadata(nil db) = MISUSE', mrc = SQLITE_MISUSE);

      mrc := sqlite3_table_column_metadata(db, nil,
               nil, nil, nil, nil, nil, nil, nil);
      Check('metadata(nil tbl) = MISUSE', mrc = SQLITE_MISUSE);
  end;

  { sqlite3_set_clientdata / sqlite3_get_clientdata — named pointer slots. }
  begin
    pA := Pointer(PtrUInt($DEAD0001));
    pB := Pointer(PtrUInt($DEAD0002));

    Check('clientdata get(empty) = nil',
          sqlite3_get_clientdata(db, 'k1') = nil);

    Check('clientdata set k1=A',
          sqlite3_set_clientdata(db, 'k1', pA, nil) = SQLITE_OK);
    got := sqlite3_get_clientdata(db, 'k1');
    Check('clientdata get k1 = A', got = pA);

    Check('clientdata set k2=B',
          sqlite3_set_clientdata(db, 'k2', pB, nil) = SQLITE_OK);
    Check('clientdata get k2 = B',
          sqlite3_get_clientdata(db, 'k2') = pB);
    Check('clientdata get k1 still A',
          sqlite3_get_clientdata(db, 'k1') = pA);

    { Replace k1's value. }
    Check('clientdata set k1=B (replace)',
          sqlite3_set_clientdata(db, 'k1', pB, nil) = SQLITE_OK);
    Check('clientdata get k1 = B',
          sqlite3_get_clientdata(db, 'k1') = pB);

    { Remove k1. }
    Check('clientdata clear k1',
          sqlite3_set_clientdata(db, 'k1', nil, nil) = SQLITE_OK);
    Check('clientdata get k1 = nil after clear',
          sqlite3_get_clientdata(db, 'k1') = nil);
    { k2 still present. }
    Check('clientdata get k2 still B after k1 clear',
          sqlite3_get_clientdata(db, 'k2') = pB);

    { Remove non-existent key. }
    Check('clientdata clear nonexistent OK',
          sqlite3_set_clientdata(db, 'nope', nil, nil) = SQLITE_OK);

    { Misuse guards. }
    Check('clientdata get(nil name) = nil',
          sqlite3_get_clientdata(db, nil) = nil);

    { Destructor on replace + on close. }
    destrFires := 0;
    Check('clientdata set kd=A +destr',
          sqlite3_set_clientdata(db, 'kd', pA, @ClientDataDestrCb) = SQLITE_OK);
    Check('clientdata destr not yet fired', destrFires = 0);
    Check('clientdata replace kd=B fires destr',
          sqlite3_set_clientdata(db, 'kd', pB, @ClientDataDestrCb) = SQLITE_OK);
    Check('clientdata destr fired once on replace', destrFires = 1);
    { kd remains installed; sqlite3_close should fire it. }
    Check('clientdata install kp=A +destr',
          sqlite3_set_clientdata(db, 'kp', pA, @ClientDataDestrCb) = SQLITE_OK);
  end;

  { sqlite3_file_control — opcode dispatch. }
  begin
    pA := nil;
    Check('file_control FILE_POINTER on main',
          sqlite3_file_control(db, 'main', SQLITE_FCNTL_FILE_POINTER, @pA) = SQLITE_OK);
    Check('file_control FILE_POINTER returned non-nil', pA <> nil);
    pA := nil;
    Check('file_control VFS_POINTER on nil-name',
          sqlite3_file_control(db, nil, SQLITE_FCNTL_VFS_POINTER, @pA) = SQLITE_OK);
    Check('file_control VFS_POINTER returned non-nil', pA <> nil);
    Check('file_control on unknown schema -> ERROR',
          sqlite3_file_control(db, 'nosuch', SQLITE_FCNTL_FILE_POINTER, @pA) = SQLITE_ERROR);
    Check('file_control nil-db -> MISUSE',
          sqlite3_file_control(nil, nil, SQLITE_FCNTL_FILE_POINTER, @pA) = SQLITE_MISUSE);
  end;

  { Phase 8.7.1 — WAL public-API entry points (no WAL open on :memory:,
    so checkpoint is a no-op but the API surface must validate inputs). }
  begin
    Check('wal_autocheckpoint(1000) OK',
          sqlite3_wal_autocheckpoint(db, 1000) = SQLITE_OK);
    Check('wal_autocheckpoint installed xWalCallback',
          db^.xWalCallback <> nil);
    Check('wal_autocheckpoint pWalArg=1000',
          PtrUInt(db^.pWalArg) = 1000);
    Check('wal_autocheckpoint(0) clears',
          sqlite3_wal_autocheckpoint(db, 0) = SQLITE_OK);
    Check('wal_autocheckpoint xWalCallback=nil',
          db^.xWalCallback = nil);
    pPrev := sqlite3_wal_hook(db, @WalHookCb, Pointer(PtrUInt($AB)));
    Check('wal_hook prev=nil first time', pPrev = nil);
    Check('wal_hook installed', db^.xWalCallback <> nil);
    pPrev := sqlite3_wal_hook(db, nil, nil);
    Check('wal_hook prev=$AB', PtrUInt(pPrev) = $AB);
    Check('wal_hook cleared', db^.xWalCallback = nil);
    Check('wal_autocheckpoint(nil db) MISUSE',
          sqlite3_wal_autocheckpoint(nil, 100) = SQLITE_MISUSE);
    rcs := sqlite3_wal_checkpoint(db, nil);
    { :memory: has no WAL so the call is a no-op modulo any open read txn
      from prior schema lookups -> SQLITE_OK or SQLITE_LOCKED both acceptable. }
    Check('wal_checkpoint(nil zDb) OK or LOCKED',
          (rcs = SQLITE_OK) or (rcs = SQLITE_LOCKED));
    Check('wal_checkpoint_v2(bad eMode) MISUSE',
          sqlite3_wal_checkpoint_v2(db, nil, 99, nil, nil) = SQLITE_MISUSE);
    Check('wal_checkpoint(nosuch db) ERROR',
          sqlite3_wal_checkpoint(db, 'no_such_db') = SQLITE_ERROR);
    Check('wal_checkpoint_v2(nil db) MISUSE',
          sqlite3_wal_checkpoint_v2(nil, nil, SQLITE_CHECKPOINT_PASSIVE,
                                    nil, nil) = SQLITE_MISUSE);
  end;

  rc := sqlite3_close(db);
  Check('close', rc = SQLITE_OK);
  Check('clientdata destrs fired on close', destrFires = 3);

  SchemaStatusTest;
  SchemaReloadTest;
  StatementStatusTest;

  { sqlite3_open16 — UTF-16NATIVE filename. }
  Open16Test;

  { UTF-16 wrappers for create_collation / create_function / collation_needed. }
  Utf16WrappersTest;

  Writeln;
  Writeln('Results: ', pass, ' passed, ', fail, ' failed');
  if fail <> 0 then Halt(1);
end.
