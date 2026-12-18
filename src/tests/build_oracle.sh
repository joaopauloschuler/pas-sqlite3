#!/usr/bin/env bash
# Build the C library used by csqlite3.pas. The sibling SQLite tree is read-only.
set -euo pipefail
export LC_ALL=C

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
ROOT_DIR="$(cd "$SCRIPT_DIR/../.." && pwd)"
SQLITE_DIR="$ROOT_DIR/../sqlite3"
BIN_DIR="$ROOT_DIR/bin"
LIB="$BIN_DIR/libsqlite3.so"
STAMP="$BIN_DIR/libsqlite3.stamp"

if [[ ! -x "$SQLITE_DIR/configure" || ! -f "$SQLITE_DIR/src/sqliteInt.h" ]]; then
  echo "Expected the upstream SQLite split source tree at $SQLITE_DIR" >&2
  exit 1
fi
mkdir -p "$BIN_DIR"

# A release number alone misses local edits. Hash the recipe (including its
# flags), compiler, upstream build inputs and split sources. Exclude generated
# files at the top level, which may belong to a different SQLite build.
inputs=$(
  cd "$SQLITE_DIR" &&
  find -L VERSION manifest* configure auto.def Makefile.in main.mk autosetup tool src ext \
    -type f -print0 | sort -z | xargs -0 sha256sum | sha256sum
)
recipe=$(sha256sum "$SCRIPT_DIR/build_oracle.sh" "$(command -v gcc)")
key=$(printf '%s\n' "$recipe" "$inputs" | sha256sum)

if [[ -f "$LIB" && ! -L "$LIB" && -f "$STAMP" && ! -L "$STAMP" ]] &&
   [[ "$(<"$STAMP")" == "$key"$'\n'"$(sha256sum < "$LIB")" ]]; then
  echo "Reusing verified split-source SQLite library at $LIB"
else
  echo "Building split-source SQLite library from $SQLITE_DIR ..."
  work=$(mktemp -d "$BIN_DIR/sqlite3-build.XXXXXXXX")
  trap 'rm -rf -- "$work"' EXIT
  cd "$work"

  # Do not let ambient CPPFLAGS, OPTS or MAKEFLAGS change the oracle profile.
  # Upstream main.mk builds sqlite3.c for 'all' even with amalgamation off.
  # Undo configure's -DNDEBUG before sqlite3.h checks the debug mutex
  # declarations. --enable-debug would also change the oracle feature set.
  clean_env=(env -i "PATH=$PATH" LC_ALL=C CC=gcc CC_FOR_BUILD=gcc)
  "${clean_env[@]}" "$SQLITE_DIR/configure" --enable-shared --disable-amalgamation \
    CFLAGS="-O2 -fPIC -UNDEBUG -DSQLITE_DEBUG -DSQLITE_ENABLE_EXPLAIN_COMMENTS -DSQLITE_ENABLE_API_ARMOR"
  "${clean_env[@]}" make libsqlite3.so
  if [[ ! -f vdbe.o || -e sqlite3.c || -e sqlite3.o ]]; then
    echo "Expected a split-source SQLite build" >&2
    exit 1
  fi

  # Publish only a completed build. Never follow a stale link into ../sqlite3.
  printf '%s\n' "$key" > libsqlite3.stamp
  sha256sum < libsqlite3.so >> libsqlite3.stamp
  mv -fT libsqlite3.so "$LIB"
  mv -fT libsqlite3.stamp "$STAMP"
fi

# FPC can link against either name, depending on the system library's SONAME.
# Repair both even on cache hits so LD_LIBRARY_PATH=src always selects our build.
for name in libsqlite3.so libsqlite3.so.0; do
  ln -sfnT ../bin/libsqlite3.so "$ROOT_DIR/src/$name"
done
