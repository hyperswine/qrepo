#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
app=${1:-"$PWD/build/QRepo Editor.app"}
app=$(cd "$app" && pwd -P)
qr="$app/Contents/MacOS/qr"
frameworks="$app/Contents/Frameworks"

codesign --verify --deep --strict "$app"
otool -L "$app/Contents/MacOS/QRepoEditor" | grep -F '@rpath/libQRepoEditor.dylib'
test ! -e "$app/Contents/MacOS/qrepo-editor-engine"

scratch=$(mktemp -d)
trap 'rm -rf "$scratch"' EXIT
mkdir "$scratch/workspace"
workspace=$(cd "$scratch/workspace" && pwd -P)
swiftc -swift-version 6 -parse-as-library -module-cache-path "$scratch/swift-cache" \
  -import-objc-header editor/bridge.h -L "$frameworks" -lQRepoEditor \
  -Xlinker -rpath -Xlinker "$frameworks" swiftui/EmbeddedTransport.swift editor/Transport.swift swiftui/NativeNode.swift editor/Smoke.swift -o "$scratch/smoke"

"$qr" --root "$workspace" init
printf '%s\n' '# Initial file' > "$workspace/notes.md"
"$scratch/smoke" "$qr" "$workspace" save
"$qr" --root "$workspace" show HEAD notes.md > "$scratch/checkpoint"
cmp "$scratch/checkpoint" "$workspace/notes.md"
"$scratch/smoke" "$qr" "$workspace" draft
"$scratch/smoke" "$qr" "$workspace" recover
"$qr" --root "$workspace" show HEAD notes.md > "$scratch/rechecked"
cmp "$scratch/checkpoint" "$scratch/rechecked"
test -z "$(find "$workspace/.qrepo" -maxdepth 1 -name 'editor-draft-*.json' -print)"
printf '%s\n' 'Checkpoint bytes and draft cleanup: PASS'

"$scratch/smoke" "$qr" "$workspace" restart

QR="$qr" python3 editor/test_sync.py "$scratch/smoke" "$scratch"
QR="$qr" python3 tests/workspace_api.py "$scratch/smoke"
