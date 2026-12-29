profile sol, effects.

# tests/workspace_api.sol -- Direct HTTP workspace tests with a disposable
# server and replication peer. Ported from the former workspace_api.py.
#
# Usage:
#   fpr sol tests/workspace_api.sol [SMOKE_BINARY]
#   QR=/path/to/qr fpr sol tests/workspace_api.sol

H = use "harness".
J = use "std/jsondoc".

upto n = if n <= 0 then [] else List.range 0 (n - 1).

repeatChar : Int -> String -> String | pure.
repeatChar n ch =
  if n <= 0 then ""
  else
    grown = List.fold (fn acc _ -> if String.len acc >= n then acc else acc + acc) ch (upto 20);
    String.slice grown 0 n.

jsonStr : J.Json -> String -> String.
jsonStr doc key =
  case J.get key doc of
    Ok val ->
      (case J.text val of
         Ok s -> s
       | Err why -> error "json field '{key}' is not a string ({why}): {J.render doc}")
  | Err why -> error "missing json field '{key}' ({why}): {J.render doc}".

jsonList : J.Json -> String -> List J.Json.
jsonList doc key =
  case J.get key doc of
    Ok val ->
      (case J.items val of
         Ok xs -> xs
       | Err why -> error "json field '{key}' is not a list ({why}): {J.render doc}")
  | Err why -> error "missing json field '{key}' ({why}): {J.render doc}".

jsonIsNull : J.Json -> String -> Bool.
jsonIsNull doc key =
  case J.get key doc of
    Ok J.JNull -> True
  | _ -> False.

jsonStrings : List J.Json -> List String.
jsonStrings xs =
  List.map (fn item ->
    case J.text item of
      Ok s -> s
    | Err why -> error "expected json string in list ({why}), got {J.render item}") xs.

listContains : String -> List String -> Bool | pure.
listContains target xs =
  List.fold (fn acc s -> if acc then True else s == target) False xs.

listEq : List String -> List String -> Bool | pure.
listEq a b =
  if List.len a != List.len b then False
  else
    List.fold (fn acc i -> if acc then (a ! i) == (b ! i) else False) True (upto (List.len a)).

payloadJson : String -> List (String, J.Json) -> String.
payloadJson op fields =
  J.render (J.JObj (("version", J.JNum 1) :: ("op", J.JStr op) :: fields)).

httpOpts : HttpOptions.
httpOpts = HttpOptions 20000 16777216 65536 NoRedirect "" [].

parseJson : String -> J.Json.
parseJson text =
  case J.parse text of
    Ok doc -> doc
  | Err why -> error "invalid json response: {why}\nbody: {text}".

apiRequest : String -> List (String, J.Json) -> (Int, J.Json) | coeffect H.Server | effect IO.
apiRequest op fields =
  srv = get H.Server;
  endpoint = "{srv.url}/qrepo/workspace/v1";
  body = unwrap (Utf8.encode (payloadJson op fields));
  req = HttpRequest "POST" endpoint [("Content-Type", "application/json")] body;
  case Http.request httpOpts req of
    Ok (HttpResponse status _ respBytes) ->
      text = unwrap (Utf8.decode respBytes);
      (status, parseJson text)
  | Err (HttpError _ code msg) -> error "HTTP {op} failed ({code}): {msg}".

submitWrite : String -> String -> String -> (Int, J.Json) | coeffect H.Server | effect IO.
submitWrite body expected path =
  apiRequest "write" [
    ("expected", J.JStr expected),
    ("path", J.JStr path),
    ("text", J.JStr body),
    ("message", J.JStr "Edit over HTTP")
  ].

finishCurl : String -> Child -> (Int, J.Json).
finishCurl outFile child =
  (readRes, child2) = Child.read 64 20000 child;
  waitRes = Child.wait 20000 child2;
  case waitRes of
    Ok 0 ->
      codeStr = String.trim (unwrap (Utf8.decode (unwrap readRes)));
      status = parseInt codeStr;
      body = readNow outFile;
      (status, parseJson body)
  | Ok code -> error "curl exited {code}"
  | Err why -> error "curl wait failed: {why}".

# Dispatch two conditional write HTTP POSTs concurrently via two child `curl`
# processes so both hit the loopback server in parallel.
concurrentWrites : String -> String -> String -> String -> ((Int, J.Json), (Int, J.Json))
  | coeffect H.Server | effect IO.
concurrentWrites scratch expected body0 body1 =
  srv = get H.Server;
  endpoint = "{srv.url}/qrepo/workspace/v1";
  p0 = payloadJson "write" [
    ("expected", J.JStr expected),
    ("path", J.JStr "notes.md"),
    ("text", J.JStr body0),
    ("message", J.JStr "Edit over HTTP")
  ];
  p1 = payloadJson "write" [
    ("expected", J.JStr expected),
    ("path", J.JStr "notes.md"),
    ("text", J.JStr body1),
    ("message", J.JStr "Edit over HTTP")
  ];
  out0 = "{scratch}/race-0.json";
  out1 = "{scratch}/race-1.json";
  argv0 = ["curl", "-sS", "-o", out0, "-w", "%\{http_code\}", "-H", "Content-Type: application/json", "--data-binary", p0, endpoint];
  argv1 = ["curl", "-sS", "-o", out1, "-w", "%\{http_code\}", "-H", "Content-Type: application/json", "--data-binary", p1, endpoint];
  case Child.open argv0 of
    Err why -> error "failed to spawn curl 0: {why}"
  | Ok c0 ->
      (case Child.open argv1 of
         Err why ->
           _ = Child.kill c0;
           error "failed to spawn curl 1: {why}"
       | Ok c1 ->
           r0 = finishCurl out0 c0;
           r1 = finishCurl out1 c1;
           (r0, r1)).

runStaleSmoke : List String -> String -> String
  | coeffect H.Server | effect IO.
runStaleSmoke smokeArgs _ =
  case Child.open (smokeArgs + ["stale"]) of
    Err why -> error "failed to start smoke stale: {why}"
  | Ok child ->
      (expRes, child2) = Child.expect "opened\n" 20000 child;
      (case expRes of
         Err why ->
           _ = Child.kill child2;
           error "smoke stale did not print opened: {why}"
       | Ok _ ->
           (_, filesDoc) = apiRequest "files" [];
           latest0 = jsonStr filesDoc "revision";
           (st, latestDoc) = submitWrite "Peer advanced after editor opened\n" latest0 "notes.md";
           _ = H.assertTrue (st == 200) "advance revision while editor open";
           latestRev = jsonStr latestDoc "revision";
           (wRes, child3) = Child.write (unwrap (Utf8.encode "proceed\n")) child2;
           (case wRes of
              Err why ->
                _ = Child.kill child3;
                error "failed to write proceed to smoke stale: {why}"
            | Ok _ ->
                (outRes, child4) = Child.read 65536 20000 child3;
                waitRes = Child.wait 20000 child4;
                outText = case outRes of
                    Ok bytes -> String.trim (unwrap (Utf8.decode bytes))
                  | Err _ -> "";
                (case waitRes of
                   Ok 0 ->
                     _ = if outText != "" then print outText else Unit;
                     latestRev
                 | Ok code -> error "smoke stale exited {code}: {outText}"
                 | Err why -> error "smoke stale wait failed: {why}"))).

runSuite : String -> Option String -> Unit | coeffect H.QrBin | effect H.Process, IO.
runSuite scratch maybeSmoke =
  server = "{scratch}/server";
  peer = "{scratch}/peer";
  _ = H.mkdirAll server >>
      H.mkdirAll peer;
  original = "# Initial note\n";
  _ = H.qrOk server ["init"] >>
      writeNow "{server}/notes.md" original >>
      H.writeRaw "{server}/binary" "\\000\\377" >>
      H.qrOk server ["commit", "Seed direct workspace"];
  initial = String.trim (H.head server);
  port = H.pickPort Unit;

  case with managed (H.qrServer server port) as H.Server in {
    srv = get H.Server;
    _ = H.qrOk peer ["clone", srv.url];

    # 1. Direct workspace reads and validation
    (stFiles, filesDoc) = apiRequest "files" [];
    _ = H.assertTrue (stFiles == 200) "files status 200" >>
        H.assertTrue (jsonStr filesDoc "revision" == initial) "files revision matches initial" >>
        H.assertTrue (listContains "notes.md" (jsonStrings (jsonList filesDoc "paths"))) "files lists notes.md";

    (_, fileDoc) = apiRequest "file" [("path", J.JStr "notes.md"), ("revision", J.JStr initial)];
    _ = H.assertTrue (jsonStr fileDoc "text" == original) "file text at initial";

    (_, histDoc) = apiRequest "history" [("revision", J.JStr initial)];
    entries0 = jsonList histDoc "entries";
    _ = H.assertTrue (jsonStr (entries0 ! 0) "id" == initial) "history head is initial";

    (stMissing, _) = apiRequest "file" [("path", J.JStr "missing.md")];
    _ = H.assertTrue (stMissing == 404) "missing file returns 404";

    (stBin, _) = apiRequest "file" [("path", J.JStr "binary")];
    _ = H.assertTrue (stBin == 422) "binary file returns 422";

    (stRev404, _) = apiRequest "file" [("path", J.JStr "notes.md"), ("revision", J.JStr (repeatChar 64 "f"))];
    _ = H.assertTrue (stRev404 == 404) "unknown revision returns 404";

    (stEsc, _) = submitWrite "Unsafe" initial "../escape.md";
    _ = H.assertTrue (stEsc == 400) "parent traversal returns 400";

    (stMeta, _) = submitWrite "Unsafe" initial ".QREPO/config.json";
    _ = H.assertTrue (stMeta == 400) "reserved metadata path returns 400";

    (stCol, _) = submitWrite "Collides" initial "notes.md/child";
    _ = H.assertTrue (stCol == 409) "file/dir path collision returns 409";

    (stBig, _) = submitWrite (repeatChar 262145 "x") initial "notes.md";
    _ = H.assertTrue (stBig == 413) "oversized body returns 413";

    _ = H.assertTrue (String.trim (H.head server) == initial) "server HEAD unchanged after validation" >>
        print "Direct workspace reads and validation: PASS";

    # 2. Conditional write and replication interoperability
    body0 = "# First client\nCafé 🌱\n";
    body1 = "# Second client\nExact bytes\n";
    ((c0, d0), (c1, d1)) = concurrentWrites scratch initial body0 body1;
    _ = H.assertTrue ((c0 == 200 and c1 == 412) or (c0 == 412 and c1 == 200)) "concurrent writes yield 200 and 412 (got {c0}, {c1})";
    winDoc = if c0 == 200 then d0 else d1;
    loseDoc = if c0 == 200 then d1 else d0;
    winBody = if c0 == 200 then body0 else body1;
    revision = jsonStr winDoc "revision";
    _ = H.assertTrue (jsonStr loseDoc "revision" == revision) "412 reports winning revision" >>
        H.assertTrue (String.trim (H.head server) == revision and revision != initial) "server HEAD advanced to winner";

    (_, curFile) = apiRequest "file" [("path", J.JStr "notes.md")];
    _ = H.assertTrue (jsonStr curFile "text" == winBody) "current file matches winner";

    (_, origFile) = apiRequest "file" [("path", J.JStr "notes.md"), ("revision", J.JStr initial)];
    _ = H.assertTrue (jsonStr origFile "text" == original) "historical file at initial preserved";

    (_, revHist) = apiRequest "history" [("revision", J.JStr revision)];
    revEntries = jsonList revHist "entries";
    revParents = jsonStrings (jsonList (revEntries ! 0) "parents");
    _ = H.assertTrue (listEq revParents [initial]) "winner parent is initial";

    (_, idemDoc) = submitWrite winBody revision "notes.md";
    _ = H.assertTrue (jsonStr idemDoc "revision" == revision) "idempotent re-submit returns same revision" >>
        H.assertTrue (readNow "{server}/notes.md" == original) "server working tree untouched";

    _ = H.qrOk peer ["pull"] >>
        H.assertTrue (String.trim (H.head peer) == revision) "peer HEAD matches winner after pull" >>
        H.assertTrue (readNow "{peer}/notes.md" == winBody) "peer working tree matches winner" >>
        print "Direct workspace conditional write and replication interoperability: PASS";

    # 3. Pinned history pagination
    tip = List.fold (fn cur n ->
      (st, wrote) = submitWrite "Page fixture {n}\n" cur "notes.md";
      _ = H.assertTrue (st == 200) "page fixture write {n} returned {st}";
      jsonStr wrote "revision"
    ) revision (upto 30);

    (_, page) = apiRequest "history" [("revision", J.JStr tip)];
    pageEntries = jsonList page "entries";
    _ = H.assertTrue (List.len pageEntries == 30) "first history page has 30 entries";
    nextCursor = jsonStr page "next";
    _ = H.assertTrue (nextCursor != "") "first history page has non-empty next cursor";

    (stNewer, _) = submitWrite "Newer than the history view\n" tip "notes.md";
    _ = H.assertTrue (stNewer == 200) "newer write after page 1 returns 200";

    (_, older) = apiRequest "history" [("revision", J.JStr tip), ("cursor", J.JStr nextCursor)];
    _ = H.assertTrue (jsonStr older "revision" == tip) "second page pinned to tip" >>
        H.assertTrue (jsonIsNull older "next") "second page has null next";
    olderIds = List.map (fn e -> jsonStr e "id") (jsonList older "entries");
    _ = H.assertTrue (listEq olderIds [revision, initial]) "second page entries are [revision, initial]" >>
        print "Direct workspace pinned history pagination: PASS";

    # 4. Optional linked editor smoke test
    case maybeSmoke of
      None -> Unit
    | Some smokeBin ->
        (qr = get H.QrBin;
         smokeArgs = [smokeBin, qr, srv.url, "remote", tip];
         latestRev = runStaleSmoke smokeArgs tip;
         _ = H.assertTrue (String.trim (H.head server) == latestRev) "server HEAD matches latest after stale smoke";
         (_, afterStale) = apiRequest "file" [("path", J.JStr "notes.md")];
         _ = H.assertTrue (jsonStr afterStale "text" == "Peer advanced after editor opened\n") "file text after stale smoke";
         _ = case perform H.Process.run (ProcessSpec (smokeArgs + ["save"]) "" [] "" 20000) of
             Ok (ProcessResult 0 _ _) -> Unit
           | Ok (ProcessResult code out err) -> error "smoke save exited {code}: {out}{err}"
           | Err msg -> error "smoke save failed: {msg}";
         (_, published) = apiRequest "file" [("path", J.JStr "notes.md")];
         pubRev = jsonStr published "revision";
         pubText = jsonStr published "text";
         _ = H.assertTrue (pubText == "# Saved by the linked editor\n\nCheckpoint text.\n") "published text from linked editor";
         (_, latestHist) = apiRequest "history" [];
         latestParents = jsonStrings (jsonList ((jsonList latestHist "entries") ! 0) "parents");
         _ = H.assertTrue (listEq latestParents [latestRev]) "linked editor save parent is latestRev" >>
             H.qrOk peer ["pull"] >>
             H.assertTrue (String.trim (H.head peer) == pubRev) "peer HEAD matches linked editor publish" >>
             H.assertTrue (readNow "{peer}/notes.md" == pubText) "peer working tree matches linked editor publish";
         H.assertTrue (readNow "{server}/notes.md" == original) "server working tree still untouched")
  } of
    Ok _ -> Unit
  | Err why -> error "workspace_api server failed: {why}".

>!
  qr = H.defaultQr Unit;
  argv = args Unit;
  maybeSmoke = if List.len argv > 0 then Some (argv ! 0) else None;
  case with qr as H.QrBin in
    handle H.Process.run spec -> H.liveProcess spec in
      with managed (H.managedTempDir "qrepo-workspace-api") as H.Repo in {
        runSuite (get H.Repo) maybeSmoke
      } of
    Ok _ -> Unit
  | Err why -> error "workspace_api failed: {why}".
