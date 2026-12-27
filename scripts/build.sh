#!/bin/zsh
# Builds dist/doto.app. With --debug, builds dist/doto-dev.app, which scripts can drive.
set -e
cd "${0:A:h}/.." && source scripts/env.sh
if [[ "$1" == "--debug" ]]; then config=debug name=doto-dev id=app.doto.dev; else config=release name=doto id=app.doto; fi
swift build -c $config 2>&1 | sed $'s/\x1b\\[[0-9;]*m//g' | grep -E -A5 "error:" | grep -v swift-frontend && exit 1
app=dist/$name.app
rm -rf $app
mkdir -p $app/Contents/MacOS $app/Contents/Resources
built="$(swift build -c $config --show-bin-path)"
cp "$built/doto" $app/Contents/MacOS/$name
cp "$built/doto-mcp" $app/Contents/MacOS/
if [[ ! -f Resources/doto.icns ]]; then
  icons=$(mktemp -d)/doto.iconset
  swift scripts/icon.swift $icons && iconutil -c icns $icons -o Resources/doto.icns
fi
cp Resources/doto.icns $app/Contents/Resources/
cat > $app/Contents/Info.plist <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleIdentifier</key><string>$id</string>
  <key>CFBundleName</key><string>$name</string>
  <key>CFBundleExecutable</key><string>$name</string>
  <key>CFBundleIconFile</key><string>doto</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>1.0</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>LSMinimumSystemVersion</key><string>26.0</string>
  <key>LSUIElement</key><true/>
  <key>LSMultipleInstancesProhibited</key><true/>
  <key>NSHighResolutionCapable</key><true/>
</dict></plist>
PLIST
codesign --force --sign - $app 2>&1 | grep -v "replacing existing" || true
echo "Built $app"
