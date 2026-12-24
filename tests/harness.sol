profile sol, effects.

# tests/harness.sol -- Shared effects, coeffects, and managed workspace/server
# providers for QRepo Sol test and benchmark scripts.
#
#   H = use "harness".
#
# Coeffects:
#   H.QrBin  : String        -- path to the `qr` executable
#   H.Repo   : String        -- active disposable repository directory
#   H.Server : ServerHandle  -- managed loopback `qr serve` instance
#
# Effects:
#   H.Process -- run (ProcessSpec String -> Result ProcessResult String)

ServerHandle = Record { url : String, port : Int, pid : Int }.

QrBin = Coeffect String.
Repo = Coeffect String.
Server = Coeffect ServerHandle.

Process = Effect {
  run : ProcessSpec String -> Result ProcessResult String
}.

liveProcess : ProcessSpec String -> Result ProcessResult String.
liveProcess spec = mapErr (fn e -> str e) (Proc.runNow spec).

defaultQr : Unit -> String.
defaultQr _ =
  case unwrap (Env.get "QR") of
    EnvText value -> if value == "" then fallbackQr Unit else value
  | EnvMissing -> fallbackQr Unit.

fallbackQr : Unit -> String.
fallbackQr _ =
  case unwrap (Env.get "PWD") of
    EnvText dir -> if dir == "" then "./qr" else "{dir}/qr"
  | EnvMissing -> "./qr".

assertTrue : Bool -> String -> Unit | pure.
assertTrue cond msg = if cond then Unit else error "assertion failed: {msg}".

nowUs : Unit -> Int.
nowUs _ = Sys.mtime Unit / 10.

managedTempDir : String -> { acquire : Unit -> Result String String, release : String -> Result Unit String }.
managedTempDir prefix =
  { acquire = fn _ ->
      case Proc.runNow (ProcessSpec ["mktemp", "-d", "/tmp/{prefix}-XXXXXXXX"] "" [] "" 0) of
        Ok (ProcessResult 0 out _) ->
          dir = String.trim out;
          (case Proc.runNow (ProcessSpec ["perl", "-MPOSIX", "-e", dirWatcher, dir] "" [] "" 0) of
              Ok (ProcessResult 0 _ _) -> Ok dir
            | Ok (ProcessResult code _ err) -> Err "could not start the cleanup watcher for {dir} (exit {code}): {err}"
            | Err e -> Err (str e))
      | Ok (ProcessResult code _ err) -> Err "mktemp exited {code}: {err}"
      | Err e -> Err (str e),
    release = fn dir ->
      case Proc.runNow (ProcessSpec ["rm", "-rf", dir] "" [] "" 0) of
        Ok (ProcessResult 0 _ _) -> Ok Unit
      | Ok (ProcessResult code _ err) -> Err "rm -rf {dir} exited {code}: {err}"
      | Err e -> Err (str e) }.

findFreePort : (remaining : Int | remaining >= 0 and measure remaining) -> Int -> Int | effect Process.
findFreePort remaining port =
  if remaining <= 0 then error "could not find a free loopback port"
  else
    case perform Process.run (ProcessSpec ["nc", "-z", "127.0.0.1", str port] "" [] "" 0) of
      Ok (ProcessResult 0 _ _) -> findFreePort (remaining - 1) (port + 1)
    | _ -> port.

pickPort : Unit -> Int | effect Process, IO.
pickPort _ =
  base = 22000 + ((Sys.mtime Unit / 10) % 30000);
  findFreePort 40 base.

# A failed assertion ends the run without calling a provider's release, so
# servers and temp dirs are also tied to the Sol process that made them: a
# detached perl watcher polls that process (perl's parent) and cleans up once
# it has gone. A normal release does the same work first.
#
# serveWatcher LOG CMD...: prints CMD's pid, then stays as CMD's parent; when
# CMD exits it exits too, and when the owner dies it stops CMD (TERM, then KILL)
# and removes LOG.
serveWatcher = "my $log = shift @ARGV; my $owner = getppid(); pipe(R, W) or die $!; my $w = fork(); die $! unless defined $w; if ($w > 0) \{ close W; my $pid = <R>; print $pid; exit 0; } close R; POSIX::setsid(); open STDIN, '<', '/dev/null'; open STDOUT, '>', $log; open STDERR, '>&STDOUT'; my $q = fork(); die $! unless defined $q; if ($q == 0) \{ close W; exec @ARGV or die $!; } print W \"$q\\n\"; close W; while (1) \{ last if waitpid($q, POSIX::WNOHANG()) == $q; if (!kill(0, $owner)) \{ kill 'TERM', $q; select(undef, undef, undef, 1); kill 'KILL', $q; waitpid($q, 0); unlink $log; last; } select(undef, undef, undef, 0.05); } exit 0;".

# dirWatcher DIR: removes DIR once the owner (perl's parent) has gone.
dirWatcher = "my $dir = shift @ARGV; my $owner = getppid(); my $w = fork(); die $! unless defined $w; exit 0 if $w > 0; POSIX::setsid(); open STDIN, '<', '/dev/null'; open STDOUT, '>', '/dev/null'; open STDERR, '>&STDOUT'; sleep 1 while kill(0, $owner); system('rm', '-rf', $dir); exit 0;".

# Start `qr --root <root> serve <port> --address 127.0.0.1` in the background,
# wait for the TCP listener to accept connections, and stop it on scope exit.
qrServer : String -> Int -> { acquire : Unit -> Result ServerHandle String, release : ServerHandle -> Result Unit String }
  | coeffect QrBin | effect IO.
qrServer root port =
  qr = get QrBin;
  logFile = "/tmp/qrepo-serve-{port}.log";
  daemonize = serveWatcher;
  { acquire = fn _ ->
      argv = ["perl", "-MPOSIX", "-e", daemonize, logFile, qr, "--root", root, "serve", str port, "--address", "127.0.0.1"];
      case Proc.runNow (ProcessSpec argv "" [] "" 0) of
        Ok (ProcessResult 0 out _) ->
          pid = parseInt (String.trim out);
          url = "http://127.0.0.1:{port}";
          waitCmd = "i=0; while [ $i -lt 100 ]; do nc -z 127.0.0.1 {port} >/dev/null 2>&1 && exit 0; kill -0 {pid} >/dev/null 2>&1 || exit 2; sleep 0.05; i=$((i+1)); done; exit 1";
          (case Proc.runNow (ProcessSpec ["/bin/sh", "-c", waitCmd] "" [] "" 0) of
              Ok (ProcessResult 0 _ _) -> Ok { url = url, port = port, pid = pid }
            | Ok (ProcessResult code _ err) ->
                _ = Proc.runNow (ProcessSpec ["kill", str pid] "" [] "" 0);
                logText = if exists logFile then readNow logFile else "";
                Err "qr serve on port {port} (pid {pid}) did not become ready (wait exit {code}): {err} {logText}"
            | Err e ->
                _ = Proc.runNow (ProcessSpec ["kill", str pid] "" [] "" 0);
                Err (str e))
      | Ok (ProcessResult code _ err) -> Err "failed to launch qr serve (exit {code}): {err}"
      | Err e -> Err (str e),
    release = fn srv ->
      stopCmd = "kill {srv.pid} >/dev/null 2>&1 || true; i=0; while kill -0 {srv.pid} >/dev/null 2>&1 && [ $i -lt 50 ]; do sleep 0.05; i=$((i+1)); done; kill -9 {srv.pid} >/dev/null 2>&1 || true; rm -f '{logFile}'";
      case Proc.runNow (ProcessSpec ["/bin/sh", "-c", stopCmd] "" [] "" 0) of
        Ok _ -> Ok Unit
      | Err e -> Err (str e) }.

qrRun : String -> List String -> ProcessResult | coeffect QrBin | effect Process.
qrRun root argv =
  qr = get QrBin;
  case perform Process.run (ProcessSpec (qr :: "--root" :: root :: argv) "" [] "" 0) of
    Ok res -> res
  | Err msg -> error "qr {argv}: {msg}".

qrOk : String -> List String -> String | coeffect QrBin | effect Process.
qrOk root argv =
  ProcessResult status out err = qrRun root argv;
  if status == 0 then out else error "qr {argv} exited {status}: {out}{err}".

qrCode : String -> List String -> Int -> String | coeffect QrBin | effect Process.
qrCode root argv want =
  ProcessResult status out err = qrRun root argv;
  if status == want then out + err else error "qr {argv} exited {status} (expected {want}): {out}{err}".

qrCodeOut : String -> List String -> Int -> String | coeffect QrBin | effect Process.
qrCodeOut root argv want =
  ProcessResult status out err = qrRun root argv;
  if status == want then out else error "qr {argv} exited {status} (expected {want}): {out}{err}".

qrFail : String -> List String -> String | coeffect QrBin | effect Process.
qrFail root argv =
  ProcessResult status out err = qrRun root argv;
  if status != 0 then out + err else error "qr {argv} unexpectedly succeeded: {out}".

qrTimed : String -> List String -> Int | coeffect QrBin | effect Process, IO.
qrTimed root argv =
  t0 = nowUs Unit;
  _ = qrOk root argv;
  nowUs Unit - t0.

mkdirAll : String -> Unit | effect Process.
mkdirAll dir =
  case perform Process.run (ProcessSpec ["mkdir", "-p", dir] "" [] "" 0) of
    Ok (ProcessResult 0 _ _) -> Unit
  | Ok (ProcessResult code out err) -> error "mkdir -p {dir} exited {code}: {out}{err}"
  | Err msg -> error "mkdir -p {dir}: {msg}".

rmFile : String -> Unit | effect Process.
rmFile path =
  case perform Process.run (ProcessSpec ["rm", "-f", path] "" [] "" 0) of
    Ok (ProcessResult 0 _ _) -> Unit
  | Ok (ProcessResult code out err) -> error "rm -f {path} exited {code}: {out}{err}"
  | Err msg -> error "rm -f {path}: {msg}".

fileExists : String -> Bool | effect Process.
fileExists path =
  case perform Process.run (ProcessSpec ["test", "-e", path] "" [] "" 0) of
    Ok (ProcessResult 0 _ _) -> True
  | _ -> False.

# Write raw bytes specified as a printf escape string (e.g. "\\000\\001binary").
writeRaw : String -> String -> Unit | effect Process.
writeRaw path fmt =
  cmd = "printf '{fmt}' > '{path}'";
  case perform Process.run (ProcessSpec ["/bin/sh", "-c", cmd] "" [] "" 0) of
    Ok (ProcessResult 0 _ _) -> Unit
  | Ok (ProcessResult code out err) -> error "writeRaw {path} exited {code}: {out}{err}"
  | Err msg -> error "writeRaw {path}: {msg}".

head : String -> String.
head root = readNow "{root}/.qrepo/HEAD".
