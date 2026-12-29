# Roaring segments that claim more runs than they hold, without R

*What it measures:* whether the DuckDB command-line client, built from upstream's sources with no R involved,
writes the corrupt Roaring segments of [duckdb/duckdb-r#3092](https://github.com/duckdb/duckdb-r/issues/3092),
and what each engine does with a database file that an affected build wrote.
Red is the unchanged engine, green is the same build with
[`patch/0136`](/patch/0136-Initialize-the-last-bit-flags-of-the-Roaring-analyze-and-compress-states.patch) applied.

*When and on what:* 2026-12-29, on GitHub's `ubuntu-24.04` and `windows-2022` runners, x86_64, in
[one run](https://github.com/krlmlr/duckdb-r/actions/runs/52518094877) of four jobs.
The engines are duckdb/duckdb at v2.0.1 (`8d78114e90`), at the tip of its `v2.0-cyanoptera` (`1e6a258410`) and at its `main` (`7598e96c68`),
built with GCC 14 at `-O2`: `g++-14` of Ubuntu on Linux, 14.3.0 of Rtools 4.5 on Windows, where only v2.0.1 was built.
The contrast is the released CLI, v2.0.0 (`d54cbbe3df`) and v2.0.1.
The workflow is [`issue-3092-without-r.yaml`](https://github.com/krlmlr/duckdb-r/blob/a6fe1a1521/.github/workflows/issue-3092-without-r.yaml)
on the branch `claude/issue-3092-without-r`, which never merges.
[`transcript.txt`](transcript.txt) holds the output.

*What it supports:* the patch above and its report to duckdb/duckdb.

## Result

- **Writing** reproduces without R, on Linux and on Windows, and on all three engine commits.
  On Linux the unchanged engine failed in 100 of 100 runs, on Windows in 87 of 100, and with the patch in none of 100 on either.
  So the fault is the engine's, not the glue's.
- **Reading** a file that an affected build wrote fails in v2.0.1, with and without the patch, at the `v2.0-cyanoptera` tip and on `main`.
  The patch stops new corrupt segments and repairs none.
- v2.0.0 reads the file of the writing reproducer correctly.
  It returns wrong data without an error for another shape, below.
- The released v2.0.1 CLI never wrote a corrupt segment, in 50 runs on each platform.

## Writing

[`write.sql`](write.sql) creates the file, and the `CHECKPOINT` writes the corrupt segment without an error:

```sql
-- Writes t.duckdb. x has runs of 250 NULLs, and the first row group starts with 32 of them.
-- The checkpoint copies the table's name and frees the copy just before it analyzes the column. A name of 210 bytes
-- needs a heap block of the size of a RoaringAnalyzeState (216 bytes), so the state gets that block, filled with '0' (0x30).
SET threads = 1;
ATTACH 't.duckdb' AS db (BLOCK_SIZE 16384);
USE db;
CREATE TABLE "000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000" AS
  SELECT CASE WHEN (i + 218) % 500 >= 250 THEN i END AS x FROM range(8192) r(i);
CREATE VIEW t AS SELECT rowid, x FROM "000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000";
CHECKPOINT;
```

[`read.sql`](read.sql) scans it in a new process:

```sql
-- `wrong` compares every value with the expression that wrote it.
SELECT count(*) AS n, count(x) AS non_null,
  count(*) FILTER (x IS DISTINCT FROM CASE WHEN (rowid + 218) % 500 >= 250 THEN rowid END) AS wrong
FROM t;
```

[`update.sql`](update.sql) shows the symptom of the issue, a `CHECKPOINT` that fails:

```sql
-- Gives one NULL a value, so that the checkpoint reads the validity of the column again to rewrite it.
UPDATE "000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000000" SET x = 8000 WHERE rowid = 8000;
CHECKPOINT;
```

```sh
duckdb -csv < write.sql
duckdb -csv -readonly t.duckdb < read.sql
duckdb -csv t.duckdb < update.sql
```

Expected, and what the patched build gives, is `8192,4160,0` from `read.sql` and `Success` from `update.sql`.
The unchanged build gives:

```
Data Corruption Error: Corrupted Roaring segment: invalid run bounds or ordering
FATAL Error: Failed to create checkpoint because of error: Corrupted Roaring segment: invalid run bounds or ordering
```

### The build

On Linux, from a checkout of duckdb/duckdb:

```sh
CC=gcc-14 CXX=g++-14 cmake -G Ninja -S duckdb -B build -DCMAKE_BUILD_TYPE=Release \
  -DCMAKE_CXX_FLAGS=-fno-semantic-interposition -DCXX_EXTRA=-O2 \
  -DBUILD_UNITTESTS=OFF "-DSKIP_EXTENSIONS=json;parquet;jemalloc;icu"
ninja -C build shell    # build/duckdb
patch -d duckdb -p3 < patch/0136-*.patch && ninja -C build shell
```

- `-O2` matters: upstream's `Release` build passes `-O3`, and a CLI built that way did not fail on Linux.
  Under gdb its flag byte held 48 and the container was still counted right
  ([run](https://github.com/krlmlr/duckdb-r/actions/runs/52504976771)).
  The R package is compiled at `-O2`, R's default.
- `-fno-semantic-interposition` matters on Linux only.
  Upstream compiles with `-fPIC`, which keeps `HandleByte()` a call, and the flag lets GCC inline it.
  MinGW builds have no `-fPIC` and need no extra flag.
- On Windows the build also takes `-DDUCKDB_OPTIMIZATION_PROFILE=NONE`.
  Without it, upstream's `-march=haswell` makes the MinGW CLI crash at start, on an aligned AVX store to the stack,
  which has nothing to do with Roaring.

### How deterministic it is

The flag is an uninitialized byte, so the heap decides.
The 210-byte table name is what makes the failure repeatable.
Under gdb the byte then holds 48, and the first container counts 53 runs instead of 5
([run](https://github.com/krlmlr/duckdb-r/actions/runs/52505306052)).
[`run.sh`](run.sh) counts fresh processes, and every variant below had no failure with the patch:

- As above: 100 of 100 failed on Linux, on each of the three engine commits, and 87 of 100 on Windows.
- With a short table name: 0 of 50 on Linux, 1 of 50 on Windows.
- With a short table name and `GLIBC_TUNABLES=glibc.malloc.perturb=207:glibc.malloc.tcache_count=0`,
  which fills allocated memory with 48: 20 of 20, on each of the three commits.
- [`sessions.py`](sessions.py), 60 files with ordinary names and columns written in one process:
  2 of 5 for v2.0.1 on Linux and 2 of 5 on Windows, 0 of 5 at the `v2.0-cyanoptera` tip, 1 of 5 on `main`.

## Reading

[`affected.duckdb.gz`](affected.duckdb.gz) is a file that `write.sql` produced with the unchanged v2.0.1 build on Linux.
It is 7,627 bytes, and 77,824 bytes unpacked with SHA-256 `285747525d224fdc35f5e76ba69e23bae7fd595f64c8d5592270cc894d4ab02b`.
It is kept because two runs of `write.sql` do not give the same bytes.

```sh
gzip -dc affected.duckdb.gz > affected.duckdb
duckdb -csv -readonly affected.duckdb < read.sql
```

- v2.0.0 as released: `8192,4160,0`, the right data, and `update.sql` succeeds.
- v2.0.1 as released: the `Data Corruption Error` above, and the `FATAL Error` from `update.sql`.
- v2.0.1 built here, with and without `patch/0136`: the same two errors.
- `v2.0-cyanoptera` tip and `main`, with and without the patch: the same two errors.
- Any of the three with [`reader-tolerance.patch`](reader-tolerance.patch) on top: `8192,4160,0`, the right data, and `update.sql` succeeds.
  The patch is a sketch of what the question on tolerating such files in [#324](https://github.com/krlmlr/duckdb-r/pull/324) asks about.
  It ends a compressed run container at the last run that the per-segment counts hold.

### A file that v2.0.0 misreads

A container that claims fewer than four runs stores plain start and length pairs, and nothing in it tells the surplus from the real ones.
[`uncompressed-write.sql`](uncompressed-write.sql) writes columns with one run of 32 NULLs per 2048 rows,
and [`uncompressed-read.sql`](uncompressed-read.sql) counts their NULLs, 128 per column.
The unchanged Linux build wrote the file with `glibc.malloc.perturb=252`, so that the flag byte is 3 and three runs are claimed:

- v2.0.0 as released returns 900 NULLs per column, without an error: 772 values per column are lost.
  With a flag byte of 2 it returns 643.
- Every other engine above refuses the file, the one with `reader-tolerance.patch` included.

Here the surplus holds the allocator's fill pattern, so this shows that v2.0.0 can misread such a file, not how often it happens.
It does limit the workaround of the issue: rewriting a file with v2.0.0 can make wrong NULLs permanent.

## Not covered

- MemorySanitizer and valgrind were not run, since the failure is repeatable without them.
- On Windows, the engine's `v2.0-cyanoptera` tip and `main` were not built.
- The misread file was written on Linux only.
