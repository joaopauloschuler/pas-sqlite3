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
{$I passqlite3.inc}
unit passqlite3util;

{
  Phase 2 — Utilities port for SQLite 3.53.0.

  Source files ported:
    global.c   -- sqlite3UpperToLower, sqlite3CtypeMap, sqlite3GlobalConfig
    util.c     -- string utils, varint codec, big-endian accessors, atof/atoi
    hash.c     -- generic string-keyed hash table
    random.c   -- ChaCha20 PRNG (sqlite3_randomness)
    bitvec.c   -- space-efficient bitvector
    status.c   -- sqlite3_status() counters
    malloc.c   -- malloc dispatch layer
    mem0.c     -- no-op memory backend stub
    mem1.c     -- system malloc backend
    fault.c    -- benign malloc hooks
    printf.c   -- sqlite3_mprintf/sqlite3_snprintf (via libc vasprintf + extensions)
    utf.c      -- UTF-8/16 read functions (VdbeMemTranslate stubbed — Phase 6)

  Porting conventions follow passqlite3os.pas.
  NO Pascal Boolean — use i32/u8 with 0/1.
}

interface

uses
  passqlite3types,
  passqlite3internal,
  passqlite3os,
  BaseUnix,
  UnixType,
  Strings,
  SysUtils,
  Math;

{ ============================================================
  Forward / opaque types for not-yet-ported structs
  ============================================================ }

type
  Psqlite3db  = Pointer;   { forward: sqlite3 connection handle }
  PPsqlite3db = ^Psqlite3db;
  PParse      = Pointer;   { forward: Parse struct — Phase 6 }

{ ============================================================
  Section 0: Extra constants
  ============================================================ }

const
  SQLITE_NOMEM_BKPT = SQLITE_NOMEM;  { alias used by internal code }

  SQLITE_STATUS_MEMORY_USED        = 0;
  SQLITE_STATUS_PAGECACHE_USED     = 1;
  SQLITE_STATUS_PAGECACHE_OVERFLOW = 2;
  SQLITE_STATUS_SCRATCH_USED       = 3;  { Unused }
  SQLITE_STATUS_SCRATCH_OVERFLOW   = 4;  { Unused }
  SQLITE_STATUS_MALLOC_SIZE        = 5;
  SQLITE_STATUS_PARSER_STACK       = 6;
  SQLITE_STATUS_PAGECACHE_SIZE     = 7;
  SQLITE_STATUS_SCRATCH_SIZE       = 8;  { Unused }
  SQLITE_STATUS_MALLOC_COUNT       = 9;

  SQLITE_UTF8    = 1;
  SQLITE_UTF16LE = 2;
  SQLITE_UTF16BE = 3;
  SQLITE_UTF16   = 4;

  BITVEC_SZ    = 512;

{ ============================================================
  Section 1: sqlite3_mem_methods and sqlite3_mutex_methods types
  (parallel to sqliteInt.h; used in TSqlite3Config)
  ============================================================ }

type
  { sqlite3_mem_methods — allocator function table }
  Tsqlite3_mem_methods = record
    xMalloc:   function(sz: i32): Pointer; cdecl;
    xFree:     procedure(p: Pointer); cdecl;
    xRealloc:  function(p: Pointer; sz: i32): Pointer; cdecl;
    xSize:     function(p: Pointer): i32; cdecl;
    xRoundup:  function(sz: i32): i32; cdecl;
    xInit:     function(pAppData: Pointer): i32; cdecl;
    xShutdown: procedure(pAppData: Pointer); cdecl;
    pAppData:  Pointer;
  end;
  PTsqlite3_mem_methods = ^Tsqlite3_mem_methods;

  { sqlite3_mutex_methods — mutex function table }
  Tsqlite3_mutex_methods = record
    xMutexInit:    function: i32; cdecl;
    xMutexEnd:     function: i32; cdecl;
    xMutexAlloc:   function(id: i32): Psqlite3_mutex; cdecl;
    xMutexFree:    procedure(p: Psqlite3_mutex); cdecl;
    xMutexEnter:   procedure(p: Psqlite3_mutex); cdecl;
    xMutexTry:     function(p: Psqlite3_mutex): i32; cdecl;
    xMutexLeave:   procedure(p: Psqlite3_mutex); cdecl;
    xMutexHeld:    function(p: Psqlite3_mutex): i32; cdecl;
    xMutexNotheld: function(p: Psqlite3_mutex): i32; cdecl;
  end;

{ ============================================================
  Section 1.5: Page cache interface types (pcache.h / sqlite3.h)
  Added in Phase 3.A.
  ============================================================ }

const
  SQLITE_CONFIG_SINGLETHREAD_U = 1;
  SQLITE_CONFIG_MULTITHREAD_U  = 2;
  SQLITE_CONFIG_SERIALIZED_U   = 3;
  SQLITE_CONFIG_MALLOC     = 4;
  SQLITE_CONFIG_GETMALLOC  = 5;
  SQLITE_CONFIG_MUTEX_U    = 10;  { sqlite3_config(SQLITE_CONFIG_MUTEX, &methods) }
  SQLITE_CONFIG_GETMUTEX_U = 11;  { sqlite3_config(SQLITE_CONFIG_GETMUTEX, &methods) }
  SQLITE_CONFIG_PAGECACHE  = 7;   { sqlite3_config(SQLITE_CONFIG_PAGECACHE, pBuf, sz, N) }
  SQLITE_CONFIG_PCACHE2    = 14;  { sqlite3_config(SQLITE_CONFIG_PCACHE2, &methods2) }
  SQLITE_CONFIG_GETPCACHE2 = 19;

type
  Psqlite3_pcache_page = ^sqlite3_pcache_page;
  { sqlite3_pcache_page: base-class for a single cache line (sqlite3.h §8455) }
  sqlite3_pcache_page = record
    pBuf:   Pointer;   { Page data buffer — szPage bytes }
    pExtra: Pointer;   { Extra buffer — szExtra bytes; PgHdr lives here }
  end;

  Tsqlite3_pcache_methods2 = record
    iVersion:   i32;
    pArg:       Pointer;
    xInit:      function(pArg: Pointer): i32;
    xShutdown:  procedure(pArg: Pointer);
    xCreate:    function(szPage: i32; szExtra: i32; bPurgeable: i32): Pointer;
    xCachesize: procedure(p: Pointer; nCachesize: i32);
    xPagecount: function(p: Pointer): i32;
    xFetch:     function(p: Pointer; key: u32; createFlag: i32): Psqlite3_pcache_page;
    xUnpin:     procedure(p: Pointer; pPage: Psqlite3_pcache_page; discard: i32);
    xRekey:     procedure(p: Pointer; pPage: Psqlite3_pcache_page; oldKey: u32; newKey: u32);
    xTruncate:  procedure(p: Pointer; iLimit: u32);
    xDestroy:   procedure(p: Pointer);
    xShrink:    procedure(p: Pointer);
  end;
  PTsqlite3_pcache_methods2 = ^Tsqlite3_pcache_methods2;

  PPsqlite3_pcache_page = ^Psqlite3_pcache_page;

{ ============================================================
  Section 2: Global config record (TSqlite3Config / sqlite3Config)
  Only Phase-2-needed fields are fully ported; the rest are TBD.
  ============================================================ }

type
  Tsqlite3Localtime = function(aliasT, aliasTM: Pointer): i32; cdecl;

  TSqlite3Config = record
    bMemstat:         i32;    { True to enable memory status }
    bCoreMutex:       i32;    { True to enable core mutexing }
    bFullMutex:       i32;    { True to enable full mutexing }
    bOpenUri:         i32;    { True to interpret filenames as URIs }
    bUseCis:          i32;    { Use covering index scan }
    bSmallMalloc:     i32;    { Avoid large memory allocations if true }
    bExtraSchemaChecks: i32;  { Verify type,name,tbl_name in schema }
    mxStrlen:         i32;    { Maximum string length }
    neverCorrupt:     i32;    { Database is always well-formed }
    szLookaside:      i32;    { Default lookaside buffer size }
    nLookaside:       i32;    { Default lookaside buffer count }
    nStmtSpill:       i32;    { Stmt journal spill-to-disk threshold }
    m:                Tsqlite3_mem_methods;   { Low-level memory allocator }
    mutex:            Tsqlite3_mutex_methods; { Low-level mutex interface }
    pcache2:          Tsqlite3_pcache_methods2; { Pluggable page cache module }
    pPage:            Pointer;    { Page cache memory }
    szPage:           i32;        { Size of each page in pPage[] }
    nPage:            i32;        { Number of pages in pPage[] }
    mxParserStack:    i32;        { LIMIT_PARSER_STACK }
    sharedCacheEnabled: i32;      { true if shared-cache mode enabled }
    szPma:            u32;        { Maximum Sorter PMA size }
    isInit:           i32;        { True after initialization has finished }
    inProgress:       i32;        { True while initialization in progress }
    isMutexInit:      i32;        { True after mutexes are initialized }
    isMallocInit:     i32;        { True after malloc is initialized }
    isPCacheInit:     i32;        { True after pcache_init() }
    nRefInitMutex:    i32;        { Number of users of pInitMutex }
    pInitMutex:       Psqlite3_mutex; { Mutex used by sqlite3_initialize() }
    xLog:             Pointer;    { Function for logging — TBD }
    pLogArg:          Pointer;    { First argument to xLog() }
    mxMemdbSize:      i64;        { Default max memdb size }
    xTestCallback:    Pointer;    { Invoked by sqlite3FaultSim() }
    bLocaltimeFault:  i32;        { True to fail localtime() calls }
    xAltLocaltime:    Tsqlite3Localtime; { Alternative localtime() callback }
    iOnceResetThreshold: i32;     { When to reset OP_Once counters }
    szSorterRef:      u32;        { Min size in bytes to use sorter-refs }
    iPrngSeed:        u32;        { Alternative fixed seed for the PRNG }
    { TBD fields: pHeap,nHeap,mnHeap,mxHeap,szMmap,mxMmap (Phase 3-4) }
    pHeap:            Pointer;
    nHeap:            i32;
    mnHeap:           i32;
    mxHeap:           i32;
    szMmap:           i64;
    mxMmap:           i64;
  end;

{ ============================================================
  Section 3: Hash table types  (hash.c)
  ============================================================ }

type
  { _ht bucket used in the hash array }
  THashBucket = record
    count: u32;
    chain: Pointer; { ^THashElem — forward ref resolved in impl }
  end;
  PHashBucket = ^THashBucket;

  { Hash element — a doubly-linked list node }
  THashElem = record
    next, prev: Pointer;  { ^THashElem }
    data:       Pointer;
    pKey:       PChar;
    h:          u32;
  end;
  PHashElem = ^THashElem;

  { The Hash object itself }
  THash = record
    htsize: u32;          { Number of buckets in the hash table }
    count:  u32;          { Number of entries in this table }
    first:  PHashElem;    { First element of the hash chain }
    ht:     PHashBucket;  { the hash table }
  end;
  PHash = ^THash;

{ ============================================================
  Section 3b: sqlite3 connection struct and dependencies
  (sqliteInt.h: BusyHandler, Lookaside, Schema, Db, Savepoint, sqlite3)
  Added Phase 5.4 — needed by the VDBE executor.
  Field order matches C struct exactly for correctness.
  Opaque Pointer used for cross-unit types (PBtree, PVdbe, Parse, etc.)
  ============================================================ }

const
  SQLITE_N_LIMIT = 13;  { SQLITE_LIMIT_PARSER_DEPTH+1 = 12+1 }

  { Flags for sqlite3.flags (u64) }
  SQLITE_WriteSchema    = u64($00000001);
  SQLITE_LegacyFileFmt  = u64($00000002);
  SQLITE_FullColNames   = u64($00000004);
  SQLITE_FullFSync      = u64($00000008);
  SQLITE_CkptFullFSync  = u64($00000010);
  SQLITE_CacheSpill     = u64($00000020);
  SQLITE_ShortColNames  = u64($00000040);
  SQLITE_TrustedSchema  = u64($00000080);
  SQLITE_NullCallback   = u64($00000100);
  SQLITE_IgnoreChecks   = u64($00000200);
  SQLITE_StmtScanStatus = u64($00000400);  { Enable stmt_scanstatus() counters }
  SQLITE_ReverseOrder   = u64($00001000);
  SQLITE_RecTriggers    = u64($00002000);
  SQLITE_ForeignKeys    = u64($00004000);
  SQLITE_AutoIndex      = u64($00008000);
  SQLITE_EnableTrigger  = u64($00040000);
  SQLITE_DeferFKs       = u64($00080000);
  SQLITE_QueryOnly      = u64($00100000);
  SQLITE_CellSizeCk     = u64($00200000);
  SQLITE_ResetDatabase  = u64($02000000);  { Reset the database (sqliteInt.h:1856) }
  SQLITE_LegacyAlter    = u64($04000000);
  SQLITE_NoSchemaError  = u64($08000000);  { Do not report schema parse errors }
  { HI() flag bits — sqliteInt.h: HI(X) = u64(X)<<32 }
  SQLITE_CountRows      = u64($0000000100000000);  { HI(0x00001) }
  SQLITE_CorruptRdOnly  = u64($0000000200000000);  { HI(0x00002) — Prohibit writes due to error }
  SQLITE_ReadUncommit   = u64($0000000400000000);  { HI(0x00004) }
  SQLITE_FkNoAction     = u64($0000000800000000);  { HI(0x00008) }
  { sqliteInt.h:1875..1880 — DEBUG-only flag bits, HI(x) = u64(x) << 32. }
  SQLITE_SqlTrace       = u64($0010000000000000);  { HI(0x0100000) }
  SQLITE_VdbeListing    = u64($0020000000000000);  { HI(0x0200000) }
  SQLITE_VdbeTrace      = u64($0040000000000000);  { HI(0x0400000) }
  SQLITE_VdbeAddopTrace = u64($0080000000000000);  { HI(0x0800000) }
  SQLITE_VdbeEQP        = u64($0100000000000000);  { HI(0x1000000) }
  SQLITE_ParserTrace    = u64($0200000000000000);  { HI(0x2000000) }

  { Flags for sqlite3.mDbFlags }
  DBFLAG_SchemaChange   = $0002;
  DBFLAG_PreferBuiltin  = $0008;
  DBFLAG_Vacuum         = $0100;
  DBFLAG_VacuumInto     = $0200;

  { Schema flags }
  DB_SchemaLoaded  = $0001;
  DB_UnresetViews  = $0002;
  DB_ResetWanted   = $0008;

  { mTrace flags }
  SQLITE_TRACE_STMT    = $01;
  SQLITE_TRACE_PROFILE = $02;
  SQLITE_TRACE_ROW     = $04;
  SQLITE_TRACE_CLOSE   = $08;
  SQLITE_TRACE_LEGACY  = $40;
  SQLITE_TRACE_XPROFILE        = $80;  { sqliteInt.h:1646 — legacy xProfile in use }
  SQLITE_TRACE_NONLEGACY_MASK  = $0F;  { sqliteInt.h:1651 — public mTrace bits }

  { Conflict resolution actions }
  OE_None      = 0;
  OE_Rollback  = 1;
  OE_Abort     = 2;
  OE_Fail      = 3;
  OE_Ignore    = 4;
  OE_Replace   = 5;
  OE_Update    = 6;
  OE_Restrict  = 7;
  OE_SetNull   = 8;
  OE_SetDflt   = 9;
  OE_Cascade   = 10;
  OE_Default   = 11;

  { OPFLAG values (vdbe.c / sqliteInt.h) — exact values from sqliteInt.h }
  OPFLAG_NCHANGE       = $01;  { OP_Insert/Delete P5/P2: update db->nChange }
  OPFLAG_NOCHNG        = $01;  { OP_VColumn nochange for UPDATE }
  OPFLAG_EPHEM         = $01;  { OP_Column: ephemeral output ok }
  OPFLAG_ISUPDATE      = $04;  { OP_Insert is an SQL UPDATE }
  OPFLAG_AUXDELETE     = $04;  { OP_Delete: index in a DELETE op }
  OPFLAG_APPEND        = $08;  { likely to be an append }
  OPFLAG_FORDELETE     = $08;  { OP_Open: use BTREE_FORDELETE }
  OPFLAG_USESEEKRESULT = $10;  { try to avoid seek in BtreeInsert }
  OPFLAG_P2ISREG       = $10;  { P2 to OP_Open** is a register number }
  OPFLAG_LASTROWID     = $20;  { set to update db->lastRowid }
  OPFLAG_ISNOOP        = $40;  { OP_Delete does pre-update-hook only }
  OPFLAG_LENGTHARG     = $40;  { OP_Column only used for length() }
  OPFLAG_TYPEOFARG     = $80;  { OP_Column only used for typeof() }
  OPFLAG_BYTELENARG    = $C0;  { OP_Column only for octet_length() }
  OPFLAG_BULKCSR       = $01;  { OP_Open** used to open bulk cursor }
  OPFLAG_SEEKEQ        = $02;  { OP_Open** cursor uses EQ seek only }
  OPFLAG_SAVEPOSITION  = $02;  { OP_Delete/Insert: save cursor pos }
  OPFLAG_PREFORMAT     = $80;  { OP_Insert uses preformatted cell }
  OPFLAG_NOCHNG_MAGIC  = $6D;  { OP_MakeRecord: serialtype 10 is ok }
  OPFLAG_PERMUTE       = $01;  { OP_Compare: use the permutation }

  { BTREE cursor flags (btree.h) }
  BTREE_WRCSR    = $00000004;
  BTREE_BULKLOAD = $00000001;
  BTREE_SEEK_EQ  = $00000002;
  BTREE_FORDELETE= $00000008;

type
  { BusyHandler (sqliteInt.h:1216) }
  TBusyHandler = record
    xBusyHandler : function(p: Pointer; n: i32): i32; cdecl;
    pBusyArg     : Pointer;
    nBusy        : i32;
  end;
  PBusyHandler = ^TBusyHandler;

  { LookasideSlot (sqliteInt.h:1606) }
  PLookasideSlot = ^TLookasideSlot;
  TLookasideSlot = record
    pNext: PLookasideSlot;
  end;

  { Lookaside (sqliteInt.h:1587) }
  TLookaside = record
    bDisable  : u32;
    sz        : u16;
    szTrue    : u16;
    bMalloced : u8;
    nSlot     : u32;
    anStat    : array[0..2] of u32;
    pInit     : PLookasideSlot;
    pFree     : PLookasideSlot;
    pSmallInit: PLookasideSlot;
    pSmallFree: PLookasideSlot;
    pMiddle   : Pointer;
    pStart    : Pointer;
    pEnd      : Pointer;
    pTrueEnd  : Pointer;
  end;
  PLookaside = ^TLookaside;

  { Schema (sqliteInt.h:1499) }
  PSchema = ^TSchema;
  TSchema = record
    schema_cookie : i32;
    iGeneration   : i32;
    tblHash       : THash;
    idxHash       : THash;
    trigHash      : THash;
    fkeyHash      : THash;
    pSeqTab       : Pointer;  { PTable — opaque until Phase 6 }
    file_format   : u8;
    enc           : u8;
    schemaFlags   : u16;
    cache_size    : i32;
  end;

  { Db (sqliteInt.h:1474) }
  PDb = ^TDb;
  TDb = record
    zDbSName    : PAnsiChar;
    pBt         : Pointer;   { PBtree — opaque (btree uses util, circular) }
    safety_level: u8;
    bSyncSet    : u8;
    pSchema     : PSchema;
  end;

  { Savepoint (sqliteInt.h:2190) }
  PSavepoint = ^TSavepoint;
  TSavepoint = record
    zName            : PAnsiChar;
    nDeferredCons    : i64;
    nDeferredImmCons : i64;
    pNext            : PSavepoint;
  end;

  { sqlite3InitInfo sub-struct (sqliteInt.h:1700) }
  Tsqlite3InitInfo = record
    newTnum  : u32;   { Pgno }
    iDb      : u8;
    busy     : u8;
    flags    : u8;    { orphanTrigger:1, imposterTable:2, reopenMemdb:1 packed }
    azInit   : ^PAnsiChar;
  end;

  { sqlite3 trace union (sqliteInt.h:1716) }
  Tsqlite3TraceUnion = record
    case Boolean of
      False: (xLegacy: procedure(p: Pointer; s: PAnsiChar); cdecl);
      True:  (xV2: function(n: u32; p: Pointer; x: Pointer; y: Pointer): i32; cdecl);
  end;

  { DbClientData stub }
  TDbClientData = record
    pData: Pointer;
    xDestroyData: procedure(p: Pointer); cdecl;
    pNext: Pointer;
  end;
  PDbClientData = ^TDbClientData;

  { Full sqlite3 connection struct (sqliteInt.h:1662)
    Field order matches C struct for the oracle build configuration:
      NOT SQLITE_OMIT_DEPRECATED (xProfile present)
      NOT SQLITE_OMIT_VIRTUALTABLE (nVTrans etc. present)
      NOT SQLITE_OMIT_WAL (xWalCallback present)
      NOT SQLITE_OMIT_PROGRESS_CALLBACK (xProgress present)
      NOT SQLITE_OMIT_AUTHORIZATION (xAuth present)
      SQLITE_ENABLE_PREUPDATE_HOOK gates the pPreUpdate* block (opt-in)
      NOT SQLITE_ENABLE_SETLK_TIMEOUT (setlkTimeout NOT present)
      SQLITE_ENABLE_UNLOCK_NOTIFY gates the pBlockingConnection block (opt-in) }
  PTsqlite3 = ^Tsqlite3;
  Tsqlite3 = record
    pVfs           : Pointer;          { sqlite3_vfs* }
    pVdbe          : Pointer;          { Vdbe* — opaque (circular) }
    pDfltColl      : Pointer;          { CollSeq* — opaque }
    mutex          : Pointer;          { sqlite3_mutex* }
    aDb            : PDb;              { All backends (dynamic array) }
    nDb            : i32;              { Number of backends currently in use }
    mDbFlags       : u32;
    flags          : u64;
    lastRowid      : i64;
    szMmap         : i64;
    nSchemaLock    : u32;
    openFlags      : u32;
    errCode        : i32;
    errByteOffset  : i32;
    errMask        : i32;
    iSysErrno      : i32;
    dbOptFlags     : u32;
    enc            : u8;
    autoCommit     : u8;
    temp_store     : u8;
    mallocFailed   : u8;
    bBenignMalloc  : u8;
    dfltLockMode   : u8;
    nextAutovac    : Int8;
    suppressErr    : u8;
    vtabOnConflict : u8;
    isTransactionSavepoint : u8;
    mTrace         : u8;
    noSharedCache  : u8;
    nSqlExec       : u8;
    eOpenState     : u8;
    nFpDigit       : u8;
    nextPagesize   : i32;
    nChange        : i64;
    nTotalChange   : i64;
    aLimit         : array[0..SQLITE_N_LIMIT-1] of i32;
    nMaxSorterMmap : i32;
    init           : Tsqlite3InitInfo;
    nVdbeActive    : i32;
    nVdbeRead      : i32;
    nVdbeWrite     : i32;
    nVdbeExec      : i32;
    nVDestroy      : i32;
    nExtension     : i32;
    aExtension     : ^Pointer;
    trace          : Tsqlite3TraceUnion;
    pTraceArg      : Pointer;
    xProfile       : Pointer;          { profiling callback }
    pProfileArg    : Pointer;
    pCommitArg     : Pointer;
    xCommitCallback: function(p: Pointer): i32; cdecl;
    pRollbackArg   : Pointer;
    xRollbackCallback: procedure(p: Pointer); cdecl;
    pUpdateArg     : Pointer;
    xUpdateCallback: Pointer;
    pAutovacPagesArg: Pointer;
    xAutovacDestr  : procedure(p: Pointer); cdecl;
    xAutovacPages  : Pointer;
    pParse         : Pointer;          { PParse — opaque }
{$IFDEF SQLITE_ENABLE_PREUPDATE_HOOK}
    pPreUpdateArg     : Pointer;        { First argument to xPreUpdateCallback }
    xPreUpdateCallback: Pointer;        { Registered via sqlite3_preupdate_hook }
    pPreUpdate        : Pointer;        { PPreUpdate — context for active hook }
{$ENDIF}
    xWalCallback   : Pointer;
    pWalArg        : Pointer;
    xCollNeeded    : Pointer;
    xCollNeeded16  : Pointer;
    pCollNeededArg : Pointer;
    pErr           : Pointer;          { sqlite3_value* }
    u1             : record
      case Boolean of
        False: (isInterrupted: i32);   { volatile in C; i32 here }
        True:  (notUsed1: Double);
    end;
    lookaside      : TLookaside;
    xAuth          : Pointer;          { sqlite3_xauth — authorization callback }
    pAuthArg       : Pointer;
    xProgress      : function(p: Pointer): i32; cdecl;
    pProgressArg   : Pointer;
    nProgressOps   : u32;
    nVTrans        : i32;
    aModule        : THash;
    pVtabCtx       : Pointer;
    aVTrans        : ^Pointer;
    pDisconnect    : Pointer;
    aFunc          : THash;
    aCollSeq       : THash;
    busyHandler    : TBusyHandler;
    aDbStatic      : array[0..1] of TDb;
    pSavepoint     : PSavepoint;
    nAnalysisLimit : i32;
    busyTimeout    : i32;
    nSavepoint     : i32;
    nStatement     : i32;
    nDeferredCons  : i64;
    nDeferredImmCons: i64;
    pnBytesFreed   : Pi32;
    pDbData        : PDbClientData;
    nSpill         : u64;
{$IFDEF SQLITE_ENABLE_UNLOCK_NOTIFY}
    { The following variables are all protected by the STATIC_MAIN mutex,
      not by sqlite3.mutex.  They are used by code in notify.c. }
    pBlockingConnection : PTsqlite3;    { Connection that caused SQLITE_LOCKED }
    pUnlockConnection   : PTsqlite3;    { Connection to watch for unlock }
    pUnlockArg          : Pointer;      { Argument to xUnlockNotify }
    xUnlockNotify       : Pointer;      { Unlock notify callback }
    pNextBlocked        : PTsqlite3;    { Next in list of all blocked connections }
{$ENDIF}
  end;

{ ============================================================
  Section 4: Bitvec type  (bitvec.c)
  ============================================================ }

const
  BITVEC_USIZE = ((BITVEC_SZ - (3*SizeOf(u32))) div SizeOf(Pointer)) * SizeOf(Pointer);
  BITVEC_TELEM_SIZE = 1; { sizeof(u8) }
  BITVEC_SZELEM = 8;
  BITVEC_NELEM = BITVEC_USIZE div BITVEC_TELEM_SIZE;
  BITVEC_NBIT  = BITVEC_NELEM * BITVEC_SZELEM;
  BITVEC_NINT  = BITVEC_USIZE div 4; { sizeof(u32) }
  BITVEC_MXHASH = BITVEC_NINT div 2;
  BITVEC_NPTR  = BITVEC_USIZE div SizeOf(Pointer);

type
  PBitvec = ^TBitvec;
  TBitvecUnion = record
    case byte of
      0: (aBitmap: array[0..BITVEC_NELEM-1] of u8);
      1: (aHash:   array[0..BITVEC_NINT-1] of u32);
      2: (apSub:   array[0..BITVEC_NPTR-1] of PBitvec);
  end;
  TBitvec = record
    iSize:    u32;
    nSet:     u32;
    iDivisor: u32;
    u:        TBitvecUnion;
  end;

{ ============================================================
  Section 5: Status type  (status.c)
  ============================================================ }

type
  sqlite3StatValueType = i64;
  Tsqlite3StatType = record
    nowValue: array[0..9] of sqlite3StatValueType;
    mxValue:  array[0..9] of sqlite3StatValueType;
  end;

{ ============================================================
  Section 6: PRNG state  (random.c)
  ============================================================ }

type
  Tsqlite3PrngType = record
    s:   array[0..15] of u32;  { 64 bytes of chacha20 state }
    out_: array[0..63] of u8;  { Output bytes }
    n:   u8;                   { Output bytes remaining }
  end;

{ ============================================================
  Section 7: malloc_usable_size (mem1.c / Linux)
  ============================================================ }

function malloc_usable_size(p: Pointer): csize_t;
  external 'c' name 'malloc_usable_size';

{ ============================================================
  Exported globals
  ============================================================ }

var
  sqlite3UpperToLower: array[0..273] of u8;
  sqlite3CtypeMap:     array[0..255] of u8;
  sqlite3GlobalConfig: TSqlite3Config;

  { main.c:148 / :157 — public extern globals.  Application can override via
    the deprecated SQLITE_DBCONFIG_TEMP_DIRECTORY / DATA_DIRECTORY pragmas
    or by direct assignment.  C type is `char *` (mutable, may point to a
    sqlite3_mprintf-allocated buffer that the app is expected to free). }
  sqlite3_temp_directory: PAnsiChar = nil;
  sqlite3_data_directory: PAnsiChar = nil;

  { main.c:138 — sqlite3IoTrace global I/O-trace hook.  Upstream this is a
    printf-like `void (*)(const char*, ...)` defined only under
    SQLITE_ENABLE_IOTRACE; the shell references it via `extern`.  This port
    does not compile SQLITE_ENABLE_IOTRACE, so the IOTRACE() call sites in
    pager/vdbe stay faithful no-ops, but the hook variable is provided
    unconditionally (initialised to nil) so `.iotrace`-style tooling has a
    well-defined symbol to install a sink into.  Pascal cannot express a
    C varargs callback, so the exposed type takes the pre-rendered string. }
  sqlite3IoTrace: procedure(zMsg: PAnsiChar); cdecl = nil;

{ ============================================================
  Exported function declarations
  ============================================================ }

{ Character classification (inline wrappers — from sqliteInt.h macros) }
function sqlite3Isspace(x: u8): i32; inline;
function sqlite3Isalnum(x: u8): i32; inline;
function sqlite3Isalpha(x: u8): i32; inline;
function sqlite3Isdigit(x: u8): i32; inline;
function sqlite3Isxdigit(x: u8): i32; inline;
function sqlite3Isupper(x: u8): i32; inline;
function sqlite3Islower(x: u8): i32; inline;
function sqlite3Toupper(x: u8): u8; inline;
function sqlite3Tolower(x: u8): u8; inline;

{ String utilities (util.c) }
function  sqlite3HexToInt(h: i32): u8; inline;
function  sqlite3HexToBlob(db: Psqlite3db; z: PAnsiChar; n: i32): Pointer;
function  sqlite3Strlen30(z: PChar): i32;
function  sqlite3Strlen30NN(z: PChar): i32;
function  sqlite3StrICmp(zLeft, zRight: PChar): i32;
function  sqlite3_stricmp(zLeft, zRight: PChar): i32;
function  sqlite3_strnicmp(zLeft, zRight: PChar; N: i32): i32;
function  sqlite3StrIHash(z: PChar): u8;
function  sqlite3AtoF(zIn: PChar; out pResult: Double): i32;
function  sqlite3Atoi64(zNum: PChar; out pNum: i64; length: i32; enc: u8): i32;
function  sqlite3Int64ToText(v: i64; zOut: PChar): i32;
function  sqlite3DecOrHexToI64(z: PChar; out pOut: i64): i32;
function  sqlite3IsOverflow(x: Double): i32;

{ VList — variable name/number mapping (util.c:2155..2249).
  pVList is a packed int array; layout documented at util.c:2156. }
function  sqlite3VListAdd(db: Psqlite3db; pIn: Pointer;
                          zName: PAnsiChar; nName: i32; iVal: i32): Pointer;
function  sqlite3VListNumToName(pIn: Pointer; iVal: i32): PAnsiChar;
function  sqlite3VListNameToNum(pIn: Pointer;
                                zName: PAnsiChar; nName: i32): i32;

{ Big-endian 4-byte accessors (util.c) }
function  sqlite3Get4byte(p: Pu8): u32;
procedure sqlite3Put4byte(p: Pu8; v: u32);

{ Varint codec (util.c) }
function sqlite3PutVarint(p: Pu8; v: u64): i32;
function sqlite3GetVarint(p: Pu8; out v: u64): u8;
function sqlite3GetVarint32(p: Pu8; out v: u32): u8; inline;
function sqlite3VarintLen(v: u64): i32;

{ Hash table (hash.c) }
procedure sqlite3HashInit(pNew: PHash);
procedure sqlite3HashClear(pH: PHash);
function  sqlite3HashFind(pH: PHash; pKey: PChar): Pointer;
function  sqlite3HashInsert(pH: PHash; pKey: PChar; data: Pointer): Pointer;

{ PRNG (random.c) }
procedure sqlite3_randomness(N: i32; pBuf: Pointer);
procedure sqlite3PrngSaveState;
procedure sqlite3PrngRestoreState;

{ Local: VFS randomness helper }
function sqlite3OsRandomness(pVfs: Pointer; nByte: i32; zBufOut: PChar): i32;

{ Bitvec (bitvec.c) }
function  sqlite3BitvecCreate(iSize: u32): PBitvec;
function  sqlite3BitvecTest(p: PBitvec; i: u32): i32;
function  sqlite3BitvecTestNotNull(p: PBitvec; i: u32): i32;
function  sqlite3BitvecSet(p: PBitvec; i: u32): i32;
procedure sqlite3BitvecClear(p: PBitvec; i: u32; pBuf: Pointer);
procedure sqlite3BitvecDestroy(p: PBitvec);
function  sqlite3BitvecSize(p: PBitvec): u32;
function  sqlite3BitvecBuiltinTest(sz: i32; aOp: Pi32): i32;

{ Status (status.c) }
function  sqlite3StatusValue(op: i32): i64;
procedure sqlite3StatusUp(op: i32; N: i32);
procedure sqlite3StatusDown(op: i32; N: i32);
procedure sqlite3StatusHighwater(op: i32; X: i32);
function  sqlite3_status64(op: i32; pCurrent: Pi64; pHighwater: Pi64;
            resetFlag: i32): i32;
function  sqlite3_status(op: i32; pCurrent: Pi32; pHighwater: Pi32;
            resetFlag: i32): i32;

{ Malloc layer (malloc.c + mem1.c) }
function  sqlite3MallocSize(p: Pointer): i32;
function  sqlite3MemIsDefault: i32;
function  sqlite3Malloc(n: i32): Pointer;
function  sqlite3Realloc(p: Pointer; nBytes: u64): Pointer;
function  sqlite3MallocZero64(n: u64): Pointer;
function  sqlite3DbMalloc(db: Psqlite3db; n: i32): Pointer;
function  sqlite3DbMallocZero(db: Psqlite3db; n: u64): Pointer;
function  sqlite3DbMallocRaw(db: Psqlite3db; n: u64): Pointer;
function  sqlite3DbMallocRawNN(db: Psqlite3db; n: u64): Pointer;
procedure sqlite3DbFree(db: Psqlite3db; p: Pointer);
procedure sqlite3DbFreeNN(db: Psqlite3db; p: Pointer);
function  sqlite3DbStrDup(db: Psqlite3db; z: PChar): PChar;
function  sqlite3DbStrNDup(db: Psqlite3db; z: PChar; n: u64): PChar;
function  sqlite3DbRealloc(db: Psqlite3db; p: Pointer; n: u64): Pointer;
function  sqlite3DbMallocSize(db: Psqlite3db; p: Pointer): i32;
function  sqlite3DbReallocOrFree(db: Psqlite3db; p: Pointer; n: u64): Pointer;
procedure sqlite3SetString(pz: PPChar; db: Psqlite3db; zNew: PChar);
function  sqlite3ArrayAllocate(db: Psqlite3db; pArray: Pointer;
                               szEntry: i32; pnEntry: Pi32;
                               pIdx: Pi32): Pointer;
procedure sqlite3OomFault(db: Psqlite3db);
procedure sqlite3OomClear(db: Psqlite3db);
function  sqlite3ApiExit(db: Psqlite3db; rc: i32): i32;
procedure sqlite3MemSetDefault;
function  sqlite3MallocInit: i32;
procedure sqlite3MallocEnd;
function  sqlite3MallocMutex: Psqlite3_mutex;
function  sqlite3_memory_used: i64;
function  sqlite3HeapNearlyFull: i32;
function  sqlite3SoftHeapLimit64(n: i64): i64;
function  sqlite3HardHeapLimit64(n: i64): i64;

{ Reference-counted string/blob (RCStr) — printf.c.
  An RCStr is a libc-malloc'd buffer prefixed by an 8-byte refcount header.
  The pointer returned to the caller addresses the payload (header is at
  z - SizeOf(TRCStr)).  sqlite3RCStrUnref is cdecl so it can be passed
  directly to sqlite3_result_text* as the xDel destructor. }
function  sqlite3RCStrNew(N: u64): PAnsiChar;
function  sqlite3RCStrRef(z: PAnsiChar): PAnsiChar;
procedure sqlite3RCStrUnref(z: Pointer); cdecl;
function  sqlite3RCStrResize(z: PAnsiChar; N: u64): PAnsiChar;

{ Fault / benign malloc hooks (fault.c) }
procedure sqlite3BenignMallocHooks(xBegin, xEnd: Pointer);
procedure sqlite3BeginBenignMalloc;
procedure sqlite3EndBenignMalloc;

{ Fault-sim (util.c) }
function sqlite3FaultSim(iTest: i32): i32;

{ printf (printf.c — implemented via libc vasprintf + extensions) }
function sqlite3_vmprintf(zFormat: PChar; va: Pointer): PChar; cdecl;
function sqlite3_mprintf(zFormat: PChar): PChar; cdecl;
function sqlite3_vsnprintf(n: i32; zBuf: PChar; zFormat: PChar; va: Pointer): PChar; cdecl;
function sqlite3_snprintf(n: i32; zBuf: PChar; zFormat: PChar): PChar; cdecl;

{ UTF utilities (utf.c) }
function sqlite3Utf8Read(pIn: PPChar): u32;
function sqlite3Utf8ReadLimited(z: Pu8; n: i32; out piOut: u32): i32;
function sqlite3Utf8CharLen(z: PChar; nByte: i32): i32;
function sqlite3AppendOneUtf8Character(zOut: PChar; v: u32): i32;
procedure sqlite3UtfSelfTest;

{ Config (main.c §sqlite3_config — minimal Phase 3 stub) }
function  sqlite3_config(op: i32; pArg: Pointer): i32; overload;

{ Pragma/URI helpers (pragma.c, main.c) }
function sqlite3GetBoolean(z: PChar; dflt: u8): u8;
function sqlite3_uri_parameter(zFilename: PChar; zParam: PChar): PChar;
function sqlite3_uri_boolean(zFilename: PChar; zParam: PChar; bDflt: i32): i32;
procedure sqlite3FileSuffix3(zBaseFilename, z: PChar);
function sqlite3_uri_int64(zFilename: PChar; zParam: PChar; bDflt: i64): i64;
function sqlite3_uri_key(zFilename: PChar; N: i32): PChar;
function sqlite3_filename_database(zFilename: PChar): PChar;
function sqlite3_filename_journal(zFilename: PChar): PChar;
function sqlite3_filename_wal(zFilename: PChar): PChar;
procedure sqlite3_free_filename(p: PChar);
function sqlite3_create_filename(zDatabase, zJournal, zWal: PChar;
  nParam: i32; azParam: PPChar): PChar; cdecl;
function sqlite3ParseUri(zDefaultVfs: PChar; zUri: PChar;
  pFlags: Pu32; ppVfs: Pointer; pzFile: PPChar;
  pzErrMsg: PPChar): i32;
function sqlite3Atoi(z: PChar): i32;

{ Alignment helpers (used by pcache and btree) }
function ROUND8(n: SizeInt): SizeInt; inline;
function ROUNDDOWN8(n: SizeInt): SizeInt; inline;
function SQLITE_WITHIN(p, pStart, pEnd: Pointer): Boolean; inline;

{ String helpers (util.c) }
procedure sqlite3Dequote(z: PAnsiChar);
function  sqlite3DbSpanDup(db: Psqlite3db; zStart: PAnsiChar; zEnd: PAnsiChar): PAnsiChar;
procedure sqlite3DbNNFreeNN(db: Psqlite3db; p: Pointer);
function  sqlite3GetInt32(zNum: PAnsiChar; pValue: Pi32): i32;
function  sqlite3GetUInt32(z: PAnsiChar; pI: Pu32): i32;

{ Pcache1 mutex getter (set by pcache1Init) }
function  sqlite3Pcache1Mutex: Psqlite3_mutex;

var
  gPcache1Mutex: Psqlite3_mutex = nil;  { set by pcache1Init — interface-visible }

  { Hook installed by passqlite3pcache.initialization so sqlite3_config can
    populate sqlite3GlobalConfig.pcache2 with defaults from SQLITE_CONFIG_GETPCACHE2
    without a circular uses-clause (passqlite3pcache already uses passqlite3util).
    Mirrors C main.c:564..574 — call SetDefault when xInit==0 before copying. }
  gPCacheSetDefaultHook: procedure = nil;

{ util.c:273 — shared by the VDBE and printf. TParse lives in codegen. }
type
  TErrorToParserFn = function(db: PTsqlite3; errCode: i32): i32;
var
  gErrorToParser: TErrorToParserFn;

{ printf hook — installed by passqlite3printf.initialization to break the
  uses cycle (passqlite3printf already imports passqlite3util).  When set,
  sqlite3_mprintf / sqlite3_snprintf route their format strings through
  sqlite3FormatStr so `%%` and other no-arg-consuming specifiers are
  processed faithfully.  Pascal callers that need varargs use
  sqlite3PfMprintf / sqlite3MPrintf directly — the cdecl entries below
  cannot extract C varargs from a Pascal-defined body in FPC. }
type
  TSqlite3FormatNoArgs = function(zFormat: PAnsiChar): AnsiString;
var
  sqlite3FormatNoArgsHook: TSqlite3FormatNoArgs = nil;

implementation

{ ============================================================
  libc helpers
  ============================================================ }

function libc_vasprintf(out strp: PChar; fmt: PChar; ap: Pointer): i32; external 'c' name 'vasprintf';
function libc_vsnprintf(str: PChar; size: csize_t; fmt: PChar; ap: Pointer): i32; external 'c' name 'vsnprintf';
function libc_snprintf_uri(str: PChar; size: csize_t; fmt: PChar): i32; cdecl; varargs; external 'c' name 'snprintf';
function libc_pow(base, exp: Double): Double; external 'c' name 'pow';
function libc_strtod(nptr: PAnsiChar; endptr: PPAnsiChar): Double; external 'c' name 'strtod';

{ ============================================================
  Global variable initialisations (from global.c)
  ============================================================ }

procedure InitUpperToLower;
{ ASCII table: upper-case letters mapped to lower-case; rest identity. }
const
  tbl: array[0..273] of u8 = (
      0,  1,  2,  3,  4,  5,  6,  7,  8,  9, 10, 11, 12, 13, 14, 15, 16, 17,
     18, 19, 20, 21, 22, 23, 24, 25, 26, 27, 28, 29, 30, 31, 32, 33, 34, 35,
     36, 37, 38, 39, 40, 41, 42, 43, 44, 45, 46, 47, 48, 49, 50, 51, 52, 53,
     54, 55, 56, 57, 58, 59, 60, 61, 62, 63, 64, 97, 98, 99,100,101,102,103,
    104,105,106,107,108,109,110,111,112,113,114,115,116,117,118,119,120,121,
    122, 91, 92, 93, 94, 95, 96, 97, 98, 99,100,101,102,103,104,105,106,107,
    108,109,110,111,112,113,114,115,116,117,118,119,120,121,122,123,124,125,
    126,127,128,129,130,131,132,133,134,135,136,137,138,139,140,141,142,143,
    144,145,146,147,148,149,150,151,152,153,154,155,156,157,158,159,160,161,
    162,163,164,165,166,167,168,169,170,171,172,173,174,175,176,177,178,179,
    180,181,182,183,184,185,186,187,188,189,190,191,192,193,194,195,196,197,
    198,199,200,201,202,203,204,205,206,207,208,209,210,211,212,213,214,215,
    216,217,218,219,220,221,222,223,224,225,226,227,228,229,230,231,232,233,
    234,235,236,237,238,239,240,241,242,243,244,245,246,247,248,249,250,251,
    252,253,254,255,
    { Comparison extension (18 extra bytes — UBSAN workaround) }
    1, 0, 0, 1, 1, 0,   { aLTb }
    0, 1, 0, 1, 0, 1,   { aEQb }
    1, 0, 1, 0, 0, 1    { aGTb }
  );
var i: i32;
begin
  for i := 0 to 273 do sqlite3UpperToLower[i] := tbl[i];
end;

procedure InitCtypeMap;
const
  tbl: array[0..255] of u8 = (
    $00,$00,$00,$00,$00,$00,$00,$00, $00,$01,$01,$01,$01,$01,$00,$00,
    $00,$00,$00,$00,$00,$00,$00,$00, $00,$00,$00,$00,$00,$00,$00,$00,
    $01,$00,$80,$00,$40,$00,$00,$80, $00,$00,$00,$00,$00,$00,$00,$00,
    $0c,$0c,$0c,$0c,$0c,$0c,$0c,$0c, $0c,$0c,$00,$00,$00,$00,$00,$00,
    $00,$0a,$0a,$0a,$0a,$0a,$0a,$02, $02,$02,$02,$02,$02,$02,$02,$02,
    $02,$02,$02,$02,$02,$02,$02,$02, $02,$02,$02,$80,$00,$00,$00,$40,
    $80,$2a,$2a,$2a,$2a,$2a,$2a,$22, $22,$22,$22,$22,$22,$22,$22,$22,
    $22,$22,$22,$22,$22,$22,$22,$22, $22,$22,$22,$00,$00,$00,$00,$00,
    $40,$40,$40,$40,$40,$40,$40,$40, $40,$40,$40,$40,$40,$40,$40,$40,
    $40,$40,$40,$40,$40,$40,$40,$40, $40,$40,$40,$40,$40,$40,$40,$40,
    $40,$40,$40,$40,$40,$40,$40,$40, $40,$40,$40,$40,$40,$40,$40,$40,
    $40,$40,$40,$40,$40,$40,$40,$40, $40,$40,$40,$40,$40,$40,$40,$40,
    $40,$40,$40,$40,$40,$40,$40,$40, $40,$40,$40,$40,$40,$40,$40,$40,
    $40,$40,$40,$40,$40,$40,$40,$40, $40,$40,$40,$40,$40,$40,$40,$40,
    $40,$40,$40,$40,$40,$40,$40,$40, $40,$40,$40,$40,$40,$40,$40,$40,
    $40,$40,$40,$40,$40,$40,$40,$40, $40,$40,$40,$40,$40,$40,$40,$40
  );
var i: i32;
begin
  for i := 0 to 255 do sqlite3CtypeMap[i] := tbl[i];
end;

procedure InitGlobalConfig;
begin
  FillChar(sqlite3GlobalConfig, SizeOf(sqlite3GlobalConfig), 0);
  sqlite3GlobalConfig.bMemstat    := 1;      { SQLITE_DEFAULT_MEMSTATUS }
  sqlite3GlobalConfig.bCoreMutex  := 1;
  sqlite3GlobalConfig.bFullMutex  := 1;      { SQLITE_THREADSAFE==1 }
  sqlite3GlobalConfig.bOpenUri    := 0;
  sqlite3GlobalConfig.bUseCis     := 1;
  sqlite3GlobalConfig.bSmallMalloc := 0;
  sqlite3GlobalConfig.bExtraSchemaChecks := 1;
  sqlite3GlobalConfig.mxStrlen    := $7ffffffe;
  sqlite3GlobalConfig.neverCorrupt := 0;
  sqlite3GlobalConfig.szLookaside := 1200;
  sqlite3GlobalConfig.nLookaside  := 40;
  sqlite3GlobalConfig.nStmtSpill  := 64*1024;
  sqlite3GlobalConfig.szPage      := 0;
  sqlite3GlobalConfig.nPage       := SQLITE_DEFAULT_PCACHE_INITSZ;
  sqlite3GlobalConfig.mxParserStack := 0;
  sqlite3GlobalConfig.sharedCacheEnabled := 0;
  sqlite3GlobalConfig.szPma       := 250;
  sqlite3GlobalConfig.iOnceResetThreshold := $7ffffffe;
  sqlite3GlobalConfig.szSorterRef := 512;
  sqlite3GlobalConfig.mxMemdbSize := 1073741824;
end;

{ ============================================================
  Section: Character classification  (from sqliteInt.h macros)
  ============================================================ }

function sqlite3Isspace(x: u8): i32; inline;
begin
  if (sqlite3CtypeMap[x] and $01) <> 0 then Result := 1 else Result := 0;
end;

function sqlite3Isalnum(x: u8): i32; inline;
begin
  if (sqlite3CtypeMap[x] and $06) <> 0 then Result := 1 else Result := 0;
end;

function sqlite3Isalpha(x: u8): i32; inline;
begin
  if (sqlite3CtypeMap[x] and $02) <> 0 then Result := 1 else Result := 0;
end;

function sqlite3Isdigit(x: u8): i32; inline;
begin
  if (sqlite3CtypeMap[x] and $04) <> 0 then Result := 1 else Result := 0;
end;

function sqlite3Isxdigit(x: u8): i32; inline;
begin
  if (sqlite3CtypeMap[x] and $08) <> 0 then Result := 1 else Result := 0;
end;

function sqlite3Isupper(x: u8): i32; inline;
begin
  if (sqlite3CtypeMap[x] and $20) <> 0 then Result := 0 else
  if (sqlite3CtypeMap[x] and $02) <> 0 then Result := 1 else Result := 0;
end;

function sqlite3Islower(x: u8): i32; inline;
begin
  if (sqlite3CtypeMap[x] and $20) <> 0 then Result := 1 else Result := 0;
end;

function sqlite3Toupper(x: u8): u8; inline;
begin
  Result := x and not (sqlite3CtypeMap[x] and $20);
end;

function sqlite3Tolower(x: u8): u8; inline;
begin
  Result := sqlite3UpperToLower[x];
end;

{ ============================================================
  Section: String utilities  (util.c)
  ============================================================ }

function sqlite3Strlen30(z: PChar): i32;
begin
  if z = nil then Exit(0);
  Result := $3fffffff and i32(StrLen(z));
end;

function sqlite3StrICmp(zLeft, zRight: PChar): i32;
var
  a, b: Pu8;
  c, x: i32;
begin
  a := Pu8(zLeft);
  b := Pu8(zRight);
  repeat
    c := a^;
    x := b^;
    if c = x then begin
      if c = 0 then break;
    end else begin
      c := i32(sqlite3UpperToLower[c]) - i32(sqlite3UpperToLower[x]);
      if c <> 0 then break;
    end;
    Inc(a); Inc(b);
  until False;
  Result := c;
end;

{ ============================================================
  VList — packed int array carrying (iVal, nSlot, zName) triples.
  Direct port of util.c:2155..2249.
  ============================================================ }

function sqlite3VListAdd(db: Psqlite3db; pIn: Pointer;
                         zName: PAnsiChar; nName: i32; iVal: i32): Pointer;
var
  nInt:   i32;
  i:      i32;
  pa:     Pi32;
  pOut:   Pointer;
  nAlloc: i64;
  z:      PAnsiChar;
begin
  nInt := nName div 4 + 3;
  pa := Pi32(pIn);
  Assert((pa = nil) or (pa[0] >= 3));
  if (pa = nil) or (pa[1] + nInt > pa[0]) then begin
    if pa <> nil then nAlloc := 2 * i64(pa[0]) + nInt
    else              nAlloc := 10 + nInt;
    pOut := sqlite3DbRealloc(db, pIn, u64(nAlloc) * SizeOf(i32));
    if pOut = nil then begin Result := pIn; Exit; end;
    if pa = nil then Pi32(pOut)[1] := 2;
    pa := Pi32(pOut);
    pa[0] := i32(nAlloc);
    pIn := pOut;
  end;
  i := pa[1];
  pa[i]     := iVal;
  pa[i + 1] := nInt;
  z := PAnsiChar(@pa[i + 2]);
  pa[1] := i + nInt;
  Assert(pa[1] <= pa[0]);
  if nName > 0 then Move(zName^, z^, nName);
  z[nName] := #0;
  Result := pIn;
end;

function sqlite3VListNumToName(pIn: Pointer; iVal: i32): PAnsiChar;
var pa: Pi32; i, mx: i32;
begin
  if pIn = nil then begin Result := nil; Exit; end;
  pa := Pi32(pIn);
  mx := pa[1];
  i  := 2;
  while True do begin
    if pa[i] = iVal then begin
      Result := PAnsiChar(@pa[i + 2]);
      Exit;
    end;
    Inc(i, pa[i + 1]);
    if i >= mx then Break;
  end;
  Result := nil;
end;

function sqlite3VListNameToNum(pIn: Pointer;
                               zName: PAnsiChar; nName: i32): i32;
var pa: Pi32; i, mx: i32; z: PAnsiChar;
begin
  if pIn = nil then begin Result := 0; Exit; end;
  pa := Pi32(pIn);
  mx := pa[1];
  i  := 2;
  while True do begin
    z := PAnsiChar(@pa[i + 2]);
    if (StrLComp(z, zName, nName) = 0) and (z[nName] = #0) then begin
      Result := pa[i];
      Exit;
    end;
    Inc(i, pa[i + 1]);
    if i >= mx then Break;
  end;
  Result := 0;
end;

{ util.c:408 — public-API wrapper around sqlite3StrICmp with NULL guards. }
function sqlite3_stricmp(zLeft, zRight: PChar): i32;
begin
  if zLeft = nil then begin
    if zRight <> nil then Exit(-1) else Exit(0);
  end else if zRight = nil then
    Exit(1);
  Result := sqlite3StrICmp(zLeft, zRight);
end;

function sqlite3_strnicmp(zLeft, zRight: PChar; N: i32): i32;
var
  a, b: Pu8;
begin
  if zLeft = nil then begin
    if zRight <> nil then Exit(-1) else Exit(0);
  end else if zRight = nil then
    Exit(1);
  a := Pu8(zLeft);
  b := Pu8(zRight);
  while (N > 0) and (a^ <> 0) and (sqlite3UpperToLower[a^] = sqlite3UpperToLower[b^]) do begin
    Inc(a); Inc(b); Dec(N);
  end;
  if N <= 0 then Exit(0);
  Result := i32(sqlite3UpperToLower[a^]) - i32(sqlite3UpperToLower[b^]);
end;

function sqlite3StrIHash(z: PChar): u8;
var
  h: u8;
  p: Pu8;
begin
  h := 0;
  if z = nil then Exit(0);
  p := Pu8(z);
  while p^ <> 0 do begin
    h += sqlite3UpperToLower[p^];
    Inc(p);
  end;
  Result := h;
end;

{ Convert s * 10^d to a correctly-rounded IEEE-754 double via libc strtod.
  C99 requires strtod's rounding to match the platform's nearest-even mode,
  which yields the same answer as upstream's sqlite3Fp10Convert2 for every
  input the parser produces (s fits in u64, |d| < 1e4). }
function atofViaStrtod(s: u64; d: i32): Double;
var
  buf: array[0..63] of AnsiChar;
  i, j: i32;
  digits: array[0..23] of AnsiChar;
  nd: i32;
  esign: AnsiChar;
  expVal, k: i32;
begin
  { Render s as decimal digits into `digits[]` right-aligned. }
  if s = 0 then begin
    digits[0] := '0'; nd := 1;
  end else begin
    nd := 0;
    while s > 0 do begin
      digits[nd] := AnsiChar(Byte((s mod 10) + Ord('0')));
      s := s div 10;
      Inc(nd);
    end;
  end;
  i := 0;
  for j := nd - 1 downto 0 do begin buf[i] := digits[j]; Inc(i); end;
  buf[i] := 'e'; Inc(i);
  if d < 0 then begin esign := '-'; expVal := -d end
  else            begin esign := '+'; expVal := d end;
  buf[i] := esign; Inc(i);
  if expVal = 0 then begin buf[i] := '0'; Inc(i); end
  else begin
    j := i;
    k := 0;
    while expVal > 0 do begin
      digits[k] := AnsiChar(Byte((expVal mod 10) + Ord('0')));
      expVal := expVal div 10;
      Inc(k);
    end;
    while k > 0 do begin Dec(k); buf[i] := digits[k]; Inc(i); end;
  end;
  buf[i] := #0;
  Result := libc_strtod(@buf[0], nil);
end;

{ sqlite3AtoF — faithful port of util.c:866.
  Returns the parse state flags; *pResult receives the double value. }
function sqlite3AtoF(zIn: PChar; out pResult: Double): i32;
label start_of_text, parse_integer_part, after_integer;
var
  z:      Pu8;
  neg:    i32;
  s:      u64;
  d:      i32;
  mState: i32;
  v:      u32;
  esign:  i32;
  exp_:   i32;
begin
  z := Pu8(zIn);
  neg := 0;
  s := 0;
  d := 0;
  mState := 0;
  pResult := 0.0;

start_of_text:
  v := u32(z^) - u32(Ord('0'));
  if v < 10 then
    goto parse_integer_part
  else if z^ = Ord('-') then begin
    neg := 1;
    Inc(z);
    v := u32(z^) - u32(Ord('0'));
    if v < 10 then goto parse_integer_part;
  end else if z^ = Ord('+') then begin
    Inc(z);
    v := u32(z^) - u32(Ord('0'));
    if v < 10 then goto parse_integer_part;
  end else if sqlite3Isspace(z^) <> 0 then begin
    repeat Inc(z); until sqlite3Isspace(z^) = 0;
    goto start_of_text;
  end else
    s := 0;
  goto after_integer;

parse_integer_part:
  mState := 1;
  s := v;
  Inc(z);
  while True do begin
    v := u32(z^) - u32(Ord('0'));
    if v >= 10 then break;
    s := s * 10 + v;
    Inc(z);
    if s >= (High(u64) - 9) div 10 then begin
      mState := 9;
      while sqlite3Isdigit(z^) <> 0 do begin Inc(z); Inc(d); end;
      break;
    end;
  end;

after_integer:
  { decimal point }
  if z^ = Ord('.') then begin
    Inc(z);
    if sqlite3Isdigit(z^) <> 0 then begin
      mState := mState or 1;
      repeat
        if s < (High(u64) - 9) div 10 then begin
          { As in the integer loop, decode the byte before adding to s.
            FPC can widen an inline u32(z^) to a read past the NUL. }
          v := u32(z^) - u32(Ord('0'));
          s := s * 10 + v;
          Dec(d);
        end else
          mState := 11;
        Inc(z);
      until sqlite3Isdigit(z^) = 0;
    end else if mState = 0 then begin
      pResult := 0.0; Exit(0);
    end;
    mState := mState or 2;
  end else if mState = 0 then begin
    pResult := 0.0; Exit(0);
  end;

  { exponent }
  if (z^ = Ord('e')) or (z^ = Ord('E')) then begin
    Inc(z);
    if z^ = Ord('-') then begin esign := -1; Inc(z); end
    else begin esign := 1; if z^ = Ord('+') then Inc(z); end;
    v := u32(z^) - u32(Ord('0'));
    if v < 10 then begin
      exp_ := v;
      Inc(z);
      mState := mState or 2;
      while True do begin
        v := u32(z^) - u32(Ord('0'));
        if v >= 10 then break;
        if exp_ < 10000 then exp_ := exp_ * 10 + i32(v) else exp_ := 10000;
        Inc(z);
      end;
      Inc(d, esign * exp_);
    end else
      Dec(z);
  end;

  { convert s * 10^d to double via strtod, which is required by C99 to
    return the correctly-rounded IEEE-754 nearest double.  Mirrors C's
    sqlite3Fp10Convert2(s,d) byte-for-byte over the input range we care
    about; replaces the prior `s * pow(10.0, d)` path that double-rounded
    via inexact pow() (bug 10.1.bug.7). }
  if s = 0 then begin
    pResult := 0.0;
    mState := mState or 4;
  end else begin
    pResult := atofViaStrtod(s, d);
  end;
  if neg <> 0 then pResult := -pResult;

  { return }
  if z^ = 0 then
    Exit(mState);
  if sqlite3Isspace(z^) <> 0 then begin
    repeat Inc(z); until sqlite3Isspace(z^) = 0;
    if z^ = 0 then Exit(mState);
  end;
  Result := i32($fffffff0) or mState;
end;

function sqlite3HexToInt(h: i32): u8; inline;
begin
  { ASCII: digits 0-9 add 0, letters a-f/A-F add 9 }
  h := h + 9 * (1 and (h shr 6));
  Result := u8(h and $F);
end;

function sqlite3HexToBlob(db: Psqlite3db; z: PAnsiChar; n: i32): Pointer;
{ Faithful port of util.c:1892..1905 — caller passes the body of an
  x'…' BLOB literal (without the leading "x'" but with the trailing "'"
  byte still counted).  Allocates n/2+1 bytes via sqlite3DbMallocRawNN
  and packs each pair of hex bytes into one output byte; the trailing
  byte is the contract NUL terminator (P4_DYNAMIC consumers ignore it,
  but SQLite always writes it). }
var
  zBlob: PAnsiChar;
  i:     i32;
begin
  zBlob := PAnsiChar(sqlite3DbMallocRawNN(db, u64(n div 2 + 1)));
  Dec(n);
  if zBlob <> nil then
  begin
    i := 0;
    while i < n do
    begin
      zBlob[i div 2] := AnsiChar(
        (sqlite3HexToInt(Ord(z[i])) shl 4) or sqlite3HexToInt(Ord(z[i + 1])));
      Inc(i, 2);
    end;
    zBlob[i div 2] := #0;
  end;
  Result := zBlob;
end;

function sqlite3Strlen30NN(z: PChar): i32;
begin
  Result := $3fffffff and i32(StrLen(z));
end;

{ sqlite3IsOverflow — port of util.c:75.  Returns 1 if the IEEE-754 double
  is +Inf, -Inf, or NaN (exponent field == 0x7ff). }
function sqlite3IsOverflow(x: Double): i32;
var
  y: u64;
begin
  Move(x, y, SizeOf(y));
  if (y and (u64($7ff) shl 52)) = (u64($7ff) shl 52) then
    Result := 1
  else
    Result := 0;
end;

{ compare2pow63 — helper for sqlite3Atoi64 }
function compare2pow63(zNum: PChar; incr: i32): i32;
const
  pow63: PAnsiChar = '922337203685477580';
var
  c, i: i32;
begin
  c := 0;
  i := 0;
  while (c = 0) and (i < 18) do begin
    c := (Ord(zNum[i*incr]) - Ord(pow63[i])) * 10;
    Inc(i);
  end;
  if c = 0 then
    c := Ord(zNum[18*incr]) - Ord('8');
  Result := c;
end;

{ sqlite3Atoi64 — faithful port of util.c:1161.
  Converts a string to a 64-bit signed integer.
  Returns: -1=no digits, 0=ok, 1=extra text, 2=overflow, 3=MinInt64 special }
function sqlite3Atoi64(zNum: PChar; out pNum: i64; length: i32; enc: u8): i32;
var
  incr:    i32;
  u:       u64;
  neg:     i32;
  i, j:    i32;
  c:       u32;
  nonNum:  i32;
  rc:      i32;
  jj:      i32;
  zStart:  PChar;
  zEnd:    PChar;
begin
  u := 0;
  neg := 0;
  nonNum := 0;
  rc := 0;
  zEnd := zNum + length;
  if enc = SQLITE_UTF8 then
    incr := 1
  else begin
    incr := 2;
    length := length and not 1;
    i := 3 - i32(enc);
    while (i < length) and (zNum[i] = #0) do Inc(i, 2);
    if i < length then nonNum := 1;
    zEnd := @zNum[i xor 1];
    zNum := zNum + (enc and 1);
  end;
  while (zNum < zEnd) and (sqlite3Isspace(Ord(zNum^)) <> 0) do
    Inc(zNum, incr);
  if zNum < zEnd then begin
    if zNum^ = '-' then begin
      neg := 1; Inc(zNum, incr);
    end else if zNum^ = '+' then
      Inc(zNum, incr);
  end;
  zStart := zNum;
  while (zNum < zEnd) and (zNum^ = '0') do Inc(zNum, incr);
  i := 0;
  while (@zNum[i] < zEnd) do begin
    c := u32(Ord(zNum[i])) - u32(Ord('0'));
    if c > 9 then break;
    u := u * 10 + c;
    Inc(i, incr);
  end;
  if u > u64(LARGEST_INT64) then begin
    if neg <> 0 then pNum := SMALLEST_INT64 else pNum := LARGEST_INT64;
  end else if neg <> 0 then
    pNum := -i64(u)
  else
    pNum := i64(u);
  if (i = 0) and (zStart = zNum) then
    rc := -1
  else if nonNum <> 0 then
    rc := 1
  else if @zNum[i] < zEnd then begin
    jj := i;
    repeat
      if sqlite3Isspace(Ord(zNum[jj])) = 0 then begin
        rc := 1; break;
      end;
      Inc(jj, incr);
    until @zNum[jj] >= zEnd;
  end;
  if i < 19 * incr then begin
    Result := rc; Exit;
  end else begin
    if i > 19 * incr then j := 1
    else j := compare2pow63(zNum, incr);
    if j < 0 then begin
      Result := rc; Exit;
    end else begin
      if neg <> 0 then pNum := SMALLEST_INT64 else pNum := LARGEST_INT64;
      if j > 0 then
        Result := 2
      else begin
        if neg <> 0 then Result := rc else Result := 3;
      end;
      Exit;
    end;
  end;
end;

{ sqlite3Int64ToText — faithful port of util.c:1076. }
function sqlite3Int64ToText(v: i64; zOut: PChar): i32;
var
  u:   u64;
  i:   i32;
  buf: array[0..22] of AnsiChar;
begin
  if v > 0 then
    u := u64(v)
  else if v = 0 then begin
    zOut[0] := '0';
    zOut[1] := #0;
    Result := 1;
    Exit;
  end else begin
    if v = SMALLEST_INT64 then
      u := u64(1) shl 63
    else
      u := u64(-v);
  end;
  i := 21;
  buf[i] := #0;
  while u >= 10 do begin
    Dec(i);
    buf[i] := AnsiChar(Ord('0') + i32(u mod 10));
    u := u div 10;
  end;
  if u > 0 then begin
    Dec(i);
    buf[i] := AnsiChar(Ord('0') + i32(u));
  end;
  if v < 0 then begin
    Dec(i);
    buf[i] := '-';
  end;
  Result := 21 - i;
  Move(buf[i], zOut^, Result + 1);
end;

{ sqlite3DecOrHexToI64 — port of util.c:1264. }
function sqlite3DecOrHexToI64(z: PChar; out pOut: i64): i32;
var
  u: u64;
  k, i: i32;
begin
  if (z[0] = '0') and ((z[1] = 'x') or (z[1] = 'X')) then begin
    u := 0;
    i := 2;
    while z[i] = '0' do Inc(i);
    k := i;
    while sqlite3Isxdigit(Ord(z[k])) <> 0 do begin
      u := u * 16 + u64(sqlite3HexToInt(Ord(z[k])));
      Inc(k);
    end;
    Move(u, pOut, 8);
    if k - i > 16 then begin Result := 2; Exit; end;
    if z[k] <> #0 then begin Result := 1; Exit; end;
    Result := 0;
  end else
    Result := sqlite3Atoi64(z, pOut, sqlite3Strlen30(z), SQLITE_UTF8);
end;

{ ============================================================
  Section: Big-endian 4-byte accessors (util.c)
  ============================================================ }

function sqlite3Get4byte(p: Pu8): u32;
begin
  Result := (u32(p[0]) shl 24) or (u32(p[1]) shl 16) or (u32(p[2]) shl 8) or u32(p[3]);
end;

procedure sqlite3Put4byte(p: Pu8; v: u32);
begin
  p[0] := u8(v shr 24);
  p[1] := u8(v shr 16);
  p[2] := u8(v shr 8);
  p[3] := u8(v);
end;

{ ============================================================
  Section: Varint codec  (util.c lines 1574–1860 — port verbatim)
  ============================================================ }

const
  SLOT_2_0:   u32 = $001fc07f;
  SLOT_4_2_0: u32 = $f01fc07f;

function putVarint64(p: Pu8; v: u64): i32;
var
  i, j, n: i32;
  buf: array[0..9] of u8;
begin
  if (v and (u64($ff000000) shl 32)) <> 0 then begin
    p[8] := u8(v);
    v := v shr 8;
    for i := 7 downto 0 do begin
      p[i] := u8((v and $7f) or $80);
      v := v shr 7;
    end;
    Exit(9);
  end;
  n := 0;
  repeat
    buf[n] := u8((v and $7f) or $80);
    Inc(n);
    v := v shr 7;
  until v = 0;
  buf[0] := buf[0] and $7f;
  j := n - 1;
  for i := 0 to n - 1 do begin
    p[i] := buf[j];
    Dec(j);
  end;
  Result := n;
end;

function sqlite3PutVarint(p: Pu8; v: u64): i32;
begin
  if v <= $7f then begin
    p[0] := u8(v and $7f);
    Exit(1);
  end;
  if v <= $3fff then begin
    p[0] := u8(((v shr 7) and $7f) or $80);
    p[1] := u8(v and $7f);
    Exit(2);
  end;
  Result := putVarint64(p, v);
end;

function sqlite3GetVarint(p: Pu8; out v: u64): u8;
var
  a, b, s: u32;
begin
  if i8(p[0]) >= 0 then begin
    v := p[0];
    Exit(1);
  end;
  if i8(p[1]) >= 0 then begin
    v := (u32(p[0] and $7f) shl 7) or u32(p[1]);
    Exit(2);
  end;

  a := u32(p[0]) shl 14;
  b := u32(p[1]);
  Inc(p, 2);
  a := a or u32(p^);
  { a: p0<<14 | p2 (unmasked) }
  if (a and $80) = 0 then begin
    a := a and SLOT_2_0;
    b := b and $7f;
    b := b shl 7;
    a := a or b;
    v := a;
    Exit(3);
  end;

  a := a and SLOT_2_0;
  Inc(p);
  b := b shl 14;
  b := b or u32(p^);
  { b: p1<<14 | p3 (unmasked) }
  if (b and $80) = 0 then begin
    b := b and SLOT_2_0;
    a := a shl 7;
    a := a or b;
    v := a;
    Exit(4);
  end;

  b := b and SLOT_2_0;
  s := a;
  Inc(p);
  a := a shl 14;
  a := a or u32(p^);
  { a: p0<<28 | p2<<14 | p4 (unmasked) }
  if (a and $80) = 0 then begin
    b := b shl 7;
    a := a or b;
    s := s shr 18;
    v := (u64(s) shl 32) or u64(a);
    Exit(5);
  end;

  s := s shl 7;
  s := s or b;
  Inc(p);
  b := b shl 14;
  b := b or u32(p^);
  { b: p1<<28 | p3<<14 | p5 (unmasked) }
  if (b and $80) = 0 then begin
    a := a and SLOT_2_0;
    a := a shl 7;
    a := a or b;
    s := s shr 18;
    v := (u64(s) shl 32) or u64(a);
    Exit(6);
  end;

  Inc(p);
  a := a shl 14;
  a := a or u32(p^);
  { a: p2<<28 | p4<<14 | p6 (unmasked) }
  if (a and $80) = 0 then begin
    a := a and SLOT_4_2_0;
    b := b and SLOT_2_0;
    b := b shl 7;
    a := a or b;
    s := s shr 11;
    v := (u64(s) shl 32) or u64(a);
    Exit(7);
  end;

  a := a and SLOT_2_0;
  Inc(p);
  b := b shl 14;
  b := b or u32(p^);
  { b: p3<<28 | p5<<14 | p7 (unmasked) }
  if (b and $80) = 0 then begin
    b := b and SLOT_4_2_0;
    a := a shl 7;
    a := a or b;
    s := s shr 4;
    v := (u64(s) shl 32) or u64(a);
    Exit(8);
  end;

  Inc(p);
  a := a shl 15;
  a := a or u32(p^);

  b := b and SLOT_2_0;
  b := b shl 8;
  a := a or b;

  s := s shl 4;
  b := u32(p[-4]);
  b := b and $7f;
  b := b shr 3;
  s := s or b;

  v := (u64(s) shl 32) or u64(a);
  Result := 9;
end;

function sqlite3GetVarint32Slow(p: Pu8; out v: u32): u8;
var
  v64: u64;
  n:   u8;
begin
  { Slow path for 3+ byte varints, also used by getVarint32 inline shim
    when p[1] has its high bit set.  Caller guarantees
    (p[0] and $80) <> 0 AND (p[1] and $80) <> 0. }
  if (p[2] and $80) = 0 then begin
    v := (u32(p[0] and $7f) shl 14) or (u32(p[1] and $7f) shl 7) or u32(p[2]);
    Exit(3);
  end;
  n := sqlite3GetVarint(p, v64);
  if (v64 and u64($ffffffff)) <> v64 then
    v := $ffffffff
  else
    v := u32(v64);
  Result := n;
end;

function sqlite3GetVarint32(p: Pu8; out v: u32): u8;
var
  b0, b1: u8;
begin
  { Mirrors C getVarint32 macro (sqliteInt.h:5344): inline single-byte
    fast path before falling into the multi-byte function. }
  b0 := p[0];
  if (b0 and $80) = 0 then begin
    v := u32(b0);
    Exit(1);
  end;
  b1 := p[1];
  if (b1 and $80) = 0 then begin
    v := (u32(b0 and $7f) shl 7) or u32(b1);
    Exit(2);
  end;
  Result := sqlite3GetVarint32Slow(p, v);
end;

function sqlite3VarintLen(v: u64): i32;
var i: i32;
begin
  i := 1;
  v := v shr 7;
  while v <> 0 do begin Inc(i); v := v shr 7; end;
  Result := i;
end;

{ ============================================================
  Section: Hash table  (hash.c)
  ============================================================ }

function strHash(z: PChar): u32;
var h: u32;
begin
  h := 0;
  while z^ <> #0 do begin
    h += $df and u8(z^);
    h *= $9e3779b1;
    Inc(z);
  end;
  Result := h;
end;

procedure insertElement(pH: PHash; pEntry: PHashBucket; pNew: PHashElem);
var pHead: PHashElem;
begin
  if pEntry <> nil then begin
    if pEntry^.count <> 0 then
      pHead := PHashElem(pEntry^.chain)
    else
      pHead := nil;
    Inc(pEntry^.count);
    pEntry^.chain := pNew;
  end else
    pHead := nil;

  if pHead <> nil then begin
    pNew^.next := pHead;
    pNew^.prev := pHead^.prev;
    if pHead^.prev <> nil then
      PHashElem(pHead^.prev)^.next := pNew
    else
      pH^.first := pNew;
    pHead^.prev := pNew;
  end else begin
    pNew^.next := pH^.first;
    if pH^.first <> nil then
      pH^.first^.prev := pNew;
    pNew^.prev := nil;
    pH^.first := pNew;
  end;
end;

function rehash(pH: PHash; new_size: u32): i32;
var
  new_ht:   PHashBucket;
  elem, next_elem: PHashElem;
  allocSz:  csize_t;
  actual_size: u32;
begin
  allocSz := new_size * SizeOf(THashBucket);
  new_ht := PHashBucket(sqlite3_malloc(i32(allocSz)));
  if new_ht = nil then Exit(0);
  sqlite3_free(pH^.ht);
  pH^.ht := new_ht;
  actual_size := u32(malloc_usable_size(new_ht) div SizeOf(THashBucket));
  if actual_size < new_size then actual_size := new_size;
  pH^.htsize := actual_size;
  FillChar(new_ht^, csize_t(actual_size) * SizeOf(THashBucket), 0);
  elem := pH^.first;
  pH^.first := nil;
  while elem <> nil do begin
    next_elem := PHashElem(elem^.next);
    insertElement(pH, @new_ht[elem^.h mod actual_size], elem);
    elem := next_elem;
  end;
  Result := 1;
end;

function findElementWithHash(pH: PHash; pKey: PChar; pHash: Pu32): PHashElem;
var
  elem:  PHashElem;
  count: u32;
  h:     u32;
  pEntry: PHashBucket;
begin
  h := strHash(pKey);
  if pH^.ht <> nil then begin
    pEntry := @pH^.ht[h mod pH^.htsize];
    elem  := PHashElem(pEntry^.chain);
    count := pEntry^.count;
  end else begin
    elem  := pH^.first;
    count := pH^.count;
  end;
  if pHash <> nil then pHash^ := h;
  while count > 0 do begin
    if (h = elem^.h) and (sqlite3StrICmp(elem^.pKey, pKey) = 0) then
      Exit(elem);
    elem := PHashElem(elem^.next);
    Dec(count);
  end;
  Result := nil; { no match }
end;

procedure removeElement(pH: PHash; elem: PHashElem);
var pEntry: PHashBucket;
begin
  if elem^.prev <> nil then
    PHashElem(elem^.prev)^.next := elem^.next
  else
    pH^.first := PHashElem(elem^.next);
  if elem^.next <> nil then
    PHashElem(elem^.next)^.prev := elem^.prev;
  if pH^.ht <> nil then begin
    pEntry := @pH^.ht[elem^.h mod pH^.htsize];
    if pEntry^.chain = elem then
      pEntry^.chain := elem^.next;
    Dec(pEntry^.count);
  end;
  sqlite3_free(elem);
  Dec(pH^.count);
  if pH^.count = 0 then
    sqlite3HashClear(pH);
end;

procedure sqlite3HashInit(pNew: PHash);
begin
  pNew^.first  := nil;
  pNew^.count  := 0;
  pNew^.htsize := 0;
  pNew^.ht     := nil;
end;

procedure sqlite3HashClear(pH: PHash);
var
  elem, next_elem: PHashElem;
begin
  elem := pH^.first;
  pH^.first := nil;
  sqlite3_free(pH^.ht);
  pH^.ht := nil;
  pH^.htsize := 0;
  while elem <> nil do begin
    next_elem := PHashElem(elem^.next);
    sqlite3_free(elem);
    elem := next_elem;
  end;
  pH^.count := 0;
end;

function sqlite3HashFind(pH: PHash; pKey: PChar): Pointer;
var elem: PHashElem;
begin
  elem := findElementWithHash(pH, pKey, nil);
  if elem = nil then Exit(nil);
  Result := elem^.data;
end;

function sqlite3HashInsert(pH: PHash; pKey: PChar; data: Pointer): Pointer;
var
  h:        u32;
  elem:     PHashElem;
  new_elem: PHashElem;
  old_data: Pointer;
begin
  elem := findElementWithHash(pH, pKey, @h);
  if elem <> nil then begin
    old_data := elem^.data;
    if data = nil then
      removeElement(pH, elem)
    else begin
      elem^.data := data;
      elem^.pKey := pKey;
    end;
    Exit(old_data);
  end;
  if data = nil then Exit(nil);
  new_elem := PHashElem(sqlite3_malloc(SizeOf(THashElem)));
  if new_elem = nil then Exit(data);
  new_elem^.pKey := pKey;
  new_elem^.h    := h;
  new_elem^.data := data;
  new_elem^.next := nil;
  new_elem^.prev := nil;
  Inc(pH^.count);
  if (pH^.count >= 5) and (pH^.count > 2 * pH^.htsize) then
    rehash(pH, pH^.count * 3);
  if pH^.ht <> nil then
    insertElement(pH, @pH^.ht[new_elem^.h mod pH^.htsize], new_elem)
  else
    insertElement(pH, nil, new_elem);
  Result := nil;
end;

{ ============================================================
  Section: PRNG — ChaCha20  (random.c)
  ============================================================ }

var
  sqlite3Prng:      Tsqlite3PrngType;
  sqlite3SavedPrng: Tsqlite3PrngType;

{ Call VFS xRandomness through the sqlite3_vfs function pointer }
function sqlite3OsRandomness(pVfs: Pointer; nByte: i32; zBufOut: PChar): i32;
var vp: Psqlite3_vfs;
begin
  if pVfs = nil then Exit(SQLITE_ERROR);
  vp := Psqlite3_vfs(pVfs);
  Result := vp^.xRandomness(vp, cint(nByte), zBufOut);
end;

procedure chacha_block(out_: Pu32; const in_: Pu32);
var
  x: array[0..15] of u32;
  i: i32;
begin
  Move(in_^, x[0], 64);
  for i := 0 to 9 do begin
    { column rounds }
    x[ 0] += x[ 4]; x[12] := x[12] xor x[ 0]; x[12] := (x[12] shl 16) or (x[12] shr 16);
    x[ 8] += x[12]; x[ 4] := x[ 4] xor x[ 8]; x[ 4] := (x[ 4] shl 12) or (x[ 4] shr 20);
    x[ 0] += x[ 4]; x[12] := x[12] xor x[ 0]; x[12] := (x[12] shl  8) or (x[12] shr 24);
    x[ 8] += x[12]; x[ 4] := x[ 4] xor x[ 8]; x[ 4] := (x[ 4] shl  7) or (x[ 4] shr 25);

    x[ 1] += x[ 5]; x[13] := x[13] xor x[ 1]; x[13] := (x[13] shl 16) or (x[13] shr 16);
    x[ 9] += x[13]; x[ 5] := x[ 5] xor x[ 9]; x[ 5] := (x[ 5] shl 12) or (x[ 5] shr 20);
    x[ 1] += x[ 5]; x[13] := x[13] xor x[ 1]; x[13] := (x[13] shl  8) or (x[13] shr 24);
    x[ 9] += x[13]; x[ 5] := x[ 5] xor x[ 9]; x[ 5] := (x[ 5] shl  7) or (x[ 5] shr 25);

    x[ 2] += x[ 6]; x[14] := x[14] xor x[ 2]; x[14] := (x[14] shl 16) or (x[14] shr 16);
    x[10] += x[14]; x[ 6] := x[ 6] xor x[10]; x[ 6] := (x[ 6] shl 12) or (x[ 6] shr 20);
    x[ 2] += x[ 6]; x[14] := x[14] xor x[ 2]; x[14] := (x[14] shl  8) or (x[14] shr 24);
    x[10] += x[14]; x[ 6] := x[ 6] xor x[10]; x[ 6] := (x[ 6] shl  7) or (x[ 6] shr 25);

    x[ 3] += x[ 7]; x[15] := x[15] xor x[ 3]; x[15] := (x[15] shl 16) or (x[15] shr 16);
    x[11] += x[15]; x[ 7] := x[ 7] xor x[11]; x[ 7] := (x[ 7] shl 12) or (x[ 7] shr 20);
    x[ 3] += x[ 7]; x[15] := x[15] xor x[ 3]; x[15] := (x[15] shl  8) or (x[15] shr 24);
    x[11] += x[15]; x[ 7] := x[ 7] xor x[11]; x[ 7] := (x[ 7] shl  7) or (x[ 7] shr 25);

    { diagonal rounds }
    x[ 0] += x[ 5]; x[15] := x[15] xor x[ 0]; x[15] := (x[15] shl 16) or (x[15] shr 16);
    x[10] += x[15]; x[ 5] := x[ 5] xor x[10]; x[ 5] := (x[ 5] shl 12) or (x[ 5] shr 20);
    x[ 0] += x[ 5]; x[15] := x[15] xor x[ 0]; x[15] := (x[15] shl  8) or (x[15] shr 24);
    x[10] += x[15]; x[ 5] := x[ 5] xor x[10]; x[ 5] := (x[ 5] shl  7) or (x[ 5] shr 25);

    x[ 1] += x[ 6]; x[12] := x[12] xor x[ 1]; x[12] := (x[12] shl 16) or (x[12] shr 16);
    x[11] += x[12]; x[ 6] := x[ 6] xor x[11]; x[ 6] := (x[ 6] shl 12) or (x[ 6] shr 20);
    x[ 1] += x[ 6]; x[12] := x[12] xor x[ 1]; x[12] := (x[12] shl  8) or (x[12] shr 24);
    x[11] += x[12]; x[ 6] := x[ 6] xor x[11]; x[ 6] := (x[ 6] shl  7) or (x[ 6] shr 25);

    x[ 2] += x[ 7]; x[13] := x[13] xor x[ 2]; x[13] := (x[13] shl 16) or (x[13] shr 16);
    x[ 8] += x[13]; x[ 7] := x[ 7] xor x[ 8]; x[ 7] := (x[ 7] shl 12) or (x[ 7] shr 20);
    x[ 2] += x[ 7]; x[13] := x[13] xor x[ 2]; x[13] := (x[13] shl  8) or (x[13] shr 24);
    x[ 8] += x[13]; x[ 7] := x[ 7] xor x[ 8]; x[ 7] := (x[ 7] shl  7) or (x[ 7] shr 25);

    x[ 3] += x[ 4]; x[14] := x[14] xor x[ 3]; x[14] := (x[14] shl 16) or (x[14] shr 16);
    x[ 9] += x[14]; x[ 4] := x[ 4] xor x[ 9]; x[ 4] := (x[ 4] shl 12) or (x[ 4] shr 20);
    x[ 3] += x[ 4]; x[14] := x[14] xor x[ 3]; x[14] := (x[14] shl  8) or (x[14] shr 24);
    x[ 9] += x[14]; x[ 4] := x[ 4] xor x[ 9]; x[ 4] := (x[ 4] shl  7) or (x[ 4] shr 25);
  end;
  for i := 0 to 15 do out_[i] := x[i] + in_[i];
end;

procedure sqlite3_randomness(N: i32; pBuf: Pointer);
var
  zBuf:  Pu8;
  mutex: Psqlite3_mutex;
  pVfs:  Psqlite3_vfs;
  i:     i32;
const
  chacha20_init: array[0..3] of u32 = ($61707865, $3320646e, $79622d32, $6b206574);
begin
  zBuf  := Pu8(pBuf);
  mutex := sqlite3MutexAlloc(SQLITE_MUTEX_STATIC_PRNG);
  sqlite3_mutex_enter(mutex);

  if (N <= 0) or (pBuf = nil) then begin
    sqlite3Prng.s[0] := 0;
    sqlite3_mutex_leave(mutex);
    Exit;
  end;

  { Initialize state on first call }
  if sqlite3Prng.s[0] = 0 then begin
    pVfs := sqlite3_vfs_find(nil);
    Move(chacha20_init[0], sqlite3Prng.s[0], 16);
    if pVfs = nil then
      FillChar(sqlite3Prng.s[4], 44, 0)
    else
      sqlite3OsRandomness(pVfs, 44, PChar(@sqlite3Prng.s[4]));
    sqlite3Prng.s[15] := sqlite3Prng.s[12];
    sqlite3Prng.s[12] := 0;
    sqlite3Prng.n := 0;
  end;

  while True do begin
    if N <= i32(sqlite3Prng.n) then begin
      Move(sqlite3Prng.out_[sqlite3Prng.n - u8(N)], zBuf^, csize_t(N));
      sqlite3Prng.n := sqlite3Prng.n - u8(N);
      break;
    end;
    if sqlite3Prng.n > 0 then begin
      Move(sqlite3Prng.out_[0], zBuf^, csize_t(sqlite3Prng.n));
      Dec(N, sqlite3Prng.n);
      Inc(zBuf, sqlite3Prng.n);
    end;
    Inc(sqlite3Prng.s[12]);
    chacha_block(Pu32(@sqlite3Prng.out_[0]), Pu32(@sqlite3Prng.s[0]));
    sqlite3Prng.n := 64;
  end;
  sqlite3_mutex_leave(mutex);
end;

procedure sqlite3PrngSaveState;
begin
  Move(sqlite3Prng, sqlite3SavedPrng, SizeOf(sqlite3Prng));
end;

procedure sqlite3PrngRestoreState;
begin
  Move(sqlite3SavedPrng, sqlite3Prng, SizeOf(sqlite3Prng));
end;

{ ============================================================
  Section: Bitvec  (bitvec.c)
  ============================================================ }

function BITVEC_HASH(x: u32): u32; inline;
begin
  Result := (x * 1) mod u32(BITVEC_NINT);
end;

function sqlite3BitvecCreate(iSize: u32): PBitvec;
var p: PBitvec;
begin
  p := PBitvec(sqlite3MallocZero(SizeOf(TBitvec)));
  if p <> nil then
    p^.iSize := iSize;
  Result := p;
end;

function sqlite3BitvecTestNotNull(p: PBitvec; i: u32): i32;
var
  bin_: u32;
  h:    u32;
begin
  Dec(i);
  if i >= p^.iSize then Exit(0);
  while p^.iDivisor <> 0 do begin
    bin_ := i div p^.iDivisor;
    i    := i mod p^.iDivisor;
    p    := p^.u.apSub[bin_];
    if p = nil then Exit(0);
  end;
  if p^.iSize <= u32(BITVEC_NBIT) then begin
    if (p^.u.aBitmap[i div BITVEC_SZELEM] and u8(1 shl (i and (BITVEC_SZELEM-1)))) <> 0 then
      Exit(1)
    else
      Exit(0);
  end else begin
    Inc(i); { restore 1-based }
    h := BITVEC_HASH(i - 1);
    while p^.u.aHash[h] <> 0 do begin
      if p^.u.aHash[h] = i then Exit(1);
      h := (h + 1) mod u32(BITVEC_NINT);
    end;
    Exit(0);
  end;
end;

function sqlite3BitvecTest(p: PBitvec; i: u32): i32;
begin
  if p = nil then Exit(0);
  Result := sqlite3BitvecTestNotNull(p, i);
end;

function sqlite3BitvecSet(p: PBitvec; i: u32): i32;
label bitvec_set_end, bitvec_set_rehash;
var
  h:    u32;
  bin_: u32;
  pNew: PBitvec;
  j:    u32;
  rc:   i32;
begin
  if p = nil then Exit(SQLITE_OK);
  Dec(i);
  while (p^.iSize > u32(BITVEC_NBIT)) and (p^.iDivisor <> 0) do begin
    bin_ := i div p^.iDivisor;
    i    := i mod p^.iDivisor;
    if p^.u.apSub[bin_] = nil then begin
      p^.u.apSub[bin_] := sqlite3BitvecCreate(p^.iDivisor);
      if p^.u.apSub[bin_] = nil then Exit(SQLITE_NOMEM_BKPT);
    end;
    p := p^.u.apSub[bin_];
  end;
  if p^.iSize <= u32(BITVEC_NBIT) then begin
    p^.u.aBitmap[i div BITVEC_SZELEM] := p^.u.aBitmap[i div BITVEC_SZELEM]
      or u8(1 shl (i and (BITVEC_SZELEM-1)));
    Exit(SQLITE_OK);
  end;
  Inc(i); { restore 1-based }
  h := BITVEC_HASH(i - 1);
  { 9.4.divbug.89.005/006 — fix dropped rehash branch.  C bitvec.c:189..206
    falls *through* from the collision-probe loop into bitvec_set_rehash
    (which then conditionally rehashes when nSet>=BITVEC_MXHASH).  The
    original Pas port jumped to bitvec_set_end instead, so the hash table
    would fill past BITVEC_NINT-1 without ever sub-dividing — and the next
    Set() with all slots non-zero loops forever in the collision while.
    Manifested as DROP INDEX hanging once the freelist bitvec crossed
    ~3968 pages (>BITVEC_NBIT). }
  if p^.u.aHash[h] = 0 then begin
    if p^.nSet < u32(BITVEC_NINT - 1) then
      goto bitvec_set_end
    else
      goto bitvec_set_rehash;
  end;
  { collision: probe until empty slot or duplicate match }
  repeat
    if p^.u.aHash[h] = i then Exit(SQLITE_OK);
    h := h + 1;
    if h >= u32(BITVEC_NINT) then h := 0;
  until p^.u.aHash[h] = 0;
  { fall through to rehash gate (C bitvec.c:207..210) }

bitvec_set_rehash:
  if p^.nSet >= u32(BITVEC_MXHASH) then begin
    p^.iDivisor := p^.iSize div u32(BITVEC_NPTR);
    if (p^.iSize mod u32(BITVEC_NPTR)) <> 0 then Inc(p^.iDivisor);
    if p^.iDivisor < u32(BITVEC_NBIT) then p^.iDivisor := u32(BITVEC_NBIT);
    pNew := PBitvec(sqlite3MallocZero(SizeOf(TBitvec)));
    if pNew = nil then Exit(SQLITE_NOMEM_BKPT);
    Move(p^.u.aHash[0], pNew^.u.aHash[0], SizeOf(p^.u.aHash));
    FillChar(p^.u.apSub, SizeOf(p^.u.apSub), 0);
    p^.nSet := 0;
    rc := sqlite3BitvecSet(p, i);
    for j := 0 to u32(BITVEC_NINT) - 1 do begin
      if pNew^.u.aHash[j] <> 0 then
        rc := rc or sqlite3BitvecSet(p, pNew^.u.aHash[j]);
    end;
    sqlite3_free(pNew);
    Exit(rc);
  end;

bitvec_set_end:
  Inc(p^.nSet);
  p^.u.aHash[h] := i;
  Result := SQLITE_OK;
end;

procedure sqlite3BitvecClear(p: PBitvec; i: u32; pBuf: Pointer);
var
  bin_:    u32;
  h:       u32;
  aiValues: Pu32;
  j:       i32;
begin
  if p = nil then Exit;
  Dec(i);
  while p^.iDivisor <> 0 do begin
    bin_ := i div p^.iDivisor;
    i    := i mod p^.iDivisor;
    p    := p^.u.apSub[bin_];
    if p = nil then Exit;
  end;
  if p^.iSize <= u32(BITVEC_NBIT) then begin
    p^.u.aBitmap[i div BITVEC_SZELEM] :=
      p^.u.aBitmap[i div BITVEC_SZELEM]
      and not u8(1 shl (i and (BITVEC_SZELEM-1)));
  end else begin
    Inc(i); { restore 1-based }
    aiValues := Pu32(pBuf);
    Move(p^.u.aHash[0], PByte(pBuf)^, csize_t(BITVEC_NINT) * SizeOf(u32));
    FillChar(p^.u.aHash[0], csize_t(BITVEC_NINT) * SizeOf(u32), 0);
    p^.nSet := 0;
    for j := 0 to BITVEC_NINT - 1 do begin
      if (aiValues[j] <> 0) and (aiValues[j] <> i) then begin
        h := BITVEC_HASH(aiValues[j] - 1);
        while p^.u.aHash[h] <> 0 do
          h := (h + 1) mod u32(BITVEC_NINT);
        p^.u.aHash[h] := aiValues[j];
        Inc(p^.nSet);
      end;
    end;
  end;
end;

procedure sqlite3BitvecDestroy(p: PBitvec);
var i: i32;
begin
  if p = nil then Exit;
  if p^.iDivisor <> 0 then
    for i := 0 to BITVEC_NPTR - 1 do
      sqlite3BitvecDestroy(p^.u.apSub[i]);
  sqlite3_free(p);
end;

function sqlite3BitvecSize(p: PBitvec): u32;
begin
  Result := p^.iSize;
end;

{ bitvec.c:394 — sqlite3BitvecBuiltinTest(int sz, int *aOp).
  Self-test driver used by SQLITE_TESTCTRL_BITVEC_TEST (Tcl command
  `sqlite3BitvecBuiltinTest`).  aOp is an opcode program (see bitvec.c
  comment block).  Returns 0 on success, the failing bit index / a
  non-zero discrepancy on mismatch, or -1 on allocation failure.
  The SQLITE_DEBUG-only opcodes 6/7 are state-output no-ops here. }
function sqlite3BitvecBuiltinTest(sz: i32; aOp: Pi32): i32;
label bitvec_end;
var
  pBv:   PBitvec;
  pV:        Pu8;
  rc:        i32;
  i, nx, pc, op: i32;
  pTmpSpace: Pointer;
  idx:       u32;
begin
  pBv := nil;
  pV      := nil;
  rc      := -1;

  { Allocate the Bitvec to be tested and a linear reference array. }
  if sz <= 0 then begin
    pBv := sqlite3BitvecCreate(2 * u32(-sz));
    pV := nil;
  end else begin
    pBv := sqlite3BitvecCreate(u32(sz));
    pV := Pu8(sqlite3MallocZero(((7 + i64(sz)) div 8) + 1));
  end;
  pTmpSpace := sqlite3_malloc64(BITVEC_SZ);
  if (pBv = nil) or (pTmpSpace = nil) or ((pV = nil) and (sz > 0)) then
    goto bitvec_end;

  { NULL pBv tests }
  sqlite3BitvecSet(nil, 1);
  sqlite3BitvecClear(nil, 1, pTmpSpace);

  { Run the program }
  pc := 0; i := 0;
  while aOp[pc] <> 0 do begin
    op := aOp[pc];
    if op >= 6 then begin
      Inc(pc);
      Continue;
    end;
    case op of
      1, 2, 5: begin
        nx := 4;
        i := aOp[pc+2] - 1;
        aOp[pc+2] := aOp[pc+2] + aOp[pc+3];
      end;
      else begin { 3, 4, default }
        nx := 2;
        sqlite3_randomness(SizeOf(i), @i);
      end;
    end;
    aOp[pc+1] := aOp[pc+1] - 1;
    if aOp[pc+1] > 0 then nx := 0;
    pc := pc + nx;
    i := (i and $7fffffff) mod sz;
    if (op and 1) <> 0 then begin
      idx := u32(i + 1);
      if pV <> nil then
        pV[idx shr 3] := pV[idx shr 3] or u8(1 shl (idx and 7));
      if op <> 5 then
        if sqlite3BitvecSet(pBv, idx) <> 0 then goto bitvec_end;
    end else begin
      idx := u32(i + 1);
      if pV <> nil then
        pV[idx shr 3] := pV[idx shr 3] and not u8(1 shl (idx and 7));
      sqlite3BitvecClear(pBv, idx, pTmpSpace);
    end;
  end;

  { Compare the linear array against the Bitvec object. }
  if pV <> nil then begin
    rc := sqlite3BitvecTest(nil, 0) + sqlite3BitvecTest(pBv, u32(sz)+1)
            + sqlite3BitvecTest(pBv, 0)
            + (i32(sqlite3BitvecSize(pBv)) - sz);
    i := 1;
    while i <= sz do begin
      idx := u32(i);
      if ( ((pV[idx shr 3] and (1 shl (idx and 7))) <> 0) <> (sqlite3BitvecTest(pBv, idx) <> 0) ) then begin
        rc := i;
        Break;
      end;
      Inc(i);
    end;
  end else
    rc := 0;

bitvec_end:
  sqlite3_free(pTmpSpace);
  sqlite3_free(pV);
  sqlite3BitvecDestroy(pBv);
  Result := rc;
end;

{ ============================================================
  Section: Status counters  (status.c)
  ============================================================ }

var
  sqlite3Stat: Tsqlite3StatType;

const
  statMutex: array[0..9] of u8 = (
    0, { SQLITE_STATUS_MEMORY_USED }
    1, { SQLITE_STATUS_PAGECACHE_USED }
    1, { SQLITE_STATUS_PAGECACHE_OVERFLOW }
    0, { SQLITE_STATUS_SCRATCH_USED (unused) }
    0, { SQLITE_STATUS_SCRATCH_OVERFLOW (unused) }
    0, { SQLITE_STATUS_MALLOC_SIZE }
    0, { SQLITE_STATUS_PARSER_STACK }
    1, { SQLITE_STATUS_PAGECACHE_SIZE }
    0, { SQLITE_STATUS_SCRATCH_SIZE (unused) }
    0  { SQLITE_STATUS_MALLOC_COUNT }
  );

var
  gMallocMutex: Psqlite3_mutex = nil;  { set by sqlite3MallocInit }

function sqlite3MallocMutex: Psqlite3_mutex;
begin
  Result := gMallocMutex;
end;

{ Pcache1 mutex: set by pcache1Init in passqlite3pcache.pas }
function sqlite3Pcache1Mutex: Psqlite3_mutex;
begin
  Result := gPcache1Mutex;
end;

function ROUND8(n: SizeInt): SizeInt; inline;
begin
  Result := (n + 7) and not 7;
end;

function ROUNDDOWN8(n: SizeInt): SizeInt; inline;
begin
  Result := n and not 7;
end;

function SQLITE_WITHIN(p, pStart, pEnd: Pointer): Boolean; inline;
begin
  Result := (PtrUInt(p) >= PtrUInt(pStart)) and (PtrUInt(p) < PtrUInt(pEnd));
end;

function sqlite3_config(op: i32; pArg: Pointer): i32; overload;
const
  SQLITE_CONFIG_LOG_U          = 16;
  SQLITE_CONFIG_PCACHE_HDRSZ_U = 24;
begin
  Result := SQLITE_OK;
  { sqlite3_config() normally returns SQLITE_MISUSE if invoked while the
    library is in use.  Except a few selected opcodes are allowed at any
    time (main.c:434..444). }
  if sqlite3GlobalConfig.isInit <> 0 then begin
    if (op <> SQLITE_CONFIG_LOG_U)
       and (op <> SQLITE_CONFIG_PCACHE_HDRSZ_U) then begin
      Result := SQLITE_MISUSE;
      Exit;
    end;
  end;
  case op of
    { Mutex/threading configuration options (this port is always threadsafe,
      i.e. SQLITE_THREADSAFE>0, so these are always available). }
    SQLITE_CONFIG_SINGLETHREAD_U:  { 1 }
      begin
        sqlite3GlobalConfig.bCoreMutex := 0;
        sqlite3GlobalConfig.bFullMutex := 0;
      end;
    SQLITE_CONFIG_MULTITHREAD_U:   { 2 }
      begin
        sqlite3GlobalConfig.bCoreMutex := 1;
        sqlite3GlobalConfig.bFullMutex := 0;
      end;
    SQLITE_CONFIG_SERIALIZED_U:    { 3 }
      begin
        sqlite3GlobalConfig.bCoreMutex := 1;
        sqlite3GlobalConfig.bFullMutex := 1;
      end;
    SQLITE_CONFIG_MUTEX_U:         { 10 }
      if pArg <> nil then
        sqlite3MutexSetMethods(Psqlite3_mutex_methods(pArg));
    SQLITE_CONFIG_GETMUTEX_U:      { 11 }
      if pArg <> nil then
        sqlite3MutexGetMethods(Psqlite3_mutex_methods(pArg));
    SQLITE_CONFIG_MALLOC:        { 4 }
      if pArg <> nil then
        sqlite3GlobalConfig.m := PTsqlite3_mem_methods(pArg)^;
    SQLITE_CONFIG_GETMALLOC:     { 5 }
      if pArg <> nil then begin
        { C main.c:503..511 — install defaults if not yet configured. }
        if not Assigned(sqlite3GlobalConfig.m.xMalloc) then
          sqlite3MemSetDefault;
        PTsqlite3_mem_methods(pArg)^ := sqlite3GlobalConfig.m;
      end;
    SQLITE_CONFIG_PCACHE2:       { 14 }
      if pArg <> nil then
        sqlite3GlobalConfig.pcache2 := PTsqlite3_pcache_methods2(pArg)^;
    SQLITE_CONFIG_GETPCACHE2:    { 19 }
      if pArg <> nil then begin
        { C main.c:564..574 — install pcache1 defaults if not yet configured.
          Hook is wired by passqlite3pcache.initialization. }
        if (not Assigned(sqlite3GlobalConfig.pcache2.xInit))
           and Assigned(gPCacheSetDefaultHook) then
          gPCacheSetDefaultHook();
        PTsqlite3_pcache_methods2(pArg)^ := sqlite3GlobalConfig.pcache2;
      end;
    { All other ops silently accepted for now }
  end;
end;

function sqlite3StatusValue(op: i32): i64;
begin
  Result := sqlite3Stat.nowValue[op];
end;

procedure sqlite3StatusUp(op: i32; N: i32);
begin
  Inc(sqlite3Stat.nowValue[op], N);
  if sqlite3Stat.nowValue[op] > sqlite3Stat.mxValue[op] then
    sqlite3Stat.mxValue[op] := sqlite3Stat.nowValue[op];
end;

procedure sqlite3StatusDown(op: i32; N: i32);
begin
  Dec(sqlite3Stat.nowValue[op], N);
end;

procedure sqlite3StatusHighwater(op: i32; X: i32);
var newVal: sqlite3StatValueType;
begin
  newVal := sqlite3StatValueType(X);
  if newVal > sqlite3Stat.mxValue[op] then
    sqlite3Stat.mxValue[op] := newVal;
end;

function sqlite3_status64(op: i32; pCurrent: Pi64; pHighwater: Pi64;
  resetFlag: i32): i32;
var pMutex: Psqlite3_mutex;
begin
  if (op < 0) or (op > 9) then Exit(SQLITE_MISUSE);
  if statMutex[op] <> 0 then
    pMutex := sqlite3Pcache1Mutex
  else
    pMutex := sqlite3MallocMutex;
  if pMutex <> nil then sqlite3_mutex_enter(pMutex);
  pCurrent^   := sqlite3Stat.nowValue[op];
  pHighwater^ := sqlite3Stat.mxValue[op];
  if resetFlag <> 0 then
    sqlite3Stat.mxValue[op] := sqlite3Stat.nowValue[op];
  if pMutex <> nil then sqlite3_mutex_leave(pMutex);
  Result := SQLITE_OK;
end;

function sqlite3_status(op: i32; pCurrent: Pi32; pHighwater: Pi32;
  resetFlag: i32): i32;
var
  iCurrent, iHighwater: i64;
  rc: i32;
begin
  rc := sqlite3_status64(op, @iCurrent, @iHighwater, resetFlag);
  if rc = SQLITE_OK then begin
    pCurrent^   := i32(iCurrent);
    pHighwater^ := i32(iHighwater);
  end;
  Result := rc;
end;

{ ============================================================
  Section: Malloc layer  (malloc.c + mem1.c)
  ============================================================ }

var
  gMem0Mutex:      Psqlite3_mutex = nil;
  gAlarmThreshold: i64 = 0;       { soft heap limit }
  gHardLimit:      i64 = 0;
  gNearlyFull:     i32 = 0;

{ malloc.c:344 — sqlite3MallocSize must dispatch through xSize so that
  shims installed via SQLITE_CONFIG_MALLOC (memtrace, etc.) see the
  size queries.  Falls back to malloc_usable_size if no allocator is
  installed yet (very early init). }
function sqlite3MallocSize(p: Pointer): i32;
begin
  if p = nil then Exit(0);
  if Assigned(sqlite3GlobalConfig.m.xSize) then
    Result := sqlite3GlobalConfig.m.xSize(p)
  else
    Result := i32(malloc_usable_size(p));
end;

{ mem1.c backends — these are the LOW-LEVEL libc allocator that sits
  at the bottom of the SQLITE_CONFIG_MALLOC chain.  They must NOT call
  back through sqlite3_malloc / sqlite3_free / sqlite3_realloc (those
  now dispatch through sqlite3GlobalConfig.m, which would recurse).
  Bug 6.21 (2026-05-11). }
function mem1_xMalloc(sz: i32): Pointer; cdecl;
begin
  if sz <= 0 then Result := nil
  else Result := libc_malloc(sz);
end;

procedure mem1_xFree(p: Pointer); cdecl;
begin
  libc_free(p);
end;

function mem1_xRealloc(p: Pointer; sz: i32): Pointer; cdecl;
begin
  Result := libc_realloc(p, sz);
end;

function mem1_xSize(p: Pointer): i32; cdecl;
begin
  if p = nil then Result := 0
  else Result := i32(malloc_usable_size(p));
end;

function mem1_xRoundup(sz: i32): i32; cdecl;
begin
  Result := sz;
end;

function mem1_xInit(pAppData: Pointer): i32; cdecl;
begin
  Result := SQLITE_OK;
end;

procedure mem1_xShutdown(pAppData: Pointer); cdecl;
begin
end;

function sqlite3MemIsDefault: i32;
begin
  Result := Ord((Pointer(sqlite3GlobalConfig.m.xSize) = Pointer(@mem1_xSize))
            and (Pointer(sqlite3GlobalConfig.m.xRoundup) = Pointer(@mem1_xRoundup)));
end;

procedure sqlite3MemSetDefault;
begin
  sqlite3GlobalConfig.m.xMalloc   := @mem1_xMalloc;
  sqlite3GlobalConfig.m.xFree     := @mem1_xFree;
  sqlite3GlobalConfig.m.xRealloc  := @mem1_xRealloc;
  sqlite3GlobalConfig.m.xSize     := @mem1_xSize;
  sqlite3GlobalConfig.m.xRoundup  := @mem1_xRoundup;
  sqlite3GlobalConfig.m.xInit     := @mem1_xInit;
  sqlite3GlobalConfig.m.xShutdown := @mem1_xShutdown;
  sqlite3GlobalConfig.m.pAppData  := nil;
end;

function sqlite3MallocInit: i32;
begin
  if not Assigned(sqlite3GlobalConfig.m.xMalloc) then
    sqlite3MemSetDefault;
  gMallocMutex := sqlite3MutexAlloc(SQLITE_MUTEX_STATIC_MEM);
  gMem0Mutex   := gMallocMutex;
  Result := sqlite3GlobalConfig.m.xInit(sqlite3GlobalConfig.m.pAppData);
end;

procedure sqlite3MallocEnd;
begin
  if Assigned(sqlite3GlobalConfig.m.xShutdown) then
    sqlite3GlobalConfig.m.xShutdown(sqlite3GlobalConfig.m.pAppData);
  gMem0Mutex   := nil;
  gMallocMutex := nil;
end;

{ malloc.c:296 — sqlite3Malloc.  Dispatch through xMalloc so that
  SQLITE_CONFIG_MALLOC shims (memtrace, etc.) observe every allocation.
  Bug 6.21 (2026-05-11). }
function sqlite3Malloc(n: i32): Pointer;
var
  sz, nFull: i32;
begin
  if (n <= 0) or (n > $7FFFFFFF) then Exit(nil);
  if not Assigned(sqlite3GlobalConfig.m.xMalloc) then sqlite3MemSetDefault;
  if sqlite3GlobalConfig.bMemstat <> 0 then
  begin
    if gMallocMutex <> nil then sqlite3_mutex_enter(gMallocMutex);
    nFull := sqlite3GlobalConfig.m.xRoundup(n);
    sqlite3StatusHighwater(SQLITE_STATUS_MALLOC_SIZE, n);
    Result := sqlite3GlobalConfig.m.xMalloc(nFull);
    if Result <> nil then
    begin
      sz := sqlite3GlobalConfig.m.xSize(Result);
      sqlite3StatusUp(SQLITE_STATUS_MEMORY_USED, sz);
      sqlite3StatusUp(SQLITE_STATUS_MALLOC_COUNT, 1);
    end;
    if gMallocMutex <> nil then sqlite3_mutex_leave(gMallocMutex);
  end else begin
    Result := sqlite3GlobalConfig.m.xMalloc(n);
  end;
end;

{ malloc.c:503 — sqlite3Realloc.  Dispatch through xRealloc / xRoundup
  / xSize so SQLITE_CONFIG_MALLOC shims see resizes too. }
function sqlite3Realloc(p: Pointer; nBytes: u64): Pointer;
var
  nOld, nNew, nDiff: i32;
begin
  if p = nil then Exit(sqlite3Malloc(i32(nBytes)));
  if nBytes = 0 then begin sqlite3_free(p); Exit(nil); end;
  if nBytes > $7FFFFFFF then Exit(nil);
  if not Assigned(sqlite3GlobalConfig.m.xRealloc) then sqlite3MemSetDefault;
  nOld := sqlite3MallocSize(p);
  nNew := sqlite3GlobalConfig.m.xRoundup(i32(nBytes));
  if nOld = nNew then
  begin
    Result := p;
  end else if sqlite3GlobalConfig.bMemstat <> 0 then
  begin
    if gMallocMutex <> nil then sqlite3_mutex_enter(gMallocMutex);
    sqlite3StatusHighwater(SQLITE_STATUS_MALLOC_SIZE, i32(nBytes));
    nDiff := nNew - nOld;
    Result := sqlite3GlobalConfig.m.xRealloc(p, nNew);
    if Result <> nil then
    begin
      nNew := sqlite3GlobalConfig.m.xSize(Result);
      sqlite3StatusUp(SQLITE_STATUS_MEMORY_USED, nNew - nOld);
    end;
    if gMallocMutex <> nil then sqlite3_mutex_leave(gMallocMutex);
    if nDiff < 0 then ; { silence unused-var warning if any }
  end else begin
    Result := sqlite3GlobalConfig.m.xRealloc(p, nNew);
  end;
end;

function sqlite3MallocZero64(n: u64): Pointer;
begin
  Result := sqlite3_malloc64(n);
  if Result <> nil then FillChar(PByte(Result)^, csize_t(n), 0);
end;

function sqlite3DbMalloc(db: Psqlite3db; n: i32): Pointer;
begin
  Result := sqlite3_malloc(n);
end;

function sqlite3DbMallocZero(db: Psqlite3db; n: u64): Pointer;
begin
  Result := sqlite3MallocZero(csize_t(n));
  { malloc.c:dbMallocRawFinish (line 604..612) — propagate the OOM flag to
    the db connection so that downstream call sites which guard on
    db->mallocFailed (e.g. vdbeaux.c:2902 sqlite3VdbeSetColName) take the
    NOMEM early-out and skip the nil aColName deref.  Without this, an
    injected sqlite3_memdebug_fail allocation failure leaves mallocFailed
    clear and the engine crashes during OOM unwind (divbug.27). }
  if (Result = nil) and (db <> nil) then sqlite3OomFault(db);
end;

function sqlite3DbMallocRaw(db: Psqlite3db; n: u64): Pointer;
begin
  Result := sqlite3_malloc64(n);
  { malloc.c:636..642 / dbMallocRawFinish:608 — set db->mallocFailed on OOM. }
  if (Result = nil) and (db <> nil) then sqlite3OomFault(db);
end;

function sqlite3DbMallocRawNN(db: Psqlite3db; n: u64): Pointer;
begin
  Result := sqlite3_malloc64(n);
  { malloc.c:643..690 routes through dbMallocRawFinish (line 608) which
    invokes sqlite3OomFault(db) on allocation failure. }
  if (Result = nil) and (db <> nil) then sqlite3OomFault(db);
end;

{ Port of malloc.c:586 sqlite3DbFreeNN.  When db^.pnBytesFreed is set,
  callers (sqlite3_stmt_status MEMUSED dry-run, db_status SCHEMA_USED /
  STMT_USED, sqlite3LeaveMutexAndCloseZombie tear-down) want a "what
  size would this free?" accounting pass without actually releasing
  memory.  Mirror the C semantics: accumulate sqlite3MallocSize into
  the counter and return without calling sqlite3_free. }
procedure sqlite3DbFree(db: Psqlite3db; p: Pointer);
begin
  if p = nil then Exit;
  if (db <> nil) and (PTsqlite3(db)^.pnBytesFreed <> nil) then
  begin
    Inc(PTsqlite3(db)^.pnBytesFreed^, sqlite3MallocSize(p));
    Exit;
  end;
  sqlite3_free(p);
end;

procedure sqlite3DbFreeNN(db: Psqlite3db; p: Pointer);
begin
  if (db <> nil) and (PTsqlite3(db)^.pnBytesFreed <> nil) then
  begin
    Inc(PTsqlite3(db)^.pnBytesFreed^, sqlite3MallocSize(p));
    Exit;
  end;
  sqlite3_free(p);
end;

function sqlite3DbStrDup(db: Psqlite3db; z: PChar): PChar;
begin
  Result := sqlite3StrDup(z);
end;

function sqlite3DbStrNDup(db: Psqlite3db; z: PChar; n: u64): PChar;
var p: PChar;
begin
  if z = nil then Exit(nil);
  p := PChar(sqlite3_malloc64(n + 1));
  if p <> nil then begin
    Move(z^, p^, csize_t(n));
    p[n] := #0;
  end else if db <> nil then
    { malloc.c:774..785 sqlite3DbStrNDup routes the alloc through
      sqlite3DbMallocRawNN, which sets db->mallocFailed on failure
      (dbMallocRawFinish:608).  Mirror that here so the wrapper's caller
      sees the flag (divbug.27). }
    sqlite3OomFault(db);
  Result := p;
end;

function sqlite3DbRealloc(db: Psqlite3db; p: Pointer; n: u64): Pointer;
begin
  Result := sqlite3_realloc64(p, n);
  { malloc.c:dbReallocFinish (line 731..733) — set db->mallocFailed when the
    realloc fails so callers that read the flag (insert.c:1097 etc.) bail
    cleanly instead of dereferencing the unchanged stale pointer. }
  if (Result = nil) and (db <> nil) then sqlite3OomFault(db);
end;

function sqlite3DbMallocSize(db: Psqlite3db; p: Pointer): i32;
begin
  Result := sqlite3MallocSize(p);
end;

function sqlite3DbReallocOrFree(db: Psqlite3db; p: Pointer; n: u64): Pointer;
begin
  Result := sqlite3_realloc64(p, n);
  if Result = nil then sqlite3_free(p);
end;

{ sqlite3SetString — port of malloc.c:808.  Free any prior content in pz^
  and replace it with a copy of zNew (or nil if zNew is nil).  Used by
  prepare.c / vacuum.c to populate sqlite3_exec-style **pzErrMsg
  out-parameters. }
procedure sqlite3SetString(pz: PPChar; db: Psqlite3db; zNew: PChar);
var z: PChar;
begin
  z := sqlite3DbStrDup(db, zNew);
  sqlite3DbFree(db, pz^);
  pz^ := z;
end;

{ sqlite3ArrayAllocate — port of build.c:4680.  Append a slot to a
  power-of-two-sized array, growing the allocation when (n & (n-1))==0.
  *pIdx receives the new slot index (or -1 on OOM); *pnEntry is bumped. }
function sqlite3ArrayAllocate(db: Psqlite3db; pArray: Pointer;
                              szEntry: i32; pnEntry: Pi32;
                              pIdx: Pi32): Pointer;
var
  z:    PByte;
  n, sz: i64;
  pNew: Pointer;
begin
  n := pnEntry^;
  pIdx^ := i32(n);
  if (n and (n - 1)) = 0 then
  begin
    if n = 0 then sz := 1 else sz := 2 * n;
    pNew := sqlite3DbRealloc(db, pArray, u64(sz * szEntry));
    if pNew = nil then
    begin
      pIdx^ := -1;
      Result := pArray;
      Exit;
    end;
    pArray := pNew;
  end;
  z := PByte(pArray);
  FillChar((z + n * szEntry)^, szEntry, 0);
  Inc(pnEntry^);
  Result := pArray;
end;

{ sqlite3OomFault — port of malloc.c:827.
  Set the OOM flag, interrupt running VDBEs, and disable lookaside. }
procedure sqlite3OomFault(db: Psqlite3db);
var
  p: PTsqlite3;
  pPse, pOuter: PByte;
  pnErr, prc:  Pi32;
const
  PARSE_OFF_RC          = 24;   { TParse.rc i32 }
  PARSE_OFF_NERR        = 52;   { TParse.nErr i32 }
  PARSE_OFF_OUTERPARSE  = 216;  { TParse.pOuterParse PParse }
begin
  if db = nil then Exit;
  p := PTsqlite3(db);
  if (p^.mallocFailed = 0) and (p^.bBenignMalloc = 0) then begin
    p^.mallocFailed := 1;
    if p^.nVdbeExec > 0 then
      p^.u1.isInterrupted := 1;
    { DisableLookaside: bump bDisable and clear sz }
    Inc(p^.lookaside.bDisable);
    p^.lookaside.sz := 0;
    { malloc.c:827..844 — propagate the fault to the active Parse chain.
      C calls sqlite3ErrorMsg(db->pParse, "out of memory") which bumps
      pParse->nErr and sets pParse->rc, then walks pOuterParse bumping
      nErr/rc on each.  Without this, codegen paths like
      sqlite3FinishCoding (build.c:267, codegen.pas:43177) reach
      sqlite3VdbeMakeReady(NULL, pParse) with nErr=0 and segfault.

      We can't link sqlite3ErrorMsg here (codegen unit), so bump the
      fields directly via the offsets cited in TParse.  Skipping the
      zErrMsg formatting is harmless — callers that care about the
      message read it from sqlite3_errmsg(), which falls back to
      "out of memory" when rc is SQLITE_NOMEM. }
    pPse := PByte(p^.pParse);
    if pPse <> nil then begin
      pnErr := Pi32(pPse + PARSE_OFF_NERR);
      prc   := Pi32(pPse + PARSE_OFF_RC);
      Inc(pnErr^);
      prc^ := SQLITE_NOMEM;
      pOuter := PByte(PPointer(pPse + PARSE_OFF_OUTERPARSE)^);
      while pOuter <> nil do begin
        pnErr := Pi32(pOuter + PARSE_OFF_NERR);
        prc   := Pi32(pOuter + PARSE_OFF_RC);
        Inc(pnErr^);
        prc^ := SQLITE_NOMEM;
        pOuter := PByte(PPointer(pOuter + PARSE_OFF_OUTERPARSE)^);
      end;
    end;
  end;
end;

{ sqlite3OomClear — port of malloc.c:854.
  Clear the OOM flag once VDBE execution has settled and re-enable lookaside. }
procedure sqlite3OomClear(db: Psqlite3db);
var
  p: PTsqlite3;
begin
  if db = nil then Exit;
  p := PTsqlite3(db);
  if (p^.mallocFailed <> 0) and (p^.nVdbeExec = 0) then begin
    p^.mallocFailed := 0;
    p^.u1.isInterrupted := 0;
    { EnableLookaside: drop bDisable and restore sz from szTrue }
    if p^.lookaside.bDisable > 0 then
      Dec(p^.lookaside.bDisable);
    if p^.lookaside.bDisable = 0 then
      p^.lookaside.sz := p^.lookaside.szTrue;
  end;
end;

{ malloc.c:866 apiHandleError.  On OOM (or SQLITE_IOERR_NOMEM) clear the
  fault and report SQLITE_NOMEM; otherwise mask rc by db->errMask so the
  primary code is returned unless extended result codes are enabled.
  sqlite3Error here is the trivial `db->errCode := err_code` (it lives in
  the downstream codegen unit, but its body is just that assignment). }
function apiHandleError(db: Psqlite3db; rc: i32): i32;
var
  p: PTsqlite3;
begin
  p := PTsqlite3(db);
  if (p^.mallocFailed <> 0) or (rc = SQLITE_IOERR_NOMEM) then begin
    sqlite3OomClear(db);
    p^.errCode := SQLITE_NOMEM;   { sqlite3Error(db, SQLITE_NOMEM) }
    Result := SQLITE_NOMEM_BKPT;
    Exit;
  end;
  Result := rc and p^.errMask;
end;

{ malloc.c:887 sqlite3ApiExit.  Must be called before returning control to
  the user from any API that may have called sqlite3_malloc/realloc. }
function sqlite3ApiExit(db: Psqlite3db; rc: i32): i32;
var
  p: PTsqlite3;
begin
  Assert(db <> nil);
  p := PTsqlite3(db);
  if (p^.mallocFailed <> 0) or (rc <> 0) then begin
    Result := apiHandleError(db, rc);
    Exit;
  end;
  Result := 0;
end;

function sqlite3_memory_used: i64;
var res, mx: i64;
begin
  sqlite3_status64(SQLITE_STATUS_MEMORY_USED, @res, @mx, 0);
  Result := res;
end;

function sqlite3HeapNearlyFull: i32;
begin
  Result := gNearlyFull;
end;

{ malloc.c:95 — sqlite3_soft_heap_limit64.  Set the soft heap-size limit.
  An argument of zero disables the limit; a negative argument is a no-op
  used to obtain the return value.  If the hard heap limit is enabled the
  soft limit cannot be disabled nor raised above the hard limit.  The
  autoinit guard from C lives in the main.pas wrapper (this unit cannot
  see sqlite3_initialize without a unit cycle).  This build does not
  compile SQLITE_ENABLE_MEMORY_MANAGEMENT, so sqlite3_release_memory() is
  a no-op and the trailing "release excess" step is elided. }
function sqlite3SoftHeapLimit64(n: i64): i64;
var
  priorLimit, nUsed: i64;
begin
  sqlite3_mutex_enter(gMem0Mutex);
  priorLimit := gAlarmThreshold;
  if n < 0 then begin
    sqlite3_mutex_leave(gMem0Mutex);
    Result := priorLimit;
    Exit;
  end;
  if (gHardLimit > 0) and ((n > gHardLimit) or (n = 0)) then
    n := gHardLimit;
  gAlarmThreshold := n;
  nUsed := sqlite3StatusValue(SQLITE_STATUS_MEMORY_USED);
  if (n > 0) and (n <= nUsed) then gNearlyFull := 1 else gNearlyFull := 0;
  sqlite3_mutex_leave(gMem0Mutex);
  Result := priorLimit;
end;

{ malloc.c:137 — sqlite3_hard_heap_limit64.  An argument of zero disables
  the hard limit; a negative argument is a no-op returning the prior
  value.  Setting the hard limit also activates and constrains the soft
  limit so it never exceeds the hard limit. }
function sqlite3HardHeapLimit64(n: i64): i64;
var
  priorLimit: i64;
begin
  sqlite3_mutex_enter(gMem0Mutex);
  priorLimit := gHardLimit;
  if n >= 0 then begin
    gHardLimit := n;
    if (n < gAlarmThreshold) or (gAlarmThreshold = 0) then
      gAlarmThreshold := n;
  end;
  sqlite3_mutex_leave(gMem0Mutex);
  Result := priorLimit;
end;

{ ============================================================
  Section: Reference-counted string/blob (RCStr)  (printf.c)
  ============================================================ }

type
  PRCStr = ^TRCStr;
  TRCStr = record
    nRCRef: u64;  { reference count; total header size kept at 8 bytes }
  end;

function sqlite3RCStrNew(N: u64): PAnsiChar;
var
  p: PRCStr;
begin
  p := PRCStr(sqlite3_malloc64(N + SizeOf(TRCStr) + 1));
  if p = nil then
  begin
    Result := nil;
    Exit;
  end;
  p^.nRCRef := 1;
  Result := PAnsiChar(PByte(p) + SizeOf(TRCStr));
end;

function sqlite3RCStrRef(z: PAnsiChar): PAnsiChar;
var
  p: PRCStr;
begin
  Assert(z <> nil);
  p := PRCStr(PByte(z) - SizeOf(TRCStr));
  Inc(p^.nRCRef);
  Result := z;
end;

procedure sqlite3RCStrUnref(z: Pointer); cdecl;
var
  p: PRCStr;
begin
  Assert(z <> nil);
  p := PRCStr(PByte(z) - SizeOf(TRCStr));
  Assert(p^.nRCRef > 0);
  if p^.nRCRef >= 2 then
    Dec(p^.nRCRef)
  else
    sqlite3_free(p);
end;

function sqlite3RCStrResize(z: PAnsiChar; N: u64): PAnsiChar;
var
  p, pNew: PRCStr;
begin
  Assert(z <> nil);
  p := PRCStr(PByte(z) - SizeOf(TRCStr));
  Assert(p^.nRCRef = 1);
  pNew := PRCStr(sqlite3_realloc64(p, N + SizeOf(TRCStr) + 1));
  if pNew = nil then
  begin
    sqlite3_free(p);
    Result := nil;
    Exit;
  end;
  Result := PAnsiChar(PByte(pNew) + SizeOf(TRCStr));
end;

{ ============================================================
  Section: Benign malloc hooks  (fault.c)
  ============================================================ }

var
  gBenignBeginProc: Pointer = nil;
  gBenignEndProc:   Pointer = nil;

procedure sqlite3BenignMallocHooks(xBegin, xEnd: Pointer);
begin
  gBenignBeginProc := xBegin;
  gBenignEndProc   := xEnd;
end;

procedure sqlite3BeginBenignMalloc;
type TProc = procedure;
begin
  if gBenignBeginProc <> nil then TProc(gBenignBeginProc)();
end;

procedure sqlite3EndBenignMalloc;
type TProc = procedure;
begin
  if gBenignEndProc <> nil then TProc(gBenignEndProc)();
end;

{ ============================================================
  Section: FaultSim  (util.c)
  ============================================================ }

function sqlite3FaultSim(iTest: i32): i32;
type
  TFaultSimCallback = function(i: i32): i32; cdecl;
begin
  if sqlite3GlobalConfig.xTestCallback <> nil then
    Result := TFaultSimCallback(sqlite3GlobalConfig.xTestCallback)(iTest)
  else
    Result := SQLITE_OK;
end;

{ ============================================================
  Section: printf  (printf.c)
  Implementation: delegate to libc vasprintf / vsnprintf.
  SQLite-specific format extensions (%q, %Q, %w, %z) are
  TODO: implemented as pass-through stubs for Phase 2.
  Full port deferred to Phase 6.
  ============================================================ }

function sqlite3_vmprintf(zFormat: PChar; va: Pointer): PChar; cdecl;
var
  rawStr: PChar;
  n:      i32;
begin
  n := libc_vasprintf(rawStr, zFormat, va);
  if n < 0 then Exit(nil);
  Result := rawStr;
end;

{ printf.c:1404 — sqlite3_mprintf.  C is variadic; FPC cannot access C
  va_list inside a Pascal-defined body, so the cdecl single-arg entry
  here is meaningful only for format strings with no arg-consuming
  specifiers (anything else would be UB even in C if no args were
  pushed).  We route through sqlite3FormatStr so `%%` and similar are
  processed faithfully; Pascal callers needing real varargs use
  sqlite3PfMprintf instead. }
function sqlite3_mprintf(zFormat: PChar): PChar; cdecl;
var s: AnsiString;
begin
  if zFormat = nil then begin Result := nil; Exit; end;
  if Assigned(sqlite3FormatNoArgsHook) then begin
    s := sqlite3FormatNoArgsHook(zFormat);
    Result := PChar(sqlite3StrDup(PChar(s)));
  end else
    Result := PChar(sqlite3StrDup(zFormat));
end;

function sqlite3_vsnprintf(n: i32; zBuf: PChar; zFormat: PChar; va: Pointer): PChar; cdecl;
begin
  libc_vsnprintf(zBuf, csize_t(n), zFormat, va);
  Result := zBuf;
end;

{ printf.c:1430 — sqlite3_snprintf.  Same constraint as sqlite3_mprintf:
  cdecl single-fmt-arg entry processes `%%` and other no-arg specifiers
  via the printf hook.  Returns zBuf so chained-call patterns from C
  continue to work. }
function sqlite3_snprintf(n: i32; zBuf: PChar; zFormat: PChar): PChar; cdecl;
var s: AnsiString; copy: i32;
begin
  Result := zBuf;
  if (zBuf = nil) or (n <= 0) then Exit;
  if (zFormat <> nil) and Assigned(sqlite3FormatNoArgsHook) then begin
    s := sqlite3FormatNoArgsHook(zFormat);
    copy := Length(s);
    if copy > n - 1 then copy := n - 1;
    if copy > 0 then Move(PChar(s)^, zBuf^, copy);
    zBuf[copy] := #0;
  end else
    zBuf[0] := #0;
end;

{ ============================================================
  Section: UTF utilities  (utf.c)
  ============================================================ }

const
  sqlite3Utf8Trans1: array[0..63] of u8 = (
    $00,$01,$02,$03,$04,$05,$06,$07,$08,$09,$0a,$0b,$0c,$0d,$0e,$0f,
    $10,$11,$12,$13,$14,$15,$16,$17,$18,$19,$1a,$1b,$1c,$1d,$1e,$1f,
    $00,$01,$02,$03,$04,$05,$06,$07,$08,$09,$0a,$0b,$0c,$0d,$0e,$0f,
    $00,$01,$02,$03,$04,$05,$06,$07,$00,$01,$02,$03,$00,$01,$00,$00
  );

function sqlite3Utf8Read(pIn: PPChar): u32;
var
  c: u32;
  p: Pu8;
begin
  p := Pu8(pIn^);
  c := p^;
  Inc(p);
  if c >= $c0 then begin
    c := sqlite3Utf8Trans1[c - $c0];
    while (p^ and $c0) = $80 do begin
      c := (c shl 6) or u32(p^ and $3f);
      Inc(p);
    end;
    if (c < $80)
        or ((c and $FFFFF800) = $D800)
        or ((c and $FFFFFFFE) = $FFFE) then c := $fffd;
  end;
  pIn^ := PChar(p);
  Result := c;
end;

function sqlite3Utf8ReadLimited(z: Pu8; n: i32; out piOut: u32): i32;
var
  c: u32;
  i: i32;
begin
  i := 1;
  c := z[0];
  if c >= $c0 then begin
    c := sqlite3Utf8Trans1[c - $c0];
    if n > 4 then n := 4;
    while (i < n) and ((z[i] and $c0) = $80) do begin
      c := (c shl 6) + u32(z[i] and $3f);
      Inc(i);
    end;
  end;
  piOut := c;
  Result := i;
end;

function sqlite3Utf8CharLen(z: PChar; nByte: i32): i32;
var
  r: i32;
  p: PChar;
  zEnd: PChar;
begin
  r := 0;
  p := z;
  if nByte < 0 then
    zEnd := PChar(PtrUInt(High(PtrUInt)))
  else
    zEnd := z + nByte;
  while (p < zEnd) and (p^ <> #0) do begin
    sqlite3Utf8Read(@p);
    Inc(r);
  end;
  Result := r;
end;

function sqlite3AppendOneUtf8Character(zOut: PChar; v: u32): i32;
begin
  if v < $80 then begin
    zOut[0] := Char(v and $ff);
    Exit(1);
  end;
  if v < $800 then begin
    zOut[0] := Char($c0 or u8((v shr 6) and $1f));
    zOut[1] := Char($80 or u8(v and $3f));
    Exit(2);
  end;
  if v < $10000 then begin
    zOut[0] := Char($e0 or u8((v shr 12) and $0f));
    zOut[1] := Char($80 or u8((v shr 6) and $3f));
    zOut[2] := Char($80 or u8(v and $3f));
    Exit(3);
  end;
  zOut[0] := Char($f0 or u8((v shr 18) and $07));
  zOut[1] := Char($80 or u8((v shr 12) and $3f));
  zOut[2] := Char($80 or u8((v shr 6) and $3f));
  zOut[3] := Char($80 or u8(v and $3f));
  Result := 4;
end;

{ utf.c ~574: sqlite3UtfSelfTest -- called from TCL "translate_selftest".
  Verifies that the serialise/deserialise primitives for each encoding are
  inverses of each other.  WRITE_UTF8 is expanded inline (it advances z). }
procedure sqlite3UtfSelfTest;
var
  i, t, c: u32;
  zBuf: array[0..19] of u8;
  z: Pu8;
  zp: PChar;
  n: i32;
begin
  i := 0;
  while i < $00110000 do
  begin
    z := @zBuf[0];
    { WRITE_UTF8(z, i) }
    c := i;
    if c < $00080 then begin
      z^ := u8(c and $FF); Inc(z);
    end
    else if c < $00800 then begin
      z^ := $C0 + u8((c shr 6) and $1F); Inc(z);
      z^ := $80 + u8(c and $3F); Inc(z);
    end
    else if c < $10000 then begin
      z^ := $E0 + u8((c shr 12) and $0F); Inc(z);
      z^ := $80 + u8((c shr 6) and $3F); Inc(z);
      z^ := $80 + u8(c and $3F); Inc(z);
    end else begin
      z^ := $F0 + u8((c shr 18) and $07); Inc(z);
      z^ := $80 + u8((c shr 12) and $3F); Inc(z);
      z^ := $80 + u8((c shr 6) and $3F); Inc(z);
      z^ := $80 + u8(c and $3F); Inc(z);
    end;
    n := i32(PtrUInt(z) - PtrUInt(@zBuf[0]));
    AssertH((n > 0) and (n <= 4), 'sqlite3UtfSelfTest: WRITE_UTF8 length');
    z^ := 0;
    z := @zBuf[0];
    zp := PChar(z);
    c := sqlite3Utf8Read(@zp);
    t := i;
    if (i >= $D800) and (i <= $DFFF) then t := $FFFD;
    if (i and $FFFFFFFE) = $FFFE then t := $FFFD;
    AssertH(c = t, 'sqlite3UtfSelfTest: round-trip codepoint mismatch');
    AssertH((PtrUInt(zp) - PtrUInt(@zBuf[0])) = PtrUInt(n),
            'sqlite3UtfSelfTest: read length mismatch');
    Inc(i);
  end;
end;

{ ============================================================
  Pragma/URI helpers (pragma.c + main.c)
  ============================================================ }

{ pragma.c ~72: getSafetyLevel -- interpret string as safety/sync level }
function getSafetyLevel(z: PChar; omitFull: i32; dflt: u8): u8;
const
  zText   : PChar  = 'onoffalseyestruextrafull';
  iOffset : array[0..7] of u8 = (0, 1, 2,  4,  9, 12, 15, 20);
  iLength : array[0..7] of u8 = (2, 2, 3,  5,  3,  4,  5,  4);
  iValue  : array[0..7] of u8 = (1, 0, 0,  0,  1,  1,  3,  2);
var
  i, n: i32;
begin
  if sqlite3Isdigit(u8(z^)) <> 0 then Exit(u8(sqlite3Atoi(z)));
  n := sqlite3Strlen30(z);
  for i := 0 to 7 do
  begin
    if (iLength[i] = n) and
       (sqlite3_strnicmp(zText + iOffset[i], z, n) = 0) and
       ((omitFull = 0) or (iValue[i] <= 1)) then
      Exit(iValue[i]);
  end;
  Result := dflt;
end;

{ pragma.c ~97: sqlite3GetBoolean }
function sqlite3GetBoolean(z: PChar; dflt: u8): u8;
begin
  if getSafetyLevel(z, 1, dflt) <> 0 then Result := 1 else Result := 0;
end;

{ main.c ~3306: uriParameter (internal) }
function uriParameter(zFilename: PChar; zParam: PChar): PChar;
begin
  zFilename := zFilename + sqlite3Strlen30(zFilename) + 1;
  while zFilename^ <> #0 do
  begin
    if StrComp(zFilename, zParam) = 0 then
    begin
      zFilename := zFilename + sqlite3Strlen30(zFilename) + 1;
      Exit(zFilename);
    end;
    zFilename := zFilename + sqlite3Strlen30(zFilename) + 1;
    zFilename := zFilename + sqlite3Strlen30(zFilename) + 1;
  end;
  Result := nil;
end;

{ main.c ~4795: databaseName (internal) -- walk back past 4-byte zero prefix }
function databaseName(zName: PChar): PChar;
begin
  while (zName[-1] <> #0) or (zName[-2] <> #0) or
        (zName[-3] <> #0) or (zName[-4] <> #0) do
    Dec(zName);
  Result := zName;
end;

{ main.c ~4875: sqlite3_uri_parameter }
function sqlite3_uri_parameter(zFilename: PChar; zParam: PChar): PChar;
begin
  if (zFilename = nil) or (zParam = nil) then Exit(nil);
  zFilename := databaseName(zFilename);
  Result := uriParameter(zFilename, zParam);
end;

{ main.c ~4898: sqlite3_uri_boolean }
function sqlite3_uri_boolean(zFilename: PChar; zParam: PChar; bDflt: i32): i32;
var
  z  : PChar;
  df : u8;
begin
  z := sqlite3_uri_parameter(zFilename, zParam);
  if bDflt <> 0 then df := 1 else df := 0;
  if z <> nil then Result := sqlite3GetBoolean(z, df)
  else Result := df;
end;

{ util.c:2056..2067 — sqlite3FileSuffix3.

  If SQLITE_ENABLE_8_3_NAMES is set at compile-time and zBaseFilename's URI
  has 8_3_names=1 (or build-level 2), shorten z[]'s suffix to its last 3
  chars so journal/wal/shm pathnames fit 8.3 form:
    test.db-journal => test.nal
    test.db-wal     => test.wal
    test.db-shm     => test.shm

  In pas-sqlite3 we always compile this in and gate purely on the URI flag,
  so the same binary behaves correctly with or without 8_3_names=1. }
procedure sqlite3FileSuffix3(zBaseFilename, z: PChar);
var
  i, sz: i32;
begin
  if sqlite3_uri_boolean(zBaseFilename, '8_3_names', 0) = 0 then Exit;
  sz := sqlite3Strlen30(z);
  i := sz - 1;
  while (i > 0) and (z[i] <> '/') and (z[i] <> '.') do Dec(i);
  if (z[i] = '.') and (sz > i + 4) then
    Move(z[sz - 3], z[i + 1], 4);  { copies 3 chars + trailing NUL }
end;

{ main.c ~4907: sqlite3_uri_int64 }
function sqlite3_uri_int64(zFilename: PChar; zParam: PChar; bDflt: i64): i64;
var
  z : PChar;
  v : i64;
begin
  z := sqlite3_uri_parameter(zFilename, zParam);
  if (z <> nil) and (sqlite3DecOrHexToI64(z, v) = 0) then
    Result := v
  else
    Result := bDflt;
end;

{ main.c ~4884: sqlite3_uri_key }
function sqlite3_uri_key(zFilename: PChar; N: i32): PChar;
begin
  if (zFilename = nil) or (N < 0) then Exit(nil);
  zFilename := databaseName(zFilename);
  zFilename := zFilename + sqlite3Strlen30(zFilename) + 1;
  while (zFilename <> nil) and (zFilename[0] <> #0) and (N > 0) do
  begin
    Dec(N);
    zFilename := zFilename + sqlite3Strlen30(zFilename) + 1;
    zFilename := zFilename + sqlite3Strlen30(zFilename) + 1;
  end;
  if zFilename[0] <> #0 then Result := zFilename else Result := nil;
end;

{ main.c ~4930: sqlite3_filename_database }
function sqlite3_filename_database(zFilename: PChar): PChar;
begin
  if zFilename = nil then Exit(nil);
  Result := databaseName(zFilename);
end;

{ main.c ~4934: sqlite3_filename_journal }
function sqlite3_filename_journal(zFilename: PChar): PChar;
begin
  if zFilename = nil then Exit(nil);
  zFilename := databaseName(zFilename);
  zFilename := zFilename + sqlite3Strlen30(zFilename) + 1;
  while (zFilename <> nil) and (zFilename[0] <> #0) do
  begin
    zFilename := zFilename + sqlite3Strlen30(zFilename) + 1;
    zFilename := zFilename + sqlite3Strlen30(zFilename) + 1;
  end;
  Result := zFilename + 1;
end;

{ main.c ~4944: sqlite3_filename_wal — non-OMIT_WAL arm only. }
function sqlite3_filename_wal(zFilename: PChar): PChar;
begin
  zFilename := sqlite3_filename_journal(zFilename);
  if zFilename <> nil then
    zFilename := zFilename + sqlite3Strlen30(zFilename) + 1;
  Result := zFilename;
end;

{ main.c ~4857: sqlite3_free_filename — pair of sqlite3_create_filename. }
procedure sqlite3_free_filename(p: PChar);
begin
  if p = nil then Exit;
  p := databaseName(p);
  sqlite3_free(p - 4);
end;

{ main.c:4806 — appendText: copy z (with terminator) into p, return p past
  the terminator. }
function appendText(p: PChar; z: PChar): PChar;
var n: SizeInt;
begin
  n := sqlite3Strlen30(z);
  Move(z^, p^, n + 1);
  Result := p + n + 1;
end;

{ main.c:4821 — sqlite3_create_filename.  Build a filename buffer in the
  layout expected by sqlite3_filename_database / _journal / _wal /
  sqlite3_uri_parameter: 4 leading zero bytes, then the database name and
  query parameter key/value pairs separated by NULs, an extra NUL, then
  the journal name, the WAL name, and two trailing NULs. }
{ FPC codegen note: an earlier form of this routine ended with a
  pointer-difference AssertH —
    AssertH((PtrUInt(p)-PtrUInt(pResult)) = PtrUInt(nByte), ...)
  — which crashes the FPC compiler (internal error 200510011 /
  EAccessViolation) under some define/optimisation combinations (observed
  with -dSQLITE_ENABLE_PREUPDATE_HOOK).  The {$ifdef} blocks elsewhere
  shift codegen just enough to expose the compiler bug.  The fix tracks
  the bytes written in a plain i64 counter (nWritten) instead, so the
  sanity check is an ordinary i64=i64 comparison with no pointer casts. }
function sqlite3_create_filename(zDatabase, zJournal, zWal: PChar;
  nParam: i32; azParam: PPChar): PChar; cdecl;
var
  nByte    : i64;
  nWritten : i64;
  i        : i32;
  pResult  : PChar;
  p        : PChar;
  azP      : PPChar;

  { local appendText analogue that also advances nWritten }
  function emit(z: PChar): PChar;
  var n: i64;
  begin
    if z = nil then n := 0 else n := sqlite3Strlen30(z);
    Move(z^, p^, n + 1);
    p := p + n + 1;
    nWritten := nWritten + n + 1;
    Result := p;
  end;

begin
  nByte := sqlite3Strlen30(zDatabase) + sqlite3Strlen30(zJournal)
         + sqlite3Strlen30(zWal) + 10;
  azP := azParam;
  for i := 0 to (nParam * 2) - 1 do
    nByte := nByte + sqlite3Strlen30(azP[i]) + 1;
  pResult := PChar(sqlite3_malloc64(u64(nByte)));
  p := pResult;
  if p = nil then begin Result := nil; Exit; end;
  nWritten := 0;
  FillChar(p^, 4, 0);
  p := p + 4; nWritten := nWritten + 4;
  emit(zDatabase);
  for i := 0 to (nParam * 2) - 1 do
    emit(azP[i]);
  p^ := #0; Inc(p); Inc(nWritten);
  emit(zJournal);
  emit(zWal);
  p^ := #0; Inc(p); Inc(nWritten);
  p^ := #0; Inc(p); Inc(nWritten);
  if nWritten <> nByte then
    AssertH(False, 'sqlite3_create_filename: byte-count mismatch');
  Result := pResult + 4;
end;

{ main.c:3069 — sqlite3ParseUri.  Parses a URI-form filename
  ("file:..."?option=value&...) into the canonical zFile buffer (4 leading
  zero bytes, NUL-separated database/option/value/option/value..., trailing
  double-NUL) and updates *pFlags / *ppVfs accordingly.  When the input is
  not a URI (zUri does not start with "file:" or SQLITE_OPEN_URI is off and
  the global bOpenUri flag is off), the input is copied verbatim into the
  same buffer layout with no option parsing. }
function sqlite3ParseUri(zDefaultVfs: PChar; zUri: PChar;
  pFlags: Pu32; ppVfs: Pointer; pzFile: PPChar;
  pzErrMsg: PPChar): i32;
type
  TOpenMode = record
    z:    PChar;
    mode: i32;
  end;
const
  aCacheMode: array[0..2] of TOpenMode = (
    (z: 'shared';  mode: SQLITE_OPEN_SHAREDCACHE),
    (z: 'private'; mode: SQLITE_OPEN_PRIVATECACHE),
    (z: nil;       mode: 0));
  aOpenMode: array[0..4] of TOpenMode = (
    (z: 'ro';     mode: SQLITE_OPEN_READONLY),
    (z: 'rw';     mode: SQLITE_OPEN_READWRITE),
    (z: 'rwc';    mode: SQLITE_OPEN_READWRITE or SQLITE_OPEN_CREATE),
    (z: 'memory'; mode: SQLITE_OPEN_MEMORY),
    (z: nil;      mode: 0));
label
  parse_uri_out;
var
  rc:       i32;
  flags:    u32;
  zVfs:     PChar;
  zFile:    PChar;
  c:        AnsiChar;
  nUri:     i32;
  iIn:      i32;
  iOut:     i32;
  eState:   i32;
  nByte:    u64;
  octet:    i32;
  zOpt:     PChar;
  nOpt:     i32;
  zVal:     PChar;
  nVal:     i32;
  pAMode:   ^TOpenMode;
  zModeType: PChar;
  mask:     i32;
  limit:    i32;
  i:        i32;
  mode:     i32;
  ppV:      ^Psqlite3_vfs;
  zEbuf:    array[0..255] of AnsiChar;
begin
  rc := SQLITE_OK;
  flags := pFlags^;
  zVfs := zDefaultVfs;
  zFile := nil;
  nUri := sqlite3Strlen30(zUri);
  AssertH(pzErrMsg^ = nil, 'sqlite3ParseUri: *pzErrMsg=nil precondition');

  if (((flags and SQLITE_OPEN_URI) <> 0)
       or (sqlite3GlobalConfig.bOpenUri <> 0))
     and (nUri >= 5)
     and (CompareByte(zUri^, PChar('file:')^, 5) = 0) then
  begin
    flags := flags or SQLITE_OPEN_URI;
    nByte := u64(nUri) + 8;
    iIn := 0;
    while iIn < nUri do
    begin
      if zUri[iIn] = '&' then Inc(nByte);
      Inc(iIn);
    end;
    zFile := PChar(sqlite3_malloc64(i64(nByte)));
    if zFile = nil then begin
      Result := SQLITE_NOMEM_BKPT;
      Exit;
    end;
    FillChar(zFile^, 4, 0);  { 4-byte zero prefix marks DB-name start }
    Inc(zFile, 4);

    iIn := 5;
    { SQLITE_ALLOW_URI_AUTHORITY is off — discard scheme + authority }
    if (zUri[5] = '/') and (zUri[6] = '/') then
    begin
      iIn := 7;
      while (zUri[iIn] <> #0) and (zUri[iIn] <> '/') do Inc(iIn);
      if (iIn <> 7)
         and ((iIn <> 16)
              or (CompareByte((zUri + 7)^, PChar('localhost')^, 9) <> 0)) then
      begin
        libc_snprintf_uri(@zEbuf[0], SizeOf(zEbuf),
          'invalid uri authority: %.*s', iIn - 7, zUri + 7);
        pzErrMsg^ := sqlite3StrDup(@zEbuf[0]);
        rc := SQLITE_ERROR;
        goto parse_uri_out;
      end;
    end;

    iOut := 0;
    eState := 0;
    while True do
    begin
      c := zUri[iIn];
      if (c = #0) or (c = '#') then Break;
      Inc(iIn);
      if (c = '%')
         and (sqlite3Isxdigit(u8(zUri[iIn])) <> 0)
         and (sqlite3Isxdigit(u8(zUri[iIn + 1])) <> 0) then
      begin
        octet := i32(sqlite3HexToInt(i32(zUri[iIn]))) shl 4;
        Inc(iIn);
        octet := octet + i32(sqlite3HexToInt(i32(zUri[iIn])));
        Inc(iIn);
        AssertH((octet >= 0) and (octet < 256), 'sqlite3ParseUri: octet range');
        if octet = 0 then
        begin
          { Skip remainder of current path/name/value section.  Matches
            the !SQLITE_ENABLE_URI_00_ERROR arm. }
          while True do
          begin
            c := zUri[iIn];
            if (c = #0) or (c = '#') then Break;
            if (eState = 0) and (c = '?') then Break;
            if (eState = 1) and ((c = '=') or (c = '&')) then Break;
            if (eState = 2) and (c = '&') then Break;
            Inc(iIn);
          end;
          Continue;
        end;
        c := AnsiChar(octet);
      end
      else if (eState = 1) and ((c = '&') or (c = '=')) then
      begin
        if zFile[iOut - 1] = #0 then
        begin
          { Empty option name — drop entire option }
          while (zUri[iIn] <> #0) and (zUri[iIn] <> '#')
                and (zUri[iIn - 1] <> '&') do
            Inc(iIn);
          Continue;
        end;
        if c = '&' then
        begin
          zFile[iOut] := #0;
          Inc(iOut);
        end
        else
          eState := 2;
        c := #0;
      end
      else if ((eState = 0) and (c = '?'))
              or ((eState = 2) and (c = '&')) then
      begin
        c := #0;
        eState := 1;
      end;
      zFile[iOut] := c;
      Inc(iOut);
    end;
    if eState = 1 then
    begin
      zFile[iOut] := #0;
      Inc(iOut);
    end;
    FillChar(zFile[iOut], 4, 0);

    { Walk the option list and apply known options. }
    zOpt := zFile + sqlite3Strlen30(zFile) + 1;
    while zOpt[0] <> #0 do
    begin
      nOpt := sqlite3Strlen30(zOpt);
      zVal := zOpt + nOpt + 1;
      nVal := sqlite3Strlen30(zVal);
      if (nOpt = 3) and (CompareByte(zOpt^, PChar('vfs')^, 3) = 0) then
        zVfs := zVal
      else
      begin
        pAMode := nil;
        zModeType := nil;
        mask := 0;
        limit := 0;
        if (nOpt = 5) and (CompareByte(zOpt^, PChar('cache')^, 5) = 0) then
        begin
          mask := SQLITE_OPEN_SHAREDCACHE or SQLITE_OPEN_PRIVATECACHE;
          pAMode := @aCacheMode[0];
          limit := mask;
          zModeType := 'cache';
        end;
        if (nOpt = 4) and (CompareByte(zOpt^, PChar('mode')^, 4) = 0) then
        begin
          mask := SQLITE_OPEN_READONLY or SQLITE_OPEN_READWRITE
                  or SQLITE_OPEN_CREATE or SQLITE_OPEN_MEMORY;
          pAMode := @aOpenMode[0];
          limit := i32(mask and i32(flags));
          zModeType := 'access';
        end;
        if pAMode <> nil then
        begin
          mode := 0;
          i := 0;
          while pAMode[i].z <> nil do
          begin
            if (nVal = sqlite3Strlen30(pAMode[i].z))
               and (CompareByte(zVal^, pAMode[i].z^, nVal) = 0) then
            begin
              mode := pAMode[i].mode;
              Break;
            end;
            Inc(i);
          end;
          if mode = 0 then
          begin
            libc_snprintf_uri(@zEbuf[0], SizeOf(zEbuf),
              'no such %s mode: %s', zModeType, zVal);
            pzErrMsg^ := sqlite3StrDup(@zEbuf[0]);
            rc := SQLITE_ERROR;
            goto parse_uri_out;
          end;
          if (mode and not SQLITE_OPEN_MEMORY) > limit then
          begin
            libc_snprintf_uri(@zEbuf[0], SizeOf(zEbuf),
              '%s mode not allowed: %s', zModeType, zVal);
            pzErrMsg^ := sqlite3StrDup(@zEbuf[0]);
            rc := SQLITE_PERM;
            goto parse_uri_out;
          end;
          flags := (flags and not u32(mask)) or u32(mode);
        end;
      end;
      zOpt := zVal + nVal + 1;
    end;
  end
  else
  begin
    zFile := PChar(sqlite3_malloc64(i64(nUri) + 8));
    if zFile = nil then begin
      Result := SQLITE_NOMEM_BKPT;
      Exit;
    end;
    FillChar(zFile^, 4, 0);
    Inc(zFile, 4);
    if nUri > 0 then
      Move(zUri^, zFile^, nUri);
    FillChar((zFile + nUri)^, 4, 0);
    flags := flags and not u32(SQLITE_OPEN_URI);
  end;

parse_uri_out:
  ppV := ppVfs;
  ppV^ := sqlite3_vfs_find(zVfs);
  if ppV^ = nil then
  begin
    libc_snprintf_uri(@zEbuf[0], SizeOf(zEbuf), 'no such vfs: %s', zVfs);
    pzErrMsg^ := sqlite3StrDup(@zEbuf[0]);
    rc := SQLITE_ERROR;
  end;
  if rc <> SQLITE_OK then
  begin
    sqlite3_free_filename(zFile);
    zFile := nil;
  end;
  pFlags^ := flags;
  pzFile^ := zFile;
  Result := rc;
end;

{ util.c ~1357: sqlite3Atoi -- parse integer from string }
function sqlite3Atoi(z: PChar): i32;
var
  v   : i64;
  neg : i32;
  c   : i32;
begin
  v   := 0;
  neg := 0;
  if z = nil then Exit(0);
  if z^ = '-' then begin neg := 1; Inc(z); end
  else if z^ = '+' then Inc(z);
  while sqlite3Isdigit(u8(z^)) <> 0 do
  begin
    c := Ord(z^) - Ord('0');
    if v > (High(i32) - c) div 10 then begin v := High(i32); break; end;
    v := v * 10 + c;
    Inc(z);
  end;
  if neg <> 0 then v := -v;
  Result := i32(v);
end;

{ ============================================================
  String helpers (util.c)
  ============================================================ }

{ util.c ~298: sqlite3Dequote — remove surrounding quotes in-place }
procedure sqlite3Dequote(z: PAnsiChar);
var
  quote: AnsiChar;
  i, j: i32;
begin
  if z = nil then Exit;
  quote := z[0];
  if (quote <> '"') and (quote <> '''') and (quote <> '[') and (quote <> '`') then Exit;
  if quote = '[' then quote := ']';
  j := 0;
  i := 1;
  while True do
  begin
    if z[i] = #0 then Break;
    if z[i] = quote then
    begin
      if z[i+1] = quote then
      begin
        z[j] := quote;
        Inc(j);
        Inc(i, 2);
      end else
        Break;
    end else
    begin
      z[j] := z[i];
      Inc(j);
      Inc(i);
    end;
  end;
  z[j] := #0;
end;

{ util.c equivalent: duplicate string from zStart up to (not including) zEnd }
function sqlite3DbSpanDup(db: Psqlite3db; zStart: PAnsiChar; zEnd: PAnsiChar): PAnsiChar;
var n: i32;
begin
  if zStart = nil then begin Result := nil; Exit; end;
  while (zStart^ <> #0) and (sqlite3Isspace(u8(zStart^)) <> 0) do Inc(zStart);
  if zEnd = nil then
    n := sqlite3Strlen30(zStart)
  else
    n := zEnd - zStart;
  while (n > 0) and (sqlite3Isspace(u8((zStart + (n - 1))^)) <> 0) do Dec(n);
  Result := sqlite3DbStrNDup(db, zStart, u64(n));
end;

{ malloc.c ~458: sqlite3DbNNFreeNN — free; both db and p guaranteed non-nil }
procedure sqlite3DbNNFreeNN(db: Psqlite3db; p: Pointer);
begin
  sqlite3DbFreeNN(db, p);
end;

{ sqlite3GetInt32 — port of util.c:1298.  Parses an integer literal
  (decimal or 0x-prefixed hex) into *pValue.  Returns 1 on success
  (fits in i32 / u32 for hex), 0 on failure. }
function sqlite3GetInt32(zNum: PAnsiChar; pValue: Pi32): i32;
var
  v:    i64;
  c:    i32;
  i:    i32;
  neg:  i32;
  p:    PAnsiChar;
  u:    u32;
begin
  Result := 0;
  if zNum = nil then Exit;
  p   := zNum;
  neg := 0;
  if p^ = '-' then begin neg := 1; Inc(p); end
  else if p^ = '+' then Inc(p)
  else if (p[0] = '0') and ((p[1] = 'x') or (p[1] = 'X'))
          and (sqlite3Isxdigit(Ord(p[2])) <> 0) then
  begin
    u := 0;
    Inc(p, 2);
    while p^ = '0' do Inc(p);
    i := 0;
    while (i < 8) and (sqlite3Isxdigit(Ord(p[i])) <> 0) do
    begin
      u := u * 16 + sqlite3HexToInt(Ord(p[i]));
      Inc(i);
    end;
    if ((u and $80000000) = 0) and (sqlite3Isxdigit(Ord(p[i])) = 0) then
    begin
      if pValue <> nil then Move(u, pValue^, 4);
      Result := 1;
    end;
    Exit;
  end;
  if not (p^ in ['0'..'9']) then Exit;
  while p^ = '0' do Inc(p);
  v := 0;
  i := 0;
  while i < 11 do
  begin
    c := Ord(p[i]) - Ord('0');
    if (c < 0) or (c > 9) then Break;
    v := v * 10 + c;
    Inc(i);
  end;
  if i > 10 then Exit;
  if v - neg > 2147483647 then Exit;
  if neg <> 0 then v := -v;
  if pValue <> nil then pValue^ := i32(v);
  Result := 1;
end;

{ Decimal-only u32 parser, mirrors util.c:1533 sqlite3GetUInt32.
  Returns 1 on success and stores the parsed value in pI^; returns 0
  on failure (non-digit, empty, overflow, trailing garbage) and sets
  pI^ := 0 in the failure cases that the C reference also clears. }
function sqlite3GetUInt32(z: PAnsiChar; pI: Pu32): i32;
var
  v: u64;
  p: PAnsiChar;
  i: i32;
begin
  v := 0;
  i := 0;
  if z = nil then begin
    if pI <> nil then pI^ := 0;
    Result := 0; Exit;
  end;
  p := z;
  while p^ in ['0'..'9'] do begin
    v := v * 10 + u64(Ord(p^) - Ord('0'));
    if v > u64($100000000) then begin   { > 2^32, matching C's 4294967296LL gate }
      if pI <> nil then pI^ := 0;
      Result := 0; Exit;
    end;
    Inc(p); Inc(i);
  end;
  if (i = 0) or (p^ <> #0) then begin
    if pI <> nil then pI^ := 0;
    Result := 0; Exit;
  end;
  if pI <> nil then pI^ := u32(v);
  Result := 1;
end;

{ ============================================================
  Initialisation
  ============================================================ }

initialization
  { Mirror C semantics: floating-point overflow / underflow / invalid-op /
    divide-by-zero return Inf / NaN rather than raising a signal.  Without
    this, `cast('1e1000' AS REAL)` (libc strtod returns +Inf) trips FPC's
    default exOverflow trap.  C99 strtod is required to return HUGE_VAL on
    overflow and set errno; SQLite expects that contract. }
  SetExceptionMask([exInvalidOp, exDenormalized, exZeroDivide,
                    exOverflow, exUnderflow, exPrecision]);
  InitUpperToLower;
  InitCtypeMap;
  InitGlobalConfig;
  FillChar(sqlite3Stat, SizeOf(sqlite3Stat), 0);
  FillChar(sqlite3Prng, SizeOf(sqlite3Prng), 0);

end.
