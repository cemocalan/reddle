#!/bin/bash
# Build the app and CLI. Installing agent skills is opt-in.
set -euo pipefail
cd "$(dirname "$0")/.."
source scripts/install-common.sh

echo "Install $app and link $link to $helper."
if $skills; then echo "Install Reddle skills for Claude, Codex and Gemini under $HOME."; fi
if uses_phone_service; then echo "Restart the existing iPhone connection."; fi
if $dry_run; then exit 0; fi

scripts/package.sh
mkdir -p "$app_dir" "$bin_dir"
# Finish copying before moving the previous app out of the way.
stage="$(mktemp -d "$app_dir/.reddle-install.XXXXXX")"
ditto dist/Reddle.app "$stage/Reddle.app"
if [ -d "$app" ]; then mv "$app" "$stage/previous.app"; fi
if ! mv "$stage/Reddle.app" "$app"; then
  if [ -d "$stage/previous.app" ]; then mv "$stage/previous.app" "$app"; fi
  fail "Could not put Reddle in $app_dir. The staged copy is in $stage."
fi
if [ -d "$stage/previous.app" ]; then rm -rf "$stage/previous.app"; fi
rmdir "$stage"
if [ ! -L "$link" ]; then ln -s "$helper" "$link"; fi
if [ "$app_dir" = /Applications ] || [ "$app_dir" = "$HOME/Applications" ]; then
  /System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f "$app"
fi
if uses_phone_service && launchctl print "gui/$UID/app.reddle.phone" >/dev/null 2>&1; then
  launchctl kickstart -k "gui/$UID/app.reddle.phone"
fi
if $skills; then "$helper" skill install; fi
echo "Installed $app and $link"
case ":$PATH:" in *":$bin_dir:"*) ;; *) echo "Add $bin_dir to your PATH to use the reddle command." ;; esac
if pgrep -x Reddle >/dev/null; then echo "Reddle is open. Quit and reopen it to get the new version."; fi
