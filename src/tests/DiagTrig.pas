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
{ Compare INSERT trigger results and stored rows with the C library. }
program DiagTrig;

uses
  DiagCommon;

const
  Audit =
    'CREATE TABLE log(stage,id,x);' +
    'CREATE TRIGGER bi BEFORE INSERT ON t BEGIN ' +
    '  INSERT INTO log VALUES(''before'',new._rowid_,new.x); END;' +
    'CREATE TRIGGER ai AFTER INSERT ON t BEGIN ' +
    '  INSERT INTO log VALUES(''after'',new._rowid_,new.x); END;';
  ReadAudit = 'SELECT stage,id,typeof(id),x,typeof(x) FROM log ORDER BY rowid';
  Plain = 'CREATE TABLE t(x TEXT);' + Audit;
  WithKey = 'CREATE TABLE t(id INTEGER PRIMARY KEY,x TEXT);' + Audit;

begin
  ProbeRows('AFTER INSERT reads NEW.a',
    'CREATE TABLE t(a); CREATE TABLE log(n);' +
    'CREATE TRIGGER tr AFTER INSERT ON t BEGIN INSERT INTO log VALUES(NEW.a); END;' +
    'INSERT INTO t VALUES(7);', 'SELECT n FROM log');

  { Adapted from ../sqlite3/test/triggerC.test, triggerC-4.1.2..4. }
  ProbeRows('rowid affinity before and after INSERT', Plain +
    'INSERT INTO t VALUES(1);' +
    'INSERT INTO t(rowid,x) VALUES(45,45);' +
    'INSERT INTO t(rowid,x) VALUES(-42.0,-42.0);', ReadAudit);
  ProbeRows('explicit, NULL and omitted rowids', Plain +
    'INSERT INTO t(x,oid) VALUES(''a'',''67''),(''b'',NULL);' +
    'INSERT INTO t(_rowid_,x) SELECT 32,''c'';' +
    'INSERT INTO t DEFAULT VALUES;', ReadAudit);
  ProbeRows('shadowed rowid and INTEGER PRIMARY KEY aliases',
    'CREATE TABLE t(rowid TEXT,id INTEGER PRIMARY KEY,x);' + Audit +
    'INSERT INTO t(rowid,x) VALUES(''data'',1);' +
    'INSERT INTO t(oid,x) VALUES(21,2);' +
    'INSERT INTO t(x,id) SELECT 3,22;', ReadAudit);

  { total_changes() sees the BEFORE audit write on the second evaluation
    of a VALUES rowid. SELECT results are materialized before the trigger. }
  ProbeRows('single VALUES key evaluated on both sides of BEFORE', WithKey +
    'INSERT INTO t VALUES(total_changes(),1);', ReadAudit);
  ProbeRows('SELECT keys evaluated once before any trigger', WithKey +
    'INSERT INTO t SELECT total_changes(),1;' +
    'INSERT INTO t SELECT total_changes(),2 UNION ALL SELECT total_changes()+1,3;',
    ReadAudit);

  ProbeRows('RAISE(IGNORE) skips only the matching row', Plain +
    'CREATE TRIGGER skip BEFORE INSERT ON t WHEN new.rowid=7 BEGIN ' +
    '  SELECT RAISE(IGNORE); END;',
    'INSERT INTO t(rowid,x) VALUES(7,1),(8,2) RETURNING rowid,x');
  ProbeRows('invalid rowid rejected before RAISE(IGNORE)',
    'CREATE TABLE t(x);' +
    'CREATE TRIGGER skip BEFORE INSERT ON t BEGIN SELECT RAISE(IGNORE); END;',
    'INSERT INTO t(rowid,x) VALUES(1.5,1)');
  ProbeRows('UPSERT on rowid runs BEFORE even for conflict', WithKey +
    'INSERT INTO t(rowid,x) VALUES(12,1),(12,2) ' +
    'ON CONFLICT(id) DO UPDATE SET x=excluded.x;', ReadAudit);
  ProbeRows('positional key after a generated column',
    'CREATE TABLE t(x, g AS (id+x) STORED, id INTEGER PRIMARY KEY);' +
    'CREATE TABLE log(id,g); CREATE TRIGGER bi BEFORE INSERT ON t BEGIN ' +
    '  INSERT INTO log VALUES(new.id,new.g); END;' +
    'INSERT INTO t VALUES(2,20),(3,NULL);', 'SELECT id,g FROM log ORDER BY rowid');
  ProbeRows('WITHOUT ROWID key keeps text affinity',
    'CREATE TABLE t(id TEXT PRIMARY KEY,x) WITHOUT ROWID;' +
    'CREATE TABLE log(id,x); CREATE TRIGGER bi BEFORE INSERT ON t BEGIN ' +
    '  INSERT INTO log VALUES(new.id,new.x); END;' +
    'INSERT INTO t VALUES(''abc'',1),(2,3);', 'SELECT id,typeof(id),x FROM log ORDER BY rowid');
  Halt(DiagExitCode);
end.
