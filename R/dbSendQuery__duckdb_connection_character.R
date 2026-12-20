# Explained in handbook/usage/statements/README.md.

#' @rdname duckdb_connection-class
#' @inheritParams DBI::dbSendQuery
#' @inheritParams DBI::dbBind
#' @param arrow Whether the query should be returned as an Arrow Table.
#'   `r lifecycle::badge("superseded")`: this path is slated for retirement;
#'   switch to the DBI generics, which stream via Arrow natively.
#'   The replacement is a drop-in change of the call:
#'   `dbSendQuery(con, sql, arrow = TRUE)` becomes
#'   [DBI::dbSendQueryArrow()]`(con, sql)`,
#'   fetch with [DBI::dbFetchArrow()] (everything, as a
#'   \pkg{nanoarrow} array stream) or [DBI::dbFetchArrowChunk()]
#'   (one batch at a time), and convert via
#'   [as.data.frame()] or `arrow::as_arrow_table()` as needed.
#'   For one-shot queries, `dbGetQuery(con, sql, arrow = TRUE)` becomes
#'   [DBI::dbGetQueryArrow()]`(con, sql)`.
#' @param stream Whether to fetch the result in chunks instead of
#'   materializing it whole when the statement runs:
#'   at `dbSendQuery()`, or at the first use after [dbBind()].
#'   With `stream = TRUE`, `dbFetch(n = ...)` pulls only the requested rows
#'   from a streaming query result, so larger-than-memory results can be
#'   processed piece by piece.
#'   A streaming result holds a live cursor on the connection:
#'   running any other query on the same connection invalidates it,
#'   and fetching from an invalidated stream throws an error.
#'   `dbHasCompleted()` returns `TRUE` once `dbFetch()` has returned the last
#'   row, reading one chunk ahead to tell;
#'   for a result without rows, from the start,
#'   except after [dbBind()], where only the first `dbFetch()` runs the query.
#'   To tell, `dbHasCompleted()` itself may run the query
#'   up to its first chunk with rows, so it can take time,
#'   and it can raise the query's error,
#'   or the error for a stream invalidated by another statement.
#'   The default `NULL` uses the connection-level default set via
#'   `dbConnect(stream = ...)`, which in turn defaults to `FALSE`.
#'   Applies to SELECT-shaped queries; other statements, including `EXPLAIN`,
#'   are unaffected.
#'   Not supported together with `arrow = TRUE`:
#'   use [DBI::dbSendQueryArrow()] for streaming via Arrow.
#' @section Multiple statements:
#' A `statement` can hold several SQL statements separated by semicolons,
#' in [dbSendQuery()], [dbSendQueryArrow()],
#' and the helpers built on them, such as [dbExecute()] and [dbGetQuery()].
#' They run in order, and each is prepared only after those before it have run,
#' so it sees their effects:
#' a `PRAGMA` that generates SQL, such as `create_fts_index`,
#' finds a table created earlier in the same string.
#' Every statement but the last runs when the query is sent,
#' `params` bind to the last statement only,
#' and only the last statement's result is returned.
#'
#' The whole string is parsed before anything runs,
#' so a syntax error in any statement means that none of them run.
#' Any other error stops at the statement that raised it,
#' and the statements before it keep their effect,
#' because the string does not run in a transaction of its own.
#' For all or nothing, run the call inside [dbWithTransaction()],
#' or call [dbBegin()] before it and [dbRollback()] if it fails.
#' To know which statements have run when one fails,
#' send one statement per call.
#' @usage NULL
dbSendQuery__duckdb_connection_character <- function(
  conn,
  statement,
  params = NULL,
  ...,
  arrow = FALSE,
  stream = NULL
) {
  if (conn@debug) {
    message("Q ", statement)
  }

  if (is.null(stream)) {
    stream <- isTRUE(conn@stream)
  } else {
    check_flag(stream)
  }
  if (isTRUE(stream) && isTRUE(arrow)) {
    abort(paste0(
      "`stream = TRUE` cannot be combined with `arrow = TRUE` ",
      "(including a `dbConnect(stream = TRUE)` default). ",
      "The legacy `arrow = TRUE` path is slated for retirement: ",
      "use `dbSendQueryArrow()` with `dbFetchArrow()` to stream via Arrow."
    ))
  }

  env <- find_caller()

  statement <- enc2utf8(statement)
  stmt_lst <- rethrow_rapi_prepare(conn@conn_ref, statement, env)

  res <- duckdb_result(
    connection = conn,
    stmt_lst = stmt_lst,
    arrow = arrow,
    stream = stream
  )
  if (length(params) > 0) {
    dbBind(res, params)
  }
  return(res)
}

#' @rdname duckdb_connection-class
#' @export
setMethod(
  "dbSendQuery",
  c("duckdb_connection", "character"),
  dbSendQuery__duckdb_connection_character
)

find_caller <- function() {
  i <- 3L
  env <- parent.frame(i)

  while (!identical(env, emptyenv())) {
    env_name <- environmentName(parent.env(env))
    if (!(env_name %in% c(get_package_name(), "DBI"))) {
      return(env)
    }
    i <- i + 1L
    env <- parent.frame(i)
  }

  env
}
