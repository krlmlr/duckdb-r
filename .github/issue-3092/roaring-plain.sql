-- Run as: duckdb new.db < roaring-plain.sql
SET threads = 1;
-- One column that fills one Roaring container. The first 32 rows are NULL, the next 32 are not: a mixed first validity word.
CREATE TABLE t AS SELECT CASE WHEN (i + 218) % 500 >= 250 THEN i END AS x FROM range(2048) r(i);
CHECKPOINT;
SELECT count(*) AS n, count(x) AS non_null FROM t;
