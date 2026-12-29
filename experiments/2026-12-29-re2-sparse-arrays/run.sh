#!/usr/bin/env bash
# Run one regular expression under valgrind, without R: in upstream's CLI,
# in the vendored engine and in RE2 alone, with and without its fill.
#
# Usage: experiments/2026-12-29-re2-sparse-arrays/run.sh <workdir>
#
# Needs g++, make, ccache, curl and valgrind. The first run compiles the engine:
# JOBS=2 (the default) keeps that within 16 GB. A workdir is reused.
set -euo pipefail

here=$(cd "$(dirname "$0")" && pwd)
root=$(git -C "$here" rev-parse --show-toplevel)
mkdir -p "$1"
work=$(cd "$1" && pwd)
sql="SELECT regexp_matches('abc', '[a-z]+') AS m"

# The package's tree before the patch, engine v2.0.1, duckdb/duckdb@8d78114e90.
base=88457b6e2c

check() {
  local name=$1 status=0
  shift
  valgrind --track-origins=yes --error-exitcode=1 "$@" > "$work/$name.txt" 2>&1 || status=$?
  echo "$name: exit $status, $(sed -n 's/^==[0-9]*== ERROR SUMMARY: \(.* contexts\).*/\1/p' "$work/$name.txt")"
}

cli() {
  local name=$1 url=$2/duckdb-cli-linux-amd64.tar.gz
  mkdir -p "$work/$name"
  [ -x "$work/$name/duckdb" ] || curl -sSfL "$url" | tar -xz -C "$work/$name"
  "$work/$name/duckdb" -no-init -csv -noheader -c "SELECT library_version, source_id FROM pragma_version()"
  check "$name" "$work/$name/duckdb" -no-init -csv -c "$sql"
}

staging=https://duckdb-staging.duckdb.org
cli cli-v2.0.1 https://github.com/duckdb/duckdb/releases/download/v2.0.1
cli cli-v2.0-cyanoptera "$staging/1e6a258410/v2.0.2-alpha63108/duckdb/duckdb/github_release"
cli cli-main "$staging/963fdefcd1/v2.1.0-alpha63610/duckdb/duckdb/github_release"

if [ ! -d "$work/base" ]; then
  mkdir -p "$work/base"
  git -C "$root" archive "$base" src | tar -x -C "$work/base"
fi
rm -rf "$work/patched"
mkdir -p "$work/patched/src/duckdb/third_party"
cp "$work/base/src/Makevars" "$work/patched/src/"
cp -r "$work/base/src/duckdb/third_party/re2" "$work/patched/src/duckdb/third_party/"
patch -s -p1 -d "$work/patched" \
  < "$root/patch/0137-Initialize-the-sparse-arrays-of-the-RE2-sparse-containers.patch"

program() {
  local name=$1
  shift
  make -s -j "${JOBS:-2}" -f "$here/Makefile" SRC="$work/base/src" OBJ="$work/obj" OUT="$work/$name" "$@"
  check "$name" "$work/$name" "$sql"
}
program engine
program engine-patched RE2SRC="$work/patched/src"
program engine-define RE2FLAGS=-DRE2_ON_VALGRIND

re2_only() {
  local name=$1 re2=$2/src/duckdb/third_party/re2
  shift 2
  g++ -std=c++17 -O1 -g -I"$re2" "$@" -o "$work/$name" "$here/re2_only.cpp" "$re2"/re2/*.cc "$re2"/util/*.cc -lpthread
  check "$name" "$work/$name"
}
re2_only re2 "$work/base"
re2_only re2-patched "$work/patched"
re2_only re2-define "$work/base" -DRE2_ON_VALGRIND
