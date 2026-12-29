test_that("Roaring segments written across appends and checkpoints read back (#3092)", {
  # The analyze state of the Roaring writer started from an indeterminate
  # flag. Where the compiler inlines its use (seen with GCC 14 without
  # position-independent code, as in the Windows build), the first container
  # of a column that begins with a mixed validity word could be written with
  # more runs than it holds, and duckdb 2.0.1 refuses to read such a
  # container, also in the checkpoint of the same session.
  #
  # This replays the sessions of appends, deletes and checkpoints that hit the
  # error with the released Windows binary of 2.0.1. It is a probe, not a
  # proof: whether unfixed code fails depends on what the heap holds, and
  # `threads` and `preserve_insertion_order` leave the layout of the row
  # groups to the scheduler despite the seed. A pass says nothing about builds
  # with position-independent code or GCC 13, which never failed.
  withr::local_seed(3092)
  path <- withr::local_tempfile(fileext = ".duckdb")
  query <- "SELECT count(*) n, count(d1) a, count(d2) b, count(d3) c, count(b) d, bit_xor(hash(id, d1, d2, d3, b)) h FROM t"
  sizes <- c(
    1,
    63,
    64,
    65,
    255,
    257,
    2047,
    2048,
    2049,
    5000,
    60000,
    122880,
    122881,
    300000
  )

  for (session in 1:25) {
    unlink(c(path, paste0(path, ".wal")))
    # Each connection lives in a scope of its own, which closes it, and with it
    # the file, also when a statement throws.
    expected <- local({
      con <- dbConnect(duckdb(), path)
      withr::defer(dbDisconnect(con, shutdown = TRUE))
      dbExecute(con, sprintf("SET threads = %d", sample(1:4, 1)))
      if (runif(1) < 0.5) {
        dbExecute(con, "SET preserve_insertion_order = false")
      }
      dbExecute(
        con,
        "CREATE TABLE t (id BIGINT, d1 DATE, d2 DATE, d3 DATE, b BOOLEAN, s VARCHAR)"
      )
      total <- 0
      for (append in seq_len(sample(2:12, 1))) {
        n <- sample(sizes, 1) + sample(0:70, 1)
        run <- sample(c(2, 7, 30, 64, 100, 256, 500, 2048, 5000), 1)
        p <- sample(c(0.5, 0.87, 0.97, 0.995), 1)
        dbExecute(
          con,
          sprintf(
            "INSERT INTO t SELECT %d + i,
               CASE WHEN hash((%d + i) // %d, 1) %% 1000 >= %d THEN DATE '2020-01-01' + (i %% 999)::INTEGER END,
               CASE WHEN hash((%d + i) // %d, 2) %% 1000 >= %d THEN DATE '2021-01-01' END,
               CASE WHEN (%d + i) %% %d >= %d THEN DATE '2022-01-01' END,
               CASE WHEN hash((%d + i) // %d, 3) %% 1000 >= %d THEN (i %% 3 = 0) END,
               CASE WHEN hash(i // 3, 4) %% 10 < 3 THEN 'x' || (i %% 50) END
             FROM range(%d) r(i)",
            total,
            total,
            run,
            round(1000 * p),
            total,
            max(1, run %/% 3),
            round(1000 * p),
            total,
            run * 8,
            round(run * 8 * p),
            total,
            run,
            round(1000 * p),
            n
          )
        )
        total <- total + n
        if (runif(1) < 0.6) {
          dbExecute(con, "CHECKPOINT")
        }
        if (runif(1) < 0.15) {
          dbExecute(
            con,
            sprintf("DELETE FROM t WHERE id %% %d = 0", sample(3:50, 1))
          )
        }
      }
      expected <- dbGetQuery(con, query)
      dbExecute(con, "CHECKPOINT")
      expected
    })

    actual <- local({
      con <- dbConnect(duckdb(), path, read_only = TRUE)
      withr::defer(dbDisconnect(con, shutdown = TRUE))
      dbGetQuery(con, query)
    })
    expect_identical(actual, expected)
  }
})
