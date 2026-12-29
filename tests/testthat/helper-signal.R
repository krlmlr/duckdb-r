# Runs `code`, which has to fail, and calls `probe()` from a calling handler:
# while the error is signalled, with the failing entry point of the glue still on the stack.
# Returns a list with one element per signal: what `probe()` returned, or the condition it failed with.
# All of them, so that code that signals twice cannot pass by its second signal; empty if `code` did not fail.
# R code that runs there has to be able to query DuckDB (duckdb/duckdb-r#3093).
# Handbook: handbook/usage/interactive/README.md
probe_while_signalling <- function(code, probe) {
  results <- list()
  tryCatch(
    withCallingHandlers(
      code,
      error = function(e) {
        results <<- c(results, list(tryCatch(probe(), error = identity)))
      }
    ),
    error = function(e) NULL
  )
  results
}
