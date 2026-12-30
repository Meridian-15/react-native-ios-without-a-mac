#!/bin/bash
# Builds an unsigned Release iPhone device binary and packages build/App-unsigned.ipa.
# Needs no Apple account and no secrets.
set -euo pipefail
# shellcheck source=ci/common.sh
. "$(dirname "$0")/common.sh"

detect_xcode_container
check_ios_project

work="$(mktemp -d "$TEMP/rn-unsigned-$RUN.XXXXXX")"
trap 'rm -rf "${work:?}"' EXIT

mkdir -p "$OUT_DIR" "$work/ipa/Payload"
out_abs="$(cd "$OUT_DIR" && pwd)"
export NODE_BINARY="${NODE_BINARY:-$(command -v node)}"

echo "=== Building unsigned Release iPhone device app ==="
xcodebuild build "$XCODE_FLAG" "$XCODE_PATH" -scheme "$IOS_SCHEME" \
  -configuration Release -sdk iphoneos \
  -destination 'generic/platform=iOS' \
  -derivedDataPath "$work/derived" \
  CODE_SIGNING_ALLOWED=NO \
  CODE_SIGNING_REQUIRED=NO \
  CODE_SIGN_IDENTITY="" \
  DEVELOPMENT_TEAM="" \
  PROVISIONING_PROFILE_SPECIFIER=""

app_path="$(find_app_bundle "$work/derived/Build/Products/Release-iphoneos")"
if [ -z "$app_path" ] || [ ! -d "$app_path" ]; then
  stop "Unsigned device build produced no .app" "Expected an .app bundle under $work/derived/Build/Products/Release-iphoneos."
fi

if [ ! -s "$app_path/main.jsbundle" ]; then
  stop "Embedded JavaScript bundle is missing from device build" "Expected $app_path/main.jsbundle inside the Release iphoneos .app bundle."
fi

cp -R "$app_path" "$work/ipa/Payload/"
rm -f "$out_abs/App-unsigned.ipa"
(cd "$work/ipa" && zip -qry "$out_abs/App-unsigned.ipa" Payload)

if [ ! -s "$out_abs/App-unsigned.ipa" ]; then
  stop "Failed to package unsigned .ipa" "$OUT_DIR/App-unsigned.ipa was not created."
fi
ls -lh "$OUT_DIR/App-unsigned.ipa"
