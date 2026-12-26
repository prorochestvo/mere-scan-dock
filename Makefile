.PHONY: verify icons

# Gate: runs without a printer and without signing credentials.
verify:
	flutter pub get
	dart format --output=none --set-exit-if-changed .
	flutter analyze
	flutter test

# Render the app icon PNGs (iOS, macOS) and the macOS SVG from .agents/design/icon/merescan-icon.svg.
# Requires resvg (brew install resvg) and Pillow.
icons:
	python3 tool/gen_app_icons.py
