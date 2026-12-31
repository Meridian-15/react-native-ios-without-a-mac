# How do I build a React Native or Expo app for iOS without a Mac, and without EAS?

First, know the free option from Expo itself: [Expo Build](https://expo.dev/pricing) (formerly EAS Build) includes **15 free iOS builds a month** (plus 15 Android builds) on its Free plan. If you need fewer than 15 iOS builds a month and don't mind its Free limits (low-priority queue, 1 macOS build at a time, 45-minute build timeout), `npx eas-cli build -p ios` is the quickest start and handles signing for you.

This template is for when you want to build an Expo or plain React Native app for iOS **without an Expo account, without EAS's low-priority queue, and without a monthly build cap in a public repository**. Every push to `main` runs on GitHub Actions' `xcode-27` runner (free for public repositories), installs packages with `npm ci`, prebuilds iOS, installs CocoaPods, compiles a **Release** simulator build with `main.jsbundle` embedded so no Metro server is needed, boots a single-screen iPhone simulator to capture a screenshot, and packs an unsigned device `.ipa`.

<img src="docs/simulator.png" width="230" alt="This template's Expo and React Native app in the iPhone simulator, captured by GitHub Actions">

That's this repository's app on December 30, 2026, from [its first run](https://github.com/Meridian-15/react-native-ios-without-a-mac/actions/runs/52659285504): 16 minutes on GitHub's Mac with nothing cached. The packages and CocoaPods took 2 of them, the simulator build with its picture 11, and the iPhone file 2.

We're [Roomier](https://roomier.dev/mac/expo-free-builds-used-up), and we rent out Macs. If you need to tap through your app instead of reading CI screenshots, `npx -y roomier up` in your project folder on Windows or Linux builds it on a rented Mac mini M6 and opens it in an iPhone simulator in your browser. Xcode 27.3 and the iPhone simulator are on it, and nobody asks for your ID. It's [US$15 a day](https://roomier.dev/mac/order?for=day&from=github), US$59 a week or US$139 a month. [What it's good for](#when-you-want-an-interactive-iphone-simulator-instead-of-waiting-on-ci)

## The free way in three steps (Windows or Linux)

1. **Create your repository from this template.** Click **Use this template** on GitHub, pick **Public** so GitHub's standard `xcode-27` macOS runner is free, and clone it on Windows or Linux.
   To add the workflow to an existing Expo or React Native repository instead, copy `.github/workflows/ios.yml` and `ci/` into your repo root and stage the scripts as executable from Windows or Linux:

```sh
git add --chmod=+x ci/*.sh
```

2. **Edit `App.tsx` and set your bundle ID.** This starter ships **Expo SDK 58 (`~58.1.5`)** and **React Native `0.88.2`** in TypeScript with one screen. Change `expo.ios.bundleIdentifier` in `app.json` from `com.example.builtwithoutamac` to a reverse-domain ID you own before signing for TestFlight.
3. **Push to `main` and download the artifacts.** Open the **Actions** tab on GitHub to download `simulator-screenshot` (`build/simulator.png`) and `unsigned-ipa` (`build/App-unsigned.ipa`). No Mac, no Expo account, and no Apple Developer account required.

## What comes out

`build` runs on every push to `main` and every pull request with zero secrets. Manual runs with **Sign** checked and `v*` tags also run `secrets` and `sign`.

| Job | Runner | Needs Apple account? | Artifact | What it proves |
| --- | --- | --- | --- | --- |
| `build` | `xcode-27` | No | `simulator-screenshot` (`build/simulator.png`) | `npm ci`, `expo prebuild --platform ios --no-install`, `pod install`, Release simulator compilation with `main.jsbundle` embedded (no Metro), app stayed alive on iOS 27 Simulator, and rendered UI. |
| `build` | `xcode-27` | No | `unsigned-ipa` (`build/App-unsigned.ipa`) | Release `iphoneos` (`arm64`) device build succeeded with `main.jsbundle` inside. Cannot install on a standard iPhone until signed. |
| `secrets` | `ubuntu-slim` | Checks secrets first | None | Fails in a few seconds with the exact missing secret names before booking a macOS runner. |
| `sign` | `xcode-27` | Yes (US$99/year) | `signed-ipa` (`build/App.ipa`, `build/dSYMs.zip`) + optional TestFlight upload | Signed Release `.ipa` archived with Xcode 27 and uploaded to TestFlight when enabled. *(Not tried without a paid Apple account.)* |

## Using this with a plain React Native project (without Expo)

After `npx expo prebuild --platform ios --no-install`, this template compiles the exact same `ios/*.xcworkspace` and `ios/Podfile` layout as a plain React Native app created with `@react-native-community/cli`. `ci/prepare.sh` already checks whether `ios/` contains an `.xcodeproj` or `.xcworkspace`, so when you copy `.github/workflows/ios.yml` and `ci/` into a plain React Native repo with a committed `ios/` folder, it skips `npx expo prebuild` automatically.

Here are the exact lines to change for a plain React Native project without Expo:

1. **In `.github/workflows/ios.yml` (both `build` and `sign` jobs), add `ios/Pods` to the CocoaPods cache** so a committed `ios/Podfile.lock` caches installed pods across runs (Expo CNG omits `ios/Pods` here because `expo prebuild` recreates `ios/`):

```yaml
      - name: Cache npm and CocoaPods
        uses: actions/cache@v6
        with:
          path: |
            ~/.npm
            ~/Library/Caches/CocoaPods
            ~/.cocoapods/repos
            ios/Pods
          key: rn-ios-${{ runner.os }}-${{ runner.arch }}-${{ hashFiles('**/package-lock.json', '**/yarn.lock', '**/pnpm-lock.yaml', '**/ios/Podfile.lock') }}
```

2. **In `.github/workflows/ios.yml`, uncomment `CI_USE_BUNDLER` (if you commit a `Gemfile`) and `CI_SCHEME` (if your scheme differs from your `.xcworkspace` name):**

```yaml
env:
  CI_SCHEME: MyApp
  CI_USE_BUNDLER: "1"
```

3. **If you write your own inline workflow instead of calling `ci/prepare.sh`:** drop the `npx expo prebuild --platform ios --no-install` line and run `cd ios && bundle exec pod install` (or `pod install` without a `Gemfile`).
4. **If your plain React Native app is older than 0.88:** React Native `0.88` ships `SceneDelegate.swift` and `UIApplicationSceneManifest` in its [iOS template](https://github.com/react-native-community/template/blob/0.88-stable/template/ios/HelloWorld/SceneDelegate.swift). Earlier versions need a `UISceneDelegate` and `UIApplicationSceneManifest` before launching on Xcode 27 / iOS 27 ([how to check and fix UIScene](https://roomier.dev/mac/uiscene-life-cycle-required)).

## Signing and TestFlight from Windows (no Mac required)

To install on a real iPhone through [TestFlight](https://developer.apple.com/testflight/) (up to 100 internal and 10,000 external testers), you need an [Apple Developer Program](https://developer.apple.com/programs/) membership (US$99 a year).

Run these commands in Git Bash (included with [Git for Windows](https://gitforwindows.org/)) or WSL on Windows, or any Linux terminal. The `gh secret set` lines use the [GitHub CLI](https://cli.github.com/); otherwise paste each value in **Settings -> Secrets and variables -> Actions**. Until the secrets are present, a manual run or `v*` tag fails on `ubuntu-slim` in seconds and prints the missing secret names.

### 1. Distribution certificate (`CERTIFICATE_P12`, `CERTIFICATE_PASSWORD`)

Create a private key and Certificate Signing Request (`MSYS_NO_PATHCONV=1` stops Git Bash on Windows from rewriting `-subj`):

```sh
MSYS_NO_PATHCONV=1 openssl req -new -newkey rsa:2048 -nodes \
  -keyout app.key -out app.csr \
  -subj "/emailAddress=you@example.com/CN=Your Name/C=US"
```

Upload `app.csr` at [Apple Certificates](https://developer.apple.com/account/resources/certificates/add), pick **Apple Distribution**, download `distribution.cer`, and export a `.p12`:

```sh
openssl x509 -inform der -in distribution.cer -out distribution.pem
openssl pkcs12 -export -legacy -inkey app.key -in distribution.pem -out certificate.p12
base64 < certificate.p12 | gh secret set CERTIFICATE_P12
gh secret set CERTIFICATE_PASSWORD
```

Keep `-legacy` on OpenSSL 3 (including Git Bash on Windows) so macOS `security import` accepts the `.p12` (omit `-legacy` on OpenSSL 1.1). Never commit `app.key`; Apple does not keep a copy.

### 2. Provisioning profile (`PROVISIONING_PROFILE`)

Register your exact `bundleIdentifier` under [Identifiers](https://developer.apple.com/account/resources/identifiers/add/bundleId) (turn on capabilities such as Push Notifications there first if your app uses them). Create an **App Store Connect** profile under [Profiles](https://developer.apple.com/account/resources/profiles/add) using that Bundle ID and distribution certificate, download `profile.mobileprovision`, and save it:

```sh
base64 < profile.mobileprovision | gh secret set PROVISIONING_PROFILE
```

### 3. App Store Connect API key (`APP_STORE_KEY`, `APP_STORE_KEY_ID`, `APP_STORE_ISSUER_ID`)

Create the app record in [App Store Connect](https://appstoreconnect.apple.com/apps), then create a team key under **Users and Access ->** [Integrations -> App Store Connect API](https://appstoreconnect.apple.com/access/integrations/api) with the **App Manager** role. Download the `.p8` file (Apple lets you download it once) and pass the raw `.p8` text starting with `-----BEGIN PRIVATE KEY-----` (not base64):

```sh
gh secret set APP_STORE_KEY < AuthKey_XXXXXXXXXX.p8
gh secret set APP_STORE_KEY_ID
gh secret set APP_STORE_ISSUER_ID
```

Open **Actions -> iOS -> Run workflow**, check **Sign** (and **Upload** for TestFlight), or push a tag like `v1.0.0`.

## What goes wrong and why

| What fails | Why it happens and how this template handles it | Source |
| --- | --- | --- |
| `iOS apps can only be built on macOS devices` | `npx expo run:ios` checks the host OS in `@expo/cli` because native iOS compilation requires Xcode. Use Expo Go for JS-only testing on your iPhone, Expo Build (15 free iOS builds/month), or this GitHub Actions workflow. | [Expo `runIosAsync.ts`](https://github.com/expo/expo/blob/a848c65b9bde/packages/@expo/cli/src/run/ios/runIosAsync.ts#L278-L284) |
| `An error occured while trying to install CocoaPods` or `xcrun` error on Windows/Linux | Plain `npx react-native run-ios` tries to install CocoaPods via Ruby `gem` or calls `xcrun` without a macOS guard. Build the `ios/` folder in CI on macOS instead. | [React Native CLI `installPods.ts`](https://github.com/react-native-community/cli/blob/v21.1.2/packages/cli-config-apple/src/tools/installPods.ts#L130), [`listDevices.ts`](https://github.com/react-native-community/cli/blob/v21.1.2/packages/cli-platform-apple/src/tools/listDevices.ts#L58) |
| `Unsupported platform, macOS is required to build apps for iOS` | `eas build --platform ios --local` invokes Xcode locally. Run it on macOS or use this workflow without needing an Expo account. | [`eas-cli` `build/index.ts`](https://github.com/expo/eas-cli/blob/v28.5.0/packages/eas-cli/src/commands/build/index.ts#L305-L306) |
| CocoaPods trunk is read-only since December 2, 2026 | CocoaPods permanently switched trunk to read-only on December 2, 2026 (no new podspecs accepted), while its CDN registry **`https://cdn.cocoapods.org/`** (backed by GitHub `CocoaPods/Specs` and jsDelivr) stays online for existing specs. React Native and Expo core pods are vendored from `node_modules` via local `:path =>` podspecs. We cache `~/Library/Caches/CocoaPods` and `~/.cocoapods/repos` with `actions/cache@v6`; if a post-December-2026 native SDK drops CocoaPods, use its custom specs `source` or Swift Package Manager (experimental in RN 0.87/0.88 and Expo SDK 58). | [CocoaPods Blog](https://blog.cocoapods.org/), [CocoaPods Read-only Plan](https://blog.cocoapods.org/CocoaPods-Specs-Repo/), [Expo SDK 58 changelog](https://expo.dev/changelog/sdk-58) |
| Simulator build launches to a red screen or hangs waiting for Metro | Expo's `Bundle React Native code and images` Xcode phase sets `SKIP_BUNDLING=1` for `Debug` builds, expecting a running Metro server. `ci/simulator.sh` builds `-configuration Release -sdk iphonesimulator` with `ONLY_ACTIVE_ARCH=YES` and verifies `main.jsbundle` is embedded inside the `.app` before launching. | [React Native `react-native-xcode.sh`](https://github.com/facebook/react-native/blob/v0.88.2/packages/react-native/scripts/react-native-xcode.sh) |
| `UIScene life cycle is required for apps built with this SDK` on Xcode 27 / iOS 27 | Apps built with the iOS 27 SDK crash right after launch on iOS 27 without `UIApplicationSceneManifest` and a scene delegate. Expo SDK 58 and React Native 0.88 include both by default (Expo SDK 57.0.23+ needs `ios.enableSceneSupport: true` in `expo-build-properties`). `ci/simulator.sh` checks that the app process stays alive (`kill -0` and a numeric PID in `launchctl list`) and that the screen renders past a uniform launch screen before saving `simulator.png`, failing loudly if the app crashes or stays blank. | [Apple UIKit Scene Lifecycle](https://developer.apple.com/documentation/uikit/transitioning-to-the-uikit-scene-based-life-cycle), [Expo SDK 58 changelog](https://expo.dev/changelog/sdk-58), [Expo SDK 57 `build-properties`](https://docs.expo.dev/versions/v57.0.0/sdk/build-properties/) |
| `does not support provisioning profiles` on CocoaPods targets during archive | Passing `PROVISIONING_PROFILE_SPECIFIER` or `CODE_SIGN_STYLE=Manual` on the `xcodebuild archive` command line applies it to CocoaPods resource bundles. `ci/archive.sh` patches manual signing strictly onto the main app target in `project.pbxproj`, patches literal `CFBundleVersion` in `Info.plist`, and restores both files on exit. | [GitHub Actions Xcode signing guide](https://docs.github.com/en/actions/how-tos/deploy/deploy-to-third-party-platforms/sign-xcode-applications) |
| `iPhone Duo` simulator or `Xcode_27.3_Release_Candidate.app` on `xcode-27` | GitHub's `xcode-27` image defaults to Xcode 27.1 (whose iOS 27.1 runtime has only the two-screen `iPhone Duo`), ships finished Xcode 27.2 with standard iPhones, and includes a 27.3 RC. `ci/xcode.sh 27` skips RCs and picks finished 27.2, and `pick_iphone_simulator` merges duplicate `iOS 27.2` runtimes and selects a single-screen numbered iPhone. | [GitHub `xcode-27` image README](https://github.com/actions/runner-images/blob/main/images/macos/xcode-27-arm64-Readme.md) |
| `node: command not found` during Xcode's JavaScript bundle phase | Xcode's Run Script subshell can miss `setup-node`'s PATH. `ci/prepare.sh` writes `ios/.xcode.env.local` with `export NODE_BINARY="$(command -v node)"`. | [React Native `node-binary.sh`](https://github.com/facebook/react-native/blob/v0.88.2/packages/react-native/scripts/node-binary.sh) |
| `security import` rejects a valid `.p12` password or keychain locks mid-build | OpenSSL 3 defaults to ciphers macOS Keychain rejects (use `openssl pkcs12 -export -legacy`), and a new macOS keychain locks after 300 seconds (`ci/sign-in.sh` sets `-t 21600` for 6 hours and runs `set-key-partition-list`). | [OpenSSL `pkcs12` manual](https://docs.openssl.org/3.0/man1/openssl-pkcs12/), [GitHub signing docs](https://docs.github.com/en/actions/how-tos/deploy/deploy-to-third-party-platforms/sign-xcode-applications) |
| `Permission denied` on `ci/*.sh` after editing on Windows | Windows NTFS does not track POSIX execute bits. Stage scripts with `git add --chmod=+x ci/*.sh`. | [Git `git-add --chmod`](https://git-scm.com/docs/git-add#Documentation/git-add.txt---chmod43-x) |
| App Store upload rejected for old SDK | Starting April 2027, App Store Connect requires apps built with Xcode 27 and the iOS 27 SDK. | [Apple App Store submitting requirements](https://developer.apple.com/app-store/submitting/) |

## What does not work

- **No interactive simulator in GitHub Actions.** CI captures one screenshot (`build/simulator.png`); you cannot tap through screens, inspect network calls, or attach a live Xcode debugger there.
- **No direct install to a standard iPhone without Apple's US$99/year program.** The unsigned `.ipa` proves the device build compiled with `main.jsbundle` inside, but iOS will not install it. Getting the app onto your own iPhone from Windows or Linux goes through signing and TestFlight, not a USB cable.
- **No unlimited free builds in private repositories.** GitHub's standard `xcode-27` runner is free only in public repositories. Private repositories draw from your monthly included allowance and then bill US$0.062 per macOS minute.
- **No first-time Xcode Cloud setup without a Mac.** Apple's Xcode Cloud includes 25 compute hours a month with the Apple Developer Program, but creating the first workflow requires Xcode on a Mac once.

## Costs of the CI options (checked December 30, 2026)

- **GitHub Actions (this template):** Free on standard macOS runners (`xcode-27`) and `ubuntu-slim` in **public repositories** ([GitHub Actions billing](https://docs.github.com/en/billing/concepts/product-billing/github-actions)). In **private repositories**, standard macOS runners cost **US$0.062 per minute** (`ubuntu-slim` is US$0.002 per minute), drawing first from your monthly included allowance (US$12 on Free, about 193 macOS minutes; [runner pricing](https://docs.github.com/en/billing/reference/actions-runner-pricing)).
- **Expo Build (EAS):** Free plan includes 15 iOS and 15 Android builds a month on the low-priority queue. [Starter](https://expo.dev/pricing) is US$19 a month with US$45 of build credit, high-priority queue, and access to [Expo Simulators](https://expo.dev/services/simulators).
- **Other CI services:** [Codemagic](https://codemagic.io/pricing/) includes 250 free macOS M2 minutes a month for individuals (US$0.095/min M2 or US$0.114/min M4 after that). [Apple Xcode Cloud](https://developer.apple.com/xcode-cloud/) includes 25 compute hours a month with the US$99/year Apple Developer Program membership, though creating the first workflow requires Xcode on a Mac once.

## When you want an interactive iPhone simulator instead of waiting on CI

We're [Roomier](https://roomier.dev/mac/expo-free-builds-used-up), and we rent out whole Mac mini M6 machines in Calgary (12 cores, 16 GB of memory, 245 GB of disk with 130 GB free, macOS 27, nobody else on it). Xcode 27.3, the iPhone simulator, Homebrew, Git, and Node.js are already on it, there is no ID check, and the macOS desktop opens right in your browser on Windows or Linux. Run `npx -y roomier up` in your Expo or React Native folder on Windows or Linux to copy the project over, build it, and open it in an iPhone simulator you can tap in your browser.

It costs **US$139 a month** and you can [leave any day and pay only for the days you had it](https://roomier.dev/mac/order?for=month&from=github) (10 days cost US$104; from day 16 the month costs its full price), or **US$59 a week** or **[US$15 a day](https://roomier.dev/mac/order?for=day&from=github)**, where a day or a week ends by itself. You are a standard user by default (Xcode, the simulator, Homebrew, and CocoaPods run without `sudo`; administrator rights are available if you say so when you order, same price, with less memory).

**This workflow on a Mac of your own:** it took 16 min 8 s on GitHub's standard Mac and 3 min 25 s on our Mac mini M6. After one changed line, it took 1 min 44 s there without its cache steps. One run each, without the wait for a Mac. [What was the same, and what wasn't](https://github.com/Meridian-15/ios-build-times/blob/main/whole-workflows/README.md). In a private repository, `npx -y roomier runner` connects a [rented M6](https://roomier.dev/mac/order?for=month&from=github), and `runs-on: roomier` sends the job there. In a public one, stay with GitHub's Macs: they're free.

## Pinned versions and verification status

Checked December 30, 2026: **Expo `~58.1.5`** (`expo-template-blank-typescript` `58.0.41`), **React Native `0.88.2`**, **React `19.3.0`**, **TypeScript `~6.0.3`**, **GitHub `xcode-27` runner** (macOS 27.0.1, finished Xcode 27.2 + iOS 27.2 simulators, Node 24.24.0, CocoaPods 1.17.0), **`actions/checkout@v7`** (`v7.0.1`), **`actions/setup-node@v7`** (`v7.2.0`), **`actions/cache@v6`** (`v6.1.0`), and **`actions/upload-artifact@v7`** (`v7.0.2`).

- **Verified offline (`ci/selftest.sh`):** syntax on all 11 scripts, valid `package.json`/`package-lock.json`/`app.json`/`tsconfig.json` and 1024x1024 opaque RGB `assets/icon.png`, `bundle_id` and `app_entitlements_file` resolution, `detect_xcode_container` and `find_app_bundle`, `pick_iphone_simulator` duplicate-runtime merging and `iPhone Duo` avoidance (including Duo-only newest runtimes), `screenshot_has_rendered_ui` blank/launch-screen rejection, `verify_ipa` archive validation (`Info.plist`, executable, and `main.jsbundle`), `ci/secrets.sh` and `ci/upload.sh` validation, `ci/xcode.sh 27` RC skipping, mocked `ci/archive.sh` target-only signing patch + literal `Info.plist` version patch + empty-`.ipa` failure + restore, and workflow permissions/ordering checks.
- **Ran on GitHub's `xcode-27`** ([December 30, 2026](https://github.com/Meridian-15/react-native-ios-without-a-mac/actions/runs/52659285504), Xcode 27.2, iPhone 17 simulator with iOS 27.2): `npm ci`, `npx expo prebuild --platform ios --no-install`, `pod install` against `https://cdn.cocoapods.org/`, Release simulator build with embedded `main.jsbundle`, `build/simulator.png`, and `build/App-unsigned.ipa`.
- **Not tried:** real Apple signing and TestFlight upload (`sign` job, requires a paid Apple Developer account).

```sh
ci/selftest.sh    # checks the scripts offline with mocked Xcode tools, no Mac build needed
```

---

Made by [Roomier](https://roomier.dev/mac/expo-free-builds-used-up), Meridian 15 Ltd., Calgary, Canada. Questions or fixes: hello@roomier.dev.

[MIT License](LICENSE). Not affiliated with Apple, GitHub, Meta, or Expo. Xcode, TestFlight, iPhone, and macOS are trademarks of Apple Inc. GitHub is a trademark of GitHub, Inc. React Native is a trademark of Meta Platforms, Inc. Expo is a trademark of 650 Industries, Inc.
