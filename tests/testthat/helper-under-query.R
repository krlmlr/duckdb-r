# Runs `action` as R code underneath a query that R's thread executes, in a subprocess,
# and returns what the query read, or fails after a timeout where the session would wait forever.
# The R code is the function behind an Arrow stream, which the engine pulls under the client context lock,
# with no callback of the package around it.
# duckdb_register_arrow() wraps its source in an arrow Scanner, which pulls it on arrow's threads,
# where no R code runs, so the stream is registered by the entry point itself and handed over as is.
# `action` gets an environment and can drop what it holds: `con`, the connection that executes the query,
# `res`, the result of an earlier query on it, `other`, a connection to a database in a file,
# and `other_res`, an Arrow result on `other`, which holds that database open for as long as it lives.
# It runs without the environment it was defined in.
# With `streamed`, the R code runs while the result is fetched, not while the query is executed.
# Another process can open the file of `other` only once this one has let it go:
# `locked_after_query` tells whether it was refused right after the query,
# `locked_after_entry` whether it still was after the next entry point that drains, a dbClearResult().
# The subprocess runs the code under test: the sources where they are loaded with load_all(),
# as the parent built them, and the installed package otherwise (handbook/testing/guards/README.md).
# Handbook: handbook/architecture/glue/threading/README.md
run_under_query <- function(action, streamed = FALSE) {
  skip_on_cran()
  skip_if_not_installed("callr")
  # function_array_stream()
  skip_if_not_installed("nanoarrow", "0.10.0")

  # Sent to the subprocess without the test's environment
  environment(action) <- globalenv()

  pkg <- get_package_name()
  # The namespace by name in the subprocess, after loading the sources this process runs if it runs sources
  get_ns <- function(pkg, dev_path) {
    if (!is.null(dev_path)) {
      # The library as the parent built it: nothing is compiled or written into the source tree here
      pkgload::load_all(
        dev_path,
        compile = FALSE,
        quiet = TRUE,
        helpers = FALSE,
        attach_testthat = FALSE
      )
    }
    asNamespace(pkg)
  }
  environment(get_ns) <- globalenv()
  dev_path <- NULL
  if (
    requireNamespace("pkgload", quietly = TRUE) && pkgload::is_dev_package(pkg)
  ) {
    dev_path <- pkgload::pkg_path(getNamespaceInfo(asNamespace(pkg), "path"))
  }

  callr::r(
    function(pkg, dev_path, get_ns, other_path, action, streamed) {
      ns <- get_ns(pkg, dev_path)
      open <- function(...) DBI::dbConnect(ns$duckdb(..., shared_home = FALSE))
      # Whether another process is refused the file of `other`.
      # The refusal is the engine's own error on opening a database file that another process has open,
      # "Could not set lock on file" on Unix and "Cannot open file" on Windows by its sources,
      # the first seen on Linux, the second unproven by a run.
      # Any other failure of that process is an error, not a lock.
      locked <- function() {
        message <- callr::r(
          function(pkg, dev_path, get_ns, other_path) {
            ns <- get_ns(pkg, dev_path)
            tryCatch(
              {
                drv <- ns$duckdb(other_path, shared_home = FALSE)
                DBI::dbDisconnect(DBI::dbConnect(drv), shutdown = TRUE)
                NA_character_
              },
              error = conditionMessage
            )
          },
          list(pkg, dev_path, get_ns, other_path),
          timeout = 20
        )
        if (is.na(message)) {
          return(FALSE)
        }
        refusal <- if (.Platform$OS.type == "windows") {
          "Cannot open file"
        } else {
          "Could not set lock on file"
        }
        if (!grepl(refusal, message, fixed = TRUE)) {
          stop(
            "Opening the database in another process failed otherwise: ",
            message
          )
        }
        TRUE
      }

      holder <- new.env()
      holder$con <- open()
      # R's thread runs every task
      DBI::dbExecute(holder$con, "SET threads = 1")
      holder$res <- DBI::dbSendQuery(holder$con, "SELECT 42 AS a")
      holder$other <- open(other_path)
      holder$other_res <- DBI::dbSendQuery(
        holder$other,
        "SELECT 42 AS a",
        arrow = TRUE
      )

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
      } else {
        res <- DBI::dbSendQuery(con, "SELECT x FROM under_query")
        submitted_before_pull <- NA
        x <- DBI::dbFetch(res)$x
      }
      # No entry point that drains between the R code under the query and here
      locked_after_query <- locked()
      DBI::dbClearResult(res)
      locked_after_entry <- locked()

      holder$con <- NULL
      DBI::dbDisconnect(con, shutdown = TRUE)

      list(
        x = x,
        under_query = under_query,
        submitted_before_pull = submitted_before_pull,
        locked_after_query = locked_after_query,
        locked_after_entry = locked_after_entry
      )
    },
    list(
      pkg = pkg,
      dev_path = dev_path,
      get_ns = get_ns,
      other_path = withr::local_tempfile(
        fileext = ".duckdb",
        .local_envir = parent.frame()
      ),
      action = action,
      streamed = streamed
    ),
    timeout = 60
  )
}
