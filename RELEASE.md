# Releasing MacMinion

How to cut and publish a new MacMinion release. The GitHub Actions workflow in [`.github/workflows/release.yaml`](.github/workflows/release.yaml) does the build, signing, GitHub Release, Sparkle feed, and docs redeploy when you push a version tag. This file is the checklist before and after that tag.

MacMinion ships two channels when App Store is live: **direct** (this checklist + Sparkle) and **Mac App Store** (sandboxed build). Engineering prep and Connect steps live in [`docs/APP-STORE.md`](docs/APP-STORE.md). Do not submit to App Store Connect until the agreed full release (target `v1.0.0`).

## Versioning

- Tags are semantic: `vMAJOR.MINOR.PATCH` (for example `v0.6.0`). The historical first ship was `v0.5`; keep that tag as-is.
- The tag name without the leading `v` is the app’s short version (`CFBundleShortVersionString`) and must match a CHANGELOG heading exactly: `## 0.6.0 — YYYY-MM-DD`.
- The release workflow extracts notes with awk on that heading’s second field (`$2`). A heading like `## 0.6` will not match tag `v0.6.0`.
- Never force-push `main` or an existing release tag.

## Secrets (GitHub Actions)

Required repository secrets (never print them):

| Secret | Purpose |
| --- | --- |
| `SIGNING_CERT_P12_BASE64` | Base64 of the “MacMinion Release” `.p12` |
| `SIGNING_CERT_PASSWORD` | Password for that `.p12` |
| `SPARKLE_ED_PRIVATE_KEY` | Sparkle EdDSA private key (key-file format: base64 seed). Public half is `SUPublicEDKey` in `Info.plist.in`. |

CI signs with the stable **MacMinion Release** identity so TCC answers survive updates. Releases are not Apple Developer ID and are not notarized.

## Actions settings (required for the feed PR)

Under **Settings → Actions → General → Workflow permissions**:

- **Read and write permissions** (workflows may still narrow with a `permissions:` block).
- **Allow GitHub Actions to create and approve pull requests** must stay on.

Without that checkbox, the Release job publishes the GitHub Release and pushes `feed/X.Y.Z`, then fails with `GitHub Actions is not permitted to create or approve pull requests`. Re-enable it, then open and squash-merge the feed branch (or finish `site/appcast.xml` by hand as in step 6 below).

```bash
# Confirm (expect can_approve_pull_request_reviews: true)
gh api repos/solaegis/mac-minion/actions/permissions/workflow
```

## Checklist

Replace `X.Y.Z` with the version you are shipping (for example `0.6.0`).

### 1. Local verify

On Apple Silicon with Xcode 26:

```bash
task build
task test
task selftest
task strings
```

All must pass. `task strings` must report **0 keys missing**. Prefer a `/tmp` `APP_STORE` for self-test and snapshots; never point tests at `~/Library/Application Support/MacMinion/`.

### 2. Docs ready

- [`CHANGELOG.md`](CHANGELOG.md) has `## X.Y.Z — YYYY-MM-DD` with the user-facing notes for this ship, and a fresh empty `## Unreleased` above it.
- User docs match the ship: [`README.md`](README.md) and [`site/pages/`](site/pages/) (especially Game Folder, Settings, AI, install).
- Commit those changes on `main` (local commit/merge is fine; pushing needs express permission).

### 3. Push `main`

```bash
git push origin main
```

Only with express permission to update remote `main`.

### 4. CI green

Confirm the CI workflow on that `main` commit is green (`gh run list --branch main --limit 5`). Do not tag a red commit.

### 5. Tag and push the tag

```bash
git checkout main
git pull --ff-only
git tag -a "vX.Y.Z" -m "MacMinion X.Y.Z"
git push origin "vX.Y.Z"
```

Pushing the tag starts the **Release** workflow.

### 6. Watch the Release workflow

It should:

1. Import the release signing certificate into a temporary keychain.
2. Build and sign with `MACMINION_VERSION=X.Y.Z` and `MACMINION_BUILD` = the run number (`task build -- --package dist`).
3. Zip `MacMinion-X.Y.Z-macos-arm64.zip`.
4. Sparkle-sign the zip (EdDSA) and verify the signature.
5. Create the GitHub Release titled `MacMinion X.Y.Z` with notes from the matching CHANGELOG section (or generated notes if that section is missing).
6. Open a short-lived PR (`feed/X.Y.Z`) that prepends the item to `site/appcast.xml`, wait for required `swift test`, squash-merge as `Update feed: MacMinion X.Y.Z`, and delete the branch.
7. Dispatch `pages.yml` so the docs site and feed redeploy.

Watch with `gh run list --workflow=release.yaml --limit 3` and open the run if anything fails.

If step 6 fails (feed PR or merge), the GitHub Release and zip are still good. Finish by hand: copy `sparkle:edSignature` and `length` from the “Sign the update for Sparkle” log into `site/appcast.xml` (newest first, `sparkle:version` = that run’s number), commit and push `main`, then `gh workflow run pages.yml --ref main`.

### 7. Smoke after publish

- Release asset: `MacMinion-X.Y.Z-macos-arm64.zip` on the GitHub Release.
- Appcast: `https://solaegis.github.io/mac-minion/appcast.xml` lists `<sparkle:shortVersionString>X.Y.Z</sparkle:shortVersionString>`.
- Docs site: install and feature pages still load at `https://solaegis.github.io/mac-minion/`.
- Optional: install the zip on a Mac, confirm Gatekeeper first-open, and Check for MacMinion Updates… from an older build.

### 8. Announcements (optional)

Drafts and venue notes live in [`docs/LAUNCH-KIT.md`](docs/LAUNCH-KIT.md). They are not part of the automated cut. Remember r/elderscrollsonline bans AI mentions in any form.

## Flow

```text
docs + CHANGELOG → push main → CI green → tag vX.Y.Z → Release workflow → feed PR merge → Pages
```

## Mac App Store (full release only)

After the direct channel for `vX.Y.Z` is green, and only when that version is the agreed App Store debut (or a later MAS update):

1. `task build:appstore -- --package dist` with Apple Distribution + Installer identities (`SIGN_IDENTITY`, `SIGN_INSTALLER_IDENTITY`).
2. Confirm tip IAPs exist in App Store Connect (`docs/APP-STORE.md`).
3. Upload `dist/MacMinion.pkg`, attach the privacy URL, screenshots, and review notes.
4. Submit for review. Direct Sparkle users are unaffected.

## Related

- [`CHANGELOG.md`](CHANGELOG.md) — release notes source
- [`docs/APP-STORE.md`](docs/APP-STORE.md) — MAS build flavor, Connect checklist, review notes
- [`docs/LAUNCH-KIT.md`](docs/LAUNCH-KIT.md) — repo About, topics, off-GitHub drafts
- [`SECURITY.md`](SECURITY.md) — only the latest release gets fixes
