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
program TestPagerRollback;

{
  Phase 3.B.2b -- Rollback-journal write-path gate tests.

  Tests the Pascal pager's write path (journal_mode=DELETE) by opening
  a temporary writable database and exercising the commit/rollback API.

    T1  Open a writable pager (READWRITE|CREATE) → SQLITE_OK.
    T2  sqlite3PagerSharedLock on writable pager → SQLITE_OK, PAGER_READER.
    T3  sqlite3PagerBegin transitions to WRITER_LOCKED.
    T4  sqlite3PagerGet(1) + sqlite3PagerWrite marks page 1 dirty → SQLITE_OK.
    T5  sqlite3PagerCommitPhaseOne → SQLITE_OK.
    T6  sqlite3PagerCommitPhaseTwo → SQLITE_OK; pager returns to READER state.
    T7  Write+Rollback: begin, write page 1, rollback → SQLITE_OK, back to READER.
    T8  Data reverted: after rollback, page 1 bytes match pre-write snapshot.
    T9  sqlite3PagerOpenSavepoint(1) → SQLITE_OK.
    T10 sqlite3PagerSavepoint RELEASE(0) → SQLITE_OK; nSavepoint drops to 0.
    T11 A large sector containing the locking page journals only its data pages.
    T12 Both child journals use their own locking page as the super-journal marker.
    T13 Rollback stops at the locking page even with more records on disk.
    T14 Growing a truncated image skips a final locking page.

  Prints PASS/FAIL per test.  Exits 0 if ALL PASS, 1 on any failure.

  Run with:
    LD_LIBRARY_PATH=src/ bin/TestPagerRollback
}

uses
  SysUtils,
  BaseUnix,
  UnixType,
  passqlite3types,
  passqlite3internal,
  passqlite3os,
  passqlite3util,
  passqlite3pcache,
  passqlite3pager;

const
  PAGE_SIZE = 4096;

var
  gAllPass: Boolean = True;

procedure Fail(const test, msg: string);
begin
  WriteLn('FAIL [', test, ']: ', msg);
  gAllPass := False;
end;

procedure Pass(const test: string);
begin
  WriteLn('PASS [', test, ']');
end;

{ Dummy page reinit callback — no-op; satisfies xReiniter requirement. }
procedure DummyReinit(pPg: PDbPage);
begin
end;

{ Open a writable pager on the given path.  Returns SQLITE_OK on success. }
function OpenWritePager(const dbPath: string; out pPgr: PPager;
  pageSize: u32 = PAGE_SIZE): i32;
var
  pVfs : Psqlite3_vfs;
  vfsFlags: i32;
begin
  pPgr := nil;
  pVfs := sqlite3_vfs_find(nil);
  if pVfs = nil then begin Result := SQLITE_ERROR; Exit; end;

  vfsFlags := SQLITE_OPEN_READWRITE or SQLITE_OPEN_CREATE or SQLITE_OPEN_MAIN_DB;
  Result := sqlite3PagerOpen(pVfs, pPgr, PChar(dbPath),
              0, 0, vfsFlags, @DummyReinit);
  if Result <> SQLITE_OK then Exit;

  Result := sqlite3PagerSetPagesize(pPgr, @pageSize, -1);
end;

{ ---- T1: PagerOpen writable ---- }
procedure T1_OpenWritable;
var
  pPgr : PPager;
  rc   : i32;
  path : string;
begin
  path := '/tmp/pas_sqlite3_rollback_t1.db';
  FpUnlink(PChar(path));
  rc := OpenWritePager(path, pPgr);
  if rc <> SQLITE_OK then
    Fail('T1', 'sqlite3PagerOpen returned ' + IntToStr(rc))
  else
  begin
    Pass('T1');
    sqlite3PagerClose(pPgr, nil);
  end;
  FpUnlink(PChar(path));
end;

{ ---- T2: SharedLock on writable pager → PAGER_READER ---- }
procedure T2_SharedLock;
var
  pPgr : PPager;
  rc   : i32;
  path : string;
begin
  path := '/tmp/pas_sqlite3_rollback_t2.db';
  FpUnlink(PChar(path));
  rc := OpenWritePager(path, pPgr);
  if rc <> SQLITE_OK then begin Fail('T2', 'open failed'); FpUnlink(PChar(path)); Exit; end;

  rc := sqlite3PagerSharedLock(pPgr);
  if rc <> SQLITE_OK then
    Fail('T2', 'SharedLock returned ' + IntToStr(rc))
  else if pPgr^.eState <> PAGER_READER then
    Fail('T2', 'expected PAGER_READER state, got ' + IntToStr(pPgr^.eState))
  else
    Pass('T2');

  sqlite3PagerClose(pPgr, nil);
  FpUnlink(PChar(path));
end;

{ ---- T3: PagerBegin → WRITER_LOCKED ---- }
procedure T3_Begin;
var
  pPgr : PPager;
  rc   : i32;
  path : string;
begin
  path := '/tmp/pas_sqlite3_rollback_t3.db';
  FpUnlink(PChar(path));
  rc := OpenWritePager(path, pPgr);
  if rc <> SQLITE_OK then begin Fail('T3', 'open failed'); FpUnlink(PChar(path)); Exit; end;

  rc := sqlite3PagerSharedLock(pPgr);
  if rc <> SQLITE_OK then begin Fail('T3', 'SharedLock failed'); sqlite3PagerClose(pPgr, nil); FpUnlink(PChar(path)); Exit; end;

  rc := sqlite3PagerBegin(pPgr, 0, 0);
  if rc <> SQLITE_OK then
    Fail('T3', 'PagerBegin returned ' + IntToStr(rc))
  else if pPgr^.eState < PAGER_WRITER_LOCKED then
    Fail('T3', 'expected WRITER_LOCKED+, got ' + IntToStr(pPgr^.eState))
  else
    Pass('T3');

  sqlite3PagerClose(pPgr, nil);
  FpUnlink(PChar(path));
  FpUnlink(PChar(path + '-journal'));
end;

{ ---- T4: PagerGet(1) + PagerWrite → SQLITE_OK ---- }
procedure T4_GetWrite;
var
  pPgr : PPager;
  pPg  : PDbPage;
  rc   : i32;
  path : string;
begin
  path := '/tmp/pas_sqlite3_rollback_t4.db';
  FpUnlink(PChar(path));
  rc := OpenWritePager(path, pPgr);
  if rc <> SQLITE_OK then begin Fail('T4', 'open failed'); FpUnlink(PChar(path)); Exit; end;

  sqlite3PagerSharedLock(pPgr);
  sqlite3PagerBegin(pPgr, 0, 0);

  pPg := nil;
  rc := sqlite3PagerGet(pPgr, 1, @pPg, 0);
  if (rc <> SQLITE_OK) or (pPg = nil) then
  begin
    Fail('T4', 'PagerGet(1) returned ' + IntToStr(rc));
    sqlite3PagerClose(pPgr, nil);
    FpUnlink(PChar(path));
    Exit;
  end;

  rc := sqlite3PagerWrite(pPg);
  if rc <> SQLITE_OK then
    Fail('T4', 'PagerWrite returned ' + IntToStr(rc))
  else
    Pass('T4');

  sqlite3PagerUnref(pPg);
  sqlite3PagerClose(pPgr, nil);
  FpUnlink(PChar(path));
  FpUnlink(PChar(path + '-journal'));
end;

{ ---- T5: CommitPhaseOne → SQLITE_OK ---- }
procedure T5_CommitPhaseOne;
var
  pPgr : PPager;
  pPg  : PDbPage;
  rc   : i32;
  path : string;
begin
  path := '/tmp/pas_sqlite3_rollback_t5.db';
  FpUnlink(PChar(path));
  rc := OpenWritePager(path, pPgr);
  if rc <> SQLITE_OK then begin Fail('T5', 'open failed'); FpUnlink(PChar(path)); Exit; end;

  sqlite3PagerSharedLock(pPgr);
  sqlite3PagerBegin(pPgr, 0, 0);

  pPg := nil;
  sqlite3PagerGet(pPgr, 1, @pPg, 0);
  sqlite3PagerWrite(pPg);
  FillChar(sqlite3PagerGetData(pPg)^, PAGE_SIZE, $AB);
  sqlite3PagerUnref(pPg);

  rc := sqlite3PagerCommitPhaseOne(pPgr, nil, 0);
  if rc <> SQLITE_OK then
    Fail('T5', 'CommitPhaseOne returned ' + IntToStr(rc))
  else
    Pass('T5');

  sqlite3PagerClose(pPgr, nil);
  FpUnlink(PChar(path));
  FpUnlink(PChar(path + '-journal'));
end;

{ ---- T6: CommitPhaseTwo → SQLITE_OK, back to READER ---- }
procedure T6_CommitPhaseTwo;
var
  pPgr : PPager;
  pPg  : PDbPage;
  rc   : i32;
  path : string;
begin
  path := '/tmp/pas_sqlite3_rollback_t6.db';
  FpUnlink(PChar(path));
  rc := OpenWritePager(path, pPgr);
  if rc <> SQLITE_OK then begin Fail('T6', 'open failed'); FpUnlink(PChar(path)); Exit; end;

  sqlite3PagerSharedLock(pPgr);
  sqlite3PagerBegin(pPgr, 0, 0);

  pPg := nil;
  sqlite3PagerGet(pPgr, 1, @pPg, 0);
  sqlite3PagerWrite(pPg);
  FillChar(sqlite3PagerGetData(pPg)^, PAGE_SIZE, $CD);
  sqlite3PagerUnref(pPg);

  sqlite3PagerCommitPhaseOne(pPgr, nil, 0);
  rc := sqlite3PagerCommitPhaseTwo(pPgr);
  if rc <> SQLITE_OK then
    Fail('T6', 'CommitPhaseTwo returned ' + IntToStr(rc))
  else if pPgr^.eState <> PAGER_READER then
    Fail('T6', 'expected PAGER_READER after commit, got ' + IntToStr(pPgr^.eState))
  else
    Pass('T6');

  sqlite3PagerClose(pPgr, nil);
  FpUnlink(PChar(path));
  FpUnlink(PChar(path + '-journal'));
end;

{ ---- T7: Rollback → SQLITE_OK, back to READER ---- }
procedure T7_Rollback;
var
  pPgr : PPager;
  pPg  : PDbPage;
  rc   : i32;
  path : string;
begin
  path := '/tmp/pas_sqlite3_rollback_t7.db';
  FpUnlink(PChar(path));
  rc := OpenWritePager(path, pPgr);
  if rc <> SQLITE_OK then begin Fail('T7', 'open failed'); FpUnlink(PChar(path)); Exit; end;

  sqlite3PagerSharedLock(pPgr);
  sqlite3PagerBegin(pPgr, 0, 0);

  pPg := nil;
  sqlite3PagerGet(pPgr, 1, @pPg, 0);
  sqlite3PagerWrite(pPg);
  FillChar(sqlite3PagerGetData(pPg)^, PAGE_SIZE, $EF);
  sqlite3PagerUnref(pPg);

  rc := sqlite3PagerRollback(pPgr);
  if rc <> SQLITE_OK then
    Fail('T7', 'Rollback returned ' + IntToStr(rc))
  else if pPgr^.eState > PAGER_READER then
    Fail('T7', 'expected READER or below after rollback, got ' + IntToStr(pPgr^.eState))
  else
    Pass('T7');

  sqlite3PagerClose(pPgr, nil);
  FpUnlink(PChar(path));
  FpUnlink(PChar(path + '-journal'));
end;

{ ---- T8: Data reverted after rollback ---- }
procedure T8_RollbackReverts;
var
  pPgr     : PPager;
  pPg      : PDbPage;
  pData    : Pu8;
  rc       : i32;
  path     : string;
  snapshot : array[0..PAGE_SIZE-1] of u8;
  changed  : Boolean;
  i        : i32;
begin
  path := '/tmp/pas_sqlite3_rollback_t8.db';
  FpUnlink(PChar(path));
  rc := OpenWritePager(path, pPgr);
  if rc <> SQLITE_OK then begin Fail('T8', 'open failed'); FpUnlink(PChar(path)); Exit; end;

  sqlite3PagerSharedLock(pPgr);

  { Write initial data for page 1 and commit }
  sqlite3PagerBegin(pPgr, 0, 0);
  pPg := nil;
  sqlite3PagerGet(pPgr, 1, @pPg, 0);
  sqlite3PagerWrite(pPg);
  FillChar(sqlite3PagerGetData(pPg)^, PAGE_SIZE, $01);
  sqlite3PagerUnref(pPg);
  sqlite3PagerCommitPhaseOne(pPgr, nil, 0);
  sqlite3PagerCommitPhaseTwo(pPgr);

  { Take snapshot of page 1 after commit }
  pPg := nil;
  sqlite3PagerSharedLock(pPgr);
  sqlite3PagerGet(pPgr, 1, @pPg, 0);
  Move(sqlite3PagerGetData(pPg)^, snapshot[0], PAGE_SIZE);
  sqlite3PagerUnref(pPg);

  { Begin new transaction, overwrite page 1, then rollback }
  sqlite3PagerBegin(pPgr, 0, 0);
  pPg := nil;
  sqlite3PagerGet(pPgr, 1, @pPg, 0);
  sqlite3PagerWrite(pPg);
  FillChar(sqlite3PagerGetData(pPg)^, PAGE_SIZE, $FF);
  sqlite3PagerUnref(pPg);
  rc := sqlite3PagerRollback(pPgr);
  if rc <> SQLITE_OK then begin Fail('T8', 'rollback failed'); sqlite3PagerClose(pPgr, nil); FpUnlink(PChar(path)); Exit; end;

  { After rollback, page 1 cache must match snapshot }
  sqlite3PagerSharedLock(pPgr);
  pPg := nil;
  rc := sqlite3PagerGet(pPgr, 1, @pPg, 0);
  if (rc <> SQLITE_OK) or (pPg = nil) then
  begin
    Fail('T8', 'get after rollback failed: ' + IntToStr(rc));
    sqlite3PagerClose(pPgr, nil);
    FpUnlink(PChar(path));
    Exit;
  end;

  pData := Pu8(sqlite3PagerGetData(pPg));
  changed := False;
  for i := 0 to PAGE_SIZE - 1 do
    if (pData + i)^ <> snapshot[i] then begin changed := True; Break; end;

  if changed then
    Fail('T8', 'page 1 data was not reverted to pre-rollback state')
  else
    Pass('T8');

  sqlite3PagerUnref(pPg);
  sqlite3PagerClose(pPgr, nil);
  FpUnlink(PChar(path));
  FpUnlink(PChar(path + '-journal'));
end;

{ ---- T9: OpenSavepoint → SQLITE_OK ---- }
procedure T9_OpenSavepoint;
var
  pPgr : PPager;
  rc   : i32;
  path : string;
begin
  path := '/tmp/pas_sqlite3_rollback_t9.db';
  FpUnlink(PChar(path));
  rc := OpenWritePager(path, pPgr);
  if rc <> SQLITE_OK then begin Fail('T9', 'open failed'); FpUnlink(PChar(path)); Exit; end;

  sqlite3PagerSharedLock(pPgr);
  sqlite3PagerBegin(pPgr, 0, 0);

  rc := sqlite3PagerOpenSavepoint(pPgr, 1);
  if rc <> SQLITE_OK then
    Fail('T9', 'OpenSavepoint(1) returned ' + IntToStr(rc))
  else
    Pass('T9');

  sqlite3PagerClose(pPgr, nil);
  FpUnlink(PChar(path));
  FpUnlink(PChar(path + '-journal'));
end;

{ ---- T10: PagerSavepoint RELEASE → SQLITE_OK ---- }
procedure T10_SavepointRelease;
var
  pPgr : PPager;
  rc   : i32;
  path : string;
begin
  path := '/tmp/pas_sqlite3_rollback_t10.db';
  FpUnlink(PChar(path));
  rc := OpenWritePager(path, pPgr);
  if rc <> SQLITE_OK then begin Fail('T10', 'open failed'); FpUnlink(PChar(path)); Exit; end;

  sqlite3PagerSharedLock(pPgr);
  sqlite3PagerBegin(pPgr, 0, 0);
  sqlite3PagerOpenSavepoint(pPgr, 1);

  rc := sqlite3PagerSavepoint(pPgr, SAVEPOINT_RELEASE, 0);
  if rc <> SQLITE_OK then
    Fail('T10', 'Savepoint RELEASE returned ' + IntToStr(rc))
  else
    Pass('T10');

  sqlite3PagerClose(pPgr, nil);
  FpUnlink(PChar(path));
  FpUnlink(PChar(path + '-journal'));
end;

{ ---- T11: pager.c:6180 skips the locking page in a large sector ---- }
procedure T11_LockingPageInSector;
var
  pPgr : PPager;
  pPg  : PDbPage;
  rc   : i32;
  path : string;
  oldPendingByte: u32;
begin
  path := GetTempFileName('', 'pgr');
  oldPendingByte := PENDING_BYTE;
  { Sector two spans pages 5..8. Place the locking byte on page 5. }
  sqlite3SetPendingByte(4 * PAGE_SIZE);
  pPg := nil;
  try
    rc := OpenWritePager(path, pPgr);
    if rc = SQLITE_OK then rc := sqlite3OsTruncate(pPgr^.fd, 8 * PAGE_SIZE);
    if rc = SQLITE_OK then rc := sqlite3PagerSharedLock(pPgr);
    if rc = SQLITE_OK then rc := sqlite3PagerBegin(pPgr, 0, 0);
    if rc = SQLITE_OK then rc := sqlite3PagerGet(pPgr, 7, @pPg, 0);
    if rc <> SQLITE_OK then
    begin
      Fail('T11', 'setup returned ' + IntToStr(rc));
      Exit;
    end;

    pPgr^.sectorSize := 4 * PAGE_SIZE;
    rc := sqlite3PagerWrite(pPg);
    if rc <> SQLITE_OK then
      Fail('T11', 'PagerWrite returned ' + IntToStr(rc))
    else if (pPgr^.nRec <> 3) or
            (sqlite3BitvecTest(pPgr^.pInJournal, 5) <> 0) or
            (sqlite3BitvecTest(pPgr^.pInJournal, 6) = 0) or
            (sqlite3BitvecTest(pPgr^.pInJournal, 7) = 0) or
            (sqlite3BitvecTest(pPgr^.pInJournal, 8) = 0) then
      Fail('T11', 'expected only pages 6, 7 and 8 in the journal')
    else
      Pass('T11');
  finally
    sqlite3PagerUnref(pPg);
    if pPgr <> nil then sqlite3PagerClose(pPgr, nil);
    sqlite3SetPendingByte(oldPendingByte);
    FpUnlink(PChar(path));
    FpUnlink(PChar(path + '-journal'));
  end;
end;

{ Start a transaction on a zero-filled database of the requested size. }
function BeginWritePager(const path: string; out pPgr: PPager;
  nPage, pageSize: u32): i32;
begin
  Result := OpenWritePager(path, pPgr, pageSize);
  if Result = SQLITE_OK then Result := sqlite3OsTruncate(pPgr^.fd, nPage * pageSize);
  if Result = SQLITE_OK then Result := sqlite3PagerSharedLock(pPgr);
  if Result = SQLITE_OK then Result := sqlite3PagerBegin(pPgr, 0, 0);
end;

function FillDataPage(pPgr: PPager; pg: Pgno; value: u8): i32;
var
  pPg: PDbPage;
begin
  Result := sqlite3PagerGet(pPgr, pg, @pPg, 0);
  if Result <> SQLITE_OK then Exit;
  Result := sqlite3PagerWrite(pPg);
  if Result = SQLITE_OK then
    FillChar(sqlite3PagerGetData(pPg)^, pPgr^.pageSize, value);
  sqlite3PagerUnref(pPg);
end;

{ ---- T12: pager.c:1740 writes the locking page before the shared filename ---- }
procedure T12_SuperJournal;
const
  sizes: array[0..1] of u32 = (PAGE_SIZE, PAGE_SIZE div 2);
var
  paths: array[0..1] of string;
  pagers: array[0..1] of PPager;
  super, children: string;
  fd: THandle;
  i, rc: i32;
  sz: i64;
  marker: array[0..3] of u8;
  value: u8;
begin
  paths[0] := GetTempFileName('', 'pgr');
  paths[1] := GetTempFileName('', 'aux');
  super := GetTempFileName('', 'pgr-mj');
  children := paths[0] + '-journal'#0 + paths[1] + '-journal'#0;
  pagers[0] := nil;
  pagers[1] := nil;
  try
    fd := FileCreate(super);
    if fd = THandle(-1) then begin Fail('T12', 'cannot create super-journal'); Exit; end;
    rc := FileWrite(fd, children[1], Length(children));
    FileClose(fd);
    if rc <> Length(children) then begin Fail('T12', 'short super-journal write'); Exit; end;
    for i := 0 to 1 do
    begin
      rc := BeginWritePager(paths[i], pagers[i], 2, sizes[i]);
      if rc = SQLITE_OK then rc := FillDataPage(pagers[i], 2, $AB);
      if rc = SQLITE_OK then rc := sqlite3PagerCommitPhaseOne(pagers[i], PChar(super), 0);
      if rc = SQLITE_OK then rc := sqlite3OsRead(pagers[i]^.fd, @value, 1, sizes[i]);
      if rc = SQLITE_OK then rc := sqlite3OsFileSize(pagers[i]^.jfd, @sz);
      if rc = SQLITE_OK then
        rc := sqlite3OsRead(pagers[i]^.jfd, @marker, 4, sz - Length(super) - 20);
      if (rc <> SQLITE_OK) or (value <> $AB) then
      begin
        Fail('T12', 'phase one or read failed for child ' + IntToStr(i));
        Exit;
      end;
      if sqlite3Get4byte(@marker[0]) <> PENDING_BYTE div sizes[i] + 1 then
      begin
        Fail('T12', 'unexpected marker ' + IntToHex(sqlite3Get4byte(@marker[0]), 8));
        Exit;
      end;
    end;
    for i := 0 to 1 do
    begin
      rc := sqlite3PagerRollback(pagers[i]);
      if rc = SQLITE_OK then rc := sqlite3OsRead(pagers[i]^.fd, @value, 1, sizes[i]);
      if (rc <> SQLITE_OK) or (value <> 0) or (FileExists(super) <> (i = 0)) then
      begin
        Fail('T12', 'rollback or super-journal cleanup failed for child ' + IntToStr(i));
        Exit;
      end;
    end;
    Pass('T12');
  finally
    for i := 0 to 1 do
    begin
      if pagers[i] <> nil then sqlite3PagerClose(pagers[i], nil);
      FpUnlink(PChar(paths[i]));
      FpUnlink(PChar(paths[i] + '-journal'));
    end;
    FpUnlink(PChar(super));
  end;
end;

{ ---- T13: pager.c:2337 stops playback at PAGER_SJ_PGNO ---- }
procedure T13_StopAtSuperJournal;
var
  path: string;
  pPgr: PPager;
  rc, pg: i32;
  marker: array[0..3] of u8;
  beforeMarker, afterMarker: u8;
begin
  path := GetTempFileName('', 'pgr');
  try
    rc := BeginWritePager(path, pPgr, 4, PAGE_SIZE);
    if rc = SQLITE_OK then
    begin
      pPgr^.sectorSize := PAGE_SIZE;  { Keep the record order 2, 3, 4. }
      sqlite3PagerSetFlags(pPgr, PAGER_SYNCHRONOUS_OFF);
    end;
    for pg := 2 to 4 do
      if rc = SQLITE_OK then rc := FillDataPage(pPgr, pg, $AB);
    if rc = SQLITE_OK then rc := sqlite3PagerCommitPhaseOne(pPgr, nil, 0);
    { With nRec = $FFFFFFFF, records extend to EOF. Replace the middle page
      number with a marker, leaving a valid but stale record after it. }
    sqlite3Put4byte(@marker[0], PENDING_BYTE div PAGE_SIZE + 1);
    if rc = SQLITE_OK then
      rc := sqlite3OsWrite(pPgr^.jfd, @marker, 4, pPgr^.sectorSize + PAGE_SIZE + 8);
    if rc = SQLITE_OK then rc := sqlite3PagerRollback(pPgr);
    if rc = SQLITE_OK then rc := sqlite3OsRead(pPgr^.fd, @beforeMarker, 1, PAGE_SIZE);
    if rc = SQLITE_OK then rc := sqlite3OsRead(pPgr^.fd, @afterMarker, 1, 3 * PAGE_SIZE);
    if rc <> SQLITE_OK then
      Fail('T13', 'pager operation returned ' + IntToStr(rc))
    else if (beforeMarker <> 0) or (afterMarker <> $AB) then
      Fail('T13', 'expected only page 2 to be restored')
    else
      Pass('T13');
  finally
    if pPgr <> nil then sqlite3PagerClose(pPgr, nil);
    FpUnlink(PChar(path));
    FpUnlink(PChar(path + '-journal'));
  end;
end;

{ ---- T14: pager.c:6665 grows only to the last data page ---- }
procedure T14_TruncateToLockingPage;
var
  path: string;
  pPgr: PPager;
  oldPendingByte: u32;
  rc: i32;
  sz: i64;
begin
  path := GetTempFileName('', 'pgr');
  oldPendingByte := PENDING_BYTE;
  sqlite3SetPendingByte(4 * PAGE_SIZE);
  try
    rc := BeginWritePager(path, pPgr, 2, PAGE_SIZE);
    if rc = SQLITE_OK then rc := FillDataPage(pPgr, 6, $AB);
    { As in INSERT INTO sqlite_dbpage VALUES(6, NULL) before commit. }
    if rc = SQLITE_OK then sqlite3PagerTruncateImage(pPgr, 5);
    if rc = SQLITE_OK then rc := sqlite3PagerCommitPhaseOne(pPgr, nil, 0);
    if rc = SQLITE_OK then rc := sqlite3PagerCommitPhaseTwo(pPgr);
    if rc = SQLITE_OK then rc := sqlite3OsFileSize(pPgr^.fd, @sz);
    if rc <> SQLITE_OK then
      Fail('T14', 'pager operation returned ' + IntToStr(rc))
    else if sz <> 4 * PAGE_SIZE then
      Fail('T14', 'expected four pages, got ' + IntToStr(sz) + ' bytes')
    else
      Pass('T14');
  finally
    if pPgr <> nil then sqlite3PagerClose(pPgr, nil);
    sqlite3SetPendingByte(oldPendingByte);
    FpUnlink(PChar(path));
    FpUnlink(PChar(path + '-journal'));
  end;
end;

{ ---- main ---- }
begin
  WriteLn('=== TestPagerRollback (Phase 3.B.2b) ===');
  WriteLn;

  sqlite3_os_init;
  sqlite3PcacheInitialize;

  T1_OpenWritable;
  T2_SharedLock;
  T3_Begin;
  T4_GetWrite;
  T5_CommitPhaseOne;
  T6_CommitPhaseTwo;
  T7_Rollback;
  T8_RollbackReverts;
  T9_OpenSavepoint;
  T10_SavepointRelease;
  T11_LockingPageInSector;
  T12_SuperJournal;
  T13_StopAtSuperJournal;
  T14_TruncateToLockingPage;

  WriteLn;
  if gAllPass then
  begin
    WriteLn('All tests PASSED.');
    Halt(0);
  end
  else
  begin
    WriteLn('Some tests FAILED.');
    Halt(1);
  end;
end.
