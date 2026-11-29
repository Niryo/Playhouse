#!/usr/bin/env bash
# Shared SSH configuration for the dedicated arm64 desktop guest.

configure_fusion_guest() {
  local vmx="$1" user="$2" key="$3" ip
  local vmrun="${PLAYHOUSE_FUSION_VMRUN:-/Applications/VMware Fusion.app/Contents/Library/vmrun}"
  if [[ ! -x "$vmrun" || ! -f "$vmx" || ! -f "$key" || ! "$user" =~ ^[a-z_][a-z0-9_-]*$ ]]; then
    printf 'Supply a Fusion VMX file, guest login name and SSH key.\n' >&2
    return 2
  fi
  ip="$(python3 - "$vmrun" "$vmx" <<'PY'
from ipaddress import IPv4Address
import os
import subprocess
import sys

address = os.environ.get("PLAYHOUSE_FUSION_GUEST_IP")
if not address:
    address = subprocess.check_output(
        [sys.argv[1], "-T", "fusion", "getGuestIPAddress", sys.argv[2], "-wait"], timeout=60, text=True
    )
print(IPv4Address(address.strip()))
PY
  )" || return
  guest="$user@$ip"
  ssh_options=(-o BatchMode=yes -o ConnectTimeout=8 -o IdentitiesOnly=yes -o StrictHostKeyChecking=yes -i "$key")
  if [[ -n "${PLAYHOUSE_FUSION_KNOWN_HOSTS:-}" ]]; then
    ssh_options+=(-o "UserKnownHostsFile=$PLAYHOUSE_FUSION_KNOWN_HOSTS")
  fi
}
