#!/usr/bin/env bash
# Check that this machine can build, run and ship Shrinkage.
# Usage: scripts/doctor.sh
# Exits 1 if anything required is missing; warnings do not fail it.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
export UI_REPO_ROOT="$ROOT"
# shellcheck source=lib/cli-ui.sh
source "$ROOT/scripts/lib/cli-ui.sh"
# shellcheck source=lib/app.sh
source "$ROOT/scripts/lib/app.sh"
cd "$ROOT"

PROBLEMS=0

check() {
    # check <required|optional> <label> <tool> <command...>
    # The tool must exist on PATH; the command prints its version.
    local kind="$1" label="$2" tool="$3"
    shift 3
    local out
    if command -v "$tool" >/dev/null 2>&1 && out="$("$@" 2>/dev/null)"; then
        ui_ok "$label: ${out:-ok}"
    elif [[ "$kind" == "required" ]]; then
        ui_err "$label missing"
        PROBLEMS=1
    else
        ui_warn "$label missing"
    fi
}

ui_banner "Shrinkage" "Doctor"

ui_plan_header "  Toolchain"
check required "macOS $(sw_vers -productVersion)" sw_vers test "$(sw_vers -productVersion | cut -d. -f1)" -ge 14
if command -v xcodebuild >/dev/null 2>&1; then
    check required "Xcode" xcodebuild sh -c 'xcodebuild -version | head -1 | sed "s/Xcode //"'
    XCODE_MAJOR="$(xcodebuild -version 2>/dev/null | head -1 | sed 's/Xcode \([0-9]*\).*/\1/')"
    if [[ -n "$XCODE_MAJOR" && "$XCODE_MAJOR" -lt 16 ]]; then
        ui_warn "Xcode 16 or later is required for Swift 6."
        PROBLEMS=1
    fi
else
    ui_err "Xcode missing. Install it from the App Store, then run: sudo xcode-select -s /Applications/Xcode.app"
    PROBLEMS=1
fi
check required "xcodegen" xcodegen sh -c 'xcodegen --version | sed "s/Version: //"'
check required "just" just sh -c 'just --version | cut -d" " -f2'
check optional "shellcheck (for just lint)" shellcheck sh -c 'shellcheck --version | sed -n "s/^version: //p"'

echo
ui_plan_header "  Runtime dependencies"
if GS="$(command -v gs 2>/dev/null)"; then
    ui_ok "Ghostscript $(gs --version 2>/dev/null): $GS"
else
    ui_warn "Ghostscript missing; PDF shrinking will be unavailable. Install with: brew install ghostscript"
fi
if FF="$(command -v ffmpeg 2>/dev/null)"; then
    ui_ok "ffmpeg $(ffmpeg -version 2>/dev/null | sed -n 's/^ffmpeg version \([^ ]*\).*/\1/p'): $FF"
else
    ui_warn "ffmpeg missing; MKV, WebM, AVI, WMV, WMA, DTS and similar files will be refused. Install with: brew install ffmpeg"
fi
ui_detail "Images, documents and common video and audio use system frameworks and need nothing extra."

echo
ui_plan_header "  Signing"
if [[ -n "$(app_apple_identity)" ]]; then
    TEAM="$(app_apple_team)"
    if [[ -n "$TEAM" ]]; then
        ui_ok "Apple Development certificate (team $TEAM); local builds keep macOS privacy answers"
        ui_detail "just release signs with Developer ID and notarizes through Xcode for team $TEAM"
    else
        ui_ok "builds are signed with this Mac's Apple Development certificate, so macOS remembers folder access"
    fi
elif [[ -f "$APP_SIGNING_KEYCHAIN" ]]; then
    ui_ok "builds are signed as \"$APP_SIGNING_NAME\", so macOS remembers folder access between builds"
else
    ui_detail "no Apple Development certificate; the next build creates an identity in $APP_SIGNING_KEYCHAIN"
fi

echo
ui_plan_header "  Installed app"
if INSTALLED="$(app_installed_path)"; then
    ui_ok "$INSTALLED is version $(app_bundle_version "$INSTALLED")"
    if pgrep -x "$APP_NAME" >/dev/null 2>&1; then
        ui_detail "running now; just run and just install quit it first"
    fi
    if xattr -p com.apple.quarantine "$INSTALLED" >/dev/null 2>&1; then
        ui_warn "quarantine flag set; if macOS refuses to open it: xattr -dr com.apple.quarantine \"$INSTALLED\""
    fi
else
    ui_detail "not installed; run: just install"
fi
ui_detail "project.yml version: $(app_version_from_project)"

echo
ui_plan_header "  Workspace"
if [[ -d Shrinkage.xcodeproj ]]; then
    if [[ -f "$APP_PROJECT_HASH_FILE" && "$(cat "$APP_PROJECT_HASH_FILE")" == "$(app_project_fingerprint)" ]]; then
        ui_ok "Shrinkage.xcodeproj is up to date"
    else
        ui_detail "Shrinkage.xcodeproj will be regenerated on the next build"
    fi
else
    ui_detail "Shrinkage.xcodeproj not generated yet; the next build creates it"
fi
if [[ -d .build ]]; then
    ui_detail ".build is $(du -sh .build 2>/dev/null | cut -f1); just clean removes it"
fi

if (( PROBLEMS )); then
    ui_done "Something is missing" "Fix the errors above, then run just doctor again."
    exit 1
fi
ui_done "Ready" "just run builds and launches the app."
