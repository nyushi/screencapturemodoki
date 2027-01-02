#!/bin/sh
set -eu
cd "$(dirname "$0")"
identity=${CODE_SIGN_IDENTITY:-}
if [ -z "$identity" ] && [ -f .signing-identity ]; then
  identity=$(cat .signing-identity)
fi
if [ -z "$identity" ] || [ "$identity" = "-" ]; then
  echo "Apple Development 証明書の SHA-1 を .signing-identity または CODE_SIGN_IDENTITY に指定してください。" >&2
  exit 1
fi
stage=$(mktemp -d)
bundle="$stage/ScreenCaptureModoki.app"
app="$bundle/Contents"
mkdir -p "$app/MacOS" "$app/Resources"
install -m 644 Resources/AppIcon.icns "$app/Resources/AppIcon.icns"
cat > "$app/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>local.screencapturemodoki</string>
<key>CFBundleName</key><string>ScreenCaptureModoki</string>
<key>CFBundleExecutable</key><string>ScreenCaptureModoki</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleIconFile</key><string>AppIcon.icns</string>
<key>CFBundleVersion</key><string>10</string>
<key>CFBundleShortVersionString</key><string>0.2.8</string>
<key>LSMinimumSystemVersion</key><string>14.0</string>
<key>LSUIElement</key><true/>
</dict></plist>
PLIST
swiftc -target "$(uname -m)-apple-macosx14.0" -O -module-cache-path .cache Stitch.swift Editor.swift AccessibilityPermissionWindow.swift StatusIcon.swift LoginItem.swift CaptureSafety.swift main.swift -o "$app/MacOS/ScreenCaptureModoki"
codesign --force --sign "$identity" "$bundle"
codesign --verify --strict "$bundle"
ditto "$bundle" ScreenCaptureModoki.app
codesign --verify ScreenCaptureModoki.app
