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
program DiagColName;

uses
  SysUtils,
  passqlite3types, passqlite3util, passqlite3vdbe,
  passqlite3codegen, passqlite3main, csqlite3;

var
  db: PTsqlite3;
  ref: Pcsq_db;
  ok: i32 = 0;
  total: i32 = 0;

procedure Setup(const sql: AnsiString);
var
  err: PAnsiChar;
begin
  if (sqlite3_exec(db, PAnsiChar(sql), nil, nil, nil) <> SQLITE_OK) or
     (csq_exec(ref, PAnsiChar(sql), nil, nil, err) <> SQLITE_OK) then
  begin
    WriteLn('FAIL setup ', sql);
    Halt(1);
  end;
end;

procedure Probe(const sql: AnsiString; expectedRc: i32 = SQLITE_OK);
var
  stmt: PVdbe;
  oracle: Pcsq_stmt;
  tail, nm, expected: PAnsiChar;
  rc, rcC, i: i32;
begin
  Inc(total);
  stmt := nil;
  oracle := nil;
  rcC := csq_prepare_v2(ref, PAnsiChar(sql), -1, oracle, tail);
  rc := sqlite3_prepare_v2(db, PAnsiChar(sql), -1, @stmt, nil);
  try
    if (rcC <> expectedRc) or (rc <> rcC) then begin
      WriteLn('FAIL prepare ', sql, ' Pascal=', rc, ' C=', rcC);
      Exit;
    end;
    if rc <> SQLITE_OK then begin
      if AnsiString(sqlite3_errmsg(db)) <> AnsiString(csq_errmsg(ref)) then begin
        WriteLn('FAIL error ', sql, ' Pascal=', sqlite3_errmsg(db),
                ' C=', csq_errmsg(ref));
        Exit;
      end;
    end else begin
      if (stmt = nil) or (oracle = nil) or (csq_column_count(oracle) = 0)
         or (sqlite3_column_count(stmt) <> csq_column_count(oracle)) then begin
        WriteLn('FAIL column count ', sql);
        Exit;
      end;
      for i := 0 to csq_column_count(oracle) - 1 do begin
        nm := sqlite3_column_name(stmt, i);
        expected := csq_column_name(oracle, i);
        if (nm = nil) or (expected = nil) or (AnsiString(nm) <> AnsiString(expected)) then begin
          WriteLn('FAIL ', sql, ' [', i, '] Pascal="', AnsiString(nm),
                  '" C="', AnsiString(expected), '"');
          Exit;
        end;
      end;
    end;
    Inc(ok);
  finally
    sqlite3_finalize(stmt);
    csq_finalize(oracle);
  end;
end;

begin
  if (sqlite3_open(':memory:', @db) <> SQLITE_OK) or
     (csq_open(':memory:', ref) <> SQLITE_OK) then Halt(1);
  Setup('CREATE TABLE t(a, b, c)');
  Probe('SELECT a FROM t');
  Probe('SELECT a, b FROM t');
  Probe('SELECT a AS xyz FROM t');
  Probe('SELECT count(*) FROM t');

  { Reduced from ../sqlite3/test/autoindex1.test 600a. Check the names
    used by the automatic index directly, independent of the query plan. }
  Setup('CREATE TABLE sheep(Sheep_No TEXT, Name TEXT, "Address.City", KeyId INTEGER PRIMARY KEY);' +
        'CREATE VIEW v AS SELECT s.sheep_no,s.name FROM sheep s;' +
        'CREATE TABLE c AS SELECT s.sheep_no,s.name FROM sheep s;');
  Probe('SELECT s.sheep_no,s.name FROM sheep s');
  Probe('SELECT * FROM v');
  Probe('SELECT * FROM c');
  Probe('SELECT * FROM (SELECT s.sheep_no,s.name FROM sheep s LIMIT 1) LIMIT 1');
  Probe('SELECT x.* FROM (SELECT sheep_no,NAME,Name,ROWID,keyid FROM sheep) x');
  Probe('SELECT * FROM (SELECT main.sheep."address.city", [nAMe] COLLATE nocase FROM sheep)');
  Probe('SELECT * FROM (SELECT s.sheep_no AS "Alias", s.name||s.sheep_no, s.* FROM sheep s)');
  Probe('WITH x AS MATERIALIZED (SELECT s.sheep_no,s.name FROM sheep s) SELECT * FROM x');
  Probe('WITH x AS (SELECT name FROM sheep UNION ALL SELECT NAME FROM sheep) SELECT x.NAME FROM x');
  Probe('WITH x(myName) AS (SELECT name FROM sheep) SELECT * FROM x');
  Probe('WITH x AS (SELECT rowid FROM sheep) SELECT x.rowid FROM x');
  Probe('SELECT (SELECT v.oid FROM (SELECT s.oid) v) FROM sheep s');
  Probe('WITH x AS (SELECT name FROM sheep) SELECT * FROM (SELECT x.nAMe FROM x)');
  Probe('SELECT * FROM (SELECT name, count(*) FROM sheep GROUP BY name)');
  Probe('SELECT * FROM (SELECT name, row_number() OVER (ORDER BY sheep_no) FROM sheep)');
  Probe('SELECT * FROM (SELECT * FROM sheep JOIN (SELECT sheep_no FROM sheep) USING(sheep_no))');
  Probe('SELECT * FROM (SELECT missing FROM sheep)', SQLITE_ERROR);
  Probe('WITH x AS (SELECT s.missing FROM sheep s) SELECT * FROM x', SQLITE_ERROR);
  Probe('WITH x(a) AS (SELECT missing,* FROM sheep) SELECT * FROM x', SQLITE_ERROR);
  Probe('WITH x(a) AS (SELECT missing,col FROM nosuch) SELECT * FROM x', SQLITE_ERROR);
  { select.c:5796..5831. Check FROM sources, then width, then names. }
  Probe('WITH x(a) AS (SELECT 1,2 FROM (SELECT missing)) SELECT * FROM x', SQLITE_ERROR);
  Probe('WITH x(a) AS (SELECT 1,2 FROM (SELECT * FROM nosuch)) SELECT * FROM x', SQLITE_ERROR);
  Probe('WITH x(a) AS (SELECT 1,2 FROM (SELECT missing) JOIN nosuch) SELECT * FROM x', SQLITE_ERROR);
  Probe('WITH x(a) AS (SELECT 1,2 WHERE EXISTS(SELECT 1 FROM nosuch)) SELECT * FROM x', SQLITE_ERROR);
  Probe('WITH v AS (SELECT missing), x(a) AS (SELECT 1,2 FROM v UNION ALL SELECT 1) ' +
        'SELECT * FROM x', SQLITE_ERROR);
  Probe('WITH RECURSIVE x(a) AS (SELECT 1,2 FROM nosuch UNION ALL SELECT 1 FROM x) ' +
        'SELECT * FROM x', SQLITE_ERROR);
  Probe('WITH RECURSIVE x(a) AS (SELECT 1,2 UNION ALL SELECT 1 FROM x JOIN nosuch) ' +
        'SELECT * FROM x', SQLITE_ERROR);

  Setup('PRAGMA short_column_names=OFF');
  Probe('SELECT * FROM (SELECT s."address.city", s.nAMe FROM sheep s)');
  Setup('PRAGMA full_column_names=ON');
  Probe('WITH x AS (SELECT sheep_no FROM sheep) SELECT * FROM x');
  Setup('PRAGMA short_column_names=ON');
  Probe('SELECT x.name FROM (SELECT nAMe FROM sheep) x');

  WriteLn('Passed col-name match: ', ok, '/', total);
  sqlite3_close(db);
  csq_close(ref);
  if ok <> total then Halt(2);
end.
