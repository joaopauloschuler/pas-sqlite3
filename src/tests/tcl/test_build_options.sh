#!/usr/bin/env bash
# Regression for FPC reusing the wrong sqlite3 layout across incremental
# UNLOCK_NOTIFY builds. Keep the generated libraries and test.db disposable.
set -euo pipefail

src="$(cd "$(dirname "$0")/../.." && pwd)"
# Keep the compiler and EXIT trap pointed at the same path after cd.
if [[ -n ${TMPDIR:-} && $TMPDIR != /* ]]; then
  export TMPDIR="$PWD/$TMPDIR"
fi
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
mkdir -p "$work/src/tests" "$work/bin"
ln -s "$src"/*.{pas,inc} "$work/src/"
ln -s "$src/tests"/{build_tcl_lib*.sh,tcl_build_options.sh,tcl} "$work/src/tests/"
cd "$work/bin"

cat > check.tcl <<'TCL'
lassign $argv library preupdate notify
load [file normalize $library] Sqlite3
source ../src/tests/tcl/tester_min.tcl
db close
sqlite3 db :memory:

do_test options {
  list $sqlite_options(preupdate) $sqlite_options(unlock_notify) $sqlite_options(shared_cache)
} [list $preupdate $notify 0]
do_execsql_test compiled {
  SELECT sqlite_compileoption_used('ENABLE_PREUPDATE_HOOK'),
         sqlite_compileoption_used('ENABLE_UNLOCK_NOTIFY')
} [list $preupdate $notify]

# notify.c:161..172 and tclsqlite.c:883..908,4012..4047. An unblocked
# connection calls back immediately. Cancelling must not fire it again.
set calls {}
if {$notify} {
  do_test callback {
    db unlock_notify {
      lappend calls $sqlite_unlock_notify_arg $sqlite_unlock_notify_argcount
    }
    set calls
  } {0 1}
  do_test cancel {list [db unlock_notify] $calls} {{} {0 1}}
} else {
  do_test omitted {
    list [catch {db unlock_notify {lappend calls unexpected}} msg] $msg $calls
  } {1 {unlock_notify not available in this build} {}}
}
finish_test
TCL

for suffix in '' _memdebug _threadsafe; do
  for preupdate in 0 1; do
    for notify in 0 1 0; do
      echo "build_tcl_lib$suffix PREUPDATE=$preupdate UNLOCK_NOTIFY=$notify"
      PREUPDATE=$preupdate UNLOCK_NOTIFY=$notify \
        "../src/tests/build_tcl_lib$suffix.sh" > build.log 2>&1 || { tail -30 build.log; exit 1; }
      tclsh check.tcl "libpassqlite3tcl${suffix/_/-}.so" "$preupdate" "$notify"
    done
  done
done
