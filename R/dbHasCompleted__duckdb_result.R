#' @rdname duckdb_result-class
#' @inheritParams DBI::dbHasCompleted
#' @usage NULL
dbHasCompleted__duckdb_result <- function(res, ...) {
  check_result_open(res)

  # Streaming results never populate resultset: completed once every row
  # has been fetched. Each fetch reads one chunk ahead to tell, and a
  # stream not fetched from yet does so here, with a fetch of no rows,
  # so that a result without rows is complete from the start.
  # A multi-row bind falls back to the materialized path and is handled below.
  if (isTRUE(res@env$stream) && is.null(res@env$resultset)) {
    if (
      !res@env$stream_eof &&
        !is.null(res@env$stream_result) &&
        !isTRUE(res@env$stream_interrupted)
    ) {
      duckdb_stream_fetch(res, 0)
    }
    res@env$stream_eof
  } else if (is.null(res@env$resultset)) {
    FALSE
  } else if (res@stmt_lst$type == "SELECT") {
    res@env$rows_fetched == nrow(res@env$resultset)
  } else {
    TRUE
  }
}

#' @rdname duckdb_result-class
#' @export
setMethod("dbHasCompleted", "duckdb_result", dbHasCompleted__duckdb_result)
