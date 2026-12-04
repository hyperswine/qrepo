# editor/build.sol -- Build and ad-hoc sign "QRepo Editor.app" (macOS only).
#   fpr sol editor/build.sol [OUTPUT_DIR]      # default build/; prints the app path
T = use "../fprisc-env".

swiftSources = ["swiftui/EmbeddedTransport.swift", "editor/Transport.swift", "swiftui/NativeNode.swift",
  "swiftui/InlineMarkdownEditor.swift", "editor/Editor.swift"].

buildApp : List String -> Unit.
buildApp argv =
  dir = T.root Unit;
  _ = if T.isDarwin Unit then Unit else T.fail "The SwiftUI editor requires macOS.";
  t = T.toolchain Unit;
  output = T.absDir (case argv of [] -> "{dir}/build" | o :: _ -> o);
  scratch = T.scratchDir "{output}/editor-build.XXXXXX";
  _ = T.fpr t ["build", "qr.fpr", "--system=posix", "--harts", "2", "--with", "posix.c", "-o", "{scratch}/qr"];
  _ = T.fpr t ["build", "editor/main.fpr", "--embed", "--with", "posix.c", "--with", "editor/bridge.c",
    "--link", "-Wl,-exported_symbol,_qrepo_editor_run", "--link", "-Wl,-exported_symbol,_qrepo_editor_restartable",
    "-o", "{scratch}/libQRepoEditor.dylib"];
  _ = T.run (["swiftc", "-swift-version", "6", "-parse-as-library", "-module-cache-path", "{scratch}/swift-cache",
    "-import-objc-header", "editor/bridge.h", "-L", scratch, "-lQRepoEditor",
    "-Xlinker", "-rpath", "-Xlinker", "@executable_path/../Frameworks"] + swiftSources + ["-o", "{scratch}/QRepoEditor"]);
  app = "{output}/QRepo Editor.app";
  _ = T.run ["mkdir", "-p", "{app}/Contents/MacOS", "{app}/Contents/Frameworks", "{app}/Contents/Resources"];
  _ = T.run ["install", "-m", "644", "editor/Info.plist", "{app}/Contents/Info.plist"];
  _ = T.run ["install", "-m", "644", "editor/AppIcon.icns", "{app}/Contents/Resources/AppIcon.icns"];
  _ = T.run ["install", "-m", "755", "{scratch}/qr", "{app}/Contents/MacOS/qr"];
  _ = T.run ["install", "-m", "755", "{scratch}/QRepoEditor", "{app}/Contents/MacOS/QRepoEditor"];
  library = "{app}/Contents/Frameworks/libQRepoEditor.dylib";
  _ = T.run ["install", "-m", "755", "{scratch}/libQRepoEditor.dylib", library];
  _ = T.run ["rm", "-f", "{app}/Contents/MacOS/qrepo-editor-engine"];
  _ = T.run ["codesign", "--force", "--sign", "-", library];
  _ = T.run ["codesign", "--force", "--sign", "-", app];
  # Mark the bundle as updated after replacing its resources.
  _ = T.run ["touch", app];
  _ = T.run ["rm", "-rf", scratch];
  print app.

>! buildApp (args Unit).
