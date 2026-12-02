#!/usr/bin/env bash
set -euo pipefail

repo=$(cd "$(dirname "$0")/.." && pwd)
: "${FLUTTER_ROOT:?set FLUTTER_ROOT to the patched Flutter checkout}"
: "${DART_HOST:?set DART_HOST to a host Dart matching the engine revision}"
: "${AROS_TOOLCHAIN_PREFIX:?set AROS_TOOLCHAIN_PREFIX through the trailing dash}"
: "${AROS_SDK:?set AROS_SDK to the target Developer directory}"
: "${MPV_PREFIX:?set MPV_PREFIX to the AROS libmpv dependency prefix}"

engine_out=${ENGINE_OUT:-$FLUTTER_ROOT/engine/src/out/aros_engine_clean_master}
frontend_server=${FRONTEND_SERVER:-$engine_out/frontend_server-host.dart.snapshot}
out=${OUT_DIR:-$repo/build/aros-x86_64}
package_config=$repo/.dart_tool/package_config.json
engine_archive=$engine_out/obj/flutter/shell/platform/embedder/libflutter_engine.a
if ! "${AROS_TOOLCHAIN_PREFIX}nm" -S "$engine_archive" 2>/dev/null | \
    awk '/DartArosSocketErrorHook/ { found = 1 } END { exit !found }'; then
  echo "Flutter engine lacks the AROS per-task bsdsocket sharing fix: $engine_archive" >&2
  echo "Rebuild the patched clean-master engine before packaging VyseTV." >&2
  exit 2
fi
export PKG_CONFIG_LIBDIR="$MPV_PREFIX/lib/pkgconfig:$AROS_SDK/lib/pkgconfig"
mpv_cflags=$(pkg-config --static --cflags mpv)
mpv_libs=$(pkg-config --static --libs mpv)
mpv_partial_libs=$(printf '%s\n' "$mpv_libs" | \
  sed -e 's/ -lstdc++ / /g' -e 's/ -lpthread/ /g')
mkdir -p "$out/assets/assets/fonts" "$out/assets/fonts"

# Apps shown inside the media center need the SDK of the shared browser
# engine (cef.library): CEF_SDK=<its directory with include/ and CEF/>.
# Without it the package is built without them and apps open in windows.
cef_cflags=
if [[ -n ${CEF_SDK:-} ]]; then
  cef_cflags="-DVYSE_WITH_CEF -DCEF_API_VERSION=15600 -I$CEF_SDK/include -I$CEF_SDK/CEF"
  # The engine's headers include one file of the browser's own sources
  # (net/base/net_error_list.h); an SDK without it needs that tree as well.
  if [[ -n ${CEF_CHROMIUM_SRC:-} ]]; then
    cef_cflags="$cef_cflags -I$CEF_CHROMIUM_SRC"
  fi
fi

if [[ ! -f $package_config ]]; then
  echo "Run flutter pub get in $repo first." >&2
  exit 2
fi

"$DART_HOST" "$frontend_server" \
  --sdk-root "$engine_out/flutter_patched_sdk" \
  --target=flutter --target-os=aros --aot --tfa \
  --packages="$package_config" \
  --output-dill="$out/app.dill" "$repo/lib/main_aros.dart"

"$engine_out/clang_x64/gen_snapshot" --snapshot_kind=app-aot-assembly \
  --assembly="$out/app.S" "$out/app.dill"
"${AROS_TOOLCHAIN_PREFIX}gcc" -mcmodel=large -fno-pic -fno-pie \
  -c "$out/app.S" -o "$out/app.snapshot.o"

"${AROS_TOOLCHAIN_PREFIX}g++" -std=c++20 -mcmodel=large -fno-pic -fno-pie \
  -O2 -Wall -Wextra -fpermissive -I"$FLUTTER_ROOT/engine/src" \
  -I"$AROS_SDK/include" \
  $mpv_cflags $cef_cflags \
  -c "$repo/aros/runner/main.cc" -o "$out/runner.o"

# AROS executables are statically linked. Retain only the engine surface used
# by the runner, while preserving Dart and engine static constructors.
"${AROS_TOOLCHAIN_PREFIX}ld" -r --gc-sections \
  -T "$repo/aros/keep-ctors.ld" \
  -u FlutterEngineInitialize -u FlutterEngineRunInitialized \
  -u FlutterEngineSendWindowMetricsEvent -u FlutterEngineSendPointerEvent \
  -u FlutterEngineSendPlatformMessage -u FlutterEngineSendKeyEvent \
  -u FlutterEnginePostRenderThreadTask \
  -u FlutterEngineScheduleFrame \
  -u FlutterEngineSendPlatformMessageResponse \
  -u FlutterEngineRegisterExternalTexture \
  -u FlutterEngineUnregisterExternalTexture \
  -u FlutterEngineMarkExternalTextureFrameAvailable \
  -u FlutterEngineGetCurrentTime -u FlutterEngineRunTask \
  -u FlutterEngineShutdown \
  -o "$out/engine-slice.o" "$engine_archive"

# Flutter and libass both carry HarfBuzz and FreeType. Fold the native player
# into its own object, localize that dependency graph, and remove its COMDAT
# groups so the final AROS link keeps both implementations isolated.
"${AROS_TOOLCHAIN_PREFIX}ld" -r --gc-sections -u main \
  -u __aros_libreq_BZ2Base.2 -L"$MPV_PREFIX/lib" -L"$AROS_SDK/lib" \
  -o "$out/native-player.o" "$out/runner.o" \
  --start-group $mpv_partial_libs --end-group
{
  echo main
  "${AROS_TOOLCHAIN_PREFIX}nm" -g --defined-only "$out/native-player.o" |
    awk '{print $3}' | grep -E 'Base$|^__aros_(libreq|getbase)'
} | sort -u >"$out/native-player-globals.txt"
"${AROS_TOOLCHAIN_PREFIX}objcopy" \
  --keep-global-symbols="$out/native-player-globals.txt" \
  --remove-section=.group "$out/native-player.o" \
  "$out/native-player-local.o"

"${AROS_TOOLCHAIN_PREFIX}g++" -mcmodel=large -fno-pic -fno-pie -O2 \
  -o "$out/VyseTV.full" "$out/native-player-local.o" \
  "$out/app.snapshot.o" "$out/engine-slice.o" \
  -L"$AROS_SDK/lib" -lEGL -lGL -lintuition -lcybergraphics \
  -lnet -lstdc++ -lpthread
"${AROS_TOOLCHAIN_PREFIX}strip" --strip-debug \
  -o "$out/VyseTV" "$out/VyseTV.full"

cp "$engine_out/icudtl.dat" "$out/icudtl.dat"
cp "$repo/assets/fonts/go-noto-current-regular.ttf" \
  "$out/assets/assets/fonts/go-noto-current-regular.ttf"
# Every icon in the UI is a glyph of this font.
cp "$FLUTTER_ROOT/bin/cache/artifacts/material_fonts/MaterialIcons-Regular.otf" \
  "$out/assets/fonts/MaterialIcons-Regular.otf"
# The apps the package comes with; more are added by dropping a file into
# ENVARC:VyseTV/Providers.
mkdir -p "$out/Providers"
cp "$repo"/aros/providers/* "$out/Providers/"
if [[ -n ${DEMO_MEDIA:-} ]]; then
  cp "$DEMO_MEDIA" "$out/demo.mp4"
fi
cp "$repo/aros/MediaCenter-Startup" "$out/MediaCenter-Startup"
cp "$repo/aros/VyseTV.info" "$out/VyseTV.info"
hdhomerun_library=$AROS_SDK/../Libs/hdhomerun.library
if [[ ! -f $hdhomerun_library ]]; then
  echo "Missing $hdhomerun_library" >&2
  echo "Build the native AROS HDHomeRun library with aros/build-hdhomerun-library.sh first." >&2
  exit 2
fi
cp "$hdhomerun_library" "$out/hdhomerun.library"
cat >"$out/assets/FontManifest.json" <<'EOF'
[{"family":"Go Noto Current-Regular","fonts":[{"asset":"assets/fonts/go-noto-current-regular.ttf"}]},
 {"family":"MaterialIcons","fonts":[{"asset":"fonts/MaterialIcons-Regular.otf"}]}]
EOF
printf '{}\n' >"$out/assets/AssetManifest.json"

(cd "$out" && sha256sum VyseTV VyseTV.info icudtl.dat hdhomerun.library assets/FontManifest.json \
  assets/assets/fonts/go-noto-current-regular.ttf \
  assets/fonts/MaterialIcons-Regular.otf >SHA256SUMS)
echo "AROS package ready in $out"
