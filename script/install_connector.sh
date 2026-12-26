#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
command -v codex >/dev/null
tools="$HOME/Library/Application Support/PhonePilot/bin"
mkdir -p "$tools"
chmod 700 "$tools"
swift build -c release -Xswiftc -gnone -Xswiftc -file-prefix-map -Xswiftc "$PWD=." --product phonectl
if LC_ALL=C grep -aFq -e "$HOME/" -e "$PWD/" .build/release/phonectl; then
  echo "Local path found in connector executable" >&2
  exit 1
fi
install -m 755 .build/release/phonectl "$tools/phonectl"
/usr/bin/codesign --force --sign - "$tools/phonectl"
if codex mcp get phone_pilot --json > /dev/null 2>&1; then
  configured="$(codex mcp get phone_pilot --json | /usr/bin/plutil -extract transport.command raw -o - -- -)"
  if [[ "$configured" != "$tools/phonectl" ]]; then
    echo "phone_pilot already points to another program" >&2
    exit 1
  fi
else
  codex mcp add phone_pilot -- "$tools/phonectl" mcp
fi
codex mcp get phone_pilot
