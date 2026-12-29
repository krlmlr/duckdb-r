# The engine

The DuckDB engine embedded in `src/duckdb/`:
which commit is embedded, how that version reaches R,
and how this build differs from a stock one.
The engine itself — SQL dialect, storage, execution, tuning —
is documented at [duckdb.org/docs](https://duckdb.org/docs/)
and not repeated here;
how the copy is kept current is
[`operations/vendoring/`](/handbook/operations/vendoring/README.md).

**Identity.**
Two identifiers travel with the copy,
both defined in the vendored `pragma_version.cpp`:
`DUCKDB_VERSION` (the release string) and `DUCKDB_SOURCE_ID`
(the abbreviated upstream commit).
`PRAGMA version` returns both;
the source id is what the fast path's commit-match guard checks
([`build/fast-paths/`](/handbook/build/fast-paths/README.md)).
At vendor time `rconfigure.py` writes the version into
[`R/version.R`](/R/version.R),
which is what `dbGetInfo()` reports without opening a database.
The source id is ten characters, and it is ten because the vendor
scripts pin `core.abbrev` in the upstream clone they work from:
upstream derives it from `git describe`, whose default abbreviation
grows with the number of objects in the repository it runs in,
so without the pin the same upstream commit vendored from two clones
produced two different trees.
Ten is DuckDB's own length in the built library,
which is what the commit-match guard compares against.
Branches carry eleven-character ids from before the pin;
they are rewritten by the next vendor commit that touches them.
The *package* version is a different number, owned by
[`operations/releases/versioning/`](/handbook/operations/releases/versioning/README.md).

**How this build differs from stock.**
The authoritative flag lists are the committed
[`src/Makevars`](/src/Makevars) and
[`src/Makevars.win`](/src/Makevars.win),
both generated from [`src/Makevars.in`](/src/Makevars.in),
which is where a flag change goes.
The load-bearing ones:

* `-DDUCKDB_DISABLE_PRINT` — the engine cannot write to the console
  behind R's back.
* The linked extension set, which [`usage/extensions/`](/handbook/usage/extensions/README.md) explains for a reader loading an extension.
* `-DDUCKDB_PLATFORM_RTOOLS=1` — Windows only;
  the `_mingw` platform string extension downloads key on.
* `-DDUCKDB_RSTRTMGR` — Windows restart-manager support,
  set by `configure.win` and off on R < 4.2, which ships no `librstrtmgr.a`.
* `-DBROTLI_ENCODER_CLEANUP_ON_OOM` — an R package must not `exit()`.

The vendored RE2 initializes the sparse arrays of its `SparseArray` and `SparseSet` without a build flag,
by [`patch/0137`](/patch/0137-Initialize-the-sparse-arrays-of-the-RE2-sparse-containers.patch).
Unpatched, RE2 fills them only where the build defines `RE2_ON_VALGRIND`, which `src/Makevars` does not,
and otherwise reads them uninitialized, by design.
Valgrind's memcheck then reported those reads for every regular expression a query compiled or ran,
in this package and in every package that tests with it under valgrind
([#3098](https://github.com/duckdb/duckdb-r/issues/3098)).
Upstream's CMake build defines `RE2_ON_VALGRIND`, so upstream's own binaries never showed them
([`2026-12-29-re2-sparse-arrays/`](/experiments/2026-12-29-re2-sparse-arrays/)).
A build for MemorySanitizer is the exception: it keeps its own branch, which unpoisons the arrays and does not fill them.
The fill is one linear pass each time a container is allocated or grown,
which happens when a regular expression is compiled, and also for each NFA search and each DFA RE2 builds.
A build that links a prebuilt `libduckdb` ([`fast-paths/`](/handbook/build/fast-paths/README.md))
gets the RE2 that library was built with.

jemalloc is not vendored at all:
[`scripts/rconfigure.py`](/scripts/rconfigure.py) drops its tree and says why,
and enabling it is open
([#2365](https://github.com/duckdb/duckdb-r/issues/2365)).
Compiler warnings from the vendored tree are noise the shipped
build does not silence
([#1829](https://github.com/duckdb/duckdb-r/issues/1829));
the no-suppression policy is
[`glue/conventions/`](/handbook/architecture/glue/conventions/README.md)'s.
