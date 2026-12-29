profile sol, effects.

# tests/fixes.sol -- One regression per fault found in review (2026-09-29).
# Disposable roots.  (Ported from the former fixes.py.)
#
# Usage:
#   fpr sol tests/fixes.sol
#   QR=/path/to/qr QR_FAULT=/path/to/qr-fault fpr sol tests/fixes.sol
#
# Case 6 runs only when QR_FAULT names a qr built with -DQREPO_TEST_FAULTS.

H = use "harness".
J = use "std/jsondoc".

# ---- small helpers -----------------------------------------------------------

shell : String -> ProcessResult | effect H.Process.
shell script =
  case perform H.Process.run (ProcessSpec ["/bin/sh", "-c", script] "" [] "" 0) of
    Ok res -> res
  | Err msg -> error "sh {script}: {msg}".

shellOk : String -> String | effect H.Process.
shellOk script =
  ProcessResult status out err = shell script;
  if status == 0 then out else error "sh {script} exited {status}: {out}{err}".

# Quote one argument for /bin/sh.
q s = "'" + String.replace "'" "'\\''" s + "'".

utf8 s = unwrap (Utf8.encode s).

# Write raw bytes now (writeBytes would wait for the statement's commit).
putBytes : String -> Bytes -> Unit.
putBytes path bytes =
  case Stream.openWrite path 65536 of
    Ok w ->
      (r, w2) = Stream.writeChunk bytes w;
      c = Stream.closeWrite w2;
      (case (r, c) of
         (Ok _, Ok _) -> Unit
       | (Err e, _) -> error "write {path}: {e}"
       | (_, Err e) -> error "close {path}: {e}")
  | Err e -> error "open {path} for writing: {e}".

writeFile path text = writeNow path text.

# `cmd(root, ...)` of the Python suite: the exit status must be zero (or not),
# and the answer is stdout + stderr.
cmd root argv = H.qrCode root argv 0.
cmdFail root argv = H.qrFail root argv.

check cond msg = H.assertTrue cond msg.

has needle hay = String.contains needle hay.

exists_ path = H.fileExists path.

listNames : String -> List String | effect H.Process.
listNames dir = List.filter (fn n -> n != "") (String.split 10 (shellOk "ls -A {q dir}")).

# ---- objects -----------------------------------------------------------------

rawObj : String -> Bytes -> Bytes.
rawObj kind body = Bytes.concat [utf8 kind, utf8 "\n", body].

oid : Bytes -> String.
oid data = Hex.encode (Sha256.bytes data).

frame : Bytes -> Bytes.
frame data = Bytes.concat [Bytes.putU32be (Bytes.len data), data].

# The body of a stored object (after "kind\n").
objectBody : String -> String -> String.
objectBody root id =
  text = readNow "{root}/.qrepo/objects/{id}";
  n = String.indexOf "\n" text;
  String.slice text (n + 1) (String.len text).

parseJson label raw =
  case J.parse raw of
    Ok doc -> doc
  | Err why -> error "invalid JSON from {label}: {why} (raw: {raw})".

jKeys v = case v of J.JObj kvs -> List.map kvKey kvs | _ -> error "not a JSON object".
jStr k j = case J.get k j of Ok (J.JStr s) -> s | _ -> "".

kvKey kv = case kv of (k, _) -> k.

# Insert into a list already in key order (no recursion: two filters).
insertBy key x xs =
  List.append (List.filter (fn y -> strCompare (key y) (key x) <= 0) xs)
    (x :: List.filter (fn y -> strCompare (key y) (key x) > 0) xs).

sortStrings xs = List.fold (fn acc x -> insertBy (fn s -> s) x acc) [] xs.

# An object's members in key order, rendered: equal documents render equal.
canon v =
  case v of
    J.JObj kvs -> J.render (J.JObj (List.fold (fn acc kv -> insertBy kvKey kv acc) [] kvs))
  | _ -> J.render v.

# ---- a hostile peer ----------------------------------------------------------

HostileHandle = Record { port : Int, pid : Int }.
Peer = Coeffect HostileHandle.

# A peer that speaks protocol 3 and answers every request with these objects
# and this head, whatever they are: an honest server refuses to send a tree it
# would not accept, so the client's own refusal needs a liar.  Sol has no
# listening sockets, so the peer is a small daemonized perl loop serving a
# reply built here.
hostile : String -> String -> List Bytes -> { acquire : Unit -> Result HostileHandle String, release : HostileHandle -> Result Unit String }.
hostile replyFile headId objects =
  meta = J.render (J.JObj [("version", J.JNum 3), ("ok", J.JBool True), ("head", J.JStr headId), ("objects", J.JNum (List.len objects))]);
  body = Bytes.concat (frame (utf8 meta) :: List.map frame objects);
  crlf = "\r\n";
  header = "HTTP/1.1 200 OK{crlf}Content-Length: {Bytes.len body}{crlf}Connection: close{crlf}{crlf}";
  server = "use IO::Socket::INET; use POSIX; my $f = shift @ARGV; open(my $fh, '<:raw', $f) or die $!; local $/; my $reply = <$fh>; close $fh; my $s = IO::Socket::INET->new(LocalAddr => '127.0.0.1', LocalPort => 0, Listen => 8, ReuseAddr => 1) or die $!; my $pid = fork(); die $! unless defined $pid; if ($pid) \{ print $pid, ' ', $s->sockport, \"\\n\"; exit 0; } POSIX::setsid(); open STDIN, '<', '/dev/null'; open STDOUT, '>', '/dev/null'; open STDERR, '>', '/dev/null'; while (1) \{ my $c = $s->accept or next; binmode $c; eval \{ local $SIG\{ALRM} = sub \{ die 'timeout' }; alarm 5; my $d = ''; while (index($d, \"\\r\\n\\r\\n\") < 0) \{ my $n = sysread($c, $d, 65536, length $d); die 'eof' unless $n; } my ($h, $rest) = split(/\\r\\n\\r\\n/, $d, 2); $rest = '' unless defined $rest; my ($len) = $h =~ /^content-length:\\s*(\\d+)/mi; die 'no length' unless defined $len; while (length($rest) < $len) \{ my $n = sysread($c, $rest, 65536, length $rest); die 'eof' unless $n; } my $off = 0; while ($off < length $reply) \{ my $n = syswrite($c, $reply, length($reply) - $off, $off); die 'write' unless defined $n; $off += $n; } alarm 0; }; close $c; }";
  { acquire = fn _ ->
      _ = putBytes replyFile (Bytes.concat [utf8 header, body]);
      case Proc.runNow (ProcessSpec ["perl", "-e", server, replyFile] "" [] "" 0) of
        Ok (ProcessResult 0 out _) ->
          (case String.split 32 (String.trim out) of
             [pid, port] -> Ok { port = parseInt port, pid = parseInt pid }
           | _ -> Err "hostile peer printed {out}")
      | Ok (ProcessResult code _ err) -> Err "hostile peer exited {code}: {err}"
      | Err e -> Err (str e),
    release = fn h ->
      stopCmd = "kill {h.pid} >/dev/null 2>&1 || true; i=0; while kill -0 {h.pid} >/dev/null 2>&1 && [ $i -lt 50 ]; do sleep 0.05; i=$((i+1)); done; kill -9 {h.pid} >/dev/null 2>&1 || true";
      case Proc.runNow (ProcessSpec ["/bin/sh", "-c", stopCmd] "" [] "" 0) of
        Ok _ -> Ok Unit
      | Err e -> Err (str e) }.

# Run `body port` with a `qr serve` of `root` up, and stop it afterwards.
withServer root body =
  port = H.pickPort Unit;
  case with managed (H.qrServer root port) as H.Server in {
    s = get H.Server;
    body s.port
  } of
    Ok v -> v
  | Err why -> error "server session failed: {why}".

fresh base name =
  p = "{base}/{name}";
  H.mkdirAll p >>
  p.

# ---- 1, 2. A remote tree may not name the metadata directory -----------------

hostilePaths = [".QREPO/planted.txt", ".QREPO/checkout.json", ".Qrepo/HEAD", "sub/.qrepo/x", ".qr-tmp-9-9"].

oneHostile base item =
  (i, path) = item;
  blob = rawObj "blob" (utf8 "planted by the remote");
  tree = rawObj "tree" (utf8 (J.render (J.JObj [(path, J.JStr (oid blob)), ("ok.txt", J.JStr (oid blob))])));
  commit = rawObj "commit" (utf8 (J.render (J.JObj [
    ("root_state", J.JStr (oid tree)), ("parents", J.JArr []), ("author", J.JStr "local"),
    ("timestamp", J.JNum 1), ("message", J.JStr "hostile"), ("metadata", J.JObj [])])));
  objects = [blob, tree, commit];
  victim = fresh base "v{i}";
  out = case with managed (hostile "{base}/reply-{i}.bin" (oid commit) objects) as Peer in {
    peer = get Peer;
    cmdFail victim ["clone", str peer.port]
  } of
    Ok o -> o
  | Err why -> error "hostile session failed: {why}";
  _ = check (has "unsafe remote path" out) "{path}: {out}";
  # an honest server does not send such a tree either
  server = fresh base "s{i}";
  _ = cmd server ["init"] >>
      List.each (fn o -> putBytes "{server}/.qrepo/objects/{oid o}" o) objects >>
      writeFile "{server}/.qrepo/HEAD" (oid commit) >>
      withServer server (fn port -> cmdFail (fresh base "w{i}") ["clone", str port]);
  meta = listNames "{victim}/.qrepo";
  check (not (List.any (fn n -> n == "planted.txt" or n == "checkout.json") meta)) "{path}: {meta}" >>
  check (H.head victim == "" and not (exists_ "{victim}/ok.txt")) path >>
  check (has "clean" (cmd victim ["status"])) path.   # not wedged: commands still run

case12 base casefolds =
  _ = List.each (oneHostile base) (List.zip (List.range 1 (List.len hostilePaths)) hostilePaths);
  # ...and the host adapter refuses by identity, whatever the policy above it says
  root = fresh base "identity";
  _ = cmd root ["init"] >>
      writeFile "{root}/a.txt" "1" >>
      cmd root ["commit", "one"];
  _ = if casefolds then (
        out = cmdFail root ["restore", "HEAD", ".QREPO/HEAD"];
        _ = check (H.head root != "") out >>
            cmdFail root ["show", "HEAD", ".QREPO/HEAD"];
        Unit)
      else Unit;
  suffix = if casefolds then "" else " (volume is case-sensitive: identity check not exercised)";
  print "1, 2. A remote cannot write into .qrepo under any spelling, nor wedge a clone{suffix}: PASS".

# ---- 3. A JSON merge returns the numbers it was given -------------------------

# The text Python's json.dumps writes for the document.
numbersDoc a b =
  "\{\"big\": 12345678901234567890, \"most\": 4611686018427387903, \"more\": 4611686018427387904, \"neg\": -98765432109876543210, \"pi\": 3.141592653589793, \"tiny\": 1e-07, \"a\": {a}, \"b\": {b}}".

case3 base =
  root = fresh base "numbers";
  _ = cmd root ["init"] >>
      writeFile "{root}/base.json" (numbersDoc 1 1) >>
      writeFile "{root}/left.json" (numbersDoc 2 1) >>
      writeFile "{root}/right.json" (numbersDoc 1 2);
  merged = parseJson "merge-json" (H.qrOk root ["merge-json", "base.json", "left.json", "right.json"]);
  want = parseJson "expected" (numbersDoc 2 2);
  check (canon merged == canon want) (canon merged) >>
  print "3. A JSON merge keeps integers past 62 bits exactly: PASS".

# ---- 4. Symlinks, special files and a nested repository are skipped and said --

case4 base =
  root = fresh base "scan";
  _ = cmd root ["init"] >>
      writeFile "{root}/a.txt" "1" >>
      shellOk "cd {q root} && ln -s a.txt link && ln -s nowhere dangling && mkfifo pipe" >>
      H.mkdirAll "{root}/vendor/lib/.qrepo" >>
      writeFile "{root}/vendor/lib/.qrepo/HEAD" "x" >>
      writeFile "{root}/vendor/lib/code.txt" "kept" >>
      cmd root ["commit", "with things that are not versioned"];
  commit = parseJson "commit" (objectBody root (H.head root));
  tree = parseJson "tree" (objectBody root (jStr "root_state" commit));
  names = sortStrings (jKeys tree);
  _ = check (names == [".qrepoignore", "a.txt", "vendor/lib/code.txt"]) (str names);
  out = cmd root ["status"];
  List.each (fn name -> check (has "skipped (not versioned): {name} " out) "{name}: {out}") ["link", "dangling", "pipe", "vendor/lib/.qrepo"] >>
  check (has "clean" out) out >>
  print "4. Symlinks, special files and nested metadata are skipped, reported, never followed: PASS".

# ---- 5. History past 16 MiB, and one object past it, still clone, fetch and push

sameFile x y =
  ProcessResult status _ _ = shell "cmp -s {q x} {q y}";
  status == 0.

case5 base =
  server = fresh base "big-server";
  _ = cmd server ["init"];
  scratch = fresh base "big-scratch";
  _ = shellOk "head -c {20 * 1024 * 1024} /dev/urandom > {q scratch}/big.bin && cp {q scratch}/big.bin {q server}/big.bin" >>
      cmd server ["commit", "20 MiB"];
  a = fresh base "big-a";
  b = fresh base "big-b";
  _ = withServer server (fn port ->
    _ = cmd a ["clone", str port] >>
        check (sameFile "{a}/big.bin" "{scratch}/big.bin") "a/big.bin" >>
        shellOk "head -c {5 * 1024 * 1024} /dev/urandom > {q scratch}/more.bin && cp {q scratch}/more.bin {q a}/more.bin" >>
        cmd a ["commit", "5 MiB more"] >>
        cmd a ["push"] >>
        cmd b ["clone", str port] >>
        check (sameFile "{b}/more.bin" "{scratch}/more.bin" and sameFile "{b}/big.bin" "{scratch}/big.bin") "b files";
    check (H.head a == H.head b and H.head b == H.head server) "heads agree");
  print "5. A 20 MiB object and a 25 MiB history clone and push: PASS".

# ---- 6. What a process that died mid-publication left is removed, not versioned

tempNames dir = List.filter (fn n -> String.startsWith ".qr-tmp-" n) (listNames dir).

case6 base fault =
  root = fresh base "temp";
  _ = cmd root ["init"] >>
      H.mkdirAll "{root}/sub" >>
      writeFile "{root}/sub/notes.txt" "v1" >>
      cmd root ["commit", "one"] >>
      writeFile "{root}/sub/notes.txt" "v2" >>
      cmd root ["commit", "two"];
  spec = ProcessSpec [fault, "--root", root, "restore", "HEAD", "sub/notes.txt", "--force"] "" [("QREPO_FAULT", "before:sub/notes.txt")] "" 30000;
  code = case perform H.Process.run spec of
    Ok (ProcessResult c _ _) -> c
  | Err msg -> error "qr-fault: {msg}";
  _ = check (code == 86) "fault exit {code}";
  left = tempNames "{root}/sub";
  _ = check (List.len left == 1) (str left);
  _ = writeFile "{root}/.qr-tmp-mine" "a file of the user's, not ours";   # not the pattern: kept, and skipped
  out = cmd root ["status"];
  check (has "clean" out and not (has "A " out)) out >>
  check (tempNames "{root}/sub" == [] and exists_ "{root}/.qr-tmp-mine") "temp file left" >>
  check (has "skipped (not versioned): .qr-tmp-mine" out) out >>
  print "6. A dead process's publication temp file is removed, never versioned: PASS".

# ---- 7. A directory becomes a file, and a file a directory, across a pull -----

rmTree path = shellOk "rm -rf {q path}".

shapes base a b port =
  _ = cmd a ["clone", str port] >>
      H.mkdirAll "{a}/a/deep" >>
      writeFile "{a}/a/deep/b.txt" "in a directory" >>
      writeFile "{a}/f" "a file" >>
      cmd a ["commit", "shapes"] >>
      cmd a ["push"] >>
      cmd b ["clone", str port] >>
      rmTree "{a}/a" >>
      writeFile "{a}/a" "now a file" >>
      H.rmFile "{a}/f" >>
      H.mkdirAll "{a}/f" >>
      writeFile "{a}/f/g" "now in a directory" >>
      cmd a ["commit", "shapes changed"] >>
      cmd a ["push"] >>
      cmd b ["pull"] >>
      check (readNow "{b}/a" == "now a file" and readNow "{b}/f/g" == "now in a directory" and H.head b == H.head a) "shapes traded" >>
      check (has "clean" (cmd b ["status"])) "b clean";
  # a directory that holds work which is not in the checkpoint is not replaced, and the path is named
  _ = rmTree "{a}/f" >>
      writeFile "{a}/f" "a file again" >>
      cmd a ["commit", "back"] >>
      cmd a ["push"] >>
      writeFile "{b}/f/untracked.txt" "mine" >>
      cmd b ["ignore", "f/untracked.txt"] >>
      cmd b ["commit", "ignore rule"];
  out = cmdFail b ["pull"];
  _ = check (has "f/untracked.txt" out and readNow "{b}/f/untracked.txt" == "mine" and exists_ "{b}/f/g") out >>
      check (not (exists_ "{b}/.qrepo/checkout.json") and has "clean" (cmd b ["status"])) "pull refused cleanly";
  # deleting the last file of a directory takes the directory with it
  _ = H.mkdirAll "{a}/gone/deep" >>
      writeFile "{a}/gone/deep/x" "x" >>
      cmd a ["commit", "add gone"] >>
      cmd a ["push"];
  c = fresh base "shape-c";
  cmd c ["clone", str port] >>
  check (exists_ "{c}/gone/deep/x") "c has gone/deep/x" >>
  rmTree "{a}/gone" >>
  cmd a ["commit", "remove gone"] >>
  cmd a ["push"] >>
  cmd c ["pull"] >>
  check (not (exists_ "{c}/gone")) "gone removed".

case7 base =
  server = fresh base "shape-server";
  _ = cmd server ["init"];
  a = fresh base "shape-a";
  b = fresh base "shape-b";
  _ = withServer server (fn port -> shapes base a b port);
  print "7. Directory and file trade places across a pull; untracked work under one is refused by name: PASS".

# ---- the suite ---------------------------------------------------------------

runSuite _ =
  base = get H.Repo;
  probe = fresh base "case";
  _ = writeFile "{probe}/x" "";
  casefolds = exists_ "{probe}/X";
  _ = case12 base casefolds >>
      case3 base >>
      case4 base >>
      case5 base;
  _ = case unwrap (Env.get "QR_FAULT") of
        EnvText fault -> if fault == "" then Unit else case6 base fault
      | EnvMissing -> Unit;
  case7 base.

>!
  qr = H.defaultQr Unit;
  with qr as H.QrBin in
    handle H.Process.run spec -> H.liveProcess spec in {
      case with managed (H.managedTempDir "qrepo-fixes") as H.Repo in {
        runSuite Unit
      } of
        Ok _ -> Unit
      | Err why -> error "fixes failed: {why}"
    }.
