-- Writes t.duckdb. NULL runs of 250 rows, 32 NULLs first: the first validity word is mixed and starts with a NULL.
SET threads = 1;
ATTACH 't.duckdb' AS db (BLOCK_SIZE 16384);
USE db;
CREATE TABLE t AS SELECT i, CASE WHEN (i + 218) % 500 >= 250 THEN i END AS x FROM range(40960) r(i);
CHECKPOINT;
