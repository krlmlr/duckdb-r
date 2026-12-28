# Reproducer attempt for duckdb/duckdb-r#3092, synthetic data only.
# Temporary: lives on its own branch, drop before any fix merges.
#
# Usage: Rscript repro.R <workdir> <rows> <fuzz-seconds> [<old-writer-library> ...]
# Runs each variant in its own process under a timeout and prints one verdict word per variant:
# OK, FAULT (the Roaring corruption error of the issue), ERROR (anything else), TIMEOUT.

args <- commandArgs(TRUE)

sql_source <- function(n, batches = 29) {
  # 78 columns: batch, id, 20 sparse DATE columns (~87 % NULL, five NULL patterns), 56 fillers.
  # Only deterministic expressions, so that every writer sees the same rows.
  dates <- vapply(
    1:20,
    function(i) {
      cond <- switch(
        (i %% 5) + 1,
        sprintf("hash(i, %d) %% 1000 < 130", i), # scattered
        sprintf("(i // %d) %% 8 = 0", 50 * i), # regular blocks
        sprintf("hash(i // %d, %d) %% 1000 < 130", 40 * i, i), # random blocks
        sprintf("hash(i // %d, %d) %% 100 < 13", 3 * i + 1, i), # short random runs
        sprintf("(i %% 100000) < 13000 AND hash(i, %d) %% 100 < 95", i) # long runs with holes
      )
      sprintf(
        "CASE WHEN %s THEN DATE '2020-01-01' + (i %% 2000)::INTEGER END AS d%02d",
        cond,
        i
      )
    },
    ""
  )
  fill <- vapply(
    1:56,
    function(i) {
      switch(
        (i %% 4) + 1,
        sprintf("(i * %d) %% 1000 AS f%02d", i, i),
        sprintf(
          "CASE WHEN hash(i, %d) %% 2 = 0 THEN 'v' || (i %% %d) END AS f%02d",
          100 + i,
          10 * i,
          i
        ),
        sprintf(
          "CASE WHEN i %% %d < 3 THEN (hash(i, %d) %% 100000) / 7.0 END AS f%02d",
          i + 3,
          200 + i,
          i
        ),
        sprintf("(i %% %d = 0) AS f%02d", i, i)
      )
    },
    ""
  )
  size <- ceiling(n / batches)
  list(
    select = function(from, to) {
      sprintf(
        "SELECT 'b' || lpad((i // %d)::VARCHAR, 2, '0') AS batch, i AS id, %s, %s FROM range(%d, %d) r(i)",
        size,
        paste(dates, collapse = ", "),
        paste(fill, collapse = ", "),
        from,
        to
      )
    },
    bounds = lapply(seq_len(batches), function(b) {
      c((b - 1) * size, min(b * size, n))
    }),
    names = sprintf("b%02d", seq_len(batches) - 1)
  )
}

sql_migrate <- function(old, names) {
  # The statements of the issue, verbatim apart from the names.
  c(
    "SET threads = 2",
    "SET preserve_insertion_order = false",
    "SET memory_limit = '2GB'",
    sprintf("ATTACH '%s' AS src (READ_ONLY)", old),
    "CREATE TABLE si AS SELECT *, NULL::BOOLEAN AS c1, NULL::VARCHAR AS c2, NULL::INTEGER AS c3 FROM src.t LIMIT 0",
    sprintf(
      "INSERT INTO si SELECT *, NULL, NULL, NULL FROM src.t WHERE batch = '%s'",
      names
    ),
    "DETACH src",
    "CHECKPOINT"
  )
}

sql_verify <- function(table) {
  sprintf(
    "SELECT count(*) AS n, bit_xor(hash(COLUMNS('^(id|d[0-9]+)$'))) FROM %s",
    table
  )
}

classify <- function(status, out) {
  if (identical(status, 124L)) {
    return("TIMEOUT")
  }
  if (any(grepl("Corrupted Roaring segment", out, fixed = TRUE))) {
    return("FAULT")
  }
  if (!identical(status, 0L) || any(grepl("Error", out))) {
    return("ERROR")
  }
  "OK"
}

run_variant <- function(name, command, command_args, timeout, input = NULL) {
  cat(sprintf("\n===== %s =====\n", name))
  t0 <- Sys.time()
  out <- suppressWarnings(
    system2(
      command,
      command_args,
      stdout = TRUE,
      stderr = TRUE,
      timeout = timeout,
      input = input
    )
  )
  status <- attr(out, "status")
  if (is.null(status)) {
    status <- 0L
  }
  writeLines(utils::tail(
    out[
      !grepl(
        "extensions|secrets|Secrets|temporary directory|R session ends|duckdb_storage|Rtmp",
        out
      )
    ],
    60
  ))
  verdict <- classify(as.integer(status), out)
  secs <- round(as.numeric(Sys.time() - t0, units = "secs"))
  cat(sprintf("VERDICT %s: %s (%d s)\n", name, verdict, secs))
  data.frame(
    variant = name,
    verdict = verdict,
    seconds = secs,
    detail = paste(
      utils::tail(grep("rror", out, value = TRUE), 1),
      collapse = ""
    )
  )
}

# Child mode: execute the statements of a file one by one over one connection, as the issue does.
if (identical(args[[1]], "--exec")) {
  lib <- if (identical(args[[2]], "-")) NULL else args[[2]]
  suppressMessages({
    library(DBI)
    library(duckdb, lib.loc = lib)
  })
  con <- dbConnect(
    duckdb::duckdb(),
    args[[3]],
    read_only = identical(args[[5]], "ro")
  )
  cat(
    "writer/reader: duckdb",
    as.character(packageVersion("duckdb", lib.loc = lib)),
    dbGetQuery(con, "PRAGMA platform")[[1]],
    "\n"
  )
  for (stmt in readLines(args[[4]])) {
    if (grepl("^SELECT", stmt)) {
      print(dbGetQuery(con, stmt))
    } else {
      dbExecute(con, stmt)
    }
  }
  dbDisconnect(con, shutdown = TRUE)
  quit(status = 0)
}

# Child mode: fuzz odd-sized appends across checkpoints with run-shaped NULL masks, and compare after a reopen.
if (identical(args[[1]], "--fuzz")) {
  suppressMessages({
    library(DBI)
    library(duckdb)
  })
  dir <- args[[2]]
  secs <- as.numeric(args[[3]])
  set.seed(3092)
  t0 <- Sys.time()
  iter <- 0L
  q <- "SELECT count(*) n, count(d1) a, count(d2) b, count(d3) c, count(b) d, bit_xor(hash(id, d1, d2, d3, b)) h FROM t"
  while (as.numeric(Sys.time() - t0, units = "secs") < secs) {
    iter <- iter + 1L
    f <- file.path(dir, "fuzz.duckdb")
    unlink(c(f, paste0(f, ".wal")))
    # The statements of the current iteration, kept for the record of a failure.
    log <- file.path(dir, "fuzz-last-iteration.sql")
    unlink(log)
    dbExecute <- function(con, sql) {
      cat(sql, ";\n", file = log, append = TRUE)
      DBI::dbExecute(con, sql)
    }
    con <- dbConnect(duckdb::duckdb(), f)
    dbExecute(con, sprintf("SET threads = %d", sample(1:4, 1)))
    if (runif(1) < 0.5) {
      dbExecute(con, "SET preserve_insertion_order = false")
    }
    dbExecute(
      con,
      "CREATE TABLE t (id BIGINT, d1 DATE, d2 DATE, d3 DATE, b BOOLEAN, s VARCHAR)"
    )
    total <- 0
    for (k in seq_len(sample(2:12, 1))) {
      n <- sample(
        c(
          1,
          63,
          64,
          65,
          255,
          257,
          2047,
          2048,
          2049,
          5000,
          60000,
          122880,
          122881,
          300000
        ),
        1
      ) +
        sample(0:70, 1)
      run <- sample(c(2, 7, 30, 64, 100, 256, 500, 2048, 5000), 1)
      p <- sample(c(0.5, 0.87, 0.97, 0.995), 1)
      dbExecute(
        con,
        sprintf(
          "INSERT INTO t SELECT %d + i,
           CASE WHEN hash((%d + i) // %d, 1) %% 1000 >= %d THEN DATE '2020-01-01' + (i %% 999)::INTEGER END,
           CASE WHEN hash((%d + i) // %d, 2) %% 1000 >= %d THEN DATE '2021-01-01' END,
           CASE WHEN (%d + i) %% %d >= %d THEN DATE '2022-01-01' END,
           CASE WHEN hash((%d + i) // %d, 3) %% 1000 >= %d THEN (i %% 3 = 0) END,
           CASE WHEN hash(i // 3, 4) %% 10 < 3 THEN 'x' || (i %% 50) END
         FROM range(%d) r(i)",
          total,
          total,
          run,
          round(1000 * p),
          total,
          max(1, run %/% 3),
          round(1000 * p),
          total,
          run * 8,
          round(run * 8 * p),
          total,
          run,
          round(1000 * p),
          n
        )
      )
      total <- total + n
      if (runif(1) < 0.6) {
        dbExecute(con, "CHECKPOINT")
      }
      if (runif(1) < 0.15) {
        dbExecute(
          con,
          sprintf("DELETE FROM t WHERE id %% %d = 0", sample(3:50, 1))
        )
      }
    }
    expected <- dbGetQuery(con, q)
    dbExecute(con, "CHECKPOINT")
    dbDisconnect(con, shutdown = TRUE)
    con <- dbConnect(duckdb::duckdb(), f, read_only = TRUE)
    if (!identical(expected, dbGetQuery(con, q))) {
      stop("Error: mismatch after reopen in iteration ", iter)
    }
    dbDisconnect(con, shutdown = TRUE)
  }
  cat("fuzz iterations:", iter, "\n")
  quit(status = 0)
}

# Driver.
dir <- normalizePath(args[[1]], winslash = "/", mustWork = TRUE)
n <- as.numeric(args[[2]])
fuzz_secs <- as.numeric(args[[3]])
old_libs <- args[-(1:3)]
old_libs <- old_libs[dir.exists(file.path(old_libs, "duckdb"))]
script <- normalizePath(
  sub("^--file=", "", grep("^--file=", commandArgs(FALSE), value = TRUE)),
  winslash = "/"
)
rscript <- file.path(R.home("bin"), "Rscript")
cli <- Sys.which("duckdb")
path <- function(x) file.path(dir, x)
exec <- function(lib, db, sql_file, mode = "rw") {
  c(script, "--exec", lib, db, sql_file, mode)
}
write_sql <- function(file, stmts) {
  writeLines(stmts, path(file))
  path(file)
}

src <- sql_source(n)
results <- list()
add <- function(...) {
  r <- run_variant(...)
  results[[length(results) + 1]] <<- r
  invisible(r$verdict)
}
# After a FAULT, decode the Roaring segments of the file from its bytes and list the rejected run containers.
decode <- function(verdict, db, table) {
  if (identical(verdict, "FAULT")) {
    add(
      sprintf("decode %s", basename(db)),
      rscript,
      c(sub("repro[.]R$", "decode.R", script), db, table),
      1800
    )
  }
}

# Sources: one written in a single statement, one "aged" by a session per batch (appends across checkpoints).
ctas <- write_sql(
  "source-ctas.sql",
  c(sprintf("CREATE TABLE t AS %s", src$select(0, n)), "CHECKPOINT")
)
add(
  "source-ctas written by R 2.0.1",
  rscript,
  exec("-", path("old-ctas.duckdb"), ctas),
  1800
)
aged <- function(lib, db, label) {
  for (b in seq_along(src$bounds)) {
    stmts <- c(
      "SET threads = 2",
      "SET preserve_insertion_order = false",
      if (b == 1) sprintf("CREATE TABLE t AS %s LIMIT 0", src$select(0, 1)),
      sprintf(
        "INSERT INTO t %s",
        src$select(src$bounds[[b]][[1]], src$bounds[[b]][[2]])
      )
    )
    r <- run_variant(
      sprintf("%s, session %d", label, b),
      rscript,
      exec(lib, db, write_sql("source-aged.sql", stmts)),
      900
    )
    if (r$verdict != "OK") break
  }
  r$variant <- label
  results[[length(results) + 1]] <<- r
}
aged(
  "-",
  path("old-aged.duckdb"),
  "source-aged written by R 2.0.1 (one session per batch)"
)
for (lib in old_libs) {
  version <- as.character(packageVersion("duckdb", lib.loc = lib))
  aged(
    lib,
    path(sprintf("old-%s.duckdb", version)),
    sprintf("source-aged written by R %s", version)
  )
}

sources <- c(ctas = "old-ctas.duckdb", aged = "old-aged.duckdb")
for (lib in old_libs) {
  version <- as.character(packageVersion("duckdb", lib.loc = lib))
  sources[[paste0("aged-", version)]] <- sprintf("old-%s.duckdb", version)
}
verify_t <- write_sql("verify-t.sql", sql_verify("t"))
verify_si <- write_sql("verify-si.sql", sql_verify("si"))
for (s in names(sources)) {
  old <- path(sources[[s]])
  if (!file.exists(old)) {
    next
  }
  migrate <- write_sql(
    sprintf("migrate-%s.sql", s),
    sql_migrate(old, src$names)
  )
  v <- add(
    sprintf("%s: read source with R 2.0.1", s),
    rscript,
    exec("-", old, verify_t, "ro"),
    900
  )
  decode(v, old, "t")
  v <- add(
    sprintf("%s: migrate + CHECKPOINT with R 2.0.1", s),
    rscript,
    exec("-", path(sprintf("new-r-%s.duckdb", s)), migrate),
    1800
  )
  decode(v, old, "t")
  v <- add(
    sprintf("%s: read migrated file with R 2.0.1", s),
    rscript,
    exec("-", path(sprintf("new-r-%s.duckdb", s)), verify_si, "ro"),
    900
  )
  decode(v, path(sprintf("new-r-%s.duckdb", s)), "si")
  if (nzchar(cli)) {
    add(
      sprintf("%s: read source with CLI 2.0.1", s),
      cli,
      c("-readonly", "-bail", old, "-f", verify_t),
      900
    )
    add(
      sprintf("%s: migrate + CHECKPOINT with CLI 2.0.1", s),
      cli,
      c("-bail", path(sprintf("new-cli-%s.duckdb", s))),
      1800,
      input = paste0(readLines(migrate), ";")
    )
    add(
      sprintf("%s: read R-migrated file with CLI 2.0.1", s),
      cli,
      c(
        "-readonly",
        "-bail",
        path(sprintf("new-r-%s.duckdb", s)),
        "-f",
        verify_si
      ),
      900
    )
  }
}
if (fuzz_secs > 0) {
  v <- add(
    "fuzz: odd-sized appends across checkpoints with R 2.0.1",
    rscript,
    c(script, "--fuzz", dir, fuzz_secs),
    fuzz_secs + 600
  )
  decode(v, path("fuzz.duckdb"), "t")
}

results <- do.call(rbind, results)
cat("\n===== verdicts =====\n")
print(
  results[c("variant", "verdict", "seconds")],
  row.names = FALSE,
  right = FALSE
)
summary_file <- Sys.getenv("GITHUB_STEP_SUMMARY", "")
if (nzchar(summary_file)) {
  cat(
    sprintf(
      "### duckdb/duckdb-r#3092 on %s, %s rows\n\n",
      R.version$platform,
      format(n, big.mark = ",")
    ),
    sprintf(
      "- %s: **%s** (%d s) %s\n",
      results$variant,
      results$verdict,
      results$seconds,
      results$detail
    ),
    file = summary_file,
    append = TRUE,
    sep = ""
  )
}
writeLines(
  sprintf("%s\t%s", results$verdict, results$variant),
  path("verdicts.tsv")
)
