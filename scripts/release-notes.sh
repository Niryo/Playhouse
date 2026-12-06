#!/usr/bin/env bash
# Drafts user-facing release notes for scripts/release.sh with Claude Opus.
#
#   scripts/release-notes.sh <previous-tag> [<repository>]
#
# Collects every non-merge commit in <previous-tag>..HEAD with its message, the
# files it changed and, for subjects ending in "(#123)", that pull request's
# description from GitHub. Sends all of it to the latest Claude Opus through the
# installed Claude Code CLI (`claude -p`, using its existing sign-in) and prints
# short, product-style notes of only the major new features and fixes, under
# "What's new" and "Fixes", on stdout.
# Retries once, then exits non-zero with Claude's error when the CLI is missing or
# fails.
set -euo pipefail

since="${1:?usage: release-notes.sh <previous-tag> [<repository>]}"
repository="${2:-Niryo/Playhouse}"
repository_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
model="${PLAYHOUSE_RELEASE_NOTES_MODEL:-opus}"   # the CLI's alias for the latest Opus
max_pr_chars=4000

command -v claude >/dev/null || { printf 'release-notes: the Claude Code CLI (claude) is not installed.\n' >&2; exit 1; }

changes="$(mktemp)"
trap 'rm -f "${changes}"' EXIT

commits=()
while IFS= read -r hash; do commits+=("${hash}"); done \
  < <(git -C "${repository_root}" log --no-merges --reverse --format='%H' "${since}..HEAD")
[[ ${#commits[@]} -gt 0 ]] || { printf 'release-notes: no commits since %s.\n' "${since}" >&2; exit 1; }

for hash in "${commits[@]}"; do
  subject="$(git -C "${repository_root}" log -1 --format='%s' "${hash}")"
  {
    printf '=== Commit: %s\n' "${subject}"
    body="$(git -C "${repository_root}" log -1 --format='%b' "${hash}" | grep -viE '^(co-authored-by|signed-off-by):' || true)"
    [[ -z "${body//[[:space:]]/}" ]] || printf '%s\n' "${body}"
    printf -- '--- Files changed:\n'
    git -C "${repository_root}" show --stat=200 --format= "${hash}" | sed '$d'
    if [[ "${subject}" =~ \(#([0-9]+)\)$ ]]; then
      pr_body="$(gh pr view "${BASH_REMATCH[1]}" --repo "${repository}" --json body --jq .body 2>/dev/null || true)"
      if [[ -n "${pr_body}" ]]; then
        printf -- '--- Pull request description:\n%s\n' "${pr_body:0:${max_pr_chars}}"
      fi
    fi
    printf '\n'
  } >> "${changes}"
done

read -r -d '' system_prompt <<'PROMPT' || true
You write the product release notes for Playhouse, a macOS app for running and managing AI coding agents (Claude, Codex and OpenCode) on a task board.

You receive every change merged since the previous release: commit messages, changed files and pull request descriptions. These are written by and for developers. Turn them into the short "What's new" notes that end users read in the app, the way a polished consumer app announces an update. The reader is a user of the app, not a contributor to it.

What to include:
- Only the headline changes: major new features and fixes for bugs that really got in users' way. Ask of every change: would a typical user be glad to hear about this, because it lets them do something new, changes how they work, or fixes something that disrupted their work? When in doubt, leave it out.
- Leave out everything else, even when users can see it: visual polish, styling, spacing, icons, copy changes, small tweaks to existing dialogs, buttons, menus or settings, controls shown or hidden in edge cases, rare or cosmetic glitches, performance tweaks nobody would notice, and all refactoring, tests, CI, build or release tooling, documentation and internal changes.
- Merge related changes into one item. Aim for 1 to 3 features and 0 to 2 fixes; never more than 5 items in total. A short list of big things is better than a complete one.

How to write it:
- Speak to the user about what they can do now ("You can now...", "Tasks now..."), in warm, confident, plain language. Describe the benefit, not the implementation.
- Never mention pull requests, PR or issue numbers, commits, branches, file, class or function names, tests, "tasks completed", internal component names, or anything else that sounds like a changelog for developers. Don't start items with "Added", "Implemented", "Refactored" or "Fixed an issue where". Name a provider (Claude, Codex, OpenCode) only when the change is specific to it.
- Give each item a short title of two to five words, then a colon, then one sentence (two at most) that explains it.

Output exactly this plain-text layout and nothing else: no title, preamble, version number, closing remark, Markdown headings, bold, links or code fences, because the app shows the notes as plain text.

What's new
• <Title>: <one or two sentences>
• <Title>: <one or two sentences>

Fixes
• <Title>: <one sentence>

Leave out a section, heading included, when it has no items, and separate the two sections with one blank line. If nothing qualifies at all, output exactly: "Bug fixes and performance improvements."
PROMPT

# Run outside the repository so project instructions and settings aren't loaded.
cd "${TMPDIR:-/tmp}"
errors="$(mktemp)"
trap 'rm -f "${changes}" "${errors}"' EXIT
notes=""
for attempt in 1 2; do
  if notes="$(claude -p --model "${model}" --tools "" --no-session-persistence --strict-mcp-config \
      --setting-sources "" --system-prompt "${system_prompt}" < "${changes}" 2> "${errors}")" \
    && [[ -n "${notes//[[:space:]]/}" ]]; then
    break
  fi
  printf 'release-notes: claude attempt %s failed%s\n' "${attempt}" "$([[ -s "${errors}" ]] && printf ':' || printf ' with no error output.')" >&2
  sed 's/^/  /' "${errors}" >&2
  printf '%s\n' "${notes}" | head -5 | sed 's/^/  stdout: /' >&2
  notes=""
done
[[ -n "${notes}" ]] || { printf 'release-notes: Claude could not draft the notes (is `claude` on PATH and signed in?).\n' >&2; exit 1; }
printf '%s\n' "${notes}"
