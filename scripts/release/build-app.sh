#!/usr/bin/env bash
set -euo pipefail

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
artifacts_root="$repo_root/.build/release-artifacts"
build=(swift build --build-system swiftbuild -c release --arch arm64 --disable-automatic-resolution)
if [[ $# == 1 && "$1" == --siri-preview ]]; then
    artifacts_root="$repo_root/.build/siri-preview"
    build+=(-Xswiftc -DSIRI_PREVIEW)
elif [[ $# != 0 ]]; then
    echo "usage: $0 [--siri-preview]" >&2
    exit 64
fi
app_path="$artifacts_root/Record.app"
version="${RECORD_VERSION:-0.0.0-dev}"
build_number="${RECORD_BUILD_NUMBER:-1}"

case "$artifacts_root" in
    "$repo_root"/.build/*) ;;
    *) echo "refusing unsafe artifact path: $artifacts_root" >&2; exit 1 ;;
esac

rm -rf "$artifacts_root"
mkdir -p \
    "$app_path/Contents/MacOS" \
    "$app_path/Contents/Resources" \
    "$app_path/Contents/Resources/Licenses" \
    "$app_path/Contents/Frameworks" \
    "$app_path/Contents/XPCServices/RecordModelDownloader.xpc/Contents/MacOS" \
    "$app_path/Contents/XPCServices/RecordReportSender.xpc/Contents/MacOS"

cd "$repo_root"
"${build[@]}"
binary_path="$("${build[@]}" --show-bin-path)/record"
binary_root="$(dirname "$binary_path")"
model_downloader_binary="$binary_root/record-model-downloader"
sparkle_framework="$binary_root/Sparkle.framework"
if [[ ! -d "$sparkle_framework" ]]; then
    echo "missing Sparkle framework: $sparkle_framework" >&2
    exit 1
fi
install -m 0755 "$binary_path" "$app_path/Contents/MacOS/record"
if [[ ! -x "$model_downloader_binary" ]]; then
    echo "missing model downloader service: $model_downloader_binary" >&2
    exit 1
fi
model_downloader_bundle="$app_path/Contents/XPCServices/RecordModelDownloader.xpc"
install -m 0755 "$model_downloader_binary" \
    "$model_downloader_bundle/Contents/MacOS/record-model-downloader"
install -m 0644 Sources/RecordModelDownloaderService/Info.plist \
    "$model_downloader_bundle/Contents/Info.plist"
report_sender_bundle="$app_path/Contents/XPCServices/RecordReportSender.xpc"
install -m 0755 "$binary_root/record-report-sender" \
    "$report_sender_bundle/Contents/MacOS/record-report-sender"
install -m 0644 Sources/RecordReportSenderService/Info.plist \
    "$report_sender_bundle/Contents/Info.plist"
ditto --norsrc --noextattr \
    "$sparkle_framework" \
    "$app_path/Contents/Frameworks/Sparkle.framework"
# Native localization resources are compiled by SwiftPM from the generated catalogs.
localization_bundle="$binary_root/Record_RecordCore.bundle"
if [[ ! -d "$localization_bundle" ]]; then
    echo "missing Record localization bundle" >&2
    exit 1
fi
ditto --norsrc --noextattr "$localization_bundle" \
    "$app_path/Contents/Resources/Record_RecordCore.bundle"
ditto --norsrc --noextattr "$repo_root/Sources/Record/Resources/Localization" \
    "$app_path/Contents/Resources"
ditto --norsrc --noextattr "$repo_root/Sources/Record/Resources/ShortcutLocalization" \
    "$app_path/Contents/Resources"
# App Intents resolves display strings in the application bundle. Reuse the
# same generated catalog that backs the in-app English and Spanish interface.
for language in en es; do
    install -m 0644 "$localization_bundle/Contents/Resources/$language.lproj/Localizable.strings" \
        "$app_path/Contents/Resources/$language.lproj/Localizable.strings"
done
python3 "$repo_root/scripts/release/build-app-intents.py" "$app_path"
install -m 0644 Sources/Record/Info.plist "$app_path/Contents/Info.plist"
install -m 0644 Sources/Record/Resources/Record.icns \
    "$app_path/Contents/Resources/Record.icns"
install -m 0644 Sources/Record/Resources/Shutter.mp3 \
    "$app_path/Contents/Resources/Shutter.mp3"
install -m 0755 scripts/setup/record-macwhisper-wrapper.sh \
    "$app_path/Contents/Resources/record-macwhisper"
install -m 0644 THIRD_PARTY_NOTICES.md \
    "$app_path/Contents/Resources/THIRD_PARTY_NOTICES.md"
install -m 0644 shared/dust-wave-platform/LICENSE \
    "$app_path/Contents/Resources/Licenses/DustWavePlatform-MIT.txt"
cp shared/dust-wave-platform/desktop/LICENSE.* "$app_path/Contents/Resources/Licenses/"
cp shared/dust-wave-platform/support/LICENSE.* "$app_path/Contents/Resources/Licenses/"
install -m 0644 LICENSE \
    "$app_path/Contents/Resources/Licenses/Record-MIT.txt"
install -m 0644 .build/checkouts/swift-argument-parser/LICENSE.txt \
    "$app_path/Contents/Resources/Licenses/Swift-Argument-Parser-Apache-2.0.txt"
install -m 0644 .build/checkouts/FluidAudio/LICENSE \
    "$app_path/Contents/Resources/Licenses/FluidAudio-Apache-2.0.txt"
install -m 0644 .build/checkouts/Sparkle/LICENSE \
    "$app_path/Contents/Resources/Licenses/Sparkle.txt"

# SwiftPM ad-hoc signs build products in place. That signature is invalid once
# the executable moves into a bundle; the release workflow signs the complete
# app after assembly.
codesign --remove-signature "$app_path/Contents/MacOS/record"
codesign --remove-signature \
    "$model_downloader_bundle/Contents/MacOS/record-model-downloader"

codesign --remove-signature "$report_sender_bundle/Contents/MacOS/record-report-sender"

"$repo_root/scripts/release/stamp-app.sh" "$app_path" "$version" "$build_number"

# Cloud-synced workspaces can attach Finder/resource-fork metadata that makes
# an otherwise valid bundle fail strict code-sign verification.
xattr -cr "$app_path"

architectures="$(lipo -archs "$app_path/Contents/MacOS/record")"
if [[ "$architectures" != "arm64" ]]; then
    echo "expected an arm64-only binary, found: $architectures" >&2
    exit 1
fi

plutil -lint "$app_path/Contents/Info.plist"
if codesign --verify "$app_path" >/dev/null 2>&1; then
    echo "expected unsigned app before the release signing step" >&2
    exit 1
fi
python3 "$repo_root/scripts/ci/check-app-intents.py" "$app_path" "$@"
echo "$app_path"
