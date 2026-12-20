# Sourced by the three Tcl library recipes with the profile name as $1.
# Both opt-ins change the sqlite3 record in passqlite3util.pas. Keep FPC
# units per layout and profile, away from the old mixed tcl-*-units caches.
UNIT_DIR="$BIN_DIR/tcl-units-$1"
TCL_FEATURE_FLAGS=()
if [ "${PREUPDATE:-0}" = "1" ]; then
  TCL_FEATURE_FLAGS+=(-dSQLITE_ENABLE_PREUPDATE_HOOK)
  UNIT_DIR+="-preupdate"
fi
if [ "${UNLOCK_NOTIFY:-0}" = "1" ]; then
  TCL_FEATURE_FLAGS+=(-dSQLITE_ENABLE_UNLOCK_NOTIFY)
  UNIT_DIR+="-unlock-notify"
fi
mkdir -p "$UNIT_DIR"
