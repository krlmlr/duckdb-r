# Runs `code`, which has to fail, and calls `probe()` from a calling handler:
# while the error is signalled, with the failing entry point of the glue still on the stack.
# Returns what `probe()` returned, or the condition it failed with, or `NULL` if `code` did not fail.
# R code that runs there has to be able to query DuckDB (duckdb/duckdb-r#3093).
# Handbook: handbook/usage/interactive/README.md
probe_while_signalling <- function(code, probe) {
  result <- NULL
  tryCatch(
    withCallingHandlers(
      code,
      error = function(e) {
        result <<- tryCatch(probe(), error = identity)
      }
    ),
    error = function(e) NULL
  )
  result
}
