# fprisc-env.sol -- The FP-RISC compiler QRepo builds with, and the small
# command helpers the build and test scripts share.
#
#   T = use "fprisc-env".          # from the repository root
#   T = use "../fprisc-env".       # from editor/ or tests/
#
# Run every script from the repository root (`fpr sol build.sol`): paths are
# relative to it, and `root Unit` refuses any other directory.
#
# The compiler, in order:
#   1. FPR, when set: that compiler, whatever its version.
#   2. deps/fprisc/fpr, when fetch-fprisc.sol has built it at the commit in
#      fprisc.rev with no local source changes; FPR_HOME points at the
#      checkout. A checkout off the pin or dirty is skipped with a note.
#   3. Otherwise `fpr` from PATH. Through the fprmeta launcher that is the
#      release fpr.toml pins (exactly 0.24.0, the same commit as fprisc.rev).

Toolchain = Record { fpr : String, env : List (String, String), source : String }.

# ---- commands ------------------------------------------------------------------

fail : String -> a.
fail msg =
  _ = IO.stderrText "{msg}\n";
  _ = Script.exit 1;
  error msg.

spec : List String -> List (String, String) -> ProcessSpec String.
spec argv env = ProcessSpec argv "" env "" 0.

# Run with the terminal's stdin, stdout and stderr; stop the script with the
# command's exit code when it fails.
runWith : List (String, String) -> List String -> Unit.
runWith env argv =
  case Proc.inheritNow (spec argv env) of
    Ok 0 -> Unit
  | Ok code ->
      _ = IO.stderrText "command failed (exit {code}): {String.join " " argv}\n";
      _ = Script.exit code;
      error "command failed"
  | Err e -> fail "could not run {String.join " " argv}: {e}".

run : List String -> Unit.
run argv = runWith [] argv.

# Run and capture stdout, trimmed. Failure stops the script.
capture : List String -> String.
capture argv =
  case Proc.runNow (spec argv []) of
    Ok (ProcessResult 0 out _) -> String.trim out
  | Ok (ProcessResult code out err) -> fail "{String.join " " argv} exited {code}: {err}{out}"
  | Err e -> fail "could not run {String.join " " argv}: {str e}".

# Run and capture stdout byte for byte. Failure stops the script.
captureRaw : List String -> String.
captureRaw argv =
  case Proc.runNow (spec argv []) of
    Ok (ProcessResult 0 out _) -> out
  | Ok (ProcessResult code out err) -> fail "{String.join " " argv} exited {code}: {err}{out}"
  | Err e -> fail "could not run {String.join " " argv}: {str e}".

# Run and report success; output is discarded.
succeeds : List String -> Bool.
succeeds argv =
  case Proc.runNow (spec argv []) of
    Ok (ProcessResult 0 _ _) -> True
  | _ -> False.

envOr : String -> String -> String.
envOr name fallback =
  case Env.get name of
    Ok (EnvText value) -> if value == "" then fallback else value
  | _ -> fallback.

# ---- the repository ------------------------------------------------------------

root : Unit -> String.
root _ =
  dir = case IO.cwd Unit of
    Ok d -> d
  | Err e -> fail "cannot read the working directory: {e}";
  if succeeds ["test", "-f", "{dir}/qr.fpr", "-a", "-f", "{dir}/fprisc.rev"] then dir
  else fail "Run this script from the QRepo repository root (the directory with qr.fpr).".

isDarwin : Unit -> Bool.
isDarwin _ = capture ["uname", "-s"] == "Darwin".

# An absolute path for DIR, which is created when missing.
absDir : String -> String.
absDir dir =
  _ = run ["mkdir", "-p", dir];
  capture ["sh", "-c", "cd \"$1\" && pwd -P", "absdir", dir].

# A fresh directory from `mktemp -d TEMPLATE` that is removed when this script
# ends, even when it stops on a failure: a detached perl watcher waits for the
# Sol process (perl's parent) to exit. Removing it earlier is fine.
scratchDir : String -> String.
scratchDir template =
  dir = capture ["mktemp", "-d", template];
  watcher = "my $dir = shift @ARGV; my $owner = getppid(); my $w = fork(); die $! unless defined $w; exit 0 if $w > 0; POSIX::setsid(); open STDIN, '<', '/dev/null'; open STDOUT, '>', '/dev/null'; open STDERR, '>&STDOUT'; sleep 1 while kill(0, $owner); system('rm', '-rf', $dir); exit 0;";
  _ = run ["perl", "-MPOSIX", "-e", watcher, dir];
  dir.

pinned : Unit -> String.
pinned _ = String.trim (readPath "fprisc.rev").

# ---- the compiler ----------------------------------------------------------------

toolchain : Unit -> Toolchain.
toolchain _ =
  dir = root Unit;
  explicit = envOr "FPR" "";
  release = { fpr = "fpr", env = [], source = "the fpr.toml release" };
  if explicit != "" then { fpr = explicit, env = [], source = "FPR" }
  else if succeeds ["test", "-x", "{dir}/deps/fprisc/fpr"] then depsToolchain dir release
  else release.

# deps/fprisc is used only at the pinned commit with no local source changes;
# otherwise the build says why and falls back to the release.
depsToolchain : String -> Toolchain -> Toolchain.
depsToolchain dir release =
  dep = "{dir}/deps/fprisc";
  want = pinned Unit;
  actual = case Proc.runNow (spec ["git", "-C", dep, "rev-parse", "HEAD"] []) of
    Ok (ProcessResult 0 out _) -> String.trim out
  | _ -> "";
  dirty = case Proc.runNow (spec ["git", "-C", dep, "status", "--porcelain", "--untracked-files=no"] []) of
    Ok (ProcessResult 0 out _) -> String.trim out
  | _ -> "unreadable";
  if actual != want then
    note "deps/fprisc is at {actual}, not the pinned {want}; using the fpr.toml release." release
  else if dirty != "" then
    note "deps/fprisc has local source changes; using the fpr.toml release (set FPR to use the checkout)." release
  else { fpr = "{dep}/fpr", env = [("FPR_HOME", dep)], source = "deps/fprisc" }.

note : String -> a -> a.
note msg value =
  _ = IO.stderrText "{msg}\n";
  value.

# Run the chosen compiler with ARGS.
fpr : Toolchain -> List String -> Unit.
fpr t args = runWith t.env (t.fpr :: args).
