#!/usr/bin/env bash
set -euo pipefail

repo=$(cd "$(dirname "$0")/.." && pwd)
: "${FLUTTER_ROOT:?set FLUTTER_ROOT to the patched Flutter checkout}"
: "${DART_HOST:?set DART_HOST to a host Dart matching the engine revision}"
: "${AROS_TOOLCHAIN_PREFIX:?set AROS_TOOLCHAIN_PREFIX through the trailing dash}"

engine_out=${ENGINE_OUT:-$FLUTTER_ROOT/engine/src/out/aros_engine_release}
frontend_server=${FRONTEND_SERVER:-$engine_out/frontend_server-045.dart.snapshot}
out=${OUT_DIR:-$repo/build/aros-x86_64}
package_config=$repo/.dart_tool/package_config.json
engine_archive=$engine_out/obj/flutter/shell/platform/embedder/libflutter_engine.a
mkdir -p "$out/assets/assets/fonts"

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
  -O2 -Wall -Wextra -I"$FLUTTER_ROOT/engine/src" \
  -c "$repo/aros/runner/main.cc" -o "$out/runner.o"

# AROS executables are statically linked. Retain only the engine surface used
# by the runner, while preserving Dart and engine static constructors.
"${AROS_TOOLCHAIN_PREFIX}ld" -r --gc-sections \
  -T "$repo/aros/keep-ctors.ld" \
  -u FlutterEngineInitialize -u FlutterEngineRunInitialized \
  -u FlutterEngineSendWindowMetricsEvent -u FlutterEngineSendPointerEvent \
  -u FlutterEngineGetCurrentTime -u FlutterEngineShutdown \
  -o "$out/engine-slice.o" "$engine_archive"

"${AROS_TOOLCHAIN_PREFIX}g++" -mcmodel=large -fno-pic -fno-pie -O2 \
  -o "$out/VyseTV.full" "$out/runner.o" "$out/app.snapshot.o" \
  "$out/engine-slice.o" -lpthread
"${AROS_TOOLCHAIN_PREFIX}strip" --strip-debug \
  -o "$out/VyseTV" "$out/VyseTV.full"

cp "$engine_out/icudtl.dat" "$out/icudtl.dat"
cp "$repo/assets/fonts/go-noto-current-regular.ttf" \
  "$out/assets/assets/fonts/go-noto-current-regular.ttf"
cat >"$out/assets/FontManifest.json" <<'EOF'
[{"family":"Go Noto Current-Regular","fonts":[{"asset":"assets/fonts/go-noto-current-regular.ttf"}]}]
EOF
printf '{}\n' >"$out/assets/AssetManifest.json"

(cd "$out" && sha256sum VyseTV icudtl.dat assets/FontManifest.json \
  assets/assets/fonts/go-noto-current-regular.ttf >SHA256SUMS)
echo "AROS package ready in $out"
