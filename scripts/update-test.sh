#!/usr/bin/env bash
# Test in-app updating end to end, without GitHub.
#
# Usage: scripts/update-test.sh
#
# Builds two releases with scripts/release.sh (the project version and one
# a step newer), installs the older into a scratch folder, and serves a fake
# `releases/latest` and the zips from a local HTTP server. The old copy is
# launched in the background with launch arguments that point it at that
# server and install what it finds, the way "Install and Relaunch" does.
# Nothing is clicked. Checks that:
#   - a tampered zip, one signed by another identity, one signed ad hoc,
#     one whose version was edited after signing and one holding the old
#     version are all refused, with the old copy left in place and running;
#   - the good zip is downloaded, verified, installed and relaunched.
# Saved preferences are exported first and put back at the end; the old
# copy the update sends to the Trash is removed from it.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
export UI_REPO_ROOT="$ROOT"
# shellcheck source=lib/cli-ui.sh
source "$ROOT/scripts/lib/cli-ui.sh"
# shellcheck source=lib/app.sh
source "$ROOT/scripts/lib/app.sh"
cd "$ROOT"

app_require_tools xcodegen xcodebuild python3 || exit 1
if [[ -n "$(app_running_pids)" ]]; then
    ui_err "Quit Shrinkage first; the test copies share its preferences."
    exit 1
fi
if [[ -f "$ROOT/.build/update-test-preferences.plist" ]]; then
    ui_err "An earlier run did not put Shrinkage's preferences back."
    ui_detail "Restore them with: defaults import $APP_BUNDLE_ID .build/update-test-preferences.plist"
    ui_detail "then delete that file and run this again."
    exit 1
fi

OLD="$(app_version_from_project)"
NEW="$OLD.1"
WORK="$ROOT/.build/update-test"
FEED="$WORK/feed"
# Kept under /tmp rather than inside the repo so a checkout under ~/Documents
# or ~/Desktop does not trigger a TCC prompt when the test app trashes itself.
TMP_BASE="${TMPDIR:-/tmp}"
APPS="$(cd "$(mktemp -d "${TMP_BASE%/}/shrinkage-update-test.XXXXXX")" && pwd -P)"
INSTALLED="$APPS/$APP_NAME.app"
STRANGER_KEYCHAIN="$WORK/stranger.keychain-db"
# Outside $WORK so a new run cannot wipe it. It exists only while a run is
# going; one left behind means a run was killed before putting it back.
PREFS_BACKUP="$ROOT/.build/update-test-preferences.plist"
# untouched: the domain was not read yet, so nothing may be written back.
# saved: the backup holds it. absent: there was no domain to save.
PREFS_STATE="untouched"
SERVER_PID=""
LAUNCHED=()

cleanup() {
    local pid
    for pid in "${LAUNCHED[@]+"${LAUNCHED[@]}"}"; do
        kill "$pid" 2>/dev/null || true
    done
    [[ -n "$SERVER_PID" ]] && kill "$SERVER_PID" 2>/dev/null || true
    [[ -f "$STRANGER_KEYCHAIN" ]] && security delete-keychain "$STRANGER_KEYCHAIN" 2>/dev/null || true
    sleep 1
    case "$PREFS_STATE" in
        saved)
            defaults delete "$APP_BUNDLE_ID" 2>/dev/null || true
            if defaults import "$APP_BUNDLE_ID" "$PREFS_BACKUP"; then
                rm -f "$PREFS_BACKUP"
            else
                ui_err "Could not put preferences back. Run: defaults import $APP_BUNDLE_ID $PREFS_BACKUP"
            fi
            ;;
        absent)
            defaults delete "$APP_BUNDLE_ID" 2>/dev/null || true
            ;;
    esac
    local lsregister="/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"
    [[ -x "$lsregister" && -d "$INSTALLED" ]] && "$lsregister" -u "$INSTALLED" >/dev/null 2>&1 || true
    [[ -d "$APPS" ]] && rm -rf "$APPS"
}
trap cleanup EXIT

UI_TOTAL_STEPS=6
ui_banner "Shrinkage" "Update test $OLD → $NEW"

ui_step 1 "Releases"
rm -rf "$WORK"
mkdir -p "$FEED" "$APPS"
for version in "$OLD" "$NEW"; do
    if ! "$ROOT/scripts/release.sh" --local --version "$version" --dist "$WORK/dist" --no-cask >"$WORK/release-$version.log" 2>&1; then
        ui_err "release.sh --local --version $version failed. Its output: $WORK/release-$version.log"
        exit 1
    fi
done
ditto -x -k "$WORK/dist/$(app_archive_name "$OLD")" "$APPS"
REQ="$(app_designated_requirement "$INSTALLED")"
[[ -n "$REQ" ]] || { ui_err "Could not read the designated requirement of $INSTALLED."; exit 1; }
ui_step_done "$(app_bundle_version "$INSTALLED") installed in $APPS · $(app_archive_name "$NEW") built"

ui_step 2 "Bad archives"
ZIP_NAME="$(app_archive_name "$NEW")"
# Each case is a folder holding the archive under its release name.
make_case() {
    local name="$1" app
    mkdir -p "$FEED/$name/unpacked"
    ditto -x -k "$WORK/dist/$ZIP_NAME" "$FEED/$name/unpacked"
    app="$FEED/$name/unpacked/$APP_NAME.app"
    echo "$app"
}
zip_case() {
    local name="$1"
    ditto -c -k --keepParent "$FEED/$name/unpacked/$APP_NAME.app" "$FEED/$name/$ZIP_NAME"
    rm -rf "$FEED/$name/unpacked"
}

mkdir -p "$FEED/good"
cp "$WORK/dist/$ZIP_NAME" "$FEED/good/$ZIP_NAME"

# Tampered: one byte added to the compiled assets after signing.
app="$(make_case tampered)"
printf '\0' >>"$app/Contents/Resources/Assets.car"
zip_case tampered

# Another identity: a throwaway self-signed certificate.
app="$(make_case stranger)"
/usr/bin/openssl req -x509 -newkey rsa:2048 -nodes -days 1 -subj "/CN=Not Shrinkage" \
    -keyout "$WORK/stranger.key" -out "$WORK/stranger.pem" \
    -addext "keyUsage=critical,digitalSignature" -addext "extendedKeyUsage=critical,codeSigning" \
    -addext "basicConstraints=critical,CA:false" >/dev/null 2>&1
/usr/bin/openssl pkcs12 -export -name "Not Shrinkage" -passout pass:stranger \
    -inkey "$WORK/stranger.key" -in "$WORK/stranger.pem" -out "$WORK/stranger.p12" >/dev/null 2>&1
security create-keychain -p stranger "$STRANGER_KEYCHAIN" >/dev/null
security unlock-keychain -p stranger "$STRANGER_KEYCHAIN" >/dev/null
security import "$WORK/stranger.p12" -k "$STRANGER_KEYCHAIN" -P stranger -T /usr/bin/codesign >/dev/null
security set-key-partition-list -S apple-tool:,apple:,codesign: -s -k stranger "$STRANGER_KEYCHAIN" >/dev/null
codesign --force --deep --keychain "$STRANGER_KEYCHAIN" --sign "Not Shrinkage" "$app" >/dev/null 2>&1
zip_case stranger

# Ad hoc: signed, but by no one.
app="$(make_case adhoc)"
codesign --force --deep --sign - "$app" >/dev/null 2>&1
zip_case adhoc

# Relabeled: the version in Info.plist raised after signing.
app="$(make_case relabeled)"
plutil -replace CFBundleShortVersionString -string "$NEW.9" "$app/Contents/Info.plist"
zip_case relabeled

# Older: the current release, properly signed, offered as the new one.
mkdir -p "$FEED/older"
cp "$WORK/dist/$(app_archive_name "$OLD")" "$FEED/older/$ZIP_NAME"
ui_step_done "tampered · other identity · ad hoc · relabeled · older"

ui_step 3 "Feed"
PORT="$(python3 -c 'import socket; s = socket.socket(); s.bind(("127.0.0.1", 0)); print(s.getsockname()[1])')"
BASE="http://127.0.0.1:$PORT"
for name in good tampered stranger adhoc relabeled older; do
    size="$(stat -f %z "$FEED/$name/$ZIP_NAME")"
    cat >"$FEED/$name/latest.json" <<JSON
{
  "tag_name": "$(app_release_tag "$NEW")",
  "html_url": "$BASE/$name/",
  "body": "Update test",
  "assets": [
    { "name": "$ZIP_NAME", "browser_download_url": "$BASE/$name/$ZIP_NAME", "size": $size }
  ]
}
JSON
done
python3 -m http.server "$PORT" --bind 127.0.0.1 --directory "$FEED" >"$WORK/server.log" 2>&1 &
SERVER_PID=$!
for _ in {1..50}; do
    curl -fsS "$BASE/good/latest.json" >/dev/null 2>&1 && break
    sleep 0.1
done
curl -fsS "$BASE/good/latest.json" >/dev/null || { ui_err "The local server did not start."; exit 1; }
if defaults read "$APP_BUNDLE_ID" >/dev/null 2>&1; then
    defaults export "$APP_BUNDLE_ID" "$PREFS_BACKUP" \
        || { ui_err "Could not save Shrinkage's preferences; stopping before any copy runs."; exit 1; }
    PREFS_STATE="saved"
else
    PREFS_STATE="absent"
fi
ui_step_done "$BASE, preferences saved"

# The pid of the copy running from $INSTALLED, if any.
installed_pid() {
    pgrep -f "^$INSTALLED/Contents/MacOS/$APP_NAME" | head -1 || true
}

# Launch the installed copy in the background against one feed.
launch_against() {
    open -n -g "$INSTALLED" --args \
        -updateFeedURL "$BASE/$1/latest.json" -updateInstallWhenFound YES
    local pid=""
    for _ in {1..50}; do
        pid="$(installed_pid)"
        [[ -n "$pid" ]] && break
        sleep 0.1
    done
    [[ -n "$pid" ]] || { ui_err "The installed copy did not start."; exit 1; }
    echo "$pid"
}

update_log() {
    log show --last 2m --style compact \
        --predicate "processID == $1 AND subsystem == \"$APP_BUNDLE_ID\" AND category == \"updates\"" 2>/dev/null \
        | grep -E "refused|Installed|Moved|failed" || true
}

ui_step 4 "Refusals"
REFUSALS=(tampered stranger adhoc relabeled older)
for name in "${REFUSALS[@]}"; do
    pid="$(launch_against "$name")"
    LAUNCHED+=("$pid")
    message=""
    for _ in {1..40}; do
        sleep 0.5
        message="$(update_log "$pid" | grep refused | tail -1 | sed 's/.*refused: //' || true)"
        [[ -n "$message" ]] && break
    done
    [[ -n "$message" ]] || { ui_err "$name: no refusal was logged."; exit 1; }
    kill -0 "$pid" 2>/dev/null || { ui_err "$name: the old copy stopped running."; exit 1; }
    version="$(app_bundle_version "$INSTALLED")"
    [[ "$version" == "$OLD "* ]] || { ui_err "$name: the installed copy is now $version."; exit 1; }
    ui_detail "$name: $message"
    kill "$pid" 2>/dev/null || true
    sleep 1
done
ui_step_done "all ${#REFUSALS[@]} refused; $OLD untouched and running"

ui_step 5 "Install and relaunch"
old_pid="$(launch_against good)"
LAUNCHED+=("$old_pid")
new_pid=""
for _ in {1..120}; do
    sleep 0.5
    if ! kill -0 "$old_pid" 2>/dev/null; then
        new_pid="$(installed_pid)"
        [[ -n "$new_pid" && "$new_pid" != "$old_pid" ]] && break
        new_pid=""
    fi
done
installed_log="$(update_log "$old_pid")"
if [[ -z "$new_pid" ]]; then
    ui_err "The update did not relaunch. Log:"
    printf '%s\n' "$installed_log" >&2
    exit 1
fi
LAUNCHED+=("$new_pid")
version="$(app_bundle_version "$INSTALLED")"
[[ "$version" == "$NEW "* ]] || { ui_err "The installed copy is $version, not $NEW."; exit 1; }
codesign --verify --deep --strict -R="$REQ" "$INSTALLED" \
    || { ui_err "The installed copy does not carry the release signature."; exit 1; }
ui_detail "$(printf '%s\n' "$installed_log" | grep Installed | sed 's/.*Installed/Installed/' | tail -1 || true)"
ui_step_done "$version running as pid $new_pid"

ui_step 6 "Clean up"
trashed="$(printf '%s\n' "$installed_log" | grep 'Moved the previous copy to' | sed 's/.*Moved the previous copy to //' | tail -1 || true)"
if [[ -n "$trashed" && "$trashed" == "$HOME/.Trash/"*.app && -d "$trashed" ]] \
    && [[ "$(app_bundle_version "$trashed")" == "$OLD "* ]]; then
    rm -rf "$trashed"
    ui_detail "removed $trashed"
fi
ui_step_done "preferences restored when this script exits"

ui_done "Update test passed" "Scratch files: $WORK"
