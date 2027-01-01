profile sol, effects.

# tests/notes_sim.sol -- Two-device note-taking and undo/merge simulation
# Ported from the former notes_sim.py.
#
# Usage:
#   fpr sol tests/notes_sim.sol WORKDIR REMOTE TOKENFILE [--seconds 300] [--seed 20261004] [--rounds N] [--fast]
#   (Pass "-" for TOKENFILE to clone without --token-stdin against a local unauthenticated server.)

H = use "harness".
J = use "std/jsondoc".

upto n = if n <= 0 then [] else List.range 0 (n - 1).

revList : List a -> List a | pure.
revList xs = List.fold (fn acc x -> x :: acc) [] xs.

# ---- CLI argument parsing ----------------------------------------------------

Config = Record {
  workdir : String,
  remote : String,
  tokenfile : String,
  seconds : Int,
  seed : Int,
  maxRounds : Int,
  fast : Bool
}.

parseArgsLoop : (xs : List String | measure xs) -> Config -> Config | pure.
parseArgsLoop xs cfg =
  case xs of
    [] -> cfg
  | "--seconds" :: v :: rest ->
      parseArgsLoop rest { workdir = cfg.workdir, remote = cfg.remote, tokenfile = cfg.tokenfile, seconds = parseInt v, seed = cfg.seed, maxRounds = cfg.maxRounds, fast = cfg.fast }
  | "--seed" :: v :: rest ->
      parseArgsLoop rest { workdir = cfg.workdir, remote = cfg.remote, tokenfile = cfg.tokenfile, seconds = cfg.seconds, seed = parseInt v, maxRounds = cfg.maxRounds, fast = cfg.fast }
  | "--rounds" :: v :: rest ->
      parseArgsLoop rest { workdir = cfg.workdir, remote = cfg.remote, tokenfile = cfg.tokenfile, seconds = cfg.seconds, seed = cfg.seed, maxRounds = parseInt v, fast = cfg.fast }
  | "--fast" :: rest ->
      parseArgsLoop rest { workdir = cfg.workdir, remote = cfg.remote, tokenfile = cfg.tokenfile, seconds = cfg.seconds, seed = cfg.seed, maxRounds = cfg.maxRounds, fast = True }
  | flag :: _ -> error "unknown argument: {flag}".

parseArgs : List String -> Config.
parseArgs argv =
  case argv of
    w :: r :: t :: rest ->
      parseArgsLoop rest { workdir = w, remote = r, tokenfile = t, seconds = 300, seed = 20261004, maxRounds = 0, fast = False }
  | _ -> error "usage: tests/notes_sim.sol WORKDIR REMOTE TOKENFILE [--seconds 300] [--seed 20261004] [--rounds N] [--fast]".

# ---- Deterministic 31-bit LCG PRNG (overflow-free in 64-bit Int) -------------

rngStep : Int -> Int | pure.
rngStep s =
  raw = (s * 1103515245 + 12345) % 2147483647;
  if raw < 0 then raw + 2147483647 else raw.

rngRange : Int -> Int -> (Int, Int) | pure.
rngRange s bound =
  s2 = rngStep s;
  if bound <= 1 then (0, s2) else (s2 % bound, s2).

rngInt : Int -> Int -> Int -> (Int, Int) | pure.
rngInt s lo hi =
  (r, s2) = rngRange s (hi - lo + 1);
  (lo + r, s2).

rngChoice : Int -> List a -> (a, Int) | pure.
rngChoice s xs =
  (idx, s2) = rngRange s (List.len xs);
  (xs ! idx, s2).

# ---- String, list, and JSON helpers ------------------------------------------

parseJson label raw =
  case J.parse raw of
    Ok doc -> doc
  | Err why -> error "invalid JSON ({label}): {why}\nraw: {raw}".

jGet k j = case J.get k j of Ok v -> v | Err _ -> J.JNull.
jStr k j = case jGet k j of J.JStr s -> s | _ -> "".
jNum k j = case jGet k j of J.JNum n -> n | _ -> 0 - 1.
jArr k j = case jGet k j of J.JArr xs -> xs | _ -> [].
jStrList xs = List.map (fn v -> case v of J.JStr s -> s | _ -> "") xs.

splitLines : String -> List String | pure.
splitLines text =
  if text == "" then []
  else
    raw = String.split 10 text;
    n = List.len raw;
    if n > 0 and (raw ! (n - 1)) == "" then List.take (n - 1) raw else raw.

splitSpaces : String -> List String | pure.
splitSpaces text =
  List.filter (fn s -> s != "") (String.split 32 (String.trim text)).

lastWord : String -> String | pure.
lastWord text =
  ws = splitSpaces text;
  ws ! (List.len ws - 1).

firstWord : String -> String | pure.
firstWord text =
  ws = splitSpaces text;
  ws ! 0.

tailChars : Int -> String -> String | pure.
tailChars n s =
  k = String.len s;
  if k <= n then s else String.slice s (k - n) n.

trimToJsonEnd : String -> String | pure.
trimToJsonEnd s =
  parts = String.split 125 s;
  n = List.len parts;
  if n <= 1 then s else strJoin "\}" (List.take (n - 1) parts) + "\}".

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

round1 : F64 -> F64 | pure.
round1 x =
  case F64.toInt (x * 10.0 + 0.5) of
    Some n -> F64.ofInt n / 10.0
  | None -> x.

round2 : F64 -> F64 | pure.
round2 x =
  case F64.toInt (x * 100.0 + 0.5) of
    Some n -> F64.ofInt n / 100.0
  | None -> x.

# ---- Simulation state --------------------------------------------------------

Snapshot = Record { journal : Option String, todo : Option String }.
Checkpoint = Record { cid : String, snap : Snapshot }.
CountItem = Record { key : String, val : Int }.
TimingItem = Record { cmd : String, us : Int }.

SimState = Record {
  rng : Int,
  startedUs : Int,
  work : String,
  devA : String,
  devB : String,
  remote : String,
  counts : List CountItem,
  timings : List TimingItem,
  checkpoints : List Checkpoint,
  mine : List String,
  logs : List String
}.

bump : SimState -> String -> SimState | pure.
bump st key =
  found = List.any (fn c -> c.key == key) st.counts;
  newCounts = if found
    then List.map (fn c -> if c.key == key then { key = c.key, val = c.val + 1 } else c) st.counts
    else { key = key, val = 1 } :: st.counts;
  { rng = st.rng, startedUs = st.startedUs, work = st.work, devA = st.devA, devB = st.devB,
    remote = st.remote, counts = newCounts, timings = st.timings, checkpoints = st.checkpoints,
    mine = st.mine, logs = st.logs }.

withRng : SimState -> Int -> SimState | pure.
withRng st r =
  { rng = r, startedUs = st.startedUs, work = st.work, devA = st.devA, devB = st.devB,
    remote = st.remote, counts = st.counts, timings = st.timings, checkpoints = st.checkpoints,
    mine = st.mine, logs = st.logs }.

addCheckpoint : SimState -> String -> Snapshot -> Bool -> SimState | pure.
addCheckpoint st cid snap trackMine =
  filtered = List.filter (fn cp -> cp.cid != cid) st.checkpoints;
  newCps = { cid = cid, snap = snap } :: filtered;
  newMine = if trackMine then cid :: st.mine else st.mine;
  { rng = st.rng, startedUs = st.startedUs, work = st.work, devA = st.devA, devB = st.devB,
    remote = st.remote, counts = st.counts, timings = st.timings, checkpoints = newCps,
    mine = newMine, logs = st.logs }.

addMine : SimState -> String -> SimState | pure.
addMine st cid =
  { rng = st.rng, startedUs = st.startedUs, work = st.work, devA = st.devA, devB = st.devB,
    remote = st.remote, counts = st.counts, timings = st.timings, checkpoints = st.checkpoints,
    mine = cid :: st.mine, logs = st.logs }.

findCheckpoint : List Checkpoint -> String -> Option Snapshot | pure.
findCheckpoint cps cid =
  case List.filter (fn cp -> cp.cid == cid) cps of
    cp :: _ -> Some cp.snap
  | [] -> None.

optStrEq : Option String -> Option String -> Bool | pure.
optStrEq a b =
  case a of
    None -> (case b of None -> True | Some _ -> False)
  | Some sa -> (case b of None -> False | Some sb -> sa == sb).

snapEq : Snapshot -> Snapshot -> Bool | pure.
snapEq a b = optStrEq a.journal b.journal and optStrEq a.todo b.todo.

snapField : Snapshot -> String -> Option String | pure.
snapField s f = if f == "journal.txt" then s.journal else s.todo.

snapSet : Snapshot -> String -> Option String -> Snapshot | pure.
snapSet s f v =
  if f == "journal.txt" then { journal = v, todo = s.todo }
  else { journal = s.journal, todo = v }.

readOpt : String -> String -> Option String | effect H.Process, IO.
readOpt root f =
  path = "{root}/{f}";
  if H.fileExists path then Some (readNow path) else None.

readSnap : String -> Snapshot | effect H.Process, IO.
readSnap root = { journal = readOpt root "journal.txt", todo = readOpt root "todo.txt" }.

headOf : String -> String.
headOf root = String.trim (H.head root).

# ---- Results & logging -------------------------------------------------------

countsJson : List CountItem -> J.Json | pure.
countsJson cs =
  keys = sortUniqueStrs (List.map (fn c -> c.key) cs);
  J.JObj (List.map (fn k ->
    v = case List.filter (fn c -> c.key == k) cs of c :: _ -> c.val | [] -> 0;
    (k, J.JNum v)
  ) keys).

timingsJson : List TimingItem -> J.Json | pure.
timingsJson ts =
  cmds = sortUniqueStrs (List.map (fn t -> t.cmd) ts);
  J.JObj (List.map (fn cmd ->
    xs = sortInts (List.map (fn t -> t.us) (List.filter (fn t -> t.cmd == cmd) ts));
    n = List.len xs;
    medMs = (xs ! (n / 2)) / 1000;
    maxMs = (xs ! (n - 1)) / 1000;
    (cmd, J.JObj [("n", J.JNum n), ("median", J.JNum medMs), ("max", J.JNum maxMs)])
  ) cmds).

writeResults : SimState -> String -> String -> Unit | effect IO.
writeResults st status why =
  elapsedS = round1 (F64.ofInt (H.nowUs Unit - st.startedUs) / 1000000.0);
  doc = J.render (J.JObj [
    ("result", J.JStr status),
    ("why", J.JStr why),
    ("seconds", J.JReal (str elapsedS)),
    ("remote", J.JStr st.remote),
    ("counts", countsJson st.counts),
    ("checkpoints", J.JNum (List.len st.checkpoints)),
    ("timings_ms", timingsJson st.timings),
    ("commits", J.JArr (List.map J.JStr (revList st.mine)))
  ]);
  writeNow "{st.work}/commands.log" (strJoin "\n" (revList st.logs) + "\n") >>
  writeNow "{st.work}/RESULTS.json" (doc + "\n").

# Keep the expensive simulation report on the failure path.
failIf st condition why = if condition then failSim st (why Unit) else Unit.

failSim : SimState -> String -> a | effect IO.
failSim st why =
  print "FAIL: {why}" >>
  writeResults st "FAIL" why >>
  error why.

# ---- QRepo command wrapper ---------------------------------------------------

devLabel : SimState -> String -> String | pure.
devLabel st root = if root == st.devA then "device-a" else "device-b".

qrCall : SimState -> String -> List String -> Bool -> String -> (String, SimState)
  | coeffect H.QrBin | effect H.Process, IO.
qrCall st root argv expectOk stdinText =
  qr = get H.QrBin;
  t0 = H.nowUs Unit;
  res = case perform H.Process.run (ProcessSpec (qr :: "--root" :: root :: argv) "" [] stdinText 300) of
      Ok r -> r
    | Err msg -> failSim st "process error {argv}: {msg}";
  ProcessResult rc out err = res;
  tookUs = H.nowUs Unit - t0;
  combined = out + err;
  tSec = round2 (F64.ofInt (t0 - st.startedUs) / 1000000.0);
  logLine = J.render (J.JObj [
    ("t", J.JReal (str tSec)),
    ("dev", J.JStr (devLabel st root)),
    ("args", J.JArr (List.map J.JStr argv)),
    ("rc", J.JNum rc),
    ("ms", J.JNum (tookUs / 1000)),
    ("out", J.JStr (tailChars 300 combined))
  ]);
  st2 = {
    rng = st.rng, startedUs = st.startedUs, work = st.work, devA = st.devA, devB = st.devB,
    remote = st.remote, counts = st.counts,
    timings = { cmd = argv ! 0, us = tookUs } :: st.timings,
    checkpoints = st.checkpoints, mine = st.mine, logs = logLine :: st.logs
  };
  ok = (rc == 0);
  if ok != expectOk then failSim st2 "{devLabel st root}: qr {argv} -> rc {rc}\n{combined}"
  else (combined, st2).

qrRawOut : SimState -> String -> List String -> (Int, String)
  | coeffect H.QrBin | effect H.Process, IO.
qrRawOut _ root argv =
  ProcessResult rc out _ = H.qrRun root argv;
  (rc, out).

doCommit : SimState -> String -> String -> (String, SimState)
  | coeffect H.QrBin | effect H.Process, IO.
doCommit st root msg =
  (out, st1) = qrCall st root ["commit", msg] True "";
  cid = lastWord out;
  snap = readSnap root;
  st2 = addCheckpoint st1 cid snap True;
  (stOut, st3) = qrCall st2 root ["status"] True "";
  failIf st3 (not (String.startsWith "clean" stOut)) (fn _ -> "{devLabel st3 root}: not clean right after commit");
  (cid, bump st3 "commits").

doPush : SimState -> String -> SimState | coeffect H.QrBin | effect H.Process, IO.
doPush st root =
  (_, st1) = qrCall st root ["push"] True "";
  bump st1 "pushes".

doPull : SimState -> String -> (String, SimState) | coeffect H.QrBin | effect H.Process, IO.
doPull st root =
  (out, st1) = qrCall st root ["pull"] True "";
  (out, bump st1 "pulls").

expectSnap : SimState -> String -> Snapshot -> String -> Unit | effect H.Process, IO.
expectSnap st root want what =
  got = readSnap root;
  if snapEq got want then Unit
  else failSim st "{what}: {devLabel st root} differs from expected snapshot".

converge : SimState -> SimState | coeffect H.QrBin | effect H.Process, IO.
converge st =
  (_, st1) = doPull st st.devA;
  (_, st2) = doPull st1 st.devB;
  ha = headOf st2.devA;
  hb = headOf st2.devB;
  failIf st2 (ha != hb) (fn _ -> "heads differ after sync: {ha} vs {hb}");
  expectSnap st2 st2.devB (readSnap st2.devA) "converge" >>
  bump st2 "converged".

# ---- History verification ----------------------------------------------------

checkOneCheckpoint : SimState -> Checkpoint -> SimState | coeffect H.QrBin | effect H.Process, IO.
checkOneCheckpoint st cp =
  checkFile = fn cur f -> (
    case snapField cp.snap f of
      None ->
        (_, cur2) = qrCall cur cur.devA ["show", cp.cid, f] False "";
        cur2
    | Some wantText ->
        (rc, gotText) = qrRawOut cur cur.devA ["show", cp.cid, f];
        _ = if rc != 0 or gotText != wantText
          then failSim cur "show {String.slice cp.cid 0 12} {f} is not what was committed"
          else Unit;
        cur
  );
  st1 = checkFile st "journal.txt";
  st2 = checkFile st1 "todo.txt";
  bump st2 "history_checks".

checkHistory : SimState -> Int -> SimState | coeffect H.QrBin | effect H.Process, IO.
checkHistory st count =
  total = List.len st.checkpoints;
  if total == 0 then st
  else if count >= total then List.fold checkOneCheckpoint st st.checkpoints
  else
    List.fold (fn cur _ ->
      (cp, r2) = rngChoice cur.rng cur.checkpoints;
      checkOneCheckpoint (withRng cur r2) cp
    ) st (upto count).

# ---- Writer edits ------------------------------------------------------------

words : List String.
words = [
  "call", "the", "plumber", "review", "notes", "from", "tuesday", "buy",
  "coffee", "beans", "draft", "quarterly", "summary", "fix", "bike", "light",
  "reply", "to", "sam", "renew", "passport", "book", "dentist", "read",
  "chapter", "four", "water", "plants", "pay", "electricity", "bill"
].

buildSentence : Int -> (String, Int) | pure.
buildSentence r0 =
  (n, r1) = rngInt r0 3 9;
  (ws, r2) = List.fold (fn acc _ ->
    (xs, r) = acc;
    (w, rn) = rngChoice r words;
    (w :: xs, rn)
  ) ([], r1) (upto n);
  (strJoin " " (revList ws) + ".", r2).

listSet : List a -> Int -> a -> List a | pure.
listSet xs idx val =
  List.take idx xs + [val] + List.drop (idx + 1) xs.

listInsert : List a -> Int -> a -> List a | pure.
listInsert xs idx val =
  List.take idx xs + [val] + List.drop idx xs.

listRemove : List a -> Int -> List a | pure.
listRemove xs idx =
  List.take idx xs + List.drop (idx + 1) xs.

writeLines : String -> String -> List String -> Unit.
writeLines root f ls =
  body = if List.len ls == 0 then "" else strJoin "\n" ls + "\n";
  writeNow "{root}/{f}" body.

linesOf : String -> String -> List String | effect H.Process, IO.
linesOf root f =
  case readOpt root f of
    None -> []
  | Some txt -> splitLines txt.

editFile : SimState -> String -> String -> SimState | effect H.Process, IO.
editFile st root f =
  ls = linesOf root f;
  ops = ["append", "append", "append", "middle", "insert", "delete", "paragraph"];
  (op, r1) = rngChoice st.rng ops;
  (newLines, r2) = if op == "append" or List.len ls == 0 then (
    (sent, rx) = buildSentence r1;
    (ls + ["- {sent}"], rx)
  ) else if op == "middle" then (
    (i, rx) = rngRange r1 (List.len ls);
    (sent, ry) = buildSentence rx;
    (listSet ls i "{ls ! i} (edited: {sent})", ry)
  ) else if op == "insert" then (
    (i, rx) = rngRange r1 (List.len ls + 1);
    (sent, ry) = buildSentence rx;
    (listInsert ls i "* {sent}", ry)
  ) else if op == "delete" then (
    (i, rx) = rngRange r1 (List.len ls);
    (listRemove ls i, rx)
  ) else (
    (i, rx) = rngRange r1 (List.len ls);
    (k, ry) = rngInt rx 1 4;
    (sents, rz) = List.fold (fn acc _ ->
      (xs, r) = acc;
      (s, rn) = buildSentence r;
      (s :: xs, rn)
    ) ([], ry) (upto k);
    (List.take i ls + revList sents + List.drop (i + 3) ls, rz)
  );
  writeLines root f newLines >>
  bump (withRng st r2) "edit:{op}".

burst : SimState -> String -> String -> SimState | coeffect H.QrBin | effect H.Process, IO.
burst st root label =
  (n, r1) = rngInt st.rng 2 8;
  st1 = List.fold (fn cur _ ->
    (f, r2) = rngChoice cur.rng ["journal.txt", "todo.txt"];
    editFile (withRng cur r2) root f
  ) (withRng st r1) (upto n);
  (stOut, st2) = qrCall st1 root ["status"] True "";
  st3 = if String.startsWith "clean" stOut then editFile st2 root "journal.txt" else st2;
  (_, st4) = doCommit st3 root label;
  st4.

# ---- Scenarios ---------------------------------------------------------------

undoDeleteUncommitted : SimState -> String -> SimState | coeffect H.QrBin | effect H.Process, IO.
undoDeleteUncommitted st root =
  (f, r1) = rngChoice st.rng ["journal.txt", "todo.txt"];
  st1 = withRng st r1;
  before = readSnap root;
  _ = H.rmFile "{root}/{f}";
  (stOut, st2) = qrCall st1 root ["status"] True "";
  failIf st2 (not (String.contains "D {f}" stOut)) (fn _ -> "a deleted file is not reported");
  (_, st3) = qrCall st2 root ["restore", "HEAD", f] True "";
  expectSnap st3 root before "undo an uncommitted delete" >>
  bump st3 "undo:uncommitted-delete".

undoDeleteCommitted : SimState -> String -> SimState | coeffect H.QrBin | effect H.Process, IO.
undoDeleteCommitted st root =
  (f, r1) = rngChoice st.rng ["journal.txt", "todo.txt"];
  st1 = withRng st r1;
  before = readSnap root;
  keep = headOf root;
  _ = H.rmFile "{root}/{f}";
  (_, st2) = doCommit st1 root "delete {f}";
  st3 = doPush st2 root;
  (_, st4) = qrCall st3 root ["restore", keep, f] True "";
  _ = expectSnap st4 root before "undo a committed delete";
  (_, st5) = doCommit st4 root "bring back {f}";
  st6 = doPush st5 root;
  bump st6 "undo:committed-delete".

discardPileOfEdits : SimState -> String -> SimState | coeffect H.QrBin | effect H.Process, IO.
discardPileOfEdits st root =
  before = readSnap root;
  (n, r1) = rngInt st.rng 5 15;
  st1 = List.fold (fn cur _ ->
    (f, r2) = rngChoice cur.rng ["journal.txt", "todo.txt"];
    editFile (withRng cur r2) root f
  ) (withRng st r1) (upto n);
  (coin, r2) = rngRange st1.rng 2;
  _ = if coin == 0 and H.fileExists "{root}/todo.txt" then H.rmFile "{root}/todo.txt" else Unit;
  st2 = withRng st1 r2;

  # Plain restore refuses to overwrite a modified file
  st3 = List.fold (fn acc f ->
    (refused, cur) = acc;
    if refused then acc
    else
      beforeF = snapField before f;
      nowF = readOpt root f;
      case beforeF of
        None -> acc
      | Some _ ->
          (case nowF of
             None -> acc
           | Some _ ->
               if not (optStrEq nowF beforeF) then
                 (_, cur2) = qrCall cur root ["restore", "HEAD", f] False "";
                 (True, cur2)
               else acc)
  ) (False, st2) ["journal.txt", "todo.txt"];
  (_, st4) = st3;

  # --force discards changes
  st5 = List.fold (fn cur f ->
    beforeF = snapField before f;
    nowF = readOpt root f;
    case beforeF of
      None -> cur
    | Some _ ->
        if not (optStrEq nowF beforeF) then
          (_, cur2) = qrCall cur root ["restore", "HEAD", f, "--force"] True "";
          cur2
        else cur
  ) st4 ["journal.txt", "todo.txt"];

  _ = expectSnap st5 root before "discard a pile of edits";
  (stOut, st6) = qrCall st5 root ["status"] True "";
  failIf st6 (not (String.startsWith "clean" stOut)) (fn _ -> "not clean after discarding");
  bump st6 "undo:discard-edits".

rollBackSeveral : SimState -> String -> SimState | coeffect H.QrBin | effect H.Process, IO.
rollBackSeveral st root =
  (histOut, st1) = qrCall st root ["history"] True "";
  ids = List.map firstWord (splitLines histOut);
  if List.len ids < 4 then st1
  else
    hi = if List.len ids - 1 < 8 then List.len ids - 1 else 8;
    (idx, r1) = rngInt st1.rng 2 hi;
    back = ids ! idx;
    st2 = withRng st1 r1;
    case findCheckpoint st2.checkpoints back of
      None -> st2
    | Some backSnap ->
        avail = List.filter (fn f -> case snapField backSnap f of Some _ -> True | None -> False) ["journal.txt", "todo.txt"];
        if List.len avail == 0 then st2
        else
          (f, r2) = rngChoice st2.rng avail;
          st3 = withRng st2 r2;
          want = snapSet (readSnap root) f (snapField backSnap f);
          (_, st4) = qrCall st3 root ["restore", back, f, "--force"] True "";
          _ = expectSnap st4 root want "roll {f} back to {String.slice back 0 12}";
          st5 = case findCheckpoint st4.checkpoints (headOf root) of
              Some headSnap ->
                if not (snapEq want headSnap) then
                  (_, s) = doCommit st4 root "roll {f} back";
                  s
                else st4
            | None -> st4;
          st6 = editFile st5 root f;
          (_, st7) = doCommit st6 root "carry on from the old {f}";
          st8 = doPush st7 root;
          bump st8 "undo:roll-back".

restoreOnOtherDevice : SimState -> SimState | coeffect H.QrBin | effect H.Process, IO.
restoreOnOtherDevice st =
  st1 = converge st;
  (f, r1) = rngChoice st1.rng ["journal.txt", "todo.txt"];
  st2 = withRng st1 r1;
  before = readSnap st2.devA;
  case snapField before f of
    None -> st2
  | Some _ ->
      keep = headOf st2.devA;
      _ = H.rmFile "{st2.devA}/{f}";
      (_, st3) = doCommit st2 st2.devA "delete {f} on A";
      st4 = doPush st3 st2.devA;
      (_, st5) = doPull st4 st2.devB;
      _ = failIf st5 (H.fileExists "{st2.devB}/{f}") (fn _ -> "a delete did not reach the other device");
      (_, st6) = qrCall st5 st2.devB ["restore", keep, f] True "";
      _ = expectSnap st6 st2.devB before "restore on the other device";
      (_, st7) = doCommit st6 st2.devB "B brings back {f}";
      st8 = doPush st7 st2.devB;
      (_, st9) = doPull st8 st2.devA;
      expectSnap st9 st2.devA before "restored file reaches the first device" >>
      bump st9 "undo:other-device".

ensureLines : SimState -> String -> Int -> SimState | coeffect H.QrBin | effect H.Process, IO.
ensureLines st f n =
  st1 = converge st;
  ls = linesOf st1.devA f;
  if List.len ls >= n then st1
  else
    extra = List.map (fn i -> "- filler {i}") (upto (n - List.len ls));
    _ = writeLines st1.devA f (ls + extra);
    (_, st2) = doCommit st1 st1.devA "pad {f}";
    st3 = doPush st2 st1.devA;
    converge st3.

sameFileConflict : SimState -> SimState | coeffect H.QrBin | effect H.Process, IO.
sameFileConflict st =
  (f, r1) = rngChoice st.rng ["journal.txt", "todo.txt"];
  st1 = ensureLines (withRng st r1) f 3;
  ls = linesOf st1.devA f;
  (i, r2) = rngRange st1.rng (List.len ls);
  (sa, r3) = buildSentence r2;
  (sb, r4) = buildSentence r3;
  st2 = withRng st1 r4;
  mineA = "{ls ! i} [A: {sa}]";
  mineB = "{ls ! i} [B: {sb}]";
  _ = writeLines st2.devA f (listSet ls i mineA);
  (_, st3) = doCommit st2 st2.devA "A edits line {i} of {f}";
  st4 = doPush st3 st2.devA;
  _ = writeLines st4.devB f (listSet ls i mineB);
  (syncOut, st5) = qrCall st4 st4.devB ["sync", "--json"] False "";
  r = parseJson "sync conflict" (trimToJsonEnd syncOut);
  failIf st5 (jStr "state" r != "conflict") (fn _ -> "a same-line edit did not conflict: {syncOut}");
  hunk = (jArr "hunks" ((jArr "conflicts" r) ! 0)) ! 0;
  oursText = jStrList (jArr "text" (jGet "ours" hunk));
  theirsText = jStrList (jArr "text" (jGet "theirs" hunk));
  oursLine = jNum "line" (jGet "ours" hunk);
  _ = if oursText != ["{mineB}\n"] or theirsText != ["{mineA}\n"] or oursLine != i
    then failSim st5 "conflict not at expected line {i}: {J.render hunk}"
    else Unit;
  committedCid = jStr "committed" r;
  st6 = addCheckpoint st5 committedCid (readSnap st5.devB) True;

  (confOut, st7) = qrCall st6 st6.devB ["conflicts", "--json"] True "";
  remote = jStr "remote" (parseJson "conflicts" confOut);
  (_, theirs) = qrRawOut st7 st7.devB ["show", remote, f];
  _ = writeNow "{st7.devB}/{f}" (String.replace "{mineA}\n" "{mineA}\n{mineB}\n" theirs);
  (cmOut, st8) = qrCall st7 st7.devB ["commit-merge", "B merges {f}"] True "";
  mergeCid = lastWord cmOut;
  st9 = addCheckpoint st8 mergeCid (readSnap st8.devB) True;
  st10 = doPush st9 st9.devB;
  (_, st11) = doPull st10 st10.devA;
  txtA = readNow "{st11.devA}/{f}";
  _ = if not (String.contains mineA txtA) or not (String.contains mineB txtA)
    then failSim st11 "a hand merge lost one side"
    else Unit;
  expectSnap st11 st11.devA (readSnap st11.devB) "after a hand merge" >>
  bump st11 "conflicts-resolved".

sameFileMerge : SimState -> SimState | coeffect H.QrBin | effect H.Process, IO.
sameFileMerge st =
  (f, r1) = rngChoice st.rng ["journal.txt", "todo.txt"];
  st1 = ensureLines (withRng st r1) f 4;
  ls = linesOf st1.devA f;
  (i, r2) = rngRange st1.rng (List.len ls - 2);
  (nA, r3) = rngRange r2 1000000;
  (nB, r4) = rngRange r3 1000000;
  st2 = withRng st1 r4;
  edited = "{ls ! i} (A, {nA})";
  added = "- B appended {nB}";
  _ = writeLines st2.devA f (listSet ls i edited);
  (_, st3) = doCommit st2 st2.devA "A edits line {i} of {f}";
  st4 = doPush st3 st2.devA;
  _ = writeLines st4.devB f (ls + [added]);
  (syncOut, st5) = qrCall st4 st4.devB ["sync", "--json"] True "";
  r = parseJson "same-file merge" syncOut;
  _ = if jStr "state" r != "synced" or jStr "pulled" r != "merged"
    then failSim st5 "edits lines apart did not merge: {syncOut}"
    else Unit;
  st6 = addMine st5 (jStr "committed" r);
  st7 = addCheckpoint st6 (jStr "head" r) (readSnap st6.devB) True;
  want = strJoin "\n" (listSet ls i edited + [added]) + "\n";
  failIf st7 (readNow "{st7.devB}/{f}" != want) (fn _ -> "merge of {f} missing edits");
  (_, st8) = doPull st7 st7.devA;
  expectSnap st8 st8.devA (readSnap st8.devB) "after an automatic merge" >>
  bump st8 "same-file-merges".

bothAppendRules : SimState -> SimState | coeffect H.QrBin | effect H.Process, IO.
bothAppendRules st =
  (f, r1) = rngChoice st.rng ["journal.txt", "todo.txt"];
  st1 = ensureLines (withRng st r1) f 1;
  ls = linesOf st1.devA f;
  (nA, r2) = rngRange st1.rng 1000000;
  (nB, r3) = rngRange r2 1000000;
  st2 = withRng st1 r3;
  la = "- A appended {nA}";
  lb = "- B appended {nB}";
  _ = writeLines st2.devA f (ls + [la]);
  (_, st3) = doCommit st2 st2.devA "A appends to {f}";
  st4 = doPush st3 st2.devA;
  _ = writeLines st4.devB f (ls + [lb]);
  (syncOut, st5) = qrCall st4 st4.devB ["sync", "--json"] True "";
  r = parseJson "both-append merge" syncOut;
  failIf st5 (jStr "state" r != "synced") (fn _ -> "two appends did not merge under rules: {syncOut}");
  st6 = addMine st5 (jStr "committed" r);
  st7 = addCheckpoint st6 (jStr "head" r) (readSnap st6.devB) True;
  want = strJoin "\n" (ls + [la, lb]) + "\n";
  failIf st7 (readNow "{st7.devB}/{f}" != want) (fn _ -> "appends in wrong order");
  (_, st8) = doPull st7 st7.devA;
  expectSnap st8 st8.devA (readSnap st8.devB) "after merged appends" >>
  bump st8 "append-merges".

otherFileOnB : SimState -> SimState | coeffect H.QrBin | effect H.Process, IO.
otherFileOnB st =
  st1 = converge st;
  st2 = editFile st1 st1.devA "journal.txt";
  (_, st3) = doCommit st2 st2.devA "A journal";
  st4 = doPush st3 st2.devA;
  st5 = editFile st4 st4.devB "todo.txt";
  (_, st6) = doCommit st5 st5.devB "B todo";
  (_, st7) = qrCall st6 st6.devB ["push"] False "";
  (pullOut, st8) = doPull st7 st7.devB;
  failIf st8 (not (String.contains "merged remote" pullOut)) (fn _ -> "different-file edit did not merge: {pullOut}");
  st9 = addCheckpoint st8 (headOf st8.devB) (readSnap st8.devB) True;
  st10 = doPush st9 st9.devB;
  st11 = converge st10;
  bump st11 "auto-merges".

runScenario : SimState -> Int -> Int -> SimState | coeffect H.QrBin | effect H.Process, IO.
runScenario st rounds idx =
  elapsed = round1 (F64.ofInt (H.nowUs Unit - st.startedUs) / 1000000.0);
  names = [
    "undo_delete_uncommitted", "undo_delete_committed", "discard_pile_of_edits",
    "roll_back_several", "restore_on_other_device", "same_file_conflict",
    "other_file_on_b", "same_file_merge", "both_append_rules"
  ];
  _ = print "[{elapsed}s] round {rounds}: {names ! idx}";
  if idx == 0 then undoDeleteUncommitted st st.devA
  else if idx == 1 then undoDeleteCommitted (doPush st st.devA) st.devA
  else if idx == 2 then discardPileOfEdits st st.devA
  else if idx == 3 then rollBackSeveral (doPush st st.devA) st.devA
  else if idx == 4 then restoreOnOtherDevice (doPush st st.devA)
  else if idx == 5 then sameFileConflict (doPush st st.devA)
  else if idx == 6 then otherFileOnB (doPush st st.devA)
  else if idx == 7 then sameFileMerge (doPush st st.devA)
  else bothAppendRules (doPush st st.devA).

# ---- Main simulation loop ----------------------------------------------------

simLoop : (fuel : Int | fuel >= 0 and measure fuel) -> Config -> Int -> SimState -> (Int, SimState)
  | coeffect H.QrBin | effect H.Process, IO.
simLoop fuel cfg rounds st =
  elapsedUs = H.nowUs Unit - st.startedUs;
  doneByRounds = cfg.maxRounds > 0 and rounds >= cfg.maxRounds;
  doneByTime = cfg.maxRounds == 0 and elapsedUs >= cfg.seconds * 1000000;
  if fuel <= 0 or doneByRounds or doneByTime then (rounds, st)
  else
    r = rounds + 1;
    st1 = burst st st.devA "burst {r}";
    (roll, rNext) = rngRange st1.rng 10;
    st2 = if roll < 6 then doPush (withRng st1 rNext) st1.devA else withRng st1 rNext;
    st3 = if r % 2 == 0 then runScenario st2 r (((r / 2) - 1) % 9) else st2;
    st4 = checkHistory st3 3;
    (sleepMs, rSleep) = rngInt st4.rng 1000 6000;
    _ = if not cfg.fast then Sys.sleepUs (sleepMs * 1000) else Unit;
    simLoop (fuel - 1) cfg r (withRng st4 rSleep).

runSim : Config -> Unit | coeffect H.QrBin | effect H.Process, IO.
runSim cfg =
  _ = H.assertTrue (not (H.fileExists cfg.workdir)) "workdir already exists: {cfg.workdir}";
  if cfg.remote == "local" then (
    srv = "{cfg.workdir}/local-server";
    _ = H.mkdirAll srv >>
        H.qrOk srv ["init"] >>
        H.qrOk srv ["commit", "seed"];
    port = H.pickPort Unit;
    case with managed (H.qrServer srv port) as H.Server in {
      s = get H.Server;
      runSimWithRemote {
        workdir = cfg.workdir, remote = s.url, tokenfile = "-",
        seconds = cfg.seconds, seed = cfg.seed, maxRounds = cfg.maxRounds, fast = cfg.fast
      }
    } of
      Ok _ -> Unit
    | Err why -> error "local server failed: {why}"
  ) else runSimWithRemote cfg.

runSimWithRemote : Config -> Unit | coeffect H.QrBin | effect H.Process, IO.
runSimWithRemote cfg =
  devA = "{cfg.workdir}/device-a";
  devB = "{cfg.workdir}/device-b";
  _ = List.each H.mkdirAll [devA, devB];

  st0 = {
    rng = cfg.seed,
    startedUs = H.nowUs Unit,
    work = cfg.workdir,
    devA = devA,
    devB = devB,
    remote = cfg.remote,
    counts = [],
    timings = [],
    checkpoints = [],
    mine = [],
    logs = []
  };

  useToken = cfg.tokenfile != "-" and cfg.tokenfile != "none";
  tokenText = if useToken then readNow cfg.tokenfile else "";
  cloneArgs = if useToken then ["clone", cfg.remote, "--token-stdin"] else ["clone", cfg.remote];

  (_, st1) = qrCall st0 devA cloneArgs True tokenText;
  (_, st2) = qrCall st1 devB cloneArgs True tokenText;
  (_, st3) = qrCall st2 devA ["config", "device", "device-a"] True "";
  (_, st4) = qrCall st3 devB ["config", "device", "device-b"] True "";
  (_, st5) = qrCall st4 devB ["config", "merge-rules", "on"] True "";

  st6 = addCheckpoint st5 (headOf devA) (readSnap devA) False;
  _ = writeNow "{devA}/journal.txt" "# journal\n";
  _ = writeNow "{devA}/todo.txt" "# todo\n";
  (_, st7) = doCommit st6 devA "start notes";
  st8 = doPush st7 devA;
  (_, st9) = doPull st8 devB;

  (totalRounds, stDone) = simLoop 10000 cfg 0 st9;
  stPushed = doPush stDone devA;
  stConv = converge stPushed;
  stFinal = checkHistory stConv (List.len stConv.checkpoints);
  writeResults stFinal "PASS" "" >>
  print "PASS: {totalRounds} rounds, {List.len stFinal.mine} commits, {J.render (countsJson stFinal.counts)}".

>!
  cfg = parseArgs (args Unit);
  qr = H.defaultQr Unit;
  with qr as H.QrBin in
    handle H.Process.run spec -> H.liveProcess spec in {
      runSim cfg
    }.
