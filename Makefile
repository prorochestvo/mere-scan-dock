.PHONY: verify

# Gate: runs without a printer and without signing credentials.
verify:
	flutter pub get
	dart format --output=none --set-exit-if-changed .
	flutter analyze
	flutter test
