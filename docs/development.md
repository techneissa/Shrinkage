# Development

[Back to the README](../README.md). Project architecture and contributor conventions are in
[AGENTS.md](../AGENTS.md).

## Building and Testing

You need Xcode 16 or later, [xcodegen](https://github.com/yonaskolb/XcodeGen) and
[just](https://github.com/casey/just):

```sh
brew install xcodegen just ghostscript ffmpeg
just doctor                # check the toolchain, signing and installed app
just run                   # build Debug, quit any running copy, launch
just run ~/Desktop/a.pdf   # same, and open the given files in it
just test                  # run the unit tests
just lint                  # check the shell scripts (brew install shellcheck)
just install               # build Release and install into /Applications
just install --open        # same, then launch it
just uninstall             # move the installed app to the Trash
just icon path/to/icon-1024.png   # generate the app icon set from one PNG
just release               # archive, Developer ID sign, notarize, zip and update the cask
just update-test           # test in-app updating end to end against a local server
just clean                 # remove build products and the generated Xcode project
```

`just install` falls back to `~/Applications` when `/Applications` is not writable, or takes
`--dir` for another location. The Xcode project is regenerated only when `project.yml` or the set
of source files changes. Builds and tests show a spinner and one line per error or failed test;
the full output of a failed step is kept in a log file whose path is printed with the error. Set
`NO_LIVE=1` for one line per build step instead of the spinner, or `UI_VERBOSE=1` to print every
line.

`Shrinkage.xcodeproj` and `Info.plist` are generated from `project.yml`; do not edit them by hand.

## Signing

Local builds (`just run`, `just build`, `just test`, `just install`) are signed with this Mac's
valid Apple Development certificate, discovered automatically at build time. macOS remembers privacy
answers such as folder access per signing identity, so you answer once even across clean clones. A
Mac without an Apple Development certificate falls back to a self-signed "Shrinkage Development"
identity created on first build in `.signing/` (a local keychain kept out of `just clean`).

## Releasing

Official releases are signed with **Developer ID Application** and **notarized** through Apple's
cloud-managed signing via Xcode.

Once per Mac that ships: sign in to your paid Apple Developer Program account under **Xcode >
Settings > Apple Accounts** with a valid Apple Development certificate in the login keychain. The
team ID is read automatically from the valid certificate (or overridden with `SHRINKAGE_TEAM_ID`),
so no team ID or credentials are stored in the repository. Keep the Mac unlocked while releasing so
macOS allows `xcodebuild` to access Xcode's sign-in.

1. Raise `MARKETING_VERSION` (and `CURRENT_PROJECT_VERSION`) in `project.yml` and commit.
2. Run `just release`. It archives Release with Hardened Runtime enabled, exports with Developer ID
   Application, uploads to Apple's notary service, waits and staples the ticket, checks `spctl`,
   writes `dist/Shrinkage-<version>.zip`, verifies the archive the same way the in-app updater does,
   and updates the version and sha256 in `packaging/homebrew/shrinkage.rb`.
   - `just release --sign-only` stops after Developer ID signing without uploading to Apple.
   - `just release --finish` resumes notarization polling for an archive already uploaded.
3. Publish the zip as a GitHub release tagged `v<version>`:
   `gh release create v1.2.3 dist/Shrinkage-1.2.3.zip --title 1.2.3`. The updater reads
   `releases/latest`, which skips drafts and prereleases, and accepts only the asset named
   `Shrinkage-<version>.zip` for that tag.
4. Commit the cask change, then update `Casks/shrinkage.rb` in
   [techneissa/homebrew-tap](https://github.com/techneissa/homebrew-tap).

Installed copies accept an in-app update only when the downloaded bundle satisfies the running
copy's designated requirement (same bundle identifier and same Apple Developer Team ID). A copy you
built locally with an Apple Development or self-signed certificate therefore refuses an in-app
update to a Developer ID release; update local builds by building again.

## Testing Updates

`just update-test` verifies the in-app updater end to end without GitHub or Apple's notary. It
builds two versions locally (`scripts/release.sh --local`), installs the older copy in
`.build/update-test`, serves a fake `releases/latest` from `127.0.0.1`, and launches the old copy
in the background pointed at it. A tampered zip, one signed by another identity, one signed ad hoc,
one whose version was edited after signing and one holding the old version must all be refused with
the old copy still running; the good zip must install and relaunch. Quit Shrinkage first: the test
copies share its preferences, which are saved before the run and put back after it.

To point an installed copy at another feed by hand:
`defaults write dev.techneissa.Shrinkage updateFeedURL http://127.0.0.1:8000/latest.json`, and
`defaults delete dev.techneissa.Shrinkage updateFeedURL` to go back to GitHub.
