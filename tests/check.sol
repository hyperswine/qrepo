profile sol, effects.

# tests/check.sol -- Disposable-repository integration tests; no changes to
# real workspaces. Ported from the former check.py.
#
# Usage:
#   fpr sol tests/check.sol
#   QR=/path/to/qr QR_FAULT=/path/to/qr-fault fpr sol tests/check.sol

H = use "harness".
J = use "std/jsondoc".
L = use "std/list".
O = use "std/order".

# A second managed temp dir (the Python's nested "qrepo-outside-" dirs).
Outside = Coeffect String.

# ---- process helpers (30 s timeout, as check.py's subprocess calls) ---------

shRun : String -> List String -> ProcessResult | effect H.Process.
shRun script args =
  case perform H.Process.run (ProcessSpec ("/bin/sh" :: "-c" :: script :: "sh" :: args) "" [] "" 30000) of
    Ok res -> res
  | Err msg -> error "sh {script}: {msg}".

shOk script args =
  ProcessResult status out err = shRun script args;
  if status == 0 then out else error "sh {script} {args} exited {status}: {out}{err}".

# command(root, *args, ok=...): stdout + stderr, exit status checked
command : String -> List String -> Bool -> String | coeffect H.QrBin | effect H.Process.
command root argv ok =
  qr = get H.QrBin;
  case perform H.Process.run (ProcessSpec (qr :: "--root" :: root :: argv) "" [] "" 30000) of
    Ok (ProcessResult status out err) ->
      if (status == 0) == ok then out + err
      else error "{argv}: exit {status}\n{out}\n{err}"
  | Err msg -> error "qr {argv}: {msg}".

cmdOk root argv = command root argv True.
cmdFail root argv = command root argv False.

# command(root, *args, raw=True): the exact stdout bytes. Proc.runNow decodes
# stdout as UTF-8, so binary output goes through a file.
commandRaw root argv =
  qr = get H.QrBin;
  outFile = "{root}.raw-stdout";
  _ = shOk "out=$1; shift; exec \"$@\" > \"$out\"" (outFile :: qr :: "--root" :: root :: argv);
  bytes = readFileBytes outFile;
  H.rmFile outFile >>
  bytes.

# ---- byte helpers ------------------------------------------------------------

utf8 s = unwrap (Utf8.encode s).

# writeBytes is queued until the statement commits, which would refuse the
# later Proc.runNow calls; a write stream lands now.
writeBytesNow : String -> Bytes -> Unit.
writeBytesNow path bytes =
  w = unwrap (Stream.openWrite path 65536);
  (r, w2) = Stream.writeChunk bytes w;
  unwrap (Stream.closeWrite w2 |>? (fn _ -> r)).

# readBytes keeps a snapshot for the statement, so a file read twice would
# answer its first contents; a read stream sees the disk now.
readFileBytes : String -> Bytes.
readFileBytes path =
  r = unwrap (Stream.openRead path 65536);
  (chunks, r2) = Stream.foldChunks (fn acc chunk -> chunk :: acc) [] r;
  data = unwrap (Stream.closeRead r2 |>? (fn _ -> chunks));
  Bytes.concat (L.reverse data).

# ---- repository readers ------------------------------------------------------

objectOf : String -> String -> String -> Bytes.
objectOf root oid kind =
  raw = readFileBytes "{root}/.qrepo/objects/{oid}";
  _ = H.assertTrue (Hex.encode (Sha256.bytes raw) == oid) "object {oid} hashes to its name";
  prefix = utf8 (kind + "\n");
  n = Bytes.len prefix;
  H.assertTrue (Bytes.len raw >= n and unwrap (Bytes.slice 0 n raw) == prefix) "object {oid} is a {kind}" >>
  unwrap (Bytes.slice n (Bytes.len raw - n) raw).

parseJson label raw =
  case J.parse raw of
    Ok doc -> doc
  | Err why -> error "invalid JSON from {label}: {why} (raw: {raw})".

jGet k j = case J.get k j of Ok v -> v | Err _ -> J.JNull.
jStr k j = case jGet k j of J.JStr s -> s | _ -> "".
jHas k j = case J.get k j of Ok _ -> True | Err _ -> False.
jStrs v = case v of J.JArr xs -> List.map (fn x -> case x of J.JStr s -> s | _ -> "") xs | _ -> error "expected an array".

record root oid = parseJson "commit {oid}" (unwrap (Utf8.decode (objectOf root oid "commit"))).
tree root oid = parseJson "tree of {oid}" (unwrap (Utf8.decode (objectOf root (jStr "root_state" (record root oid)) "tree"))).

# Order-insensitive JSON comparison, like comparing Python dicts. The merge
# cases hold one level of keys over scalars, so sorting the top-level keys is
# enough (a recursive version would have to be marked unsafe).
canon j =
  case j of
    J.JObj kvs -> J.JObj (L.sortBy O.string (fn kv -> (case kv of (k, _) -> k)) kvs)
  | other -> other.

# ---- Stage 1: snapshots ------------------------------------------------------

contentsText = "hello café 🌱\n".

binaryList = (r = List.range 0 255; List.append r (List.append r r)).

stageSnapshots root =
  _ = cmdOk root ["init"] >>
      cmdFail root ["init"];
  contents = utf8 contentsText;
  _ = writeNow "{root}/a.txt" contentsText >>
      writeNow "{root}/same.txt" contentsText >>
      H.mkdirAll "{root}/sub" >>
      writeNow "{root}/sub/x.txt" "nested\n";
  binary = unwrap (Bytes.fromList binaryList);
  _ = writeBytesNow "{root}/binary" binary >>
      cmdOk root ["commit", "first"];
  first = H.head root;
  t = tree root first;
  _ = H.assertTrue (jGet "a.txt" t == jGet "same.txt" t) "identical files share a blob" >>
      H.assertTrue (objectOf root (jStr "a.txt" t) "blob" == contents) "a.txt blob" >>
      H.assertTrue (objectOf root (jStr "binary" t) "blob" == binary) "binary blob" >>
      H.assertTrue (commandRaw root ["show", "HEAD", "binary"] == binary) "show binary" >>
      H.assertTrue (commandRaw root ["show", "HEAD", "a.txt"] == contents) "show a.txt" >>
      H.assertTrue (jStrs (jGet "parents" (record root first)) == []) "first commit has no parents" >>
      H.assertTrue (String.contains "clean" (cmdOk root ["status"])) "clean after first commit" >>
      cmdOk root ["tag", "v1"] >>
      cmdFail root ["tag", "v1"] >>
      writeNow "{root}/a.txt" "updated\n" >>
      H.rmFile "{root}/same.txt";
  s = cmdOk root ["status"];
  _ = H.assertTrue (String.contains "M a.txt" s and String.contains "D same.txt" s) "status lists changes: {s}" >>
      H.assertTrue (String.contains "updated" (cmdOk root ["diff"])) "diff shows the edit" >>
      cmdFail root ["restore", "v1", "a.txt"] >>
      cmdOk root ["restore", "v1", "a.txt", "--force"] >>
      H.assertTrue (readFileBytes "{root}/a.txt" == contents) "forced restore of a.txt" >>
      cmdFail root ["restore", "v1", "../outside", "--force"] >>
      cmdOk root ["commit", "remove duplicate"];
  second = H.head root;
  _ = H.assertTrue (jStrs (jGet "parents" (record root second)) == [first]) "second commit's parent";
  hist = cmdOk root ["history"];
  _ = H.assertTrue (String.contains first hist and String.contains second hist) "history lists both commits" >>
      cmdFail root ["commit", "unchanged"] >>
      H.assertTrue (H.head root == second) "refused commit leaves HEAD" >>
      writeNow "{root}/binary" "changed" >>
      cmdOk root ["restore", "v1", "binary", "--force"] >>
      H.assertTrue (readFileBytes "{root}/binary" == binary) "forced restore of binary" >>
      H.mkdirAll "{root}/ignored" >>
      writeNow "{root}/ignored/data" "skip" >>
      cmdOk root ["ignore", "ignored/"] >>
      cmdOk root ["commit", "ignore directory"] >>
      H.assertTrue (not (jHas "ignored/data" (tree root (H.head root)))) "ignored file not in tree";
  # ignored directories must actually be pruned
  shOk "ln -s \"$1\" \"$1/ignored/loop\"" [root] >>
  H.assertTrue (String.contains "clean" (cmdOk root ["status"])) "pruned ignored loop" >>
  print "Snapshots, binary/Unicode, deduplication, tags, history, restore and pruning: PASS".

# ---- Stage 2: filesystem safety ----------------------------------------------

# Forced restore through a symlinked parent is refused.
traversal root =
  out = get Outside;
  writeNow "{out}/x.txt" "untouched" >>
  shOk "ln -s \"$1\" \"$2/sub\"" [out, root] >>
  cmdFail root ["restore", "v1", "sub/x.txt", "--force"] >>
  H.assertTrue (readNow "{out}/x.txt" == "untouched") "outside file untouched" >>
  H.rmFile "{root}/sub".

# Ref publication replaces an inode, never truncates a hardlinked outside file.
hardlink root =
  outside = "{get Outside}/ref";
  old = H.head root;
  writeNow outside old >>
  H.rmFile "{root}/.qrepo/HEAD" >>
  shOk "ln \"$1\" \"$2\"" [outside, "{root}/.qrepo/HEAD"] >>
  writeNow "{root}/new" "new" >>
  cmdOk root ["commit", "hardlink safety"] >>
  H.assertTrue (readNow outside == old and H.head root != old) "hardlinked ref replaced, not truncated".

# Run qr in a child process, its output discarded and its status passed on.
qrChild root argv =
  qr = get H.QrBin;
  unwrap (Child.open ("/bin/sh" :: "-c" :: "\"$@\" >/dev/null 2>&1; s=$?; echo done; exit $s" :: "sh" :: qr :: "--root" :: root :: argv)).

# QRepo processes serialize: one winner, one unchanged refusal.
concurrency root =
  _ = writeNow "{root}/new" "race";
  c1 = qrChild root ["commit", "concurrent 1"];
  c2 = qrChild root ["commit", "concurrent 2"];
  s1 = unwrap (Child.wait 30000 c1);
  s2 = unwrap (Child.wait 30000 c2);
  codes = L.sortBy O.int (fn x -> x) [s1, s2];
  H.assertTrue (codes == [0, 1]) "concurrent commits exit {codes}".

lockHolderScript = "use Fcntl qw(:flock); open(my $f, '+<', $ARGV[0]) or die $!; flock($f, LOCK_EX) or die $!; $| = 1; print \"locked\\n\"; my $l = <STDIN>; flock($f, LOCK_UN); exit 0".

# Another holder of command.lock must block all repository access.
locking root =
  holder = unwrap (Child.open ["perl", "-e", lockHolderScript, "{root}/.qrepo/command.lock"]);
  (ready, holder2) = Child.expect "locked\n" 10000 holder;
  _ = unwrap ready;
  p = qrChild root ["status"];
  (early, p2) = Child.read 64 150 p;
  # nothing within 150 ms (not "done", not end of output) means still blocked
  stillRunning = case early of
    Ok seen -> Bytes.len seen == 0
  | Err _ -> False;
  released = unwrap (Child.wait 10000 holder2);
  status = unwrap (Child.wait 10000 p2);
  H.assertTrue stillRunning "status blocks while command.lock is held" >>
  H.assertTrue (released == 0) "lock holder exited cleanly" >>
  H.assertTrue (status == 0) "status after the lock is released exits {status}".

invalidNameScript = "my $p = $ARGV[0] . \"/invalid-\\xff\"; if ($ARGV[1] eq 'rm') \{ unlink($p) or die $!; exit 0 } if (open(my $f, '>', $p)) \{ close $f; print \"created\"; exit 0 } if ($!\{EILSEQ}) \{ print \"refused\"; exit 0 } die \"$!\"".

invalidName root =
  case perform H.Process.run (ProcessSpec ["perl", "-e", invalidNameScript, root, "create"] "" [] "" 30000) of
    Ok (ProcessResult 0 "refused" _) -> print "Host filesystem already refuses invalid UTF-8 filenames"
  | Ok (ProcessResult 0 "created" _) ->
      _ = cmdFail root ["status"];
      (case perform H.Process.run (ProcessSpec ["perl", "-e", invalidNameScript, root, "rm"] "" [] "" 30000) of
          Ok (ProcessResult 0 _ _) -> Unit
        | Ok (ProcessResult code out err) -> error "removing the invalid name exited {code}: {out}{err}"
        | Err msg -> error msg)
  | Ok (ProcessResult code out err) -> error "creating an invalid UTF-8 name exited {code}: {out}{err}"
  | Err msg -> error msg.

stageSafety root =
  # What is not versioned is skipped and said; it does not stop the scan, and
  # a link is never followed into what it names.
  _ = shOk "ln -s /tmp \"$1/escape\"" [root];
  s = cmdOk root ["status"];
  _ = H.assertTrue (String.contains "skipped (not versioned): escape" s and String.contains "clean" s) "symlink skipped: {s}" >>
      H.rmFile "{root}/escape" >>
      shOk "mkfifo \"$1/pipe\"" [root];
  s2 = cmdOk root ["status"];
  _ = H.assertTrue (String.contains "skipped (not versioned): pipe" s2 and String.contains "clean" s2) "fifo skipped: {s2}" >>
      H.rmFile "{root}/pipe";
  # Parent traversal/symlink refusal during a forced restore.
  _ = shOk "rm \"$1/sub/x.txt\" && rmdir \"$1/sub\"" [root];
  _ = case with managed (H.managedTempDir "qrepo-outside") as Outside in { traversal root } of
    Ok _ -> Unit
  | Err why -> error "traversal: {why}";
  _ = cmdOk root ["restore", "v1", "sub/x.txt", "--force"] >>
      H.assertTrue (readNow "{root}/sub/x.txt" == "nested\n") "restored sub/x.txt";
  _ = case with managed (H.managedTempDir "qrepo-outside") as Outside in { hardlink root } of
    Ok _ -> Unit
  | Err why -> error "hardlink: {why}";
  _ = concurrency root >>
      locking root >>
      invalidName root;
  current = H.head root;
  appendNow "{root}/.qrepo/objects/{current}" " " >>
  cmdFail root ["history"] >>
  cmdFail root ["commit", "corrupt"] >>
  H.assertTrue (H.head root == current) "corrupt object leaves HEAD" >>
  print "Symlinks, special files, hardlinks, traversal, locking, concurrency, integrity: PASS".

# ---- Stage 3: JSON merge -----------------------------------------------------

writeJson root name value = writeNow "{root}/{name}" (J.render value).

mergeOk root b l r expected =
  _ = writeJson root "b" b >>
      writeJson root "l" l >>
      writeJson root "r" r;
  out = cmdOk root ["merge-json", "b", "l", "r"];
  H.assertTrue (canon (parseJson "merge-json" out) == canon expected) "merge-json gave {out}, expected {J.render expected}".

mergeFail root b l r =
  writeJson root "b" b >>
  writeJson root "l" l >>
  writeJson root "r" r >>
  cmdFail root ["merge-json", "b", "l", "r"] >>
  Unit.

obj kvs = J.JObj (List.map (fn kv -> (case kv of (k, v) -> (k, J.JNum v))) kvs).

stageMerge root =
  _ = cmdOk root ["init"];
  base = obj [("a", 1), ("b", 1)];
  left = obj [("a", 2), ("b", 1)];
  right = obj [("a", 1), ("b", 2)];
  mergeOk root base left right (obj [("a", 2), ("b", 2)]) >>
  mergeFail root base left (obj [("a", 3), ("b", 1)]) >>
  mergeFail root base (obj [("b", 1)]) left >>
  mergeOk root (J.JObj []) (J.JObj [("x", J.JNull)]) (J.JObj []) (J.JObj [("x", J.JNull)]) >>
  mergeOk root base left left left >>
  mergeFail root (J.JArr []) (J.JArr [J.JNum 1]) (J.JArr [J.JNum 2]) >>
  print "Recursive JSON merge, conflicts, null/absence, atomic arrays: PASS".

# ---- Stage 4: crash injection ------------------------------------------------

crashAt faultQr stage =
  root = get H.Repo;
  _ = cmdOk root ["init"] >>
      writeNow "{root}/a" "old" >>
      cmdOk root ["commit", "old"];
  old = H.head root;
  _ = writeNow "{root}/a" "new";
  spec = ProcessSpec [faultQr, "--root", root, "commit", "new"] "" [("QREPO_FAULT", "{stage}:.qrepo/HEAD")] "" 30000;
  _ = case perform H.Process.run spec of
    Ok (ProcessResult 86 _ _) -> Unit
  | Ok (ProcessResult code out err) -> error "fault {stage}: exit {code} (expected 86): {out}{err}"
  | Err msg -> error "fault {stage}: {msg}";
  new = H.head root;
  _ = H.assertTrue ((new == old) == (stage == "before")) "HEAD after death {stage} publication";
  t = tree root new;
  want = if stage == "before" then "old" else "new";
  _ = H.assertTrue (objectOf root (jStr "a" t) "blob" == utf8 want) "tree after death {stage} publication" >>
      cmdOk root ["history"];
  if stage == "before" then (_ = cmdOk root ["commit", "retry"]; Unit) else Unit.

stageCrash faultQr =
  _ = List.each (fn stage ->
        (case with managed (H.managedTempDir "qrepo-crash-test") as H.Repo in { crashAt faultQr stage } of
            Ok _ -> Unit
          | Err why -> error "crash test {stage}: {why}")) ["before", "after"];
  print "Process death immediately before/after HEAD publication: PASS".

faultQrPath _ =
  case unwrap (Env.get "QR_FAULT") of
    EnvText value -> value
  | EnvMissing -> "".

# ---- main --------------------------------------------------------------------

>!
  qr = H.defaultQr Unit;
  with qr as H.QrBin in
    handle H.Process.run spec -> H.liveProcess spec in {
      _ = case with managed (H.managedTempDir "qrepo-native-test") as H.Repo in {
        root = get H.Repo;
        _ = stageSnapshots root;
        stageSafety root
      } of
        Ok _ -> Unit
      | Err why -> error "native test failed: {why}";
      _ = case with managed (H.managedTempDir "qrepo-merge-test") as H.Repo in {
        stageMerge (get H.Repo)
      } of
        Ok _ -> Unit
      | Err why -> error "merge test failed: {why}";
      _ = print "Native QRepo integration: PASS";
      faultQr = faultQrPath Unit;
      if faultQr != "" then stageCrash faultQr
      else print "Crash injection skipped (set QR_FAULT to the test-only binary)"
    }.
