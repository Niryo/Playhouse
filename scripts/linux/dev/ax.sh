#!/usr/bin/env bash
# Reads a sandbox app's accessibility tree: PHS=<n> scripts/linux/dev/ax.sh <id> [--tree|--all|--contains X]
N=${PHS:-1}
PHS=$N "$(dirname "$0")/sandbox.sh" x "python3 /src/scripts/linux/accessible-window.py \$(pgrep -f 'phsandbox$N/bin/playhouse\$' | head -1) --id $*"
