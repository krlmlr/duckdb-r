# Re-raise an error coming out of the C++ glue against the caller's frame,
# so that the message names `dbGetQuery()` rather than the internal `rapi_*()` that noticed the problem (#522).
#
# A `duckdb_error` is rebuilt rather than flattened to its text:
# the class and the fields `rapi_error()` filled from DuckDB's `ErrorData` ride across,
# so a caller can branch on `err$error_type` instead of parsing `conditionMessage()` (#2711).
# Which fields those are is `duckdb_error_field_values()`'s to say --
# a new one added there makes this call fail rather than silently drop it.
#
# The original condition is deliberately not attached as `parent`.
# Its message is this message, and rlang would print the whole thing a second time under "Caused by error in `rapi_prepare()`" --
# naming the internal frame the rethrow exists to hide.
#
# `call` arrives from the generated wrappers as a frame.
# A frame of S4 dispatch, told by the `.defined` that dispatch binds in the generic's frame and in the method's,
# is resolved to its own call before it reaches rlang.
# Handed that frame, rlang would relabel it for the `.Generic` it binds:
# it climbs past every earlier frame bound to the same generic and names the first that is not.
# R 4.7 binds `.Generic` in the frame of the S4 generic too.
# There the climb would pass `dbSendQuery()` and name `.local()` or `sql_exec()`, whoever happened to call it.
# The method frame's own call is the generic's call on every R version.
# The frame still goes to rlang as `.trace_bottom`, so the backtrace ends at that call, as it does for a frame passed as `call`.
# rlang knows `.trace_bottom` from 1.0.3.
# Below that floor `has_rlang()` is false, the package does not use rlang, and this function is never reached.
# Every other frame is passed on untouched, and an S3 method frame keeps rlang's relabelling to its generic.
rethrow_error_from_rapi <- function(e, call) {
  # https://github.com/duckdb/duckdb-r/issues/519
  # After moving all error messages to JSON, we can parse them and return rich error information to R.

  msg <- conditionMessage(e)
  tryCatch(
    # Called for side effect, rlang::abort() eventually calls nchar()
    nchar(msg),
    error = function(e) {
      msg <<- iconv(msg, from = "UTF-8", to = "UTF-8", sub = "?")
    }
  )

  trace_bottom <- NULL
  if (
    is.environment(call) && exists(".defined", envir = call, inherits = FALSE)
  ) {
    trace_bottom <- call
    call <- rlang::frame_call(call)
  }

  # Anything else reaching here -- an error raised by an R callback the engine invoked, say --
  # is not ours to classify, and keeps the plain rethrow.
  if (!inherits(e, "duckdb_error")) {
    rlang::abort(msg, call = call, .trace_bottom = trace_bottom)
  }

  fields <- duckdb_error_field_values(
    e$context,
    e$error_type,
    e$raw_message,
    e$extra_info
  )
  rlang::abort(
    msg,
    class = "duckdb_error",
    call = call,
    .trace_bottom = trace_bottom,
    !!!fields
  )
}
