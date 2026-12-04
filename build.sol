# build.sol -- Build ./qr. Extra arguments go to `fpr build`, for example
#   fpr sol build.sol --cflag -DQREPO_TEST_FAULTS -o build/qr-fault
T = use "fprisc-env".

buildQr : List String -> Unit.
buildQr extra =
  t = T.toolchain Unit;
  crypto = if T.isDarwin Unit then [] else ["--link", "-lcrypto"];
  T.fpr t (["build", "qr.fpr", "--system=posix", "--with", "posix.c", "--harts", "2", "-o", "qr"] + crypto + extra).

>! buildQr (args Unit).
