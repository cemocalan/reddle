# Shared by install.sh and uninstall.sh. Do all path checks before changing anything.
dry_run=false
skills=false
for arg in "$@"; do
  case "$arg" in
    --dry-run) dry_run=true ;;
    --skills) skills=true ;;
    --no-skills) skills=false ;;
    -h|--help)
      echo "Usage: $0 [--dry-run] [--skills | --no-skills]"
      echo "Uses APP_DIR (default /Applications) and BIN_DIR (default ~/.local/bin)."
      echo "Agent skills are left alone unless you specify --skills."
      exit 0 ;;
    *) echo "Unknown option: $arg. Run $0 --help." >&2; exit 2 ;;
  esac
done

app_dir="${APP_DIR:-/Applications}"
bin_dir="${BIN_DIR:-$HOME/.local/bin}"
app="${app_dir%/}/Reddle.app"
link="${bin_dir%/}/reddle"
helper="$app/Contents/Helpers/reddle"
agent="$HOME/Library/LaunchAgents/app.reddle.phone.plist"

fail() { echo "$*" >&2; exit 1; }
[[ "$app" = /* && "$link" = /* ]] || fail "Use absolute paths for APP_DIR and BIN_DIR."
if [ -L "$app" ] || [ -e "$app" ]; then
  [ ! -L "$app" ] && [ -d "$app" ] && [ -x "$helper" ] && [ ! -L "$helper" ] &&
    [ "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$app/Contents/Info.plist" 2>/dev/null)" = app.reddle.mac ] ||
    fail "Refusing to change an unrecognised app or symlink at $app."
fi
if [ -L "$link" ] || [ -e "$link" ]; then
  [ -L "$link" ] && [[ "$(readlink "$link")" = "$helper" || "$link" -ef "$helper" ]] ||
    fail "Refusing to change $link. It does not point to $helper."
fi

# Do not restart or stop a service belonging to a different installation.
uses_phone_service() {
  local executable
  [ -f "$agent" ] || return 1
  executable="$(/usr/libexec/PlistBuddy -c 'Print :ProgramArguments:0' "$agent" 2>/dev/null)" || return 1
  [[ "$executable" = "$helper" || "$executable" -ef "$helper" ]]
}
