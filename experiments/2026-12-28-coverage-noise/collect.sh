#!/bin/sh
# Collects what this record holds, with an authenticated `gh` and the repository as argument.
# Run as `sh collect.sh krlmlr/duckdb-r`; the answers change as commits and pull requests arrive.
set -eu
repo=$1

# The `codecov/*` commit statuses on the last 30 commits of `main`.
gh api "repos/$repo/commits?sha=main&per_page=30" \
  --jq '.[] | [.sha, (.parents | map(.sha[0:7]) | join(","))] | @tsv' |
  while IFS="$(printf '\t')" read -r sha parents; do
    gh api "repos/$repo/commits/$sha/statuses?per_page=100" </dev/null \
      --jq '.[] | select(.context | startswith("codecov/")) | [.context, .state, .description, .created_at] | @tsv' |
      awk -v s="$(printf %.7s "$sha")" -v p="$parents" '{ print s "\t" p "\t" $0 }'
  done > main-statuses.tsv

# The `codecov/*` check runs on the heads of the open pull requests.
gh api --paginate "repos/$repo/pulls?state=open&per_page=100" \
  --jq '.[] | [.number, .head.sha, .base.ref] | @tsv' |
  while IFS="$(printf '\t')" read -r number sha base; do
    gh api "repos/$repo/commits/$sha/check-runs?per_page=100" </dev/null \
      --jq '.check_runs[] | select(.name | startswith("codecov/")) | [.name, .conclusion, .output.title, .completed_at] | @tsv' |
      awk -v n="#$number" -v s="$(printf %.7s "$sha")" -v b="$base" '{ print n "\t" s "\t" b "\t" $0 }'
  done > pull-request-checks.tsv

# The per-file lines `gcov` prints in a smoke job's log, for comparing two runs with `diff`.
# Usage: gcov_lines <job id>
gcov_lines() {
  gh api "repos/$repo/actions/jobs/$1/logs" |
    sed -E 's/^[0-9T:.-]+Z //' |
    awk '/^.\/usr\/bin\/gcov/ { g = $2 }
         /^File / { f = $2 }
         /^Lines executed|^No executable/ { print g "\t" f "\t" $0 }' |
    sort
}
