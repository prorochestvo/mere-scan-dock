# MereScan

MereScan is a cross-platform app that scans documents from network scanners over WSD
(WS-Scan). It talks to the scanner directly on your local network. It needs no vendor
driver, no cloud service, and no account.

## Why

Many older network multifunction printers expose scanning only through WSD. Their eSCL
(AirScan) support is partial or missing, so macOS Image Capture and iOS do not see the
scanner. Vendor apps often drop support for these models.

## Platforms

| Platform | Status |
|---|---|
| macOS | Mac App Store release in preparation |
| iOS | Planned. Pending store release |
| Android | Internal preview only |

## Compatible scanners

MereScan works with network scanners and multifunction printers that implement WSD
(WS-Scan). The first test device is an HP LaserJet Pro MFP M125nw. Scanners that already
work with AirScan do not need this app.

## Privacy

- MereScan connects only to scanners on your local network.
- It has no server, no account, no analytics, and no advertising.
- Scanned documents stay on your device. A scan is held in local temporary storage until you export or discard it. You choose where to export it.
- No data leaves your device except the requests to your scanner.
- The app asks for local network access to find and reach scanners.

See the [privacy policy](https://merescan.seilbekskindirov.dev/privacy.html).

## Build

Prerequisites:

- Flutter 3.41.2 (stable)
- Xcode 26 and CocoaPods for macOS and iOS builds
- JDK 17 and the Android SDK for Android builds

Run the checks (format, analysis, tests):

```sh
make verify
```

Build for macOS or iOS:

```sh
flutter build macos --release
flutter build ios --release --no-codesign
```

Build the Android App Bundle without signing (compile check):

```sh
flutter build appbundle --release -Pmerescan.ciUnsigned=true
```

Build the signed Android App Bundle for a release tag. `<signing-dir>` is a private
directory outside the repository. It holds `upload.jks` and `signing.env`
(`KEY=value` lines, one per line, no quoting: `KEYSTORE_PASSWORD`, `KEY_ALIAS`, `KEY_PASSWORD`). A release build without signing inputs
fails.

```sh
.agents/scripts/build-android-release.sh <tag> <signing-dir>
```

## Maintainers: releases

The owner pushes an indexed tag: `v_YYYY.NNN.stage` (stage) or `v_YYYY.NNN` (production).
`.github/workflows/release.yml` validates the tag, builds the signed macOS package, and
uploads it to App Store Connect (TestFlight). A production tag also creates a GitHub
Release. Versions come from the tag: `.agents/scripts/release-version.sh <tag>` prints them.
Apple build number is `YEAR.NNN.PHASE` and Android version code is
`YEAR * 10000 + NNN * 10 + PHASE` (`PHASE` is 0 for stage and 1 for production).

The workflow reads these secrets from the `release` environment (restricted to `v_*` tags):

| Secret | Content |
|---|---|
| `APP_STORE_CONNECT_API_KEY_P8`, `APP_STORE_CONNECT_KEY_ID`, `APP_STORE_CONNECT_ISSUER_ID`, `APP_STORE_CONNECT_APP_ID` | App Store Connect API key with upload access and the numeric Apple ID of the app |
| `APPLE_DISTRIBUTION_P12_BASE64`, `APPLE_DISTRIBUTION_P12_PASSWORD` | Apple Distribution identity |
| `MAC_INSTALLER_P12_BASE64`, `MAC_INSTALLER_P12_PASSWORD` | Mac Installer Distribution identity |
| `MACOS_PROVISIONING_PROFILE_BASE64` | macOS App Store provisioning profile |
| `ANDROID_UPLOAD_KEYSTORE_BASE64`, `ANDROID_KEYSTORE_PASSWORD`, `ANDROID_KEY_ALIAS`, `ANDROID_KEY_PASSWORD`, `PLAY_SERVICE_ACCOUNT_JSON` | Android upload (not used by any workflow) |

Set them from a private directory outside the repository. The script checks the
environment policy first and sends values through standard input only. The header of the
script lists the expected file names.

```sh
.agents/scripts/set-release-secrets.sh apple <private-dir>
.agents/scripts/set-release-secrets.sh android <private-dir>
```

Local signed macOS package (the same steps as the release job). Install the Apple
Distribution and Mac Installer Distribution identities and the provisioning profile first.
Create `macos/Runner/Configs/Signing.xcconfig` (not committed):

```
CODE_SIGN_STYLE[config=Release] = Manual
CODE_SIGN_IDENTITY[config=Release] = Apple Distribution
PROVISIONING_PROFILE_SPECIFIER[config=Release] = <profile name>
```

Then build, archive and export. `ExportOptions.plist` uses method `app-store-connect`, manual
signing, the team, `Apple Distribution`, the SHA-1 of the installer certificate (it works for
both `3rd Party Mac Developer Installer` and `Mac Installer Distribution`), and the profile
for `dev.seilbekskindirov.merescan`.

```sh
flutter build macos --release --build-name=<x.y.z> --build-number=<YEAR.N.PHASE>
xcodebuild archive -workspace macos/Runner.xcworkspace -scheme Runner \
  -configuration Release -archivePath build/MereScan.xcarchive
xcodebuild -exportArchive -archivePath build/MereScan.xcarchive \
  -exportPath build/export -exportOptionsPlist ExportOptions.plist

mkdir -p -m 700 build/asc   # holds AuthKey_<key-id>.p8
API_PRIVATE_KEYS_DIR=build/asc xcrun altool --upload-package build/export/MereScan.pkg \
  -t macos --apple-id <app-apple-id> --bundle-id dev.seilbekskindirov.merescan \
  --bundle-version <YEAR.N.PHASE> --bundle-short-version-string <x.y.z> \
  --apiKey <key-id> --apiIssuer <issuer-id>
```

## Support

Report problems and ask questions in
[GitHub Issues](https://github.com/prorochestvo/merescan/issues).

## License

MIT. See [LICENSE](LICENSE).
