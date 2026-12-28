#!/bin/bash
# Makes a disk image people can download: builds, signs, has Apple check it, and writes the recipe for Homebrew.
# Needs two things once, both from the Apple Developer account:
#   a "Developer ID Application" certificate in the keychain, and
#   xcrun notarytool store-credentials diskitty --key AuthKey.p8 --key-id … --issuer …
# With --test it makes everything except the check by Apple, for trying it out on this Mac.
set -euo pipefail
cd "$(dirname "$0")/.."
name=$(sed -nE 's/.*static let name = "(.*)"/\1/p' Sources/AppCore/Product.swift)
test=no; [ "${1:-}" = "--test" ] && test=yes
identity=$(security find-identity -v -p codesigning | sed -nE 's/.*"(Developer ID Application[^"]*)".*/\1/p' | head -1)
if [ $test = no ] && [ -z "$identity" ]; then
  echo "There is no Developer ID Application certificate in the keychain. Without it, macOS refuses to open the app on other Macs." >&2; exit 1
fi

node scripts/texts.mjs
scripts/build.sh
app="dist/$name.app"; image="dist/$name.dmg"
version=$(plutil -extract CFBundleShortVersionString raw "$app/Contents/Info.plist")

# Everything that must be true of the app, no matter how it was built.
[ "$(lipo -archs "$app/Contents/MacOS/$name")" = "x86_64 arm64" ] || { echo "It has to run on both kinds of Mac"; exit 1; }
for language in en $(node -p 'require("./Texts/languages.json").join(" ")'); do
  [ -f "$app/Contents/Resources/$language.lproj/InfoPlist.strings" ] || { echo "No texts for $language"; exit 1; }
done

folder=$(mktemp -d); trap 'rm -rf "$folder"' EXIT
ditto "$app" "$folder/$name.app"
ln -s /Applications "$folder/Applications"
rm -f "$image"
hdiutil create -quiet -volname "$name" -srcfolder "$folder" -fs APFS -format ULMO "$image"
[ -n "$identity" ] && codesign --sign "$identity" --timestamp "$image"

if [ $test = no ]; then
  xcrun notarytool submit "$image" --keychain-profile diskitty --wait
  xcrun stapler staple "$image"
  spctl --assess --type open --context context:primary-signature --verbose "$image"
fi

sum=$(shasum -a 256 "$image" | cut -d' ' -f1)
site=$(node -p 'require("./website/site.config.json").siteUrl'); source=$(node -p 'require("./website/site.config.json").source')
cat > "dist/$(echo "$name" | tr '[:upper:]' '[:lower:]').rb" <<R
cask "$(echo "$name" | tr '[:upper:]' '[:lower:]')" do
  version "$version"
  sha256 "$sum"

  url "$source/releases/download/v#{version}/$name.dmg"
  name "$name"
  desc "Shows what AI coding agents do and use, and keeps projects safe"
  homepage "$site/"

  depends_on macos: ">= :sonoma"

  app "$name.app"

  uninstall quit: "$(sed -nE 's/.*static let id = "(.*)"/\1/p' Sources/AppCore/Product.swift)"

  zap trash: [
    "~/Library/Application Support/$name",
    "~/Library/Preferences/$(sed -nE 's/.*static let id = "(.*)"/\1/p' Sources/AppCore/Product.swift).plist",
  ]
end
R
echo "$image, version $version, $(du -h "$image" | cut -f1 | tr -d ' ')"
