# Diagnostic for duckdb/duckdb-r#3092: decode the Roaring segments of one table straight from the
# database file and report every run container that the reader of duckdb 2.0.1 rejects.
# Prints the run positions inside the offending 2048-row containers only: NULL positions for a validity segment,
# positions of FALSE for a BOOLEAN data segment.
# Usage: Rscript decode.R <database file> <table> [<column> ...]
args <- commandArgs(TRUE)
suppressMessages({
  library(DBI)
  library(duckdb)
})
con <- dbConnect(duckdb::duckdb(), args[[1]], read_only = TRUE)
cat(
  "duckdb",
  as.character(packageVersion("duckdb")),
  dbGetQuery(con, "PRAGMA platform")[[1]],
  "\n"
)
block_size <- dbGetQuery(con, "CALL pragma_database_size()")$block_size[[1]]
info <- dbGetQuery(
  con,
  sprintf(
    "SELECT row_group_id, column_name, segment_id, start, count, block_id, block_offset
   FROM pragma_storage_info('%s') WHERE compression = 'Roaring' ORDER BY ALL",
    args[[2]]
  )
)
if (length(args) > 2) {
  info <- info[info$column_name %in% args[-(1:2)], ]
}
dbDisconnect(con, shutdown = TRUE)
info$nulls <- NA_real_

u <- function(x) as.numeric(x) # raw -> 0..255
unpack <- function(bytes, n, width) {
  # little-endian, least significant bit first
  bits <- as.integer(rawToBits(bytes))
  vapply(
    seq_len(n),
    function(j) {
      sum(bits[(j - 1) * width + seq_len(width)] * 2^(seq_len(width) - 1))
    },
    0
  )
}
align <- function(pos, a) ceiling(pos / a) * a
f <- file(args[[1]], "rb")
bad <- 0
containers <- 0
nulls_total <- 0
for (r in seq_len(nrow(info))) {
  s <- info[r, ]
  seek(f, 3 * 4096 + s$block_id * block_size + 8 + s$block_offset)
  seg <- readBin(f, "raw", min(block_size - 8 - s$block_offset, 70000))
  meta_off <- sum(u(seg[1:8]) * 256^(0:7))
  body <- seg[-(1:8)]
  n <- ceiling(s$count / 2048)
  meta <- body[(meta_off + 1):length(body)]
  types <- unpack(meta[seq_len(ceiling(n / 32) * 8)], n, 2)
  is_run <- types >= 2
  mpos <- ceiling(n / 32) * 8
  n_runs <- sum(is_run)
  run_sizes <- if (n_runs) {
    unpack(meta[mpos + seq_len(ceiling(n_runs / 32) * 28)], n_runs, 7)
  } else {
    numeric()
  }
  mpos <- mpos + ceiling(n_runs / 32) * 28
  cards <- u(meta[mpos + seq_len(n - n_runs)])
  pos <- 0
  ri <- 0
  ci <- 0
  seg_nulls <- 0
  for (i in seq_len(n)) {
    size <- min(s$count - (i - 1) * 2048, 2048)
    containers <- containers + 1
    if (is_run[[i]]) {
      ri <- ri + 1
      k <- run_sizes[[ri]]
      if (k < 4) {
        pos <- align(pos, 4)
        v <- u(body[pos + seq_len(4 * k)])
        pos <- pos + 4 * k
        start <- v[seq(1, by = 4, length.out = k)] +
          256 * v[seq(2, by = 4, length.out = k)]
        len <- v[seq(3, by = 4, length.out = k)] +
          256 * v[seq(4, by = 4, length.out = k)]
        end <- start + 1 + len
        max_end <- rep(size, k)
        if (k) {
          max_end[[k]] <- size + 1
        }
        ok <- all(start >= c(0, end[-k])[seq_len(k)]) &&
          all(start < size) &&
          all(end <= max_end)
        kind <- "uncompressed"
        counts <- NULL
      } else {
        counts <- u(body[pos + 1:8])
        v <- u(body[pos + 8 + seq_len(2 * k)])
        pos <- pos + 8 + 2 * k
        base <- c(rep(0:7, counts), rep(8, 2 * k))[seq_len(2 * k)] * 256
        start <- (base + v)[seq(1, by = 2, length.out = k)]
        end <- (base + v)[seq(2, by = 2, length.out = k)]
        ok <- all(end > start) &&
          all(end <= size) &&
          all(start >= c(0, end[-k]))
        kind <- "compressed"
      }
      seg_nulls <- seg_nulls + sum(pmin(end, size) - pmin(start, size))
      if (!ok) {
        bad <- bad + 1
        cat(sprintf(
          "REJECTED: row group %d, column %s (%s), segment %d (rows %d), container %d of %d (rows %d), %s runs, claimed %d\n",
          s$row_group_id,
          s$column_name,
          s$segment_type,
          s$segment_id,
          s$count,
          i - 1,
          n,
          size,
          kind,
          k
        ))
        if (!is.null(counts)) {
          cat(
            "  entries per 256 rows:",
            counts,
            " (sum",
            sum(counts),
            "of",
            2 * k,
            ")\n"
          )
        }
        cat("  [start, end):", paste0("[", start, ",", end, ")"), "\n")
        cat("  raw bytes:", v, "\n")
      }
    } else {
      ci <- ci + 1
      card <- cards[[ci]]
      if (card == 249) {
        pos <- align(pos, 8)
        words <- ceiling(size / 64)
        bits <- as.integer(rawToBits(body[pos + seq_len(8 * words)]))[seq_len(
          size
        )]
        seg_nulls <- seg_nulls + sum(bits == 0)
        pos <- pos + 8 * words
      } else {
        if (card < 8) {
          pos <- align(pos, 2) + 2 * card
        } else {
          pos <- pos + 8 + card
        }
        seg_nulls <- seg_nulls + if (types[[i]] == 1) card else size - card
      }
    }
  }
  info$nulls[r] <- seg_nulls
  nulls_total <- nulls_total + seg_nulls
}
close(f)
cat(sprintf(
  "%d Roaring segments, %d containers, %d rejected run containers, %.0f NULLs decoded\n",
  nrow(info),
  containers,
  bad,
  nulls_total
))
if (nzchar(Sys.getenv("DECODE_OUT"))) {
  write.csv(info, Sys.getenv("DECODE_OUT"), row.names = FALSE)
}
