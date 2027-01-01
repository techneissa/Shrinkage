#!/usr/bin/env bash
# Build a signed, notarized Release archive for distribution and refresh the Homebrew cask.
#
# Usage: scripts/release.sh [--sign-only | --finish | --local] [--version X] [--dist DIR] [--no-cask]
#
# By default, archives Release with Hardened Runtime, exports with Developer ID
# Application through Xcode's signed-in Apple Account, notarizes and staples it,
# verifies with spctl and the updater's signature checks, zips into dist/, and
# updates packaging/homebrew/shrinkage.rb.
#
#   --sign-only  Stop after Developer ID signing; send nothing to Apple's notary.
#   --finish     Resume notarization polling for an archive already uploaded.
#   --local      Build and sign locally without Developer ID or notarization
#                (used by scripts/update-test.sh).
#   --version X  Override MARKETING_VERSION without editing project.yml.
#   --dist DIR   Write the zip into DIR instead of dist/.
#   --no-cask    Do not update packaging/homebrew/shrinkage.rb.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
export UI_REPO_ROOT="$ROOT"
# shellcheck source=lib/cli-ui.sh
source "$ROOT/scripts/lib/cli-ui.sh"
# shellcheck source=lib/app.sh
source "$ROOT/scripts/lib/app.sh"
cd "$ROOT"

MODE="notarize"
VERSION=""
DIST="dist"
UPDATE_CASK=1
while [[ $# -gt 0 ]]; do
    case "$1" in
        --sign-only) MODE="sign-only" ;;
        --finish) MODE="finish" ;;
        --local) MODE="local" ;;
        --version) shift; VERSION="${1:-}" ;;
        --dist) shift; DIST="${1:-}" ;;
        --no-cask) UPDATE_CASK=0 ;;
        -h|--help) sed -n '2,17p' "$0"; exit 0 ;;
        *) ui_err "Unknown argument '$1'."; exit 2 ;;
    esac
    shift
done

app_require_tools xcodegen xcodebuild || exit 1
[[ -n "$VERSION" ]] || VERSION="$(app_version_from_project)"
[[ -n "$VERSION" ]] || { ui_err "MARKETING_VERSION not found in project.yml"; exit 1; }
[[ "$VERSION" =~ ^[0-9]+(\.[0-9]+)*$ ]] || { ui_err "Version '$VERSION' must be numbers and dots, like 1.2.3."; exit 1; }

ZIP="$DIST/$(app_archive_name "$VERSION")"
TAG="$(app_release_tag "$VERSION")"
CASK="packaging/homebrew/shrinkage.rb"

update_cask() {
    local sha="$1"
    if (( UPDATE_CASK )); then
        sed -i '' \
            -e "s/^  version \".*\"/  version \"$VERSION\"/" \
            -e "s/^  sha256 .*/  sha256 \"$sha\"/" \
            "$CASK"
        ui_step_done "$CASK"
    else
        ui_skip "--no-cask"
    fi
}

# ---- Local mode (offline, for update-test.sh) -------------------------------
if [[ "$MODE" == "local" ]]; then
    UI_TOTAL_STEPS=4
    ui_banner "Shrinkage" "Local release $VERSION"

    ui_step 1 "Xcode project"
    if app_generate_project; then
        ui_step_done "regenerated from project.yml"
    else
        ui_step_done "up to date"
    fi

    ui_step 2 "Build Release"
    if ! ui_run xcodebuild \
        -project Shrinkage.xcodeproj \
        -scheme Shrinkage \
        -configuration Release \
        -destination 'platform=macOS' \
        -derivedDataPath .build \
        MARKETING_VERSION="$VERSION" \
        build; then
        app_build_failed "just release --local"
        exit 1
    fi
    APP=".build/Build/Products/Release/Shrinkage.app"
    SIGNED="$(app_sign_local "$APP")" || exit 1
    REQ="$(app_designated_requirement "$APP")"
    [[ -n "$REQ" ]] || { ui_err "Could not read the designated requirement of $APP."; exit 1; }
    ui_step_done "compiled · $SIGNED"

    ui_step 3 "Archive"
    mkdir -p "$DIST"
    rm -f "$ZIP"
    ditto -c -k --keepParent "$APP" "$ZIP"
    app_check_release_archive "$ZIP" "$VERSION" "$REQ" || exit 1
    SHA="$(shasum -a 256 "$ZIP" | cut -d' ' -f1)"
    ui_step_done "$ZIP · checked as the updater will"

    ui_step 4 "Update cask"
    update_cask "$SHA"

    ui_done "Local release ready" "$ZIP"
    echo "sha256  $SHA"
    exit 0
fi

# ---- Developer ID release (sign-only / notarize / finish) -------------------
WORK=".build/release"
ARCHIVE="$WORK/Shrinkage.xcarchive"

export_options() {
    local plist="$1" dest="$2" team="$3"
    rm -f "$plist"
    plutil -create xml1 "$plist"
    plutil -insert method -string developer-id "$plist"
    plutil -insert signingStyle -string automatic "$plist"
    plutil -insert teamID -string "$team" "$plist"
    plutil -insert destination -string "$dest" "$plist"
}

if [[ "$MODE" == "finish" ]]; then
    [[ -d "$ARCHIVE" ]] || { ui_err "Nothing to finish in $WORK. Run: just release"; exit 2; }
    UI_TOTAL_STEPS=3
    ui_banner "Shrinkage" "Finish release $VERSION"
    ui_step 1 "Notarize"
else
    TEAM="$(app_apple_team)"
    if [[ -z "$TEAM" ]]; then
        ui_err "No valid Apple Development certificate found. Sign in under Xcode > Settings > Apple Accounts."
        exit 2
    fi

    if [[ "$MODE" == "sign-only" ]]; then
        UI_TOTAL_STEPS=5
        ui_banner "Shrinkage" "Release $VERSION (sign only · team $TEAM)"
    else
        UI_TOTAL_STEPS=6
        ui_banner "Shrinkage" "Release $VERSION (team $TEAM)"
    fi

    rm -rf "$WORK"
    mkdir -p "$WORK"

    ui_step 1 "Xcode project"
    if app_generate_project; then
        ui_step_done "regenerated from project.yml"
    else
        ui_step_done "up to date"
    fi

    ui_step 2 "Archive Release"
    if ! ui_run xcodebuild \
        -project Shrinkage.xcodeproj \
        -scheme Shrinkage \
        -configuration Release \
        -destination 'platform=macOS' \
        -derivedDataPath .build \
        archive \
        -archivePath "$ARCHIVE" \
        -allowProvisioningUpdates \
        DEVELOPMENT_TEAM="$TEAM" \
        CODE_SIGN_STYLE=Automatic \
        CODE_SIGN_IDENTITY="Apple Development" \
        CODE_SIGNING_REQUIRED=YES \
        ENABLE_HARDENED_RUNTIME=YES \
        MARKETING_VERSION="$VERSION"; then
        app_build_failed "just release"
        exit 1
    fi
    ui_step_done "$ARCHIVE"

    ui_step 3 "Sign with Developer ID"
    export_options "$WORK/sign.plist" export "$TEAM"
    if ! ui_run xcodebuild \
        -exportArchive \
        -archivePath "$ARCHIVE" \
        -exportPath "$WORK/Signed" \
        -exportOptionsPlist "$WORK/sign.plist" \
        -allowProvisioningUpdates; then
        ui_err "Developer ID export failed. Make sure this Mac is unlocked and Xcode is signed in to team $TEAM."
        exit 1
    fi
    APP="$WORK/Signed/Shrinkage.app"
    codesign --verify --deep --strict "$APP"
    ui_step_done "$APP"

    if [[ "$MODE" == "sign-only" ]]; then
        REQ="$(app_designated_requirement "$APP")"
        [[ -n "$REQ" ]] || { ui_err "Could not read the designated requirement of $APP."; exit 1; }

        ui_step 4 "Archive"
        mkdir -p "$DIST"
        rm -f "$ZIP"
        ditto -c -k --keepParent "$APP" "$ZIP"
        app_check_release_archive "$ZIP" "$VERSION" "$REQ" || exit 1
        SHA="$(shasum -a 256 "$ZIP" | cut -d' ' -f1)"
        ui_step_done "$ZIP · signed, not notarized"

        ui_step 5 "Update cask"
        ui_skip "--sign-only"

        ui_done "Signed, not notarized" "$ZIP"
        echo "sha256  $SHA"
        exit 0
    fi

    ui_step 4 "Notarize"
    export_options "$WORK/upload.plist" upload "$TEAM"
    if ! ui_run xcodebuild \
        -exportArchive \
        -archivePath "$ARCHIVE" \
        -exportPath "$WORK/Upload" \
        -exportOptionsPlist "$WORK/upload.plist" \
        -allowProvisioningUpdates; then
        ui_err "Upload to Apple notary failed. Make sure this Mac is unlocked and Xcode is signed in to team $TEAM."
        exit 1
    fi
fi

rm -rf "$WORK/Notarized"
tries=0
until xcodebuild -exportNotarizedApp -archivePath "$ARCHIVE" -exportPath "$WORK/Notarized" >"$WORK/notary.log" 2>&1; do
    if grep -q "User interaction is not allowed" "$WORK/notary.log"; then
        ui_err "This Mac is locked, so Xcode's sign-in cannot be read. Unlock it and run: just release --finish"
        exit 1
    fi
    if ! grep -q "not ready for distribution" "$WORK/notary.log" || (( ++tries > 120 )); then
        ui_err "Apple did not notarize it: $(grep -m1 'error:' "$WORK/notary.log" || tail -n 1 "$WORK/notary.log")"
        ui_detail "Full log: $WORK/notary.log"
        exit 1
    fi
    rm -rf "$WORK/Notarized"
    sleep 30
done
APP="$WORK/Notarized/Shrinkage.app"
xcrun stapler validate -q "$APP"
spctl --assess --type execute "$APP"
REQ="$(app_designated_requirement "$APP")"
[[ -n "$REQ" ]] || { ui_err "Could not read the designated requirement of $APP."; exit 1; }
ui_step_done "notarized, stapled and accepted by Gatekeeper"

if [[ "$MODE" == "finish" ]]; then
    ui_step 2 "Archive"
else
    ui_step 5 "Archive"
fi
mkdir -p "$DIST"
rm -f "$ZIP"
ditto -c -k --keepParent "$APP" "$ZIP"
app_check_release_archive "$ZIP" "$VERSION" "$REQ" || exit 1
SHA="$(shasum -a 256 "$ZIP" | cut -d' ' -f1)"
ui_step_done "$ZIP · checked as the updater will"

if [[ "$MODE" == "finish" ]]; then
    ui_step 3 "Update cask"
else
    ui_step 6 "Update cask"
fi
update_cask "$SHA"

ui_done "Release ready" "Publish $ZIP as $TAG: gh release create $TAG $ZIP --title $VERSION"
echo "sha256  $SHA"
