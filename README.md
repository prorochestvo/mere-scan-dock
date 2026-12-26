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
(`KEYSTORE_PASSWORD`, `KEY_ALIAS`, `KEY_PASSWORD`). A release build without signing inputs
fails.

```sh
.agents/scripts/build-android-release.sh <tag> <signing-dir>
```

## Support

Report problems and ask questions in
[GitHub Issues](https://github.com/prorochestvo/merescan/issues).

## License

MIT. See [LICENSE](LICENSE).
