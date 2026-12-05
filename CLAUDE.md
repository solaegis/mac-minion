# MacMinion

A native macOS app in SwiftUI. It runs on this Mac only, with a local
SwiftData database and no server.

## Layout

- `Sources/MacMinion/` the app. `App.swift` has the window, menus, and the database location.
- `Sources/MacMinionKit/` rules and data logic with no SwiftUI. Tests in `Tests/MacMinionKitTests/`.
- `Package.swift` a Swift package. There is no Xcode project.
- `Taskfile.yaml` the local developer entry point (`task build`, `task test`, …). `build.sh` and `tools/` are what those tasks run.
- `Icon/AppIcon.icon` the app icon, an Icon Composer file (JSON plus SVG layers). The build compiles it with `tools/make_icon.sh`; `tools/icon_review.sh` renders every look into one PNG.
- `docs/` the brief, the screen index, and the user stories, when they exist.

## Build and check

Use [go-task](https://taskfile.dev) (`task --list`). Scripts under `build.sh` and `tools/` stay the implementation.

- Build and install: `task build`. Add `task build:open` to restart the app with the new build. The build shows warnings; fix them.
- Clean scratch builds (then rebuild from scratch): `task clean`.
- Unit tests: `task test`.
- Self-test (the app's real functions on a /tmp store): `task selftest`. Exit 0 when every check passes. Add a check for every story with logic, in its area's file in `SelfTest/`. It launches behind the app in use (`open -g`) and never activates itself; failed area groups retry once in the same process.
- UI text goes through the string catalogs: SwiftUI literals, or `String(localized:)` (with `bundle: .module` in MacMinionKit) for text built as a `String`. `task strings` lists keys the code uses that a catalog lacks; add each with de, es, fr, and ru. AI prompts, data keys, and file names stay as written.
- After every UI change, take snapshots with sample data and look at them: `task snap`.
  It writes `/tmp/MacMinion-shots/<page>-light.png` and `-dark.png` for every sidebar page, and `settings-<tab>-light.png` and `-dark.png` for every Settings tab, then quits. `APP_SNAPSHOT_PAGES=all,settings task snap` limits the pages. The main window is set to 1180 x 760 (`APP_SNAPSHOT_SIZE=1600x900` picks another), and each page is also taken at the minimum size as `<page>-min-light.png` and `-dark.png`. Read the run's `SNAPSHOT warning:` lines: they say when the window was not the key window, or did not keep its size (then there are no `-min` pictures). Each run also copies its PNGs to `snapshots/` in the repo (git-ignored), replacing only the pages it took, so the latest of every page stays there for review.
  For a panel, sheet, or popover, add a capture to `Snapshot.swift` like the Settings loop.
- Snapshots, seed data, and the self-test refuse to run without `APP_STORE` in /tmp.
- Never test against the real database in `~/Library/Application Support/MacMinion/`.
- Then check the grid: `task grid` and `task layout`. Both print PASS.
- Then check the macOS rules: `task hig` (raw colors, font sizes, motion, glass, sheet focus, standard shortcuts). It prints PASS. Fix what it flags or mark the line `// hig: ok <why>`. Its warnings (taps with no keyboard path) are known gaps in `design/MACOS-UI-ARCHITECTURE.md`; add no new ones.
- Full automated loop: `task verify` (test → selftest → snap → grid → layout → hig → strings).
- A change is done when the build has no errors, the grid checks pass, and you looked at the light and dark snapshots.

## Design rules

- Design rules: `design/DESIGN-SYSTEM.md`. Use its tokens; never raw colors, radii, or durations.
- macOS structure and platform rules (windows, menus, toolbar, sheets, settings, keyboard, accessibility), from Apple's HIG: `design/MACOS-UI-ARCHITECTURE.md`. Read it before adding a window, page, sheet, menu item, or setting, and run its review checklist (section 11) on every UI change.

- Use Apple's controls and system styles. Only the accent color is custom: `UI/Theme.swift` (`ThemeStore.defaultID`). People change it, and light or dark mode, in Settings > Appearance.
- Views use `.tint`, `Palette.accent`, `Palette.accentText` (accent-colored text), and `Palette.onAccent` (text on an accent fill). Never hard-code colors, radii, or durations in views.
- Compare accents: add `APP_ACCENT=<id>` to the snapshot command.
- Spacing comes from `Space` in `UI/Grid.swift`, on a 4 pt grid. Mark custom pages and cards with `.gridArea` and `.gridProbe`.
- Windows open calm: `.noInitialFocus()` on every window and sheet (no focus ring or selected text on open), `.fitsContent()` on sheets and Settings tabs (no scroll bar with nothing to scroll). System scroll bars. Both in `UI/WindowBehavior.swift`.
- Settings: one tab per topic in `SettingsView.swift`, one grouped Form per tab. Add a case to `SettingsTab` for a new tab.
- Window chrome (title bar, toolbar, sidebar, menus, sheets) stays system. Buttons use system styles, like `.borderedProminent`.
- Colors: `.primary`, `.secondary`, `.tint`, and system colors. Never fixed grays or white for text.
- Every action has a menu bar item and a keyboard shortcut.
- `Label` for icon and text pairs. SF Symbols for icons.
- `ContentUnavailableView` for empty states.
- Liquid Glass belongs to floating controls only, never to content.

## Skills

The bama plugin has a skill for each step: `mac-design` (design rules),
`design-system` (accent and tokens), `layout-grid`, `ux-design`,
`swift-swiftui`, `os-integrations`, `performance`, `build-and-verify`,
`test-mac-app`, `app-icon`, `user-stories`, and `improve-loop`. Use them.

## Agents

- Drive the app with `macminion` (the app binary, linked to `~/.local/bin/macminion` by `build.sh`). See `.claude/skills/macminion/SKILL.md`. Commands live in `Sources/MacMinion/Agent/AgentCommands.swift` and call the same model code as the window.
- Check it: `check-agent-cli.sh macminion` from the bama agent-cli skill (starts a test copy, never the real app).

## Git

- Commit after each working change, with a message that says what the user can now do.
