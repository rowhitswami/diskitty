#!/bin/bash
# Photographs the panel with made-up data, to see what a change looks like. Needs macOS 26 for the glass.
#   scripts/pictures.sh            every page in English, into dist/pictures
#   scripts/pictures.sh de ja      the same in other languages
#   scripts/pictures.sh --website  the pictures of the website, in all languages. Needs cwebp: brew install webp
set -euo pipefail
cd "$(dirname "$0")/.."
work=.build/pictures; mkdir -p $work
options=(-swift-version 5 -parse-as-library -target "$(uname -m)-apple-macosx14.0")
swiftc "${options[@]}" -emit-library -static -emit-module -emit-module-path $work/AppCore.swiftmodule -module-name AppCore Sources/AppCore/*.swift -o $work/libAppCore.a
# Without the parts that look at the real Mac. What they would say is made up in scripts/pictures.
panel=$(ls Sources/MenuApp/*.swift | grep -v -E '/(main|App|Engine|Watcher|MenuBar)\.swift')
swiftc "${options[@]}" -I $work -L $work -lAppCore $panel scripts/pictures/*.swift -o $work/pictures
/usr/bin/python3 scripts/compile-texts.py Texts/Localizable.xcstrings $work

region() { case $1 in en) echo US;; ja) echo JP;; ko) echo KR;; zh-Hans) echo CN;; pt-BR) echo BR;; *) echo "$1" | tr '[:lower:]' '[:upper:]';; esac; }
photograph() { mkdir -p "$2"; $work/pictures "$2" "$PWD" "$3" -AppleLanguages "($1)" -AppleLocale "${1%%-*}_$(region "$1")"; }

if [ "${1:-}" = "--website" ]; then
  for language in en $(node -p 'require("./Texts/languages.json").join(" ")'); do
    folder=website/public/img; [ "$language" = en ] || folder=$folder/$language
    { photograph "$language" "$work/$language" website
      mkdir -p "$folder"
      for picture in "$work/$language"/*.png; do cwebp -quiet -q 82 -m 6 -alpha_q 100 "$picture" -o "$folder/$(basename "$picture" .png).webp"; done
      echo "$folder"; } &
  done
else
  [ $# -eq 0 ] && set -- en
  for language in "$@"; do { photograph "$language" "dist/pictures/$language" all; echo "dist/pictures/$language"; } & done
fi
wait
