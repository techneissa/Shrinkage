#!/usr/bin/env bash
# Build, test, launch, or install Shrinkage.
#
# Usage:
#   scripts/build.sh run [Debug|Release] [file...]   build, replace the running copy, open files
#   scripts/build.sh build [Debug|Release]
#   scripts/build.sh test [Debug|Release]
#   scripts/build.sh build-tests [Debug|Release]     compile and sign tests without running them
#   scripts/build.sh run-tests [Debug|Release]       run tests built by build-tests
#   scripts/build.sh install [--open] [--dir DIR]     Release build into /Applications
#
# The Xcode project is regenerated only when project.yml changed. A running
# Shrinkage is quit before a new copy is launched or installed, otherwise
# `open` would just bring the old binary to the front.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
export UI_REPO_ROOT="$ROOT"
# shellcheck source=lib/cli-ui.sh
source "$ROOT/scripts/lib/cli-ui.sh"
# shellcheck source=lib/app.sh
source "$ROOT/scripts/lib/app.sh"
cd "$ROOT"

MODE="${1:-run}"
shift || true

CONFIG=""
OPEN_AFTER_INSTALL=0
INSTALL_DIR="${SHRINKAGE_INSTALL_DIR:-}"
FILES=()
while [[ $# -gt 0 ]]; do
    case "$1" in
        Debug|Release|debug|release) CONFIG="$(tr '[:lower:]' '[:upper:]' <<<"${1:0:1}")${1:1}" ;;
        --open) OPEN_AFTER_INSTALL=1 ;;
        --dir) shift; INSTALL_DIR="${1:-}" ;;
        --dir=*) INSTALL_DIR="${1#--dir=}" ;;
        -h|--help) sed -n '2,10p' "$0"; exit 0 ;;
        *) FILES+=("$1") ;;
    esac
    shift
done

case "$MODE" in
    run|build|test|build-tests|run-tests|install) ;;
    *) ui_err "Unknown mode '$MODE'. Use run, build, test, build-tests, run-tests or install."; exit 2 ;;
esac
if [[ -z "$CONFIG" ]]; then
    case "$MODE" in
        install) CONFIG="Release" ;;
        *) CONFIG="Debug" ;;
    esac
fi

if [[ ${#FILES[@]} -gt 0 && "$MODE" != "run" ]]; then
    ui_err "Files can only be passed to 'run'."
    exit 2
fi
for f in "${FILES[@]+"${FILES[@]}"}"; do
    [[ -e "$f" ]] || { ui_err "No such file: $f"; exit 2; }
done

if [[ "$MODE" == "run-tests" ]]; then
    app_require_tools xcodebuild || exit 1
    UI_TOTAL_STEPS=2
    ui_banner "Shrinkage" "Run tests $CONFIG"
    XCODEBUILD=(xcodebuild -project Shrinkage.xcodeproj -scheme Shrinkage -configuration "$CONFIG"
        -destination 'platform=macOS' -derivedDataPath .build)
    ui_step 1 "Run tests"
    rm -rf .build/TestResults.xcresult
    if ! ui_run "${XCODEBUILD[@]}" -resultBundlePath .build/TestResults.xcresult test-without-building; then
        app_tests_failed
        exit 1
    fi
    ui_step_done "all tests passed"
    ui_step 2 "Report"
    ui_step_done "$(app_test_summary)"
    ui_done "Tests passed" "Re-run one file with: xcodebuild ... -only-testing:ShrinkageTests/<Name>"
    exit 0
fi

app_require_tools xcodegen xcodebuild || exit 1

UI_TOTAL_STEPS=3
case "$MODE" in
    run) SUBTITLE="Build $CONFIG and launch" ;;
    build) SUBTITLE="Build $CONFIG" ;;
    test) SUBTITLE="Test $CONFIG"; UI_TOTAL_STEPS=4 ;;
    build-tests) SUBTITLE="Build tests $CONFIG"; UI_TOTAL_STEPS=2 ;;
    install) SUBTITLE="Install $CONFIG $(app_version_from_project)" ;;
esac
ui_banner "Shrinkage" "$SUBTITLE"

ui_step 1 "Xcode project"
if app_generate_project; then
    ui_step_done "regenerated from project.yml"
else
    ui_step_done "up to date"
fi

# `app_sign_local` re-signs the embedded Quick Action inside Shrinkage.app with
# a local certificate after the previous build. Drop that stamped copy before
# an incremental xcodebuild so CopyPlugIns refreshes it with the ad-hoc product
# instead of failing ValidateEmbeddedBinary on the signing mismatch.
rm -rf ".build/Build/Products/$CONFIG/Shrinkage.app/Contents/PlugIns/ShrinkageQuickAction.appex"

if [[ "$MODE" == "test" || "$MODE" == "build-tests" ]]; then
    XCODEBUILD=(xcodebuild -project Shrinkage.xcodeproj -scheme Shrinkage -configuration "$CONFIG"
        -destination 'platform=macOS' -derivedDataPath .build)
    ui_step 2 "Build for testing"
    if ! ui_run "${XCODEBUILD[@]}" \
        ENABLE_DEBUG_DYLIB=NO \
        COMPILER_INDEX_STORE_ENABLE=NO \
        build-for-testing; then
        app_build_failed "just test"
        exit 1
    fi
    # The tests run inside the app, so it gets the same identity as
    # `just run`: a plain `xcodebuild test` signs ad hoc on every build, and
    # macOS would treat each test run as a new app for privacy answers.
    SIGNED="$(app_sign_local ".build/Build/Products/$CONFIG/Shrinkage.app")" || exit 1
    ui_step_done "compiled · $SIGNED"
    if [[ "$MODE" == "build-tests" ]]; then
        ui_done "Test build ready" "Run with: ./scripts/build.sh run-tests"
        exit 0
    fi
    ui_step 3 "Run tests"
    rm -rf .build/TestResults.xcresult
    if ! ui_run "${XCODEBUILD[@]}" -resultBundlePath .build/TestResults.xcresult test-without-building; then
        app_tests_failed
        exit 1
    fi
    ui_step_done "all tests passed"
    ui_step 4 "Report"
    ui_step_done "$(app_test_summary)"
    ui_done "Tests passed" "Re-run one file with: xcodebuild ... -only-testing:ShrinkageTests/<Name>"
    exit 0
fi

ui_step 2 "Build $CONFIG"
if ! ui_run xcodebuild \
    -project Shrinkage.xcodeproj \
    -scheme Shrinkage \
    -configuration "$CONFIG" \
    -destination 'platform=macOS' \
    -derivedDataPath .build \
    build; then
    app_build_failed "just build"
    exit 1
fi
APP=".build/Build/Products/$CONFIG/Shrinkage.app"
[[ -d "$APP" ]] || { ui_err "Build reported success but $APP is missing."; exit 1; }
SIGNED="$(app_sign_local "$APP")" || exit 1
ui_step_done "$(app_bundle_version "$APP") · $(app_bundle_size "$APP") · $SIGNED"

case "$MODE" in
    build)
        ui_step 3 "Collect"
        ui_step_done "$APP"
        ui_done "Built" "Launch with: open $APP"
        ;;

    run)
        ui_step 3 "Launch"
        if app_quit_running; then
            ui_detail "quit the running copy"
        fi
        if [[ ${#FILES[@]} -gt 0 ]]; then
            open -a "$ROOT/$APP" -- "${FILES[@]}"
            ui_step_done "opened ${#FILES[@]} file$([[ ${#FILES[@]} -eq 1 ]] || echo s)"
        else
            open "$APP"
            ui_step_done "launched"
        fi
        ui_done "Running" "Debug build. Logs: log stream --predicate 'process == \"Shrinkage\"'"
        ;;

    install)
        ui_step 3 "Install"
        DEST_DIR="$(app_install_dir "$INSTALL_DIR")" || exit 1
        DEST="$DEST_DIR/Shrinkage.app"
        PREVIOUS=""
        if [[ -d "$DEST" ]]; then
            PREVIOUS="$(app_bundle_version "$DEST")"
        fi
        if app_quit_running; then
            ui_detail "quit the running copy"
        fi
        # ditto keeps bundle metadata and resource forks that cp -R can drop.
        STAGING="$DEST_DIR/.Shrinkage.app.installing"
        rm -rf "$STAGING"
        ditto "$APP" "$STAGING"
        rm -rf "$DEST"
        mv "$STAGING" "$DEST"
        app_register_with_launch_services "$DEST"
        if [[ -n "$PREVIOUS" ]]; then
            ui_step_done "$DEST (replaced $PREVIOUS)"
        else
            ui_step_done "$DEST"
        fi
        if (( OPEN_AFTER_INSTALL )); then
            open "$DEST"
            ui_info "opened $DEST"
        fi
        ui_done "Installed $(app_bundle_version "$DEST")" \
            "Open it from Spotlight or Launchpad. Remove it with: just uninstall"
        ;;
esac
