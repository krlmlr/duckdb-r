#' @rdname duckdb_result-class
#' @inheritParams DBI::dbGetRowsAffected
#' @usage NULL
dbGetRowsAffected__duckdb_result <- function(res, ...) {
  check_result_open(res)
  # dbExecute() never fetches: per the DBI spec, a statement whose parameters
  # are bound but whose execution is still pending runs now, so its side
  # effects and row counts are not lost.
  if (!is.null(res@env$pending_params)) {
    duckdb_execute_pending(res)
  }
  # Params required but not yet bound (and legacy arrow results);
  # a streaming result has no resultset but has run
  if (is.null(res@env$resultset) && is.null(res@env$stream_result)) {
    return(NA_integer_)
  }
  return(res@env$rows_affected)
}

#' @rdname duckdb_result-class
#' @export
setMethod(
  "dbGetRowsAffected",
  "duckdb_result",
  dbGetRowsAffected__duckdb_result
)
