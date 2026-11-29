#!/bin/sh
# Fetch and build the compiler pinned by this QRepo checkout.
set -eu
cd "$(dirname "$0")"
url=${FPRISC_URL:-https://github.com/hyperswine/fprisc.git}
ref=${FPRISC_REF:-$(cat fprisc.rev)}
dep=deps/fprisc
if [ ! -d "$dep/.git" ]; then
  git init -q "$dep"
  git -C "$dep" remote add origin "$url"
fi
if [ -n "$(git -C "$dep" status --porcelain --untracked-files=no)" ]; then
  printf '%s\n' "FP-RISC has local source changes in $dep. Preserve them before fetching another revision." >&2
  exit 1
fi
git -C "$dep" fetch --depth 1 "$url" "$ref"
git -C "$dep" checkout -q --detach FETCH_HEAD
if [ -z "${FPRISC_REF:-}" ]; then
  test "$(git -C "$dep" rev-parse HEAD)" = "$ref"
fi
echo "fprisc at $(git -C "$dep" log -1 --format='%H %ad %s' --date=short)"
make -C "$dep" fpr
