# swiftui/example/build.sol -- Build the counter on the reusable SwiftUI host,
# then run its smoke test (macOS only).
#   fpr sol swiftui/example/build.sol [OUTPUT_DIR]      # default build/counter
T = use "../../fprisc-env".

hostSources = ["swiftui/EmbeddedTransport.swift", "swiftui/NativeNode.swift", "swiftui/InlineMarkdownEditor.swift",
  "swiftui/example/Counter.swift"].

swiftc : String -> List String -> String -> Unit.
swiftc output flags exe =
  T.run (["swiftc"] + flags + ["-swift-version", "6", "-parse-as-library", "-module-cache-path", "{output}/swift-cache",
    "-import-objc-header", "swiftui/example/bridge.h", "-L", output, "-lCounter",
    "-Xlinker", "-rpath", "-Xlinker", "@executable_path"] + hostSources + ["-o", "{output}/{exe}"]).

buildCounter : List String -> Unit.
buildCounter argv =
  dir = T.root Unit;
  t = T.toolchain Unit;
  output = T.absDir (case argv of [] -> "{dir}/build/counter" | o :: _ -> o);
  _ = T.fpr t ["build", "swiftui/example/main.fpr", "--embed", "--with", "swiftui/example/bridge.c",
    "--link", "-Wl,-exported_symbol,_counter_run", "--link", "-Wl,-exported_symbol,_counter_restartable",
    "-o", "{output}/libCounter.dylib"];
  _ = swiftc output [] "Counter";
  _ = swiftc output ["-D", "SMOKE"] "CounterSmoke";
  T.run ["{output}/CounterSmoke"].

>! buildCounter (args Unit).
