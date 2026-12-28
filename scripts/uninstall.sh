#!/bin/bash
# Only remove a recognised app and its own link. Never remove the review library.
set -euo pipefail
cd "$(dirname "$0")/.."
source scripts/install-common.sh

if [ -d "$app" ]; then echo "Remove $app."; fi
if [ -L "$link" ]; then echo "Remove $link."; fi
if $skills; then echo "Remove unmodified Reddle skills under $HOME."; fi
echo "Keep Reddle reviews, backups and exported files."
if uses_phone_service; then
  fail "Turn off the iPhone connection first with '$helper' phone off."
fi
if $dry_run; then exit 0; fi

if $skills; then
  [ -x "$helper" ] || fail "Reddle is missing. Reinstall the app to remove its managed skills."
  "$helper" skill uninstall
fi
if [ -L "$link" ]; then unlink "$link"; fi
if [ -d "$app" ]; then rm -rf "$app"; fi
