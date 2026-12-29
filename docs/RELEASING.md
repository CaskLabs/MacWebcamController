# Releasing MacWebcamController

Build and verify releases locally on an Apple Silicon Mac with Xcode 26 or
newer. The app, widget and embedded `mwc` executable use ad-hoc signatures.
No Apple account or certificate is required. macOS may block the first launch
of a download. See [Installation](../README.md#installation).

## Test and package locally

Start from a clean checkout of the intended release commit on `main`.
Choose an unused version in the form `vX.Y.Z`. The example uses `v0.6.1`.

```bash
git status --short --branch
git log -1 --oneline
tag=v0.6.1
scripts/ci.sh "$tag"
```

The script runs XCTest, builds for arm64, unpacks the ZIP and checks bundle
IDs, versions, architecture, signatures and the CLI. It writes the verified
archive and its SHA-256 file to `build/pipeline/dist/`. Test live preview and
USB controls with a camera before publishing.

The version argument sets the app, widget and CLI version. The build number
comes from `git rev-list --count HEAD`. Omit the argument for the development
defaults in [Version.xcconfig](../Version.xcconfig).

## Publish manually

Pushing a tag alone does not publish a release. After a successful build, use
the same shell and commit to tag the source and upload the verified files
with the GitHub CLI.

```bash
archive="MacWebcamController-${tag#v}.zip"
dist=build/pipeline/dist
(cd "$dist" && shasum -a 256 -c "$archive.sha256") &&
  git tag -a "$tag" -m "Release ${tag#v}" &&
  git push origin "refs/tags/$tag" &&
  gh release create "$tag" "$dist/$archive" "$dist/$archive.sha256" \
    --verify-tag --generate-notes --title "MacWebcamController $tag" \
    --notes "For Apple Silicon on macOS 26 or newer. This build is ad-hoc signed and not notarized."
```

## Optional Homebrew update

With a clean checkout of `CaskLabs/tap` at `../tap`, download the published
files and review the cask changes before opening a pull request in the tap.

```bash
tag=v0.6.1
archive="MacWebcamController-${tag#v}.zip"
assets=$(mktemp -d)
gh release download "$tag" --pattern "$archive" --pattern "$archive.sha256" --dir "$assets"
python3 scripts/update-cask.py ../tap/Casks/macwebcamcontroller.rb "$assets/$archive"
git -C ../tap diff -- Casks/macwebcamcontroller.rb
```
