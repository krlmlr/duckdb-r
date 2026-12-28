#!/usr/bin/env bash
# Collects what this record holds, with an authenticated `gh`.
# `./collect.sh <repo>` writes the two tables; the answers change as commits and pull requests arrive.
# `./collect.sh <repo> gcov <reference job id> <job id>...` prints, for each further smoke job,
# the per-file `gcov` lines of its log that differ from the reference job's.
set -euo pipefail
repo=$1
tab=$'\t'

# The per-file lines `gcov` prints in a smoke job's log.
gcov_lines() {
  gh api "repos/$repo/actions/jobs/$1/logs" |
    sed -E 's/^[0-9T:.-]+Z //' |
    awk '/^.\/usr\/bin\/gcov/ { g = $2 }
         /^File / { f = $2 }
         /^Lines executed|^No executable/ { print g "\t" f "\t" $0 }' |
    sort
}

if [ "${2-}" = gcov ]; then
  reference=$3
  shift 3
  dir=$(mktemp -d)
  gcov_lines "$reference" > "$dir/reference"
  for job in "$@"; do
    gcov_lines "$job" > "$dir/other"
    echo "== job $reference (<) against job $job (>)"
    # `diff` exits with 1 when the files differ, which is the expected case.
    { diff "$dir/reference" "$dir/other" || true; } | { grep '^[<>]' || true; }
  done
  exit 0
fi

# The `codecov/*` commit statuses on the last 30 commits of `main`.
gh api "repos/$repo/commits?sha=main&per_page=30" \
  --jq '.[] | [.sha, (.parents | map(.sha[0:7]) | join(","))] | @tsv' |
  while IFS=$tab read -r sha parents; do
    gh api "repos/$repo/commits/$sha/statuses?per_page=100" </dev/null \
      --jq '.[] | select(.context | startswith("codecov/")) | [.context, .state, .description, .created_at] | @tsv' |
      awk -v s="${sha:0:7}" -v p="$parents" '{ print s "\t" p "\t" $0 }'
  done > main-statuses.tsv

# The `codecov/*` check runs on the heads of the open pull requests.
gh api --paginate "repos/$repo/pulls?state=open&per_page=100" \
  --jq '.[] | [.number, .head.sha, .base.ref] | @tsv' |
  while IFS=$tab read -r number sha base; do
    gh api "repos/$repo/commits/$sha/check-runs?per_page=100" </dev/null \
      --jq '.check_runs[] | select(.name | startswith("codecov/")) | [.name, .conclusion, .output.title, .completed_at] | @tsv' |
      awk -v n="#$number" -v s="${sha:0:7}" -v b="$base" '{ print n "\t" s "\t" b "\t" $0 }'
  done > pull-request-checks.tsv
