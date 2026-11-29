# VyseTV for AROS 1.0.4 RC1

This is the first public AROS release candidate of VyseTV.

## Included

- native x86-64 AROS executable with a real Flutter AOT isolate;
- Intuition window, pointer input and resize handling;
- direct EGL/libplacebo video presentation with software fallback;
- automatic RadeonSI/Zink selection through the native display, with explicit
  GL vendor, renderer and acceleration-tier diagnostics;
- Flutter interface composited over native libmpv video;
- FFmpeg H.264/AAC decoding and AHI audio output;
- AROS volume paths, local files and command-line media URIs;
- a native Wanderer icon and self-contained application archive;
- a bootable live ISO for evaluation.

## Current boundaries

- x86-64 only in RC1;
- the compatibility decoder is pinned to one video thread until the native
  Exec-task FFmpeg worker backend is complete;
- physical RADV/NVK selection and hardware video decoding still need device
  qualification;
- the full upstream service catalogue is being connected to the AROS shell in
  stages.

The archive is the normal install. Extract it to a writable AROS volume and
open `VyseTV` in Wanderer. The ISO is an evaluation image.
