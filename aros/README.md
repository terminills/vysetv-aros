# VyseTV for AROS

This port runs a Flutter AOT interface in a native Intuition window and uses
libmpv for video and AHI for audio. Video is presented through the AROS EGL/GL
stack when available, with a software fallback. EGL creates its surface from
the native Intuition window, so Gallium selects the driver attached to that
display: RadeonSI on AMD, or Zink over RADV/NVK where configured. VyseTV prints
the GL vendor, renderer, version and hardware/software tier at startup. The
Flutter surface is blended over the video without copying every decoded frame
back to the CPU.

## Current release

The x86-64 release candidate is rebuilt from a clean AROS master checkout. It
has been exercised on pc-x86_64-smp with:

- a real Flutter AOT isolate and native Intuition input, resize and presentation;
- H.264/AAC playback through FFmpeg and libmpv;
- audio through `ahi.device`;
- hardware EGL/libplacebo presentation selected from the native display,
  falling back through software GL and then CPU-buffered rendering;
- local files, AROS volume paths and an arbitrary URI passed on the command line;
- both Shell startup and the Workbench message path used by Wanderer and
  `WBRun`.

The current compatibility decoder is intentionally limited to one video decode
thread. This avoids corruption in the POSIX-compatible FFmpeg worker path while
the native Exec-task worker backend is completed. i386 and AArch64 packages are
not part of this release candidate.

## Install

Extract the archive to a writable AROS volume and open `VyseTV` from Wanderer.
The executable, `VyseTV.info`, `icudtl.dat` and the `assets` drawer must remain
together. A media URI may also be supplied from a Shell:

```
Work:Applications/VyseTV/VyseTV "http://server.example/video.m3u8"
```

Normal launches do not open a console or emit engine logs. Add `--debug` (or
`-d`) to open the VyseTV debug console and enable Flutter, graphics and libmpv
diagnostics:

```
Work:Applications/VyseTV/VyseTV --debug
```

## Build

`build-aros.sh` expects the AROS-patched Flutter engine, matching host Dart SDK,
AROS cross toolchain, AROS SDK and the AROS libmpv dependency prefix. After the
engine creates `frontend_server.jit.dill`, create a frontend snapshot with the
same host Dart that will run the application build:

```
FLUTTER_ROOT=/path/to/flutter \
DART_HOST=/path/to/dart \
ENGINE_OUT=/path/to/flutter/engine/src/out/aros_engine_release \
./aros/make-host-frontend-server.sh
```

Then build VyseTV:

```
FLUTTER_ROOT=/path/to/flutter \
DART_HOST=/path/to/dart \
AROS_TOOLCHAIN_PREFIX=/path/to/x86_64-aros- \
AROS_SDK=/path/to/AROS/Developer \
MPV_PREFIX=/path/to/aros-prefix \
./aros/build-aros.sh
```

The output is written to `build/aros-x86_64` unless `OUT_DIR` is set.
`package-release.sh` creates the normal application archive. `make-live-iso.sh`
adds that package to a bootable AROS ISO built from the same SDK revision.
