SELECT count(*) AS n, count(x) AS non_null, count(*) FILTER (x IS DISTINCT FROM CASE WHEN (i + 218) % 500 >= 250 THEN i END) AS wrong FROM t;
