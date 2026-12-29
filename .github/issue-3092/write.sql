-- Writes t.duckdb. x has runs of 250 NULLs and starts with 32 of them.
SET threads = 1;
ATTACH 't.duckdb' AS db (BLOCK_SIZE 16384);
USE db;
CREATE TABLE t AS SELECT i, CASE WHEN (i + 218) % 500 >= 250 THEN i END AS x FROM range(40) r(i);
CHECKPOINT;
INSERT INTO t SELECT i, CASE WHEN (i + 218) % 500 >= 250 THEN i END AS x FROM range(40, 40960) r(i);
CHECKPOINT;
