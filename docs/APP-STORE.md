# Mac App Store readiness

Engineering prep for a dual-channel ship: **direct** (GitHub Releases + Sparkle) and **Mac App Store** (sandboxed, StoreKit tips). Submit to App Store Connect only at the next full release (target `v1.0.0`). Do not treat this doc as permission to cut that release today.

## Bundle and signing

| Item | Value |
| --- | --- |
| Bundle ID | `com.solaegis.macminion` |
| Category | Productivity (`public.app-category.productivity`) |
| Minimum OS | macOS 26, Apple Silicon |
| Direct signing | MacMinion Release / Apple Development (existing) |
| MAS app signing | Apple Distribution / “3rd Party Mac Developer Application” |
| MAS installer | “3rd Party Mac Developer Installer” (`SIGN_INSTALLER_IDENTITY`) |

## Build flavors

```bash
task build                    # direct (Sparkle)
task build:appstore           # MAS sandbox, no Sparkle
task build:appstore -- --package dist   # also productbuild .pkg when installer identity exists
```

`MACMINION_APP_STORE=1` (set by `--app-store`) selects a separate scratch path, defines `APP_STORE`, and omits Sparkle. Sandbox entitlements from [`MacMinion.AppStore.entitlements`](../MacMinion.AppStore.entitlements) are applied when packaging (`--package` / `APP_DEST`) or when `MACMINION_APP_STORE_SANDBOX=1`. Plain `task build:appstore` skips the sandbox so `/tmp` selftest and local UI checks still work.

## App Store Connect checklist (before first submit)

1. App record for macOS, bundle ID `com.solaegis.macminion`.
2. Privacy Policy URL: `https://solaegis.github.io/mac-minion/privacy.html`.
3. App Privacy nutrition labels (see below).
4. Sign the **Paid Applications Agreement** (required for tip IAPs even when the app is free).
5. Create Consumable IAPs (localized names/prices):
   - `com.solaegis.macminion.tip.small`
   - `com.solaegis.macminion.tip.medium`
   - `com.solaegis.macminion.tip.large`
6. Screenshots for Mac (use `task snap` exports; crop to ASC sizes).
7. Review notes (draft below).
8. Export compliance / encryption answers (HTTPS only; standard exemptions usually apply).
9. Upload `.pkg` via Transporter or `xcrun altool` / `notarytool` as Apple documents for Mac App Store packages.

## App Privacy answers (starting point)

| Data type | Collect? | Linked to identity? | Tracking? | Notes |
| --- | --- | --- | --- | --- |
| Product interaction / diagnostics | No (not by solaegis) | — | No | Local only |
| Contact info | No | — | No | |
| User content (game files) | No upload to solaegis | — | No | Stays on device; optional AI only if user allows |
| Identifiers | No | — | No | |
| Purchases | Apple processes tips | Via Apple | No | Tip jar IAP |

Optional AI: disclose that the user may send content to third-party AI providers they configure; Apple Intelligence stays on-device.

## Review notes (draft)

```text
MacMinion manages Elder Scrolls Online addon folders the user selects.

Sandbox: user must Choose… (or confirm Live/PTS once) so we get a security-scoped bookmark to Documents/…/AddOns. Backups use a second chosen folder.

Network: ESOUI/MMOUI for catalog and downloads; optional AI providers the user enables in Settings.

Tips: consumable IAPs unlock nothing. No license keys. No Sparkle / external updater in this build.

Demo: install any free ESOUI addon into a chosen AddOns folder, or use Live if ESO is installed. AI can stay Off.
```

## Dual channel rules

- Same bundle ID for both channels; do not install both over each other expecting shared Sparkle updates.
- Direct builds keep Sparkle + Buy Me a Coffee link.
- MAS builds: no Sparkle, no BMC link in-app, StoreKit tip section instead.
- GitHub Releases remain the direct channel; MAS ship happens only when cutting the agreed full release.
