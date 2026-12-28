#!/bin/bash
set -euo pipefail
app=${1:?Expected the path to the unpacked app}
version=${2:?Expected marketing version}
build=${3:?Expected build number}
widget="$app/Contents/PlugIns/MacWebcamWidget.appex"
cli="$app/Contents/MacOS/mwc"

expect() {
    if [[ "$1" != "$2" ]]; then
        echo "$3 expected '$2', got '$1'" >&2
        exit 1
    fi
}

verify_bundle() {
    local plist="$1/Contents/Info.plist"
    expect "$(plutil -extract CFBundleIdentifier raw "$plist")" "$2" "$plist identifier"
    expect "$(plutil -extract CFBundleShortVersionString raw "$plist")" "$version" "$plist version"
    expect "$(plutil -extract CFBundleVersion raw "$plist")" "$build" "$plist build"
}

verify_bundle "$app" com.macwebcamcontroller.app
verify_bundle "$widget" com.macwebcamcontroller.app.widget
codesign --verify --deep --strict --verbose=2 "$app"
for binary in "$app/Contents/MacOS/MacWebcamController" "$widget/Contents/MacOS/MacWebcamWidget" "$cli"; do
    [[ -x "$binary" ]] || { echo "Missing executable: $binary" >&2; exit 1; }
    expect "$(lipo -archs "$binary")" arm64 "$binary architecture"
    codesign -dv "$binary" 2>&1 | grep -Fx 'Signature=adhoc' || {
        echo "Expected an ad-hoc signature on $binary" >&2
        exit 1
    }
done

expect "$("$cli" --version)" "mwc $version" "CLI version"
"$cli" --help > /dev/null
