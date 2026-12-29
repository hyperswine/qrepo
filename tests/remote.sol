profile sol, effects.

# tests/remote.sol -- Native server/CLI regressions, using disposable roots and
# an ephemeral loopback port. Ported from the former remote.py.
#
# Usage:
#   fpr sol tests/remote.sol
#   QR=/path/to/qr QR_FAULT=/path/to/qr-fault fpr sol tests/remote.sol
#
# Sol has no client sockets, so each hand-written HTTP request goes through a
# small perl client (see `clientScript`): the request travels as hex in a file
# and the raw answer comes back as hex on its stdout, so binary frames survive
# the String-typed process interface untouched.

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
jOk j = case jGet "ok" j of J.JBool b -> b | _ -> False.

# a two-field {"alice":A,"bob":B} document, as Python's dict equality saw it
stateIs doc a b =
  fields = case doc of J.JObj kvs -> List.len kvs | _ -> 0 - 1;
  fields == 2 and jNum "alice" doc == a and jNum "bob" doc == b.

v3 op = [("version", J.JNum 3), ("op", J.JStr op)].

# ---- files -------------------------------------------------------------------

writeFile root name text = writeNow "{root}/{name}" text.
readFile root name = readNow "{root}/{name}".

# immediate binary write and read (writeBytes would queue until commit)
writeBytesNow path bytes =
  w = unwrap (Stream.openWrite path (Bytes.len bytes + 1));
  (result, w2) = Stream.writeChunk bytes w;
  unwrap (Stream.closeWrite w2 |>? (fn _ -> result)).

readBytesNow path =
  r = unwrap (Stream.openRead path 65536);
  (result, r2) = Stream.foldChunks (fn acc b -> b :: acc) [] r;
  data = unwrap (Stream.closeRead r2 |>? (fn _ -> result));
  Bytes.concat (List.rev data).

# names in a directory, via ls (fails if the directory is missing, as
# Python's iterdir/listdir did)
listDir dir =
  case perform H.Process.run (ProcessSpec ["ls", "-A", dir] "" [] "" 0) of
    Ok (ProcessResult 0 out _) -> List.filter (fn n -> n != "") (String.split 10 out)
  | Ok (ProcessResult code out err) -> error "ls {dir} exited {code}: {out}{err}"
  | Err e -> error "ls {dir}: {e}".

# ---- the wire ----------------------------------------------------------------

utf8 s = unwrap (Utf8.encode s).

frame data = Bytes.concat [Bytes.putU32be (Bytes.len data), data].

# One TCP exchange with 127.0.0.1:PORT. Mode "full" sends and reads until the
# server closes; "peek" sends and answers one read of at most 64 bytes;
# "hangup" sends and closes at once.
clientScript = "use strict; use IO::Socket::INET; $SIG\{PIPE\}='IGNORE'; alarm 25; my ($port, $mode, $req) = @ARGV; open(my $in, '<', $req) or die 'request: ' . $!; local $/; my $hex = <$in>; close $in; $hex = '' unless defined $hex; my $data = pack('H*', $hex); my $s = IO::Socket::INET->new(PeerAddr => '127.0.0.1', PeerPort => $port, Proto => 'tcp') or die 'connect: ' . $!; binmode $s; my $off = 0; while ($off < length $data) \{ my $n = syswrite($s, $data, length($data) - $off, $off); if (!defined $n) \{ die 'write: ' . $! if $mode eq 'full'; last; \} $off += $n; \} my $out = ''; if ($mode eq 'full') \{ while (1) \{ my $buf; my $n = sysread($s, $buf, 65536); die 'read: ' . $! unless defined $n; last unless $n; $out .= $buf; \} \} elsif ($mode eq 'peek') \{ my $n = sysread($s, $out, 64); $out = '' unless defined $n; \} close $s; print unpack('H*', $out);".

rawSend port mode data =
  req = "{get H.Repo}/request.hex";
  _ = writeNow req (Hex.encode data);
  spec = ProcessSpec ["perl", "-e", clientScript, str port, mode, req] "" [] "" 30000;
  case perform H.Process.run spec of
    Ok (ProcessResult 0 out _) -> Ok (unwrap (Hex.decode (String.trim out)))
  | Ok (ProcessResult code _ err) -> Err "client exited {code}: {err}"
  | Err e -> Err e.

# (status, body) of a raw HTTP answer. The status line and headers are ASCII,
# so the first CRLF / CRLFCRLF found in the hex text is byte-aligned.
parseResponse data =
  hex = Hex.encode data;
  lineEnd = String.indexOf "0d0a" hex;
  lineHex = if lineEnd < 0 then hex else String.slice hex 0 lineEnd;
  line = Utf8.decodeReplace (unwrap (Hex.decode lineHex));
  words = String.split 32 line;
  status = if List.len words < 2 then error "bad status line: {line}" else parseInt (words ! 1);
  sep = String.indexOf "0d0a0d0a" hex;
  at = sep / 2 + 4;
  body = if sep < 0 then Bytes.empty Unit else unwrap (Bytes.slice at (Bytes.len data - at) data);
  (status, body).

# One HTTP request, written by hand so that a test can also send what a real
# client would not. Answers Ok (status, body), or Err when nothing came back.
post port payload path method =
  head = utf8 "{method} {path} HTTP/1.1\r\nHost: qrepo\r\nContent-Length: {Bytes.len payload}\r\n\r\n";
  rawSend port "full" (Bytes.concat [head, payload]) |>? (fn data ->
    if Bytes.len data == 0 then Err "the server closed the connection" else Ok (parseResponse data)).

postOk port payload path method =
  case post port payload path method of
    Ok r -> r
  | Err e -> error "{method} {path}: {e}".

framesGo : Bytes -> Int -> (fuel : Int | fuel >= 0 and measure fuel) -> List Bytes -> List Bytes.
framesGo body at fuel acc =
  if at >= Bytes.len body then List.rev acc
  else if fuel <= 0 then error "frames: more frames than bytes"
  else
    n = case Bytes.u32be at body of Some v -> v | None -> error "frames: truncated length at {at}";
    part = case Bytes.slice (at + 4) n body of Ok p -> p | Err e -> error "frames: truncated frame at {at}: {e}";
    framesGo body (at + 4 + n) (fuel - 1) (part :: acc).

frames body = framesGo body 0 (Bytes.len body) [].

# Protocol 3: a header frame (JSON, saying how many objects follow), then each
# object raw, as the body of a POST. Answers Ok (header, objects). A request the
# server could not answer at all (its worker failed) is an Err carrying the
# HTTP status, as Python's ConnectionError was.
rpcFull port fields objects =
  hdr = J.render (J.JObj (List.append fields [("objects", J.JNum (List.len objects))]));
  payload = Bytes.concat (frame (utf8 hdr) :: List.map frame objects);
  post port payload "/qrepo" "POST" |>? (fn response ->
    (status, reply) = response;
    if status != 200 then Err "HTTP {status}: {Utf8.decodeReplace reply}"
    else case frames reply of
        first :: rest -> Ok (parseJson "rpc reply" (Utf8.decodeReplace first), rest)
      | Nil -> Err "empty reply").

rpc port fields objects =
  mapOk (fn response -> (h, _) = response; h) (rpcFull port fields objects).

rpcOk port fields =
  case rpc port fields [] of
    Ok h -> h
  | Err e -> error "rpc {J.render (J.JObj fields)}: {e}".

rpcFullOk port fields =
  case rpcFull port fields [] of
    Ok r -> r
  | Err e -> error "rpc {J.render (J.JObj fields)}: {e}".

readyGo : Int -> (fuel : Int | fuel >= 0 and measure fuel) -> Unit.
readyGo port fuel =
  if fuel <= 0 then error "server not ready"
  else
    done = case rpc port (v3 "head") [] of Ok h -> jOk h | Err _ -> False;
    if done then Unit else (_ = Sys.sleepUs 50000; readyGo port (fuel - 1)).

ready port = readyGo port 100.

packed kind body =
  raw = Bytes.concat [utf8 "{kind}\n", body];
  (Hex.encode (Sha256.bytes raw), raw).

zeros = String.repeat 64 "0".

# a push the server must refuse (or fail on) without moving HEAD
badPack port server before objects =
  fields = List.append (v3 "push") [("expected", J.JStr before), ("head", J.JStr zeros)];
  _ = case rpc port fields objects of
      Ok answer -> H.assertTrue (not (jOk answer)) "malformed pack refused"
    | Err _ -> Unit;
  H.assertTrue (H.head server == before) "malformed pack leaves HEAD".

# a well-formed pack whose tree names paths that must never be written
refused port server before paths =
  (bid, blob) = packed "blob" (utf8 "escape");
  (tid, tree) = packed "tree" (utf8 (J.render (J.JObj (List.map (fn p -> (p, J.JStr bid)) paths))));
  (cid, commit) = packed "commit" (utf8 (J.render (J.JObj [("root_state", J.JStr tid), ("parents", J.JArr [J.JStr before]), ("message", J.JStr "unsafe")])));
  fields = List.append (v3 "push") [("expected", J.JStr before), ("head", J.JStr cid)];
  _ = case rpc port fields [blob, tree, commit] of
      Ok answer -> H.assertTrue (not (jOk answer)) "unsafe paths refused: {paths}"
    | Err _ -> Unit;
  H.assertTrue (H.head server == before) "unsafe paths leave HEAD: {paths}".

# ---- processes ---------------------------------------------------------------

pushChild repo =
  qr = get H.QrBin;
  # output discarded, as Python's capture_output did
  case Child.open ["/bin/sh", "-c", "exec \"$0\" --root \"$1\" push >/dev/null 2>&1", qr, repo] of
    Ok c -> c
  | Err e -> error "could not start push in {repo}: {e}".

childCode c =
  case Child.wait 30000 c of
    Ok code -> code
  | Err e -> error "push did not finish: {e}".

serverAlive _ =
  srv = get H.Server;
  case perform H.Process.run (ProcessSpec ["kill", "-0", str srv.pid] "" [] "" 0) of
    Ok (ProcessResult 0 _ _) -> True
  | _ -> False.

faultBin _ =
  case unwrap (Env.get "QR_FAULT") of
    EnvText value -> value
  | EnvMissing -> "".

# ---- test stages -------------------------------------------------------------

stageBasics server a b port =
  stage "Clone, Merges and Preservation" {
    _ = H.qrOk a ["clone", str port] >>
        H.qrOk b ["clone", str port] >>
        H.assertTrue (H.head a == H.head b and H.head b == H.head server) "clones at the server's HEAD" >>
        H.assertTrue (readBytesNow "{a}/binary" == unwrap (Bytes.fromList (List.range 0 255))) "binary transferred intact" >>
        writeFile a "alice.txt" "alice" >>
        H.qrOk a ["commit", "alice"] >>
        H.qrOk a ["push"] >>
        writeFile b "bob.txt" "bob" >>
        H.qrOk b ["commit", "bob"];
    before = H.head server;
    _ = H.assertTrue (String.contains "stale" (H.qrFail b ["push"])) "stale push refused" >>
        H.assertTrue (H.head server == before) "stale push leaves HEAD" >>
        H.qrOk b ["pull"] >>
        H.qrOk b ["push"] >>
        H.qrOk a ["pull"] >>
        H.assertTrue (H.head a == H.head b and H.head b == H.head server) "converged after disjoint merge" >>
        H.assertTrue (readFile a "bob.txt" == "bob" and readFile b "alice.txt" == "alice") "disjoint files merged" >>
        writeFile a "state.json" "\{\"alice\":1,\"bob\":0\}" >>
        H.qrOk a ["commit", "alice json"] >>
        H.qrOk a ["push"] >>
        writeFile b "state.json" "\{\"alice\":0,\"bob\":1\}" >>
        H.qrOk b ["commit", "bob json"] >>
        H.qrOk b ["pull"] >>
        H.qrOk b ["push"] >>
        H.qrOk a ["pull"] >>
        H.assertTrue (stateIs (parseJson "state.json" (readFile a "state.json")) 1 1) "JSON fields merged" >>
        H.rmFile "{a}/alice.txt" >>
        H.qrOk a ["commit", "delete"] >>
        H.qrOk a ["push"] >>
        H.qrOk b ["pull"] >>
        H.assertTrue (not (H.fileExists "{b}/alice.txt")) "deletion pulled" >>
        writeFile b "bob.txt" "dirty";
    prior = H.head b;
    _ = H.qrFail b ["pull"] >>
        H.assertTrue (H.head b == prior and readFile b "bob.txt" == "dirty") "dirty pull refused and preserved" >>
        H.qrOk b ["restore", "HEAD", "bob.txt", "--force"];
    # Same-field conflict preserves both committed history and working file.
    _ = writeFile a "state.json" "\{\"alice\":2,\"bob\":1\}" >>
        H.qrOk a ["commit", "conflict a"] >>
        H.qrOk a ["push"] >>
        writeFile b "state.json" "\{\"alice\":3,\"bob\":1\}" >>
        H.qrOk b ["commit", "conflict b"];
    prior2 = H.head b;
    _ = H.assertTrue (String.contains "conflict" (H.qrFail b ["pull"])) "same-field conflict reported" >>
        H.assertTrue (H.head b == prior2 and jNum "alice" (parseJson "state.json" (readFile b "state.json")) == 3) "conflict preserves history and working file" >>
        H.assertTrue (serverAlive Unit) "server still running" >>
        writeFile b "state.json" "\{\"alice\":4,\"bob\":1\}" >>
        H.qrOk b ["commit-merge", "manual resolution"] >>
        H.qrOk b ["push"] >>
        H.qrOk a ["pull"] >>
        H.assertTrue (H.head a == H.head b and H.head b == H.head server and jNum "alice" (parseJson "state.json" (readFile a "state.json")) == 4) "manual resolution published";
    print "Clone/binary transfer, stale push, disjoint merge, JSON merge, deletion, dirty/conflict preservation: PASS"
  }.

stageConcurrent server a b =
  stage "Concurrent Pushes" {
    # Two actual simultaneous push processes: exactly one CAS succeeds.
    _ = writeFile a "race-a" "A" >>
        H.qrOk a ["commit", "race A"] >>
        writeFile b "race-b" "B" >>
        H.qrOk b ["commit", "race B"];
    ca = pushChild a;
    cb = pushChild b;
    codeA = childCode ca;
    codeB = childCode cb;
    _ = H.assertTrue ((codeA == 0 and codeB == 1) or (codeA == 1 and codeB == 0)) "exactly one push wins: [{codeA}, {codeB}]";
    (loser, winner) = if codeA != 0 then (a, b) else (b, a);
    _ = H.qrOk loser ["pull"] >>
        H.qrOk loser ["push"] >>
        H.qrOk winner ["pull"] >>
        H.assertTrue (H.head a == H.head b and H.head b == H.head server) "converged after the race";
    print "Concurrent pushes: one winner, merged retry retains both changes: PASS"
  }.

stageFault server a b fault =
  stage "Checkout Journal Recovery" {
    _ = writeFile a "bob.txt" "crash-safe remote update" >>
        H.qrOk a ["commit", "checkout crash"] >>
        H.qrOk a ["push"];
    prior = H.head b;
    spec = ProcessSpec [fault, "--root", b, "pull"] "" [("QREPO_FAULT", "after:bob.txt")] "" 30000;
    _ = case perform H.Process.run spec of
        Ok (ProcessResult code out err) -> H.assertTrue (code == 86) "fault pull exited {code}: {out}{err}"
      | Err e -> error "fault pull: {e}";
    _ = H.assertTrue (H.head b == prior and H.fileExists "{b}/.qrepo/checkout.json") "interrupted checkout leaves HEAD and its journal" >>
        H.qrOk b ["recover"] >>
        H.assertTrue (H.head b == H.head server and readFile b "bob.txt" == "crash-safe remote update") "recover finishes the checkout" >>
        H.assertTrue (not (H.fileExists "{b}/.qrepo/checkout.json")) "journal removed after recover";
    print "Interrupted multi-file checkout journal recovery: PASS"
  }.

stageRefusal root server port =
  stage "Refusal and Listener Survival" {
    # Refusal and worker isolation: malformed or invalid packs never advance HEAD.
    before = H.head server;
    answer = rpcOk port (List.append (v3 "push") [("expected", J.JStr "stale"), ("head", J.JStr zeros)]);
    _ = H.assertTrue (not (jOk answer)) "stale expectation refused" >>
        List.each (fn objs -> badPack port server before objs) [[], [utf8 "blob\nbad"], [utf8 "neither a blob nor a tree"]] >>
        refused port server before ["../outside"] >>
        H.assertTrue (not (H.fileExists "{root}/outside")) "nothing written outside the root";
    # the metadata directory under another casing, and a publication temp name
    _ = refused port server before [".QREPO/HEAD"] >>
        refused port server before ["sub/.Qrepo/x"] >>
        refused port server before [".qr-tmp-1-1"] >>
        refused port server before ["a", "a/b"];
    # a header that promises objects which never arrive; a frame cut short; a
    # header that is not JSON: the worker fails, the listener answers 500 and
    # goes on
    broken = [
      frame (utf8 (J.render (J.JObj [("version", J.JNum 3), ("op", J.JStr "head"), ("objects", J.JNum 3)]))),
      Bytes.concat [Bytes.putU32be 1073741824, utf8 "short"],
      frame (utf8 "not json")];
    _ = List.each (fn payload -> (
          (status, why) = postOk port payload "/qrepo" "POST";
          H.assertTrue (status == 500) "broken frame answered {status}: {Utf8.decodeReplace why}")) broken;
    # what is not a QRepo request at all
    (s404, _) = postOk port (Bytes.empty Unit) "/elsewhere" "POST";
    _ = H.assertTrue (s404 == 404) "other path answered {s404}";
    (s405, _) = postOk port (Bytes.empty Unit) "/qrepo" "GET";
    _ = H.assertTrue (s405 == 405) "GET answered {s405}";
    chunked = unwrap (rawSend port "peek" (utf8 "POST /qrepo HTTP/1.1\r\nTransfer-Encoding: chunked\r\n\r\n"));
    _ = H.assertTrue (String.startsWith "HTTP/1.1 411" (Utf8.decodeReplace chunked)) "chunked body answered 411";
    longHeader = Bytes.concat [utf8 "POST /qrepo HTTP/1.1\r\nX: ", unwrap (Bytes.fromList (List.map (fn _ -> 121) (List.range 1 70000)))];
    tooLong = unwrap (rawSend port "peek" longHeader);
    _ = H.assertTrue (String.startsWith "HTTP/1.1 431" (Utf8.decodeReplace tooLong)) "oversized header answered 431";
    # a body that stops short of its Content-Length, then a hang-up
    _ = unwrap (rawSend port "hangup" (utf8 "POST /qrepo HTTP/1.1\r\nContent-Length: 1000\r\n\r\nshort")) >>
        H.assertTrue (jStr "head" (rpcOk port (v3 "head")) == before) "listener survives a hang-up";
    # one request at a time: the hang-up above was finished, and its spool emptied
    _ = H.assertTrue (listDir "{server}/.qrepo/spool/serve" == []) "serve spool emptied" >>
        H.assertTrue (not (jOk (rpcOk port [("version", J.JNum 999), ("op", J.JStr "head")]))) "version 999 refused" >>
        H.assertTrue (not (jOk (rpcOk port [("version", J.JNum 1), ("op", J.JStr "head")]))) "version 1 refused" >>
        H.assertTrue (not (jOk (rpcOk port [("version", J.JNum 2), ("op", J.JStr "head")]))) "version 2 refused";
    # a fetch carries what the asker lacks: with everything, nothing; with nothing, all of it
    (_, everything) = rpcFullOk port (List.append (v3 "fetch") [("have", J.JArr [])]);
    (header, nothing) = rpcFullOk port (List.append (v3 "fetch") [("have", J.JArr [J.JStr before])]);
    _ = H.assertTrue (jStr "head" header == before and List.len everything > 10 and List.len nothing == 0) "fetch negotiation ({List.len everything}, {List.len nothing})";
    held = listDir "{server}/.qrepo/objects";
    _ = H.assertTrue (List.all (fn o -> (id = Hex.encode (Sha256.bytes o); List.any (fn n -> n == id) held)) everything) "every fetched object is held by the server";
    # what is not a commit, or not held, is no claim to have anything
    (_, same) = rpcFullOk port (List.append (v3 "fetch") [("have", J.JArr [J.JStr (String.repeat 64 "f"), J.JStr "not an id", J.JNum 7])]);
    _ = H.assertTrue (List.len same == List.len everything) "bogus haves claim nothing" >>
        print "Invalid packs, incomplete graphs, reserved paths, broken frames, negotiation, protocol version and listener survival: PASS";
    before
  }.

runSuite _ =
  root = get H.Repo;
  server = "{root}/server";
  a = "{root}/alice";
  b = "{root}/bob";
  _ = List.each H.mkdirAll [server, a, b];
  port = H.pickPort Unit;
  _ = H.qrOk server ["init"] >>
      writeFile server "state.json" "\{\"alice\":0,\"bob\":0\}" >>
      writeBytesNow "{server}/binary" (unwrap (Bytes.fromList (List.range 0 255))) >>
      H.qrOk server ["commit", "seed"];

  published = case with managed (H.qrServer server port) as H.Server in {
    _ = ready port >>
        stageBasics server a b port >>
        stageConcurrent server a b;
    fault = faultBin Unit;
    _ = if fault != "" then stageFault server a b fault else Unit;
    stageRefusal root server port
  } of
    Ok v -> v
  | Err why -> error "server session failed: {why}";

  # the first server is stopped; a new one on the same port and root
  case with managed (H.qrServer server port) as H.Server in {
    _ = ready port >>
        H.assertTrue (jStr "head" (rpcOk port (v3 "head")) == published) "restart keeps HEAD";
    print "Server restart preserves published history: PASS"
  } of
    Ok _ -> Unit
  | Err why -> error "restarted server session failed: {why}".

>!
  qr = H.defaultQr Unit;
  with qr as H.QrBin in
    handle H.Process.run spec -> H.liveProcess spec in {
      case with managed (H.managedTempDir "qrepo-remote-test") as H.Repo in {
        runSuite Unit
      } of
        Ok _ -> Unit
      | Err why -> error "remote failed: {why}"
    }.
