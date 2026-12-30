#!/usr/bin/env bash
# Builds, signs and publishes a Playhouse release from this Mac to GitHub
# (Niryo/Playhouse). See docs/release-system.md.
#
#   scripts/release.sh <version> [--notes-file <path>] [--skip-tests] [--dry-run]
#   scripts/release.sh --bump patch|minor|major [...]
#
# Run it from the primary checkout, on master, with a clean tree, after
# scripts/release-setup.sh. --dry-run builds, signs, verifies and packages
# into /tmp/playhouse-release/<version> without tagging or publishing.
# Without --notes-file, the script drafts notes from the changes since the last
# release using Claude Opus or GPT-6 Sol. You review them before anything is built.
set -euo pipefail

repository_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
source "${repository_root}/scripts/app-profile.sh"
playhouse_load_app_profile "${repository_root}"

repository="Niryo/Playhouse"
certificate_name="Playhouse Release Signing"
manifest_key_service="Playhouse Release Manifest Key"
manifest_key_account="playhouse-release"
feed_url="https://github.com/${repository}/releases/latest/download/playhouse-electron-release.json"

die() { printf 'release: %s\n' "$*" >&2; exit 1; }
step() { printf '\n==> %s\n' "$*"; }

version=""
bump=""
notes_file=""
skip_tests=false
dry_run=false
while [[ $# -gt 0 ]]; do
  case "$1" in
    --bump) bump="${2:?--bump needs patch, minor or major}"; shift 2 ;;
    --notes-file) notes_file="${2:?--notes-file needs a path}"; shift 2 ;;
    --skip-tests) skip_tests=true; shift ;;
    --dry-run) dry_run=true; shift ;;
    -h|--help) sed -n '2,18p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    -*) die "unknown option $1" ;;
    *) [[ -z "${version}" ]] || die "only one version"; version="${1#v}"; shift ;;
  esac
done

semver() { [[ "$1" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; }
newer() { # newer A B: A > B
  python3 -c 'import sys; a, b = (tuple(map(int, v.split("."))) for v in sys.argv[1:]); sys.exit(0 if a > b else 1)' "$1" "$2"
}

step "Preflight"
[[ "${PLAYHOUSE_PROFILE_KIND}" == "primary" ]] || die "run this from the primary checkout, not a linked worktree; releases use the com.playhouse.app bundle identifier."
[[ "$(uname -m)" == "arm64" ]] || die "releases are Apple Silicon builds; run this on an arm64 Mac."
command -v gh >/dev/null || die "the GitHub CLI (gh) is required."
gh auth status >/dev/null 2>&1 || die "gh is not signed in; run gh auth login."
branch="$(git -C "${repository_root}" branch --show-current)"
[[ "${branch}" == "master" ]] || die "release from master (on ${branch})."
[[ -z "$(git -C "${repository_root}" status --porcelain)" ]] || die "the working tree has changes; commit or remove them first."
git -C "${repository_root}" fetch --quiet origin master --tags
[[ "$(git -C "${repository_root}" rev-parse HEAD)" == "$(git -C "${repository_root}" rev-parse origin/master)" ]] \
  || die "master is not at origin/master; push or pull first."

latest_release() {
  local tag count
  if tag="$(gh release view --repo "${repository}" --json tagName --jq .tagName)" && [[ -n "$tag" ]]; then
    semver "${tag#v}" || die "unexpected latest release tag: ${tag}"
    printf '%s' "${tag#v}"
    return
  fi
  # Only an empty published release list permits a first release without an upgrade test.
  count="$(gh release list --repo "${repository}" --exclude-drafts --exclude-pre-releases --limit 1 --json tagName --jq length)"
  [[ "$count" == 0 ]] || die "could not identify the latest release."
}
latest="$(latest_release)"
if [[ -n "${bump}" ]]; then
  [[ -z "${version}" ]] || die "pass a version or --bump, not both."
  base="${latest:-0.0.0}"
  semver "${base}" || die "the latest release ${base} isn't a semantic version."
  IFS=. read -r major minor patch <<< "${base}"
  case "${bump}" in
    major) version="$((major + 1)).0.0" ;;
    minor) version="${major}.$((minor + 1)).0" ;;
    patch) version="${major}.${minor}.$((patch + 1))" ;;
    *) die "--bump takes patch, minor or major." ;;
  esac
fi
[[ -n "${version}" ]] || die "pass a version (for example 0.1.0) or --bump."
semver "${version}" || die "${version} isn't a semantic version (x.y.z)."
if [[ -n "${latest}" ]]; then
  newer "${version}" "${latest}" || die "${version} isn't newer than the latest release ${latest}."
elif newer 0.1.0 "${version}"; then
  die "the first release is 0.1.0 or later (got ${version})."
fi
tag="v${version}"
git -C "${repository_root}" rev-parse -q --verify "refs/tags/${tag}" >/dev/null && die "tag ${tag} already exists."

public_key="$(sed -n 's/.*static let publicKey = "\([^"]*\)".*/\1/p' "${repository_root}/Playhouse/Core/Bridge/ReleaseSigningKey.swift")"
[[ -n "${public_key}" ]] || die "Playhouse/Core/Bridge/ReleaseSigningKey.swift has no key; run scripts/release-setup.sh and commit it."
security find-identity -v -p codesigning | grep -q "\"${certificate_name}\"" \
  || die "no \"${certificate_name}\" certificate; run scripts/release-setup.sh."
printf 'Reading the manifest signing key from the keychain (macOS may ask to allow it)...\n'
release_key="$(security find-generic-password -s "${manifest_key_service}" -a "${manifest_key_account}" -w)" \
  || die "no \"${manifest_key_service}\" keychain item; run scripts/release-setup.sh."
unset PLAYHOUSE_RELEASE_PRIVATE_KEY
[[ "$(PLAYHOUSE_RELEASE_PRIVATE_KEY="$release_key" "${repository_root}/scripts/release-tool.sh" public-key)" == "${public_key}" ]] \
  || die "the keychain's manifest key doesn't match ReleaseSigningKey.swift."

draft_notes() {
  if [[ -n "${latest}" ]] && git -C "${repository_root}" rev-parse -q --verify "refs/tags/v${latest}" >/dev/null; then
    printf 'Drafting release notes from the changes since v%s...\n' "${latest}"
    if ! "${repository_root}/scripts/release-notes.sh" "v${latest}" "${repository}" > "$1"; then
      : > "$1"
      printf '\nerror: Could not draft the release notes (see above).\n' >&2
      printf 'Fix the cause and [r]egenerate, or [e]dit to write them yourself. Commits since v%s:\n' "${latest}" >&2
      git -C "${repository_root}" log --no-merges --format='  %s' "v${latest}..HEAD" >&2
    fi
  else
    printf -- 'First release of Playhouse.\n' > "$1"
  fi
}

if [[ -z "${notes_file}" ]]; then
  [[ -t 0 && -t 1 ]] || die "run from a terminal to review the drafted notes, or pass --notes-file."
  notes_file="$(mktemp)"
  draft_notes "${notes_file}"
  # Review the notes before they are signed into the release.
  while true; do
    printf '\n----- Release notes for %s -----\n' "${version}"
    cat "${notes_file}"
    printf -- '---------------------------------\n'
    read -r -p "Use these notes? [y]es, [e]dit, [r]egenerate, [a]bort: " answer
    case "${answer}" in
      y|Y|yes) [[ -n "$(tr -d '[:space:]' < "${notes_file}")" ]] && break; printf 'The notes are empty; [r]egenerate or [e]dit them.\n' ;;
      e|E|edit) "${VISUAL:-${EDITOR:-vi}}" "${notes_file}" || die "the notes editor exited with an error." ;;
      r|R|regenerate) draft_notes "${notes_file}" ;;
      a|A|abort) die "aborted; nothing was built or published." ;;
      *) printf 'Answer y, e, r or a.\n' ;;
    esac
  done
fi
[[ -s "${notes_file}" ]] || die "the release notes are empty."

# A rollback restores the app, not its data, so the store must stay readable by
# the previous release.
model_files=(Playhouse/Core/Storage/BoardTask.swift Playhouse/Core/Storage/ConversationSubject.swift)
if [[ -n "${latest}" ]] && git -C "${repository_root}" rev-parse -q --verify "refs/tags/v${latest}" >/dev/null \
  && ! git -C "${repository_root}" diff --quiet "v${latest}" HEAD -- "${model_files[@]}"; then
  printf 'warning: the task store models changed since %s (%s).\n' "v${latest}" "${model_files[*]}" >&2
  printf 'warning: make sure Playhouse %s can still read data that %s writes, or a rollback loses it.\n' "${latest}" "${version}" >&2
fi
printf 'Releasing Playhouse %s (latest: %s)%s\n' "${version}" "${latest:-none}" "$(${dry_run} && printf ' — dry run')"

if ! ${skip_tests}; then
  step "Running the bridge test suite"
  "${repository_root}/scripts/test-e2e.sh"
fi

commit="$(git -C "${repository_root}" rev-parse HEAD)"
build_number="$(git -C "${repository_root}" rev-list --count HEAD)"
output="/tmp/playhouse-release/${version}"
derived_data="${output}/DerivedData"
rm -rf "${output}"
mkdir -p "${output}"

step "Building Release (arm64), build ${build_number}"
CONFIGURATION=Release bash "$repository_root/scripts/build-bridge.sh" "$derived_data"
app="$derived_data/Playhouse.app"
  electron_root="${repository_root}/app"
  (cd "${electron_root}" && corepack pnpm install --frozen-lockfile && node node_modules/electron/install.js && PLAYHOUSE_TEST_BUILD=0 corepack pnpm build)
  (cd "${electron_root}" && PLAYHOUSE_BIN="${app}/Contents/MacOS" PLAYHOUSE_VERSION="${version}" \
    PLAYHOUSE_BUILD_NUMBER="${build_number}" PLAYHOUSE_GIT_COMMIT="${commit}" PLAYHOUSE_RELEASE_CHANNEL=stable \
    PLAYHOUSE_ELECTRON_SIGNING_IDENTITY="${certificate_name}" \
    corepack pnpm exec electron-builder --config electron-builder.cjs --mac --arm64 --dir \
      -c.directories.output="${output}/electron")
  electron_app="${output}/Playhouse.app"
  ditto "${output}/electron/mac-arm64/Playhouse.app" "${electron_app}"
  codesign --verify --strict --deep --verbose=2 "${electron_app}"
  reported="$("${electron_app}/Contents/MacOS/playhouse-cli" version)"
  python3 - "${reported}" "${version}" "${build_number}" "${commit}" <<'PY'
import json, sys
result = json.loads(sys.argv[1])["result"]
expected = {"version": sys.argv[2], "build": sys.argv[3], "commit": sys.argv[4], "channel": "stable", "bundleIdentifier": "com.playhouse.electron"}
wrong = {key: (result.get(key), value) for key, value in expected.items() if result.get(key) != value}
if wrong:
    sys.exit(f"release: the app's CLI reports {wrong}")
PY
  verification="$("${electron_app}/Contents/MacOS/playhouse-cli" update verify-bundle --bundle "${electron_app}" --version "${version}")" \
    || die "the app's own update check rejects the build: ${verification}"
python3 -c 'import json,sys; sys.exit(0 if json.loads(sys.argv[1])["result"]["certificateSHA256"] else "release: missing signing certificate")' "$verification"
if [[ -n "${latest}" ]]; then
  step "Checking the task store upgrade from v${latest} with the packaged app"
  python3 "${repository_root}/scripts/test-release-upgrade.py" "${repository}" "${latest}" "${public_key}" "${electron_app}"
fi
step "Packaging"
archive_name="Playhouse-${version}.zip"
archive="${output}/${archive_name}"
ditto -c -k --keepParent "${electron_app}" "${archive}"
python3 - "${output}/release-info.json" "${version}" "${build_number}" "${commit}" "${notes_file}" "${archive}" "${repository}" "${tag}" <<'PY'
import datetime, hashlib, json, sys
from pathlib import Path
path, version, build, commit, notes, archive, repository, tag = sys.argv[1:]
data = Path(archive).read_bytes()
info = {
    "version": version,
    "build": build,
    "commit": commit,
    "publishedAt": datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"),
    "minimumSystemVersion": "14.0",
    "architecture": "arm64",
    "notes": Path(notes).read_text(encoding="utf-8").strip(),
    "asset": {
        "name": Path(archive).name,
        "url": f"https://github.com/{repository}/releases/download/{tag}/{Path(archive).name}",
        "size": len(data),
        "sha256": hashlib.sha256(data).hexdigest(),
    },
}
Path(path).write_text(json.dumps(info, indent=2, sort_keys=True), encoding="utf-8")
PY
  PLAYHOUSE_RELEASE_PRIVATE_KEY="$release_key" "${repository_root}/scripts/release-tool.sh" sign "${output}/release-info.json" > "${output}/playhouse-electron-release.json"
release_assets=("$archive" "$output/playhouse-electron-release.json")
unset release_key
ls -lh "${release_assets[@]}"

if ${dry_run}; then
  printf '\nDry run done; nothing was tagged or published. Artifacts are in %s\n' "${output}"
  exit 0
fi

step "Publishing ${tag}"
current_latest="$(latest_release)"
[[ "${current_latest}" == "${latest}" ]] || die "the latest release changed during the build; restart the release."
git -C "${repository_root}" tag -a "${tag}" -m "Playhouse ${version}"
git -C "${repository_root}" push origin "${tag}"
# A draft first, so the latest-release feed never points at a release whose
# files are still uploading.
gh release create "${tag}" --repo "${repository}" --draft --verify-tag \
  --title "Playhouse ${version}" --notes-file "${notes_file}" \
  "${release_assets[@]}"
gh release edit "${tag}" --repo "${repository}" --draft=false --latest

step "Checking the public feed"
for attempt in 1 2 3 4 5 6; do
  served="$(curl -fsSL "${feed_url}" 2>/dev/null || true)"
  if python3 - "${served}" "${version}" <<'PY' 2>/dev/null
import base64, json, sys
sys.exit(0 if json.loads(base64.b64decode(json.loads(sys.argv[1])["payload"]))["version"] == sys.argv[2] else 1)
PY
  then
    printf 'Published Playhouse %s: https://github.com/%s/releases/tag/%s\n' "${version}" "${repository}" "${tag}"
    exit 0
  fi
  sleep 10
done
die "the release is published, but ${feed_url} doesn't serve ${version} yet; check the release page."
