profile sol, effects.

# tests/textsync.sol -- Text merging and sync integration tests
# Ported from the former textsync.py.
#
# Usage:
#   fpr sol tests/textsync.sol
#   QR=/path/to/qr fpr sol tests/textsync.sol

H = use "harness".
J = use "std/jsondoc".

# ---- JSON helpers ------------------------------------------------------------

parseJson label raw =
  case J.parse raw of
    Ok doc -> doc
  | Err why -> error "invalid JSON from {label}: {why} (raw: {raw})".

jGet k j = case J.get k j of Ok v -> v | Err _ -> J.JNull.
jStr k j = case jGet k j of J.JStr s -> s | _ -> "".
jNum k j = case jGet k j of J.JNum n -> n | _ -> 0 - 1.
jBool k j = case jGet k j of J.JBool b -> b | _ -> False.
jArr k j = case jGet k j of J.JArr xs -> xs | _ -> [].
jIsNull v = case v of J.JNull -> True | _ -> False.

jTruthy v =
  case v of
    J.JNull -> False
  | J.JBool b -> b
  | J.JNum n -> n != 0
  | J.JStr s -> s != ""
  | J.JArr xs -> List.len xs > 0
  | J.JObj kvs -> List.len kvs > 0
  | _ -> True.

jStrList xs = List.map (fn v -> case v of J.JStr s -> s | _ -> "") xs.

# ---- CLI helpers (contracts inferred automatically) --------------------------

jsCode root argv code =
  raw = H.qrCodeOut root (List.append argv ["--json"]) code;
  parseJson "qr {argv}" raw.

js root argv = jsCode root argv 0.

writeFile root name text = writeNow "{root}/{name}" text.
readFile root name = readNow "{root}/{name}".

findByPath target xs =
  case List.filter (fn c -> jStr "path" c == target) xs of
    x :: _ -> x
  | Nil -> error "path '{target}' not found in JSON list".

splitLines text =
  raw = String.split 10 text;
  n = List.len raw;
  if n > 0 and (raw ! (n - 1)) == "" then List.take (n - 1) raw else raw.

lastItem xs = xs ! (List.len xs - 1).

# ---- Blame verification helpers ----------------------------------------------

ownerOfLine : String -> List String -> List J.Json -> J.Json.
ownerOfLine target lines ranges =
  found = List.filter (fn rg ->
    s = jNum "start" rg;
    e = jNum "end" rg;
    slice = List.take (e - s) (List.drop s lines);
    List.any (fn ln -> ln == target) slice) ranges;
  case found of
    rg :: _ -> jGet "commit" rg
  | Nil -> error "line '{target}' not covered by blame ranges".

blameAuthor bl lines line =
  cid = case ownerOfLine line lines (jArr "ranges" bl) of
    J.JStr s -> s
  | _ -> error "expected commit id for line '{line}'";
  jStr "author" (jGet cid (jGet "commits" bl)).

# ---- Test stages -------------------------------------------------------------

stageBasics a b =
  stage "Device Names, Measured Changes, Sync & Non-Overlapping Merge" {
    _ = H.qrOk a ["config", "device", "laptop"] >>
        H.qrOk b ["config", "device", "phone"];
    cfgA = parseJson "config" (H.qrOk a ["config"]);
    _ = H.assertTrue (jStr "device" cfgA == "laptop") "device name persisted" >>
        H.qrCode a ["config", "device", ""] 1 >>
        H.qrCode a ["config", "nonsense"] 2;

    # status --json measures what changed
    _ = writeFile a "todo.txt" "Groceries\n- oat milk\n- eggs\n- bread\n- rice\n- tea\n- apples\n" >>
        H.writeRaw "{a}/photo.bin" "\\000\\002binary" >>
        writeFile a "new.txt" "a\nb\n";
    st = js a ["status"];
    changes = jArr "changes" st;
    _ = H.assertTrue (jStr "device" st == "laptop" and jStr "sync" st == "same" and not (jTruthy (jGet "conflicts" st))) "status header";
    chTodo = findByPath "todo.txt" changes;
    _ = H.assertTrue (jStr "change" chTodo == "M" and jBool "text" chTodo and jNum "added" chTodo == 2 and jNum "removed" chTodo == 1 and jNum "lines" chTodo == 6) "todo.txt change metrics";
    chBin = findByPath "photo.bin" changes;
    _ = H.assertTrue (not (jBool "text" chBin) and jStr "change" chBin == "M") "photo.bin change metrics";
    chNew = findByPath "new.txt" changes;
    _ = H.assertTrue (jStr "change" chNew == "A" and jNum "added" chNew == 2) "new.txt change metrics" >>
        H.qrOk a ["restore", "HEAD", "photo.bin", "--force"] >>
        H.rmFile "{a}/new.txt";

    # sync: commit, push; auto message names what changed
    r1 = js a ["sync"];
    _ = H.assertTrue (jStr "state" r1 == "synced" and jTruthy (jGet "committed" r1) and jGet "pushed" r1 == jGet "committed" r1) "first sync";
    h0 = (case js a ["history"] of J.JArr (x :: _) -> x | _ -> error "empty history");
    _ = H.assertTrue (jStr "author" h0 == "laptop" and jStr "message" h0 == "auto: todo.txt +2 -1") "auto commit metadata" >>
        H.assertTrue (jStr "sync" (js a ["status"]) == "same") "status synced after push";
    r2 = js a ["sync"];
    _ = H.assertTrue (jStr "state" r2 == "synced" and not (jTruthy (jGet "committed" r2)) and not (jTruthy (jGet "pushed" r2))) "no-op sync";

    # edits with a kept line between them merge, rules or not
    _ = writeFile b "todo.txt" "Groceries\n- milk\n- eggs\n- rye bread\n- rice\n- tea\n";
    r3 = js b ["sync"];
    _ = H.assertTrue (jStr "state" r3 == "synced" and jStr "pulled" r3 == "merged") "non-overlapping merge" >>
        H.assertTrue (readFile b "todo.txt" == "Groceries\n- oat milk\n- eggs\n- rye bread\n- rice\n- tea\n- apples\n") "merged todo.txt text" >>
        js a ["sync"] >>
        H.assertTrue (readFile a "todo.txt" == readFile b "todo.txt") "a and b converged";
    print "Device names, measured changes, sync, and merges of different lines: PASS"
  }.

stageConcurrentAppends a b =
  stage "Concurrent Appends & Merge Rules" {
    _ = writeFile a "todo.txt" (readFile a "todo.txt" + "- pears\n") >>
        js a ["sync"] >>
        writeFile b "todo.txt" (readFile b "todo.txt" + "- plums\n");
    r = jsCode b ["sync"] 3;
    c0 = (jArr "conflicts" r) ! 0;
    _ = H.assertTrue (jStr "state" r == "conflict" and jStr "kind" c0 == "text") "append conflict without rules";
    hunk = (jArr "hunks" c0) ! 0;
    _ = H.assertTrue (jStrList (jArr "text" (jGet "base" hunk)) == [] and jStrList (jArr "text" (jGet "ours" hunk)) == ["- plums\n"] and jStrList (jArr "text" (jGet "theirs" hunk)) == ["- pears\n"]) "append hunk contents" >>
        H.assertTrue (jTruthy (jGet "conflicts" (js b ["status"])) and jStr "path" ((jArr "files" (js b ["conflicts"])) ! 0) == "todo.txt") "conflict recorded" >>
        H.assertTrue (String.endsWith "- plums\n" (readFile b "todo.txt")) "working file untouched on conflict" >>
        H.qrOk b ["config", "merge-rules", "on"];
    r2 = js b ["sync"];
    _ = H.assertTrue (jStr "state" r2 == "synced" and jStr "pulled" r2 == "merged") "append merged with rules on" >>
        H.assertTrue (String.endsWith "- pears\n- plums\n" (readFile b "todo.txt")) "remote lines placed first" >>
        H.assertTrue (String.trim (H.qrOk b ["conflicts"]) == "no conflicts") "conflicts cleared" >>
        js a ["sync"];
    print "Concurrent appends: a conflict without the rules, the remote's first with them: PASS"
  }.

stageSameLineConflict a b =
  stage "Same-Line Conflict & In-Progress Resolution" {
    _ = writeFile a "todo.txt" (String.replace "- eggs" "- 6 eggs" (readFile a "todo.txt")) >>
        js a ["sync"] >>
        writeFile b "todo.txt" (String.replace "- eggs" "- 12 eggs" (readFile b "todo.txt"));
    r = jsCode b ["sync"] 3;
    hunk = (jArr "hunks" ((jArr "conflicts" r) ! 0)) ! 0;
    _ = H.assertTrue (jStrList (jArr "text" (jGet "ours" hunk)) == ["- 12 eggs\n"] and jStrList (jArr "text" (jGet "theirs" hunk)) == ["- 6 eggs\n"]) "same-line hunk";
    remote = jStr "remote" (js b ["conflicts"]);
    theirs = H.qrOk b ["show", remote, "todo.txt"];
    _ = writeFile b "todo.txt" (String.replace "- 6 eggs" "- 6 or 12 eggs" theirs);
    before = case js b ["history"] of J.JArr (x :: _) -> jStr "id" x | _ -> error "empty history";
    r2 = jsCode b ["sync"] 3;
    after = case js b ["history"] of J.JArr (x :: _) -> jStr "id" x | _ -> error "empty history";
    _ = H.assertTrue (not (jTruthy (jGet "committed" r2)) and after == before) "sync leaves resolution alone" >>
        H.assertTrue (String.contains "6 or 12 eggs" (readFile b "todo.txt")) "resolution text preserved" >>
        H.qrOk b ["commit-merge", "eggs: both"] >>
        H.assertTrue (not (jTruthy (jGet "conflicts" (js b ["status"])))) "conflicts cleared after commit-merge" >>
        H.assertTrue (jStr "state" (js b ["sync"]) == "synced") "post-merge sync" >>
        js a ["sync"] >>
        H.assertTrue (readFile a "todo.txt" == readFile b "todo.txt" and String.contains "- 6 or 12 eggs\n" (readFile a "todo.txt")) "a and b share resolved text";
    print "Same line changed two ways: a conflict; a resolution in progress is left alone: PASS"
  }.

stageConflictKindsAndMerges a b =
  stage "All Conflict Kinds, JSON Field Merge & Double Adds" {
    _ = writeFile a "prefs.json" (J.render (J.JObj [("theme", J.JStr "dark"), ("font", J.JNum 12)])) >>
        H.writeRaw "{a}/photo.bin" "\\000A" >>
        writeFile a "gone.txt" "edited\n" >>
        js a ["sync"] >>
        writeFile b "prefs.json" (J.render (J.JObj [("theme", J.JStr "blue"), ("font", J.JNum 12)])) >>
        H.writeRaw "{b}/photo.bin" "\\000B" >>
        H.rmFile "{b}/gone.txt";
    r = jsCode b ["sync"] 3;
    cs = jArr "conflicts" r;
    _ = H.assertTrue (List.len cs == 3) "three conflicts reported together" >>
        H.assertTrue (jStr "kind" (findByPath "prefs.json" cs) == "json") "json conflict kind" >>
        H.assertTrue (jStr "kind" (findByPath "photo.bin" cs) == "binary") "binary conflict kind" >>
        H.assertTrue (jStr "kind" (findByPath "gone.txt" cs) == "delete/modify") "delete/modify conflict kind";

    # take theirs for all three
    remote = jStr "remote" (js b ["conflicts"]);
    _ = List.each (fn f -> ( _ = H.qrOk b ["restore", remote, f, "--force"]; Unit )) ["prefs.json", "photo.bin", "gone.txt"];
    _ = H.qrOk b ["commit-merge", "take theirs"] >>
        js b ["sync"] >>
        js a ["sync"];

    # non-overlapping JSON fields merge
    _ = writeFile a "prefs.json" (J.render (J.JObj [("theme", J.JStr "dark"), ("font", J.JNum 14)])) >>
        js a ["sync"] >>
        writeFile b "prefs.json" (J.render (J.JObj [("theme", J.JStr "dark"), ("font", J.JNum 12), ("lang", J.JStr "en")])) >>
        H.assertTrue (jStr "pulled" (js b ["sync"]) == "merged") "JSON fields merged";
    prefs = parseJson "prefs.json" (readFile b "prefs.json");
    _ = H.assertTrue (jStr "theme" prefs == "dark" and jNum "font" prefs == 14 and jStr "lang" prefs == "en") "merged JSON fields" >>
        js a ["sync"];

    # file added on both sides merges as text from nothing, with the rules
    _ = writeFile a "ideas.txt" "from a\n" >>
        js a ["sync"] >>
        writeFile b "ideas.txt" "from b\n" >>
        H.assertTrue (jStr "pulled" (js b ["sync"]) == "merged") "double add merged";
    ideaLines = splitLines (readFile b "ideas.txt");
    _ = H.assertTrue (List.len ideaLines == 2 and List.any (fn x -> x == "from a") ideaLines and List.any (fn x -> x == "from b") ideaLines) "both double-add lines kept" >>
        js a ["sync"];
    print "Conflict kinds named together (text, json, binary, delete/modify); JSON fields and double adds merge: PASS"
  }.

stageBlame a =
  stage "Blame Across Merges & Uncommitted Lines" {
    _ = writeFile a "todo.txt" (readFile a "todo.txt" + "- not yet committed\n");
    bl = js a ["blame", "todo.txt"];
    ls = splitLines (readFile a "todo.txt");
    _ = H.assertTrue (jNum "lines" bl == List.len ls) "blame line count" >>
        H.assertTrue (jIsNull (ownerOfLine "- not yet committed" ls (jArr "ranges" bl))) "uncommitted line has null commit" >>
        H.assertTrue (blameAuthor bl ls "Groceries" == "local") "blame Groceries" >>
        H.assertTrue (blameAuthor bl ls "- rye bread" == "phone") "blame rye bread" >>
        H.assertTrue (blameAuthor bl ls "- pears" == "laptop") "blame pears" >>
        H.assertTrue (blameAuthor bl ls "- plums" == "phone") "blame plums" >>
        H.assertTrue (blameAuthor bl ls "- 6 or 12 eggs" == "phone") "blame 6 or 12 eggs";
    textBlame = splitLines (H.qrOk a ["blame", "todo.txt"]);
    _ = H.assertTrue (String.startsWith "uncommitted" (lastItem textBlame)) "text blame ends with uncommitted" >>
        H.qrCode a ["blame", "missing.txt"] 1;
    print "Blame: lines traced through merges to their checkpoint and device: PASS"
  }.

stageResolve a b =
  stage "Resolve Choices & Commit-Merge Validation" {
    _ = js a ["sync"] >>
        js b ["sync"] >>
        writeFile a "todo.txt" (String.replace "- tea" "- green tea" (readFile a "todo.txt")) >>
        writeFile a "ideas.txt" (readFile a "ideas.txt" + "laptop idea\n") >>
        js a ["sync"] >>
        writeFile b "todo.txt" (String.replace "Groceries" "GROCERIES" (String.replace "- tea" "- black tea" (readFile b "todo.txt"))) >>
        jsCode b ["sync"] 3;
    rec = js b ["conflicts"];
    _ = H.assertTrue (jStr "localAuthor" rec == "phone" and jStr "remoteAuthor" rec == "laptop") "conflict authors";

    checkPick item = (
      (pick, want) = item;
      _ = H.qrOk b ["resolve", "todo.txt", pick];
      t = readFile b "todo.txt";
      H.assertTrue (String.contains want t and String.startsWith "GROCERIES" t and (String.contains "black" want or not (String.contains "black" t))) "resolve {pick}"
    );
    _ = List.each checkPick [("ours", "- black tea\n"), ("theirs", "- green tea\n"), ("both", "- green tea\n- black tea\n")];

    _ = H.qrCode b ["resolve", "todo.txt", "sideways"] 2 >>
        H.qrCode b ["resolve", "ideas.txt", "ours"] 1 >>
        H.assertTrue (not (String.contains "laptop idea" (readFile b "ideas.txt"))) "non-conflicting file not prematurely updated" >>
        writeFile b "stray.txt" "x";
    strayMsg = H.qrCode b ["commit-merge", "tea"] 1;
    _ = H.assertTrue (String.contains "changed outside the conflicting files: stray.txt" strayMsg) "stray file blocks commit-merge" >>
        H.rmFile "{b}/stray.txt" >>
        H.qrOk b ["commit-merge", "tea: both"] >>
        H.assertTrue (String.contains "laptop idea" (readFile b "ideas.txt") and not (jTruthy (jGet "conflicts" (js b ["status"])))) "commit-merge applies remote non-conflicting files" >>
        H.assertTrue (List.len (jArr "changes" (js b ["status"])) == 0) "clean workspace after commit-merge";
    h0 = case js b ["history"] of J.JArr (x :: _) -> x | _ -> error "empty history";
    _ = H.assertTrue (List.len (jArr "parents" h0) == 2 and jStr "author" h0 == "phone" and jStr "message" h0 == "tea: both") "merge commit has 2 parents" >>
        js b ["sync"] >>
        js a ["sync"] >>
        H.assertTrue (readFile a "todo.txt" == readFile b "todo.txt" and readFile a "ideas.txt" == readFile b "ideas.txt") "final convergence";
    print "Resolve picks ours, theirs or both; commit-merge finishes the whole merge: PASS"
  }.

stageSolo base =
  stage "Sync Without Remote" {
    solo = "{base}/solo";
    _ = H.mkdirAll solo >>
        H.qrOk solo ["init"] >>
        writeFile solo "n.txt" "x\n";
    r = js solo ["sync"];
    _ = H.assertTrue (jStr "state" r == "local" and jTruthy (jGet "committed" r)) "solo sync commits locally";
    print "Sync without a remote: PASS"
  }.

runSuite _ =
  base = get H.Repo;
  srv = "{base}/srv";
  a = "{base}/a";
  b = "{base}/b";
  _ = List.each H.mkdirAll [srv, a, b] >>
      H.qrOk srv ["init"] >>
      writeFile srv "todo.txt" "Groceries\n- milk\n- eggs\n- bread\n- rice\n- tea\n" >>
      writeFile srv "prefs.json" (J.render (J.JObj [("theme", J.JStr "light"), ("font", J.JNum 12)])) >>
      H.writeRaw "{srv}/photo.bin" "\\000\\001binary" >>
      writeFile srv "gone.txt" "soon edited and deleted\n" >>
      H.qrOk srv ["commit", "seed"];
  port = H.pickPort Unit;

  _ = case with managed (H.qrServer srv port) as H.Server in {
    s = get H.Server;
    _ = H.qrOk a ["clone", str s.port] >>
        H.qrOk b ["clone", str s.port] >>
        stageBasics a b >>
        stageConcurrentAppends a b >>
        stageSameLineConflict a b >>
        stageConflictKindsAndMerges a b >>
        stageBlame a;
    stageResolve a b
  } of
    Ok _ -> Unit
  | Err why -> error "server session failed: {why}";

  stageSolo base.

>!
  qr = H.defaultQr Unit;
  with qr as H.QrBin in
    handle H.Process.run spec -> H.liveProcess spec in {
      case with managed (H.managedTempDir "qrepo-textsync-test") as H.Repo in {
        runSuite Unit
      } of
        Ok _ -> Unit
      | Err why -> error "textsync failed: {why}"
    }.
