# Source from the repository root. An explicit FPR selects a custom toolchain.
if [ -z "${FPR:-}" ]; then
  pinned=$(cat fprisc.rev)
  actual=$(git -C deps/fprisc rev-parse HEAD 2>/dev/null) || actual=
  if [ "$actual" != "$pinned" ] || [ ! -x deps/fprisc/fpr ]; then
    printf '%s\n' "Build the pinned FP-RISC toolchain with ./fetch-fprisc.sh, or set FPR explicitly." >&2
    exit 1
  fi
  if [ -n "$(git -C deps/fprisc status --porcelain --untracked-files=no)" ]; then
    printf '%s\n' "The pinned FP-RISC checkout has local source changes. Set FPR explicitly to use it." >&2
    exit 1
  fi
  FPR="$PWD/deps/fprisc/fpr"
  export FPR_HOME="$PWD/deps/fprisc"
fi
export FPR
