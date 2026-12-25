# editor/test.sol -- Verify a built "QRepo Editor.app": its signature and
# linkage, then checkpoint, draft, restart and sync flows through the linked
# engine, the editor sync smoke test and the direct workspace tests.
#   fpr sol editor/test.sol [APP]      # default "build/QRepo Editor.app"
T = use "../fprisc-env".

smokeSources = ["swiftui/EmbeddedTransport.swift", "editor/Transport.swift", "swiftui/NativeNode.swift",
  "swiftui/InlineMarkdownEditor.swift", "editor/Smoke.swift"].

same : String -> String -> String -> Unit.
same what a b = if a == b then Unit else T.fail "{what}: the checkpoint and the file differ".

shown : String -> String -> String -> String.
shown qr workspace name = T.captureRaw [qr, "--root", workspace, "show", "HEAD", name].

testApp : List String -> Unit.
testApp argv =
  dir = T.root Unit;
  app = T.capture ["sh", "-c", "cd \"$1\" && pwd -P", "app", case argv of [] -> "{dir}/build/QRepo Editor.app" | a :: _ -> a];
  qr = "{app}/Contents/MacOS/qr";
  frameworks = "{app}/Contents/Frameworks";
  _ = T.run ["codesign", "--verify", "--deep", "--strict", app];
  links = T.capture ["otool", "-L", "{app}/Contents/MacOS/QRepoEditor"];
  _ = if String.contains "@rpath/libQRepoEditor.dylib" links then print "linked: @rpath/libQRepoEditor.dylib"
      else T.fail "QRepoEditor does not link @rpath/libQRepoEditor.dylib";
  _ = if T.succeeds ["test", "-e", "{app}/Contents/MacOS/qrepo-editor-engine"] then T.fail "the app still carries qrepo-editor-engine" else Unit;
  scratch = T.scratchDir "/tmp/qrepo-editor-test.XXXXXX";
  workspace = T.absDir "{scratch}/workspace";
  smoke = "{scratch}/smoke";
  _ = T.run (["swiftc", "-swift-version", "6", "-parse-as-library", "-module-cache-path", "{scratch}/swift-cache",
    "-import-objc-header", "editor/bridge.h", "-L", frameworks, "-lQRepoEditor",
    "-Xlinker", "-rpath", "-Xlinker", frameworks] + smokeSources + ["-o", smoke]);
  _ = T.run [smoke, "markdown-formatting"];
  _ = T.run [qr, "--root", workspace, "init"];
  _ = writeNow "{workspace}/notes.txt" "Plain text file\n";
  _ = T.run [smoke, qr, workspace, "plain-text"];
  _ = same "plain-text checkpoint" (shown qr workspace "notes.txt") (readNow "{workspace}/notes.txt");
  _ = writeNow "{workspace}/notes.md" "# Initial file\n";
  _ = T.run [smoke, qr, workspace, "save"];
  checkpoint = shown qr workspace "notes.md";
  _ = same "saved checkpoint" checkpoint (readNow "{workspace}/notes.md");
  _ = T.run [smoke, qr, workspace, "draft"];
  _ = T.run [smoke, qr, workspace, "recover"];
  _ = same "recovered checkpoint" checkpoint (shown qr workspace "notes.md");
  drafts = T.capture ["find", "{workspace}/.qrepo", "-maxdepth", "1", "-name", "editor-draft-*.json", "-print"];
  _ = if drafts == "" then print "Checkpoint bytes and draft cleanup: PASS" else T.fail "drafts left behind: {drafts}";
  _ = T.run [smoke, qr, workspace, "restart"];
  columns = T.absDir "{scratch}/columns";
  _ = T.run [qr, "--root", columns, "init"];
  _ = T.run [smoke, qr, columns, "columns"];
  changes = T.absDir "{scratch}/changes";
  _ = T.run [qr, "--root", changes, "init"];
  _ = writeNow "{changes}/notes.md" "hello 📝\nold\nkeep\ngone\n";
  _ = writeNow "{changes}/removed.txt" "remove me";
  _ = T.run [qr, "--root", changes, "commit", "base"];
  _ = writeNow "{changes}/other.txt" "added";
  _ = T.run ["rm", "{changes}/removed.txt"];
  _ = T.run [smoke, qr, changes, "changes"];
  sol = T.envOr "SOL" "fpr";
  _ = T.runWith [("QR", qr)] [sol, "sol", "editor/test_sync.sol", smoke, scratch];
  _ = T.runWith [("QR", qr)] [sol, "sol", "tests/workspace_api.sol", smoke];
  T.run ["rm", "-rf", scratch].

>! testApp (args Unit).
