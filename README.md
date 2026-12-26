# MereScan

MereScan (repository `mere-scan-dock`) is a Flutter app for macOS and iOS that scans
documents from network multifunction printers over WSD (WS-Scan). It needs no vendor driver,
no cloud service, and no server on the local network. Printing (through the system AirPrint dialog) is planned after the first release.

## Why

Many older network printers expose scanning only through WSD. Their eSCL (AirScan)
implementation is partial or missing, so macOS Image Capture and iOS do not see the
scanner. Vendor apps often drop support for these models.

## Status

Planning. The first test device is an HP LaserJet Pro MFP M125nw. See `.agents/plans/`.

## License

MIT. See [LICENSE](LICENSE).
