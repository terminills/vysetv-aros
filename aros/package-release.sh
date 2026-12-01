#!/usr/bin/env bash
set -euo pipefail

repo=$(cd "$(dirname "$0")/.." && pwd)
package=${1:-$repo/build/aros-x86_64}
version=${2:-dev}
release_dir=${RELEASE_DIR:-$repo/build/releases}
name="VyseTV-AROS-x86_64-$version"
stage="$release_dir/$name"

mkdir -p "$stage" "$release_dir"
install -m 755 "$package/VyseTV" "$stage/VyseTV"
install -m 644 "$repo/aros/VyseTV.info" "$stage/VyseTV.info"
install -m 644 "$package/icudtl.dat" "$stage/icudtl.dat"
cp -a "$package/assets" "$stage/assets"
install -m 644 "$repo/aros/default-iptv-source.json" "$stage/iptv-sources.json"
install -m 644 "$repo/aros/iptv-org-index.m3u" "$stage/iptv-org-index.m3u"
if [[ -f $package/hdhomerun.library ]]; then
  install -m 644 "$package/hdhomerun.library" "$stage/hdhomerun.library"
fi
if [[ -f $package/egl.library ]]; then
  install -m 644 "$package/egl.library" "$stage/egl.library"
fi
if [[ -f $package/demo.mp4 ]]; then
  install -m 644 "$package/demo.mp4" "$stage/demo.mp4"
fi
install -m 644 "$repo/aros/README.md" "$stage/README.md"
install -m 644 "$repo/LICENSE" "$stage/LICENSE"
(cd "$release_dir" && zip -q -r "$name.zip" "$name")
(cd "$release_dir" && sha256sum "$name.zip" >"$name.zip.sha256")
echo "$release_dir/$name.zip"
