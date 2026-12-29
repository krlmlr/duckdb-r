test_that("Data frame scan is off by default", {
  con <- local_con()

  x <- data.frame(a = 1)
  expect_error(dbGetQuery(con, "FROM x"))
})

test_that("Can scan data frames as tables with dbGetQuery()", {
  con <- local_con(drv = duckdb(environment_scan = TRUE))

  x <- data.frame(a = 1)
  expect_equal(dbGetQuery(con, "FROM x"), x)
  expect_error(dbGetQuery(con, "FROM y"))
})

test_that("Can scan data frames as tables with dbSendQuery()", {
  con <- local_con(drv = duckdb(environment_scan = TRUE))

  x <- data.frame(a = 1)
  res <- dbSendQuery(con, "FROM x")
  withr::defer(dbClearResult(res))
  expect_equal(dbFetch(res), x)
})

test_that("Data frame scan fetches from the correct environment", {
  con <- local_con(drv = duckdb(environment_scan = TRUE))

  x <- data.frame(a = 1)

  fun <- function() {
    x <- data.frame(a = 2)
    dbGetQuery(con, "FROM x")
  }

  expect_equal(fun(), data.frame(a = 2))
  expect_equal(dbGetQuery(con, "FROM x"), x)
})

test_that("Views scan data frames from the query's calling environment", {
  con <- local_con(drv = duckdb(environment_scan = TRUE))

  x <- data.frame(a = 2L)
  dbExecute(con, "CREATE VIEW v AS SELECT * FROM x")
  expect_equal(dbGetQuery(con, "FROM v"), x)

  x <- data.frame(a = 7L)
  expect_equal(dbGetQuery(con, "FROM v"), x)

  query <- function() {
    x <- data.frame(a = 11L)
    dbGetQuery(con, "FROM v")
  }
  expect_equal(query(), data.frame(a = 11L))
  expect_equal(dbGetQuery(con, "FROM v"), x)

  dbExecute(con, "CREATE TABLE x AS SELECT 13::INTEGER AS a")
  expect_equal(dbGetQuery(con, "FROM v"), data.frame(a = 13L))
})

test_that("Binding a view query retains its preparation environment", {
  con <- local_con(drv = duckdb(environment_scan = TRUE))

  x <- data.frame(a = 2L)
  dbExecute(con, "CREATE VIEW v AS SELECT * FROM x")
  res <- local({
    x <- data.frame(a = 7L)
    dbSendQuery(con, "SELECT a + ?::INTEGER AS a FROM v")
  })
  withr::defer(dbClearResult(res))
  gc()

  dbBind(res, list(1L))
  expect_equal(dbFetch(res), data.frame(a = 8L))
  dbBind(res, list(2L))
  expect_equal(dbFetch(res), data.frame(a = 9L))
})

test_that("Binding stops if an environment scan clears the result", {
  con <- local_con(drv = duckdb(environment_scan = TRUE))
  x <- data.frame(a = 2L)
  dbExecute(con, "CREATE VIEW v AS SELECT * FROM x")
  res <- dbSendQuery(con, "SELECT a + ?::INTEGER AS a FROM v")
  withr::defer(if (dbIsValid(res)) dbClearResult(res))

  delayedAssign("x", {
    dbClearResult(res)
    data.frame(a = 7L)
  })

  expect_error(dbBind(res, list(c(1L, 2L))), "Invalid statement")
  expect_false(dbIsValid(res))
})

test_that("A result does not keep its calling environment alive after collection", {
  con <- local_con(drv = duckdb(environment_scan = TRUE))
  finalized <- FALSE
  mark_finalized <- function(e) finalized <<- TRUE

  local({
    x <- data.frame(a = 1L)
    res <- dbSendQuery(con, "FROM x")
    reg.finalizer(environment(), mark_finalized)
    invisible(NULL)
  })
  gc()
  gc()

  expect_true(finalized)
})

test_that("Clearing a result releases its preparation environment", {
  con <- local_con(drv = duckdb(environment_scan = TRUE))
  finalized <- FALSE
  mark_finalized <- function(e) finalized <<- TRUE

  res <- local({
    x <- data.frame(a = 1L)
    reg.finalizer(environment(), mark_finalized)
    dbSendQuery(con, "SELECT a + ?::INTEGER AS a FROM x")
  })
  gc()
  expect_false(finalized)

  dbClearResult(res)
  gc()
  gc()
  expect_true(finalized)
})

test_that("A view over a data frame is queried from a function's frame (#3089)", {
  con <- local_con(drv = duckdb(environment_scan = TRUE))

  query <- function(sql, ...) {
    x <- data.frame(value = 1L)
    dbExecute(con, "CREATE OR REPLACE VIEW v AS SELECT * FROM x")
    dbGetQuery(con, sql, ...)
  }

  expect_equal(query("SELECT * FROM v"), data.frame(value = 1L))
  expect_equal(
    query("SELECT * FROM v WHERE value = ?", params = list(1L)),
    data.frame(value = 1L)
  )
  # Outside the function, no `x` is in scope
  expect_error(
    dbGetQuery(con, "SELECT * FROM v"),
    "Table with name x does not exist"
  )
})

test_that("The environment scan declines off R's thread while a query on R's thread is bound", {
  con <- local_con(drv = duckdb(environment_scan = TRUE))
  con2 <- local_con(drv = con@driver)

  x <- data.frame(a = 1L)
  # Forced while `con` binds "FROM y", with the lookup open for the whole database.
  # A thread of its own then binds "FROM x", and must not look `x` up in R.
  # Without the guard, R raises an error on that thread and the query reports
  # "Invalid Error: std::exception" here; another platform may crash instead.
  off_r_thread <- NULL
  delayedAssign("y", {
    off_r_thread <- query_off_r_thread(con2, "FROM x")
    data.frame(b = 2L)
  })

  expect_equal(dbGetQuery(con, "FROM y"), data.frame(b = 2L))
  expect_match(off_r_thread, "Table with name x does not exist", fixed = TRUE)
})

test_that("A task binds a view over a data frame when R's thread runs every task", {
  con <- local_con(drv = duckdb(environment_scan = TRUE))

  x <- data.frame(a = 2L)
  dbExecute(con, "CREATE VIEW v AS SELECT * FROM x")
  dbExecute(con, "SET threads = 1")
  # pragma_table_info() binds the view's query again in a task
  expect_equal(
    dbGetQuery(
      con,
      "SELECT count(*)::INTEGER AS n FROM v, pragma_table_info('v')"
    ),
    data.frame(n = 1L)
  )
})

test_that("A result retains no environment without `environment_scan`", {
  con <- local_con()
  finalized <- FALSE
  mark_finalized <- function(e) finalized <<- TRUE

  res <- local({
    reg.finalizer(environment(), mark_finalized)
    dbSendQuery(con, "SELECT ?::INTEGER AS a")
  })
  withr::defer(dbClearResult(res))
  gc()
  gc()

  expect_true(finalized)
})

test_that("Function hides data frame", {
  con <- local_con(drv = duckdb(environment_scan = TRUE))

  x <- data.frame(a = 1)

  fun <- function() {
    x <- function() {}
    dbGetQuery(con, "FROM x")
  }

  expect_error(fun())
  expect_equal(dbGetQuery(con, "FROM x"), x)
})

test_that("The environment scan declines a value that is not a data frame", {
  con <- local_con(drv = duckdb(environment_scan = TRUE))

  # Nothing but the scan refers to the value of an active binding
  n <- 0L
  makeActiveBinding(
    "x",
    function() {
      n <<- n + 1L
      c(1, 2)
    },
    environment()
  )
  y <- data.frame(a = 1L)

  expect_error(dbGetQuery(con, "FROM x"), "Table with name x does not exist")
  expect_equal(n, 1L)
  # The connection stays usable, and the scan still finds a data frame
  expect_equal(dbGetQuery(con, "FROM y"), y)
})

test_that("The environment scan keeps no value that is not a data frame", {
  con <- local_con(drv = duckdb(environment_scan = TRUE))

  # The scan looks up the name of a file, which the engine then reads itself
  path <- withr::local_tempfile(fileext = ".csv")
  writeLines(c("a", "1"), path)
  sql <- paste0("FROM '", path, "'")

  # Nothing but the scan refers to the value of an active binding
  n <- 0L
  n_finalized <- 0L
  makeActiveBinding(
    path,
    function() {
      n <<- n + 1L
      value <- new.env()
      reg.finalizer(value, function(e) n_finalized <<- n_finalized + 1L)
      value
    },
    environment()
  )

  res <- dbSendQuery(con, sql)
  withr::defer(dbClearResult(res))
  expect_gt(n, 0L)
  gc()
  gc()
  expect_equal(n_finalized, n)
  # Only its head, which holds no value
  expect_length(res@stmt_lst$registered_dfs, 1L)
  expect_equal(dbFetch(res), data.frame(a = 1))

  n <- 0L
  n_finalized <- 0L
  rel <- rel_from_sql(con, sql)
  expect_gt(n, 0L)
  gc()
  gc()
  expect_equal(n_finalized, n)
  expect_equal(rel_to_altrep(rel)$a, 1)
})

test_that("The environment scan keeps nothing for a name that is not bound", {
  con <- local_con(drv = duckdb(environment_scan = TRUE))

  # No variable carries the name of the file, which the engine reads itself
  path <- withr::local_tempfile(fileext = ".csv")
  writeLines(c("a", "1"), path)

  res <- dbSendQuery(con, paste0("FROM '", path, "'"))
  withr::defer(dbClearResult(res))
  # Only the head of the list, which holds no value.
  # The length shows on every version of R that nothing was linked.
  # Only before R 4.5 does the lookup return R's marker for an unbound name,
  # which made format() fail when it was linked, so format() shows nothing on R 4.5 and later.
  expect_length(res@stmt_lst$registered_dfs, 1L)
  expect_no_error(format(res@stmt_lst$registered_dfs))
  expect_equal(dbFetch(res), data.frame(a = 1))
})

test_that("The environment scan evaluates an active binding once and keeps its value", {
  con <- local_con(drv = duckdb(environment_scan = TRUE))

  n <- 0L
  makeActiveBinding(
    "x",
    function() {
      n <<- n + 1L
      data.frame(a = c(1.5, 2.5), b = c("u", "v"))
    },
    environment()
  )

  res <- dbSendQuery(con, "FROM x WHERE a > ?")
  withr::defer(dbClearResult(res))
  expect_equal(n, 1L)
  gc()
  dbBind(res, list(2))
  expect_equal(dbFetch(res), data.frame(a = 2.5, b = "v"))
  expect_equal(n, 1L)
})

test_that("A relation keeps the data frame its environment scan found", {
  con <- local_con(drv = duckdb(environment_scan = TRUE))

  n <- 0L
  finalized <- FALSE
  makeActiveBinding(
    "x",
    function() {
      n <<- n + 1L
      # The marker is finalized once nothing refers to the data frame
      marker <- new.env()
      reg.finalizer(marker, function(e) finalized <<- TRUE)
      structure(data.frame(a = c(1.5, 2.5)), marker = marker)
    },
    environment()
  )

  rel <- rel_from_sql(con, "FROM x")
  gc()
  gc()
  expect_false(finalized)
  expect_equal(rel_to_altrep(rel)$a, c(1.5, 2.5))
  expect_equal(n, 1L)

  rm(rel)
  gc()
  gc()
  expect_true(finalized)
})

test_that("Database tables take precedence", {
  con <- local_con(drv = duckdb(environment_scan = TRUE))

  dbWriteTable(con, "x", data.frame(a = 2))

  x <- data.frame(a = 1)

  expect_equal(dbGetQuery(con, "FROM x"), data.frame(a = 2))
})

test_that("Data frame scan reads a packed ALTREP column that bind materialized", {
  # A registered ALTREP data frame's packed columns reach bind unread, so
  # before duckdb/duckdb-r#2582 the scan materialized them itself, on a DuckDB
  # task thread: wrong sums for a numeric field, a killed session for a
  # character one. The scan starts a second task at a million rows, which is
  # what puts two threads on the same column; the subprocess is so that a
  # regression is a failure here rather than a suite that stops.
  pkg <- get_package_name()

  out <- callr::r(
    function(pkg) {
      ns <- asNamespace(pkg)

      con_src <- DBI::dbConnect(ns$duckdb())
      on.exit(DBI::dbDisconnect(con_src, shutdown = TRUE), add = TRUE)

      sql <- paste(
        "SELECT {'a': i, 't': 'row-' || i} AS s",
        "FROM range(2000000) t(i)"
      )
      agg <- "SELECT sum(s.a) AS a, sum(length(s.t)) AS t"
      expected <- DBI::dbGetQuery(con_src, paste0(agg, " FROM (", sql, ")"))

      df <- ns$rel_to_altrep(ns$rel_from_sql(con_src, sql))
      # Runs the relation, and leaves the column transforms undone
      stopifnot(nrow(df) == 2000000)

      con_scan <- DBI::dbConnect(ns$duckdb())
      on.exit(DBI::dbDisconnect(con_scan, shutdown = TRUE), add = TRUE)
      DBI::dbExecute(con_scan, "SET threads=4")
      ns$duckdb_register(con_scan, "packed", df)

      list(
        expected = expected,
        actual = DBI::dbGetQuery(con_scan, paste0(agg, " FROM packed"))
      )
    },
    list(pkg = pkg)
  )

  expect_equal(out$actual, out$expected)
})

test_that("Data frame scan reads list cells of data frames and factors from several tasks", {
  # The scan converts a list cell on a DuckDB task thread, and it detected a
  # data frame cell's or a factor cell's type through cpp11 vectors, which
  # allocate and link themselves into cpp11's one protection list. Two tasks
  # on one list column raced on it, and the session crashed or hung. The
  # subprocess and its timeout are so that a regression is a failure here
  # rather than a suite that stops.
  pkg <- get_package_name()

  out <- callr::r(
    function(pkg) {
      ns <- asNamespace(pkg)

      con <- DBI::dbConnect(ns$duckdb())
      on.exit(DBI::dbDisconnect(con, shutdown = TRUE), add = TRUE)
      DBI::dbExecute(con, "SET threads=4")

      n <- 2000000
      df <- data.frame(id = seq_len(n))
      df$d <- rep(list(data.frame(a = 1:2)), n)
      df$f <- rep(list(factor(c("x", "y"))), n)
      ns$duckdb_register(con, "cells", df)

      DBI::dbGetQuery(
        con,
        "SELECT sum(len(d))::INTEGER AS d, sum(len(f))::INTEGER AS f FROM cells"
      )
    },
    list(pkg = pkg),
    timeout = 120
  )

  expect_equal(out, data.frame(d = 4000000L, f = 4000000L))
})

test_that("Data frames scan survives garbage collection", {
  con <- local_con(drv = duckdb(environment_scan = TRUE))

  x <- data.frame(a = 1)
  res <- dbSendQuery(con, "FROM x")
  rm(x)
  gc()
  gc()
  x <- data.frame(a = 2)
  withr::defer(dbClearResult(res))
  expect_equal(dbFetch(res), data.frame(a = 1))
})

test_that("Data frame scan types columns as `duckdb_register()` does (#3018)", {
  con <- local_con(drv = duckdb(environment_scan = TRUE))
  df <- data.frame(id = 1:2, s = c("a", "b"))
  df$m <- list(list(a = 1, b = 2), list(c = 3))
  duckdb_register(con, "reg", df)

  sql <- function(from) {
    paste0(
      "SELECT typeof(id) AS id, typeof(s) AS s, typeof(m) AS m FROM ",
      from,
      " LIMIT 1"
    )
  }
  expect_equal(dbGetQuery(con, sql("df")), dbGetQuery(con, sql("reg")))
  expect_equal(dbGetQuery(con, sql("df"))$m, "DOUBLE[][]")
})

test_that("Data frame scan honors `map = \"list_of\"` as `duckdb_register()` does (#3018)", {
  skip_if_not_installed("vctrs")
  con <- local_con(drv = duckdb(environment_scan = TRUE), map = "list_of")
  df <- data.frame(id = 1:2, s = c("a", "b"))
  df$m <- list(list(a = 1, b = 2), list(c = 3))
  duckdb_register(con, "reg", df)

  sql <- function(from) {
    paste0(
      "SELECT typeof(id) AS id, typeof(s) AS s, typeof(m) AS m FROM ",
      from,
      " LIMIT 1"
    )
  }
  expect_equal(dbGetQuery(con, sql("df")), dbGetQuery(con, sql("reg")))
  expect_equal(
    dbGetQuery(con, sql("df"))$m,
    "STRUCT(\"key\" VARCHAR, \"value\" DOUBLE)[]"
  )

  dbExecute(con, "CREATE VIEW v AS SELECT * FROM df")
  expect_equal(dbGetQuery(con, sql("v")), dbGetQuery(con, sql("reg")))
})
