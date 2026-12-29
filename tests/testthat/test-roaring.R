test_that("row groups that start with a NULL run survive a checkpoint (#3092)", {
  # The first container of a column whose first row is NULL was written with
  # more runs than it holds wherever the analyze state started from a nonzero
  # heap byte, as in Windows builds, and duckdb 2.0.1 refuses to read those.
  # Many columns and row groups, to sample many heap positions.
  path <- withr::local_tempfile(fileext = ".duckdb")
  period <- 40 + seq_len(24)
  cols <- sprintf(
    "CASE WHEN i %% %d >= %d THEN i END AS c%d",
    period,
    period - 3L,
    seq_along(period)
  )
  flags <- sprintf(
    "(i %% %d >= %d) AS b%d",
    period,
    period - 3L,
    seq_along(period)
  )
  n <- 500000
  rows <- seq_len(n) - 1
  expected <- vapply(period, function(p) sum(rows %% p >= p - 3), 0)

  con <- dbConnect(duckdb(), path)
  withr::defer(dbDisconnect(con, shutdown = TRUE))
  dbExecute(
    con,
    sprintf(
      "CREATE TABLE t AS SELECT %s, %s FROM range(%d) r(i)",
      paste(cols, collapse = ", "),
      paste(flags, collapse = ", "),
      n
    )
  )
  dbExecute(con, "CHECKPOINT")
  dbDisconnect(con, shutdown = TRUE)

  con <- dbConnect(duckdb(), path, read_only = TRUE)
  non_null <- dbGetQuery(con, "SELECT count(COLUMNS('^c')) FROM t")
  true <- dbGetQuery(con, "SELECT count_if(COLUMNS('^b')) FROM t")
  expect_equal(unname(unlist(non_null)), expected)
  expect_equal(unname(unlist(true)), expected)

  roaring <- dbGetQuery(
    con,
    "SELECT count(*) AS n FROM pragma_storage_info('t') WHERE compression = 'Roaring'"
  )
  expect_gt(roaring$n, 0)
})
