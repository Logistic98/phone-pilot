#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
command -v codex >/dev/null || { echo "codex CLI is required to register MCP" >&2; exit 1; }
./script/build_and_run.sh install
./script/install_connector.sh
