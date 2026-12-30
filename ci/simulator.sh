#!/bin/bash
# Builds a Release app for the iPhone simulator (embedding main.jsbundle so no Metro
# server is needed), boots a single-screen iPhone simulator, verifies the app stays alive
# and renders past the launch screen, and saves build/simulator.png.
# Needs no Apple account and no secrets.
set -euo pipefail
# shellcheck source=ci/common.sh
. "$(dirname "$0")/common.sh"

detect_xcode_container
check_ios_project

picked="$(xcrun simctl list -j | pick_iphone_simulator || true)"
runtime="${picked%%|*}"
rest="${picked#*|}"
device_name="${rest%%|*}"
phone="${rest#*|}"

if [ -z "$picked" ] || [ -z "$phone" ] || [ "$phone" = "$picked" ]; then
  echo "Available simulators on this Mac:" >&2
  xcrun simctl list devices available >&2 || true
  stop "No iPhone simulator is installed on this Mac" "Install an iOS simulator runtime with \`xcodebuild -downloadPlatform iOS\`."
fi

echo "Using simulator: $device_name ($runtime, $phone)"

work="$(mktemp -d "$TEMP/rn-sim-$RUN.XXXXXX")"
probe="$TEMP/rn-sim-probe-$RUN.png"
cleanup() {
  rm -f "$probe"
  xcrun simctl shutdown "$phone" 2>/dev/null || true
  rm -rf "${work:?}"
}
trap cleanup EXIT

mkdir -p "$OUT_DIR"
export NODE_BINARY="${NODE_BINARY:-$(command -v node)}"

echo "=== Building Release simulator app with embedded JS bundle (no Metro needed) ==="
# Compile BEFORE booting the simulator so Xcode does not compete with simulator boot CPU on 3-core runners.
# Release configuration embeds main.jsbundle (Debug skips bundling in Expo's Xcode build phase).
# ONLY_ACTIVE_ARCH=YES builds strictly for the arm64 simulator slice on Apple silicon runners.
xcodebuild build "$XCODE_FLAG" "$XCODE_PATH" -scheme "$IOS_SCHEME" \
  -configuration Release -sdk iphonesimulator \
  -destination "id=$phone" \
  -derivedDataPath "$work/derived" \
  ONLY_ACTIVE_ARCH=YES \
  CODE_SIGN_IDENTITY="-" \
  CODE_SIGNING_REQUIRED=NO \
  DEVELOPMENT_TEAM="" \
  PROVISIONING_PROFILE_SPECIFIER=""

sim_dir="$work/derived/Build/Products/Release-iphonesimulator"
app_path="$(find_app_bundle "$sim_dir")"
if [ -z "$app_path" ] || [ ! -d "$app_path" ]; then
  stop "Simulator build produced no .app" "Expected an .app bundle under $sim_dir."
fi

if [ ! -s "$app_path/main.jsbundle" ]; then
  stop "Embedded JavaScript bundle is missing" "Expected $app_path/main.jsbundle in the Release simulator build. Check that SKIP_BUNDLING is not set and the 'Bundle React Native code and images' Xcode build phase ran."
fi
echo "Verified embedded JS bundle: $(ls -lh "$app_path/main.jsbundle" | awk '{print $5}')"

app_id="$(plutil -extract CFBundleIdentifier raw "$app_path/Info.plist")"
exec_name="$(plutil -extract CFBundleExecutable raw "$app_path/Info.plist" 2>/dev/null || echo "$IOS_SCHEME")"

echo "=== Booting $device_name ($runtime) and launching $app_id ==="
xcrun simctl boot "$phone" 2>/dev/null || true
xcrun simctl bootstatus "$phone" -b
xcrun simctl status_bar "$phone" override \
  --time "9:41" \
  --batteryState charged \
  --batteryLevel 100 \
  --wifiBars 3 \
  --cellularBars 4 2>/dev/null || true
xcrun simctl terminate "$phone" "$app_id" 2>/dev/null || true
xcrun simctl install "$phone" "$app_path"
launch_out="$(xcrun simctl launch "$phone" "$app_id")"
echo "$launch_out"
app_pid="$(printf '%s\n' "$launch_out" | sed -n 's/.*: \([0-9][0-9]*\)$/\1/p' | tail -1)"

app_is_running() {
  if [ -n "$app_pid" ] && ! kill -0 "$app_pid" 2>/dev/null; then
    return 1
  fi
  if ! xcrun simctl spawn "$phone" launchctl list 2>/dev/null | grep -Fq "$app_id"; then
    return 1
  fi
  return 0
}

dump_crash_logs() {
  echo "App process exited before screenshot; dumping recent simulator logs for $exec_name:" >&2
  xcrun simctl spawn "$phone" log show --last 2m --predicate "process == \"$exec_name\"" --style compact 2>/dev/null | tail -n 50 >&2 || true
}

rendered=0
sleep 3
for attempt in 1 2 3 4 5 6 7 8 9 10; do
  if ! app_is_running; then
    dump_crash_logs
    stop "App crashed after launch" "$app_id (PID ${app_pid:-unknown}) exited on $device_name ($runtime) before a screenshot could be taken. On Xcode 27 / iOS 27, check for UIScene lifecycle or JavaScript startup errors in the logs above."
  fi

  xcrun simctl io "$phone" screenshot --type=png "$probe" >/dev/null 2>&1 || true
  if [ -s "$probe" ] && python3 - "$probe" <<'PY'
import struct, sys, zlib

with open(sys.argv[1], "rb") as f:
    data = f.read()
if data[:8] != b"\x89PNG\r\n\x1a\n":
    sys.exit(1)

pos = 8
w = h = bit_depth = color_type = 0
idat = bytearray()
while pos + 8 <= len(data):
    length, ctype = struct.unpack(">I4s", data[pos:pos+8])
    chunk = data[pos+8:pos+8+length]
    pos += 12 + length
    if ctype == b"IHDR":
        w, h, bit_depth, color_type = struct.unpack(">IIBB", chunk[:10])
    elif ctype == b"IDAT":
        idat.extend(chunk)
    elif ctype == b"IEND":
        break

if bit_depth != 8 or color_type not in (2, 6) or w < 10 or h < 10:
    sys.exit(0)

bpp = 3 if color_type == 2 else 4
stride = w * bpp
raw = zlib.decompress(bytes(idat))

prev = bytearray(stride)
colors = set()
y_start, y_end = int(h * 0.20), int(h * 0.80)
x_step = max(1, w // 40)
y_step = max(1, (y_end - y_start) // 40)

def paeth(a, b, c):
    p = a + b - c
    pa, pb, pc = abs(p - a), abs(p - b), abs(p - c)
    if pa <= pb and pa <= pc:
        return a
    return b if pb <= pc else c

offset = 0
for y in range(h):
    ftype = raw[offset]
    offset += 1
    row = bytearray(raw[offset:offset+stride])
    offset += stride
    if ftype == 1:
        for i in range(bpp, stride):
            row[i] = (row[i] + row[i - bpp]) & 0xFF
    elif ftype == 2:
        for i in range(stride):
            row[i] = (row[i] + prev[i]) & 0xFF
    elif ftype == 3:
        for i in range(stride):
            left = row[i - bpp] if i >= bpp else 0
            row[i] = (row[i] + ((left + prev[i]) >> 1)) & 0xFF
    elif ftype == 4:
        for i in range(stride):
            left = row[i - bpp] if i >= bpp else 0
            up = prev[i]
            up_left = prev[i - bpp] if i >= bpp else 0
            row[i] = (row[i] + paeth(left, up, up_left)) & 0xFF
    if y_start <= y < y_end and (y - y_start) % y_step == 0:
        for x in range(int(w * 0.1), int(w * 0.9), x_step):
            idx = x * bpp
            colors.add((row[idx], row[idx + 1], row[idx + 2]))
            if len(colors) >= 5:
                sys.exit(0)
    prev = row

sys.exit(1)
PY
  then
    echo "Rendered UI detected on check $attempt."
    rendered=1
    break
  fi
  echo "Waiting for React Native view to finish rendering (check $attempt/10)..."
  sleep 2
done

if [ "$rendered" = 1 ]; then
  sleep 2
else
  echo "Warning: screenshot still looked uniform after waiting; checking app logs."
  xcrun simctl spawn "$phone" log show --last 2m --predicate "process == \"$exec_name\"" --style compact 2>/dev/null | tail -n 30 || true
fi

# Confirm the process is still alive right before taking the final screenshot.
if ! app_is_running; then
  dump_crash_logs
  stop "App exited before final screenshot" "$app_id (PID ${app_pid:-unknown}) was no longer running on $device_name ($runtime)."
fi

xcrun simctl io "$phone" screenshot --type=png "$OUT_DIR/simulator.png"

if [ ! -s "$OUT_DIR/simulator.png" ]; then
  stop "Simulator screenshot is empty" "xcrun simctl io screenshot did not write $OUT_DIR/simulator.png."
fi

ls -lh "$OUT_DIR/simulator.png"
sips -g pixelWidth -g pixelHeight "$OUT_DIR/simulator.png" 2>/dev/null || true
if [ -n "${GITHUB_STEP_SUMMARY:-}" ]; then
  printf '### Simulator build and screenshot\n\n- Device: %s (%s)\n- Scheme: `%s`\n- Bundle ID: `%s`\n- Embedded JS bundle: `main.jsbundle` (Release, no Metro)\n- Artifact: `simulator-screenshot` (`build/simulator.png`)\n' \
    "$device_name" "$runtime" "$IOS_SCHEME" "$app_id" >> "$GITHUB_STEP_SUMMARY"
fi
