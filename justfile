# Shrinkage. Run `just` to list recipes.

set positional-arguments

default:
	@just --list --unsorted

# Build Debug, replace the running copy, and launch. Pass files to open them.
run *files:
	./scripts/build.sh run "$@"

# Build Debug without launching
build config="Debug":
	./scripts/build.sh build "{{config}}"

# Run the unit tests
test:
	./scripts/build.sh test

# Build Release and install into /Applications (or ~/Applications). Flags: --open, --dir DIR
install *flags:
	./scripts/build.sh install "$@"

# Move the installed app to the Trash. Add --settings to clear preferences too.
uninstall *flags:
	./scripts/uninstall.sh "$@"

# Check Xcode, xcodegen, Ghostscript and the installed app
doctor:
	./scripts/doctor.sh

# Generate the app icon set from one square PNG
icon png:
	./scripts/make-icon.sh "{{png}}"

# Archive Release, Developer ID sign, notarize, zip into dist/, and update the Homebrew cask
release *flags:
	./scripts/release.sh "$@"

# Test in-app updating end to end against a local server: install, relaunch, refusals
update-test:
	./scripts/update-test.sh

# Lint the shell scripts, except the vendored cli-ui.sh (brew install shellcheck)
lint:
	@command -v shellcheck >/dev/null || { echo "shellcheck not found. Install it with: brew install shellcheck" >&2; exit 1; }
	shellcheck -x -P SCRIPTDIR scripts/*.sh scripts/lib/app.sh

# Remove build products and the generated Xcode project
clean:
	rm -rf .build Shrinkage.xcodeproj dist
