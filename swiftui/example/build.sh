#!/bin/sh
set -eu
cd "$(dirname "$0")/../.."
. ./fprisc-env.sh
output=${1:-"$PWD/build/counter"}
mkdir -p "$output"
output=$(cd "$output" && pwd -P)

"$FPR" build swiftui/example/main.fpr --embed --with swiftui/example/bridge.c \
  --link -Wl,-exported_symbol,_counter_run --link -Wl,-exported_symbol,_counter_restartable -o "$output/libCounter.dylib"
swiftc -swift-version 6 -parse-as-library -module-cache-path "$output/swift-cache" \
  -import-objc-header swiftui/example/bridge.h -L "$output" -lCounter \
  -Xlinker -rpath -Xlinker @executable_path \
  swiftui/EmbeddedTransport.swift swiftui/NativeNode.swift swiftui/example/Counter.swift -o "$output/Counter"
swiftc -D SMOKE -swift-version 6 -parse-as-library -module-cache-path "$output/swift-cache" \
  -import-objc-header swiftui/example/bridge.h -L "$output" -lCounter \
  -Xlinker -rpath -Xlinker @executable_path \
  swiftui/EmbeddedTransport.swift swiftui/NativeNode.swift swiftui/example/Counter.swift -o "$output/CounterSmoke"
"$output/CounterSmoke"
