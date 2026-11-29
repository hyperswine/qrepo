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
"$FPR" build editor/main.fpr --embed --with posix.c --with editor/bridge.c \
  --link -Wl,-exported_symbol,_qrepo_editor_run -o "$scratch/libQRepoEditor.dylib"
swiftc -swift-version 6 -parse-as-library -module-cache-path "$scratch/swift-cache" \
  -import-objc-header editor/bridge.h -L "$scratch" -lQRepoEditor \
  -Xlinker -rpath -Xlinker @executable_path/../Frameworks editor/Editor.swift -o "$scratch/QRepoEditor"

app="$output/QRepo Editor.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Frameworks"
install -m 644 editor/Info.plist "$app/Contents/Info.plist"
for executable in qr QRepoEditor; do
  install -m 755 "$scratch/$executable" "$app/Contents/MacOS/$executable"
done
library="$app/Contents/Frameworks/libQRepoEditor.dylib"
install -m 755 "$scratch/libQRepoEditor.dylib" "$library"
rm -f "$app/Contents/MacOS/qrepo-editor-engine"
codesign --force --sign - "$library" >&2
codesign --force --sign - "$app" >&2
printf '%s\n' "$app"
