#!/usr/bin/env bash
set -euo pipefail

: "${FLUTTER_ROOT:?set FLUTTER_ROOT to the patched Flutter checkout}"
: "${DART_HOST:?set DART_HOST to the host Dart used by build-aros.sh}"

engine_root=$FLUTTER_ROOT/engine/src
engine_out=${ENGINE_OUT:-$engine_root/out/aros_engine_release}
dart_root=$engine_root/flutter/third_party/dart
package_config=$dart_root/.dart_tool/package_config.json
frontend_dill=$engine_out/obj/flutter/third_party/dart/utils/kernel-service/frontend_server.jit.dill
output=$engine_out/frontend_server-host.dart.snapshot

test -f "$package_config"
test -f "$frontend_dill"
test -f "$engine_out/vm_platform.dill"

"$DART_HOST" --deterministic \
  --packages="$package_config" \
  --snapshot-kind=app-jit \
  --snapshot="$output" \
  --coverage=false \
  --ignore-unrecognized-flags \
  --dfe="$dart_root/utils/kernel-service/NEVER_LOADED" \
  "$frontend_dill" --train \
  --sdk-root="$engine_out/" \
  --platform="$engine_out/vm_platform.dill" \
  "$dart_root/pkg/frontend_server/bin/frontend_server_starter.dart"

sha256sum "$output"
