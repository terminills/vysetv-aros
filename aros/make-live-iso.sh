#!/usr/bin/env bash
set -euo pipefail

repo=$(cd "$(dirname "$0")/.." && pwd)
: "${BASE_ISO:?set BASE_ISO to the matching bootable AROS ISO}"
package=${1:-$repo/build/aros-x86_64}
output=${2:-$repo/build/releases/VyseTV-AROS-x86_64-live.iso}

mkdir -p "$(dirname "$output")"
cp --reflink=auto "$BASE_ISO" "$output"
xorriso -indev "$output" -outdev "$output" -boot_image any keep \
  -map "$package" /Applications/VyseTV \
  -map "$repo/aros/LiveCD-Startup" /S/User-Startup \
  -commit
sha256sum "$output"

