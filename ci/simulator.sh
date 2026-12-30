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
  local jobs=""
  jobs="$(xcrun simctl spawn "$phone" launchctl list 2>/dev/null || true)"
  if [ -z "$jobs" ]; then
    [ -n "$app_pid" ]
    return $?
  fi
  printf '%s\n' "$jobs" | awk -v id="$app_id" '
    $1 ~ /^[0-9]+$/ {
      label = $3
      if (label == id) { found = 1; next }
      pos = index(label, ":" id)
      if (pos > 0) {
        after = substr(label, pos + length(id) + 1, 1)
        if (after == "" || after == "[") { found = 1; next }
      }
    }
    END { exit(found ? 0 : 1) }
  '
}

dump_crash_logs() {
  echo "Dumping recent simulator logs for $exec_name:" >&2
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
  if screenshot_has_rendered_ui "$probe"; then
    echo "Rendered UI detected on check $attempt."
    rendered=1
    break
  fi
  echo "Waiting for React Native view to finish rendering (check $attempt/10)..."
  sleep 2
done

if [ "$rendered" != 1 ]; then
  dump_crash_logs
  stop "App stayed on a blank or launch screen" "$app_id stayed uniform across 10 simulator checks on $device_name ($runtime). Check the simulator logs above for JavaScript startup or bundle loading errors."
fi

sleep 2

# Confirm the process is still alive right before taking the final screenshot.
if ! app_is_running; then
  dump_crash_logs
  stop "App exited before final screenshot" "$app_id (PID ${app_pid:-unknown}) was no longer running on $device_name ($runtime)."
fi

xcrun simctl io "$phone" screenshot --type=png "$OUT_DIR/simulator.png"

if ! screenshot_has_rendered_ui "$OUT_DIR/simulator.png"; then
  dump_crash_logs
  stop "Simulator screenshot is blank or launch screen only" "$OUT_DIR/simulator.png was missing, corrupt, or uniform after launch."
fi

ls -lh "$OUT_DIR/simulator.png"
sips -g pixelWidth -g pixelHeight "$OUT_DIR/simulator.png" 2>/dev/null || true
if [ -n "${GITHUB_STEP_SUMMARY:-}" ]; then
  printf '### Simulator build and screenshot\n\n- Device: %s (%s)\n- Scheme: `%s`\n- Bundle ID: `%s`\n- Embedded JS bundle: `main.jsbundle` (Release, no Metro)\n- Artifact: `simulator-screenshot` (`build/simulator.png`)\n' \
    "$device_name" "$runtime" "$IOS_SCHEME" "$app_id" >> "$GITHUB_STEP_SUMMARY"
fi
