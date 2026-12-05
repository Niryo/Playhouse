#!/usr/bin/env bash
# Make three actual packages with an isolated signing key and loopback feed.
set -euo pipefail

scratch="$1"
mkdir -p /work /fixtures/public /fixture-keys
chmod 700 /fixture-keys
tar -C /src --exclude='Playhouse/.build' --exclude='Playhouse/.swiftpm' -cf - Playhouse Vendor |
  tar -C /work -xf -
cd /work/Playhouse
cp /src/scripts/linux/Package.resolved Package.resolved
openssl genpkey -algorithm ED25519 -out /fixture-keys/signing.pem
openssl req -new -newkey rsa:2048 -nodes -keyout /fixtures/server-key.pem -x509 -days 7 -sha256 \
  -out /fixtures/server-cert.pem -subj '/CN=Playhouse Linux Update Fixture' \
  -addext 'subjectAltName=IP:127.0.0.1' -addext 'extendedKeyUsage=serverAuth'
chmod 600 /fixtures/server-key.pem

python3 - <<'PY'
import base64
from pathlib import Path
import re
import subprocess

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
PY

printf 'Local Playhouse signed-update fixture.\n' >/fixture-keys/notes
mkdir /fixture-build
bash /src/scripts/linux/build-deb.sh 0.1.10 "$scratch" /fixture-build stable 0.1.10 local-update-fixture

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
  archive="$destination/playhouse_${version}_arm64.deb"
  if [[ "$version" == 0.1.10 ]]; then
    mv /fixture-build/playhouse_0.1.10_arm64.deb "$archive"
  else
    tree="$(mktemp -d /fixture-build/repack.XXXXXX)"
    dpkg-deb --raw-extract /fixtures/public/releases/download/v0.1.10/playhouse_0.1.10_arm64.deb "$tree"
    sed -i -E "s/^Version: .*/Version: $version/" "$tree/DEBIAN/control"
    sed -i -E "s/0[.]1[.]10/$version/g" "$tree/usr/lib/playhouse/release.json"
    if [[ "$version" == 0.1.12 ]]; then chmod 644 "$tree/usr/lib/playhouse/playhouse"; fi
    if [[ "$version" == 0.1.13 ]]; then
      printf '#!/bin/sh\necho "This fixture package cannot be installed." >&2\nexit 1\n' >"$tree/DEBIAN/preinst"
      chmod 755 "$tree/DEBIAN/preinst"
    fi
    dpkg-deb --build --root-owner-group "$tree" "$archive"
    rm -rf -- "$tree"
  fi
  python3 /src/scripts/linux/release-manifest.py "$archive" "$version" --build "$version" \
    --commit local-update-fixture --notes /fixture-keys/notes \
    --asset-url "https://127.0.0.1:18443/releases/download/v$version/$(basename "$archive")" \
    >/fixture-keys/payload.json
  sign_manifest "$destination/playhouse-linux-release.json"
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
release["architecture"] = "amd64"
payload.write_text(json.dumps(release) + "\n")
PY
sign_manifest /fixtures/public/other-architecture-linux-release.json
