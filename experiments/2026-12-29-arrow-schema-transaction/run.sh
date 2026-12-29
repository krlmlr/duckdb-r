#!/bin/sh
# Builds arrow-schema.c against one libduckdb and runs it, without R.
# Handbook: /handbook/meta/experiments/README.md
#
# Usage:
#   ./run.sh <directory of duckdb.h> <directory of libduckdb.so> > <label>.txt
#
# The addresses of the engine's stack trace differ in every run,
# so everything from "stack_trace_pointers" on is cut.
set -eu

here=$(cd "$(dirname "$0")" && pwd)
bin=$(mktemp -d)
trap 'rm -rf "$bin"' EXIT

cc -Wall -I"$1" "$here/arrow-schema.c" -L"$2" -lduckdb -Wl,-rpath,"$2" -o "$bin/arrow-schema"
"$bin/arrow-schema" > "$bin/out"
sed 's/,"stack_trace_pointers".*/, .../' "$bin/out"
