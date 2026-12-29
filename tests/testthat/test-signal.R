test_that("long-running queries can be cancelled", {
  skip_if_not_installed("callr")
  # Skip on Windows for R < 4.4, the signal doesn't seem to make it through
  # (but works for the toy repository)
  skip_if(getRversion() < "4.4.0" && .Platform$OS.type == "windows")
  skip_on_cran()

  r_session <- callr::r_session$new()
  pkg <- get_package_name()

  r_session$run(
    function(pkg) {
      .GlobalEnv$con <- DBI::dbConnect(asNamespace(pkg)$duckdb())
      DBI::dbExecute(
        .GlobalEnv$con,
        "CREATE TABLE data AS SELECT unnest(generate_series(1, 100000)) AS a"
      )
    },
    args = list(pkg)
  )

  r_session$call(function() {
    .GlobalEnv$interrupted <- FALSE
    tryCatch(
      DBI::dbGetQuery(
        .GlobalEnv$con,
        "SELECT COUNT(*) FROM data JOIN data AS data2 ON data.a != data2.a"
      ),
      interrupt = function(e) {
        .GlobalEnv$interrupted <- TRUE
      }
    )
  })

  start_time <- Sys.time()

  Sys.sleep(0.2)
  expect_equal(r_session$get_state(), "busy")
  polled <- r_session$poll_process(200)
  expect_equal(polled, "timeout")
  r_session$interrupt()
  polled <- r_session$poll_process(200)
  expect_equal(polled, "ready")
  expect_equal(r_session$read()$code, 200)
  expect_equal(r_session$get_state(), "idle")

  expect_true(r_session$run(function() .GlobalEnv$interrupted))

  end_time <- Sys.time()

  r_session$run(function() DBI::dbDisconnect(.GlobalEnv$con))
  r_session$close()

  expect_lt(end_time - start_time, 1)
})

test_that("a calling handler can query another connection while a failed statement's error is signalled", {
  con <- local_con()
  other <- local_con()

  # Fails when the statement is prepared (duckdb/duckdb-r#3093)
  result <- probe_while_signalling(
    dbGetQuery(con, "SELECT * FROM no_such_table"),
    function() dbGetQuery(other, "SELECT 1 AS x")
  )
  expect_identical(result, list(data.frame(x = 1L)))
})

test_that("a calling handler can query the failing connection while the error is signalled", {
  con <- local_con()
  dbExecute(con, "CREATE TABLE t AS SELECT 42 AS x")

  result <- probe_while_signalling(
    dbGetQuery(con, "SELECT * FROM no_such_table"),
    function() dbGetQuery(con, "SELECT x FROM t")
  )
  expect_identical(result, list(data.frame(x = 42L)))

  # The connection is as usable after the error as inside its handler
  expect_identical(dbGetQuery(con, "SELECT x FROM t"), data.frame(x = 42L))
})

test_that("a calling handler can query while a parse error is signalled", {
  con <- local_con()

  result <- probe_while_signalling(
    dbGetQuery(con, "SELEC 1"),
    function() dbGetQuery(con, "SELECT 1 AS x")
  )
  expect_identical(result, list(data.frame(x = 1L)))
})

test_that("a calling handler can query while the error of an earlier statement of several is signalled", {
  con <- local_con()

  result <- probe_while_signalling(
    dbExecute(con, "SELECT * FROM no_such_table; SELECT 1"),
    function() dbGetQuery(con, "SELECT 1 AS x")
  )
  expect_identical(result, list(data.frame(x = 1L)))
})

test_that("a calling handler can query while the refusal to load an extension is signalled", {
  con <- local_con(drv = duckdb(allow_extensions = FALSE))

  result <- probe_while_signalling(
    dbExecute(con, "LOAD httpfs"),
    function() dbGetQuery(con, "SELECT 1 AS x")
  )
  expect_identical(result, list(data.frame(x = 1L)))
})

test_that("a calling handler can query while the error of an empty statement is signalled", {
  con <- local_con()

  result <- probe_while_signalling(
    dbExecute(con, ""),
    function() dbGetQuery(con, "SELECT 1 AS x")
  )
  expect_identical(result, list(data.frame(x = 1L)))
})

test_that("a calling handler can query while the error of a PRAGMA's expansion is signalled", {
  con <- local_con(drv = duckdb(allow_extensions = FALSE))

  # Expanded ahead of running it, to refuse a LOAD it could hold
  result <- probe_while_signalling(
    dbExecute(con, sprintf("PRAGMA import_database('%s')", tempfile())),
    function() dbGetQuery(con, "SELECT 1 AS x")
  )
  expect_identical(result, list(data.frame(x = 1L)))
})

test_that("a calling handler can query while a bind error is signalled", {
  con <- local_con()
  res <- dbSendQuery(con, "SELECT CAST(? AS INTEGER) AS x")
  withr::defer(dbClearResult(res))

  result <- probe_while_signalling(
    dbBind(res, list("a")),
    function() dbGetQuery(con, "SELECT 1 AS x")
  )
  expect_identical(result, list(data.frame(x = 1L)))
})

test_that("a calling handler can query while an execution error is signalled", {
  con <- local_con()

  # Prepares, and fails when it runs
  result <- probe_while_signalling(
    dbGetQuery(con, "SELECT error('boom') FROM range(3)"),
    function() dbGetQuery(con, "SELECT 1 AS x")
  )
  expect_identical(result, list(data.frame(x = 1L)))
})

test_that("a calling handler can query while an error of the relational API is signalled", {
  con <- local_con()
  rel <- rel_from_df(con, data.frame(a = "x"))

  # Signalled by cpp11::stop()
  result <- probe_while_signalling(
    rel_sql(rel, "SELECT CAST(a AS INTEGER) FROM _"),
    function() dbGetQuery(con, "SELECT 1 AS x")
  )
  expect_identical(result, list(data.frame(x = 1L)))

  result <- probe_while_signalling(
    rel_to_parquet(rel, tempfile(fileext = ".parquet"), options = list(1)),
    function() dbGetQuery(con, "SELECT 1 AS x")
  )
  expect_identical(result, list(data.frame(x = 1L)))

  result <- probe_while_signalling(
    rel_to_csv(rel, tempfile(fileext = ".csv"), options = list(1)),
    function() dbGetQuery(con, "SELECT 1 AS x")
  )
  expect_identical(result, list(data.frame(x = 1L)))

  # With options that are well formed, the file is written
  path <- tempfile(fileext = ".csv")
  rel_to_csv(rel, path, options = list(header = TRUE))
  expect_identical(read.csv(path), data.frame(a = "x"))
})

test_that("a calling handler can query while a registration error is signalled", {
  con <- local_con()
  duckdb_register(con, "df", data.frame(a = 1), overwrite = FALSE)

  result <- probe_while_signalling(
    duckdb_register(con, "df", data.frame(a = 1), overwrite = FALSE),
    function() dbGetQuery(con, "SELECT 1 AS x")
  )
  expect_identical(result, list(data.frame(x = 1L)))
})

test_that("a finalizer run by a collection can query while a failed statement's error is signalled", {
  con <- local_con()
  other <- local_con()

  result <- NULL
  holder <- new.env()
  holder$object <- new.env()
  reg.finalizer(holder$object, function(e) {
    result <<- tryCatch(dbGetQuery(other, "SELECT 1 AS x"), error = identity)
  })

  # Reachable until the handler runs, so that no earlier collection finalizes it
  probe_while_signalling(
    dbGetQuery(con, "SELECT * FROM no_such_table"),
    function() {
      rm("object", envir = holder)
      gc()
    }
  )
  expect_identical(result, data.frame(x = 1L))
})

test_that("a query is still refused while the error of a scan is signalled underneath its query", {
  con <- local_con()
  other <- local_con()
  # With one thread, R's thread scans, and the cell that cannot be converted is reported underneath the query
  dbExecute(con, "SET threads = 1")
  duckdb_register(con, "df", tibble::tibble(a = list(matrix(1:4, 2))))

  results <- probe_while_signalling(
    dbGetQuery(con, "SELECT * FROM df"),
    function() dbGetQuery(other, "SELECT 1 AS x")
  )

  # The first signal is the scan's, where the query of `con` is still running and holds the handler and its lock.
  # Only that one is pinned: the entry point's own report of the failed query follows it today,
  # because the scan reports by calling R underneath the engine.
  # Once it no longer does (duckdb/duckdb-r#2588, duckdb/duckdb-r#2816), the entry point's is the only signal,
  # and this test goes, since nothing signals underneath the query then.
  expect_gte(length(results), 1)
  expect_s3_class(results[[1]], "error")
  expect_match(
    conditionMessage(results[[1]]),
    "already working on another query"
  )
})

test_that("a calling handler under a failed statement can build a relation that scans its environment", {
  con <- local_con(drv = duckdb(environment_scan = TRUE))

  # rel_from_sql() sets the environment hook that the failing rapi_prepare() still holds, and has to restore it
  result <- probe_while_signalling(
    dbGetQuery(con, "SELECT * FROM no_such_table"),
    function() {
      local_df <- data.frame(x = 1L)
      as.data.frame(rapi_rel_to_df(rel_from_sql(con, "SELECT x FROM local_df")))
    }
  )
  expect_identical(result, list(data.frame(x = 1L)))
})

test_that("an interrupt is raised with the handler released, after an error was", {
  skip_if_not_installed("callr")
  skip_if(getRversion() < "4.4.0" && .Platform$OS.type == "windows")
  skip_on_cran()

  r_session <- callr::r_session$new()
  withr::defer(r_session$close())
  pkg <- get_package_name()

  r_session$run(
    function(pkg) {
      .GlobalEnv$con <- DBI::dbConnect(asNamespace(pkg)$duckdb())
      DBI::dbExecute(
        .GlobalEnv$con,
        "CREATE TABLE data AS SELECT unnest(generate_series(1, 100000)) AS a"
      )
      # A handler that queries nests an interrupt handler inside the failed call's
      tryCatch(
        withCallingHandlers(
          DBI::dbGetQuery(.GlobalEnv$con, "SELECT * FROM no_such_table"),
          error = function(e) DBI::dbGetQuery(.GlobalEnv$con, "SELECT 1")
        ),
        error = function(e) NULL
      )
    },
    args = list(pkg)
  )

  r_session$call(function() {
    .GlobalEnv$interrupted <- FALSE
    .GlobalEnv$during <- NULL
    tryCatch(
      withCallingHandlers(
        DBI::dbGetQuery(
          .GlobalEnv$con,
          "SELECT COUNT(*) FROM data JOIN data AS data2 ON data.a != data2.a"
        ),
        interrupt = function(e) {
          .GlobalEnv$during <- tryCatch(
            DBI::dbGetQuery(.GlobalEnv$con, "SELECT 1 AS x"),
            error = conditionMessage
          )
        }
      ),
      interrupt = function(e) {
        .GlobalEnv$interrupted <- TRUE
      }
    )
  })

  Sys.sleep(0.2)
  expect_equal(r_session$get_state(), "busy")
  expect_equal(r_session$poll_process(200), "timeout")
  r_session$interrupt()
  expect_equal(r_session$poll_process(200), "ready")
  expect_equal(r_session$read()$code, 200)

  expect_true(r_session$run(function() .GlobalEnv$interrupted))
  expect_identical(
    r_session$run(function() .GlobalEnv$during),
    data.frame(x = 1L)
  )

  r_session$run(function() DBI::dbDisconnect(.GlobalEnv$con))
})
