#!/usr/bin/env bash
# Compare unfiltered batch output and both directions of file interchange.
set -euo pipefail
export LC_ALL=C
unset CDPATH

usage() {
    cat <<'HELP'
Usage: verify-cli-demo.sh [--keep]

Run cli-demo.sql on stdin with -batch -noinit in two new directories.
Set SQLITE3_C and SQLITE3_PASCAL to override ../sqlite3/sqlite3 and
bin/passqlite3. Override paths are relative to the caller or absolute.
--keep retains the databases and logs even on success.

Each batch must exit 1 for the deliberate CHECK violation. Both read-only
cross-checks must exit 0 and leave the databases unchanged. The verifier
exits 0 only if all checks pass.

For interactive comparison, start each shell with -noinit :memory: in
its own empty directory. Enter cli-demo.sql one line per prompt, including
blank lines, so both shells report the same error line. Finish with .quit.
HELP
}

if (( $# > 1 )); then
    usage >&2
    exit 2
fi
case ${1:-} in
    '') keep=0 ;;
    --keep) keep=1 ;;
    --help|-h) usage; exit 0 ;;
    *) usage >&2; exit 2 ;;
esac

demo=$(dirname -- "$(realpath -- "$0")")
root=$(dirname -- "$demo")
sql=$demo/cli-demo.sql
c=$(realpath -e -- "${SQLITE3_C:-$root/../sqlite3/sqlite3}")
pascal=$(realpath -e -- "${SQLITE3_PASCAL:-$root/bin/passqlite3}")
for exe in "$c" "$pascal"; do
    if [[ ! -f $exe || ! -x $exe ]]; then
        printf 'Expected an executable shell at %s\n' "$exe" >&2
        exit 2
    fi
done
if [[ $c -ef $pascal ]]; then
    echo 'Choose distinct C and Pascal shells.' >&2
    exit 2
fi
printf 'C       %s\nPascal  %s\n' "$c" "$pascal"

work=$(mktemp -d -- "${TMPDIR:-/tmp}/cli-demo.XXXXXXXX")
work=$(realpath -- "$work")
cleanup() {
    if (( $? != 0 || keep )); then
        printf 'Databases and logs kept in %s\n' "$work" >&2
    else
        rm -rf -- "$work"
    fi
}
trap cleanup EXIT
mkdir "$work/c" "$work/pascal"
cd "$work"

# Still check both files and cross-reads if the shells disagree on display.
failed=0
fail() {
    printf 'FAIL  %s\n' "$*" >&2
    failed=1
}

run_cli() {
    local log=$1 exe=$2 expected=$3 input=$4 status=0
    shift 4
    (cd "${log%/*}" && "$exe" -batch -noinit "$@") \
        <"$input" >"$log.stdout" 2>"$log.stderr" || status=$?
    printf '%d\n' "$status" >"$log.status"
    printf '%-25s exit %d (expected %d)\n' "$log" "$status" "$expected"
    if (( status != expected )); then
        fail "$log exit status"
    fi
}

compare() {
    diff -u -- "$1" "$2" || fail "$1 vs $2"
}

# Pin the complete SQLite 3.53.0 C transcript as well as comparing the
# two live runs. Matching empty, partial or otherwise wrong runs must fail.
cat >expected.stdout <<'OUTPUT'
1. The Night Shelf opens
 name
-------
authors
books
sales
CREATE TABLE authors(
  id INTEGER PRIMARY KEY,
  name TEXT NOT NULL UNIQUE
);
CREATE TABLE books(
  id INTEGER PRIMARY KEY,
  title TEXT NOT NULL,
  author INTEGER NOT NULL REFERENCES authors(id),
  usd INTEGER NOT NULL CHECK(usd > 0)
);
CREATE TABLE sales(
  id INTEGER PRIMARY KEY,
  book INTEGER NOT NULL REFERENCES books(id),
  qty INTEGER NOT NULL CHECK(qty > 0)
);
2. Two picks under $15
  title     usd
----------  ---
Tiny Moons    9
North Star   12
3. Revenue by author
  name    revenue
--------  -------
Ivo Sol        78
Eva Vale       72
4. Bestsellers by copies sold
pos    title     copies
---  ----------  ------
  1  Tiny Moons       4
  2  North Star       3
  2  Red Comet        3
  4  Blue Hour        2
5. Promote the unsold title online
              ad
-------------------------------
{"title":"Last Orbit","usd":20}
6. Price lookup before and after indexing
QUERY PLAN
`--SCAN books
QUERY PLAN
`--SEARCH books USING INDEX by_price (usd<?)
7. First sale for Last Orbit
id  book  qty
--  ----  ---
 6     5   99
id  book  qty
--  ----  ---
 6     5    1
8. Undo an accidental deletion
receipts
--------
       0
receipts
--------
       6
9. Reject zero copies, then retry
id  book  qty
--  ----  ---
 6     5    1
 7     5    2
10. Reopen for the closing totals
receipts  copies  revenue
--------  ------  -------
       7      15      210
integrity_check
---------------
ok
OUTPUT
line=$(awk '/^INSERT INTO sales VALUES [(]7,5,0[)];$/ {print NR}' "$sql")
printf 'Error near line %s: CHECK constraint failed: qty > 0\n' "$line" >expected.stderr

run_cli c/demo "$c" 1 "$sql"
run_cli pascal/demo "$pascal" 1 "$sql"
for stream in stdout stderr; do
    compare "expected.$stream" "c/demo.$stream"
    compare "c/demo.$stream" "pascal/demo.$stream"
done

echo 'Comparing entire database files'
if [[ ! -s c/bookshop.db || ! -s pascal/bookshop.db || c/bookshop.db -ef pascal/bookshop.db ]]; then
    fail 'Expected two distinct, nonempty databases'
elif cmp c/bookshop.db pascal/bookshop.db; then
    cp c/bookshop.db before-read.db
else
    fail 'Database bytes differ'
fi

# Verify every row, the price index, totals and both integrity checks.
cat >read.sql <<'SQL'
.mode list
.headers off
SELECT type, name, tbl_name FROM sqlite_schema ORDER BY name;
PRAGMA index_info(by_price);
SELECT * FROM authors ORDER BY id;
SELECT * FROM books ORDER BY id;
SELECT * FROM sales ORDER BY id;
SELECT count(*), sum(qty), sum(qty * usd)
FROM sales s JOIN books b ON b.id = s.book;
PRAGMA foreign_key_check;
PRAGMA integrity_check;
SQL

cat >expected.rows <<'ROWS'
table|authors|authors
table|books|books
index|by_price|books
table|sales|sales
index|sqlite_autoindex_authors_1|authors
0|3|usd
1|Eva Vale
2|Ivo Sol
3|Mia Ray
1|North Star|1|12
2|Blue Hour|1|18
3|Tiny Moons|2|9
4|Red Comet|2|14
5|Last Orbit|3|20
1|1|2
2|3|4
3|1|1
4|2|2
5|4|3
6|5|1
7|5|2
7|15|210
ok
ROWS

# Neither reader should find its own identical bookshop.db if it drops
# the directory from the other shell's database path.
mkdir c-reader pascal-reader
run_cli c-reader/read-pascal "$c" 0 read.sql -readonly "$work/pascal/bookshop.db"
run_cli pascal-reader/read-c "$pascal" 0 read.sql -readonly "$work/c/bookshop.db"
for log in c-reader/read-pascal pascal-reader/read-c; do
    compare /dev/null "$log.stderr"
    compare expected.rows "$log.stdout"
done
if [[ -f before-read.db ]]; then
    for db in c/bookshop.db pascal/bookshop.db; do
        cmp before-read.db "$db" || fail "$db changed during read-only checks"
    done
fi

if (( failed )); then
    exit 1
fi
echo 'PASS  CLI output, diagnostics, database bytes and cross-reads match.'
echo '      7 receipts, 15 copies, $210 revenue. Integrity checks passed.'
