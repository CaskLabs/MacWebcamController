#!/bin/bash
# Build the same test and distribution artifacts locally and in GitHub Actions.
set -euo pipefail
cd "$(dirname "$0")/.."

if [[ $# -gt 1 ]]; then echo "Usage: $0 [vX.Y.Z]" >&2; exit 2; fi
if [[ $# -eq 1 ]]; then
    number='(0|[1-9][0-9]*)'
    tag_pattern="^v${number}[.]${number}[.]$number$"
    if ! [[ $1 =~ $tag_pattern ]]; then
        echo "Expected a stable version tag like v0.6.0" >&2
        exit 2
    fi
    version=${1#v}
    build=$(git rev-list --count HEAD)
else
    version=$(awk '$1 == "MARKETING_VERSION" {print $3}' Version.xcconfig)
    build=$(awk '$1 == "CURRENT_PROJECT_VERSION" {print $3}' Version.xcconfig)
fi

out="$PWD/build/pipeline"
mkdir -p "$out/dist"
stage=$(mktemp -d "$out/staging.XXXXXX")
trap 'rm -rf "$stage"' EXIT

project=(-project MacWebcamController.xcodeproj -scheme MacWebcamController
         -destination "platform=macOS,arch=arm64" -derivedDataPath "$out/DerivedData"
         "MARKETING_VERSION=$version" "CURRENT_PROJECT_VERSION=$build")
xcodebuild -version
echo "Testing MacWebcamController $version ($build)"
rm -rf "$out/Tests.xcresult"
xcodebuild test "${project[@]}" -configuration Debug CODE_SIGNING_ALLOWED=NO \
    -resultBundlePath "$out/Tests.xcresult"

# Force local ad-hoc signing even on Macs with a development identity installed.
xcodebuild build "${project[@]}" -configuration Release CODE_SIGN_STYLE=Manual CODE_SIGN_IDENTITY=-

app="$out/DerivedData/Build/Products/Release/MacWebcamController.app"
archive="MacWebcamController-$version.zip"
ditto -c -k --keepParent "$app" "$stage/$archive"
ditto -x -k "$stage/$archive" "$stage/unpacked"
scripts/verify-app.sh "$stage/unpacked/MacWebcamController.app" "$version" "$build"

cd "$stage"
shasum -a 256 "$archive" > "$archive.sha256"
shasum -a 256 -c "$archive.sha256"
mv "$archive" "$archive.sha256" "$out/dist/"
echo "Verified $out/dist/$archive"

if [[ -n "${GITHUB_OUTPUT:-}" ]]; then
    {
        echo "archive=$archive"
        awk '{print "digest=" $1}' "$out/dist/$archive.sha256"
        git log -1 --format=commit=%H
    } >> "$GITHUB_OUTPUT"
fi
