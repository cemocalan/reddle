#!/bin/bash
# Keep the sample library separate from real reviews. Reopening the demo keeps edits.
set -euo pipefail
cd "$(dirname "$0")/.."
swift build
bin="$(swift build --show-bin-path)"
export REDDLE_HOME="$PWD/.build/fernway"
"$bin/reddle" import demo/fernway.json
exec "$bin/ReddleApp"
