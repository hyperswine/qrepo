#!/bin/sh
set -eu

cd "$(dirname "$0")/.."
if [ "$(uname -s)" != Darwin ]; then
  printf '%s\n' "The SwiftUI editor requires macOS." >&2
  exit 1
fi
. ./fprisc-env.sh

output=${1:-"$PWD/build"}
mkdir -p "$output"
output=$(cd "$output" && pwd)
scratch=$(mktemp -d "$output/editor-build.XXXXXX")
trap 'rm -rf "$scratch"' EXIT

"$FPR" build qr.fpr --system=posix --harts 2 --with posix.c -o "$scratch/qr"
"$FPR" build editor/main.fpr --embed --with posix.c --with editor/bridge.c \
  --link -Wl,-exported_symbol,_qrepo_editor_run --link -Wl,-exported_symbol,_qrepo_editor_restartable -o "$scratch/libQRepoEditor.dylib"
swiftc -swift-version 6 -parse-as-library -module-cache-path "$scratch/swift-cache" \
  -import-objc-header editor/bridge.h -L "$scratch" -lQRepoEditor \
  -Xlinker -rpath -Xlinker @executable_path/../Frameworks swiftui/EmbeddedTransport.swift editor/Transport.swift swiftui/NativeNode.swift editor/Editor.swift -o "$scratch/QRepoEditor"

app="$output/QRepo Editor.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Frameworks" "$app/Contents/Resources"
install -m 644 editor/Info.plist "$app/Contents/Info.plist"
install -m 644 editor/AppIcon.icns "$app/Contents/Resources/AppIcon.icns"
for executable in qr QRepoEditor; do
  install -m 755 "$scratch/$executable" "$app/Contents/MacOS/$executable"
done
library="$app/Contents/Frameworks/libQRepoEditor.dylib"
install -m 755 "$scratch/libQRepoEditor.dylib" "$library"
rm -f "$app/Contents/MacOS/qrepo-editor-engine"
codesign --force --sign - "$library" >&2
codesign --force --sign - "$app" >&2
printf '%s\n' "$app"
