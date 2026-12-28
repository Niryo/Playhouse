# case-contract: test_update_rejects_tampered_release | A release whose manifest is signed by another key is refused at check time, so nothing is offered and the failure is shown with the signature reason. A release whose archive grew after signing is offered but refused at download for its size, and one with a changed byte of the same size is refused for its checksum: each time nothing is staged beside the installed app, the failure is shown with its reason, installing reports there is nothing ready, and the installed app is untouched.
#
# The Electron package's counterpart of installed-cases/: the window's update bar shows the failure
# (update-error) and keeps a refused download offered behind Update failed.
source "$(dirname "${BASH_SOURCE[0]}")/support.sh"

baseline_hash="$(installed_hash)"
offer="$work/public/releases/download/v0.1.11/playhouse-electron-linux-release.json"
archive="$work/public/releases/download/v0.1.11/playhouse-electron_0.1.11_${architecture}.deb"
keep="$work/original-archive.deb"
cp "$archive" "$keep"

assert_failure() {
  local description="$1" pattern="$2"
  if "$cli" update "$description" > "$work/$description-failure.json"; then
    printf 'The updater accepted a corrupt fixture during %s.\n' "$description" >&2
    return 1
  fi
  "$cli" update status | python3 -c '
import json,re,sys
result=json.load(sys.stdin)["result"]
assert result["phase"]=="failed",result
assert re.search(sys.argv[1],result["error"],re.I),result
' "$pattern"
}
visible_error() {
  ui_text update-error | python3 -c 'import re,sys; message=sys.stdin.read(); assert re.search(sys.argv[1],message,re.I),message' "$1"
}
retry_offered() {
  ui_describe update-retry | python3 -c '
import json,sys
d=json.load(sys.stdin)
assert d and d["label"]=="Update failed" and d["text"]=="Update failed" and "Click to try again." in (d["help"] or ""),d'
}
repeat_in_updater() {
  ui_activate update-check-now
  poll 20 ui_text_is update-action 'Update to 0.1.11'
  ui_activate update-action
  poll 60 visible_error "$1"
  # The failed download keeps the release offered behind an Update failed button that retries it.
  poll 15 retry_offered
  ui_help_contains update-retry "$(update_field error)"
  ui_absent update-action
}
assert_uninstalled() {
  test ! -e "$updates/packages/0.1.11.deb"
  nothing_staged 0.1.11
  expect_cli_error no_update update install
  [[ "$(installed_version)" == 0.1.10 ]]
  [[ "$(installed_hash)" == "$baseline_hash" ]]
}

printf 'Tamper 1/3: manifest signed with another Ed25519 key\n'
openssl genpkey -algorithm ED25519 -out "$work/untrusted-private.pem"
python3 -c 'import base64,json,sys; sys.stdout.buffer.write(base64.b64decode(json.load(sys.stdin)["payload"]))' < "$offer" > "$work/signed-payload"
openssl pkeyutl -sign -rawin -inkey "$work/untrusted-private.pem" -in "$work/signed-payload" -out "$work/untrusted-signature"
python3 - "$offer" "$latest" "$work/untrusted-signature" <<'PY'
from pathlib import Path
import base64,json,sys
offer,target,signature=map(Path,sys.argv[1:])
envelope=json.loads(offer.read_text())
envelope["signature"]=base64.b64encode(signature.read_bytes()).decode("ascii")
target.write_text(json.dumps(envelope))
PY
assert_failure check 'signature|signed'
ui_activate update-check-now
poll 25 visible_error 'signature|signed'
ui_absent update-action
ui_absent update-retry
"$cli" update status | python3 -c 'import json,sys; assert json.load(sys.stdin)["result"].get("available") is None'
assert_uninstalled
capture_state wrong-signature update-error

printf 'Tamper 2/3: oversized package after signing\n'
select_offer 0.1.11
[[ "$("$cli" update check | result_field phase)" == available ]]
printf x >>"$archive"
assert_failure download 'size|length|bytes'
repeat_in_updater 'size|length|bytes'
assert_uninstalled
capture_state oversized-package update-retry

printf 'Tamper 3/3: changed byte at the signed size\n'
cp "$keep" "$archive"
python3 - "$archive" <<'PY'
from pathlib import Path
import sys
with Path(sys.argv[1]).open("r+b") as package:
    package.seek(-1,2)
    byte=package.read(1)
    package.seek(-1,2)
    package.write(bytes([byte[0]^1]))
PY
[[ "$("$cli" update check | result_field phase)" == available ]]
assert_failure download 'signed SHA-256|checksum'
repeat_in_updater 'signed SHA-256|checksum'
assert_uninstalled
capture_state changed-digest update-retry
cp "$keep" "$archive"
printf 'Electron Linux installed 1/1: test_update_rejects_tampered_release passed.\n'
