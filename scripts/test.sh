#!/bin/bash
# Runs all tests. They work in throwaway folders and never touch your own files.
# With Xcode or with nothing but the command line tools. Only some of them: scripts/test.sh --filter Backup
set -euo pipefail
cd "$(dirname "$0")/.."
options=()
# The command line tools have what tests need as well, but Swift doesn't look for it there.
tools=$(xcode-select -p)/Library/Developer
if [ -d "$tools/Frameworks/Testing.framework" ]; then
  options=(-Xswiftc -F -Xswiftc "$tools/Frameworks" -Xlinker -F -Xlinker "$tools/Frameworks" -Xlinker -rpath -Xlinker "$tools/Frameworks" -Xlinker -rpath -Xlinker "$tools/usr/lib")
fi
swift test --parallel ${options[@]+"${options[@]}"} "$@"
