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
  expect_true(has_rlang())
})
