-- NULLs per b column: 128 is right.
SELECT count(*) - count(b1) AS b1, count(*) - count(b3) AS b3, count(*) - count(b5) AS b5, count(*) - count(b7) AS b7 FROM w;
