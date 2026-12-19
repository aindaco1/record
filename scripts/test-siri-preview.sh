#!/usr/bin/env bash
# Local macOS 27.3+ discovery probe. Never launch or replace the installed recorder.
set -euo pipefail
case "${1:-}" in
    --direct|--siri) mode="$1" ;;
    *) echo "usage: $0 --direct|--siri" >&2; exit 64 ;;
esac
[[ $# -eq 1 ]] || exit 64
: "${DEVELOPMENT_TEAM:?Set the local Apple development team}"
repo="$(cd "$(dirname "$0")/.." && pwd -P)"
platform="$(cd "${RECORD_PREVIEW_PLATFORM:-$repo/shared/dust-wave-platform}" && pwd -P)"
config="$platform/tools/macos-development"
[[ -f "$config/SiriPreview.xcconfig" && -f "$platform/scripts/check-mac-development.mjs" ]] || {
    echo "Set RECORD_PREVIEW_PLATFORM to a Platform checkout with the Mac development tools." >&2
    exit 1
}
apps=/Applications
if [[ ! -w "$apps" ]]; then
    apps="$HOME/Applications"
    mkdir -p "$apps"
fi
slot="$apps/Dust Wave RecordPilot Tests"
if pgrep -x RecordPilot >/dev/null || pgrep -x StatusTests-Runner >/dev/null || [[ -e "$slot" || -L "$slot" ]]; then
    echo "RecordPilot is already running or the test location is occupied." >&2
    exit 1
fi
work="$(mktemp -d "${TMPDIR:-/tmp}/record-discovery.XXXXXXXX")"
stage="$work/stage"
slot_id=""
# shellcheck disable=SC2329  # exit trap
cleanup() {
    if [[ -n "$slot_id" && ! -L "$slot" && "$(stat -f '%d:%i' "$slot" 2>/dev/null)" == "$slot_id" ]]; then
        rm -rf -- "$slot"
    fi
    rm -rf -- "$stage"
    if [[ -d "$work/Discovery.xcresult" ]]; then
        echo "Local Xcode report at $work/Discovery.xcresult"
    else
        rmdir "$work" 2>/dev/null || true
    fi
}
trap cleanup EXIT
mkdir -p "$stage/Record/shared/dust-wave-platform" "$stage/UITests"
cd "$stage"
cp "$repo/Tests/SiriPreview/"{Pilot.swift,project.yml} "$config/"{Development,SiriPreview}.xcconfig .
cp "$repo/Tests/SiriPreview/Status.swift" UITests/
rsync -a --exclude .build --exclude .swiftpm --exclude SiriPreview \
    "$repo"/{Package.swift,Package.resolved,Sources,Tests} Record/
rsync -a --exclude .build --exclude .swiftpm --exclude .git \
    "$repo"/shared/dust-wave-platform/{support,native,desktop} Record/shared/dust-wave-platform/
# Only the disposable package should opt RecordCore into the same build as the app.
# Keep the real intents unmodified. Replace the CLI entry point in this copy only.
python3 - <<'PY'
from pathlib import Path
def replace_once(file, old, new):
    path = Path(file)
    source = path.read_text()
    if source.count(old) != 1:
        raise SystemExit(f"Review discovery staging for {file} before running the pilot.")
    path.write_text(source.replace(old, new))
replace_once("Record/Package.swift", 'resources: [.process("Localization")])',
             'resources: [.process("Localization")], swiftSettings: [.define("SIRI_PREVIEW")])')
replace_once("Record/Sources/Record/Record.swift", "@main\nstruct RecordCommand:", "struct RecordCommand:")
PY
rm Record/Sources/Record/Info.plist
mkdir -p Localization
for language in en es; do
    locale_dir="Localization/$language.lproj"
    mkdir -p "$locale_dir"
    cp "Record/Sources/RecordCore/Localization/$language.lproj/Localizable.strings" "$locale_dir/"
    cp "Record/Sources/Record/Resources/ShortcutLocalization/$language.lproj/AppShortcuts.strings" "$locale_dir/"
done
xcodegen generate
pins=RecordPilot.xcodeproj/project.xcworkspace/xcshareddata/swiftpm
mkdir -p "$pins"
cp Record/Package.resolved "$pins/"
xcodebuild -project RecordPilot.xcodeproj -scheme Discovery -derivedDataPath "$stage/DD" \
    -configuration Debug -destination 'platform=macOS,arch=arm64' -disableAutomaticPackageResolution \
    -parallel-testing-enabled NO "DEVELOPMENT_TEAM=$DEVELOPMENT_TEAM" build-for-testing
if pgrep -x RecordPilot >/dev/null || pgrep -x StatusTests-Runner >/dev/null; then exit 1; fi
mkdir -m 700 "$slot"
slot_id="$(stat -f '%d:%i' "$slot")"
mkdir "$slot/Debug"
for product in RecordPilot StatusTests-Runner; do
    ditto "DD/Build/Products/Debug/$product.app" "$slot/Debug/$product.app"
    node "$platform/scripts/check-mac-development.mjs" "$slot/Debug/$product.app"
done
app="$slot/Debug/RecordPilot.app"
python3 "$repo/scripts/ci/check-app-intents.py" "$app" --siri-preview
xcrun sirimetadataanalyzer "$app"
codesign -d --entitlements - --xml "$app" 2>/dev/null | python3 -c '
import sys, plistlib
e = plistlib.loads(sys.stdin.buffer.read())
if not e.get("com.apple.security.app-sandbox") or any(
        v and k.startswith(("com.apple.security.network.", "com.apple.security.device."))
        for k, v in e.items()):
    sys.exit("RecordPilot requires the sandbox with no network or device entitlements.")
'
xcrun swift - "$app" <<'SWIFT'
import AppKit
import CoreServices
let app = URL(fileURLWithPath: CommandLine.arguments[1]).resolvingSymlinksInPath()
let id = "com.aindaco.record.siripilot"
guard Bundle(url: app)?.bundleIdentifier == id, LSRegisterURL(app as CFURL, true) == noErr else {
    exit(1)
}
for _ in 0..<20 {
    if NSWorkspace.shared.urlForApplication(withBundleIdentifier: id)?.resolvingSymlinksInPath() == app {
        print("Launch Services resolved RecordPilot.")
        exit(0)
    }
    Thread.sleep(forTimeInterval: 0.25)
}
exit(1)
SWIFT
scope=(-parallel-testing-enabled NO)
if [[ "$mode" == --direct ]]; then
    scope+=(-only-testing:StatusTests/DirectTests/testStatus)
else
    mdimport -i "$app" || echo "Spotlight import was unavailable." >&2
    echo "Running Siri Evaluations with synthetic idle state."
fi
cp DD/Build/Products/*.xctestrun "$slot/Discovery.xctestrun"
result=0
xcodebuild -xctestrun "$slot/Discovery.xctestrun" -destination 'platform=macOS,arch=arm64' \
    -collect-test-diagnostics never \
    -resultBundlePath "$work/Discovery.xcresult" "${scope[@]}" test-without-building || result=$?
if [[ -d "$work/Discovery.xcresult" ]]; then
    xcrun xcresulttool get test-results tests --path "$work/Discovery.xcresult" | python3 -c '
import json, sys
def cases(nodes):
    for node in nodes:
        if node.get("nodeType") == "Test Case":
            yield node["nodeIdentifier"], node["result"]
        yield from cases(node.get("children", []))
expected = ["DirectTests/testStatus()"]
if sys.argv[1] == "--siri":
    expected.append("statusViaSiri()")
observed = list(cases(json.load(sys.stdin)["testNodes"]))
for name, state in observed:
    print(name, state)
if sorted(observed) != sorted((name, "Passed") for name in expected):
    sys.exit("The requested RecordPilot checks did not all run and pass.")
' "$mode" || exit 1
else
    echo "No Xcode test result was produced." >&2
    exit 1
fi
exit "$result"
