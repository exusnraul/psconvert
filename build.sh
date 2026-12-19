#!/bin/zsh
set -euo pipefail

cd "${0:A:h}"
app='dist/PS Convert.app'
mkdir -p .build/module-cache "$app/Contents/MacOS" "$app/Contents/Resources"
export CLANG_MODULE_CACHE_PATH="$PWD/.build/module-cache"
export SWIFT_MODULE_CACHE_PATH="$PWD/.build/module-cache"

swiftc -O -swift-version 5 Sources/Core/*.swift Sources/App/*.swift -o "$app/Contents/MacOS/PS Convert"

# App icon: re-render only when the drawing code changes.
if [[ ! -f .build/AppIcon.icns || Tools/MakeIcon.swift -nt .build/AppIcon.icns ]]; then
  swiftc -O Tools/MakeIcon.swift -o .build/make-icon
  rm -rf .build/AppIcon.iconset
  .build/make-icon .build/AppIcon.iconset >/dev/null
  iconutil -c icns .build/AppIcon.iconset -o .build/AppIcon.icns
fi
cp .build/AppIcon.icns "$app/Contents/Resources/AppIcon.icns"

cat > "$app/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleName</key><string>PS Convert</string>
  <key>CFBundleDisplayName</key><string>PS Convert</string>
  <key>CFBundleIdentifier</key><string>local.psconvert</string>
  <key>CFBundleExecutable</key><string>PS Convert</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>2.0</string>
  <key>CFBundleVersion</key><string>2</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>LSMinimumSystemVersion</key><string>13.0</string>
  <key>LSApplicationCategoryType</key><string>public.app-category.video</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>CFBundleDocumentTypes</key>
  <array><dict>
    <key>CFBundleTypeName</key><string>Video</string>
    <key>CFBundleTypeRole</key><string>Viewer</string>
    <key>LSHandlerRank</key><string>Alternate</string>
    <key>LSItemContentTypes</key>
    <array><string>org.webmproject.webm</string><string>public.movie</string><string>public.mpeg-4</string></array>
  </dict></array>
</dict></plist>
PLIST

codesign --force --deep --sign - "$app"
print "Built: $PWD/$app"
