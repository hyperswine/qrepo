profile sol, effects.

# tests/soak.sol -- Multi-cycle CLI soak experiment with full SHA-256 object
# graph and working-tree audit. Ported from the former soak.py.
#
# Usage:
#   fpr sol tests/soak.sol DIRECTORY [--seconds 180] [--port 2005] [--stop-server]
#   QR=/path/to/qr fpr sol tests/soak.sol /tmp/qrepo-soak --seconds 0 --port 0 --stop-server

H = use "harness".
J = use "std/jsondoc".

upto n = if n <= 0 then [] else List.range 0 (n - 1).

pad2 n = if n < 10 then "0{n}" else str n.

# ---- CLI argument parsing ----------------------------------------------------

Config = Record { dir : String, seconds : Int, port : Int, stopServer : Bool }.

parseArgsLoop : (xs : List String | measure xs) -> Config -> Config | pure.
parseArgsLoop xs cfg =
  case xs of
    [] -> cfg
  | "--seconds" :: v :: rest -> parseArgsLoop rest { dir = cfg.dir, seconds = parseInt v, port = cfg.port, stopServer = cfg.stopServer }
  | "--port" :: v :: rest -> parseArgsLoop rest { dir = cfg.dir, seconds = cfg.seconds, port = parseInt v, stopServer = cfg.stopServer }
  | "--stop-server" :: rest -> parseArgsLoop rest { dir = cfg.dir, seconds = cfg.seconds, port = cfg.port, stopServer = True }
  | flag :: _ -> error "unknown argument: {flag}".

parseArgs : List String -> Config.
parseArgs argv =
  case argv of
    dir :: rest -> parseArgsLoop rest { dir = dir, seconds = 180, port = 2005, stopServer = False }
  | [] -> error "usage: tests/soak.sol DIRECTORY [--seconds 180] [--port 2005] [--stop-server]".

# ---- JSON & sorting helpers --------------------------------------------------

parseJson label raw =
  case J.parse raw of
    Ok doc -> doc
  | Err why -> error "invalid JSON ({label}): {why}".

jGet k j = case J.get k j of Ok v -> v | Err _ -> J.JNull.
jStr k j = case jGet k j of J.JStr s -> s | _ -> error "missing string field '{k}'".
jNum k j = case jGet k j of J.JNum n -> n | _ -> error "missing int field '{k}'".

jStrList j =
  case J.items j of
    Ok xs -> List.map (fn v -> case v of J.JStr s -> s | _ -> error "expected json string") xs
  | Err why -> error "expected json array: {why}".

jObjFields j =
  case J.fields j of
    Ok kvs -> kvs
  | Err why -> error "expected json object: {why}".

insertSortedInt : Int -> (xs : List Int | measure xs) -> List Int | pure.
insertSortedInt x xs =
  case xs of
    [] -> [x]
  | y :: ys -> if x <= y then x :: y :: ys else y :: insertSortedInt x ys.

sortInts : (xs : List Int | measure xs) -> List Int | pure.
sortInts xs =
  case xs of
    [] -> []
  | y :: ys -> insertSortedInt y (sortInts ys).

insertSortedStr : String -> (xs : List String | measure xs) -> List String | pure.
insertSortedStr x xs =
  case xs of
    [] -> [x]
  | y :: ys -> if x == y then y :: ys else if x < y then x :: y :: ys else y :: insertSortedStr x ys.

sortUniqueStrs : (xs : List String | measure xs) -> List String | pure.
sortUniqueStrs xs =
  case xs of
    [] -> []
  | y :: ys -> insertSortedStr y (sortUniqueStrs ys).

strListEq : List String -> List String -> Bool | pure.
strListEq a b =
  if List.len a != List.len b then False
  else List.fold (fn acc i -> if acc then (a ! i) == (b ! i) else False) True (upto (List.len a)).

strIn : String -> List String -> Bool | pure.
strIn target xs = List.any (fn x -> x == target) xs.

revList : List a -> List a | pure.
revList xs = List.fold (fn acc x -> x :: acc) [] xs.

round2 : F64 -> F64 | pure.
round2 x =
  case F64.toInt (x * 100.0 + 0.5) of
    Some n -> F64.ofInt n / 100.0
  | None -> x.

# ---- State & trace tracking --------------------------------------------------

Counts = Record { stalePushRefusals : Int, mergeConflicts : Int, dirtyPullRefusals : Int, cycles : Int }.
TimingEntry = Record { cmd : String, us : Int }.
SoakState = Record {
  startedUs : Int,
  counts : Counts,
  events : List String,
  timings : List TimingEntry
}.

emptyState : Int -> SoakState | pure.
emptyState t0 = {
  startedUs = t0,
  counts = { stalePushRefusals = 0, mergeConflicts = 0, dirtyPullRefusals = 0, cycles = 0 },
  events = [],
  timings = []
}.

withCounts : SoakState -> Counts -> SoakState | pure.
withCounts st c = { startedUs = st.startedUs, counts = c, events = st.events, timings = st.timings }.

addEvent : SoakState -> String -> String -> Int -> SoakState | pure.
addEvent st line cmd elapsedUs =
  { startedUs = st.startedUs,
    counts = st.counts,
    events = line :: st.events,
    timings = { cmd = cmd, us = elapsedUs } :: st.timings }.

callQr : SoakState -> String -> String -> List String -> Bool -> (String, SoakState)
  | coeffect H.QrBin | effect H.Process, IO.
callQr st repoName repoPath argv expectOk =
  atUs = H.nowUs Unit;
  ProcessResult code out err = H.qrRun repoPath argv;
  elapsedUs = H.nowUs Unit - atUs;
  atSec = F64.ofInt (atUs - st.startedUs) / 1000000.0;
  elapsedSec = F64.ofInt elapsedUs / 1000000.0;
  cmdName = argv ! 0;
  evJson = J.render (J.JObj [
    ("at_seconds", J.JReal (str (round2 atSec))),
    ("repo", J.JStr repoName),
    ("args", J.JArr (List.map J.JStr argv)),
    ("expected_success", J.JBool expectOk),
    ("code", J.JNum code),
    ("seconds", J.JReal (str (round2 elapsedSec))),
    ("stdout", J.JStr out),
    ("stderr", J.JStr err)
  ]);
  st2 = addEvent st evJson cmdName elapsedUs;
  ok = (code == 0);
  if ok != expectOk then error "unexpected qr exit ({code}, expected ok={expectOk}): {evJson}"
  else (out + err, st2).

callQrOut : SoakState -> String -> String -> List String -> (String, SoakState)
  | coeffect H.QrBin | effect H.Process, IO.
callQrOut st repoName repoPath argv =
  atUs = H.nowUs Unit;
  ProcessResult code out err = H.qrRun repoPath argv;
  elapsedUs = H.nowUs Unit - atUs;
  atSec = F64.ofInt (atUs - st.startedUs) / 1000000.0;
  elapsedSec = F64.ofInt elapsedUs / 1000000.0;
  cmdName = argv ! 0;
  evJson = J.render (J.JObj [
    ("at_seconds", J.JReal (str (round2 atSec))),
    ("repo", J.JStr repoName),
    ("args", J.JArr (List.map J.JStr argv)),
    ("expected_success", J.JBool True),
    ("code", J.JNum code),
    ("seconds", J.JReal (str (round2 elapsedSec))),
    ("stdout", J.JStr out),
    ("stderr", J.JStr err)
  ]);
  st2 = addEvent st evJson cmdName elapsedUs;
  if code != 0 then error "qr {argv} exited {code}: {out}{err}"
  else (out, st2).

# ---- state.json helpers ------------------------------------------------------

StateDoc = Record { alice : Int, bob : Int, shared : Int }.

readState : String -> StateDoc.
readState repo =
  doc = parseJson "state.json" (readNow "{repo}/state.json");
  { alice = jNum "alice" doc, bob = jNum "bob" doc, shared = jNum "shared" doc }.

stateToJson : StateDoc -> J.Json | pure.
stateToJson s =
  J.JObj [("alice", J.JNum s.alice), ("bob", J.JNum s.bob), ("shared", J.JNum s.shared)].

writeState : String -> StateDoc -> Unit.
writeState repo s =
  writeNow "{repo}/state.json" (J.render (stateToJson s) + "\n").

stateEq : StateDoc -> StateDoc -> Bool | pure.
stateEq a b = a.alice == b.alice and a.bob == b.bob and a.shared == b.shared.

countsToJson : Counts -> J.Json | pure.
countsToJson c =
  J.JObj [
    ("stale_push_refusals", J.JNum c.stalePushRefusals),
    ("merge_conflicts", J.JNum c.mergeConflicts),
    ("dirty_pull_refusals", J.JNum c.dirtyPullRefusals),
    ("cycles", J.JNum c.cycles)
  ].

# ---- Detached server launcher ------------------------------------------------

startDetachedServer : String -> String -> Int -> Int | coeffect H.QrBin | effect H.Process, IO.
startDetachedServer root serverDir port =
  qr = get H.QrBin;
  logFile = "{root}/server.log";
  daemonize = "my $log = shift @ARGV; my $pid = fork(); die $! unless defined $pid; print \"$pid\\n\" and exit 0 if $pid > 0; POSIX::setsid(); open STDIN, '<', '/dev/null'; open STDOUT, '>', $log; open STDERR, '>&STDOUT'; exec @ARGV or die $!;";
  srvArgs = [qr, "--root", serverDir, "serve", str port];
  _ = writeNow "{root}/server-command.json" (J.render (J.JArr (List.map J.JStr srvArgs)) + "\n");
  argv = ["perl", "-MPOSIX", "-e", daemonize, logFile] + srvArgs;
  case perform H.Process.run (ProcessSpec argv "" [] "" 0) of
    Ok (ProcessResult 0 out _) ->
      pid = parseInt (String.trim out);
      _ = writeNow "{root}/server.pid" "{pid}\n";
      waitCmd = "i=0; while [ $i -lt 100 ]; do nc -z 127.0.0.1 {port} >/dev/null 2>&1 && exit 0; kill -0 {pid} >/dev/null 2>&1 || exit 2; sleep 0.05; i=$((i+1)); done; exit 1";
      (case perform H.Process.run (ProcessSpec ["/bin/sh", "-c", waitCmd] "" [] "" 0) of
         Ok (ProcessResult 0 _ _) -> pid
       | Ok (ProcessResult code _ err) ->
           _ = perform H.Process.run (ProcessSpec ["kill", str pid] "" [] "" 0);
           error "qr serve on port {port} (pid {pid}) failed to start (exit {code}): {err}"
       | Err msg ->
           _ = perform H.Process.run (ProcessSpec ["kill", str pid] "" [] "" 0);
           error "qr serve wait failed: {msg}")
  | Ok (ProcessResult code _ err) -> error "failed to launch qr serve (exit {code}): {err}"
  | Err msg -> error "failed to launch qr serve: {msg}".

stopServerPid : Int -> Unit | effect H.Process.
stopServerPid pid =
  stopCmd = "kill {pid} >/dev/null 2>&1 || true; i=0; while kill -0 {pid} >/dev/null 2>&1 && [ $i -lt 50 ]; do sleep 0.05; i=$((i+1)); done; kill -9 {pid} >/dev/null 2>&1 || true";
  _ = perform H.Process.run (ProcessSpec ["/bin/sh", "-c", stopCmd] "" [] "" 0);
  Unit.

# ---- SHA-256 object graph & working-tree audit -------------------------------

verifyObj : String -> String -> String -> Bytes.
verifyObj repo oid kind =
  raw = unwrap (readBytes "{repo}/.qrepo/objects/{oid}");
  digest = Hex.encode (Sha256.bytes raw);
  _ = H.assertTrue (digest == oid) "sha256 mismatch for object {oid} (got {digest})";
  prefix = unwrap (Utf8.encode "{kind}\n");
  plen = Bytes.len prefix;
  hdr = unwrap (Bytes.slice 0 plen raw);
  H.assertTrue (hdr == prefix) "object {oid} missing '{kind}' header" >>
  unwrap (Bytes.slice plen (Bytes.len raw - plen) raw).

checkSafePath : String -> Unit | pure.
checkSafePath name =
  _ = H.assertTrue (not (String.startsWith "/" name)) "absolute path in tree: {name}";
  segs = String.split 47 name;
  H.assertTrue (not (List.any (fn s -> s == "..") segs)) "parent traversal in tree: {name}".

AuditAcc = Record { commits : List String, seen : List String }.

walkCommits : (fuel : Int | fuel >= 0 and measure fuel) -> String -> List String -> AuditAcc -> AuditAcc.
walkCommits fuel repo todo acc =
  if fuel <= 0 then error "audit walk exceeded fuel limit"
  else
    case todo of
      [] -> acc
    | oid :: rest ->
        if strIn oid acc.commits then walkCommits (fuel - 1) repo rest acc
        else
          commitBytes = verifyObj repo oid "commit";
          rec = parseJson "commit {oid}" (unwrap (Utf8.decode commitBytes));
          treeId = jStr "root_state" rec;
          treeBytes = verifyObj repo treeId "tree";
          treeDoc = parseJson "tree {treeId}" (unwrap (Utf8.decode treeBytes));
          entries = jObjFields treeDoc;
          seenAfterBlobs = List.fold (fn s kv ->
            (name, bidVal) = kv;
            _ = checkSafePath name;
            bid = case bidVal of J.JStr b -> b | _ -> error "tree entry {name} is not string";
            _ = verifyObj repo bid "blob";
            bid :: s
          ) (treeId :: oid :: acc.seen) entries;
          parents = jStrList (jGet "parents" rec);
          walkCommits (fuel - 1) repo (parents + rest) { commits = oid :: acc.commits, seen = seenAfterBlobs }.

listWorkFiles : String -> List String | effect H.Process.
listWorkFiles repo =
  cmd = "cd '{repo}' && find . -type f ! -path './.qrepo/*' | sed 's|^\\./||' | LC_ALL=C sort";
  case perform H.Process.run (ProcessSpec ["/bin/sh", "-c", cmd] "" [] "" 0) of
    Ok (ProcessResult 0 out _) ->
      raw = String.split 10 out;
      List.filter (fn s -> s != "") raw
  | Ok (ProcessResult code out err) -> error "find files in {repo} exited {code}: {out}{err}"
  | Err msg -> error "find files in {repo}: {msg}".

auditRepo : String -> Bool -> (List String, List String) | effect H.Process, IO.
auditRepo repo checkWorkTree =
  tip = String.trim (H.head repo);
  acc = walkCommits 2000 repo [tip] { commits = [], seen = [] };
  _ = if checkWorkTree then (
    commitBytes = verifyObj repo tip "commit";
    rec = parseJson "head commit" (unwrap (Utf8.decode commitBytes));
    treeId = jStr "root_state" rec;
    treeBytes = verifyObj repo treeId "tree";
    treeDoc = parseJson "head tree" (unwrap (Utf8.decode treeBytes));
    entries = jObjFields treeDoc;
    expectedNames = sortUniqueStrs (List.map (fn kv -> (k, _) = kv; k) entries);
    actualNames = listWorkFiles repo;
    _ = H.assertTrue (strListEq actualNames expectedNames) "working tree file list mismatch in {repo}";
    List.each (fn kv ->
      (name, bidVal) = kv;
      bid = case bidVal of J.JStr b -> b | _ -> error "tree entry {name} is not string";
      expectedBytes = verifyObj repo bid "blob";
      actualBytes = unwrap (readBytes "{repo}/{name}");
      H.assertTrue (actualBytes == expectedBytes) "working tree content mismatch for {repo}/{name}"
    ) entries
  ) else Unit;
  (sortUniqueStrs acc.commits, sortUniqueStrs acc.seen).

# ---- Timing summary ----------------------------------------------------------

buildTimingsJson : List TimingEntry -> J.Json | pure.
buildTimingsJson entries =
  cmds = sortUniqueStrs (List.map (fn e -> e.cmd) entries);
  J.JObj (List.map (fn cmd ->
    xs = sortInts (List.map (fn e -> e.us) (List.filter (fn e -> e.cmd == cmd) entries));
    n = List.len xs;
    medMs = round2 (F64.ofInt (xs ! (n / 2)) / 1000.0);
    maxMs = round2 (F64.ofInt (xs ! (n - 1)) / 1000.0);
    (cmd, J.JObj [
      ("count", J.JNum n),
      ("median_ms", J.JReal (str medMs)),
      ("max_ms", J.JReal (str maxMs))
    ])
  ) cmds).

# ---- Main soak cycle ---------------------------------------------------------

runCycle : String -> String -> String -> String -> Int -> Int -> Int -> SoakState -> Int -> SoakState
  | coeffect H.QrBin | effect H.Process, IO.
runCycle root server alice bob loopStartUs totalSeconds totalCycles st i =
  a0 = readState alice;
  b0 = readState bob;
  conflict = (i % 4 == 0);
  a1 = { alice = i, bob = a0.bob, shared = if conflict then i * 2 else a0.shared };
  b1 = { alice = b0.alice, bob = i, shared = if conflict then i * 2 + 1 else b0.shared };
  _ = writeState alice a1 >>
      writeState bob b1 >>
      writeNow "{alice}/alice.txt" "Alice iteration {i}\n" >>
      writeNow "{bob}/bob.txt" "Bob iteration {i}\n";
  _ = if i > 1 then H.rmFile "{alice}/round-{pad2 (i - 1)}.txt" else Unit;
  _ = writeNow "{alice}/round-{pad2 i}.txt" "created in round {i}\n";

  (_, st1) = callQr st "alice" alice ["commit", "Alice round {i}"] True;
  (_, st2) = callQr st1 "bob" bob ["commit", "Bob round {i}"] True;
  (_, st3) = callQr st2 "alice" alice ["push"] True;

  beforeSrv = H.head server;
  (staleOut, st4) = callQr st3 "bob" bob ["push"] False;
  _ = H.assertTrue (String.contains "stale" staleOut and H.head server == beforeSrv) "stale push refusal in cycle {i}";
  c4 = st4.counts;
  st5 = withCounts st4 {
    stalePushRefusals = c4.stalePushRefusals + 1,
    mergeConflicts = c4.mergeConflicts,
    dirtyPullRefusals = c4.dirtyPullRefusals,
    cycles = c4.cycles
  };

  st6 = if conflict then (
    beforeBob = H.head bob;
    savedState = readNow "{bob}/state.json";
    (pullErr, stA) = callQr st5 "bob" bob ["pull"] False;
    _ = H.assertTrue (String.contains "merge conflict" pullErr and H.head bob == beforeBob and readNow "{bob}/state.json" == savedState) "merge conflict refusal in cycle {i}";
    cA = stA.counts;
    stB = withCounts stA {
      stalePushRefusals = cA.stalePushRefusals,
      mergeConflicts = cA.mergeConflicts + 1,
      dirtyPullRefusals = cA.dirtyPullRefusals,
      cycles = cA.cycles
    };
    # Modern `qr commit-merge` automatically applies Alice's non-conflicting
    # changes (alice.txt, round-NN.txt, and prior round removal) and guards
    # against edits outside the conflicting file (state.json).
    _ = writeState bob { alice = i, bob = i, shared = i * 2 + 1 };
    (_, stE) = callQr stB "bob" bob ["commit-merge", "Resolve shared field in round {i}"] True;
    stE
  ) else (
    (_, stA) = callQr st5 "bob" bob ["pull"] True;
    stA
  );

  (_, st7) = callQr st6 "bob" bob ["push"] True;
  (_, st8) = callQr st7 "alice" alice ["pull"] True;

  _ = H.assertTrue (H.head alice == H.head bob and H.head bob == H.head server) "all heads converged in cycle {i}";
  sa = readState alice;
  sb = readState bob;
  _ = H.assertTrue (stateEq sa sb and sa.alice == i and sa.bob == i) "state converged in cycle {i}" >>
      H.assertTrue (readNow "{alice}/bob.txt" == readNow "{bob}/bob.txt") "bob.txt matches in cycle {i}" >>
      H.assertTrue (readNow "{alice}/alice.txt" == readNow "{bob}/alice.txt") "alice.txt matches in cycle {i}";

  st9 = if i % 3 == 0 then (
    uncommitted = "{alice}/uncommitted.txt";
    _ = writeNow uncommitted "keep this edit";
    beforeAlice = H.head alice;
    (dirtyOut, stD) = callQr st8 "alice" alice ["pull"] False;
    _ = H.assertTrue (String.contains "dirty" dirtyOut and H.head alice == beforeAlice and readNow uncommitted == "keep this edit") "dirty pull refusal in cycle {i}" >>
        H.rmFile uncommitted;
    cD = stD.counts;
    withCounts stD {
      stalePushRefusals = cD.stalePushRefusals,
      mergeConflicts = cD.mergeConflicts,
      dirtyPullRefusals = cD.dirtyPullRefusals + 1,
      cycles = cD.cycles
    }
  ) else st8;

  (stAOut, st10) = callQr st9 "alice" alice ["status"] True;
  _ = H.assertTrue (String.contains "clean" stAOut) "alice clean after cycle {i}";
  (stBOut, st11) = callQr st10 "bob" bob ["status"] True;
  _ = H.assertTrue (String.contains "clean" stBOut) "bob clean after cycle {i}";

  c11 = st11.counts;
  st12 = withCounts st11 {
    stalePushRefusals = c11.stalePushRefusals,
    mergeConflicts = c11.mergeConflicts,
    dirtyPullRefusals = c11.dirtyPullRefusals,
    cycles = i
  };

  elapsedS = round2 (F64.ofInt (H.nowUs Unit - loopStartUs) / 1000000.0);
  cycleLine = J.render (J.JObj [
    ("cycle", J.JNum i),
    ("elapsed_s", J.JReal (str elapsedS)),
    ("head", J.JStr (String.trim (H.head server))),
    ("state", stateToJson sa),
    ("counts", countsToJson st12.counts)
  ]);
  _ = print cycleLine >>
      writeNow "{root}/commands.jsonl" (strJoin "\n" (revList st12.events) + "\n");

  targetUs = loopStartUs + (totalSeconds * 1000000 * i) / totalCycles;
  remUs = targetUs - H.nowUs Unit;
  _ = if remUs > 0 then Sys.sleepUs remUs else Unit;
  st12.

runExperiment : Config -> Unit | coeffect H.QrBin | effect H.Process, IO.
runExperiment cfg =
  root = cfg.dir;
  _ = H.assertTrue (not (H.fileExists root)) "experiment directory already exists: {root}";
  server = "{root}/server";
  alice = "{root}/alice";
  bob = "{root}/bob";
  _ = List.each H.mkdirAll [server, alice, bob];

  port = if cfg.port == 0 then H.pickPort Unit else cfg.port;
  st0 = emptyState (H.nowUs Unit);

  (_, st1) = callQr st0 "server" server ["init"] True;
  _ = writeState server { alice = 0, bob = 0, shared = 0 };
  binCmd = "perl -e 'print pack(\"C*\", (0..255) x 4)' > '{server}/binary.dat'";
  _ = case perform H.Process.run (ProcessSpec ["/bin/sh", "-c", binCmd] "" [] "" 0) of
      Ok (ProcessResult 0 _ _) -> Unit
    | Ok (ProcessResult code _ err) -> error "write binary.dat failed ({code}): {err}"
    | Err msg -> error "write binary.dat failed: {msg}";
  (_, st2) = callQr st1 "server" server ["commit", "seed experiment"] True;

  pid = startDetachedServer root server port;
  (_, st3) = callQr st2 "alice" alice ["clone", str port] True;
  (_, st4) = callQr st3 "bob" bob ["clone", str port] True;

  loopStartUs = H.nowUs Unit;
  cycles = 12;
  stFinal = List.fold (runCycle root server alice bob loopStartUs cfg.seconds cycles) st4 (List.range 1 cycles);

  (srvCommits, srvSeen) = auditRepo server False;
  (aliCommits, aliSeen) = auditRepo alice True;
  (bobCommits, bobSeen) = auditRepo bob True;
  _ = H.assertTrue (strListEq srvCommits aliCommits and strListEq aliCommits bobCommits) "reachable commits match across server, alice, bob" >>
      H.assertTrue (strListEq srvSeen aliSeen and strListEq aliSeen bobSeen) "reachable objects match across server, alice, bob";

  durationS = round2 (F64.ofInt (H.nowUs Unit - loopStartUs) / 1000000.0);
  resultJson = J.render (J.JObj [
    ("result", J.JStr "PASS"),
    ("duration_seconds", J.JReal (str durationS)),
    ("endpoint", J.JStr "127.0.0.1:{port}"),
    ("server_pid", J.JNum pid),
    ("counts", countsToJson stFinal.counts),
    ("commands", J.JNum (List.len stFinal.events)),
    ("head", J.JStr (String.trim (H.head server))),
    ("state", stateToJson (readState alice)),
    ("reachable_commits", J.JNum (List.len srvCommits)),
    ("reachable_objects", J.JNum (List.len srvSeen)),
    ("all_reachable_objects_verified", J.JBool True),
    ("working_trees_match", J.JBool True),
    ("timings", buildTimingsJson stFinal.timings)
  ]);
  _ = writeNow "{root}/commands.jsonl" (strJoin "\n" (revList stFinal.events) + "\n") >>
      writeNow "{root}/RESULTS.json" (resultJson + "\n");
  _ = if cfg.stopServer then stopServerPid pid else Unit;
  print resultJson.

>!
  cfg = parseArgs (args Unit);
  qr = H.defaultQr Unit;
  with qr as H.QrBin in
    handle H.Process.run spec -> H.liveProcess spec in {
      runExperiment cfg
    }.
