# Regression for tester.tcl:1844..1886 and writecrash.test:44..63.
# Run in the disposable directory created by build_test_tcl_tester_min.sh.
set dir [file dirname [info script]]
load [file join $dir .. .. .. bin libpassqlite3tcl.so] Sqlite3
source [file join $dir tester_min.tcl]

db eval {CREATE TABLE t(x); INSERT INTO t VALUES (1)}
do_test writecrash-first {
  set res [crash_on_write -devchar atomic 1 {UPDATE t SET x = 2}]
  string match {1 {child killed:*}} $res
} 1
do_execsql_test writecrash-rollback {SELECT x FROM t; PRAGMA integrity_check} {1 ok}

# Cross the parent's pending byte so differing lock pages cause a failure.
do_test writecrash-complete {
  crash_on_write 1000 {UPDATE t SET x = zeroblob(70000)}
} {0 {}}
db close
sqlite3 db test.db
do_execsql_test writecrash-commit {SELECT length(x) FROM t; PRAGMA integrity_check} {70000 ok}
do_test writecrash-error {
  set res [crash_on_write 1 {UPDATE missing SET x = 2}]
  string match {1 {no such table: missing*}} $res
} 1

# The same exit status during package loading must not trigger a retry.
do_test writecrash-startup {
  set ::env(PAS_TCL_PKG_DIR) [pwd]
  set f [open pkgIndex.tcl {WRONLY CREAT EXCL}]
  puts $f {package ifneeded sqlite3 99.0 {exit 134}}
  close $f
  crash_on_write 1 {SELECT 1}
} {1 {child process exited abnormally}}
finish_test
