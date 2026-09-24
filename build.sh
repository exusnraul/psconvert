#!/bin/zsh
set -euo pipefail

cd "${0:A:h}"
mkdir -p .build/module-cache 'dist/PS Convert.app/Contents/MacOS' 'dist/PS Convert.app/Contents/Resources'
export CLANG_MODULE_CACHE_PATH="$PWD/.build/module-cache"
export SWIFT_MODULE_CACHE_PATH="$PWD/.build/module-cache"

swiftc -O -swift-version 5 Sources/ConverterCore.swift Sources/ConverterApp.swift \
  -o 'dist/PS Convert.app/Contents/MacOS/PS Convert'

cat > 'dist/PS Convert.app/Contents/Info.plist' <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleName</key><string>PS Convert</string>
  <key>CFBundleDisplayName</key><string>PS Convert</string>
  <key>CFBundleIdentifier</key><string>local.psconvert</string>
  <key>CFBundleExecutable</key><string>PS Convert</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>1.0</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>LSMinimumSystemVersion</key><string>13.0</string>
  <key>NSHighResolutionCapable</key><true/>
</dict></plist>
PLIST

codesign --force --deep --sign - 'dist/PS Convert.app'
print "Built: $PWD/dist/PS Convert.app"
