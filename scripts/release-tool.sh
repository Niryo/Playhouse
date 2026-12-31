#!/bin/bash
set -euo pipefail
exec node "$(dirname "$0")/release-tool.cjs" "$@"
