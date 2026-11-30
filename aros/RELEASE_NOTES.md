# VyseTV for AROS 1.0.4 RC4

RC4 is rebuilt end to end against clean AROS master
`b8f84cd2e01b8e8d2b8f8409ee3514f933828684`.

## Included

- native x86-64 AROS executable with a real Flutter AOT isolate;
- Intuition window, pointer input and resize handling;
- direct EGL/libplacebo video presentation with software fallback;
- automatic RadeonSI/Zink selection through the native display, with explicit
  GL vendor, renderer and acceleration-tier diagnostics;
- Flutter interface composited over native libmpv video;
- FFmpeg H.264/AAC decoding and a native AHI audio path;
- AROS volume paths, local files and command-line media URIs;
- a native Wanderer icon and self-contained application archive;
- a bootable live ISO for evaluation.

## RC4 additions

- adds M3U/M3U8 sources, XMLTV now/next guide data and grouped browsing;
- includes a dated legal IPTV-org public-playlist snapshot as the first-launch
  source, avoiding a multi-megabyte catalogue download before the UI opens;
- adds native HDHomeRun discovery, lineup and direct tuner playback;
- makes channel selection and playback usable end to end with a mouse while
  retaining keyboard and remote control;
- labels the player with the channel name and replaces placeholder Home cards
  with persisted recent plays;
- routes URL playback through native FFmpeg networking and AHI audio;
- starts AROSTCP in the evaluation ISO so Internet and tuner streams work;
- retains the debug console only behind `--debug` or `-d`.

## Clean-master corrections

- relinks the application and every dependency against the matching clean
  master SDK;
- validates both Shell startup and the Workbench startup message used by
  Wanderer and `WBRun`;
- carries the previously local Abseil AROS task and synchronization work as a
  versioned patch;
- generates the Flutter frontend-server snapshot with the matching host Dart,
  preventing snapshot-version mismatches during reproducible builds.
- keeps the diagnostic console and engine logging off during normal launches;
  pass `--debug` or `-d` when a diagnostic console is needed.

## Current boundaries

- x86-64 only in RC4;
- the compatibility decoder is pinned to one video thread until the native
  Exec-task FFmpeg worker backend is complete;
- physical RADV/NVK selection, hardware video decoding and AHI audio output
  still need device qualification;
- the full upstream service catalogue is being connected to the AROS shell in
  stages.

The archive is the normal install. Extract it to a writable AROS volume and
open `VyseTV` in Wanderer. The ISO is an evaluation image.
