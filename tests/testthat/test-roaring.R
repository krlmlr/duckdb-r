test_that("Roaring segments written across appends and checkpoints read back (#3092)", {
  # The first container of a column whose first row is NULL (or FALSE) was
  # written with more runs than it holds wherever the analyze state started
  # from a nonzero heap byte, as in Windows builds, and duckdb 2.0.1 refuses
  # to read such a container.
  # What the heap holds depends on what ran before, hence the repeated
  # sessions of appends and checkpoints with NULL runs of varying shape.
  path <- withr::local_tempfile(fileext = ".duckdb")
  query <- "SELECT count(*) AS n, count(d1) AS d1, count(d2) AS d2, count(b) AS b, count_if(b) AS t FROM t"
  sizes <- c(1, 65, 257, 2049, 5000, 60000, 122881)
  runs <- c(2, 7, 30, 64, 100, 256, 500, 2048, 5000)
  shares <- c(500, 870, 970, 995)

  step <- 0
  for (session in 1:30) {
    unlink(c(path, paste0(path, ".wal")))
    con <- dbConnect(duckdb(), path)
    dbExecute(con, sprintf("SET threads = %d", 1 + session %% 4))
    dbExecute(
      con,
      "CREATE TABLE t (id BIGINT, d1 DATE, d2 DATE, b BOOLEAN, s VARCHAR)"
    )
    total <- 0
    for (append in 1:4) {
      step <- step + 1
      n <- sizes[[1 + step %% length(sizes)]] + step %% 71
      run <- runs[[1 + (step * 5) %% length(runs)]]
      share <- shares[[1 + (step * 3) %% length(shares)]]
      dbExecute(
        con,
        sprintf(
          "INSERT INTO t SELECT %1$d + i,
             CASE WHEN hash((%1$d + i) // %2$d, 1) %% 1000 >= %3$d THEN DATE '2020-01-01' + (i %% 999)::INTEGER END,
             CASE WHEN (%1$d + i) %% %4$d >= %5$d THEN DATE '2022-01-01' END,
             CASE WHEN hash((%1$d + i) // %2$d, 3) %% 1000 >= %3$d THEN (i %% 3 = 0) END,
             CASE WHEN hash(i // 3, 4) %% 10 < 3 THEN 'x' || (i %% 50) END
           FROM range(%6$d) r(i)",
          total,
          run,
          share,
          run * 8,
          round(run * 8 * share / 1000),
          n
        )
      )
      total <- total + n
      if (append %% 2 == 0) {
        dbExecute(con, "CHECKPOINT")
      }
    }
    expected <- dbGetQuery(con, query)
    dbExecute(con, "CHECKPOINT")
    dbDisconnect(con, shutdown = TRUE)

    con <- dbConnect(duckdb(), path, read_only = TRUE)
    actual <- dbGetQuery(con, query)
    dbDisconnect(con, shutdown = TRUE)
    expect_identical(actual, expected)
    expect_equal(actual$n, total)
  }
})
