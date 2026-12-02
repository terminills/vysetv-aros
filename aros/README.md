# VyseTV for AROS

This port runs a Flutter AOT interface in a native Intuition window and uses
libmpv for video and AHI for audio. Flutter composes the complete interface and
the libmpv video texture through the AROS EGL/GL stack when available, with a
software fallback. EGL creates its surface from the native Intuition window, so
Gallium selects the driver attached to that display: RadeonSI on AMD, or Zink
over RADV/NVK where configured. VyseTV prints the GL vendor, renderer, version
and hardware/software tier at startup.

## Current release

The x86-64 release candidate is rebuilt from a clean AROS master checkout. It
has been exercised on pc-x86_64-smp with:

- a real Flutter AOT isolate and native Intuition input, resize and presentation;
- H.264/AAC playback through FFmpeg and libmpv;
- audio through `ahi.device`;
- full-scene Flutter EGL composition selected from the native display, with
  decoded video supplied as an external GL texture and CPU-buffered fallback;
- Automatic, OpenGL and Software choices on the Settings page, including the
  name of the renderer that is actually active;
- local files, AROS volume paths and an arbitrary URI passed on the command line;
- M3U playlists and XMLTV guides from URLs or AROS paths, with grouped channels
  and now/next programme data; the legal IPTV-org public list is available on
  first launch and can be replaced from the source editor;
- native `hdhomerun.library` discovery plus HDHomeRun lineup, guide and direct
  tuner playback;
- mouse, keyboard and remote navigation through channel selection and playback;
- borderless fullscreen playback with reversible window geometry, toggled by
  the player button, a double-click, F11/HELP or Escape to leave fullscreen;
- real recent-play cards on Home, persisted to a writable AROS volume;
- both Shell startup and the Workbench message path used by Wanderer and
  `WBRun`.

Software video decode uses FFmpeg's automatic worker count so HD video can use
the DUT's available cores. Settings can select a single worker for diagnosing
an SMP decoder fault. i386 and AArch64 packages are not part of this release
candidate.

## Install

Extract the archive to a writable AROS volume and open `VyseTV` from Wanderer.
The executable, `VyseTV.info`, `icudtl.dat` and the `assets` drawer must remain
together. RC7 also includes `egl.library`; copy it to `SYS:Libs` and reboot
when the installed AROS build predates the live-window retarget fix. This lets
the same Mesa context follow VyseTV between its normal and fullscreen windows.
A media URI may also be supplied from a Shell:

```
Work:Applications/VyseTV/VyseTV "http://server.example/video.m3u8"
```

Use `--live-tv` to open the tuner and IPTV page directly.

The Graphics section in Settings defaults to Automatic. It uses the Mesa
driver attached to the Intuition display when EGL is available and otherwise
falls back to the CPU renderer. OpenGL forces the accelerated path when it is
available; Software forces the compatibility path. `--software-renderer`
provides the same one-launch override from the Shell.

The Video Decoding section defaults to Automatic: it uses the display driver's
VA-API / gfx.hidd decoder when the codec is advertised, then falls back to the
multicore software decoder. Hardware preferred selects the VA-API copy path;
Software disables hardware decode. CPU Threads defaults to Automatic, while
Single core is retained as a diagnostic setting. The status line reports the
decoder actually used by the current video. `--decode-threads=1` supplies the
same diagnostic override from the Shell.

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

Before rebuilding the engine, apply
`aros/patches/dart-sdk/0001-aros-share-dart-socket-base-across-tasks.patch` to
the AROS Dart runtime. Dart sockets are created by isolate tasks and monitored
by the native `dart:io EventHandler` task. The patch selects AROSTCP's documented
shared program descriptor table and routes socket errors to each calling task's
own stdc `errno`; without it, the EventHandler calls the main task's unshared
library base and can freeze an SMP machine.

```
FLUTTER_ROOT=/path/to/flutter \
DART_HOST=/path/to/dart \
ENGINE_OUT=/path/to/flutter/engine/src/out/aros_engine_release \
./aros/make-host-frontend-server.sh
```

First apply and build the versioned native tuner library against that same AROS
master source/build pair:

```
AROS_SOURCE=/path/to/AROS-source \
AROS_BUILD=/path/to/AROS-build \
./aros/build-hdhomerun-library.sh
```

Fullscreen additionally needs
`aros/patches/egl-live-window-retarget.patch` applied to the matching AROS
source. Rebuild `workbench-libs-egl` and place the resulting `egl.library`
beside the VyseTV package before creating the live ISO.

The FFmpeg 8.1.2 source used by `MPV_PREFIX` must include
`aros/patches/0002-ffmpeg-aros-native-socket-errors.patch`. It makes FFmpeg
set nonblocking mode through native `IoctlSocket()`, routes socket errors into
the calling worker task's `errno`, and uses native `WaitSelect()` rather than a
POSIX poll wrapper. The matching mpv source must include
`aros/patches/0003-mpv-aros-native-dispatch-wait.patch`, which advances its
dispatch queue through an Exec task and `Delay()` on AROS. After installing
FFmpeg, keep its generated
`libavformat.pc` pointed at the complete private Mbed TLS 3.6.7 archives; the
smaller SDK compatibility archives do not contain the full HTTPS client:

```
sed -i 's| -L/Developer/lib| -L${libdir}|g' "$MPV_PREFIX/lib/pkgconfig/libavformat.pc"
sed -i 's| -lmbedtls -lmbedx509 -lmbedcrypto| ${libdir}/libmbedtls.a ${libdir}/libmbedx509.a ${libdir}/libmbedcrypto.a|g' "$MPV_PREFIX/lib/pkgconfig/libavformat.pc"
```

Hardware video decode uses the VA-API bridge shipped by current AROS Contrib.
It maps FFmpeg VA surfaces to `gfx.hidd`'s decode interface and keeps a software
fallback when the display driver does not advertise the requested codec. Build
`contrib-libva` in the matching AROS tree, then rebuild FFmpeg and libmpv in the
private media prefix with:

```
AROS_BUILD=/path/to/configured-AROS-build \
AROS_CONTRIB_SOURCE=/path/to/AROS-contrib \
MPV_SOURCE=/path/to/mpv-at-the-pinned-commit \
PREFIX=/path/to/aros-prefix \
./aros/build-media-deps.sh
```

The script enables FFmpeg's AROS VA-API device and mpv's `vaapi-copy` path.
mpv obtains its standalone VA display from the current public screen through
`vaGetDisplayAROSPubScreen()`, so the copy decoder works without DRM, X11, or
Wayland. FFmpeg compute pools receive round-robin native CPU masks at task
creation; AROS passes those masks to the underlying tasks as `NP_Affinity`.
Copy mode leaves decoding in the hardware driver while handing ordinary frames
to VyseTV's OpenGL or software compositor, so it does not depend on Linux DRM
or DMA-BUF. Debug launches report `VA-API/gfx.hidd` only after an actual
hardware frame is returned; opening the device alone is not reported as active
acceleration. Each debug playback logs its requested policy and the actual
codec and hardware or software decoder path selected for that stream.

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
