# fetch-fprisc.sol -- Fetch and build the compiler at fprisc.rev into
# deps/fprisc. Optional: without it the scripts use the fpr.toml release.
#   fpr sol fetch-fprisc.sol
#   FPRISC_URL=/path/to/fprisc fpr sol fetch-fprisc.sol    # fetch from a local checkout
#   FPRISC_REF=main fpr sol fetch-fprisc.sol               # another ref (then the build skips it)
T = use "fprisc-env".

fetch : Unit -> Unit.
fetch _ =
  dir = T.root Unit;
  url = T.envOr "FPRISC_URL" "https://github.com/hyperswine/fprisc.git";
  explicitRef = T.envOr "FPRISC_REF" "";
  ref = if explicitRef == "" then T.pinned Unit else explicitRef;
  dep = "{dir}/deps/fprisc";
  _ = if T.succeeds ["test", "-d", "{dep}/.git"] then Unit
      else
        _ = T.run ["git", "init", "-q", dep];
        T.run ["git", "-C", dep, "remote", "add", "origin", url];
  _ = if T.capture ["git", "-C", dep, "status", "--porcelain", "--untracked-files=no"] == "" then Unit
      else T.fail "FP-RISC has local source changes in {dep}. Preserve them before fetching another revision.";
  _ = T.run ["git", "-C", dep, "fetch", "--depth", "1", url, ref];
  _ = T.run ["git", "-C", dep, "checkout", "-q", "--detach", "FETCH_HEAD"];
  head = T.capture ["git", "-C", dep, "rev-parse", "HEAD"];
  _ = if explicitRef == "" and head != ref then T.fail "fetched {head}, expected {ref}" else Unit;
  _ = print "fprisc at {T.capture ["git", "-C", dep, "log", "-1", "--format=%H %ad %s", "--date=short"]}";
  T.run ["make", "-C", dep, "fpr"].

>! fetch Unit.
