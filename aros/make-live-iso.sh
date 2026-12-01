#!/usr/bin/env bash
set -euo pipefail

repo=$(cd "$(dirname "$0")/.." && pwd)
: "${BASE_ISO:?set BASE_ISO to the matching bootable AROS ISO}"
package=${1:-$repo/build/aros-x86_64}
output=${2:-$repo/build/releases/VyseTV-AROS-x86_64-live.iso}

mkdir -p "$(dirname "$output")"
cp --reflink=auto "$BASE_ISO" "$output"
maps=(
  -map "$package/VyseTV" /Applications/VyseTV/VyseTV
  -map "$package/VyseTV.info" /Applications/VyseTV/VyseTV.info
  -map "$package/icudtl.dat" /Applications/VyseTV/icudtl.dat
  -map "$package/assets" /Applications/VyseTV/assets
  -map "$repo/aros/default-iptv-source.json" /Applications/VyseTV/iptv-sources.json
  -map "$repo/aros/iptv-org-index.m3u" /Applications/VyseTV/iptv-org-index.m3u
  -map "$repo/aros/live-network-db" /Applications/VyseTV/network-db
)
if [[ -f $package/demo.mp4 ]]; then
  maps+=( -map "$package/demo.mp4" /Applications/VyseTV/demo.mp4 )
fi
if [[ -f $package/hdhomerun.library ]]; then
  maps+=( -map "$package/hdhomerun.library" /Libs/hdhomerun.library )
fi
if [[ -f $package/egl.library ]]; then
  maps+=( -map "$package/egl.library" /Libs/egl.library )
fi
xorriso -indev "$output" -outdev "$output" -boot_image any keep \
  "${maps[@]}" \
  -map "$repo/aros/LiveCD-Startup" /S/User-Startup \
  -commit
sha256sum "$output"
