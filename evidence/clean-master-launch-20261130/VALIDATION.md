# Clean-master launch validation

VyseTV was rebuilt from empty output directories against AROS master
`b8f84cd2e01b8e8d2b8f8409ee3514f933828684`, with all pinned AROS submodules
initialized.

The release binary was linked from freshly rebuilt Flutter, FFmpeg, libmpv,
libplacebo, Mbed TLS, HarfBuzz, FriBidi and libass outputs. The Flutter Abseil
AROS task and synchronization delta is carried by the versioned patch under
`aros/patches/flutter-engine`.

Validation used a fresh pc-x86_64-smp ISO from the same source and SDK.

- `wanderer-wbrun-pass.png`: `WBRun SYS:Applications/VyseTV/VyseTV`, exercising
  the Workbench startup message used by a Wanderer double-click. The Flutter
  isolate and Intuition window are running; the prior `Exec_43_RemHead` crash
  does not occur.
- `cli-pass.png`: direct Shell launch from `S:User-Startup`. The same binary
  opens its Flutter and Intuition window on Mesa 26.2.7.
- `normal-no-debug-console.png`: the release runner launched through `WBRun`
  with no flags. VyseTV is the only application window and no diagnostic CON
  window is opened.
- `explicit-debug-console.png`: the same runner launched with `--debug`. A
  titled `VyseTV Debug` CON window receives Flutter, Mesa and libmpv diagnostics.

Both VMs were stopped through their private QMP sockets after capture.
