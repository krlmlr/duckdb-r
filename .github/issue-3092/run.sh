#!/usr/bin/env bash
# Usage: run.sh <label> <duckdb> <sql file> <runs>
# Feeds the SQL file to a fresh CLI process on a fresh database file, <runs> times, and counts the verdicts:
# FAULT is the Roaring corruption error, OK is exit status 0 with the expected counts, OTHER is anything else.
label="$1"; duckdb="$2"; sql="$3"; runs="$4"
fault=0; ok=0; other=0; shown=
work="$(mktemp -d)"
for ((i = 1; i <= runs; i++)); do
  rm -f "$work"/t.db*
  "$duckdb" -csv "$work/t.db" < "$sql" > "$work/out" 2>&1; status=$?
  if grep -q "Corrupted Roaring segment: invalid run bounds or ordering" "$work/out"; then
    verdict=FAULT; fault=$((fault + 1))
  elif [ $status = 0 ] && tr -d '\r' < "$work/out" | grep -qx "2048,1016"; then
    verdict=OK; ok=$((ok + 1))
  else
    verdict=OTHER; other=$((other + 1))
  fi
  case "$shown" in *"$verdict"*) ;; *) shown="$shown $verdict"; echo "--- first $verdict (run $i, exit status $status)"; head -c 1500 "$work/out" ;; esac
done
rm -rf "$work"
echo "VERDICT $label: FAULT $fault, OK $ok, OTHER $other of $runs runs" | tee -a "${SUMMARY:-/dev/null}"
