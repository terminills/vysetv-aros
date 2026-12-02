#!/usr/bin/env bash
# Rebuild the FFmpeg/libmpv part of the AROS media prefix with gfx.hidd
# hardware decoding. Text, subtitle, TLS and libplacebo dependencies must
# already exist in PREFIX; this script replaces only FFmpeg and libmpv.
set -euo pipefail

repo=$(cd "$(dirname "$0")/.." && pwd)
: "${AROS_BUILD:?set AROS_BUILD to the configured AROS build directory}"
: "${AROS_CONTRIB_SOURCE:?set AROS_CONTRIB_SOURCE to current ADT Contrib}"
: "${MPV_SOURCE:?set MPV_SOURCE to the pinned mpv checkout}"
: "${PREFIX:?set PREFIX to the existing AROS media dependency prefix}"

sdk=${AROS_SDK:-$AROS_BUILD/bin/pc-x86_64-smp/AROS/Developer}
tools_dir=${AROS_TOOLCHAIN_DIR:-$AROS_BUILD/bin/linux-x86_64/tools/crosstools}
tool_prefix=${AROS_TOOLCHAIN_PREFIX:-$tools_dir/x86_64-aros-}
work=${MEDIA_WORK:-$repo/build/media-vaapi}
jobs=${JOBS:-$(nproc)}
ffmpeg_version=8.1.2
ffmpeg_tar=${FFMPEG_TARBALL:-$work/downloads/ffmpeg-$ffmpeg_version.tar.xz}
ffmpeg_src=$work/ffmpeg-$ffmpeg_version
ffmpeg_build=$work/ffmpeg-build
mpv_src=$work/mpv
mpv_build=$work/mpv-build
libva_patch=$AROS_CONTRIB_SOURCE/MultiMedia/libs/ffmpeg/ffmpeg-$ffmpeg_version-aros.diff
libva_archive=$sdk/lib/libva.a

for path in "$sdk/include/va/va_aros.h" "$libva_archive" "$libva_patch" \
            "$PREFIX/lib/libplacebo.a" "$PREFIX/lib/libass.a"; do
  test -s "$path" || { echo "Missing required input: $path" >&2; exit 2; }
done
test "$(git -C "$MPV_SOURCE" rev-parse HEAD)" = \
  "$(awk -F= '$1 == "MPV" { print $2 }' "$repo/aros/BUILD_INPUTS")"

mkdir -p "$work/downloads" "$PREFIX/include/va" "$PREFIX/lib/pkgconfig"
cp "$libva_archive" "$PREFIX/lib/libva.a"
cp "$sdk"/include/va/*.h "$PREFIX/include/va/"
cat >"$PREFIX/lib/pkgconfig/libva.pc" <<EOF
prefix=$PREFIX
includedir=\${prefix}/include
libdir=\${prefix}/lib

Name: libva
Description: AROS gfx.hidd VA-API bridge
Version: 2.22.0
Libs: -L\${libdir} -lva -lsurfacetrack -lpthread
Cflags: -I\${includedir}
EOF

if ! test -s "$ffmpeg_tar"; then
  curl --fail --location --retry 4 --retry-all-errors \
    --connect-timeout 20 --max-time 1800 \
    -o "$ffmpeg_tar" "https://ffmpeg.org/releases/ffmpeg-$ffmpeg_version.tar.xz"
fi
rm -rf "$ffmpeg_src" "$ffmpeg_build" "$mpv_src" "$mpv_build"
mkdir -p "$ffmpeg_src" "$ffmpeg_build"
tar -xJf "$ffmpeg_tar" -C "$ffmpeg_src" --strip-components=1
patch -d "$ffmpeg_src" -p1 <"$libva_patch"
patch -d "$ffmpeg_src" -p1 <"$repo/aros/patches/0002-ffmpeg-aros-native-socket-errors.patch"
patch -d "$ffmpeg_src" -p1 <"$repo/aros/patches/0005-ffmpeg-aros-native-smp-affinity.patch"

export PKG_CONFIG_LIBDIR="$PREFIX/lib/pkgconfig:$sdk/lib/pkgconfig"
export PKG_CONFIG_PATH=
export PKG_CONFIG_SYSROOT_DIR=
(
  cd "$ffmpeg_build"
  "$ffmpeg_src/configure" \
    --prefix="$PREFIX" --enable-cross-compile --arch=x86_64 \
    --target-os=aros --cc="${tool_prefix}gcc --sysroot=$sdk" \
    --ar="${tool_prefix}ar" --ranlib="${tool_prefix}ranlib" \
    --nm="${tool_prefix}nm" --strip="${tool_prefix}strip" \
    --extra-cflags="-I$PREFIX/include -D__BSD_VISIBLE=1 -D_XOPEN_SOURCE=700 -D_GNU_SOURCE -O2" \
    --extra-ldflags="-L$PREFIX/lib" --extra-libs="-lpthread" \
    --enable-static --disable-shared --disable-pic --disable-rpath \
    --disable-x86asm --disable-doc --disable-debug --disable-programs \
    --disable-avdevice --enable-vaapi --disable-vdpau --disable-xlib \
    --disable-sdl2 --disable-libdrm --enable-network --enable-mbedtls \
    --enable-version3 --enable-avfilter --enable-swscale --enable-swresample
)
make -C "$ffmpeg_build" -j"$jobs"
make -C "$ffmpeg_build" install

for pc in "$PREFIX"/lib/pkgconfig/libav*.pc; do
  sed -i 's| -L/Developer/lib| -L${libdir}|g' "$pc"
done
sed -i \
  's| -lmbedtls -lmbedx509 -lmbedcrypto| ${libdir}/libmbedtls.a ${libdir}/libmbedx509.a ${libdir}/libmbedcrypto.a|g' \
  "$PREFIX/lib/pkgconfig/libavformat.pc"

git clone --no-checkout --shared "$MPV_SOURCE" "$mpv_src"
git -C "$mpv_src" checkout --detach \
  "$(awk -F= '$1 == "MPV" { print $2 }' "$repo/aros/BUILD_INPUTS")"
patch -d "$mpv_src" -p1 <"$repo/aros/patches/0003-mpv-aros-native-dispatch-wait.patch"
patch -d "$mpv_src" -p1 <"$repo/aros/patches/0004-mpv-aros-vaapi-copy.patch"
patch -d "$mpv_src" -p1 <"$repo/aros/patches/0006-mpv-aros-ahi-feeder-thread-placement.patch"

cross=$work/aros-x86_64.cross
cat >"$cross" <<EOF
[binaries]
c = ['${tool_prefix}gcc', '--sysroot=$sdk']
cpp = ['${tool_prefix}g++', '--sysroot=$sdk']
ar = '${tool_prefix}ar'
ranlib = '${tool_prefix}ranlib'
nm = '${tool_prefix}nm'
strip = '${tool_prefix}strip'
pkg-config = 'pkg-config'

[built-in options]
default_library = 'static'
b_staticpic = false
c_args = ['-D__BSD_VISIBLE=1', '-D_GNU_SOURCE', '-mcmodel=large', '-fno-pic', '-fno-pie']
cpp_args = ['-D__BSD_VISIBLE=1', '-D_GNU_SOURCE', '-mcmodel=large', '-fno-pic', '-fno-pie']

[properties]
pkg_config_libdir = '$PREFIX/lib/pkgconfig:$sdk/lib/pkgconfig'
needs_exe_wrapper = true

[host_machine]
system = 'aros'
cpu_family = 'x86_64'
cpu = 'x86_64'
endian = 'little'
EOF

meson setup "$mpv_build" "$mpv_src" --cross-file "$cross" \
  --prefix "$PREFIX" --libdir lib --buildtype release \
  -Dcplayer=false -Dlibmpv=true -Dtests=false -Dfuzzers=false \
  -Dplain-gl=enabled -Dgl=enabled -Dvulkan=disabled -Degl=disabled \
  -Djavascript=disabled -Dlua=disabled -Dcplugins=disabled \
  -Dalsa=disabled -Daudiounit=disabled -Dcoreaudio=disabled -Djack=disabled \
  -Dopenal=disabled -Dpipewire=disabled -Dpulse=disabled -Dsdl2-audio=disabled \
  -Doss-audio=disabled -Dsndio=disabled -Dwasapi=disabled \
  -Dx11=disabled -Dwayland=disabled -Ddrm=disabled -Dgbm=disabled \
  -Dvaapi=enabled -Dvaapi-drm=disabled -Dvaapi-wayland=disabled \
  -Dvaapi-x11=disabled -Dvdpau=disabled -Dcuda-hwaccel=disabled \
  -Dmanpage-build=disabled -Dhtml-build=disabled -Dpdf-build=disabled
ninja -C "$mpv_build" -j"$jobs"
ninja -C "$mpv_build" install

grep -q '^#define HAVE_VAAPI_AROS 1' "$ffmpeg_build/config.h"
grep -q "vaapi.*YES" "$mpv_build/meson-logs/meson-log.txt" || true
test -s "$PREFIX/lib/libmpv.a"
echo "AROS VA-API media prefix ready: $PREFIX"
