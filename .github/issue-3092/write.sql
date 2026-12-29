-- Writes t.duckdb: runs of 250 NULLs, and the first row group starts with 32 of them.
SET threads = 1;
ATTACH 't.duckdb' AS db (BLOCK_SIZE 16384);
USE db;
CREATE TABLE t AS SELECT CASE WHEN (i + 218) % 500 >= 250 THEN i END AS x FROM range(40960) r(i);
CHECKPOINT;
