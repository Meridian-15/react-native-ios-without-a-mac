#!/bin/bash
# Installs JavaScript dependencies, runs Expo prebuild when ios/ is not committed,
# writes ios/.xcode.env.local for Xcode's Node lookup, and installs CocoaPods.
set -euo pipefail
# shellcheck source=ci/common.sh
. "$(dirname "$0")/common.sh"

if [ ! -f "$APP_DIR/package.json" ]; then
  stop "No package.json in $APP_DIR" "Set CI_APP_DIR to your React Native or Expo app folder (for example apps/mobile in a monorepo)."
fi

node_major="$(node -p 'process.versions.node.split(".")[0]' 2>/dev/null || echo 0)"
if [ "$node_major" -lt 22 ]; then
  echo "::warning::Node.js $(node -v 2>/dev/null || echo missing) detected. Expo SDK 58 and React Native 0.88 require Node.js 22.13+ or 24.3+."
fi

# Detect package manager (checking APP_DIR first, then repo root for monorepos).
pkg_dir="$APP_DIR"
pkg_mgr="npm"
if [ -f "$APP_DIR/pnpm-lock.yaml" ]; then pkg_mgr="pnpm"
elif [ -f "$APP_DIR/yarn.lock" ]; then pkg_mgr="yarn"
elif [ -f "$APP_DIR/bun.lock" ] || [ -f "$APP_DIR/bun.lockb" ]; then pkg_mgr="bun"
elif [ -f "$APP_DIR/package-lock.json" ]; then pkg_mgr="npm-ci"
elif [ "$APP_DIR" != "." ] && [ -f "pnpm-lock.yaml" ]; then pkg_dir="."; pkg_mgr="pnpm"
elif [ "$APP_DIR" != "." ] && [ -f "yarn.lock" ]; then pkg_dir="."; pkg_mgr="yarn"
elif [ "$APP_DIR" != "." ] && { [ -f "bun.lock" ] || [ -f "bun.lockb" ]; }; then pkg_dir="."; pkg_mgr="bun"
elif [ "$APP_DIR" != "." ] && [ -f "package-lock.json" ]; then pkg_dir="."; pkg_mgr="npm-ci"
fi

echo "=== Installing JavaScript dependencies ($pkg_mgr in $pkg_dir) ==="
if [ -n "${CI_INSTALL_CMD:-}" ]; then
  bash -c "$CI_INSTALL_CMD"
else
  case "$pkg_mgr" in
    pnpm)
      if command -v pnpm >/dev/null 2>&1; then (cd "$pkg_dir" && pnpm install --frozen-lockfile)
      else (cd "$pkg_dir" && npx -y pnpm install --frozen-lockfile); fi ;;
    yarn) (cd "$pkg_dir" && yarn install --frozen-lockfile) ;;
    bun) (cd "$pkg_dir" && bun install --frozen-lockfile) ;;
    npm-ci) (cd "$pkg_dir" && npm ci) ;;
    *) (cd "$pkg_dir" && npm install --no-audit --no-fund) ;;
  esac
fi

# Detect whether ios/ already contains an Xcode project (plain React Native or bare Expo).
has_ios_proj=0
for item in "$IOS_DIR"/*.xcodeproj "$IOS_DIR"/*.xcworkspace; do
  [ -d "$item" ] || continue
  case "${item##*/}" in
    Pods.xcodeproj | Pods.xcworkspace) continue ;;
  esac
  has_ios_proj=1
  break
done

has_expo="$(node -e '
  const fs = require("fs");
  const p = JSON.parse(fs.readFileSync(process.argv[1], "utf8"));
  const deps = Object.assign({}, p.dependencies, p.devDependencies);
  console.log(deps.expo ? "yes" : "no");
' "$APP_DIR/package.json" 2>/dev/null || echo no)"

if [ "$has_ios_proj" = 0 ] || [ "${CI_EXPO_PREBUILD:-0}" = 1 ]; then
  if [ "$has_expo" = yes ] || [ "${CI_EXPO_PREBUILD:-0}" = 1 ]; then
    prebuild_args=(--platform ios --no-install)
    if [ "$has_ios_proj" = 1 ] && [ "${CI_EXPO_PREBUILD_CLEAN:-0}" != 1 ]; then
      prebuild_args+=(--no-clean)
    fi
    echo "=== Generating native iOS project (npx expo prebuild ${prebuild_args[*]}) ==="
    (cd "$APP_DIR" && CI=1 npx expo prebuild "${prebuild_args[@]}")
  else
    stop "No iOS Xcode project found in $IOS_DIR" "This project does not list \"expo\" in package.json, so ci/prepare.sh will not run expo prebuild. Commit your ios/ folder for a plain React Native app, or set CI_IOS_DIR."
  fi
fi

# Ensure Xcode's "Bundle React Native code and images" Run Script phase finds this Node binary.
node_bin="$(command -v node || true)"
if [ -n "$node_bin" ] && [ -d "$IOS_DIR" ] && [ ! -f "$IOS_DIR/.xcode.env.local" ]; then
  printf 'export NODE_BINARY="%s"\n' "$node_bin" > "$IOS_DIR/.xcode.env.local"
fi

if [ -f "$IOS_DIR/Podfile" ]; then
  need_pods=0
  if [ ! -d "$IOS_DIR/Pods" ]; then need_pods=1; fi
  if [ ! -f "$IOS_DIR/Pods/Manifest.lock" ] || [ ! -f "$IOS_DIR/Podfile.lock" ] || ! cmp -s "$IOS_DIR/Podfile.lock" "$IOS_DIR/Pods/Manifest.lock"; then
    need_pods=1
  fi
  has_ws=0
  for item in "$IOS_DIR"/*.xcworkspace; do
    [ -d "$item" ] || continue
    case "${item##*/}" in Pods.xcworkspace) continue ;; esac
    has_ws=1
    break
  done
  if [ "$has_ws" = 0 ]; then need_pods=1; fi

  if [ "$need_pods" = 1 ]; then
    echo "=== Installing CocoaPods (specs CDN: https://cdn.cocoapods.org/, read-only since Dec 2, 2026) ==="
    export LANG=en_US.UTF-8
    export LC_ALL=en_US.UTF-8
    if [ "${CI_USE_BUNDLER:-0}" = 1 ] && [ -f "$APP_DIR/Gemfile" ]; then
      (cd "$APP_DIR" && bundle install)
      (cd "$IOS_DIR" && bundle exec pod install)
    elif [ -f "$APP_DIR/Gemfile" ] && [ -f "$APP_DIR/Gemfile.lock" ] && command -v bundle >/dev/null 2>&1 && (cd "$APP_DIR" && bundle check >/dev/null 2>&1); then
      (cd "$IOS_DIR" && bundle exec pod install)
    else
      (cd "$IOS_DIR" && pod install)
    fi
  else
    echo "CocoaPods already in sync with Podfile.lock."
  fi
fi

detect_xcode_container
check_ios_project
echo "Prepared $XCODE_PATH (scheme: $IOS_SCHEME)"
