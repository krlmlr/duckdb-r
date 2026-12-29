test_that("the declared minimum matches the DESCRIPTION floor", {
  # The installed DESCRIPTION arrives rewrapped, as `test-dbplyr-version.R` explains,
  # so the wrapping is folded away before comparing.
  suggests <- packageDescription(get_package_name())[["Suggests"]]
  entries <- gsub("[[:space:]]+", " ", trimws(strsplit(suggests, ",")[[1]]))
  entry <- grep("^rlang\\b", entries, value = TRUE)

  expect_length(entry, 1L)
  expect_equal(entry, paste0("rlang (>= ", rlang_min_version(), ")"))
})

test_that("an rlang older than the minimum counts as absent", {
  # An old rlang cannot be installed beside testthat, which needs a newer one, so the version is mocked.
  local_mocked_bindings(rlang_version = function() NULL)
  expect_false(has_rlang())

  local_mocked_bindings(rlang_version = function() package_version("1.0.0"))
  expect_false(has_rlang())

  local_mocked_bindings(rlang_version = function() package_version("1.0.2"))
  expect_false(has_rlang())

  local_mocked_bindings(rlang_version = function() package_version("1.0.3"))
  expect_true(has_rlang())

  local_mocked_bindings(rlang_version = function() package_version("1.1.6"))
  expect_true(has_rlang())
})

test_that("the version is that of the loaded rlang", {
  expect_equal(
    as.character(rlang_version()),
    unname(getNamespaceVersion("rlang"))
  )
})

test_that("loading beside an rlang older than the minimum takes the base path", {
  skip_on_cran()
  skip_if_not_installed("callr")
  skip_if_not_installed("pkgload")
  pkg <- get_package_name()
  # The subprocess loads the installed package, which under `load_all()` is not the code under test.
  skip_if(pkgload::is_dev_package(pkg), "needs the installed package")

  # A stand-in for an old rlang: it carries the version and the functions `.onLoad()` would swap in.
  # A real one cannot be installed here, and the version is all the decision reads.
  src <- file.path(withr::local_tempdir(), "rlang")
  dir.create(file.path(src, "R"), recursive = TRUE)
  writeLines(
    c(
      "Package: rlang",
      "Version: 1.0.2",
      "Title: Stand-In for an Old rlang",
      "Description: Carries a version and nothing that works.",
      "License: MIT"
    ),
    file.path(src, "DESCRIPTION")
  )
  funs <- c(
    "is_interactive",
    "abort",
    "check_dots_empty0",
    "inform",
    "arg_match",
    "try_fetch"
  )
  writeLines(
    paste0("export(", paste(funs, collapse = ", "), ")"),
    file.path(src, "NAMESPACE")
  )
  writeLines(
    paste0(funs, " <- function(...) stop(\"stand-in\")"),
    file.path(src, "R", "rlang.R")
  )
  lib <- withr::local_tempdir()
  callr::rcmd(
    "INSTALL",
    c(paste0("--library=", lib), "--no-test-load", src),
    fail_on_status = TRUE
  )

  out <- callr::r(
    function(pkg) {
      ns <- asNamespace(pkg)
      list(
        rlang = as.character(ns$rlang_version()),
        has_rlang = ns$has_rlang(),
        bare = identical(ns$rethrow_rapi_prepare, ns$rapi_prepare),
        base_error = identical(ns$rapi_error, ns$rapi_error_base),
        base_abort = identical(environment(ns$abort), ns)
      )
    },
    args = list(pkg = pkg),
    # The library this process loaded the package from comes right after the stand-in,
    # so the subprocess loads the copy under test.
    libpath = c(lib, dirname(getNamespaceInfo(pkg, "path")), .libPaths())
  )

  expect_equal(out$rlang, "1.0.2")
  expect_false(out$has_rlang)
  expect_true(out$bare)
  expect_true(out$base_error)
  expect_true(out$base_abort)
})
