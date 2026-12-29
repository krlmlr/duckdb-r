-- `wrong` compares every value with the expression that wrote it.
SELECT count(*) AS n, count(x) AS non_null,
  count(*) FILTER (x IS DISTINCT FROM CASE WHEN (rowid + 218) % 500 >= 250 THEN rowid END) AS wrong
FROM t;
