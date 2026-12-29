profile sol, effects.

# editor/test_sync.sol -- Smoke-test the linked QRepo editor against a
# disposable loopback QRepo server (ported from the former test_sync.py).
#
# Usage:
#   QR=/path/to/qr fpr sol editor/test_sync.sol SMOKE_BIN SCRATCH_DIR

H = use "../tests/harness".
J = use "std/jsondoc".

coeffect SmokeBin : String.

# All helper contracts below are inferred automatically (Proposal A).
runCmd argv =
  case perform H.Process.run (ProcessSpec argv "" [] "" 0) of
    Ok (ProcessResult 0 out _) -> out
  | Ok (ProcessResult code out err) -> error "command {argv} exited {code}: {out}{err}"
  | Err msg -> error "command {argv}: {msg}".

editor workspace phase =
  runCmd [get SmokeBin, get H.QrBin, workspace, phase] >>
  Unit.

mkdirAll dir =
  runCmd ["mkdir", "-p", dir] >>
  Unit.

rmFile path =
  runCmd ["rm", "-f", path] >>
  Unit.

rmDrafts workspace =
  runCmd ["/bin/sh", "-c", "rm -f '{workspace}/.qrepo'/editor-draft-*.json"] >>
  Unit.

fileExists path =
  case perform H.Process.run (ProcessSpec ["test", "-e", path] "" [] "" 0) of
    Ok (ProcessResult 0 _ _) -> True
  | _ -> False.

trimmedHead workspace =
  if fileExists "{workspace}/.qrepo/HEAD" then String.trim (H.head workspace) else "".

jsonGet k j = case J.get k j of Ok v -> v | Err _ -> J.JNull.
jsonStr k j = case jsonGet k j of J.JStr s -> s | _ -> "".
jsonBool k j = case jsonGet k j of J.JBool b -> b | _ -> False.
jsonArr k j = case jsonGet k j of J.JArr xs -> xs | _ -> [].

parseJson label raw =
  case J.parse raw of
    Ok doc -> doc
  | Err why -> error "invalid JSON from {label}: {why}".

# Choose an unused ephemeral loopback port without relying on Python.
findFree : (remaining : Int | remaining >= 0 and measure remaining) -> Int -> Int | effect H.Process.
findFree remaining port =
  if remaining <= 0 then error "could not find a free loopback port"
  else
    case perform H.Process.run (ProcessSpec ["nc", "-z", "127.0.0.1", str port] "" [] "" 0) of
      Ok (ProcessResult 0 _ _) -> findFree (remaining - 1) (port + 1)
    | _ -> port.

pickPort u =
  base = 22000 + ((Sys.mtime Unit / 10) % 30000);
  findFree 40 base.

conflictPaths = ["both.md", "manual.md", "local-choice.md"].

expectedAfterMerge =
  [ ("notes.md", "# Remote divergent edit\n")
  , ("both.md", "Incoming line\nLocal line\n")
  , ("local-choice.md", "Local line\n")
  , ("manual.md", "# Hand-edited resolution\n")
  , ("incoming-only.md", "Independent peer change\n")
  ].

stageOffline offline =
  stage "Offline & Unconfigured" {
    _ = H.qrOk offline ["init"];
    writeNow "{offline}/notes.md" "# Unconfigured workspace\n";
    editor offline "sync-unconfigured";
    editor offline "auto-no-remote";
    H.assertTrue (trimmedHead offline == "") "Sync must not auto-checkpoint without a remote"
  }.

stageAutoHolds server dirty automatic seed =
  stage "Auto Sync Holds & Dirty" {
    editor dirty "sync-dirty";
    H.assertTrue (H.head server == seed and H.head dirty == seed) "sync-dirty changed HEAD";
    H.assertTrue (readNow "{dirty}/notes.md" == readNow "{server}/notes.md") "sync-dirty changed notes.md";

    editor automatic "auto-off";
    editor automatic "auto-dirty";
    H.assertTrue (H.head automatic == seed and H.head server == seed) "auto-dirty changed HEAD";
    # The dirty smoke leaves a recovery draft. Remove it to isolate the hold test.
    rmDrafts automatic;
    heldPath = "{automatic}/both.md";
    backup = readNow heldPath;
    rmFile heldPath;
    editor automatic "auto-held";
    H.assertTrue (H.head automatic == seed and H.head server == seed) "auto-held changed HEAD";
    writeNow heldPath backup
  }.

stageSyncPush server client seed =
  stage "Sync Review & Push" {
    writeNow "{client}/outgoing.md" "Already checkpointed\n";
    _ = H.qrOk client ["commit", "Outgoing local checkpoint"];
    localTip = H.head client;
    externalPath = "{client}/external.md";
    writeNow externalPath "Before review\n";
    plan = parseJson "sync-plan" (H.qrOk client ["sync-plan", "--json"]);
    H.assertTrue (jsonBool "remoteKnown" plan) "sync-plan remoteKnown";
    H.assertTrue (jsonStr "remoteHead" plan == String.trim seed) "sync-plan remoteHead";
    outgoingIds = List.map (fn c -> jsonStr "id" c) (jsonArr "outgoing" plan);
    H.assertTrue (outgoingIds == [String.trim localTip]) "sync-plan outgoing";
    changes = jsonArr "changes" (jsonGet "status" plan);
    H.assertTrue (List.len changes >= 1 and jsonStr "path" (changes ! 0) == "external.md") "sync-plan changes";

    writeNow externalPath "After review!\n";
    staleReview = H.qrFail client ["sync", "--json", "--require-remote", "--expect-plan", jsonStr "token" plan];
    H.assertTrue (String.contains "workspace changed since the sync preview" staleReview) "stale plan refusal";
    H.assertTrue (H.head client == localTip and H.head server == seed) "stale plan mutated HEAD";

    editor client "sync-push";
    H.assertTrue (H.head client == H.head server and H.head client != seed) "sync-push HEAD";
    H.assertTrue (H.qrOk server ["show", "HEAD", "notes.md"] == readNow "{client}/notes.md") "sync-push notes.md";
    H.assertTrue (H.qrOk server ["show", "HEAD", "external.md"] == readNow externalPath) "sync-push external.md"
  }.

stagePeerPull server client peer automatic url =
  stage "Peer Pull & Auto Pull" {
    _ = H.qrOk peer ["clone", url];
    writeNow "{peer}/notes.md" "# Incoming from a peer\n";
    _ = H.qrOk peer ["commit", "peer edit"] >>
        H.qrOk peer ["push"];
    editor automatic "auto-pull";
    editor client "sync-pull";
    H.assertTrue (H.head client == H.head server and H.head server == H.head peer) "pull HEADs match";
    H.assertTrue (readNow "{client}/notes.md" == readNow "{peer}/notes.md") "pull notes.md match"
  }.

verifyMergedFile server client peer item =
  (path, content) = item;
  H.assertTrue (readNow "{client}/{path}" == content) "client {path} mismatch" >>
  H.assertTrue (readNow "{peer}/{path}" == content) "peer {path} mismatch" >>
  H.assertTrue (H.qrOk server ["show", "HEAD", path] == content) "server HEAD {path} mismatch".

stageConflicts server client peer automatic seed =
  stage "Divergent Conflicts & Resolution" {
    writeNow "{client}/notes.md" "# Local divergent edit\n";
    List.each (fn path -> writeNow "{client}/{path}" "Local line\n") conflictPaths;
    _ = H.qrOk client ["commit", "client diverges"];
    writeNow "{peer}/notes.md" "# Remote divergent edit\n";
    List.each (fn path -> writeNow "{peer}/{path}" "Incoming line\n") conflictPaths;
    writeNow "{peer}/incoming-only.md" "Independent peer change\n";
    _ = H.qrOk peer ["commit", "peer diverges"] >>
        H.qrOk peer ["push"];
    previous = H.head client;
    editor client "sync-conflict";
    H.assertTrue (H.head client == previous and H.head server == H.head peer) "sync-conflict HEAD";
    H.assertTrue (fileExists "{client}/.qrepo/conflicts.json") "conflicts.json exists";
    H.assertTrue (readNow "{client}/notes.md" == "# Local divergent edit\n") "sync-conflict kept local";

    editor client "auto-conflict";
    H.assertTrue (H.head client == previous and fileExists "{client}/.qrepo/conflicts.json") "auto-conflict paused";

    incoming = H.head peer;
    refused = H.qrFail client ["resolve", "notes.md", "theirs", "--expect", String.trim previous, String.trim seed];
    H.assertTrue (String.contains "merge conflict changed" refused) "stale resolve refused";
    H.assertTrue (H.head client == previous) "stale resolve HEAD unchanged";
    H.assertTrue (readNow "{client}/notes.md" == "# Local divergent edit\n") "stale resolve file unchanged";

    editor client "sync-resolve";
    H.assertTrue (not (fileExists "{client}/.qrepo/conflicts.json")) "conflicts.json cleared";
    H.assertTrue (H.head client == H.head server and H.head server != incoming) "sync-resolve pushed merge";
    histDoc = parseJson "history" (H.qrOk client ["history", "--page", "", ""]);
    entries = jsonArr "entries" histDoc;
    mergeParents = List.map (fn p -> case p of J.JStr s -> s | _ -> "") (jsonArr "parents" (entries ! 0));
    H.assertTrue (mergeParents == [String.trim previous, String.trim incoming]) "merge parents";

    editor peer "sync-converge";
    H.assertTrue (H.head client == H.head server and H.head server == H.head peer) "converged HEADs";
    List.each (verifyMergedFile server client peer) expectedAfterMerge;

    _ = H.qrOk automatic ["pull"];
    editor automatic "auto-push";
    H.assertTrue (H.head automatic == H.head server) "auto-push HEAD";
    H.assertTrue (H.qrOk server ["show", "HEAD", "notes.md"] == readNow "{automatic}/notes.md") "auto-push notes.md";

    stale = H.qrFail client ["commit-merge", "stale retry", "--expect", String.trim previous, String.trim incoming];
    H.assertTrue (String.contains "recorded merge conflict is gone" stale) "stale commit-merge refused"
  }.

runSuite scratch =
  server = "{scratch}/server";
  client = "{scratch}/client";
  peer = "{scratch}/peer";
  dirty = "{scratch}/dirty";
  offline = "{scratch}/offline";
  automatic = "{scratch}/automatic";
  List.each mkdirAll [server, client, peer, dirty, offline, automatic];
  stageOffline offline;

  _ = H.qrOk server ["init"];
  writeNow "{server}/notes.md" "# Initial server note\n";
  List.each (fn path -> writeNow "{server}/{path}" "Original\n") conflictPaths;
  _ = H.qrOk server ["commit", "seed"];
  port = pickPort Unit;

  _ = case with managed (H.qrServer server port) as H.Server in {
    srv = get H.Server;
    url = srv.url;
    _ = H.qrOk client ["clone", url] >>
        H.qrOk dirty ["clone", url] >>
        H.qrOk automatic ["clone", url];
    seed = H.head server;
    stageAutoHolds server dirty automatic seed;
    stageSyncPush server client seed;
    stagePeerPull server client peer automatic url;
    stageConflicts server client peer automatic seed
  } of
    Ok _ -> Unit
  | Err why -> error "server session failed: {why}";

  _ = stage "Stopped Server Failure" {
    editor peer "sync-failed"
  };
  print "Linked editor loopback sync: PASS".

>!
  argv = args Unit;
  H.assertTrue (List.len argv == 2) "usage: test_sync.sol SMOKE_BIN SCRATCH_DIR";
  smoke = argv ! 0;
  scratch = argv ! 1;
  qr = H.defaultQr Unit;
  with qr as H.QrBin in
    with smoke as SmokeBin in
      handle H.Process.run spec -> H.liveProcess spec in {
        runSuite scratch
      }.
