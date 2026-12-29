# Base fallbacks for the handful of rlang functions the package uses.
# rlang is a soft dependency:
# each fallback below is swapped for the real rlang function in `.onLoad()` when rlang is usable (see zzz.R), and named to match it.

# The rlang release the package needs before it uses rlang at all.
# `rethrow_error_from_rapi()` passes `.trace_bottom` to `rlang::abort()`, which 1.0.3 is the first release to know.
# `test-rlang.R` pins this to the `Suggests` floor in DESCRIPTION, so the two cannot drift apart.
rlang_min_version <- function() {
  package_version("1.0.3")
}

# The version of the rlang this session reaches, `NULL` where none can be loaded.
# Read from the loaded namespace rather than from the library, as `loaded_dbplyr_version()` does.
rlang_version <- function() {
  if (!requireNamespace("rlang", quietly = TRUE)) {
    return(NULL)
  }
  package_version(getNamespaceInfo(asNamespace("rlang"), "spec")[["version"]])
}

# Whether the package uses rlang for its errors, messages and argument checks.
# `.onLoad()` asks this once, for the fallbacks below and for the rethrow of engine errors.
# A `Suggests` floor is advisory, so nothing stops an older rlang from being installed.
# An rlang older than the floor counts as absent, and the package takes the base path below as if rlang were not installed.
# The dbplyr backend calls `rlang::` directly and does not ask: it runs only beside dbplyr, and a supported dbplyr needs a newer rlang.
has_rlang <- function() {
  version <- rlang_version()
  !is.null(version) && version >= rlang_min_version()
}

# `rlang::is_interactive()`.
is_interactive <- function() {
  opt <- getOption("rlang_interactive")
  if (!is.null(opt)) {
    return(isTRUE(opt))
  }
  if (isTRUE(getOption("knitr.in.progress"))) {
    return(FALSE)
  }
  if (identical(Sys.getenv("TESTTHAT"), "true")) {
    return(FALSE)
  }
  interactive()
}

# `rlang::abort()`.
# How this package raises every error it raises itself.
#
# The base fallback passes `call. = FALSE`,
# so the message stands on its own instead of being prefixed with the internal call that noticed the problem --
# `check_flag()` or a method's `.local()` says nothing to the person who called `dbConnect()`.
# rlang's own `abort()` does better than suppressing it:
# it names the calling function, which is what the `rethrow_` wrappers already give C++ errors.
#
# A message vector is joined with newlines here; the bulleted layout rlang gives it is not available without the dependency.
# The rlang-only arguments are accepted and ignored, so a call site can pass `call` without asking which implementation it is talking to.
abort <- function(message = NULL, ..., class = NULL, call = NULL) {
  stop(paste(message, collapse = "\n"), call. = FALSE)
}

# `rlang::check_dots_empty0()`.
check_dots_empty0 <- function(...) {
  if (...length() > 0L) {
    stop("`...` must be empty.", call. = FALSE)
  }
  invisible()
}

# `rlang::inform()`.
# Emits the message vector as a single base message; the `class` and other rlang-only arguments are accepted and ignored.
inform <- function(message = NULL, ..., class = NULL) {
  base::message(paste(message, collapse = "\n"))
  invisible()
}

# `rlang::arg_match()`.
# With `values` unset the allowed values are taken from the calling function's formal default for `arg` (as `rlang::arg_match()`
# and `match.arg()` do), so an unmodified `arg` resolves to its first value.
arg_match <- function(arg, values = NULL, ...) {
  if (is.null(values)) {
    parent <- sys.parent()
    values <- eval(
      formals(sys.function(parent))[[as.character(substitute(arg))]],
      envir = sys.frame(parent)
    )
  }
  match.arg(arg, values)
}
