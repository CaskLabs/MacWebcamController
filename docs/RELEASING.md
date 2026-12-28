# Releasing MacWebcamController

[Build and release](../.github/workflows/pipeline.yml) runs on pull requests to
`main`, pushes to `main`, new `v*` tags and manual runs. Only a new stable
`vX.Y.Z` tag pointing to a commit on `main` can publish a GitHub Release.

The app, widget and embedded `mwc` executable use ad-hoc signatures.
The workflow needs no Apple account, certificate, provisioning profile or
notarization credentials. macOS may block the first launch of a download.
See [Installation](../README.md#installation).

## Rehearse without publishing

On Apple Silicon with Xcode 26 or newer, run the following from the repository root.

```bash
scripts/ci.sh v0.6.0
cd build/pipeline/dist
shasum -a 256 -c MacWebcamController-0.6.0.zip.sha256
```

Omit the tag to use the development defaults in [Version.xcconfig](../Version.xcconfig).
A tag overrides the version for the app, widget and CLI. Its build number is
the commit count from `git rev-list --count HEAD`. Use a full clone for matching counts.

For a hosted rehearsal, select **Actions → Build and release → Run workflow**
and enter the optional version including the `v`. The workflow runs XCTest,
builds the arm64 Release configuration and unpacks the resulting ZIP. It checks
bundle IDs, versions, architecture, signatures and the CLI's `--version` and
`--help` commands. Download `macos-arm64` within 14 days or the XCTest result
bundle within 7 days. Verify live preview and USB controls with a camera before
publishing.

## Publish from main

Merge the workflow and release changes first. Check that the intended commit
passed CI. Choose an unused version and review the commit before pushing the tag.
For example, to publish version 0.6.0 from the latest remote main branch, run

```bash
git fetch origin main
git log -1 --oneline origin/main
git tag -a v0.6.0 origin/main -m "Release 0.6.0"
git push origin refs/tags/v0.6.0
```

The publish job uses the built-in GitHub token with `contents: write`. It
rechecks the tag's commit and the SHA-256 digest, then uploads the exact
tested ZIP and its `.sha256` file with generated release notes. No additional
secret is needed for GitHub Releases. Restrict creation of `v*` tags to
maintainers in the repository rulesets. Use a new version for corrections.

## Optional Homebrew pull request

By default, the pipeline skips Homebrew. To enable the
[tap workflow](../.github/workflows/homebrew.yml), install a
[GitHub App](https://github.com/actions/create-github-app-token) on
`CaskLabs/tap` with **Contents** and **Pull requests** set to read and write.
In the **MacWebcamController** repository under **Settings → Secrets and variables
→ Actions**, store the app's PEM private key as the secret
`HOMEBREW_APP_PRIVATE_KEY`, then set the variable `HOMEBREW_APP_CLIENT_ID`
to its client ID.

After publication the workflow downloads the release files, verifies their
checksum and proposes a version and SHA-256 update in `Casks/macwebcamcontroller.rb`.
Review and merge the tap PR separately. If this step fails, the release remains
available. Retry **Actions → Update Homebrew tap → Run workflow** on `main`
with the published tag. A retry reuses an open PR and skips an identical cask.

Without a GitHub App, you can prepare the same change in a clean local checkout
of the tap at `../tap`. Run these commands from the MacWebcamController root
using the files from the published release.

```bash
tag=v0.6.0
archive="MacWebcamController-${tag#v}.zip"
assets=$(mktemp -d)
gh release download "$tag" --pattern "$archive" --pattern "$archive.sha256" --dir "$assets"
python3 scripts/update-cask.py ../tap/Casks/macwebcamcontroller.rb "$assets/$archive"
git -C ../tap diff -- Casks/macwebcamcontroller.rb
```
