# Runs `action` as R code underneath a query that R's thread executes, in a subprocess,
# and returns what the query read, or fails after a timeout where the session would wait forever.
# The R code is the function behind an Arrow stream, which the engine pulls under the client context lock,
# with no callback of the package around it.
# duckdb_register_arrow() wraps its source in an arrow Scanner, which pulls it on arrow's threads,
# where no R code runs, so the stream is registered by the entry point itself and handed over as is.
# `action` gets an environment that holds `con`, the connection that executes the query,
# `res`, the result of an earlier query on it, and `other`, a connection to another database,
# and can drop them there. It runs without the environment it was defined in.
# With `streamed`, the R code runs while the result is fetched, not while the query is executed.
# The database is a file, which another process can open only once this one has released everything:
# `released` tells whether it could after the disconnect.
# Handbook: handbook/architecture/glue/threading/README.md
run_under_query <- function(action, streamed = FALSE) {
  skip_on_cran()
  skip_if_not_installed("callr")
  # function_array_stream()
  skip_if_not_installed("nanoarrow", "0.10.0")

  # Sent to the subprocess without the test's environment
  environment(action) <- globalenv()

  callr::r(
    function(pkg, db_path, action, streamed) {
      ns <- asNamespace(pkg)
      open <- function(...) DBI::dbConnect(ns$duckdb(..., shared_home = FALSE))

      holder <- new.env()
      holder$con <- open(db_path)
      # R's thread runs every task
      DBI::dbExecute(holder$con, "SET threads = 1")
      holder$res <- DBI::dbSendQuery(holder$con, "SELECT 42 AS a")
      holder$other <- open()

      batch <- nanoarrow::as_nanoarrow_array(data.frame(x = 1:3))
      pulls <- 0L
      under_query <- FALSE
      stream <- nanoarrow::function_array_stream(
        function() {
          pulls <<- pulls + 1L
          if (pulls > 1L) {
            return(NULL)
          }
          under_query <<- TRUE
          action(holder)
          batch
        },
        schema = nanoarrow::infer_nanoarrow_schema(batch)
      )
      ns$rapi_register_arrow(
        holder$con@conn_ref,
        "under_query",
        list(
          function(x, stream_ptr, ...) {
            nanoarrow::nanoarrow_pointer_export(x, stream_ptr)
          },
          NULL,
          NULL,
          NULL,
          function(x, schema_ptr) {
            nanoarrow::nanoarrow_pointer_export(x$get_schema(), schema_ptr)
          }
        ),
        stream
      )

      con <- holder$con
      if (streamed) {
        res <- DBI::dbSendQueryArrow(con, "SELECT x FROM under_query")
        submitted_before_pull <- !under_query
        x <- as.data.frame(DBI::dbFetchArrow(res))$x
        DBI::dbClearResult(res)
        # A cleared Arrow result still holds its client context, and with it the database, until it is collected
        rm(res)
        gc()
      } else {
        submitted_before_pull <- NA
        x <- DBI::dbGetQuery(con, "SELECT x FROM under_query")$x
      }

      holder$con <- NULL
      DBI::dbDisconnect(con, shutdown = TRUE)
      released <- tryCatch(
        {
          callr::r(
            function(pkg, db_path) {
              con <- DBI::dbConnect(asNamespace(pkg)$duckdb(
                db_path,
                shared_home = FALSE
              ))
              DBI::dbDisconnect(con, shutdown = TRUE)
            },
            list(pkg = pkg, db_path = db_path),
            timeout = 60
          )
          TRUE
        },
        error = function(e) conditionMessage(e)
      )

      list(
        x = x,
        under_query = under_query,
        submitted_before_pull = submitted_before_pull,
        released = released
      )
    },
    list(
      pkg = get_package_name(),
      db_path = withr::local_tempfile(
        fileext = ".duckdb",
        .local_envir = parent.frame()
      ),
      action = action,
      streamed = streamed
    ),
    timeout = 60
  )
}
