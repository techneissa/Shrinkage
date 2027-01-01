#!/usr/bin/env bash
# Remove the installed Shrinkage.app. Settings stay unless --settings is given.
# Usage: scripts/uninstall.sh [--settings]
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
export UI_REPO_ROOT="$ROOT"
# shellcheck source=lib/cli-ui.sh
source "$ROOT/scripts/lib/cli-ui.sh"
# shellcheck source=lib/app.sh
source "$ROOT/scripts/lib/app.sh"

REMOVE_SETTINGS=0
for arg in "$@"; do
    case "$arg" in
        --settings) REMOVE_SETTINGS=1 ;;
        -h|--help) sed -n '2,3p' "$0"; exit 0 ;;
        *) ui_err "Unknown option '$arg'. Only --settings is accepted."; exit 2 ;;
    esac
done

UI_TOTAL_STEPS=$(( REMOVE_SETTINGS ? 2 : 1 ))
ui_banner "Shrinkage" "Uninstall"

ui_step 1 "Remove app"
if INSTALLED="$(app_installed_path)"; then
    if app_quit_running; then
        ui_detail "quit the running copy"
    fi
    # Finder's Trash, so the removal is undoable.
    if osascript -e "tell application \"Finder\" to delete POSIX file \"$INSTALLED\"" >/dev/null 2>&1; then
        ui_step_done "moved $INSTALLED to the Trash"
    else
        rm -rf "$INSTALLED"
        ui_step_done "deleted $INSTALLED"
    fi
else
    ui_step_done "nothing installed"
fi

if (( REMOVE_SETTINGS )); then
    ui_step 2 "Remove settings"
    defaults delete "$APP_BUNDLE_ID" >/dev/null 2>&1 || true
    ui_step_done "cleared $APP_BUNDLE_ID defaults"
fi

ui_done "Uninstalled" "Reinstall any time with: just install"
