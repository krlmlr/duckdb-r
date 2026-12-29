# A DECIMAL wider than 38 digits stores its digits as a BIGNUM instead of a
# fixed-size integer, and the engine binds one by default:
# the sum of two DECIMAL(38, 2) is a DECIMAL(39, 2).
# It reads as `numeric`, as the narrower widths do (handbook/usage/types/README.md).

test_that("a wide DECIMAL reads as numeric", {
  con <- local_con()

  wide_decimal_types <- c(
    "DECIMAL(39, 2)",
    "DECIMAL(76, 10)",
    "DECIMAL(255, 0)",
    "DECIMAL(300, 150)"
  )
  for (type in wide_decimal_types) {
    res <- dbGetQuery(
      con,
      sprintf(
        "SELECT x::%s AS x FROM (VALUES ('2'), (NULL), ('-12345'), ('0')) t(x)",
        type
      )
    )
    expect_identical(res$x, c(2, NA, -12345, 0), label = type)
  }

  res <- dbGetQuery(
    con,
    "SELECT '1.5'::DECIMAL(39, 2) AS a, '-12345.25'::DECIMAL(76, 10) AS b, '0.125'::DECIMAL(300, 150) AS c"
  )
  expect_identical(res, data.frame(a = 1.5, b = -12345.25, c = 0.125))

  # the result of arithmetic that no longer fits 38 digits
  res <- dbGetQuery(
    con,
    "SELECT 999999999999999999999999999999999999.99::DECIMAL(38, 2) + 1::DECIMAL(38, 2) AS x"
  )
  expect_identical(res$x, 1e36)
})

test_that("a wide DECIMAL reads as the nearest double", {
  con <- local_con()

  res <- dbGetQuery(
    con,
    "SELECT
      '1267650600228229401496703205376'::DECIMAL(50, 0) AS exact,
      '9007199254740993'::DECIMAL(50, 0) AS tie_down,
      '9007199254740995'::DECIMAL(50, 0) AS tie_up,
      '9007199254740993.0000000000000000000000000000000000000001'::DECIMAL(60, 40) AS above_tie,
      '0.1'::DECIMAL(50, 40) AS tenth,
      '-0.1'::DECIMAL(300, 150) AS negative_tenth"
  )
  expect_identical(res$exact, 2^100)
  expect_identical(res$tie_down, 2^53)
  expect_identical(res$tie_up, 2^53 + 4)
  expect_identical(res$above_tie, 2^53 + 2)
  expect_identical(res$tenth, 0.1)
  expect_identical(res$negative_tenth, -0.1)

  # past the range of a double
  res <- dbGetQuery(
    con,
    "SELECT ('1' || repeat('0', 399))::DECIMAL(400, 0) AS big, ('-1' || repeat('0', 399))::DECIMAL(400, 0) AS small"
  )
  expect_identical(res$big, Inf)
  expect_identical(res$small, -Inf)
})

test_that("a wide DECIMAL reads as the engine casts it to DOUBLE", {
  con <- local_con()

  # at the edges of a double: its largest value, the first decimal past it that rounds to infinity,
  # the smallest subnormal, and a value that underflows to zero
  res <- dbGetQuery(
    con,
    "SELECT x::DECIMAL(700, 330) AS x, x::DECIMAL(700, 330)::VARCHAR::DOUBLE AS d
    FROM (VALUES
      ('17976931348623157' || repeat('0', 292)),
      ('17976931348623158' || repeat('0', 292)),
      ('17976931348623159' || repeat('0', 292)),
      ('-17976931348623159' || repeat('0', 292)),
      ('0.' || repeat('0', 323) || '5'),
      ('-0.' || repeat('0', 323) || '5'),
      ('0.' || repeat('0', 323) || '2'),
      ('0.' || repeat('0', 329) || '1'),
      ('123456789012345678901234567890.123456789012345678901234567890')
    ) t(x)"
  )
  xmax <- .Machine$double.xmax
  denorm <- 2^-1074
  # The nearest double to the last value, spelled so that R reads it exactly.
  # R's own parser is not correctly rounded past 15 digits, and where `long double` is a double, as on macOS arm64,
  # the literal 123456789012345678901234567890 and `as.numeric()` of that text land two doubles away.
  nearest <- 7017705969039166 * 2^44
  expect_identical(
    res$x,
    c(
      xmax,
      xmax,
      Inf,
      -Inf,
      denorm,
      -denorm,
      0,
      0,
      nearest
    )
  )
  expect_identical(res$x, res$d)
})

test_that("a wide DECIMAL reads in pieces", {
  con <- local_con()

  rs <- dbSendQuery(
    con,
    "SELECT CASE WHEN i % 3 = 0 THEN NULL ELSE i END::DECIMAL(60, 3) / 8 AS x FROM range(4500) t(i)"
  )
  withr::defer(dbClearResult(rs))
  pieces <- list(dbFetch(rs, 1000), dbFetch(rs, 2047), dbFetch(rs, -1))
  expect_identical(vapply(pieces, nrow, integer(1)), c(1000L, 2047L, 1453L))
  expected <- (0:4499) / 8
  expected[(0:4499) %% 3 == 0] <- NA
  expect_identical(do.call(rbind, pieces)$x, expected)
})

test_that("a wide DECIMAL reads inside nested types and across chunks", {
  con <- local_con()

  res <- dbGetQuery(
    con,
    "SELECT [1.5::DECIMAL(50, 2), NULL, 2.25] AS l, {'a': 1.5::DECIMAL(50, 2), 'b': NULL::DECIMAL(50, 2)} AS s"
  )
  expect_identical(res$l[[1]], c(1.5, NA, 2.25))
  expect_identical(res$s$a, 1.5)
  expect_identical(res$s$b, NA_real_)

  res <- dbGetQuery(
    con,
    "SELECT CASE WHEN i % 7 = 0 THEN NULL ELSE i END::DECIMAL(50, 2) / 4 AS x FROM range(5000) t(i)"
  )
  expected <- (0:4999) / 4
  expected[(0:4999) %% 7 == 0] <- NA
  expect_identical(res$x, expected)
})

test_that("R values write into a wide DECIMAL", {
  con <- local_con()

  # a parameter
  res <- dbGetQuery(
    con,
    "SELECT typeof(?::DECIMAL(50, 2)) AS t, ?::DECIMAL(50, 2) AS x",
    params = list(1.5, -1.25)
  )
  expect_identical(res$t, "DECIMAL(50,2)")
  expect_identical(res$x, -1.25)

  # text is exact both ways
  digits <- "123456789012345678901234567890123456789012345678.25"
  res <- dbGetQuery(
    con,
    "SELECT ?::DECIMAL(50, 2)::VARCHAR AS x",
    params = list(digits)
  )
  expect_identical(res$x, digits)

  dbWriteTable(
    con,
    "wide",
    data.frame(a = c(1.25, NA, -3), b = c(digits, NA, "-0.5")),
    field.types = c(a = "DECIMAL(50, 2)", b = "DECIMAL(300, 150)")
  )
  dbAppendTable(con, "wide", data.frame(a = 7.5, b = "2"))
  res <- dbGetQuery(
    con,
    "SELECT a, b, a::VARCHAR AS a_text, typeof(a) AS a_type, typeof(b) AS b_type FROM wide"
  )
  expect_identical(res$a, c(1.25, NA, -3, 7.5))
  # the nearest double to `digits`, which `as.numeric()` misses where `long double` is a double, as on macOS arm64
  expect_identical(res$b, c(6086889645997405 * 2^104, NA, -0.5, 2))
  expect_identical(res$a_text, c("1.25", NA, "-3.00", "7.50"))
  expect_identical(unique(res$a_type), "DECIMAL(50,2)")
  expect_identical(unique(res$b_type), "DECIMAL(300,150)")
  expect_identical(
    dbGetQuery(
      con,
      "SELECT b::VARCHAR LIKE ? AS ok FROM wide LIMIT 1",
      params = list(paste0(digits, "%"))
    )$ok,
    TRUE
  )
})

test_that("a database file at the default storage version refuses a wide DECIMAL column", {
  path <- withr::local_tempfile(fileext = ".duckdb")
  con <- dbConnect(duckdb(path))
  withr::defer(dbDisconnect(con, shutdown = TRUE))

  expect_error(
    dbWriteTable(
      con,
      "wide",
      data.frame(a = 1.5),
      field.types = c(a = "DECIMAL(50, 2)")
    )
  )
  expect_false(dbExistsTable(con, "wide"))
  # a wide value that is not stored still reads
  expect_identical(dbGetQuery(con, "SELECT 1.5::DECIMAL(50, 2) AS a")$a, 1.5)
})

test_that("a database file with a newer storage version stores a wide DECIMAL column", {
  path <- withr::local_tempfile(fileext = ".duckdb")
  con <- dbConnect(duckdb(
    path,
    config = list(storage_compatibility_version = "v2.1.0")
  ))
  withr::defer(dbDisconnect(con, shutdown = TRUE))

  dbWriteTable(
    con,
    "wide",
    data.frame(a = c(1.5, NA)),
    field.types = c(a = "DECIMAL(50, 2)")
  )
  expect_identical(dbReadTable(con, "wide")$a, c(1.5, NA))
})

test_that("a wide DECIMAL exports to nanoarrow as decimal256 from output version 1.1", {
  skip_if_not_installed("nanoarrow")
  con <- local_con()
  query <- "SELECT x::DECIMAL(50, 2) AS x FROM (VALUES ('1.5'), (NULL), ('-12345.25')) t(x)"

  # the default output version has no type for it, and the error names the setting to change
  expect_error(
    as.data.frame(dbGetQueryArrow(con, query)),
    "arrow_output_version"
  )

  dbExecute(con, "SET arrow_output_version = '1.1'")
  stream <- dbGetQueryArrow(con, query)
  schema <- nanoarrow::infer_nanoarrow_schema(stream)
  expect_identical(schema$children$x$format, "d:50,2,256")
  expect_identical(as.data.frame(stream)$x, c(1.5, NA, -12345.25))

  # 76 digits is what decimal256 holds
  expect_error(
    as.data.frame(dbGetQueryArrow(con, "SELECT 1.5::DECIMAL(77, 2) AS x"))
  )
})

test_that("a wide DECIMAL goes through Arrow as decimal256", {
  skip_if_not_installed("arrow", "13.0.0")
  con <- local_con()
  # decimal256 is part of Arrow format version 1.1
  dbExecute(con, "SET arrow_output_version = '1.1'")

  tbl <- duckdb_fetch_arrow(dbSendQuery(
    con,
    "SELECT x::DECIMAL(50, 2) AS x FROM (VALUES ('1.5'), (NULL), ('-12345.25')) t(x)",
    arrow = TRUE
  ))
  expect_true(tbl$schema$x$type == arrow::decimal256(50, 2))
  expect_identical(as.data.frame(tbl)$x, c(1.5, NA, -12345.25))

  # 76 digits is what decimal256 holds
  tbl <- duckdb_fetch_arrow(dbSendQuery(
    con,
    "SELECT repeat('9', 76)::DECIMAL(76, 0) AS x",
    arrow = TRUE
  ))
  expect_true(tbl$schema$x$type == arrow::decimal256(76, 0))
  expect_identical(tbl$x$cast(arrow::utf8())$as_vector(), strrep("9", 76))

  expect_error(
    duckdb_fetch_arrow(dbSendQuery(
      con,
      "SELECT 1.5::DECIMAL(77, 2) AS x",
      arrow = TRUE
    ))
  )

  # and back
  tbl <- arrow::arrow_table(
    x = arrow::Array$create(c(
      "1.5",
      NA,
      strrep("9", 48)
    ))$cast(arrow::decimal256(50, 2))
  )
  duckdb_register_arrow(con, "wide_arrow", tbl)
  res <- dbGetQuery(
    con,
    "SELECT x, x::VARCHAR AS text, typeof(x) AS type FROM wide_arrow"
  )
  expect_identical(res$type, rep("DECIMAL(50,2)", 3))
  expect_identical(res$text, c("1.50", NA, paste0(strrep("9", 48), ".00")))
  expect_identical(res$x, c(1.5, NA, 1e48))
})
