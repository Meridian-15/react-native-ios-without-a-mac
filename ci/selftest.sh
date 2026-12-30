#!/bin/bash
# Fast offline checks for scripts, app files, bundle ID parsing, simulator selection,
# Xcode version selection, signing validation, and mocked archive/export flow.
# Needs no npm install, no Xcode build, no simulator, and no Apple account.
# Runs on Linux (ubuntu-slim) and macOS.
set -euo pipefail

cd "$(dirname "$0")/.."
passed=0

ok() {
  passed=$((passed + 1))
  printf 'PASS: %s\n' "$1"
}

fail() {
  printf 'FAIL: %s\n' "$1" >&2
  exit 1
}

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT

# 1. Shell syntax check on every script.
for s in ci/*.sh; do
  bash -n "$s" || fail "bash -n $s"
done
ok "bash -n on all ci/*.sh scripts"

# 2. App files, lockfile, JSON validity, and opaque 1024x1024 PNG icon check.
for f in package.json package-lock.json app.json tsconfig.json index.ts App.tsx assets/icon.png LICENSE README.md; do
  [ -s "$f" ] || fail "missing or empty $f"
done
python3 - <<'PY'
import json, struct

pkg = json.load(open("package.json", encoding="utf-8"))
assert "expo" in pkg["dependencies"], "package.json missing expo"
assert "react-native" in pkg["dependencies"], "package.json missing react-native"
assert "react" in pkg["dependencies"], "package.json missing react"

lock = json.load(open("package-lock.json", encoding="utf-8"))
assert lock.get("lockfileVersion", 0) >= 3, "package-lock.json lockfileVersion < 3"

app = json.load(open("app.json", encoding="utf-8"))
expo = app["expo"]
assert expo["ios"]["bundleIdentifier"] == "com.example.builtwithoutamac"
assert expo["ios"]["infoPlist"]["ITSAppUsesNonExemptEncryption"] is False

tsconfig = json.load(open("tsconfig.json", encoding="utf-8"))
assert tsconfig["extends"] == "expo/tsconfig.base"

with open("assets/icon.png", "rb") as f:
    sig = f.read(8)
    assert sig == b"\x89PNG\r\n\x1a\n", "assets/icon.png invalid PNG signature"
    length, ctype = struct.unpack(">I4s", f.read(8))
    assert ctype == b"IHDR" and length == 13
    w, h, bit_depth, color_type = struct.unpack(">IIBB", f.read(10))
    assert (w, h) == (1024, 1024), f"icon size {(w, h)} != (1024, 1024)"
    assert bit_depth == 8 and color_type == 2, f"icon must be 8-bit opaque RGB (no alpha), got depth={bit_depth} type={color_type}"
PY
ok "app files, package-lock.json, app.json, tsconfig.json, and opaque 1024x1024 icon.png"

# 3. bundle_id resolution across app.json, app.config.ts (ignoring comments), and CI_BUNDLE_ID.
# shellcheck source=ci/common.sh
. ci/common.sh
[ "$(bundle_id)" = "com.example.builtwithoutamac" ] || fail "bundle_id mismatch from app.json: $(bundle_id)"
[ "$(CI_BUNDLE_ID="org.override.app" bundle_id)" = "org.override.app" ] || fail "CI_BUNDLE_ID override mismatch"

mkdir -p "$tmp/cfg-ts"
cat > "$tmp/cfg-ts/app.config.ts" <<'TS'
// bundleIdentifier: "com.wrong.comment"
/* bundleIdentifier: "com.wrong.block" */
export default {
  expo: {
    name: "Demo",
    ios: {
      bundleIdentifier: "com.acme.tsapp",
    },
  },
};
TS
ts_bid="$(APP_DIR="$tmp/cfg-ts" IOS_DIR="$tmp/cfg-ts/ios" bundle_id)"
[ "$ts_bid" = "com.acme.tsapp" ] || fail "app.config.ts bundle_id mismatch: $ts_bid"
ok "bundle_id resolution from app.json, app.config.ts, and CI_BUNDLE_ID"

# 4. detect_xcode_container and find_app_bundle handle workspaces, skip Pods/tests, and support spaced names.
mkdir -p "$tmp/ios-app/ios/My App.xcodeproj" "$tmp/ios-app/ios/My App.xcworkspace" "$tmp/ios-app/ios/Pods.xcodeproj"
(
  APP_DIR="$tmp/ios-app"
  IOS_DIR="$tmp/ios-app/ios"
  IOS_SCHEME=""
  detect_xcode_container
  [ "$XCODE_FLAG" = "-workspace" ] || exit 1
  [ "$XCODE_PATH" = "$tmp/ios-app/ios/My App.xcworkspace" ] || exit 2
  [ "$IOS_SCHEME" = "My App" ] || exit 3
) || fail "detect_xcode_container failed on spaced workspace with Pods.xcodeproj"

mkdir -p "$tmp/products/My App.app" "$tmp/products/My AppTests.app" "$tmp/products/My AppUITests-Runner.app"
found_app="$(IOS_SCHEME="Other" find_app_bundle "$tmp/products")"
[ "$found_app" = "$tmp/products/My App.app" ] || fail "find_app_bundle failed: $found_app"
ok "detect_xcode_container and find_app_bundle skip Pods/test bundles and handle spaces"

# 5. Simulator picker merges duplicate iOS 27.2 runtimes and avoids two-screen iPhone Duo.
sim_standard="$(pick_iphone_simulator <<'JSON'
{
  "runtimes": [
    {"name": "iOS 27.0", "identifier": "rt-27-0", "isAvailable": true},
    {"name": "iOS 27.1", "identifier": "rt-27-1", "isAvailable": true},
    {"name": "iOS 27.2", "identifier": "rt-27-2-a", "isAvailable": true},
    {"name": "iOS 27.2", "identifier": "rt-27-2-b", "isAvailable": true},
    {"name": "watchOS 27.2", "identifier": "rt-w-27-2", "isAvailable": true}
  ],
  "devices": {
    "rt-27-0": [{"name": "iPhone 17", "udid": "00000000-0000-0000-0000-000000000001", "isAvailable": true}],
    "rt-27-1": [{"name": "iPhone Duo", "udid": "00000000-0000-0000-0000-000000000002", "isAvailable": true}],
    "rt-27-2-a": [
      {"name": "iPhone Air", "udid": "00000000-0000-0000-0000-000000000003", "isAvailable": true},
      {"name": "iPhone 17", "udid": "00000000-0000-0000-0000-000000000004", "isAvailable": true},
      {"name": "iPhone 18 Pro", "udid": "00000000-0000-0000-0000-000000000005", "isAvailable": true}
    ],
    "rt-27-2-b": [
      {"name": "iPhone Duo", "udid": "00000000-0000-0000-0000-000000000006", "isAvailable": true}
    ],
    "rt-w-27-2": [{"name": "Apple Watch Series 12", "udid": "00000000-0000-0000-0000-000000000007", "isAvailable": true}]
  }
}
JSON
)"
[ "$sim_standard" = "iOS 27.2|iPhone 17|00000000-0000-0000-0000-000000000004" ] || fail "pick_iphone_simulator picked wrong device: $sim_standard"

sim_fallback="$(pick_iphone_simulator <<'JSON'
{
  "runtimes": [
    {"name": "iOS 27.2", "identifier": "rt-2", "isAvailable": true},
    {"name": "iOS 27.10", "identifier": "rt-10", "isAvailable": true}
  ],
  "devices": {
    "rt-2": [{"name": "iPhone 17", "udid": "00000000-0000-0000-0000-000000000010", "isAvailable": true}],
    "rt-10": [
      {"name": "iPhone Duo", "udid": "00000000-0000-0000-0000-000000000011", "isAvailable": true},
      {"name": "iPhone Air", "udid": "00000000-0000-0000-0000-000000000012", "isAvailable": true}
    ]
  }
}
JSON
)"
[ "$sim_fallback" = "iOS 27.10|iPhone Air|00000000-0000-0000-0000-000000000012" ] || fail "pick_iphone_simulator fallback failed: $sim_fallback"

sim_duo_only_newest="$(pick_iphone_simulator <<'JSON'
{
  "runtimes": [
    {"name": "iOS 27.0", "identifier": "rt-27-0", "isAvailable": true},
    {"name": "iOS 27.1", "identifier": "rt-27-1", "isAvailable": true}
  ],
  "devices": {
    "rt-27-0": [{"name": "iPhone 17", "udid": "00000000-0000-0000-0000-000000000021", "isAvailable": true}],
    "rt-27-1": [{"name": "iPhone Duo", "udid": "00000000-0000-0000-0000-000000000022", "isAvailable": true}]
  }
}
JSON
)"
[ "$sim_duo_only_newest" = "iOS 27.0|iPhone 17|00000000-0000-0000-0000-000000000021" ] || fail "pick_iphone_simulator should skip Duo-only newest runtime: $sim_duo_only_newest"
ok "pick_iphone_simulator merges duplicate runtimes and avoids iPhone Duo"

# 5b. screenshot_has_rendered_ui rejects blank/launch/tiny PNGs and accepts rendered UI PNGs.
python3 - "$tmp" <<'PY'
import os, struct, sys, zlib

out = sys.argv[1]
def write_png(path, w, h, row_fn):
    def chunk(ctype, data):
        return struct.pack(">I", len(data)) + ctype + data + struct.pack(">I", zlib.crc32(ctype + data) & 0xFFFFFFFF)
    raw = bytearray()
    for y in range(h):
        raw.append(0)
        raw.extend(row_fn(y, w))
    ihdr = struct.pack(">IIBBBBB", w, h, 8, 2, 0, 0, 0)
    with open(path, "wb") as f:
        f.write(b"\x89PNG\r\n\x1a\n")
        f.write(chunk(b"IHDR", ihdr))
        f.write(chunk(b"IDAT", zlib.compress(bytes(raw))))
        f.write(chunk(b"IEND", b""))

write_png(os.path.join(out, "blank.png"), 120, 200, lambda y, w: bytes([255, 255, 255]) * w)
write_png(os.path.join(out, "tiny.png"), 4, 4, lambda y, w: bytes([(x * 50) & 255 for x in range(w * 3)]))
write_png(os.path.join(out, "rendered.png"), 120, 200, lambda y, w: bytes([15, 23, 42] if y < 60 else [56, 189, (y % 200)]) * w)
with open(os.path.join(out, "corrupt.png"), "wb") as f:
    f.write(b"not a png")
PY
if screenshot_has_rendered_ui "$tmp/blank.png"; then fail "screenshot_has_rendered_ui accepted uniform white launch screen"; fi
if screenshot_has_rendered_ui "$tmp/tiny.png"; then fail "screenshot_has_rendered_ui accepted tiny 4x4 PNG"; fi
if screenshot_has_rendered_ui "$tmp/corrupt.png"; then fail "screenshot_has_rendered_ui accepted corrupt PNG"; fi
screenshot_has_rendered_ui "$tmp/rendered.png" || fail "screenshot_has_rendered_ui rejected multi-color UI PNG"
ok "screenshot_has_rendered_ui rejects uniform/tiny/corrupt PNGs and accepts rendered UI"

# 5c. verify_ipa rejects missing, empty, or incomplete .ipa archives and accepts valid ones.
python3 - "$tmp" <<'PY'
import os, plistlib, sys, zipfile

out = sys.argv[1]
open(os.path.join(out, "zero.ipa"), "wb").close()
with zipfile.ZipFile(os.path.join(out, "empty.ipa"), "w"):
    pass
plist_bytes = plistlib.dumps({"CFBundleExecutable": "Demo", "CFBundleIdentifier": "com.example.demo"})
with zipfile.ZipFile(os.path.join(out, "no-bundle.ipa"), "w") as zf:
    zf.writestr("Payload/Demo.app/Info.plist", plist_bytes)
    zf.writestr("Payload/Demo.app/Demo", b"\xcf\xfa\xed\xfe")
with zipfile.ZipFile(os.path.join(out, "empty-exec.ipa"), "w") as zf:
    zf.writestr("Payload/Demo.app/Info.plist", plist_bytes)
    zf.writestr("Payload/Demo.app/Demo", b"")
    zf.writestr("Payload/Demo.app/main.jsbundle", b"hbc")
with zipfile.ZipFile(os.path.join(out, "valid.ipa"), "w") as zf:
    zf.writestr("Payload/Demo.app/Info.plist", plist_bytes)
    zf.writestr("Payload/Demo.app/Demo", b"\xcf\xfa\xed\xfe")
    zf.writestr("Payload/Demo.app/main.jsbundle", b"hermes-bytecode")
PY
for bad_ipa in "$tmp/missing.ipa" "$tmp/zero.ipa" "$tmp/empty.ipa" "$tmp/no-bundle.ipa" "$tmp/empty-exec.ipa"; do
  if (verify_ipa "$bad_ipa" >/dev/null 2>&1); then
    fail "verify_ipa accepted invalid archive: $bad_ipa"
  fi
done
(verify_ipa "$tmp/valid.ipa") || fail "verify_ipa rejected valid .ipa archive"
ok "verify_ipa rejects empty/incomplete .ipa archives and accepts valid ones"

# 6. ci/secrets.sh fails clearly when secrets are missing and never echoes values.
out="$(env -i PATH="$PATH" HOME="$HOME" bash ci/secrets.sh 2>&1 || true)"
case "$out" in
  *"CERTIFICATE_P12"*"CERTIFICATE_PASSWORD"*"PROVISIONING_PROFILE"*) ;;
  *) fail "ci/secrets.sh did not name all 3 signing secrets: $out" ;;
esac
out_up="$(env -i PATH="$PATH" HOME="$HOME" CERTIFICATE_P12=x CERTIFICATE_PASSWORD=supersecret-val PROVISIONING_PROFILE=z bash ci/secrets.sh upload 2>&1 || true)"
case "$out_up" in
  *"APP_STORE_KEY"*"APP_STORE_KEY_ID"*"APP_STORE_ISSUER_ID"*) ;;
  *) fail "ci/secrets.sh upload did not name all 3 upload secrets: $out_up" ;;
esac
case "$out_up" in
  *"supersecret-val"*) fail "ci/secrets.sh echoed a secret value" ;;
esac
ok "ci/secrets.sh missing-secret checks and zero secret leakage"

# 7. ci/upload.sh rejects base64-encoded .p8 keys and strips Windows CRLF/whitespace.
up_repo="$tmp/upload-repo"
mkdir -p "$up_repo/build" "$up_repo/mockbin"
echo "dummy-ipa" > "$up_repo/build/App.ipa"
cat > "$up_repo/mockbin/xcrun" <<'MOCK'
#!/bin/bash
set -euo pipefail
[ "$1" = "altool" ] && [ "$2" = "--upload-package" ]
key_file="$API_PRIVATE_KEYS_DIR/AuthKey_ABC1234567.p8"
[ -f "$key_file" ]
! grep -q $'\r' "$key_file"
grep -q 'BEGIN PRIVATE KEY' "$key_file"
MOCK
chmod +x "$up_repo/mockbin/xcrun"
if (cd "$up_repo" && PATH="$up_repo/mockbin:$PATH" APP_STORE_KEY="LS0tLS1CRUdJTiBQUklWQVRFIEtFWS0tLS0t" APP_STORE_KEY_ID="ABC1234567" APP_STORE_ISSUER_ID="00000000-0000-0000-0000-000000000000" bash "$OLDPWD/ci/upload.sh" >/dev/null 2>&1); then
  fail "ci/upload.sh accepted base64-encoded APP_STORE_KEY"
fi
(cd "$up_repo" && PATH="$up_repo/mockbin:$PATH" APP_STORE_KEY=$'-----BEGIN PRIVATE KEY-----\r\nTESTKEY\r\n-----END PRIVATE KEY-----\r' APP_STORE_KEY_ID=" ABC1234567 " APP_STORE_ISSUER_ID=" 00000000-0000-0000-0000-000000000000 " bash "$OLDPWD/ci/upload.sh" >/dev/null)
ok "ci/upload.sh rejects base64 .p8 input and strips CRLF/whitespace"

# 8. macOS-specific checks: ci/xcode.sh, mocked ci/archive.sh, and Info.plist patching + restore.
if command -v plutil >/dev/null 2>&1; then
  xc_dir="$tmp/apps"
  make_xcode() {
    local name="$1" ver="$2"
    mkdir -p "$xc_dir/$name/Contents/Developer"
    cat > "$xc_dir/$name/Contents/version.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict><key>CFBundleShortVersionString</key><string>$ver</string></dict></plist>
PLIST
  }

  make_xcode "Xcode_27.1.app" "27.1"
  make_xcode "Xcode_27.2.app" "27.2"
  make_xcode "Xcode_27.3_Release_Candidate.app" "27.3"
  ln -s "$xc_dir/Xcode_27.3_Release_Candidate.app" "$xc_dir/Xcode_27.3.app"

  picked="$(CI_APPLICATIONS="$xc_dir" bash ci/xcode.sh 27)"
  case "$picked" in
    *"Selected Xcode 27.2"*) ;;
    *) fail "ci/xcode.sh 27 did not skip RC and pick 27.2: $picked" ;;
  esac
  if CI_APPLICATIONS="$xc_dir" bash ci/xcode.sh 28 >/dev/null 2>&1; then
    fail "ci/xcode.sh 28 should fail when Xcode 28 is absent"
  fi
  ok "ci/xcode.sh skips Release Candidate symlink and picks finished 27.2"

  # Mocked ci/archive.sh test: target-only signing patch (leaving Pods/tests untouched),
  # literal Info.plist CFBundleVersion patch, export.plist escaping, and clean restore.
  arch_repo="$tmp/arch-repo"
  mkdir -p "$arch_repo/ci" "$arch_repo/ios/BuiltWithoutAMac.xcodeproj" "$arch_repo/ios/BuiltWithoutAMac.xcworkspace" "$arch_repo/ios/BuiltWithoutAMac" "$arch_repo/mockbin"
  cp ci/common.sh ci/archive.sh "$arch_repo/ci/"

  cat > "$arch_repo/ios/BuiltWithoutAMac/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>CFBundleShortVersionString</key>
	<string>1.0</string>
	<key>CFBundleVersion</key>
	<string>1</string>
</dict>
</plist>
PLIST

  cat > "$arch_repo/ios/BuiltWithoutAMac.xcodeproj/project.pbxproj" <<'PBX'
// !$*UTF8*$!
{
	archiveVersion = 1;
	classes = {
	};
	objectVersion = 55;
	objects = {
		100000000000000000000001 /* BuiltWithoutAMac */ = {
			isa = PBXNativeTarget;
			buildConfigurationList = 100000000000000000000002;
			name = BuiltWithoutAMac;
			productType = "com.apple.product-type.application";
		};
		100000000000000000000002 = {
			isa = XCConfigurationList;
			buildConfigurations = (
				100000000000000000000003,
			);
		};
		100000000000000000000003 /* Release */ = {
			isa = XCBuildConfiguration;
			buildSettings = {
				CURRENT_PROJECT_VERSION = 1;
				INFOPLIST_FILE = BuiltWithoutAMac/Info.plist;
				PRODUCT_BUNDLE_IDENTIFIER = com.example.builtwithoutamac;
				PRODUCT_NAME = "$(TARGET_NAME)";
			};
			name = Release;
		};
		200000000000000000000001 /* BuiltWithoutAMacTests */ = {
			isa = PBXNativeTarget;
			buildConfigurationList = 200000000000000000000002;
			name = BuiltWithoutAMacTests;
			productType = "com.apple.product-type.bundle.unit-test";
		};
		200000000000000000000002 = {
			isa = XCConfigurationList;
			buildConfigurations = (
				200000000000000000000003,
			);
		};
		200000000000000000000003 /* Release */ = {
			isa = XCBuildConfiguration;
			buildSettings = {
				PRODUCT_BUNDLE_IDENTIFIER = com.example.builtwithoutamac.tests;
			};
			name = Release;
		};
	};
	rootObject = 100000000000000000000001;
}
PBX

  cp "$arch_repo/ios/BuiltWithoutAMac.xcodeproj/project.pbxproj" "$tmp/pbx.before"
  cp "$arch_repo/ios/BuiltWithoutAMac/Info.plist" "$tmp/plist.before"

  cat > "$arch_repo/mockbin/xcodebuild" <<'MOCK'
#!/bin/bash
set -euo pipefail
mode="$1"
shift
archive_path="" export_path="" export_plist="" scheme="" workspace=""
while [ "$#" -gt 0 ]; do
  case "$1" in
    -archivePath) archive_path="$2"; shift 2 ;;
    -exportPath) export_path="$2"; shift 2 ;;
    -exportOptionsPlist) export_plist="$2"; shift 2 ;;
    -scheme) scheme="$2"; shift 2 ;;
    -workspace) workspace="$2"; shift 2 ;;
    *) shift ;;
  esac
done
if [ "$mode" = "archive" ]; then
  [ "$scheme" = "BuiltWithoutAMac" ] || { echo "bad scheme: $scheme" >&2; exit 1; }
  [ "$workspace" = "ios/BuiltWithoutAMac.xcworkspace" ] || { echo "bad workspace: $workspace" >&2; exit 1; }
  grep -q 'CODE_SIGN_STYLE = Manual;' "ios/BuiltWithoutAMac.xcodeproj/project.pbxproj"
  grep -q 'CURRENT_PROJECT_VERSION = "42";' "ios/BuiltWithoutAMac.xcodeproj/project.pbxproj"
  grep -q 'PROVISIONING_PROFILE_SPECIFIER = "11111111-2222-3333-4444-555555555555";' "ios/BuiltWithoutAMac.xcodeproj/project.pbxproj"
  grep -q 'PRODUCT_BUNDLE_IDENTIFIER = com.example.builtwithoutamac.tests;' "ios/BuiltWithoutAMac.xcodeproj/project.pbxproj"
  [ "$(plutil -extract CFBundleVersion raw ios/BuiltWithoutAMac/Info.plist)" = "42" ]
  [ "$(plutil -extract CFBundleShortVersionString raw ios/BuiltWithoutAMac/Info.plist)" = "1.2.3" ]
  mkdir -p "$archive_path/dSYMs"
  echo "dummy-dsym" > "$archive_path/dSYMs/BuiltWithoutAMac.app.dSYM"
elif [ "$mode" = "-exportArchive" ]; then
  [ "$(plutil -extract "provisioningProfiles.com\.custom\.rn" raw "$export_plist")" = "11111111-2222-3333-4444-555555555555" ]
  mkdir -p "$export_path"
  if [ "${MOCK_EMPTY_IPA:-0}" = 1 ]; then
    : > "$export_path/BuiltWithoutAMac.ipa"
  else
    python3 - "$export_path/BuiltWithoutAMac.ipa" <<'PY'
import plistlib, sys, zipfile
plist_bytes = plistlib.dumps({"CFBundleExecutable": "BuiltWithoutAMac", "CFBundleIdentifier": "com.custom.rn"})
with zipfile.ZipFile(sys.argv[1], "w") as zf:
    zf.writestr("Payload/BuiltWithoutAMac.app/Info.plist", plist_bytes)
    zf.writestr("Payload/BuiltWithoutAMac.app/BuiltWithoutAMac", b"\xcf\xfa\xed\xfe")
    zf.writestr("Payload/BuiltWithoutAMac.app/main.jsbundle", b"hermes-bytecode")
PY
  fi
fi
MOCK
  chmod +x "$arch_repo/mockbin/xcodebuild"

  # Check app_entitlements_file auto-discovers XCODE_PROJ when unset.
  cat > "$arch_repo/ios/BuiltWithoutAMac/BuiltWithoutAMac.entitlements" <<'ENT'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict><key>aps-environment</key><string>production</string></dict></plist>
ENT
  python3 - "$arch_repo/ios/BuiltWithoutAMac.xcodeproj/project.pbxproj" <<'PY'
import sys
p = sys.argv[1]
t = open(p).read().replace(
    "INFOPLIST_FILE = BuiltWithoutAMac/Info.plist;",
    "CODE_SIGN_ENTITLEMENTS = BuiltWithoutAMac/BuiltWithoutAMac.entitlements;\n\t\t\t\tINFOPLIST_FILE = BuiltWithoutAMac/Info.plist;",
)
open(p, "w").write(t)
PY
  ent_found="$(IOS_DIR="$arch_repo/ios" XCODE_PROJ="" IOS_SCHEME="" app_entitlements_file)"
  [ "$ent_found" = "$arch_repo/ios/BuiltWithoutAMac/BuiltWithoutAMac.entitlements" ] || fail "app_entitlements_file did not auto-discover entitlements: $ent_found"
  cp "$tmp/pbx.before" "$arch_repo/ios/BuiltWithoutAMac.xcodeproj/project.pbxproj"

  if (cd "$arch_repo" && SIGN_IDENTITY=AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA SIGN_TEAM=TEAM123456 SIGN_PROFILE=11111111-2222-3333-4444-555555555555 SIGN_BUNDLE_ID=com.custom.rn SIGN_METHOD=app-store-connect CI_BUILD_NUMBER=1.2.3.4 bash ci/archive.sh >/dev/null 2>&1); then
    fail "ci/archive.sh accepted 4-part CFBundleVersion"
  fi

  if (cd "$arch_repo" && MOCK_EMPTY_IPA=1 PATH="$arch_repo/mockbin:$PATH" SIGN_IDENTITY=AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA SIGN_TEAM=TEAM123456 SIGN_PROFILE=11111111-2222-3333-4444-555555555555 SIGN_BUNDLE_ID=com.custom.rn SIGN_METHOD=app-store-connect CI_BUILD_NUMBER=42 bash ci/archive.sh >/dev/null 2>&1); then
    fail "ci/archive.sh accepted empty 0-byte .ipa"
  fi

  (cd "$arch_repo" && PATH="$arch_repo/mockbin:$PATH" SIGN_IDENTITY=AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA SIGN_TEAM=TEAM123456 SIGN_PROFILE=11111111-2222-3333-4444-555555555555 SIGN_BUNDLE_ID=com.custom.rn SIGN_METHOD=app-store-connect CI_BUILD_NUMBER=42 CI_MARKETING_VERSION=1.2.3 bash ci/archive.sh >/dev/null)
  [ -s "$arch_repo/build/App.ipa" ] || fail "ci/archive.sh did not produce build/App.ipa"
  [ -s "$arch_repo/build/dSYMs.zip" ] || fail "ci/archive.sh did not produce build/dSYMs.zip"
  cmp -s "$tmp/pbx.before" "$arch_repo/ios/BuiltWithoutAMac.xcodeproj/project.pbxproj" || fail "ci/archive.sh did not restore project.pbxproj"
  cmp -s "$tmp/plist.before" "$arch_repo/ios/BuiltWithoutAMac/Info.plist" || fail "ci/archive.sh did not restore Info.plist"
  ok "ci/archive.sh mocked archive, target-only patch, Info.plist version patch, empty-IPA failure, and clean restore"
fi

# 9. Workflows use minimal permissions, newest action majors, valid scripts, and simulator checks.
python3 - <<'PY'
import os, re
for wf in (".github/workflows/ios.yml", ".github/workflows/scripts.yml"):
    with open(wf, encoding="utf-8") as f:
        text = f.read()
    assert "permissions:\n  contents: read" in text, f"{wf} missing minimal contents: read permission"
    for match in re.findall(r"\bci/[a-z0-9_-]+\.sh\b", text):
        assert os.path.isfile(match), f"Workflow {wf} references missing script {match}"
with open("ci/simulator.sh", encoding="utf-8") as f:
    sim = f.read()
assert "-configuration Release -sdk iphonesimulator" in sim, "ci/simulator.sh must build Release for iphonesimulator"
assert "main.jsbundle" in sim, "ci/simulator.sh must verify embedded main.jsbundle"
assert "launchctl list 2>/dev/null | grep -Fq" not in sim, "ci/simulator.sh must not pipe launchctl list into grep -Fq under pipefail"
assert 'stop "App stayed on a blank or launch screen"' in sim, "ci/simulator.sh must fail loudly when screenshot stays on launch screen"
assert sim.index("xcodebuild build") < sim.index("simctl boot"), "ci/simulator.sh must compile before booting simulator"
assert sim.index("app_is_running") < sim.index('screenshot --type=png "$OUT_DIR/simulator.png"'), "ci/simulator.sh must verify process liveness before final screenshot"
for script in ("ci/unsigned.sh", "ci/archive.sh"):
    assert "verify_ipa " in open(script, encoding="utf-8").read(), f"{script} must call verify_ipa"
PY
ok "workflow permissions, script references, Release JS bundle check, and liveness-before-screenshot order"

echo "All $passed offline checks passed."
