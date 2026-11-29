#!/bin/sh
set -eu

cd "$(dirname "$0")/.."
if [ "$(uname -s)" != Darwin ]; then
  printf '%s\n' "The SwiftUI editor requires macOS." >&2
  exit 1
fi
if [ -z "${FPR:-}" ]; then
  if [ -x ../fprisc/fpr ]; then FPR=../fprisc/fpr
  elif [ -x deps/fprisc/fpr ]; then FPR=deps/fprisc/fpr
  else FPR=fpr; fi
fi

output=${1:-"$PWD/build"}
mkdir -p "$output"
output=$(cd "$output" && pwd)
scratch=$(mktemp -d "$output/editor-build.XXXXXX")
trap 'rm -rf "$scratch"' EXIT

"$FPR" build qr.fpr --system=posix --harts 2 --with posix.c -o "$scratch/qr"
"$FPR" build editor/main.fpr --system=posix --harts 1 --with posix.c -o "$scratch/qrepo-editor-engine"
swiftc -swift-version 6 -parse-as-library editor/Editor.swift -o "$scratch/QRepoEditor"

app="$output/QRepo Editor.app"
mkdir -p "$app/Contents/MacOS"
install -m 644 editor/Info.plist "$app/Contents/Info.plist"
for executable in qr qrepo-editor-engine QRepoEditor; do
  install -m 755 "$scratch/$executable" "$app/Contents/MacOS/$executable"
done
codesign --force --sign - "$app" >&2
printf '%s\n' "$app"
