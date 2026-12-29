# The Arrow schema of a `GEOMETRY` with a CRS, without R

*What it measures:* whether the internal error of [#3095](https://github.com/duckdb/duckdb-r/issues/3095),
"TransactionContext::ActiveTransaction called without active transaction", needs the R package,
or whether a program that uses only the engine's public API gets it too.
[`arrow-schema.c`](arrow-schema.c) exports the Arrow schema of three finished results through the C API:
an untyped `GEOMETRY`, one with a CRS, and the same one inside `BEGIN`.

*When and on what:* 2026-12-29, Linux x86_64, Ubuntu 24.04, gcc 13.3.0, no R and no extension, three engines:

* [`v2.0.1.txt`](v2.0.1.txt): DuckDB 2.0.1, source id `8d78114e90`,
  the `libduckdb.so` that DuckDB publishes in the npm package `@duckdb/node-bindings-linux-x64` 2.0.1-r.2,
  because the release archive on GitHub could not be downloaded in the container.
* [`v2.0-cyanoptera.txt`](v2.0-cyanoptera.txt): the tip of the engine's `v2.0-cyanoptera` on that day, `1e6a258410`, a release build from source.
* [`main.txt`](main.txt): the tip of the engine's `main` on that day, `d727f43fb7`, built from source with `-O0 -DNDEBUG`.

*What it supports:* the paragraph on converting the schema in [`usage/integrations/`](/handbook/usage/integrations/README.md).

## Finding

**The error is the engine's, and the public C API reaches it.**
`duckdb_to_arrow_schema()` returns it for the CRS-typed column of a finished auto-commit query.
The untyped column exports, and so does the CRS-typed one inside an explicit transaction.
On 2.0.1:

```
SELECT 'POINT (1 2)'::GEOMETRY('OGC:CRS84') AS geom
  {"exception_type":"INTERNAL","exception_message":"TransactionContext::ActiveTransaction called without active transaction", ...
```

The branch tip and `main` print the same.
Expected is `ok` for all three.
With `spatial` loaded and `EPSG:4326` in place of `OGC:CRS84`, the type of the report, 2.0.1 prints the same three verdicts.

The entry point's documentation in `duckdb.h` names no transaction as a precondition.
It reads "Transforms a DuckDB Schema into an Arrow Schema", and lists the options, types, names, count and output schema.
The path, read from the source: `duckdb_to_arrow_schema()` calls `ArrowConverter::ToArrowSchema()`, the function the glue calls directly.
For a type with a CRS, that reaches `ArrowGeometry::PopulateSchema()`, `CoordinateReferenceSystem::TryConvert()`
and a lookup in the system catalog, which takes the active transaction and raises the internal error where there is none.
Nothing on that path starts one.

## Why not the command-line client

The CLI cannot show it.
Its shell sources (`tools/shell/`) export no Arrow schema, on `v2.0-cyanoptera` as on `main`,
and an extension that writes Arrow from SQL does so inside the transaction of its query.
In the 2.0.1 client, with the community extension `nanoarrow` (`e390b9b4f8`), this succeeds and the file carries the CRS:

```sql
INSTALL nanoarrow FROM community;
LOAD nanoarrow;
COPY (SELECT 'POINT (1 2)'::GEOMETRY('OGC:CRS84') AS geom) TO 'geom.arrows' (FORMAT arrows);
```

## Replicating

[`run.sh`](run.sh) builds the program against a directory holding `duckdb.h` and one holding `libduckdb.so`, and runs it:

```sh
curl -sSf -O https://raw.githubusercontent.com/duckdb/duckdb/v2.0.1/src/include/duckdb.h
npm pack @duckdb/node-bindings-linux-x64@2.0.1-r.2
tar xzf duckdb-node-bindings-linux-x64-2.0.1-r.2.tgz
experiments/2026-12-29-arrow-schema-transaction/run.sh "$PWD" "$PWD/package"
```

The two built from source are checkouts of duckdb/duckdb at the source ids above, configured and built with

```sh
cmake -S duckdb -B build -DCMAKE_BUILD_TYPE=Release -DBUILD_SHELL=0 -DBUILD_UNITTESTS=0 -DENABLE_EXTENSION_AUTOLOADING=0
cmake --build build --target duckdb
experiments/2026-12-29-arrow-schema-transaction/run.sh "$PWD/duckdb/src/include" "$PWD/build/src"
```

with `-DCMAKE_CXX_FLAGS_RELEASE="-O0 -DNDEBUG" -DCMAKE_C_FLAGS_RELEASE="-O0 -DNDEBUG"` added for `main` to save build time.
The run on `v2.0-cyanoptera` was configured with `-DOVERRIDE_GIT_DESCRIBE=v2.0.1-0-g1e6a258410` too, since its checkout was shallow.
