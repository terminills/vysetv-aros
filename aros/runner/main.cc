#include <cybergraphx/cybergraphics.h>
#include <exec/libraries.h>
#include <exec/types.h>
#include <intuition/intuition.h>
#include <proto/cybergraphics.h>
#include <proto/dos.h>
#include <proto/exec.h>
#include <proto/intuition.h>

#include <algorithm>
#include <atomic>
#include <cstdint>
#include <cstdio>

#include "flutter/shell/platform/embedder/embedder.h"

extern "C" const uint8_t kDartSnapshotData[] asm("_kDartSnapshotData");
extern "C" const uint8_t kDartSnapshotText[] asm("_kDartSnapshotText");

struct IntuitionBase* IntuitionBase = nullptr;
struct Library* CyberGfxBase = nullptr;

namespace {

FlutterEngine g_engine = nullptr;
struct Window* g_window = nullptr;
std::atomic_uint g_frames = 0;
int64_t g_mouse_buttons = 0;
bool g_pointer_added = false;

// Keep the AROS constructor range non-empty. The module loader expects a
// bounded __CTORS_LIST__/__CTORS_END__ pair in a GC-minimized final link.
__attribute__((constructor)) void ArosFlutterConstructorMarker() {}

uint32_t InnerWidth() {
  return static_cast<uint32_t>(g_window->Width - g_window->BorderLeft -
                               g_window->BorderRight);
}

uint32_t InnerHeight() {
  return static_cast<uint32_t>(g_window->Height - g_window->BorderTop -
                               g_window->BorderBottom);
}

bool Present(void*, const void* allocation, size_t row_bytes, size_t height) {
  if (g_window == nullptr) {
    return false;
  }

  const auto source_width = static_cast<uint32_t>(row_bytes / 4);
  const auto copy_width = std::min(source_width, InnerWidth());
  const auto copy_height =
      std::min(static_cast<uint32_t>(height), InnerHeight());
  WritePixelArray(const_cast<void*>(allocation), 0, 0,
                  static_cast<UWORD>(row_bytes), g_window->RPort,
                  g_window->BorderLeft, g_window->BorderTop,
                  static_cast<UWORD>(copy_width),
                  static_cast<UWORD>(copy_height), RECTFMT_BGRA32);
  g_frames.fetch_add(1, std::memory_order_relaxed);
  return true;
}

void Log(const char* tag, const char* message, void*) {
  std::printf("[%s] %s\n", tag != nullptr ? tag : "VyseTV",
              message != nullptr ? message : "");
}

void RootIsolate(void*) {
  std::puts("VyseTV: Flutter root isolate created");
}

void SendMetrics() {
  FlutterWindowMetricsEvent metrics = {};
  metrics.struct_size = sizeof(metrics);
  metrics.width = InnerWidth();
  metrics.height = InnerHeight();
  metrics.pixel_ratio = 1.0;
  const auto result = FlutterEngineSendWindowMetricsEvent(g_engine, &metrics);
  if (result != kSuccess) {
    std::printf("VyseTV: window metrics failed: %d\n", result);
  }
}

void SendPointer(FlutterPointerPhase phase,
                 WORD window_x,
                 WORD window_y) {
  const double x = std::clamp<double>(window_x - g_window->BorderLeft, 0,
                                      static_cast<double>(InnerWidth() - 1));
  const double y = std::clamp<double>(window_y - g_window->BorderTop, 0,
                                      static_cast<double>(InnerHeight() - 1));

  FlutterPointerEvent events[2] = {};
  size_t count = 0;
  if (!g_pointer_added) {
    auto& add = events[count++];
    add.struct_size = sizeof(add);
    add.phase = kAdd;
    add.timestamp = FlutterEngineGetCurrentTime() / 1000u;
    add.x = x;
    add.y = y;
    add.device_kind = kFlutterPointerDeviceKindMouse;
    g_pointer_added = true;
  }

  auto& event = events[count++];
  event.struct_size = sizeof(event);
  event.phase = phase;
  event.timestamp = FlutterEngineGetCurrentTime() / 1000u;
  event.x = x;
  event.y = y;
  event.device_kind = kFlutterPointerDeviceKindMouse;
  event.buttons = g_mouse_buttons;
  const auto result = FlutterEngineSendPointerEvent(g_engine, events, count);
  if (result != kSuccess) {
    std::printf("VyseTV: pointer event failed: %d\n", result);
  }
}

bool HandleMessages() {
  bool keep_running = true;
  struct IntuiMessage* message;
  while ((message = reinterpret_cast<struct IntuiMessage*>(
              GetMsg(g_window->UserPort))) != nullptr) {
    const ULONG message_class = message->Class;
    const UWORD code = message->Code;
    const WORD mouse_x = message->MouseX;
    const WORD mouse_y = message->MouseY;
    ReplyMsg(&message->ExecMessage);

    switch (message_class) {
      case IDCMP_CLOSEWINDOW:
        keep_running = false;
        break;
      case IDCMP_NEWSIZE:
        SendMetrics();
        break;
      case IDCMP_MOUSEMOVE:
        SendPointer(g_mouse_buttons != 0 ? kMove : kHover, mouse_x, mouse_y);
        break;
      case IDCMP_MOUSEBUTTONS:
        if (code == SELECTDOWN) {
          g_mouse_buttons |= kFlutterPointerButtonMousePrimary;
          SendPointer(kDown, mouse_x, mouse_y);
        } else if (code == SELECTUP) {
          g_mouse_buttons &= ~kFlutterPointerButtonMousePrimary;
          SendPointer(kUp, mouse_x, mouse_y);
        } else if (code == MENUDOWN) {
          g_mouse_buttons |= kFlutterPointerButtonMouseSecondary;
          SendPointer(kDown, mouse_x, mouse_y);
        } else if (code == MENUUP) {
          g_mouse_buttons &= ~kFlutterPointerButtonMouseSecondary;
          SendPointer(kUp, mouse_x, mouse_y);
        }
        break;
    }
  }
  return keep_running;
}

}  // namespace

int main() {
  IntuitionBase = reinterpret_cast<struct IntuitionBase*>(
      OpenLibrary("intuition.library", 36));
  CyberGfxBase = OpenLibrary("cybergraphics.library", 41);
  if (IntuitionBase == nullptr || CyberGfxBase == nullptr) {
    std::puts("VyseTV: Intuition or CyberGraphX is unavailable");
    return 10;
  }

  g_window = OpenWindowTags(
      nullptr, WA_Title, reinterpret_cast<IPTR>("VyseTV"), WA_Left, 48,
      WA_Top, 48, WA_InnerWidth, 640, WA_InnerHeight, 360, WA_MinWidth, 420,
      WA_MinHeight, 260, WA_MaxWidth, ~0u, WA_MaxHeight, ~0u, WA_CloseGadget,
      TRUE, WA_DragBar, TRUE, WA_DepthGadget, TRUE, WA_SizeGadget, TRUE,
      WA_Activate, TRUE, WA_SimpleRefresh, TRUE, WA_NoCareRefresh, TRUE,
      WA_ReportMouse, TRUE, WA_IDCMP,
      IDCMP_CLOSEWINDOW | IDCMP_NEWSIZE | IDCMP_MOUSEMOVE |
          IDCMP_MOUSEBUTTONS,
      TAG_DONE);
  if (g_window == nullptr) {
    std::puts("VyseTV: unable to open the native window");
    CloseLibrary(CyberGfxBase);
    CloseLibrary(reinterpret_cast<struct Library*>(IntuitionBase));
    return 11;
  }

  FlutterRendererConfig renderer = {};
  renderer.type = kSoftware;
  renderer.software.struct_size = sizeof(renderer.software);
  renderer.software.surface_present_callback = Present;

  FlutterProjectArgs project = {};
  project.struct_size = sizeof(project);
  project.assets_path = "PROGDIR:assets";
  project.icu_data_path = "PROGDIR:icudtl.dat";
  project.vm_snapshot_data = kDartSnapshotData;
  project.vm_snapshot_instructions = kDartSnapshotText;
  project.isolate_snapshot_data = kDartSnapshotData;
  project.isolate_snapshot_instructions = kDartSnapshotText;
  project.root_isolate_create_callback = RootIsolate;
  project.log_message_callback = Log;
  project.log_tag = "VyseTV";

  auto result = FlutterEngineInitialize(FLUTTER_ENGINE_VERSION, &renderer,
                                        &project, nullptr, &g_engine);
  if (result == kSuccess) {
    result = FlutterEngineRunInitialized(g_engine);
  }
  if (result != kSuccess) {
    std::printf("VyseTV: Flutter startup failed: %d\n", result);
    if (g_engine != nullptr) {
      FlutterEngineShutdown(g_engine);
    }
    CloseWindow(g_window);
    CloseLibrary(CyberGfxBase);
    CloseLibrary(reinterpret_cast<struct Library*>(IntuitionBase));
    return 20;
  }

  SendMetrics();
  const ULONG window_signal = 1UL << g_window->UserPort->mp_SigBit;
  bool keep_running = true;
  while (keep_running) {
    const ULONG signals = Wait(window_signal | SIGBREAKF_CTRL_C);
    if ((signals & SIGBREAKF_CTRL_C) != 0) {
      break;
    }
    if ((signals & window_signal) != 0) {
      keep_running = HandleMessages();
    }
  }

  result = FlutterEngineShutdown(g_engine);
  std::printf("VyseTV: shutdown=%d frames=%lu\n", result,
              static_cast<unsigned long>(
                  g_frames.load(std::memory_order_relaxed)));
  g_engine = nullptr;
  CloseWindow(g_window);
  g_window = nullptr;
  CloseLibrary(CyberGfxBase);
  CloseLibrary(reinterpret_cast<struct Library*>(IntuitionBase));
  return result == kSuccess &&
                 g_frames.load(std::memory_order_relaxed) != 0
             ? 0
             : 21;
}
