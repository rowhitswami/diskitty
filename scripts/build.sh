#!/bin/bash
# Builds the app into dist/ and signs it, for Intel and Apple silicon.
# With --install, it's only built for this Mac, put into ~/Applications and opened.
# Needs Apple's command line tools, version 26 or later. All of Xcode works too, but isn't needed.
set -euo pipefail
cd "$(dirname "$0")/.."

tools=$(xcrun --sdk macosx --show-sdk-version 2>/dev/null || echo 0)
if [ "${tools%%.*}" -lt 26 ]; then
  echo "This needs Apple's command line tools, version 26 or later. This Mac has ${tools/#0/none}." >&2
  echo "Get them with: xcode-select --install" >&2
  echo "If you have older ones, look in System Settings, General, Software Update." >&2
  exit 1
fi

# The name lives in one place, and that isn't here.
value() { sed -nE "s/.*static let $1 = \"(.*)\"/\1/p" Sources/AppCore/Product.swift; }
name=$(value name); id=$(value id); type=$(value fileType)
version=1.0
app="$PWD/dist/$name.app"

chips="arm64 x86_64"
[ "${1:-}" = "--install" ] && chips=$(uname -m)
parts=()
for chip in $chips; do
  options=(-c release --product MenuApp --triple "$chip-apple-macosx14.0" --scratch-path ".build/$chip")
  swift build "${options[@]}"
  parts+=("$(swift build "${options[@]}" --show-bin-path)/MenuApp")
done
rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
lipo -create "${parts[@]}" -output "$app/Contents/MacOS/$name"
# Names of functions are only needed to find mistakes, and make up a good part of the file.
strip -x "$app/Contents/MacOS/$name"
# Only Xcode can make the icon that changes with the look of macOS. Without it, the app gets a finished picture of it.
layered=
if xcrun --find actool > /dev/null 2>&1; then
  # Needs whole paths: it looks for short ones in whatever folder it was first used from.
  icon=$(xcrun actool "$PWD/scripts/AppIcon.icon" --compile "$app/Contents/Resources" --platform macosx --minimum-deployment-target 14.0 \
    --app-icon AppIcon --output-partial-info-plist "$PWD/dist/icon.plist") || { echo "$icon"; exit 1; }
  layered="<key>CFBundleIconName</key><string>AppIcon</string>"
else
  cp scripts/AppIcon.icns "$app/Contents/Resources/"
fi

# The texts, in a folder for each language. InfoPlist holds the words macOS uses when it asks for a permission.
sed "s/{{name}}/$name/g" Texts/InfoPlist.xcstrings > dist/InfoPlist.xcstrings
for texts in Texts/Localizable.xcstrings dist/InfoPlist.xcstrings; do
  /usr/bin/python3 scripts/compile-texts.py "$texts" "$app/Contents/Resources"
done
asks() { echo "<key>$1</key><string>$(plutil -extract "strings.$1.localizations.en.stringUnit.value" raw dist/InfoPlist.xcstrings)</string>"; }

cat > "$app/Contents/Info.plist" <<P
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleDevelopmentRegion</key><string>en</string>
  <key>CFBundleIdentifier</key><string>$id</string>
  <key>CFBundleName</key><string>$name</string>
  <key>CFBundleDisplayName</key><string>$name</string>
  <key>CFBundleExecutable</key><string>$name</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  $layered
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>$version</string>
  <key>CFBundleVersion</key><string>$(date +%y%m%d.%H%M)</string>
  <key>LSApplicationCategoryType</key><string>public.app-category.utilities</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>LSUIElement</key><true/>
  $(asks NSDocumentsFolderUsageDescription)
  $(asks NSDesktopFolderUsageDescription)
  $(asks NSRemovableVolumesUsageDescription)
  $(asks NSNetworkVolumesUsageDescription)
  $(asks NSFileProviderDomainUsageDescription)
  $(asks NSAppleEventsUsageDescription)
  <key>UTExportedTypeDeclarations</key><array><dict>
    <key>UTTypeIdentifier</key><string>$id.backup</string>
    <key>UTTypeDescription</key><string>$name backup</string>
    <key>UTTypeConformsTo</key><array><string>public.data</string></array>
    <key>UTTypeTagSpecification</key><dict><key>public.filename-extension</key><array><string>$type</string></array></dict>
  </dict></array>
  <key>CFBundleDocumentTypes</key><array><dict>
    <key>CFBundleTypeName</key><string>$name backup</string>
    <key>CFBundleTypeRole</key><string>Viewer</string>
    <key>LSHandlerRank</key><string>Owner</string>
    <key>LSItemContentTypes</key><array><string>$id.backup</string></array>
  </dict></array>
</dict></plist>
P
plutil -lint -s "$app/Contents/Info.plist"

# A certificate from Apple if there is one, best the kind for giving apps to others. Without one, macOS asks for every permission again after each build.
identity=$(security find-identity -v -p codesigning | sed -nE 's/.*"((Developer ID Application|Apple Development)[^"]*)".*/\1/p' | sort | tail -1)
codesign --force --options runtime --entitlements scripts/App.entitlements --sign "${identity:--}" "$app"
codesign --verify --strict "$app"
echo "$app $version, signed by ${identity:-nobody}"

if [ "${1:-}" = "--install" ]; then
  pkill -x "$name" && sleep 1 || true
  mkdir -p ~/Applications
  rm -rf ~/Applications/"$name.app"
  # Moved, not copied: with two of them, macOS may open a backup with the wrong one.
  mv "$app" ~/Applications/
  open ~/Applications/"$name.app"
fi
