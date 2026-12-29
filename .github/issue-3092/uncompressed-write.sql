-- Writes w.duckdb. The a columns have three runs of 100 NULLs per 2048 rows, the b columns one run of 32 at the start.
SET threads = 1;
ATTACH 'w.duckdb' AS db (BLOCK_SIZE 16384);
USE db;
CREATE TABLE w AS SELECT CASE WHEN i % 2048 % 500 < 200 OR i % 2048 % 500 >= 300 OR i % 2048 >= 1500 THEN 1 END AS a0, CASE WHEN i % 2048 >= 32 THEN 1 END AS b1, CASE WHEN i % 2048 % 500 < 200 OR i % 2048 % 500 >= 300 OR i % 2048 >= 1500 THEN 1 END AS a2, CASE WHEN i % 2048 >= 32 THEN 1 END AS b3, CASE WHEN i % 2048 % 500 < 200 OR i % 2048 % 500 >= 300 OR i % 2048 >= 1500 THEN 1 END AS a4, CASE WHEN i % 2048 >= 32 THEN 1 END AS b5, CASE WHEN i % 2048 % 500 < 200 OR i % 2048 % 500 >= 300 OR i % 2048 >= 1500 THEN 1 END AS a6, CASE WHEN i % 2048 >= 32 THEN 1 END AS b7 FROM range(8192) r(i);
CHECKPOINT;
