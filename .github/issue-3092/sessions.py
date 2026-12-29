"""Prints SQL for the CLI: 60 database files, each written by a few inserts and checkpoints and then scanned, in one process.

What the heap holds when a checkpoint starts depends on what ran before, so this needs no table name of a special length.
Usage: python sessions.py | duckdb
"""
import random

random.seed(3092)
sizes = [63, 64, 65, 255, 257, 2047, 2048, 2049, 5000, 60000, 122880, 122881]
for session in range(60):
    print(f"ATTACH 's{session}.duckdb' AS s{session};\nUSE s{session};\nSET threads = {random.randint(1, 4)};")
    print("CREATE TABLE t (id BIGINT, d1 DATE, d2 DATE, b BOOLEAN, s VARCHAR);")
    total = 0
    for _ in range(random.randint(2, 8)):
        n = random.choice(sizes) + random.randint(0, 70)
        run = random.choice([30, 64, 100, 256, 500, 2048])
        p = random.choice([500, 870, 970])
        print(
            f"INSERT INTO t SELECT {total} + i,"
            f" CASE WHEN hash(({total} + i) // {run}, 1) % 1000 >= {p} THEN DATE '2020-01-01' + (i % 999)::INTEGER END,"
            f" CASE WHEN ({total} + i) % {run * 8} >= {run * 8 * p // 1000} THEN DATE '2022-01-01' END,"
            f" CASE WHEN hash(({total} + i) // {run}, 3) % 1000 >= {p} THEN (i % 3 = 0) END,"
            f" CASE WHEN hash(i // 3, 4) % 10 < 3 THEN 'x' || (i % 50) END"
            f" FROM range({n}) r(i);"
        )
        total += n
        if random.random() < 0.6:
            print("CHECKPOINT;")
    print(f"CHECKPOINT;\nSELECT {session} AS session, count(*), count(d1), count(d2), count(b), count(s) FROM t;")
    print(f"USE memory;\nDETACH s{session};")
