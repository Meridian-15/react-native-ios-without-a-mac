# shellcheck shell=bash disable=SC2034
# Shared helpers for React Native and Expo iOS CI scripts.
# Works with macOS bash 3.2 and Linux bash.

KEEP="${CI_KEEP:-${RUNNER_WORKSPACE:-$PWD/build}/react-native-ios}"
TEMP="${RUNNER_TEMP:-${TMPDIR:-/tmp}}"
TEMP="${TEMP%/}"
# Unique per run, attempt, and job so parallel runs on one self-hosted Mac do not collide.
RUN="${GITHUB_RUN_ID:-local}-${GITHUB_RUN_ATTEMPT:-1}-${GITHUB_JOB:-job}"
KEYCHAIN="$TEMP/ios-build-$RUN.keychain-db"
PROFILES="${CI_PROFILES:-$HOME/Library/Developer/Xcode/UserData/Provisioning Profiles}"
APP_DIR="${CI_APP_DIR:-.}"
APP_DIR="${APP_DIR%/}"
if [ -z "$APP_DIR" ]; then APP_DIR="."; fi
if [ -n "${CI_IOS_DIR:-}" ]; then
  IOS_DIR="${CI_IOS_DIR%/}"
elif [ "$APP_DIR" = "." ]; then
  IOS_DIR="ios"
else
  IOS_DIR="$APP_DIR/ios"
fi
OUT_DIR="${CI_OUT_DIR:-build}"
OUT_DIR="${OUT_DIR%/}"
IOS_SCHEME="${CI_SCHEME:-}"

stop() {
  local title="$1" text="$2"
  echo "::error title=$title::${text%%$'\n'*}"
  printf '\n%s\n\n%s\n' "$title" "$text" >&2
  if [ -n "${GITHUB_STEP_SUMMARY:-}" ]; then
    printf '### %s\n\n%s\n' "$title" "$text" >> "$GITHUB_STEP_SUMMARY"
  fi
  exit 1
}

tell() {
  if [ -n "${GITHUB_ENV:-}" ]; then
    echo "$1=$2" >> "$GITHUB_ENV"
  else
    echo "$1=$2"
  fi
}

listed_keychains() {
  security list-keychains -d user | sed -e 's/^[[:space:]]*"//' -e 's/"[[:space:]]*$//'
}

LIST_LOCK="${TMPDIR:-/tmp}/ios-build-list.lock"
LIST_LOCKED=0
lock_list() {
  local tries=0
  until mkdir "$LIST_LOCK" 2>/dev/null || [ "$tries" -ge 100 ]; do
    tries=$((tries + 1))
    sleep 0.1
  done
  if [ "$tries" -lt 100 ]; then
    LIST_LOCKED=1
  fi
}
unlock_list() {
  if [ "${LIST_LOCKED:-0}" = 1 ]; then
    rmdir "$LIST_LOCK" 2>/dev/null || true
    LIST_LOCKED=0
  fi
}

# Reads `xcrun simctl list -j` JSON from stdin and prints `runtime|device_name|udid`
# for a plain single-screen iPhone under the newest available iOS simulator runtime,
# avoiding the two-screen iPhone Duo model.
pick_iphone_simulator() {
  python3 -c '
import json, re, sys

data = json.load(sys.stdin)
runtimes = data.get("runtimes", [])
devices_by_key = data.get("devices", {})

by_version = {}
for rt in runtimes:
    name = rt.get("name", "")
    if not rt.get("isAvailable") or not name.startswith("iOS "):
        continue
    ver_str = name.split(" ", 1)[1].strip()
    try:
        ver_tuple = tuple(int(part) for part in ver_str.split("."))
    except ValueError:
        continue
    ident = rt.get("identifier", "")
    raw_devices = devices_by_key.get(ident)
    if raw_devices is None:
        raw_devices = devices_by_key.get(name, [])
    for dev in raw_devices:
        if dev.get("isAvailable") and dev.get("name", "").startswith("iPhone"):
            by_version.setdefault((ver_tuple, name), []).append(
                (dev["name"], dev["udid"])
            )

if not by_version:
    sys.exit(1)

non_duo_versions = {
    k: [d for d in devs if "duo" not in d[0].lower()]
    for k, devs in by_version.items()
}
non_duo_versions = {k: v for k, v in non_duo_versions.items() if v}
pool = non_duo_versions if non_duo_versions else by_version

best_key = max(pool, key=lambda item: item[0])
runtime_name = best_key[1]
candidates = sorted(pool[best_key])

def rank(item):
    dev_name = item[0]
    is_duo = "duo" in dev_name.lower()
    is_numbered = bool(re.match(r"^iPhone [0-9]", dev_name))
    # Prefer standard single-screen numbered iPhones (for example iPhone 17, iPhone 18 Pro)
    # over two-screen iPhone Duo or unnumbered models, while still falling back if needed.
    return (1 if is_duo else 0, 0 if is_numbered else 1, dev_name)

best_name, best_udid = min(candidates, key=rank)
sys.stdout.write(f"{runtime_name}|{best_name}|{best_udid}")
'
}

# Returns 0 if a simulator screenshot PNG is valid (>= 100x100) and shows rendered UI
# (>= 5 distinct RGB colors across the middle 60% of the screen), 1 if blank/uniform/corrupt.
screenshot_has_rendered_ui() {
  local png="$1"
  [ -s "$png" ] || return 1
  python3 - "$png" <<'PY'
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
        if len(chunk) < 10:
            sys.exit(1)
        w, h, bit_depth, color_type = struct.unpack(">IIBB", chunk[:10])
    elif ctype == b"IDAT":
        idat.extend(chunk)
    elif ctype == b"IEND":
        break

if w < 100 or h < 100 or bit_depth not in (8, 16) or color_type not in (2, 6):
    sys.exit(1)

channels = 3 if color_type == 2 else 4
sample_bytes = bit_depth // 8
bpp = channels * sample_bytes
stride = w * bpp
try:
    raw = zlib.decompress(bytes(idat))
except zlib.error:
    sys.exit(1)

if len(raw) < h * (stride + 1):
    sys.exit(1)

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
            colors.add((row[idx], row[idx + sample_bytes], row[idx + 2 * sample_bytes]))
            if len(colors) >= 5:
                sys.exit(0)
    prev = row

sys.exit(1)
PY
}

# Verifies that an .ipa is a valid non-empty zip containing Payload/<App>.app/Info.plist,
# a non-empty app executable, and a non-empty embedded main.jsbundle.
verify_ipa() {
  local ipa="$1" err=""
  if [ ! -s "$ipa" ]; then
    stop "IPA is missing or empty" "Expected a non-empty .ipa archive at $ipa."
  fi
  if ! err="$(python3 - "$ipa" <<'PY' 2>&1
import plistlib, sys, zipfile

ipa_path = sys.argv[1]
try:
    zf = zipfile.ZipFile(ipa_path, "r")
except zipfile.BadZipFile:
    sys.exit("File is not a valid zip archive.")

with zf:
    infos = {info.filename: info for info in zf.infolist()}
    plist_entry = None
    app_prefix = None
    for name, info in infos.items():
        parts = name.split("/")
        if len(parts) == 3 and parts[0] == "Payload" and parts[1].endswith(".app") and parts[2] == "Info.plist":
            if info.file_size > 0:
                plist_entry = name
                app_prefix = f"Payload/{parts[1]}/"
                break
    if not plist_entry:
        sys.exit("Archive does not contain a non-empty Payload/<App>.app/Info.plist.")
    try:
        plist = plistlib.loads(zf.read(plist_entry))
    except Exception as exc:
        sys.exit(f"Could not parse {plist_entry}: {exc}")
    exec_name = plist.get("CFBundleExecutable", "")
    if not exec_name:
        sys.exit(f"{plist_entry} is missing CFBundleExecutable.")
    exec_info = infos.get(app_prefix + exec_name)
    if exec_info is None or exec_info.file_size == 0:
        sys.exit(f"App executable {app_prefix}{exec_name} is missing or empty inside the .ipa.")
    bundle_info = infos.get(app_prefix + "main.jsbundle")
    if bundle_info is None or bundle_info.file_size == 0:
        sys.exit(f"Embedded JavaScript bundle {app_prefix}main.jsbundle is missing or empty inside the .ipa.")
PY
  )"; then
    stop "Invalid or empty .ipa archive" "$ipa failed verification: $err"
  fi
}

# Sets XCODE_FLAG (-workspace or -project), XCODE_PATH, XCODE_PROJ, and IOS_SCHEME.
detect_xcode_container() {
  local proj="" ws="" item="" base=""
  if [ -n "$IOS_SCHEME" ] && [ -d "$IOS_DIR/$IOS_SCHEME.xcodeproj" ]; then
    proj="$IOS_DIR/$IOS_SCHEME.xcodeproj"
  else
    for item in "$IOS_DIR"/*.xcodeproj; do
      [ -d "$item" ] || continue
      case "${item##*/}" in
        Pods.xcodeproj) continue ;;
      esac
      proj="$item"
      break
    done
  fi
  XCODE_PROJ="$proj"

  if [ -n "$IOS_SCHEME" ] && [ -d "$IOS_DIR/$IOS_SCHEME.xcworkspace" ]; then
    ws="$IOS_DIR/$IOS_SCHEME.xcworkspace"
  elif [ -n "$proj" ]; then
    base="${proj##*/}"
    base="${base%.xcodeproj}"
    if [ -d "$IOS_DIR/$base.xcworkspace" ]; then
      ws="$IOS_DIR/$base.xcworkspace"
    fi
  fi
  if [ -z "$ws" ]; then
    for item in "$IOS_DIR"/*.xcworkspace; do
      [ -d "$item" ] || continue
      case "${item##*/}" in
        Pods.xcworkspace) continue ;;
      esac
      ws="$item"
      break
    done
  fi

  if [ -n "$ws" ]; then
    XCODE_FLAG="-workspace"
    XCODE_PATH="$ws"
    if [ -z "$IOS_SCHEME" ]; then
      base="${ws##*/}"
      IOS_SCHEME="${base%.xcworkspace}"
    fi
  elif [ -n "$proj" ]; then
    XCODE_FLAG="-project"
    XCODE_PATH="$proj"
    if [ -z "$IOS_SCHEME" ]; then
      base="${proj##*/}"
      IOS_SCHEME="${base%.xcodeproj}"
    fi
  else
    stop "No iOS project found in $IOS_DIR" "Run ci/prepare.sh (or commit your ios/ folder for a plain React Native app) before building."
  fi
}

# Finds the built .app bundle in a Products directory, handling spaces and skipping test bundles.
find_app_bundle() {
  local dir="$1" item="" fallback=""
  if [ -n "${IOS_SCHEME:-}" ] && [ -d "$dir/$IOS_SCHEME.app" ]; then
    printf '%s' "$dir/$IOS_SCHEME.app"
    return
  fi
  for item in "$dir"/*.app; do
    [ -d "$item" ] || continue
    case "${item##*/}" in
      *Tests.app | *UITests.app | *-Runner.app) continue ;;
      *) fallback="$item"; break ;;
    esac
  done
  printf '%s' "$fallback"
}

_bundle_id_from_expo_config() {
  python3 - "$1" <<'PY'
import re, sys
text = open(sys.argv[1], encoding="utf-8").read()
out, i, n = [], 0, len(text)
while i < n:
    c = text[i]
    if c in ("'", '"', "`"):
        q = c
        out.append(c); i += 1
        while i < n:
            if text[i] == "\\" and i + 1 < n:
                out.append(text[i:i+2]); i += 2
            elif text[i] == q:
                out.append(q); i += 1; break
            else:
                out.append(text[i]); i += 1
    elif text[i:i+2] == "//":
        while i < n and text[i] != "\n": i += 1
    elif text[i:i+2] == "/*":
        i += 2
        while i < n and text[i:i+2] != "*/": i += 1
        i += 2
    else:
        out.append(c); i += 1
clean = "".join(out)
m = re.search(r'(?:["\']?bundleIdentifier["\']?)\s*:\s*["\'`]([^"\'`$]+)["\'`]', clean)
if m:
    print(m.group(1).strip(), end="")
PY
}

# Reads the app's bundle ID from CI_BUNDLE_ID, app.json, app.config.*, or the app target in project.pbxproj.
bundle_id() {
  local val="" cfg="" pbx="" item=""
  if [ -n "${CI_BUNDLE_ID:-}" ]; then printf '%s' "$CI_BUNDLE_ID"; return; fi

  if [ -f "$APP_DIR/app.json" ]; then
    val="$(python3 - "$APP_DIR/app.json" <<'PY' 2>/dev/null || true
import json, sys
data = json.load(open(sys.argv[1], encoding="utf-8"))
expo = data.get("expo") if isinstance(data.get("expo"), dict) else data
ios = expo.get("ios") if isinstance(expo, dict) else {}
bid = ios.get("bundleIdentifier", "") if isinstance(ios, dict) else ""
if isinstance(bid, str) and bid.strip():
    print(bid.strip(), end="")
PY
)"
    if [ -n "$val" ]; then printf '%s' "$val"; return; fi
  fi

  for cfg in "$APP_DIR"/app.config.ts "$APP_DIR"/app.config.js "$APP_DIR"/app.config.mjs "$APP_DIR"/app.config.cjs; do
    if [ -f "$cfg" ]; then
      val="$(_bundle_id_from_expo_config "$cfg" 2>/dev/null || true)"
      if [ -n "$val" ]; then printf '%s' "$val"; return; fi
    fi
  done

  if [ -z "${XCODE_PROJ:-}" ] && [ -d "$IOS_DIR" ]; then
    for item in "$IOS_DIR"/*.xcodeproj; do
      [ -d "$item" ] || continue
      case "${item##*/}" in Pods.xcodeproj) continue ;; esac
      XCODE_PROJ="$item"; break
    done
  fi
  pbx="${XCODE_PROJ:-}/project.pbxproj"
  if [ -n "${XCODE_PROJ:-}" ] && [ -f "$pbx" ]; then
    python3 - "$pbx" "${IOS_SCHEME:-}" <<'PY' 2>/dev/null || true
import json, subprocess, sys
pbx, scheme = sys.argv[1], sys.argv[2]
proj = json.loads(subprocess.check_output(["plutil", "-convert", "json", "-o", "-", pbx]).decode())
objs = proj["objects"]
target = None
if scheme:
    for o in objs.values():
        if o.get("isa") == "PBXNativeTarget" and o.get("name") == scheme:
            target = o; break
if target is None:
    for o in objs.values():
        if o.get("isa") == "PBXNativeTarget" and o.get("productType") == "com.apple.product-type.application":
            target = o; break
if target is None:
    sys.exit(0)
cfg_ids = objs[target["buildConfigurationList"]]["buildConfigurations"]
cfgs = [objs[cid] for cid in cfg_ids if cid in objs]
cfgs.sort(key=lambda c: 0 if c.get("name") == "Release" else 1)
for c in cfgs:
    bid = c.get("buildSettings", {}).get("PRODUCT_BUNDLE_IDENTIFIER", "")
    if isinstance(bid, str) and bid and "$(" not in bid:
        print(bid.strip(), end="")
        sys.exit(0)
PY
  fi
}

# Returns the app target's CODE_SIGN_ENTITLEMENTS path if configured and present on disk.
app_entitlements_file() {
  local proj="${XCODE_PROJ:-}" item=""
  if [ -z "$proj" ] && [ -d "$IOS_DIR" ]; then
    for item in "$IOS_DIR"/*.xcodeproj; do
      [ -d "$item" ] || continue
      case "${item##*/}" in Pods.xcodeproj) continue ;; esac
      proj="$item"; break
    done
  fi
  local pbx="${proj:-}/project.pbxproj"
  if [ -z "$proj" ] || [ ! -f "$pbx" ]; then return; fi
  python3 - "$pbx" "$IOS_DIR" "${IOS_SCHEME:-}" <<'PY' 2>/dev/null || true
import json, os, subprocess, sys
pbx, ios_dir, scheme = sys.argv[1], sys.argv[2], sys.argv[3]
proj = json.loads(subprocess.check_output(["plutil", "-convert", "json", "-o", "-", pbx]).decode())
objs = proj["objects"]
target = None
if scheme:
    for o in objs.values():
        if o.get("isa") == "PBXNativeTarget" and o.get("name") == scheme:
            target = o; break
if target is None:
    for o in objs.values():
        if o.get("isa") == "PBXNativeTarget" and o.get("productType") == "com.apple.product-type.application":
            target = o; break
if target is None:
    sys.exit(0)
cfg_ids = objs[target["buildConfigurationList"]]["buildConfigurations"]
cfgs = [objs[cid] for cid in cfg_ids if cid in objs]
cfgs.sort(key=lambda c: 0 if c.get("name") == "Release" else 1)
for c in cfgs:
    ent = c.get("buildSettings", {}).get("CODE_SIGN_ENTITLEMENTS", "")
    if isinstance(ent, str) and ent and "$(" not in ent:
        full = os.path.join(ios_dir, ent)
        if os.path.isfile(full):
            print(full, end="")
            sys.exit(0)
PY
}

_check_ios_project_py() {
  python3 - "$1" "$2" "$3" <<'PY'
import json, os, subprocess, sys
pbx, ios_dir, scheme = sys.argv[1], sys.argv[2], sys.argv[3]
try:
    proj = json.loads(subprocess.check_output(["plutil", "-convert", "json", "-o", "-", pbx]).decode())
except Exception:
    sys.exit(0)
objs = proj.get("objects", {})

# 1. Check referenced GoogleService-Info.plist
refs_firebase = False
for o in objs.values():
    if o.get("isa") == "PBXFileReference":
        p = str(o.get("path", ""))
        n = str(o.get("name", ""))
        if os.path.basename(p) == "GoogleService-Info.plist" or n == "GoogleService-Info.plist":
            refs_firebase = True
            break
if refs_firebase:
    found = False
    for root, _, files in os.walk(ios_dir):
        if "GoogleService-Info.plist" in files:
            found = True
            break
    if not found:
        print("FIREBASE:project.pbxproj references GoogleService-Info.plist, but it is not in " + ios_dir + ". If you gitignored it, store it as a base64 GitHub secret and decode it before ci/prepare.sh.")
        sys.exit(0)

# 2. Check CODE_SIGN_ENTITLEMENTS on the app target
target = None
if scheme:
    for o in objs.values():
        if o.get("isa") == "PBXNativeTarget" and o.get("name") == scheme:
            target = o; break
if target is None:
    for o in objs.values():
        if o.get("isa") == "PBXNativeTarget" and o.get("productType") == "com.apple.product-type.application":
            target = o; break
if target:
    cfg_ids = objs[target["buildConfigurationList"]]["buildConfigurations"]
    for cid in cfg_ids:
        ent = objs.get(cid, {}).get("buildSettings", {}).get("CODE_SIGN_ENTITLEMENTS", "")
        if isinstance(ent, str) and ent and "$(" not in ent:
            full = os.path.join(ios_dir, ent)
            if not os.path.isfile(full):
                print(f"ENTITLEMENTS:project.pbxproj sets CODE_SIGN_ENTITLEMENTS = {ent}, but {full} is missing from this checkout. Commit it or decode it before building.")
                sys.exit(0)
PY
}

# Pre-flight check for gitignored files referenced in project.pbxproj (Firebase plist, entitlements).
check_ios_project() {
  local pbx="${XCODE_PROJ:-}/project.pbxproj"
  if [ -z "${XCODE_PROJ:-}" ] || [ ! -f "$pbx" ]; then return; fi
  local err=""
  err="$(_check_ios_project_py "$pbx" "$IOS_DIR" "${IOS_SCHEME:-}")"
  case "$err" in
    FIREBASE:*) stop "Missing GoogleService-Info.plist" "${err#FIREBASE:}" ;;
    ENTITLEMENTS:*) stop "Missing entitlements file" "${err#ENTITLEMENTS:}" ;;
  esac
}
