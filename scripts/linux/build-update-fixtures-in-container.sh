#!/usr/bin/env bash
# Make three actual packages with an isolated signing key and loopback feed.
set -euo pipefail

scratch="$1"
architecture="$(dpkg --print-architecture)"
flags=()
if [[ "$architecture" == amd64 ]]; then flags+=(--amd64-fixture); fi
package="${2:-playhouse-electron}"
case "$package" in
  playhouse-electron)
    root=usr/lib/playhouse-electron; application=usr/lib/playhouse-electron/playhouse-electron
    manifest=playhouse-electron-linux-release.json ;;
  *) exit 2 ;;
esac
mkdir -p /work /fixtures/public /fixture-keys
chmod 700 /fixture-keys
tar -C /src --exclude='Playhouse/.build' --exclude='Playhouse/.swiftpm' -cf - Playhouse Vendor |
  tar -C /work -xf -
cd /work/Playhouse
openssl genpkey -algorithm ED25519 -out /fixture-keys/signing.pem
openssl req -new -newkey rsa:2048 -nodes -keyout /fixtures/server-key.pem -x509 -days 7 -sha256 \
  -out /fixtures/server-cert.pem -subj '/CN=Playhouse Linux Update Fixture' \
  -addext 'subjectAltName=IP:127.0.0.1' -addext 'extendedKeyUsage=serverAuth'
chmod 600 /fixtures/server-key.pem

cp -R /electron-inputs /work/fixture-inputs
python3 - <<'PY'
import base64
import os
from pathlib import Path
import re
import subprocess

if os.environ.get("PLAYHOUSE_AMD64_FIXTURE") == "1":
    assert subprocess.check_output(["dpkg", "--print-architecture"]).strip() == b"amd64"
    for filename, original, replacement in [
        ("LinuxPackageRelease", 'static let architecture = "arm64"', 'static let architecture = "amd64"'),
        ("UpdateCore", '"x86_64"', '"amd64"'),
    ]:
        path = Path(f"Core/Bridge/{filename}.swift")
        source = path.read_text()
        assert source.count(original) == 1
        path.write_text(source.replace(original, replacement))

der = subprocess.check_output([
    "openssl", "pkey", "-in", "/fixture-keys/signing.pem", "-pubout", "-outform", "DER",
])
key = base64.b64encode(der[-32:]).decode()
path = Path("Core/Bridge/ReleaseSigningKey.swift")
source, count = re.subn(r'(package static let publicKey = )"[^"]*"', rf'\1"{key}"', path.read_text())
assert count == 1
path.write_text(source)

path = Path("Core/Bridge/LinuxPackageStaging.swift")
source = path.read_text()
production = r"https://github.com/\(PlayhouseRelease.repository)"
release_api = r"https://api.github.com/repos/\(PlayhouseRelease.repository)/releases/latest"
assert source.count(production) == 2
assert source.count(release_api) == 1
path.write_text(source.replace(production, "https://127.0.0.1:18443")
                .replace(release_api, "https://127.0.0.1:18443/api/releases/latest.json"))
core = Path("/work/fixture-inputs/app/out/runtime/core")
path = core / "release.cjs"
source, count = re.subn(r'const publicKey = "[^"]+"', f'const publicKey = "{key}"', path.read_text())
assert count == 1
path.write_text(source)
path = core / "debian.cjs"
source = path.read_text()
production = "https://github.com/Niryo/Playhouse"
release_api = "https://api.github.com/repos/Niryo/Playhouse/releases/latest"
assert source.count(production) == source.count(release_api) == 1
path.write_text(source.replace(production, "https://127.0.0.1:18443")
                .replace(release_api, "https://127.0.0.1:18443/api/releases/latest.json"))

PY

printf 'Local Playhouse signed-update fixture.\n' >/fixture-keys/notes
mkdir /fixture-build
  bash /src/scripts/linux/build-electron-deb.sh 0.1.10 "$scratch" /fixture-build stable 0.1.10 local-update-fixture /work/fixture-inputs

sign_manifest() {
  openssl pkeyutl -sign -rawin -inkey /fixture-keys/signing.pem \
    -in /fixture-keys/payload.json -out /fixture-keys/signature
  python3 - "$1" <<'PY'
import base64
import json
from pathlib import Path
import sys

root = Path("/fixture-keys")
manifest = {
    key: base64.b64encode((root / name).read_bytes()).decode()
    for key, name in (("payload", "payload.json"), ("signature", "signature"))
}
Path(sys.argv[1]).write_text(json.dumps(manifest) + "\n", encoding="utf-8")
PY
}

# 0.1.12 installs an app that cannot start (a rollback); 0.1.13's preinst fails, so APT never
# replaces the installed files.
for version in 0.1.10 0.1.11 0.1.12 0.1.13; do
  destination="/fixtures/public/releases/download/v$version"
  mkdir -p "$destination"
  archive="$destination/${package}_${version}_${architecture}.deb"
  if [[ "$version" == 0.1.10 && "$package" == playhouse-electron ]]; then
    # Only disposable signed fixtures expose a port after the installer relaunches them; the
    # baseline does too (and every version repacked from it), so a test can drive the 0.1.10
    # window the installer reopens after a rollback or a failed install (electron-installed-cases/).
    tree="$(mktemp -d /fixture-build/repack.XXXXXX)"
    dpkg-deb --raw-extract "/fixture-build/${package}_0.1.10_${architecture}.deb" "$tree"
    sed -i '2i require("electron").app.commandLine.appendSwitch("remote-debugging-port", "9333");' "$tree/$root/resources/app/out/main/index.js"
    dpkg-deb --build --root-owner-group "$tree" "$archive"
    rm -rf -- "$tree" "/fixture-build/${package}_0.1.10_${architecture}.deb"
  elif [[ "$version" == 0.1.10 ]]; then
    mv "/fixture-build/${package}_0.1.10_${architecture}.deb" "$archive"
  else
    tree="$(mktemp -d /fixture-build/repack.XXXXXX)"
    dpkg-deb --raw-extract "/fixtures/public/releases/download/v0.1.10/${package}_0.1.10_${architecture}.deb" "$tree"
    sed -i -E "s/^Version: .*/Version: $version/" "$tree/DEBIAN/control"
    sed -i -E "s/0[.]1[.]10/$version/g" "$tree/$root/release.json"
    if [[ "$package" == playhouse-electron ]]; then
      sed -i -E "s/0[.]1[.]10/$version/g" "$tree/$root/resources/app/package.json"
    fi
    if [[ "$version" == 0.1.12 ]]; then chmod 644 "$tree/$application"; fi
    if [[ "$version" == 0.1.13 ]]; then
      printf '#!/bin/sh\necho "This fixture package cannot be installed." >&2\nexit 1\n' >"$tree/DEBIAN/preinst"
      chmod 755 "$tree/DEBIAN/preinst"
    fi
    dpkg-deb --build --root-owner-group "$tree" "$archive"
    rm -rf -- "$tree"
  fi
  python3 /src/scripts/linux/release-manifest.py "$archive" "$version" --build "$version" \
    "${flags[@]}" --commit local-update-fixture --notes /fixture-keys/notes --package-name "$package" \
    --asset-url "https://127.0.0.1:18443/releases/download/v$version/$(basename "$archive")" \
    >/fixture-keys/payload.json
  sign_manifest "$destination/$manifest"
done

python3 - <<'PY'
import json
from pathlib import Path

payload = Path("/fixture-keys/payload.json")
release = json.loads(payload.read_text())
release["minimumSystemVersion"] = "99.04"
payload.write_text(json.dumps(release) + "\n")
PY
sign_manifest /fixtures/public/incompatible-linux-release.json

# The last payload again (0.1.13), built for another architecture.
python3 - <<'PY'
import json
from pathlib import Path

payload = Path("/fixture-keys/payload.json")
release = json.loads(payload.read_text())
release["minimumSystemVersion"] = "26.04"
release["architecture"] = "arm64" if release["architecture"] == "amd64" else "amd64"
payload.write_text(json.dumps(release) + "\n")
PY
sign_manifest /fixtures/public/other-architecture-linux-release.json
