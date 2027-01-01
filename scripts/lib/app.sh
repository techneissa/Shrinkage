#!/usr/bin/env bash
# Shrinkage-specific helpers shared by scripts/*.sh. Source after cli-ui.sh.
# Everything here is about this app: its bundle id, where it installs, how
# to quit it, and when the Xcode project needs regenerating.

APP_NAME="Shrinkage"
APP_BUNDLE_ID="dev.techneissa.Shrinkage"
APP_PROJECT_HASH_FILE=".build/xcodegen.hash"

# macOS remembers privacy answers (folder access and the like) per signing
# identity, and an ad hoc signature changes with every build. Local builds use
# the Mac's valid Apple Development certificate (app_sign_local). A Mac without
# one falls back to a self-signed identity kept in its own keychain file here,
# never in the login keychain, surviving `just clean`. Official releases are
# signed with Developer ID and notarized through Xcode (scripts/release.sh).
APP_SIGNING_NAME="Shrinkage Development"
APP_SIGNING_KEYCHAIN=".signing/dev.keychain-db"
# Guards only this local keychain, which holds nothing but the key above.
APP_SIGNING_PASSWORD="shrinkage-dev"

# Exit 1 with an install hint if any named tool is missing.
app_require_tools() {
    local missing=0 tool
    for tool in "$@"; do
        if ! command -v "$tool" >/dev/null 2>&1; then
            case "$tool" in
                xcodegen) ui_err "xcodegen not found. Install it with: brew install xcodegen" ;;
                xcodebuild) ui_err "xcodebuild not found. Install Xcode 16 or later from the App Store." ;;
                *) ui_err "$tool not found." ;;
            esac
            missing=1
        fi
    done
    return $missing
}

app_version_from_project() {
    sed -n 's/^ *MARKETING_VERSION: *"\(.*\)"/\1/p' project.yml | head -1
}

# "1.0.0 (1)" read from a built bundle.
app_bundle_version() {
    local plist="$1/Contents/Info.plist"
    local short build
    short="$(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' "$plist" 2>/dev/null || echo '?')"
    build="$(/usr/libexec/PlistBuddy -c 'Print CFBundleVersion' "$plist" 2>/dev/null || echo '?')"
    printf '%s (%s)' "$short" "$build"
}

app_bundle_size() {
    du -sh "$1" 2>/dev/null | cut -f1
}

# The generated project depends on project.yml and on which files exist under
# the source roots, not on their contents. Hash those so adding a Swift file
# regenerates while an edit does not. Returns 0 when it regenerated.
app_project_fingerprint() {
    {
        cat project.yml
        xcodegen --version 2>/dev/null || true
        find Sources Tests -type f | LC_ALL=C sort
    } | shasum -a 256 | cut -d' ' -f1
}

app_generate_project() {
    local fingerprint
    fingerprint="$(app_project_fingerprint)"
    if [[ -d "$APP_NAME.xcodeproj" && -f "$APP_PROJECT_HASH_FILE" ]] \
        && [[ "$(cat "$APP_PROJECT_HASH_FILE")" == "$fingerprint" ]]; then
        return 1
    fi
    rm -f "$APP_PROJECT_HASH_FILE"
    # The old project is removed first so a stale one cannot pass as fresh:
    # xcodegen can exit 0 after failing to save when its temp folder is not
    # writable, and would otherwise leave new files out of the build.
    rm -rf "$APP_NAME.xcodeproj"
    xcodegen generate --quiet
    [[ -f "$APP_NAME.xcodeproj/project.pbxproj" ]] || { ui_err "xcodegen did not write $APP_NAME.xcodeproj"; exit 1; }
    mkdir -p "$(dirname "$APP_PROJECT_HASH_FILE")"
    printf '%s\n' "$fingerprint" >"$APP_PROJECT_HASH_FILE"
    return 0
}

# Creates the signing identity on first use. Returns 0 when it was created.
app_ensure_signing_identity() {
    local keychain="$PWD/$APP_SIGNING_KEYCHAIN"
    if [[ -f "$keychain" ]]; then
        security unlock-keychain -p "$APP_SIGNING_PASSWORD" "$keychain" >/dev/null 2>&1
        return 1
    fi
    local work
    work="$(mktemp -d)"
    mkdir -p "$(dirname "$keychain")"
    /usr/bin/openssl req -x509 -newkey rsa:2048 -nodes -days 7300 \
        -keyout "$work/key.pem" -out "$work/cert.pem" -subj "/CN=$APP_SIGNING_NAME" \
        -addext "keyUsage=critical,digitalSignature" \
        -addext "extendedKeyUsage=critical,codeSigning" \
        -addext "basicConstraints=critical,CA:false" >/dev/null 2>&1
    /usr/bin/openssl pkcs12 -export -name "$APP_SIGNING_NAME" -passout "pass:$APP_SIGNING_PASSWORD" \
        -inkey "$work/key.pem" -in "$work/cert.pem" -out "$work/identity.p12" >/dev/null 2>&1
    security create-keychain -p "$APP_SIGNING_PASSWORD" "$keychain" >/dev/null
    security set-keychain-settings "$keychain"
    security unlock-keychain -p "$APP_SIGNING_PASSWORD" "$keychain" >/dev/null
    security import "$work/identity.p12" -k "$keychain" -P "$APP_SIGNING_PASSWORD" -T /usr/bin/codesign >/dev/null
    # Lets codesign use the key without a password dialog.
    security set-key-partition-list -S apple-tool:,apple:,codesign: -s -k "$APP_SIGNING_PASSWORD" "$keychain" >/dev/null
    rm -rf "$work"
    return 0
}

# Re-signs a built bundle inside-out with the local identity so embedded
# extensions keep their sandbox entitlements.
app_sign_bundle() {
    local app="$1" keychain="$PWD/$APP_SIGNING_KEYCHAIN" plugin out
    # On headless runners (e.g. GitHub Actions), codesign needs the custom
    # keychain in the user search list to resolve the private key cleanly.
    if ! security list-keychains -d user 2>/dev/null | grep -Fq "$keychain"; then
        local existing=() line
        while IFS= read -r line; do
            line="${line#"${line%%[![:space:]]*}"}"
            line="${line%\"}"
            line="${line#\"}"
            [[ -n "$line" ]] && existing+=("$line")
        done < <(security list-keychains -d user 2>/dev/null)
        security list-keychains -d user -s "$keychain" "${existing[@]+"${existing[@]}"}" >/dev/null 2>&1 || true
    fi
    if [[ -d "$app/Contents/PlugIns" ]]; then
        for plugin in "$app/Contents/PlugIns"/*.appex "$app/Contents/PlugIns"/*.xctest; do
            [[ -d "$plugin" ]] || continue
            if ! out="$(codesign --force --preserve-metadata=entitlements --timestamp=none \
                --keychain "$keychain" --sign "$APP_SIGNING_NAME" "$plugin" 2>&1)"; then
                ui_err "codesign failed for $plugin: $out"
                return 1
            fi
        done
    fi
    if ! out="$(codesign --force --preserve-metadata=entitlements --timestamp=none \
        --keychain "$keychain" --sign "$APP_SIGNING_NAME" "$app" 2>&1)"; then
        ui_err "codesign failed for $app: $out"
        return 1
    fi
}

# "created a new signing identity" or "signed", for step summaries.
app_sign() {
    local note="signed"
    if app_ensure_signing_identity; then
        note="signed with a new local identity; allow folder access once more"
    fi
    app_sign_bundle "$1" || return 1
    printf '%s' "$note"
}

# The Mac's valid Apple Development certificate, found when the build runs:
# its SHA-1 hash, or nothing when the Mac has none.
app_apple_identity() {
    security find-identity -v -p codesigning 2>/dev/null | awk '/"Apple Development/ && !found {print $2; found = 1}'
}

# Apple Developer Team ID read from the valid Apple Development certificate
# (ignoring expired certificates), or SHRINKAGE_TEAM_ID when set explicitly.
app_apple_team() {
    if [[ -n "${SHRINKAGE_TEAM_ID:-}" ]]; then
        printf '%s' "$SHRINKAGE_TEAM_ID"
        return 0
    fi
    local identity
    identity="$(app_apple_identity)"
    [[ -n "$identity" ]] || return 0
    security find-certificate -a -c "Apple Development" -p 2>/dev/null \
        | python3 -c '
import re, subprocess, sys
target = sys.argv[1].upper()
for block in re.findall(r"-----BEGIN CERTIFICATE-----.*?-----END CERTIFICATE-----", sys.stdin.read(), re.S):
    out = subprocess.check_output(
        ["/usr/bin/openssl", "x509", "-noout", "-fingerprint", "-sha1", "-subject", "-nameopt", "multiline"],
        input=block.encode(),
    ).decode()
    fp = re.search(r"sha1 Fingerprint=([0-9A-Fa-f:]+)", out, re.I)
    if fp and fp.group(1).replace(":", "").upper() == target:
        ou = re.search(r"organizationalUnitName\s*=\s*(.+)", out)
        if ou:
            print(ou.group(1).strip())
            break
' "$identity" 2>/dev/null || true
}

# Signs a local build. The Mac's certificate makes it the same app to macOS
# from any clone; the identity in .signing/ differs from clone to clone, so it
# is only for a Mac without one.
app_sign_local() {
    local app="$1" identity plugin
    identity="$(app_apple_identity)"
    if [[ -z "$identity" ]]; then
        app_sign "$app"
        return
    fi
    if [[ -d "$app/Contents/PlugIns" ]]; then
        for plugin in "$app/Contents/PlugIns"/*.appex "$app/Contents/PlugIns"/*.xctest; do
            [[ -d "$plugin" ]] || continue
            codesign --force --preserve-metadata=entitlements --timestamp=none \
                --sign "$identity" "$plugin" >/dev/null 2>&1 || { ui_err "codesign failed for $plugin"; return 1; }
        done
    fi
    codesign --force --preserve-metadata=entitlements --timestamp=none \
        --sign "$identity" "$app" >/dev/null 2>&1 || { ui_err "codesign failed for $app"; return 1; }
    printf 'signed with the Apple Development certificate'
}

# ui_run has printed the diagnostics and where the full output is kept.
app_build_failed() {
    ui_err "Build failed. The diagnostics are above."
}

app_tests_failed() {
    ui_err "Tests failed. Each failed expectation is listed above."
    ui_detail "Re-run one file with: xcodebuild ... -only-testing:ShrinkageTests/<Name>"
}

# "42 tests, 0 failed" from the last result bundle, or a plain fallback.
app_test_summary() {
    local bundle=".build/TestResults.xcresult"
    [[ -d "$bundle" ]] || { echo "result bundle not written"; return; }
    xcrun xcresulttool get test-results summary --path "$bundle" 2>/dev/null \
        | python3 -c '
import json, sys
try:
    d = json.load(sys.stdin)
    total = d.get("totalTestCount", 0)
    failed = d.get("failedTests", 0)
    skipped = d.get("skippedTests", 0)
    out = f"{total} tests, {failed} failed"
    if skipped:
        out += f", {skipped} skipped"
    print(out)
except Exception:
    print("tests passed")
' 2>/dev/null || echo "tests passed"
}

# Shrinkage processes a person started, leaving out test hosts: xcodebuild
# launches the app under test with -NSTreatUnknownArgumentsAsOpen, and
# killing one fails a test run in another checkout.
app_running_pids() {
    local pid
    for pid in $(pgrep -x "$APP_NAME" 2>/dev/null); do
        ps -o args= -p "$pid" 2>/dev/null | grep -q -- "-NSTreatUnknownArgumentsAsOpen" || echo "$pid"
    done
}

# Quit a running Shrinkage politely, then forcibly. Returns 1 if none was running.
app_quit_running() {
    [[ -n "$(app_running_pids)" ]] || return 1
    osascript -e "tell application id \"$APP_BUNDLE_ID\" to quit" >/dev/null 2>&1 || true
    local i
    for ((i = 0; i < 20; i++)); do
        [[ -n "$(app_running_pids)" ]] || return 0
        sleep 0.25
    done
    local pids
    pids="$(app_running_pids)"
    # shellcheck disable=SC2086
    [[ -n "$pids" ]] && kill $pids 2>/dev/null
    sleep 0.5
    return 0
}

# Where to install: an explicit dir, else /Applications, else ~/Applications.
app_install_dir() {
    local dir="${1:-}"
    if [[ -n "$dir" ]]; then
        dir="${dir/#\~/$HOME}"
        mkdir -p "$dir" || { ui_err "Cannot create $dir"; return 1; }
        [[ -w "$dir" ]] || { ui_err "$dir is not writable."; return 1; }
        echo "$dir"
        return 0
    fi
    if [[ -w /Applications ]]; then
        echo "/Applications"
        return 0
    fi
    mkdir -p "$HOME/Applications"
    ui_warn "/Applications is not writable; installing to ~/Applications instead."
    echo "$HOME/Applications"
}

app_installed_path() {
    local candidate
    for candidate in "/Applications/$APP_NAME.app" "$HOME/Applications/$APP_NAME.app"; do
        if [[ -d "$candidate" ]]; then
            echo "$candidate"
            return 0
        fi
    done
    return 1
}

# Tell Finder about the new bundle so "Open With", Quick Actions, Services and Spotlight see it right away.
app_register_with_launch_services() {
    local lsregister="/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"
    [[ -x "$lsregister" ]] || return 0
    "$lsregister" -f "$1" >/dev/null 2>&1 || true
    local plugin
    for plugin in "$1/Contents/PlugIns"/*.appex; do
        [[ -d "$plugin" ]] || continue
        pluginkit -a "$plugin" >/dev/null 2>&1 || true
        local pid
        pid="$(/usr/libexec/PlistBuddy -c 'Print CFBundleIdentifier' "$plugin/Contents/Info.plist" 2>/dev/null || true)"
        [[ -n "$pid" ]] && pluginkit -e use -i "$pid" >/dev/null 2>&1 || true
    done
    # Refresh the Services list so Finder sees updated services right away.
    /System/Library/CoreServices/pbs -update >/dev/null 2>&1 || true
}

# ---- Releases ---------------------------------------------------------------
# The in-app updater (Sources/Shrinkage/Updates) reads the GitHub release
# tagged "v<version>", downloads its "Shrinkage-<version>.zip" and installs it
# only if the app inside meets the running copy's designated requirement
# (same bundle id and same Developer ID team / signing identity).

app_release_tag() { printf 'v%s' "$1"; }
app_archive_name() { printf '%s-%s.zip' "$APP_NAME" "$1"; }

# The designated requirement of a signed bundle, as codesign prints it.
app_designated_requirement() {
    codesign -dr - "$1" 2>&1 | sed -n 's/^designated => //p' | head -1
}

# Unzip a release archive and check it as the updater will: valid signature,
# matching designated requirement, bundle id and version. Prints nothing;
# returns 1 with an error on the first failure.
app_check_release_archive() {
    local zip="$1" version="$2" requirement="$3" work app short bundle_id
    work="$(mktemp -d)"
    ditto -x -k "$zip" "$work" || { ui_err "Cannot unpack $zip"; rm -rf "$work"; return 1; }
    app="$work/$APP_NAME.app"
    if [[ ! -d "$app" ]]; then
        ui_err "$zip does not contain $APP_NAME.app at its top level."
        rm -rf "$work"; return 1
    fi
    if ! codesign --verify --deep --strict -R="$requirement" "$app" 2>/dev/null; then
        ui_err "$APP_NAME.app in $zip does not match its expected code signature."
        rm -rf "$work"; return 1
    fi
    bundle_id="$(/usr/libexec/PlistBuddy -c 'Print CFBundleIdentifier' "$app/Contents/Info.plist" 2>/dev/null)"
    if [[ "$bundle_id" != "$APP_BUNDLE_ID" ]]; then
        ui_err "$zip holds bundle identifier '$bundle_id', not $APP_BUNDLE_ID."
        rm -rf "$work"; return 1
    fi
    short="$(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' "$app/Contents/Info.plist" 2>/dev/null)"
    if [[ "$short" != "$version" ]]; then
        ui_err "$zip holds version '$short', not $version."
        rm -rf "$work"; return 1
    fi
    rm -rf "$work"
}
