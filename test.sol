# test.sol -- Build ./qr and build/qr-fault, then run the full suite
# (loopback servers and /tmp scratch only).
#   fpr sol test.sol
# Suites alone: QR_FAULT=$PWD/build/qr-fault fpr sol tests/check.sol (and remote,
# fixes, sync, textsync). The editor has its own: editor/build.sol, editor/test.sol.
T = use "fprisc-env".

suites = ["check", "remote", "fixes", "sync", "textsync"].

nativeTest : T.Toolchain -> String -> Unit.
nativeTest t name =
  _ = T.fpr t ["build", "tests/{name}.fpr", "--system=posix", "--harts", "2", "-o", "build/{name}-test"];
  T.run ["build/{name}-test"].

testAll : Unit -> Unit.
testAll _ =
  dir = T.root Unit;
  t = T.toolchain Unit;
  crypto = if T.isDarwin Unit then [] else ["--link", "-lcrypto"];
  qrBuild = ["build", "qr.fpr", "--system=posix", "--with", "posix.c", "--harts", "2"] + crypto;
  _ = T.fpr t (qrBuild + ["-o", "qr"]);
  _ = T.run ["mkdir", "-p", "build"];
  _ = T.fpr t (qrBuild + ["--cflag", "-DQREPO_TEST_FAULTS", "-o", "build/qr-fault"]);
  env = [("QR_FAULT", "{dir}/build/qr-fault"), ("QR", "{dir}/qr")];
  sol = T.envOr "SOL" "fpr";
  suite = fn name -> T.runWith env [sol, "sol", "tests/{name}.sol"];
  _ = suite "check";
  _ = nativeTest t "merge";
  _ = nativeTest t "text";
  _ = List.fold (fn _ name -> suite name) Unit (List.drop 1 suites);
  print "test.sol: all suites passed".

>! testAll Unit.
