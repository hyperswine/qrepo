profile sol, effects.

# tests/sync.sol -- Documents sync (2026-10-04): tokens, ignore patterns,
# history caches, collection, and the streaming bound
# Ported from the former sync.py.  Disposable roots and ephemeral ports.
#
# Usage:
#   fpr sol tests/sync.sol
#   QR=/path/to/qr fpr sol tests/sync.sol

H = use "harness".
J = use "std/jsondoc".

# ---- Process helpers ---------------------------------------------------------

# One qr command with standard input; answers (status, stdout, stderr).
qrRaw root argv input timeoutMs =
  qr = get H.QrBin;
  case perform H.Process.run (ProcessSpec (qr :: "--root" :: root :: argv) "" [] input timeoutMs) of
    Ok (ProcessResult status out err) -> (status, out, err)
  | Err msg -> error "qr {argv}: {msg}".

# sync.py's cmd: exit status must match `ok`; answers stdout + stderr.
cmdIn root argv input ok =
  (status, out, err) = qrRaw root argv input 120000;
  if (status == 0) == ok then out + err
  else error "qr {argv} exited {status} (expected success: {ok}): {out}{err}".

cmd root argv = cmdIn root argv "" True.
cmdFail root argv = cmdIn root argv "" False.

runCmd argv =
  case perform H.Process.run (ProcessSpec argv "" [] "" 0) of
    Ok (ProcessResult 0 out _) -> out
  | Ok (ProcessResult code out err) -> error "{argv} exited {code}: {out}{err}"
  | Err msg -> error "{argv}: {msg}".

succeeds argv =
  case perform H.Process.run (ProcessSpec argv "" [] "" 0) of
    Ok (ProcessResult 0 _ _) -> True
  | _ -> False.

# ---- File helpers ------------------------------------------------------------

splitLines text =
  raw = String.split 10 text;
  n = List.len raw;
  if n > 0 and (raw ! (n - 1)) == "" then List.take (n - 1) raw else raw.

joinLines xs = List.fold (fn acc l -> acc + l + "\n") "" xs.

lastItem xs = xs ! (List.len xs - 1).

dropPrefix n s = String.sub s n (String.len s - n).

replaceFirst old new s =
  i = String.indexOf old s;
  if i < 0 then s else String.sub s 0 i + new + dropPrefix (i + String.len old) s.

writeIn root name text =
  runCmd ["/bin/sh", "-c", "mkdir -p \"$(dirname \"$1\")\"", "sh", "{root}/{name}"] >>
  writeNow "{root}/{name}" text.

fresh base name =
  p = "{base}/{name}";
  runCmd ["mkdir", p] >>
  p.

listDir dir = splitLines (runCmd ["ls", "-A", dir]).

# group and other permission bits are all clear (st_mode & 0o077 == 0)
privateMode path = String.sub (runCmd ["ls", "-ld", path]) 4 6 == "------".

contains xs x = List.any (fn y -> y == x) xs.

setEq xs ys =
  List.len xs == List.len ys and List.all (fn x -> contains ys x) xs and List.all (fn y -> contains xs y) ys.

statusPaths prefix out =
  List.map (fn l -> dropPrefix 2 l) (List.filter (fn l -> String.startsWith prefix l) (splitLines out)).

sha256hex text = Hex.encode (Sha256.bytes (unwrap (Utf8.encode text))).

randomFile path = runCmd ["/bin/sh", "-c", "head -c 33554432 /dev/urandom > \"$1\"", "sh", path].

sameFile x y = succeeds ["cmp", "-s", x, y].

# ---- JSON helpers ------------------------------------------------------------

parseJson label raw =
  case J.parse raw of
    Ok doc -> doc
  | Err why -> error "invalid JSON from {label}: {why} (raw: {raw})".

jGet k j = case J.get k j of Ok v -> v | Err _ -> J.JNull.
jStr k j = case jGet k j of J.JStr s -> s | _ -> "".

# an object file is "<kind>\n<json>"
objectJson root id =
  text = readNow "{root}/.qrepo/objects/{id}";
  parseJson "object {id}" (dropPrefix (String.indexOf "\n" text + 1) text).

# ---- HTTP helpers (remote.py's post and rpc) ---------------------------------

httpOpts = HttpOptions 25000 16777216 65536 NoRedirect "" [].

# One POST to /qrepo; answers (status, body).
post port payload headers =
  req = HttpRequest "POST" "http://127.0.0.1:{port}/qrepo" headers payload;
  case Http.request httpOpts req of
    Ok (HttpResponse status _ body) -> (status, body)
  | Err (HttpError _ code msg) -> error "HTTP POST to port {port} failed ({code}): {msg}".

frame bytes = Bytes.concat [Bytes.putU32be (Bytes.len bytes), bytes].

# Protocol 3 with no objects: answers the reply's header frame, or Err "HTTP <status>".
rpc port fields headers =
  body = J.render (J.JObj (List.append fields [("objects", J.JNum 0)]));
  (status, reply) = post port (frame (unwrap (Utf8.encode body))) headers;
  if status != 200 then Err "HTTP {status}: {Utf8.decodeReplace reply}"
  else
    n = (case Bytes.u32be 0 reply of Some v -> v | None -> error "short rpc reply");
    Ok (parseJson "rpc reply" (unwrap (Bytes.slice 4 n reply |>? Utf8.decode))).

headOp = [("version", J.JNum 3), ("op", J.JStr "head")].

# ---- Peak resident set of one qr command, in bytes ---------------------------

rssLine darwin line =
  if darwin then String.contains "maximum resident set size" line
  else String.contains "Maximum resident set size" line.

peakRss root argv =
  qr = get H.QrBin;
  darwin = String.trim (runCmd ["uname", "-s"]) == "Darwin";
  flag = if darwin then "-l" else "-v";
  spec = ProcessSpec ("/usr/bin/time" :: flag :: qr :: "--root" :: root :: argv) "" [] "" 300000;
  case perform H.Process.run spec of
    Ok (ProcessResult 0 _ err) ->
      (case List.filter (fn l -> rssLine darwin l) (splitLines err) of
        line :: _ ->
          if darwin then parseInt ((String.split 32 (String.trim line)) ! 0)
          else 1024 * parseInt (String.trim (dropPrefix (String.indexOf ":" line + 1) line))
      | Nil -> error "no peak RSS reported for qr {argv}: {err}")
  | Ok (ProcessResult code out err) -> error "qr {argv} exited {code}: {out}{err}"
  | Err msg -> error "/usr/bin/time qr {argv}: {msg}".

underMiB limit root argv =
  rss = peakRss root argv;
  H.assertTrue (rss < limit * 1048576) "qr {argv} peak RSS {rss / 1048576} MiB, limit {limit} MiB".

# ---- Cases -------------------------------------------------------------------

# Tokens.  Anything but loopback needs one; once one exists it is required
# on loopback too; a client takes it on standard input.
stageTokens base =
  stage "Tokens" {
    server = fresh base "token-server";
    _ = cmd server ["init"] >>
        writeIn server "a.txt" "one" >>
        cmd server ["commit", "seed"];
    out = cmdFail server ["serve", str (H.pickPort Unit), "--address", "0.0.0.0"];
    _ = H.assertTrue (String.contains "needs a token" out) "serve off loopback needs a token: {out}" >>
        cmd server ["serve-token"];
    tokenFile = "{server}/.qrepo/server-token";
    token = String.trim (readNow tokenFile);
    _ = H.assertTrue (String.len token == 64 and privateMode tokenFile) "server token is 64 chars and private" >>
        cmd server ["serve-token"] >>
        H.assertTrue (String.trim (readNow tokenFile) == token) "a second serve-token keeps the token";
    _ = case with managed (H.qrServer server (H.pickPort Unit)) as H.Server in {
      s = get H.Server;
      bearer = [("Authorization", "Bearer " + token)];
      (st0, _) = post s.port (Bytes.empty Unit) [];
      _ = H.assertTrue (st0 == 401) "an empty POST without a token is 401 (got {st0})";
      _ = (case rpc s.port headOp [] of
            Ok _ -> error "a request without a token was answered"
          | Err e -> H.assertTrue (String.contains "HTTP 401" e) "unauthorized rpc: {e}");
      _ = (case rpc s.port headOp bearer of
            Ok hdr -> H.assertTrue (jStr "head" hdr == H.head server) "rpc head with the token"
          | Err e -> error "rpc with the token failed: {e}");
      (st1, _) = post s.port (Bytes.empty Unit) [("Authorization", "Bearer " + String.sub token 0 63)];
      _ = H.assertTrue (st1 == 401) "a truncated token is 401 (got {st1})";
      (st2, _) = post s.port (Bytes.empty Unit) [("Authorization", token)];
      _ = H.assertTrue (st2 == 401) "a token without Bearer is 401 (got {st2})";
      a0 = fresh base "token-a";
      out1 = cmdFail a0 ["clone", str s.port];
      _ = H.assertTrue (String.contains "HTTP 401" out1) "clone without a token: {out1}";
      a = fresh base "token-a2";
      _ = cmdIn a ["clone", "http://127.0.0.1:{s.port}/", "--token-stdin"] (token + "\n") True >>
          H.assertTrue (H.head a == H.head server and readNow "{a}/a.txt" == "one") "clone with --token-stdin" >>
          H.assertTrue (privateMode "{a}/.qrepo/remote-token") "remote token is private" >>
          writeNow "{a}/a.txt" "two" >>
          cmd a ["commit", "edit"] >>
          cmd a ["push"] >>
          H.assertTrue (H.head a == H.head server) "push with the token" >>
          cmdIn a ["remote", str s.port, "--token-stdin"] "wrong" True >>
          H.assertTrue (String.contains "HTTP 401" (cmdFail a ["fetch"])) "fetch with a wrong token is 401" >>
          H.assertTrue (String.contains "not printable" (cmdIn a ["remote", str s.port, "--token-stdin"] "a b\n" False)) "unprintable token refused" >>
          H.assertTrue (String.contains "printable ASCII" (cmdFail a ["remote", "http://x y"])) "unprintable URL refused" >>
          H.assertTrue (String.contains "a remote is a port" (cmdFail a ["remote", "ftp://example"])) "ftp URL refused";
      spool = "{a}/.qrepo/spool/client";
      H.assertTrue (succeeds ["test", "-d", spool] and listDir spool == []) "client spool is empty"
    } of
      Ok _ -> Unit
    | Err why -> error "token server session failed: {why}";
    # a repository configured before URLs (protocol 2 wrote only a port)
    plain = fresh base "plain";
    _ = cmd plain ["init"] >>
        writeIn plain "p.txt" "p" >>
        cmd plain ["commit", "p"];
    _ = case with managed (H.qrServer plain (H.pickPort Unit)) as H.Server in {
      s = get H.Server;
      old = fresh base "old-config";
      _ = cmd old ["init"] >>
          writeNow "{old}/.qrepo/remote.json" "\{\"host\": \"127.0.0.1\", \"port\": {s.port}}" >>
          cmd old ["pull"];
      H.assertTrue (readNow "{old}/p.txt" == "p") "pull with a protocol-2 remote.json"
    } of
      Ok _ -> Unit
    | Err why -> error "plain server session failed: {why}";
    print "Tokens: required off loopback, enforced once made, taken on stdin, never in arguments: PASS"
  }.

ignoreFiles = [".DS_Store", "docs/.DS_Store", "docs/deep/.DS_Store", "a.tmp", "docs/b.tmp",
               "notes.txt", "docs/notes.txt", "docs/x.bak", "docs/deep/y.bak", "x.bak",
               "build/out", "docs/build/out", "v1.md", "v22.md", "keep.md"].

stageIgnore base =
  stage "Ignore patterns" {
    r = fresh base "ignore";
    _ = cmd r ["init"] >>
        List.each (fn f -> writeIn r f f) ignoreFiles;
    _ = List.each (fn rule -> ( _ = cmd r ["ignore", rule]; Unit )) [".DS_Store", "*.tmp", "/notes.txt", "docs/*.bak", "build/", "v?.md"];
    _ = List.each (fn bad -> H.assertTrue (String.contains "ignore expects a pattern" (cmdFail r ["ignore", bad])) "ignore refuses '{bad}'") ["../x", "a//b", ".", "/", ""] >>
        cmd r ["commit", "patterns"];
    status = cmd r ["status"];
    _ = H.assertTrue (String.startsWith "clean" status) "status after commit is clean: {status}" >>
        List.each (fn f -> H.rmFile "{r}/{f}") (List.append ignoreFiles [".qrepoignore"]);
    deleted = statusPaths "D " (cmd r ["status"]);
    _ = H.assertTrue (setEq deleted ["docs/notes.txt", "docs/deep/y.bak", "x.bak", "v22.md", "keep.md", ".qrepoignore"]) "deleted set: {deleted}";
    print "Ignore patterns: names at any depth, * and ?, anchored paths, directories: PASS"
  }.

scratchFiles = [".DS_Store", "._notes.txt", "~$report.docx", ".~lock.sheet.ods#", "notes.txt.swp", "draft.md~",
                "Thumbs.db", "movie.mp4.part", "sub/.DS_Store", "sub/.Trashes/f", "big.download/data"].

repoHome _ =
  case unwrap (Env.get "PWD") of
    EnvText dir -> if dir == "" then "." else dir
  | EnvMissing -> ".".

# init writes the default .qrepoignore; it keeps other apps' scratch out
stageDefaults base =
  stage "Default ignores" {
    r = fresh base "defaults";
    _ = cmd r ["init"] >>
        H.assertTrue (readNow "{r}/.qrepoignore" == readNow "{repoHome Unit}/default.qrepoignore") "init writes default.qrepoignore" >>
        List.each (fn f -> writeIn r f "x") (List.append scratchFiles ["notes.txt", "a~b.txt", "sub/kept.txt"]);
    added = statusPaths "A " (cmd r ["status"]);
    _ = H.assertTrue (setEq added [".qrepoignore", "notes.txt", "a~b.txt", "sub/kept.txt"]) "added set: {added}";
    # an empty repository pulling takes the remote's rules over the untouched
    # default; one whose default was edited is left to say so
    _ = case with managed (H.qrServer r (H.pickPort Unit)) as H.Server in {
      s = get H.Server;
      _ = cmd r ["commit", "defaults"];
      e = fresh base "empty-init";
      _ = cmd e ["init"] >>
          cmd e ["remote", str s.port] >>
          cmd e ["pull"] >>
          H.assertTrue (readNow "{e}/.qrepoignore" == readNow "{r}/.qrepoignore" and H.fileExists "{e}/notes.txt") "an empty clone takes the remote's rules";
      e2 = fresh base "empty-init-edited";
      _ = cmd e2 ["init"] >>
          writeNow "{e2}/.qrepoignore" "mine\n" >>
          cmd e2 ["remote", str s.port];
      H.assertTrue (String.contains "dirty working copy" (cmdFail e2 ["pull"])) "an edited default refuses the pull"
    } of
      Ok _ -> Unit
    | Err why -> error "defaults server session failed: {why}";
    print "Default ignores: init writes them, scratch files stay out, an empty clone takes the remote's: PASS"
  }.

# History caches: generations and verified marks are rebuilt when gone, and a
# torn or altered line is ignored, never believed.
stageCaches base =
  stage "History caches" {
    server = fresh base "cache-server";
    _ = cmd server ["init"];
    _ = List.each (fn i -> ( _ = writeNow "{server}/n.txt" "{i}\n"; _ = cmd server ["commit", "c{i}"]; Unit )) (List.range 0 29);
    _ = case with managed (H.qrServer server (H.pickPort Unit)) as H.Server in {
      s = get H.Server;
      a = fresh base "cache-a";
      _ = cmd a ["clone", str s.port];
      graph = "{a}/.qrepo/graph";
      marks = "{a}/.qrepo/verified";
      # a clone from nothing needs no ancestry yet
      _ = H.assertTrue (readNow marks != "" and not (H.fileExists graph)) "clone writes marks, not generations" >>
          writeNow "{a}/other.txt" "x\n" >>
          cmd a ["commit", "other"];
      _ = cmd a ["push"];  # is the remote head an ancestor of ours? generations, from here on
      _ = H.assertTrue (List.len (splitLines (readNow graph)) == 31) "31 generations: 30 from the server, 1 here";
      first = (case parseJson "history" (cmd a ["history", "--json"]) of
                J.JArr xs -> jStr "id" (lastItem xs)
              | _ -> error "history --json is not a list");
      # alter one generation, tear the last line: both fail their check
      ls = splitLines (readNow graph);
      altered = replaceFirst " 1 " " 999 " (ls ! 0) :: List.drop 1 ls;
      _ = writeNow graph (joinLines altered + String.sub (lastItem ls) 0 30) >>
          writeNow "{a}/n.txt" "local\n" >>
          cmd a ["commit", "local"] >>
          writeNow "{server}/n.txt" "server\n" >>
          cmd server ["commit", "server"];
      # the base was found: same line, both sides
      _ = H.assertTrue (String.contains "merge conflict" (cmdFail a ["pull"])) "pull finds the base and conflicts" >>
          cmd a ["resolve", "n.txt", "ours"] >>
          cmd a ["commit-merge", "mine"] >>
          cmd a ["push"];
      # gone entirely: rebuilt
      _ = H.rmFile graph >>
          H.rmFile marks >>
          writeNow "{server}/n.txt" "after\n";
      _ = cmd server ["commit", "after"];  # the server's working tree was behind: this reverts, fine for a test
      _ = H.assertTrue (jStr "state" (parseJson "sync" (cmd a ["sync", "--json"])) == "synced") "sync after the caches are gone" >>
          H.assertTrue (H.fileExists graph and H.fileExists marks) "caches rebuilt" >>
          H.assertTrue (jStr "sync" (parseJson "status" (cmd a ["status", "--json"])) == "same") "status says same";
      # something missing BELOW verified history: fetch does not look again,
      # gc does, and removes nothing
      oldestTree = jStr "root_state" (objectJson a first);
      blob = (case objectJson a oldestTree of
               J.JObj ((_, J.JStr id) :: _) -> id
             | _ -> error "tree {oldestTree} has no first entry");
      objects = "{a}/.qrepo/objects";
      saved = "{base}/saved-blob";
      _ = runCmd ["cp", "{objects}/{blob}", saved] >>
          H.rmFile "{objects}/{blob}";
      before = listDir objects;
      _ = H.assertTrue (String.contains "missing object" (cmdFail a ["gc"])) "gc reports the missing object" >>
          H.assertTrue (listDir objects == before) "gc removed nothing" >>
          runCmd ["cp", saved, "{objects}/{blob}"];
      H.assertTrue (String.contains "removed" (cmd a ["gc"])) "gc succeeds once the object is back"
    } of
      Ok _ -> Unit
    | Err why -> error "cache server session failed: {why}";
    print "History caches: rebuilt when gone, bad lines ignored, gc still checks everything: PASS"
  }.

stageCollection base =
  stage "Collection" {
    r = fresh base "gc";
    _ = cmd r ["init"] >>
        writeNow "{r}/f.txt" "v1" >>
        cmd r ["commit", "v1"] >>
        cmd r ["tag", "first"] >>
        writeNow "{r}/f.txt" "v2" >>
        cmd r ["commit", "v2"];
    objects = "{r}/.qrepo/objects";
    stray = "blob\nnothing names me";
    strayId = sha256hex stray;
    _ = writeNow "{objects}/{strayId}" stray >>
        writeNow "{objects}/.qr-tmp-1-1" "remains";
    before = listDir objects;
    out = cmd r ["gc"];
    _ = H.assertTrue (String.contains "removed 2 unreachable objects" out) "gc removes 2: {out}" >>
        H.assertTrue (listDir objects == List.filter (fn f -> f != strayId and f != ".qr-tmp-1-1") before) "only the stray and the temp went" >>
        H.assertTrue (cmd r ["show", "first", "f.txt"] == "v1" and cmd r ["show", "HEAD", "f.txt"] == "v2") "history intact after gc";
    # a reachable object that is corrupt stops collection before anything goes
    _ = writeNow "{objects}/{strayId}" stray;
    v1 = sha256hex "blob\nv1";
    _ = writeNow "{objects}/{v1}" "blob\nV1";
    before2 = listDir objects;
    _ = H.assertTrue (String.contains "integrity failure" (cmdFail r ["gc"])) "gc reports the corrupt object" >>
        H.assertTrue (listDir objects == before2) "a corrupt store loses nothing";
    # and a corrupt blob prints nothing
    (code, sout, serr) = qrRaw r ["show", "first", "f.txt"] "" 120000;
    _ = H.assertTrue (code != 0 and sout == "") "show of a corrupt blob prints nothing (exit {code}, stdout '{sout}', stderr '{serr}')";
    print "Collection: unreachable objects and dead temps go, a corrupt store loses nothing: PASS"
  }.

# The streaming bound: memory does not follow the bytes.  96 MiB in three
# files, through commit, status, clone and push.
stageStreaming base =
  stage "Streaming" {
    server = fresh base "big-server";
    _ = cmd server ["init"] >>
        List.each (fn i -> randomFile "{server}/big{i}.bin") (List.range 0 2) >>
        underMiB 32 server ["commit", "big"] >>
        underMiB 32 server ["status"];
    _ = case with managed (H.qrServer server (H.pickPort Unit)) as H.Server in {
      s = get H.Server;
      a = fresh base "big-a";
      _ = underMiB 32 a ["clone", str s.port] >>
          List.each (fn i -> H.assertTrue (sameFile "{a}/big{i}.bin" "{server}/big{i}.bin") "big{i}.bin cloned intact") (List.range 0 2) >>
          randomFile "{a}/big3.bin" >>
          cmd a ["commit", "more"] >>
          underMiB 32 a ["push"];
      H.assertTrue (H.head a == H.head server) "push of big3.bin"
    } of
      Ok _ -> Unit
    | Err why -> error "big server session failed: {why}";
    print "Streaming: 96 MiB through commit, status, clone and push, each under 32 MiB: PASS"
  }.

runSuite _ =
  base = get H.Repo;
  stageTokens base >>
  stageIgnore base >>
  stageDefaults base >>
  stageCaches base >>
  stageCollection base >>
  stageStreaming base.

>!
  qr = H.defaultQr Unit;
  with qr as H.QrBin in
    handle H.Process.run spec -> H.liveProcess spec in {
      case with managed (H.managedTempDir "qrepo-sync-test") as H.Repo in {
        runSuite Unit
      } of
        Ok _ -> Unit
      | Err why -> error "sync failed: {why}"
    }.
