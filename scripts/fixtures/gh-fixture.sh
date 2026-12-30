#!/bin/sh
# Deterministic stand-in for the GitHub CLI used by the bridge and UI suites.
# It answers pull-request list/create calls and `gh pr view <number> --json
# mergedAt[,mergeable,headRefOid]` from a state file (lines of
# `<number>=<merged|unmerged|conflicting|head-mismatch>`) and logs each probe.
# The full review probe reports `state` CLOSED for a `<number>.closed=true` line, and
# also `statusCheckRollup` from an optional
# `<number>.checks=<success|failure|pending|none|rerun-success|rerun-failure|workflows|workflows-failing|statuses|untimed>` line (default success), and
# `gh api graphql` review-thread reads answer from `<number>.threads=<count>`
# unresolved threads (default 0), logging `threads <number>` to the call log.
# A `<number>.hide-folder=<path>` line makes the next full review probe move that folder to
# `<path>.hidden` and drop the line, as if it were deleted by hand while the probe ran.
# `gh repo view --json ...MergeAllowed` allows every merge method, or only those
# in a `repo.methods=<squash,merge,rebase>` line, and `gh pr merge <number>
# --<method> ...` logs `merged<TAB><number><TAB>--<method>` to the create log and
# marks the PR merged, unless a `<number>.merge=<message>` line makes it fail with
# that message (logged as `merge-failed`). A merge not pinned with
# `--match-head-commit <current HEAD>` is refused the same way.
# Pull requests opened outside Playhouse are found by branch: `gh pr list --head
# <branch> --state all` answers from a `head.<branch>=<number>` line (state OPEN,
# MERGED when `<number>=merged`, CLOSED when `<number>.closed=true`), and `gh pr
# view <url> --json number,url,state,headRefName` reports that PR the same way;
# both log `detect<TAB><pwd><TAB><args>` to the detect log. `--state open` lists
# (the create path) still answer `[]` and log to the create log.
# A pull request linked by URL alone is read by URL with no checkout: `gh pr view <url>
# --json number,url,state,headRefName,baseRefName,isCrossRepository` answers for any
# `https://github.com/<owner>/<name>/pull/<n>` from the same `head.<branch>=<n>` line, with
# `baseRefName` from a `<n>.base=<branch>` line (else null) and `isCrossRepository` true for
# a `<n>.fork=true` line, and echoes the URL it was given. The review probe and the
# `mergedAt` read also accept that URL in place of the number; outside a Git checkout the
# review probe's head is `refs/heads/<branch>` of the bare repository a `<n>.remote=<path>`
# line names (else `fixture-link-head`). `gh repo clone <owner>/<name> <dest>` clones the
# bare repository a `clone.<owner>/<name>=<path>` line names (logging `clone<TAB><owner>/<name>
# <TAB><dest>` to the detect log), points origin at https://github.com/<owner>/<name>.git and
# rewrites that URL to the bare path with `url.<path>.insteadOf`, so fetches and pushes stay
# local; with no such line it fails as GitHub does for a repository it can't resolve.
# Create calls return sequential fixture PR numbers. Environment:
#   PLAYHOUSE_E2E_GH_STATE_PATH          state file (required)
#   PLAYHOUSE_E2E_GH_CALL_LOG            append-only log of probed PR numbers (required)
#   PLAYHOUSE_E2E_GH_CREATE_LOG          append-only log of list/create calls
#   PLAYHOUSE_E2E_GH_DETECT_LOG          append-only log of branch and URL lookups
#   PLAYHOUSE_E2E_GH_CREATE_FIRST_NUMBER first generated PR number (default 501)
#   PLAYHOUSE_E2E_GH_CREATE_FAILURE_PATH  optional file containing create attempt to fail
#   PLAYHOUSE_E2E_GH_STARTED_DIRECTORY   with EXPECTED_IDS, full probes must all start
#   PLAYHOUSE_E2E_GH_EXPECTED_IDS        before any answers (parallel-probe check)
#   PLAYHOUSE_E2E_GH_REMOTE_REPOSITORY   bare repo whose refs/heads/pr-<n> is the PR head
# The bridge daemon forwards only session environment variables to the
# processes it runs for a CLI request, so a CLI-driven probe cannot deliver the
# PLAYHOUSE_E2E_GH_* configuration. Default to files beside this script; an
# app-process caller (the UI suite) still overrides them through its own env.
script_directory=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
: "${PLAYHOUSE_E2E_GH_STATE_PATH:=$script_directory/state}"
: "${PLAYHOUSE_E2E_GH_CALL_LOG:=$script_directory/calls}"
: "${PLAYHOUSE_E2E_GH_CREATE_LOG:=$script_directory/create-calls}"
: "${PLAYHOUSE_E2E_GH_DETECT_LOG:=$script_directory/detect-calls}"
if [ ! -f "$PLAYHOUSE_E2E_GH_STATE_PATH" ]; then
  echo 'gh fixture requires a state file (PLAYHOUSE_E2E_GH_STATE_PATH or `state` beside the script)' >&2
  exit 2
fi
touch "$PLAYHOUSE_E2E_GH_CREATE_LOG"
# One pull request opened by branch, as JSON: number, url, state, headRefName.
detected_pull_request() {
  number=$1
  branch=$2
  pr_state=OPEN
  if [ "$(awk -F= -v number="$number" '$1 == number { print $2 }' "$PLAYHOUSE_E2E_GH_STATE_PATH")" = merged ]; then
    pr_state=MERGED
  elif [ "$(awk -F= -v key="$number.closed" '$1 == key { print $2 }' "$PLAYHOUSE_E2E_GH_STATE_PATH")" = true ]; then
    pr_state=CLOSED
  fi
  printf '{"number":%s,"url":"https://github.com/playhouse-test/fixture/pull/%s","state":"%s","headRefName":"%s"}' "$number" "$number" "$pr_state" "$branch"
}
if [ "$1" = pr ] && [ "$2" = list ] && [ "$3" = --head ] && [ "$5" = --state ] && [ "$6" = all ]; then
  printf 'detect\t%s\t%s\n' "$PWD" "$*" >> "$PLAYHOUSE_E2E_GH_DETECT_LOG"
  number=$(awk -F= -v key="head.$4" '$1 == key { print $2 }' "$PLAYHOUSE_E2E_GH_STATE_PATH")
  if [ -z "$number" ]; then
    printf '[]\n'
  else
    printf '[%s]\n' "$(detected_pull_request "$number" "$4")"
  fi
  exit 0
fi
# The number of a GitHub pull request URL in any repository, else empty.
url_number() {
  printf '%s' "$1" | sed -n 's|^https://github.com/[^/][^/]*/[^/][^/]*/pull/\([0-9][0-9]*\)$|\1|p'
}
state_value() {
  awk -F= -v key="$1" '$1 == key { print substr($0, length(key) + 2); exit }' "$PLAYHOUSE_E2E_GH_STATE_PATH"
}
head_branch() {
  awk -F= -v number="$1" 'index($1, "head.") == 1 && $2 == number { print substr($1, 6); exit }' "$PLAYHOUSE_E2E_GH_STATE_PATH"
}
if [ "$1" = pr ] && [ "$2" = close ]; then
  number=$(url_number "$3")
  printf 'close %s\n' "$number" >> "$PLAYHOUSE_E2E_GH_CALL_LOG"
  if [ "$(state_value "$number.fail-close")" = true ]; then echo "close failed" >&2; exit 1; fi
  printf '\n%s.closed=true\n' "$number" >> "$PLAYHOUSE_E2E_GH_STATE_PATH"
  exit 0
fi
if [ "$1" = pr ] && [ "$2" = view ] && [ "$5" = state,baseRefName ]; then
  number=$(url_number "$3")
  pr_state=OPEN
  if [ "$(state_value "$number")" = merged ]; then pr_state=MERGED
  elif [ "$(state_value "$number.closed")" = true ]; then pr_state=CLOSED; fi
  printf '{"state":"%s"}\n' "$pr_state"
  exit 0
fi
if [ "$1" = pr ] && [ "$2" = view ] && [ "$4" = --json ] && [ "$5" = number,url,state,headRefName,baseRefName,isCrossRepository ]; then
  printf 'detect\t%s\t%s\n' "$PWD" "$*" >> "$PLAYHOUSE_E2E_GH_DETECT_LOG"
  number=$(url_number "$3")
  branch=$(head_branch "$number")
  if [ -z "$number" ] || [ -z "$branch" ]; then
    echo "GraphQL: Could not resolve to a PullRequest ($3)" >&2
    exit 1
  fi
  pr_state=OPEN
  if [ "$(state_value "$number")" = merged ]; then pr_state=MERGED
  elif [ "$(state_value "$number.closed")" = true ]; then pr_state=CLOSED; fi
  base=$(state_value "$number.base")
  base_json=null
  [ -n "$base" ] && base_json="\"$base\""
  fork=false
  [ "$(state_value "$number.fork")" = true ] && fork=true
  printf '{"number":%s,"url":"%s","state":"%s","headRefName":"%s","baseRefName":%s,"isCrossRepository":%s}\n' "$number" "$3" "$pr_state" "$branch" "$base_json" "$fork"
  exit 0
fi
if [ "$1" = repo ] && [ "$2" = clone ]; then
  printf 'clone\t%s\t%s\n' "$3" "$4" >> "$PLAYHOUSE_E2E_GH_DETECT_LOG"
  bare=$(state_value "clone.$3")
  if [ -z "$bare" ]; then
    echo "GraphQL: Could not resolve to a Repository with the name '$3'." >&2
    exit 1
  fi
  git clone -q "$bare" "$4" || exit 1
  git -C "$4" remote set-url origin "https://github.com/$3.git"
  git -C "$4" config "url.$bare.insteadOf" "https://github.com/$3.git"
  exit 0
fi
if [ "$1" = pr ] && [ "$2" = view ] && [ "$4" = --json ] && [ "$5" = number,url,state,headRefName,baseRefName ]; then
  printf 'detect\t%s\t%s\n' "$PWD" "$*" >> "$PLAYHOUSE_E2E_GH_DETECT_LOG"
  number=$(printf '%s' "$3" | sed -n 's|^https://github.com/playhouse-test/fixture/pull/\([0-9][0-9]*\)$|\1|p')
  branch=$(awk -F= -v number="$number" 'index($1, "head.") == 1 && $2 == number { print substr($1, 6); exit }' "$PLAYHOUSE_E2E_GH_STATE_PATH")
  if [ -z "$number" ] || [ -z "$branch" ]; then
    echo "GraphQL: Could not resolve to a PullRequest ($3)" >&2
    exit 1
  fi
  printf '%s\n' "$(detected_pull_request "$number" "$branch")"
  exit 0
fi
if [ "$1" = pr ] && [ "$2" = list ]; then
  printf 'list\t%s\t%s\n' "$PWD" "$*" >> "$PLAYHOUSE_E2E_GH_CREATE_LOG"
  printf '[]\n'
  exit 0
fi
if [ "$1" = pr ] && [ "$2" = create ]; then
  attempt=$(awk -F '\t' '$1 == "created" || $1 == "failed" { count++ } END { print count + 1 }' "$PLAYHOUSE_E2E_GH_CREATE_LOG")
  failure_attempt=
  if [ -n "${PLAYHOUSE_E2E_GH_CREATE_FAILURE_PATH:-}" ] && [ -f "$PLAYHOUSE_E2E_GH_CREATE_FAILURE_PATH" ]; then
    failure_attempt=$(cat "$PLAYHOUSE_E2E_GH_CREATE_FAILURE_PATH")
  fi
  if [ "$attempt" = "$failure_attempt" ]; then
    printf 'failed\t%s\t%s\n' "$PWD" "$*" >> "$PLAYHOUSE_E2E_GH_CREATE_LOG"
    echo 'fixture GitHub create failure' >&2
    exit 1
  fi
  printf 'create\t%s\t%s\n' "$PWD" "$*" >> "$PLAYHOUSE_E2E_GH_CREATE_LOG"
  count=$(awk -F '\t' '$1 == "created" { count++ } END { print count }' "$PLAYHOUSE_E2E_GH_CREATE_LOG")
  first_number=${PLAYHOUSE_E2E_GH_CREATE_FIRST_NUMBER:-501}
  create_number=$((first_number + count))
  printf 'created\t%s\t%s\n' "$PWD" "$create_number" >> "$PLAYHOUSE_E2E_GH_CREATE_LOG"
  printf 'https://github.com/playhouse-test/fixture/pull/%s\n' "$create_number"
  exit 0
fi
if [ "$1" = repo ] && [ "$2" = view ]; then
  methods=$(awk -F= '$1 == "repo.methods" { print $2 }' "$PLAYHOUSE_E2E_GH_STATE_PATH")
  methods=${methods:-squash,merge,rebase}
  allowed() { case ",$methods," in *",$1,"*) echo true ;; *) echo false ;; esac; }
  printf '{"squashMergeAllowed":%s,"mergeCommitAllowed":%s,"rebaseMergeAllowed":%s}\n' "$(allowed squash)" "$(allowed merge)" "$(allowed rebase)"
  exit 0
fi
if [ "$1" = pr ] && [ "$2" = merge ]; then
  refusal=$(awk -F= -v key="$3.merge" '$1 == key { print $2 }' "$PLAYHOUSE_E2E_GH_STATE_PATH")
  # Like GitHub, refuse a merge that is not pinned to the PR's current head.
  if [ "$5" != --match-head-commit ] || [ "$6" != "$(git rev-parse HEAD)" ]; then
    refusal="Head branch was modified. Review and try the merge again."
  fi
  if [ -n "$refusal" ]; then
    printf 'merge-failed\t%s\t%s\n' "$3" "$4" >> "$PLAYHOUSE_E2E_GH_CREATE_LOG"
    echo "$refusal" >&2
    exit 1
  fi
  printf 'merged\t%s\t%s\n' "$3" "$4" >> "$PLAYHOUSE_E2E_GH_CREATE_LOG"
  awk -F= -v number="$3" 'BEGIN { OFS = "=" } $1 == number { $2 = "merged" } { print }' "$PLAYHOUSE_E2E_GH_STATE_PATH" > "$PLAYHOUSE_E2E_GH_STATE_PATH.tmp"
  mv "$PLAYHOUSE_E2E_GH_STATE_PATH.tmp" "$PLAYHOUSE_E2E_GH_STATE_PATH"
  exit 0
fi
if [ "$1" = api ] && [ "$2" = graphql ]; then
  number=$(printf '%s\n' "$@" | sed -n 's/^number=//p' | head -n 1)
  if ! printf '%s' "$number" | grep -Eq '^[0-9]+$'; then
    echo 'gh fixture graphql call is missing number=<n>' >&2
    exit 2
  fi
  printf 'threads %s\n' "$number" >> "$PLAYHOUSE_E2E_GH_CALL_LOG"
  threads=$(awk -F= -v key="$number.threads" '$1 == key { print $2 }' "$PLAYHOUSE_E2E_GH_STATE_PATH")
  threads=${threads:-0}
  nodes=
  index=0
  while [ "$index" -lt "$threads" ]; do
    nodes="${nodes}${nodes:+,}{\"isResolved\":false}"
    index=$((index + 1))
  done
  printf '{"data":{"repository":{"pullRequest":{"reviewThreads":{"nodes":[%s{"isResolved":true}]}}}}}\n' "${nodes}${nodes:+,}"
  exit 0
fi
# A pull request linked by URL alone is probed by its URL.
link_url=
if [ "$1" = pr ] && [ "$2" = view ] && [ -n "$(url_number "$3")" ]; then
  link_url=$3
  number=$(url_number "$3")
  shift 3
  set -- pr view "$number" "$@"
fi
if [ "$1" != pr ] || [ "$2" != view ] || ! printf '%s' "$3" | grep -Eq '^[0-9]+$' || [ "$4" != --json ]; then
  echo 'Unexpected gh fixture command' >&2
  exit 2
fi
printf '%s\n' "$3" >> "$PLAYHOUSE_E2E_GH_CALL_LOG"
state=$(awk -F= -v number="$3" '$1 == number { print $2 }' "$PLAYHOUSE_E2E_GH_STATE_PATH")
if [ "$5" = mergedAt,url,baseRefName ]; then
  if [ "$state" = merged ]; then
    printf '{"mergedAt":"2026-10-22T00:00:00Z"}\n'
  else
    printf '{"mergedAt":null}\n'
  fi
elif [ "$5" = mergedAt,mergeable,headRefOid,statusCheckRollup,state,url,baseRefName ]; then
  if [ -n "${PLAYHOUSE_E2E_GH_STARTED_DIRECTORY:-}" ] && [ -n "${PLAYHOUSE_E2E_GH_EXPECTED_IDS:-}" ]; then
    touch "$PLAYHOUSE_E2E_GH_STARTED_DIRECTORY/$3"
    parallel=0
    for attempt in $(seq 1 100); do
      parallel=1
      for expected in $PLAYHOUSE_E2E_GH_EXPECTED_IDS; do
        if [ ! -f "$PLAYHOUSE_E2E_GH_STARTED_DIRECTORY/$expected" ]; then parallel=0; fi
      done
      [ "$parallel" = 1 ] && break
      sleep 0.02
    done
    if [ "$parallel" != 1 ]; then echo 'Review pull request probes did not run in parallel' >&2; exit 3; fi
  fi
  if [ -n "$link_url" ] && ! git rev-parse --git-dir >/dev/null 2>&1; then
    remote=$(state_value "$3.remote")
    if [ -n "$remote" ]; then
      head=$(git --git-dir "$remote" rev-parse "refs/heads/$(head_branch "$3")")
    else
      head=fixture-link-head
    fi
  elif [ -n "${PLAYHOUSE_E2E_GH_REMOTE_REPOSITORY:-}" ]; then
    head=$(git --git-dir "$PLAYHOUSE_E2E_GH_REMOTE_REPOSITORY" rev-parse "refs/heads/pr-$3")
  else
    head=$(git rev-parse HEAD)
  fi
  # A folder deleted by hand while this probe runs: moved aside once, after its head was read.
  hide=$(state_value "$3.hide-folder")
  if [ -n "$hide" ] && [ -d "$hide" ]; then
    mv "$hide" "$hide.hidden"
    awk -F= -v key="$3.hide-folder" '$1 != key { print }' "$PLAYHOUSE_E2E_GH_STATE_PATH" > "$PLAYHOUSE_E2E_GH_STATE_PATH.tmp"
    mv "$PLAYHOUSE_E2E_GH_STATE_PATH.tmp" "$PLAYHOUSE_E2E_GH_STATE_PATH"
  fi
  checks=$(awk -F= -v key="$3.checks" '$1 == key { print $2 }' "$PLAYHOUSE_E2E_GH_STATE_PATH")
  case "${checks:-success}" in
    success) rollup='[{"__typename":"CheckRun","name":"fixture-ci","status":"COMPLETED","conclusion":"SUCCESS"}]' ;;
    failure) rollup='[{"__typename":"CheckRun","name":"fixture-ci","status":"COMPLETED","conclusion":"FAILURE"}]' ;;
    pending) rollup='[{"__typename":"CheckRun","name":"fixture-ci","status":"IN_PROGRESS","conclusion":""}]' ;;
    none) rollup='[]' ;;
    rerun-success) rollup='[{"__typename":"CheckRun","name":"fixture-ci","workflowName":"CI","status":"COMPLETED","conclusion":"FAILURE","startedAt":"2026-11-09T10:00:00Z","completedAt":"2026-11-09T10:05:00Z"},{"__typename":"CheckRun","name":"fixture-ci","workflowName":"CI","status":"COMPLETED","conclusion":"SUCCESS","startedAt":"2026-11-09T11:00:00Z","completedAt":"2026-11-09T11:05:00Z"}]' ;;
    rerun-failure) rollup='[{"__typename":"CheckRun","name":"fixture-ci","workflowName":"CI","status":"COMPLETED","conclusion":"FAILURE","startedAt":"2026-11-09T11:00:00Z","completedAt":"2026-11-09T11:05:00Z"},{"__typename":"CheckRun","name":"fixture-ci","workflowName":"CI","status":"COMPLETED","conclusion":"SUCCESS","startedAt":"2026-11-09T10:00:00Z","completedAt":"2026-11-09T10:05:00Z"}]' ;;
    workflows) rollup='[{"__typename":"CheckRun","name":"build","workflowName":"Lint","status":"COMPLETED","conclusion":"FAILURE","startedAt":"2026-11-09T10:00:00Z"},{"__typename":"CheckRun","name":"build","workflowName":"Test","status":"COMPLETED","conclusion":"SUCCESS","startedAt":"2026-11-09T11:00:00Z"}]' ;;
    workflows-failing) rollup='[{"__typename":"CheckRun","name":"build","workflowName":"Lint","status":"COMPLETED","conclusion":"FAILURE","startedAt":"2026-11-09T10:00:00Z"},{"__typename":"CheckRun","name":"build","workflowName":"Test","status":"COMPLETED","conclusion":"FAILURE","startedAt":"2026-11-09T11:00:00Z"}]' ;;
    statuses) rollup='[{"__typename":"StatusContext","context":"ci/legacy","state":"ERROR","createdAt":"2026-11-09T10:00:00Z"},{"__typename":"StatusContext","context":"ci/legacy","state":"SUCCESS","createdAt":"2026-11-09T11:00:00Z"}]' ;;
    untimed) rollup='[{"__typename":"CheckRun","name":"fixture-ci","status":"COMPLETED","conclusion":"FAILURE"},{"__typename":"CheckRun","name":"fixture-ci","status":"COMPLETED","conclusion":"SUCCESS"}]' ;;
    *) echo 'Unexpected gh fixture checks state' >&2; exit 2 ;;
  esac
  pr_state=OPEN
  if [ "$(awk -F= -v key="$3.closed" '$1 == key { print $2 }' "$PLAYHOUSE_E2E_GH_STATE_PATH")" = true ]; then pr_state=CLOSED; fi
  if [ "$state" = head-mismatch ]; then
    printf '{"mergedAt":null,"mergeable":"MERGEABLE","headRefOid":"remote-head-not-pushed","statusCheckRollup":%s,"state":"%s"}\n' "$rollup" "$pr_state"
  elif [ "$state" = merged ]; then
    printf '{"mergedAt":"2026-10-22T00:00:00Z","mergeable":"MERGEABLE","headRefOid":"%s","statusCheckRollup":%s,"state":"MERGED"}\n' "$head" "$rollup"
  elif [ "$state" = conflicting ]; then
    printf '{"mergedAt":null,"mergeable":"CONFLICTING","headRefOid":"%s","statusCheckRollup":%s,"state":"%s"}\n' "$head" "$rollup" "$pr_state"
  else
    printf '{"mergedAt":null,"mergeable":"MERGEABLE","headRefOid":"%s","statusCheckRollup":%s,"state":"%s"}\n' "$head" "$rollup" "$pr_state"
  fi
else
  echo 'Unexpected gh fixture field list' >&2
  exit 2
fi
