# How far total coverage moves between runs on identical code

*What it measures:* the total coverage Codecov reports as `codecov/project` for runs on identical package code,
and which files' line counts differ between such runs.

*When and on what:* 2026-12-28, from GitHub's API for `krlmlr/duckdb-r`:
the `codecov/*` commit statuses on the last 30 commits of `main`, recorded in [`main-statuses.tsv`](main-statuses.tsv),
which names the 15 of them that carry such a status,
and the `codecov/*` check runs on the heads of the open pull requests, recorded in [`pull-request-checks.tsv`](pull-request-checks.tsv).
The statuses date from 2026-11-21 to 2026-12-28.
[`gcov-differences.txt`](gcov-differences.txt) holds the per-file lines `gcov` printed in the smoke job's log
that differ between the job for #224 and the jobs for #288, #291, #228 and #227, in that order.
All five changes are on base 7ba80bc, and Codecov reports "Coverage not affected" for each.
Coverage is computed by `covr::package_coverage()` in the smoke job of [`R-CMD-check.yaml`](/.github/workflows/R-CMD-check.yaml),
on Ubuntu with the release version of R.
This is a tally of API answers and logs, not an R session, so it is not a reprex.

*What it supports:* the threshold of the project status in [`operations/ci/matrix/`](/handbook/operations/ci/matrix/README.md).

## Findings

* **Identical package code reads between 61.65% and 61.72%.**
  The nine pull requests on base 7ba80bc for which Codecov reports "Coverage not affected" read
  61.65, 61.66, 61.67, 61.68, 61.68, 61.69, 61.70, 61.71 and 61.72.
  Commit 7ba80bc itself read 61.66, 61.70, 61.70 and 61.71 over four runs on `main`.
  Commit d74e1fc read 61.66, 61.70, 61.71, 61.71 and 61.71 over five runs,
  commit b4b1a77 read 61.68, 61.70 and 61.71 over three, and commit 77c935c read 61.72 four times and 61.73 once.
* **The largest drop reported for a change without package code is 0.06 points.**
  #288 reads "61.65% (-0.06%) compared to 7ba80bc", and #224 on the same base reads "61.72% (+0.01%)".
  On `main`, 11 of the 29 project statuses are failures, all between -0.01 and -0.06.
* **The package's own files read the same; headers of the vendored engine do not.**
  Among the five runs compared, no line for a file of the package's own in `src/` differs.
  The lines that differ are for headers under `src/duckdb/` whose inline code is compiled into the glue's objects:
  `third_party/fmt/include/fmt/format.h`, `third_party/fast_float/fast_float/fast_float.h`, `third_party/httplib/httplib.hpp`,
  `src/include/duckdb/common/type_util.hpp` and `src/include/duckdb/common/vector_operations/scalar_executor.hpp`.
  Headers of the C++ standard library under `/usr/include` differ too.
* **Open: why these lines differ between runs, and whether the R code's coverage differs too.**
  Neither is established.
  The log does not print coverage per R file, and the job keeps no coverage report as an artifact.

## Replicating

`./collect.sh krlmlr/duckdb-r`, with an authenticated `gh`, writes the two tables afresh.
It needs the network, and the answers change as commits and pull requests arrive:
a rerun on the same day no longer listed #276 and #277, which had left the open pull requests.

`./collect.sh krlmlr/duckdb-r gcov 149335929521 149342157598 149343924288 149336193206 149336027732 > gcov-differences.txt`
compares the smoke job for #224, named first, with those for #288, #291, #228 and #227:
for each pair, the lines `diff` reports between the two jobs' sorted per-file `gcov` lines.
A rerun reproduced the recorded file, and works for as long as GitHub keeps the jobs' logs.
