#!/usr/bin/env bash
set -euo pipefail

repo=$(cd "$(dirname "$0")/.." && pwd)
: "${AROS_SOURCE:?set AROS_SOURCE to a clean AROS master checkout}"
: "${AROS_BUILD:?set AROS_BUILD to its configured build directory}"

patch=$repo/aros/patches/0001-hdhomerun-library.patch
library_source=$AROS_SOURCE/workbench/libs/hdhomerun

if [[ ! -d $library_source ]]; then
  git -C "$AROS_SOURCE" apply --check "$patch"
  git -C "$AROS_SOURCE" apply "$patch"
elif ! git -C "$AROS_SOURCE" apply --reverse --check "$patch"; then
  echo "The existing HDHomeRun source does not match $patch" >&2
  exit 2
fi

make -C "$AROS_BUILD" -j"${JOBS:-8}" workbench-libs-hdhomerun

library=$(find "$AROS_BUILD/bin" -path '*/AROS/Libs/hdhomerun.library' \
  -type f -print -quit)
if [[ -z $library ]]; then
  echo "The HDHomeRun library was not installed below $AROS_BUILD/bin" >&2
  exit 2
fi
sha256sum "$library"
