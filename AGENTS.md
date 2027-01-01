# AGENTS.md

Shrinkage is a macOS 14+ SwiftUI app that shrinks PDFs, images, video, audio and Office files
without modifying the originals. See `docs/guide.md` for user-facing behavior and
`docs/development.md` for building, testing and releasing.

## Product invariants

- Originals are never modified. Results are written to an output folder (or beside the original
  with a `-shrunk` suffix when the folder name is blank); a destination equal to the source is
  an error, never an overwrite.
- Errors are shown inline, never as modal alerts.
- Unsupported, locked, signed or DRM-protected files are refused with a message, never dropped
  silently.
- Every action reachable from the file list acts on the whole selection, not just one row.
- Window geometry and user settings persist across launches. Only clearly session-only state
  (such as the job list and activity log) resets on quit.
- Text fields keep Password AutoFill and other popups suppressed through
  `Support/TextFieldPolicy.swift` and `.autocorrectionDisabled()` on window roots; do not scatter
  per-view overrides.
- Buttons carry `.focusEffectDisabled()` (directly or via a container) so macOS 14+ does not draw
  keyboard focus rings on buttons when a window opens. Lists and text fields keep their focus ring.

## Architecture and layout

- `Sources/Shrinkage/Backends/<Kind>/`: one backend per file kind, conforming to
  `ShrinkageBackend`. `BackendRegistry.swift` matches files by uniform type.
- `Sources/Shrinkage/Model/ShrinkageModel.swift`: the single place that mutates jobs.
  `ShrinkageModel+*.swift` hold read-side helpers, row actions and result writing.
- `Sources/Shrinkage/Updates/`: GitHub Releases update feed, download, signature verification
  (`UpdateVerifier` checks the running app's designated requirement) and atomic bundle swap.
- `Sources/Shrinkage/Views/`: SwiftUI views. Menus and keyboard shortcuts live in
  `App/ShrinkageApp.swift`.
- Themes (`Views/AppTheme.swift`, `Views/ThemedSurface.swift`): cards, panes and tracks use
  `.themedSurface(_:cornerRadius:)`, prominent buttons use `.themedProminentButton()`, and chosen
  segments use `SelectionPill`, so Standard, Liquid Glass and Frosted cover every view. Keep the
  macOS 14/15 fallback for Liquid Glass. Windows use `.themedWindowBackground()` and `WindowTheming`.
- `Sources/QuickAction/`: sandboxed Finder Quick Action extension (`ShrinkageQuickAction.appex`),
  embedded in `Contents/PlugIns/`.
- `scripts/`: every `just` recipe calls a script here. Shared helpers live in `scripts/lib/app.sh`.

## Working in this repo

- Use `just doctor`, `just run`, `just test`, `just install` and `just release`. Only invoke
  `xcodebuild` directly when re-running a single test.
- Run `just lint` after editing anything under `scripts/`.
- After changing `Updates/` or the release scripts, quit Shrinkage and run `just update-test`.
- `Shrinkage.xcodeproj` and `Info.plist` are generated from `project.yml` via XcodeGen. Edit
  `project.yml`, never the generated project.
- Swift 6 with strict concurrency (`SWIFT_STRICT_CONCURRENCY: complete`). Model code is `@MainActor`;
  backends and update helpers are `Sendable`.
- Tests use Swift Testing under `Tests/ShrinkageTests`. Focus tests on user-facing risks: broken
  or wrong compression output, overwritten or mishandled protected files, lost settings, unsafe
  updates, crashes, hangs, stuck cancellation, or regressions for reported bugs.
