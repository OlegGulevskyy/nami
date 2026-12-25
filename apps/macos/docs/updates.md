# Releases

Release from this Mac, from the repository root:

```sh
make release                  # next patch version, e.g. 1.1.3 → 1.1.4
make release VERSION=1.2.0    # a specific version
make release NOTES="Fixes the paste delay." TEST=1
```

It releases the current commit, which must be committed and on GitHub `master`.
It builds with the local build cache, signs with the Developer ID certificate in
Keychain, notarizes with the `nami-notary` profile, signs the update with the
Sparkle key in Keychain, creates the GitHub release and tag, uploads the ZIP and
`appcast.xml`, then advances the stable update feed. A small change takes about
two to three minutes. Release notes default to the commit subjects since the last
release. Tests run only with `TEST=1`. If anything fails before publishing,
nothing is released; run it again.

One-time setup on the Mac: `xcrun notarytool store-credentials nami-notary`
(Apple ID, team ID, and an app-specific password), `gh auth login`, and the
Developer ID certificate and Sparkle key in the login keychain.

The version comes from the tag and the build number is one above the published
feed, so no version-bump commit is needed. Release versions must increase. Tags
must have the form `vMAJOR.MINOR.PATCH` without leading zeros or prerelease
suffixes. Never move or reuse a published version tag.

## Building a release in the cloud

GitHub Actions can do the same work when the Mac is not available. Publishing a
release on GitHub no longer starts it. Create and publish the release on GitHub,
then run **Actions → Build and release Nami → Run workflow** with its tag. It
runs the tests, builds the Apple Silicon app from scratch, signs, notarizes, and
publishes, which takes about 13 minutes.

## One-time GitHub setup

Workflow: `.github/workflows/macos.yml` in `OlegGulevskyy/nami`.
It runs on GitHub's Apple Silicon `xcode-27` runner, using Xcode 27.0.
Pull requests run tests and an ad-hoc build without importing signing secrets.
Manual release runs perform the signing and upload steps.

Configure these repository Actions secrets:

| Secret | Value |
| --- | --- |
| `MACOS_CERTIFICATE_P12_BASE64` | Base64 of the existing Developer ID Application certificate **and private key**, exported as encrypted P12. |
| `MACOS_CERTIFICATE_PASSWORD` | Password protecting that P12 export. |
| `SPARKLE_PRIVATE_KEY` | Existing Nami Sparkle private key, exported using `generate_keys --account local.nami.studio -x`. |
| `APPLE_ID` | Apple account used for notarization. |
| `APPLE_APP_SPECIFIC_PASSWORD` | Its app-specific password for notarization. |
| `APPLE_TEAM_ID` | Developer team ID. |

Use GitHub's encrypted Secrets UI or `gh secret set` with stdin. Never commit
these values or put them in release notes. Moving local signing credentials to
GitHub requires the owner's explicit confirmation before export/upload.
The existing public Sparkle key remains in `Resources/Updates.xcconfig`.
Do not generate a replacement private key: existing apps trust the current one.

The runner imports Apple credentials into a temporary keychain and reads the
Sparkle key from a private temporary file to avoid interactive Keychain prompts.
Both are removed in an `always()` cleanup step. No keys or certificates are uploaded as build
artifacts. The workflow's token is scoped to the repository; no PAT is required.

## Stable feed and failure handling

The application reads:

```
https://raw.githubusercontent.com/OlegGulevskyy/nami/updates/appcast.xml
```

The workflow creates the `updates` branch on its first successful publication.
That branch contains only the signed feed. Its download URL points at the
versioned ZIP on the corresponding GitHub release. Users need no GitHub login.

The workflow uploads assets before committing the new feed. A failed build,
notarization, or upload leaves the previous feed in place. This avoids tying
updates to GitHub's latest-release URL, which can point at an unfinished release.
GitHub's raw-content cache can delay availability briefly after promotion.

Release jobs are serialized. Downgrades and reused build numbers are rejected.
A completed release rerun is a no-op. A failed cloud release can be retried with
**Actions → Build and release Nami → Run workflow**, entering its existing tag.
A retry can replace incomplete assets only before that version is advertised
in the stable feed. Once advertised, its ZIP is never replaced by this workflow.
If several releases are created at once, GitHub may replace older pending jobs;
retry any skipped release that is still newer than the currently published one.

GitHub release immutability must remain disabled for this workflow: assets are
attached after release publication. Enabling immutable releases would require a
separate draft-build-publish flow.

## In-app behavior

Nami uses Sparkle 2.10.0. It checks daily by default; users can disable automatic
checks or use **Nami → Check for Updates…**, Settings, or About. Users choose
when to download and install. System profiling is disabled. The app verifies
both the feed and archive signatures before installing.

Checks wait while recording or internal debugging is busy. Restarting to
install also waits for active work to finish. Recordings, models, and settings
are stored outside the app bundle and survive updates. The first installation
is manual. Snapshot mode never starts Sparkle or contacts the update feed.

## Local preparation (optional)

The same scripts can still prepare a local release:

```sh
NAMI_VERSION=0.1.1 NAMI_BUILD_NUMBER=2 ./Scripts/distribute.sh
./Scripts/prepare-update.sh
```

`prepare-update.sh` accepts an optional Markdown notes path, but none is required.
It validates the signed/notarized app and matching Sparkle key and writes local
assets under `.build/updates/`. It never publishes by itself.

## Validation

Run `swift test --no-parallel`, `python3 -m unittest discover -s Scripts -p 'test_*.py'`, and
`python3 Scripts/smoke.py`. Release tests exercise tag validation, monotonic
versions/builds, retries, upload failures, and atomic feed promotion. These do
not replace a two-version signed/notarized installation test. The first live
release run also verifies the GitHub-hosted credential/notarization setup.
