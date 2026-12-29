#!/usr/bin/env bash
# Usage: run.sh <label> <duckdb> <runs> [<keep>]
# Per run, in fresh processes: write.sql creates t.duckdb and checkpoints it, read.sql scans it, update.sql changes one value in a
# copy and checkpoints. FAULT is the Roaring corruption error, OK is exit status 0 (and 0 wrong values), WRONG is a scan that returns
# wrong values, OTHER is anything else. With <keep>, the first file whose scan is not OK is copied there.
# SHORT=1 gives the table a short name, the control. Only the writer runs under the glibc tunables in $TUNABLES.
label="$1"; duckdb="$(realpath "$2")"; here="$(cd "$(dirname "$0")" && pwd)"; runs="$3"; keep="$4"
declare -A n; shown=
work="$(mktemp -d)"; cd "$work" || exit 1
for f in write read update; do if [ -n "$SHORT" ]; then sed 's/"0*"/base/' "$here/$f.sql"; else cat "$here/$f.sql"; fi > $f.sql; done
verdict() { # <phase> <status>
  local v=OTHER
  if grep -q "Corrupted Roaring segment: invalid run bounds or ordering" out; then v=FAULT
  elif [ "$2" = 0 ] && [ "$1" != read ]; then v=OK
  elif [ "$2" = 0 ] && tr -d '\r' < out | grep -q "^8192,4160,0$"; then v=OK
  elif [ "$2" = 0 ] && tr -d '\r' < out | grep -q "^8192,[0-9]*,[0-9]*$"; then v=WRONG
  fi
  n[$1-$v]=$((${n[$1-$v]:-0} + 1))
  case "$shown" in *"$1-$v "*) ;; *) shown="$shown$1-$v "; echo "--- $label: first $1 $v (run $i, exit status $2)"; head -c 700 out ;; esac
  last=$v
}
for ((i = 1; i <= runs; i++)); do
  rm -f ./*.duckdb*
  GLIBC_TUNABLES="$TUNABLES" "$duckdb" -csv < write.sql > out 2>&1; verdict write $?
  cp t.duckdb u.duckdb
  "$duckdb" -csv -readonly t.duckdb < read.sql > out 2>&1; verdict read $?
  if [ -n "$keep" ] && [ "$last" != OK ] && [ ! -e "$keep" ]; then cp t.duckdb "$keep"; fi
  "$duckdb" -csv u.duckdb < update.sql > out 2>&1; verdict update $?
done
line="VERDICT $label, $runs runs:"
for p in write read update; do line="$line $p"; for v in FAULT WRONG OK OTHER; do [ -n "${n[$p-$v]}" ] && line="$line $v ${n[$p-$v]}"; done; line="$line;"; done
echo "$line" | tee -a "${SUMMARY:-/dev/null}"
cd /; rm -rf "$work"
