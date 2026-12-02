#include <cybergraphx/cybergraphics.h>
#include <aros/asmcall.h>
#include <bsdsocket/socketbasetags.h>
#include <devices/timer.h>
#include <aros/debug.h>
#include <devices/ahi.h>
#include <devices/rawkeycodes.h>
#include <exec/io.h>
#include <exec/libraries.h>
#include <exec/memory.h>
#include <exec/ports.h>
#include <exec/semaphores.h>
#include <exec/tasks.h>
#include <exec/types.h>
#include <intuition/intuition.h>
#include <libraries/bsdsocket.h>
#include <proto/cybergraphics.h>
#define SocketBase VyseSocketBase
#include <proto/bsdsocket.h>
#undef SocketBase
#include <proto/dos.h>
#include <dos/dostags.h>
#include <proto/exec.h>
// The current port header is generated as a relative-base library, but an
// application linking the public SDK has no relative-base offset provider.
// Discovery is owned by this task, so use the explicitly opened base here.
#define __HDHOMERUN_NOLIBBASE__
#include <proto/hdhomerun.h>
#include <proto/intuition.h>
#include <utility/hooks.h>

#define __INLINE_EGL_STACKCALL__
#define __INLINE_GL_STACKCALL__
#include <proto/egl.h>
#include <proto/gl.h>

#include <EGL/egl.h>
#include <GL/gl.h>

#include <mpv/client.h>
#include <mpv/render.h>
#include <mpv/render_gl.h>
#include <mpv/stream_cb.h>

extern "C" {
#include <libavcodec/avcodec.h>
#include <libavformat/avformat.h>
#include <libavformat/avio.h>
#include <libavutil/cpu.h>
#include <libavutil/error.h>
#include <libavutil/hwcontext.h>
#include <libavutil/log.h>
#include <libavutil/pixdesc.h>
#include <libswscale/swscale.h>
#include <libswresample/swresample.h>
}

#include <algorithm>
#include <atomic>
#include <sched.h>
#include <pthread.h>
#include <cctype>
#include <cstdarg>
#include <cstdint>
#include <cstdlib>
#include <cstdio>
#include <cstring>
#include <iterator>
#include <string>
#include <vector>

#include <arpa/inet.h>
#include <netdb.h>
#include <netinet/in.h>
#include <sys/socket.h>

#include "flutter/shell/platform/embedder/embedder.h"

extern "C" const uint8_t kDartSnapshotData[] asm("_kDartSnapshotData");
extern "C" const uint8_t kDartSnapshotText[] asm("_kDartSnapshotText");
// FFmpeg's AROS network objects reference this base directly.  Keep the
// library open for the runner lifetime so libavformat reaches the native
// bsdsocket.library vectors rather than depending on a POSIX socket shim.
extern "C" struct Library* SocketBase;

// FFmpeg's portable network layer normally reads C errno.  The shared AROS
// socket base delivers each result through FfmpegSocketErrorHook on the
// calling worker, so read that worker's errno here.  Querying Errno() on the
// shared base instead reads base-wide stale state and turns EINPROGRESS into
// success, causing FFmpeg to close a live nonblocking connect immediately.
extern "C" int aros_ffmpeg_socket_errno() {
  return SocketBase != nullptr ? errno : ENETDOWN;
}

struct IntuitionBase* IntuitionBase = nullptr;
struct Library* CyberGfxBase = nullptr;
struct Library* EGLBase = nullptr;
struct Library* GLBase = nullptr;
struct Library* HDHomeRunBase = nullptr;
struct Library* VyseSocketBase = nullptr;
extern "C" struct Library* FreeType2Base;
// The native-player partial link keeps the compression call stubs but can
// discard their normal LIBS autoinit records.  Keep the bases alive explicitly
// just as we do for FreeType; FFmpeg's HTTP content decoder calls z1.library.
extern "C" struct Library* Z1Base;
extern "C" struct Library* BZ2Base;

#ifdef VYSE_WITH_CEF
#include <devices/inputevent.h>
#include <libraries/cef_client.h>
#include <libraries/cef.h>
#include <libraries/cef_host.h>
#include <proto/keymap.h>
#include "include/capi/cef_browser_capi.h"
#include "include/capi/cef_client_capi.h"
#include "include/capi/cef_life_span_handler_capi.h"
#include "include/capi/cef_render_handler_capi.h"
#include "include/capi/cef_request_context_capi.h"
#include "include/capi/cef_task_capi.h"
struct Library* CEFBase = nullptr;
#endif

namespace {

void DebugPrintf(const char* format, ...);
void StatusPrintf(const char* format, ...);

// libmpv and FFmpeg create native Exec tasks for demuxing and decoding.  AROS
// normally binds a bsdsocket.library base to the task which opened it, but the
// descriptor table belongs to the whole player.  Shared-base mode is the
// stack's native contract for that model; the hook keeps errno attached to
// whichever worker made the call.
AROS_UFH3(ULONG,
          FfmpegSocketErrorHook,
          AROS_UFHA(struct Hook*, hook, A0),
          AROS_UFHA(APTR, object, A2),
          AROS_UFHA(struct ErrorHookMsg*, message, A1)) {
  AROS_USERFUNC_INIT
  (void)hook;
  (void)object;
  if (message != nullptr && message->ehm_Action == EHMA_Set_errno) {
    errno = message->ehm_Code;
  }
  return 0;
  AROS_USERFUNC_EXIT
}

struct Hook g_ffmpeg_socket_error_hook = {
    {nullptr, nullptr},
    reinterpret_cast<APTR>(FfmpegSocketErrorHook),
    nullptr,
    nullptr,
};

// The native-player partial link deliberately folds and localizes libmpv's
// dependency graph.  That link also consumes freetype2_autoinit.o, while
// --gc-sections removes its AROS LIBS symbol-set record.  Keep the library
// open explicitly for every libass worker that calls the retained FreeType
// stubs.  Unlike bsdsocket.library, this base is shared by the process and
// does not need to be reopened for each worker task.
class FreeTypeLibraryScope {
 public:
  bool Initialize() {
    if (FreeType2Base != nullptr) {
      return true;
    }
    FreeType2Base = OpenLibrary("freetype2.library", 7);
    if (FreeType2Base == nullptr) {
      DebugPrintf("VyseTV: OpenLibrary(freetype2.library) failed, IoErr=%ld\n",
                  static_cast<long>(IoErr()));
      return false;
    }
    return true;
  }

  ~FreeTypeLibraryScope() {
    if (FreeType2Base != nullptr) {
      CloseLibrary(FreeType2Base);
      FreeType2Base = nullptr;
    }
  }
};

class CompressionLibraryScope {
 public:
  bool Initialize() {
    if (Z1Base == nullptr) {
      Z1Base = OpenLibrary("z1.library", 1);
      opened_z1_ = Z1Base != nullptr;
    }
    if (BZ2Base == nullptr) {
      BZ2Base = OpenLibrary("bz2.library", 2);
      opened_bz2_ = BZ2Base != nullptr;
    }
    if (Z1Base == nullptr) {
      DebugPrintf("VyseTV: OpenLibrary(z1.library) failed, IoErr=%ld\n",
                  static_cast<long>(IoErr()));
      return false;
    }
    // bzip2 is optional for normal HTTP/HTTPS and MPEG playback.  Keep the
    // player usable when an older distribution omits it, while reporting the
    // missing optional codec in debug mode.
    if (BZ2Base == nullptr) {
      DebugPrintf("VyseTV: optional bz2.library is unavailable\n");
    }
    return true;
  }

  ~CompressionLibraryScope() {
    if (opened_bz2_ && BZ2Base != nullptr) {
      CloseLibrary(BZ2Base);
      BZ2Base = nullptr;
    }
    if (opened_z1_ && Z1Base != nullptr) {
      CloseLibrary(Z1Base);
      Z1Base = nullptr;
    }
  }

 private:
  bool opened_z1_ = false;
  bool opened_bz2_ = false;
};

class FfmpegNetworkScope {
 public:
  bool Initialize() {
    if (SocketBase != nullptr) {
      return true;
    }
    SocketBase = OpenLibrary("bsdsocket.library", 4);
    if (SocketBase == nullptr) {
      // Some LiveCD network stacks expose the native socket library before
      // its version metadata has been finalised.  The calls used by FFmpeg
      // are part of the baseline interface, so accept that resident instead
      // of rejecting all live playback at the version gate.
      SocketBase = OpenLibrary("bsdsocket.library", 0);
    }
    opened_ = SocketBase != nullptr;
    if (opened_) {
      struct TagItem tags[] = {
          {SBTM_SETVAL(SBTC_ERROR_HOOK),
           reinterpret_cast<IPTR>(&g_ffmpeg_socket_error_hook)},
          {SBTM_SETVAL(SBTC_CAN_SHARE_LIBRARY_BASES), TRUE},
          {TAG_DONE, 0},
      };
      if (__SocketBaseTagList_WB(SocketBase, tags) != 0) {
        DebugPrintf("VyseTV: could not enable shared FFmpeg socket base\n");
        CloseLibrary(SocketBase);
        SocketBase = nullptr;
        opened_ = false;
      }
    } else {
      DebugPrintf("VyseTV: OpenLibrary(bsdsocket.library) failed, IoErr=%ld\n",
                  static_cast<long>(IoErr()));
    }
    return opened_;
  }

  ~FfmpegNetworkScope() {
    if (opened_ && SocketBase != nullptr) {
      CloseLibrary(SocketBase);
      SocketBase = nullptr;
    }
  }

 private:
  bool opened_ = false;
};

FfmpegNetworkScope g_ffmpeg_network_scope;
CompressionLibraryScope g_compression_library_scope;

FlutterEngine g_engine = nullptr;
struct Window* g_window = nullptr;
std::atomic_uint g_frames = 0;
int64_t g_mouse_buttons = 0;
bool g_pointer_added = false;
struct SignalSemaphore g_surface_lock;
uint8_t* g_ui_pixels = nullptr;
uint8_t* g_ui_argb_pixels = nullptr;
size_t g_ui_capacity = 0;
size_t g_ui_argb_capacity = 0;
size_t g_ui_stride = 0;
uint32_t g_ui_width = 0;
uint32_t g_ui_height = 0;
uint8_t* g_video_pixels = nullptr;
uint8_t* g_composed_pixels = nullptr;
size_t g_video_capacity = 0;
size_t g_composed_capacity = 0;
uint32_t g_video_width = 0;
uint32_t g_video_height = 0;
bool g_video_flipped = false;
EGLDisplay g_egl_display = EGL_NO_DISPLAY;
EGLConfig g_egl_config = nullptr;
EGLSurface g_egl_surface = EGL_NO_SURFACE;
EGLContext g_egl_context = EGL_NO_CONTEXT;
bool g_gl_renderer = false;
bool g_hardware_gpu = false;
bool g_gpu_frame_presented = false;
bool g_flutter_gpu_renderer = false;
GLuint g_flutter_video_texture = 0;
uint32_t g_flutter_video_texture_width = 0;
uint32_t g_flutter_video_texture_height = 0;
char g_gl_renderer_name[160] = "unavailable";
// With Flutter compositing on the GPU, mpv draws the video with OpenGL too,
// in Flutter's own context and on its render thread, at the moment Flutter
// asks for the video texture: nothing is converted or uploaded by the CPU.
// (AROS has no contexts that share textures, so there is no second one.)
// Settings (or --video-render=gpu) select it; it stays off by default while
// a frame drawn this way takes ten times what it should on the Radeon
// driver.  The texture has the size of the video, so resizing the window
// allocates nothing.
bool g_video_gl_allowed = false;
std::atomic<uint32_t> g_video_native_width{0};
std::atomic<uint32_t> g_video_native_height{0};
bool g_video_gl = false;
GLuint g_video_gl_texture = 0;
GLuint g_video_gl_fbo = 0;
uint32_t g_video_gl_width = 0;
uint32_t g_video_gl_height = 0;
bool g_video_gl_drawn = false;
bool g_debug = false;
bool g_start_live_tv = false;
bool g_fullscreen = false;
// Zero asks FFmpeg to size its decoder worker pool for the machine.  Keep a
// command-line override so an SMP decoder regression can be isolated without
// making every user decode 720p/1080p video on one core.
int g_decode_threads = 0;
struct IBox g_windowed_box = {};
bool g_windowed_box_valid = false;
char g_graphics_preference[16] = "automatic";
char g_decode_preference[16] = "automatic";
bool g_decode_from_arguments = false;
// http(s) streams play in libmpv like local files: it keeps audio and video
// on one clock and holds a reserve of the stream.  --network-engine=ffmpeg
// selects the runner's own FFmpeg loop instead.
bool g_network_mpv = true;
FILE* g_debug_stream = nullptr;

constexpr int kVideoWidth = 320;
constexpr int kVideoHeight = 180;
constexpr int kVideoFps = 30;
constexpr int kVideoFrames = 300;
constexpr int64_t kFrameBytes = kVideoWidth * kVideoHeight * 4;
constexpr int64_t kVideoBytes = kFrameBytes * kVideoFrames;

struct VideoStream {
  int64_t position = 0;
};

mpv_handle* g_mpv = nullptr;
mpv_render_context* g_mpv_renderer = nullptr;
AVFormatContext* g_live_format = nullptr;
AVCodecContext* g_live_video_decoder = nullptr;
AVCodecContext* g_live_audio_decoder = nullptr;
SwsContext* g_live_scaler = nullptr;
SwrContext* g_live_resampler = nullptr;
AVFrame* g_live_frame = nullptr;
AVFrame* g_live_transfer_frame = nullptr;
AVFrame* g_live_audio_frame = nullptr;
AVPacket* g_live_packet = nullptr;
AVBufferRef* g_live_hw_device = nullptr;
bool g_live_hardware_decode = false;
bool g_live_decoder_logged = false;
std::string g_active_stream_uri;
// 0 = idle/unknown, 1 = software, 2 = VA-API through gfx.hidd.
std::atomic<int> g_active_decoder{0};
int g_live_video_stream = -1;
int g_live_audio_stream = -1;
uint64_t g_live_decoded_frames = 0;
uint64_t g_live_input_packets = 0;
uint64_t g_live_input_bytes = 0;
uint64_t g_live_audio_samples = 0;
uint64_t g_live_audio_frames = 0;
uint64_t g_live_audio_reclaims = 0;

constexpr int kLiveAudioSlots = 2;
constexpr int kLiveAudioFrames = 2048;
struct LiveAudioSlot {
  struct AHIRequest* request = nullptr;
  void* data = nullptr;
  int frames = 0;
  bool pending = false;
  unsigned long sequence = 0;
};
struct MsgPort* g_live_audio_port = nullptr;
struct AHIRequest* g_live_audio_base_request = nullptr;
LiveAudioSlot g_live_audio_slots[kLiveAudioSlots];
bool g_live_audio_open = false;
unsigned long g_live_audio_sequence = 0;
VideoStream g_video_stream;
struct Task* g_main_task = nullptr;
BYTE g_player_signal = -1;
ULONG g_player_signal_mask = 0;
std::atomic_bool g_start_player = false;
std::atomic_bool g_stop_player = false;
std::atomic_bool g_render_pending = false;
char g_pending_uri[2048] = "vyse-demo://pattern";
char g_pending_title[256] = "Direct stream";
struct SignalSemaphore g_task_lock;

struct FlutterTaskNode {
  FlutterTaskNode* next;
  FlutterTask task;
  uint64_t target_time;
};

FlutterTaskNode* g_task_head = nullptr;
FlutterTaskNode* g_task_tail = nullptr;
struct MsgPort* g_task_timer_port = nullptr;
struct timerequest* g_task_timer_request = nullptr;
ULONG g_task_timer_mask = 0;
bool g_task_timer_pending = false;

void WakePlayer(void*);
void StopPlayer();
void StartRenderThread();
void StopRenderThread();
void DebugPuts(const char* message);
void FfmpegLogCallback(void*, int, const char*, va_list);
void SendMetrics();
bool SetFullscreen(bool fullscreen);

std::string NativeHdhomerunDiscover() {
  HDHomeRunBase = OpenLibrary(HDHOMERUNNAME, HDHOMERUNVERSION);
  if (HDHomeRunBase == nullptr) {
    DebugPuts("VyseTV: hdhomerun.library is unavailable");
    return "[]";
  }
  struct Library* socket_base = OpenLibrary("bsdsocket.library", 4);
  if (socket_base == nullptr || !HDInitNetwork(socket_base)) {
    DebugPuts("VyseTV: hdhomerun.library network initialization failed");
    if (socket_base != nullptr) {
      CloseLibrary(socket_base);
    }
    CloseLibrary(HDHomeRunBase);
    HDHomeRunBase = nullptr;
    return "[]";
  }

  std::string json = "[";
  APTR discover = HDDiscover();
  if (discover != nullptr && HDDiscoverFindDevices(discover, 0) >= 0) {
    bool first = true;
    for (APTR device = HDDiscoverFirstDevice(discover); device != nullptr;
         device = HDDeviceNext(device)) {
      if (!HDDeviceIsTuner(device)) {
        continue;
      }
      char item[1400];
      const char* base = HDDeviceGetBaseURL(device);
      const char* lineup = HDDeviceGetLineupURL(device);
      std::snprintf(item, sizeof(item),
                    "%s{\"deviceId\":\"%08lX\",\"baseAddress\":\"%s\","
                    "\"lineupAddress\":\"%s\",\"tunerCount\":%u}",
                    first ? "" : ",",
                    static_cast<unsigned long>(HDDeviceGetID(device)),
                    base != nullptr ? base : "",
                    lineup != nullptr ? lineup : "",
                    static_cast<unsigned>(HDDeviceGetTunerCount(device)));
      json += item;
      first = false;
    }
  }
  if (discover != nullptr) {
    HDDiscoverDestroy(discover);
  }
  json += "]";
  CloseLibrary(socket_base);
  CloseLibrary(HDHomeRunBase);
  HDHomeRunBase = nullptr;
  return json;
}

void DebugPrintf(const char* format, ...) {
  if (!g_debug) {
    return;
  }
  va_list args;
  va_start(args, format);
  std::vprintf(format, args);
  va_end(args);
}

// The few lines that say what a stream is played with also go to the system
// debug output, with or without --debug: a test rig reads them from there.
void StatusPrintf(const char* format, ...) {
  char line[512];
  va_list args;
  va_start(args, format);
  std::vsnprintf(line, sizeof(line), format, args);
  va_end(args);
  kprintf("%s", line);
  if (g_debug) {
    std::fputs(line, stdout);
  }
}

void DebugPuts(const char* message) {
  if (g_debug) {
    std::puts(message);
  }
}

void ConfigureArguments(int argc, char** argv) {
  for (int index = 1; index < argc; ++index) {
    const char* argument = argv[index];
    if (argument == nullptr || argument[0] == '\0') {
      continue;
    }
    if (std::strcmp(argument, "--debug") == 0 ||
        std::strcmp(argument, "-d") == 0) {
      g_debug = true;
      continue;
    }
    if (std::strcmp(argument, "--live-tv") == 0) {
      g_start_live_tv = true;
      continue;
    }
    if (std::strcmp(argument, "--network-engine=mpv") == 0) {
      g_network_mpv = true;
      continue;
    }
    if (std::strcmp(argument, "--network-engine=ffmpeg") == 0) {
      g_network_mpv = false;
      continue;
    }
    if (std::strcmp(argument, "--video-render=cpu") == 0) {
      g_video_gl_allowed = false;
      continue;
    }
    if (std::strcmp(argument, "--video-render=gpu") == 0) {
      g_video_gl_allowed = true;
      continue;
    }
    if (std::strcmp(argument, "--software-renderer") == 0) {
      std::strcpy(g_graphics_preference, "software");
      continue;
    }
    constexpr char kDecodePrefix[] = "--decode=";
    if (std::strncmp(argument, kDecodePrefix, sizeof(kDecodePrefix) - 1) ==
        0) {
      const char* value = argument + sizeof(kDecodePrefix) - 1;
      if (std::strcmp(value, "automatic") == 0 ||
          std::strcmp(value, "software") == 0 ||
          std::strcmp(value, "hardware") == 0) {
        std::strcpy(g_decode_preference, value);
        g_decode_from_arguments = true;
      }
      continue;
    }
    constexpr char kDecodeThreadsPrefix[] = "--decode-threads=";
    if (std::strncmp(argument, kDecodeThreadsPrefix,
                     sizeof(kDecodeThreadsPrefix) - 1) == 0) {
      const char* value = argument + sizeof(kDecodeThreadsPrefix) - 1;
      char* end = nullptr;
      const long requested = std::strtol(value, &end, 10);
      if (end != value && *end == '\0' && requested >= 0 && requested <= 64) {
        g_decode_threads = static_cast<int>(requested);
      }
      continue;
    }
    constexpr char kTitlePrefix[] = "--title=";
    if (std::strncmp(argument, kTitlePrefix, sizeof(kTitlePrefix) - 1) == 0) {
      std::strncpy(g_pending_title, argument + sizeof(kTitlePrefix) - 1,
                   sizeof(g_pending_title) - 1);
      g_pending_title[sizeof(g_pending_title) - 1] = '\0';
      continue;
    }
    if (!g_start_player.load(std::memory_order_relaxed)) {
      std::strncpy(g_pending_uri, argument, sizeof(g_pending_uri) - 1);
      g_pending_uri[sizeof(g_pending_uri) - 1] = '\0';
      g_start_player.store(true, std::memory_order_relaxed);
    }
  }
}

void LoadGraphicsPreference() {
  static const char* const paths[] = {
      "ENVARC:VyseTV/graphics-backend", "PROGDIR:graphics-backend",
      "T:vysetv-graphics-backend"};
  for (const char* path : paths) {
    FILE* input = std::fopen(path, "r");
    if (input == nullptr) {
      continue;
    }
    char value[sizeof(g_graphics_preference)] = {};
    const bool read = std::fgets(value, sizeof(value), input) != nullptr;
    std::fclose(input);
    value[std::strcspn(value, "\r\n ")] = '\0';
    if (read && (std::strcmp(value, "automatic") == 0 ||
                 std::strcmp(value, "opengl") == 0 ||
                 std::strcmp(value, "software") == 0)) {
      std::strcpy(g_graphics_preference, value);
      return;
    }
  }
}

void LoadDecodePreferences() {
  if (g_decode_from_arguments) {
    return;
  }
  static const char* const mode_paths[] = {
      "ENVARC:VyseTV/decode-backend", "PROGDIR:decode-backend",
      "T:vysetv-decode-backend"};
  for (const char* path : mode_paths) {
    const BPTR input = Open(path, MODE_OLDFILE);
    if (input == BNULL) continue;
    char value[sizeof(g_decode_preference)] = {};
    const LONG length = Read(input, value, sizeof(value) - 1);
    Close(input);
    value[std::strcspn(value, "\r\n ")] = '\0';
    if (length > 0 && (std::strcmp(value, "automatic") == 0 ||
                       std::strcmp(value, "hardware") == 0 ||
                       std::strcmp(value, "software") == 0)) {
      std::strcpy(g_decode_preference, value);
      break;
    }
  }

  static const char* const render_paths[] = {
      "ENVARC:VyseTV/video-render", "PROGDIR:video-render",
      "T:vysetv-video-render"};
  for (const char* path : render_paths) {
    const BPTR input = Open(path, MODE_OLDFILE);
    if (input == BNULL) continue;
    char value[8] = {};
    const LONG length = Read(input, value, sizeof(value) - 1);
    Close(input);
    value[std::strcspn(value, "\r\n ")] = '\0';
    if (length > 0 && (std::strcmp(value, "gpu") == 0 ||
                       std::strcmp(value, "cpu") == 0)) {
      g_video_gl_allowed = std::strcmp(value, "gpu") == 0;
      break;
    }
  }

  static const char* const thread_paths[] = {
      "ENVARC:VyseTV/decode-threads", "PROGDIR:decode-threads",
      "T:vysetv-decode-threads"};
  for (const char* path : thread_paths) {
    const BPTR input = Open(path, MODE_OLDFILE);
    if (input == BNULL) continue;
    char value[8] = {};
    const LONG length = Read(input, value, sizeof(value) - 1);
    Close(input);
    char* end = nullptr;
    const long requested = length > 0 ? std::strtol(value, &end, 10) : -1;
    if (length > 0 && end != value && *end == '\0' && requested >= 0 &&
        requested <= 64) {
      g_decode_threads = static_cast<int>(requested);
      break;
    }
  }
}

void OpenDebugConsole() {
  if (!g_debug) {
    return;
  }
  g_debug_stream = std::freopen(
      "CON:40/40/900/360/VyseTV Debug/AUTO/CLOSE/WAIT", "w", stdout);
  if (g_debug_stream != nullptr) {
    std::setvbuf(g_debug_stream, nullptr, _IONBF, 0);
  }
}

struct DebugConsoleScope {
  ~DebugConsoleScope() {
    if (g_debug_stream != nullptr) {
      std::fclose(g_debug_stream);
      g_debug_stream = nullptr;
    }
  }
};

bool RunsPlatformTasksOnCurrentThread(void*) {
  return FindTask(nullptr) == g_main_task;
}

void PostPlatformTask(FlutterTask task, uint64_t target_time, void*) {
  auto* node = static_cast<FlutterTaskNode*>(
      AllocVec(sizeof(FlutterTaskNode), MEMF_ANY | MEMF_CLEAR));
  if (node == nullptr) {
    return;
  }
  node->task = task;
  node->target_time = target_time;
  ObtainSemaphore(&g_task_lock);
  if (g_task_head == nullptr) {
    g_task_head = g_task_tail = node;
  } else if (target_time < g_task_head->target_time) {
    node->next = g_task_head;
    g_task_head = node;
  } else {
    FlutterTaskNode* current = g_task_head;
    while (current->next != nullptr &&
           current->next->target_time <= target_time) {
      current = current->next;
    }
    node->next = current->next;
    current->next = node;
    if (node->next == nullptr) {
      g_task_tail = node;
    }
  }
  ReleaseSemaphore(&g_task_lock);
  WakePlayer(nullptr);
}

void DrainPlatformTasks(bool run_all = false) {
  for (;;) {
    ObtainSemaphore(&g_task_lock);
    FlutterTaskNode* node = g_task_head;
    const uint64_t now = FlutterEngineGetCurrentTime();
    if (node != nullptr && (run_all || node->target_time <= now)) {
      g_task_head = node->next;
      if (g_task_head == nullptr) {
        g_task_tail = nullptr;
      }
    } else {
      node = nullptr;
    }
    ReleaseSemaphore(&g_task_lock);
    if (node == nullptr) {
      break;
    }
    FlutterEngineRunTask(g_engine, &node->task);
    FreeVec(node);
  }
}

bool InitializePlatformTimer() {
  g_task_timer_port = CreateMsgPort();
  if (g_task_timer_port == nullptr) {
    return false;
  }
  g_task_timer_mask = 1UL << g_task_timer_port->mp_SigBit;
  g_task_timer_request = reinterpret_cast<struct timerequest*>(
      CreateIORequest(g_task_timer_port, sizeof(struct timerequest)));
  if (g_task_timer_request == nullptr ||
      OpenDevice(TIMERNAME, UNIT_MICROHZ, &g_task_timer_request->tr_node, 0) !=
          0) {
    if (g_task_timer_request != nullptr) {
      DeleteIORequest(&g_task_timer_request->tr_node);
      g_task_timer_request = nullptr;
    }
    DeleteMsgPort(g_task_timer_port);
    g_task_timer_port = nullptr;
    g_task_timer_mask = 0;
    return false;
  }
  return true;
}

void FinishPlatformTimer(bool abort) {
  if (!g_task_timer_pending) {
    return;
  }
  if (abort && CheckIO(&g_task_timer_request->tr_node) == nullptr) {
    AbortIO(&g_task_timer_request->tr_node);
  }
  WaitIO(&g_task_timer_request->tr_node);
  g_task_timer_pending = false;
}

void ArmNextPlatformTask() {
  ObtainSemaphore(&g_task_lock);
  const FlutterTaskNode* node = g_task_head;
  uint64_t target_time = node != nullptr ? node->target_time : 0;
  ReleaseSemaphore(&g_task_lock);
  if (g_mpv != nullptr || g_live_format != nullptr) {
    const uint64_t player_tick = FlutterEngineGetCurrentTime() + 16000000;
    if (target_time == 0 || player_tick < target_time) {
      target_time = player_tick;
    }
  }
  if (target_time == 0 || g_task_timer_request == nullptr) {
    return;
  }
  const uint64_t now = FlutterEngineGetCurrentTime();
  if (target_time <= now) {
    WakePlayer(nullptr);
    return;
  }
  const uint64_t micros =
      std::max<uint64_t>(1, (target_time - now + 999) / 1000);
  g_task_timer_request->tr_node.io_Command = TR_ADDREQUEST;
  g_task_timer_request->tr_time.tv_secs = micros / 1000000;
  g_task_timer_request->tr_time.tv_micro = micros % 1000000;
  SendIO(&g_task_timer_request->tr_node);
  g_task_timer_pending = true;
}

void ShutdownPlatformTimer() {
  FinishPlatformTimer(true);
  if (g_task_timer_request != nullptr) {
    CloseDevice(&g_task_timer_request->tr_node);
    DeleteIORequest(&g_task_timer_request->tr_node);
  }
  if (g_task_timer_port != nullptr) {
    DeleteMsgPort(g_task_timer_port);
  }
  g_task_timer_request = nullptr;
  g_task_timer_port = nullptr;
  g_task_timer_mask = 0;
}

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

void* GetGlProcAddress(void*, const char* name) {
  return reinterpret_cast<void*>(
      glAGetProcAddress(reinterpret_cast<const GLubyte*>(name)));
}

bool ContainsCaseInsensitive(const char* text, const char* needle) {
  if (text == nullptr || needle == nullptr || *needle == '\0') {
    return false;
  }
  for (; *text != '\0'; ++text) {
    const char* candidate = text;
    const char* match = needle;
    while (*candidate != '\0' && *match != '\0' &&
           std::tolower(static_cast<unsigned char>(*candidate)) ==
               std::tolower(static_cast<unsigned char>(*match))) {
      ++candidate;
      ++match;
    }
    if (*match == '\0') {
      return true;
    }
  }
  return false;
}

bool IsHardwareGlRenderer(const char* renderer) {
  static const char* const software_renderers[] = {
      "softpipe", "llvmpipe", "lavapipe", "swrast",
      "software rasterizer", "swiftshader",
  };
  if (renderer == nullptr || *renderer == '\0') {
    return false;
  }
  for (const char* software : software_renderers) {
    if (ContainsCaseInsensitive(renderer, software)) {
      return false;
    }
  }
  return true;
}

bool InitializeGpuContext() {
  EGLBase = OpenLibrary("egl.library", 2);
  GLBase = OpenLibrary("gl.library", 20);
  if (EGLBase == nullptr || GLBase == nullptr) {
    return false;
  }

  g_egl_display = eglGetDisplay(EGL_DEFAULT_DISPLAY);
  EGLint major = 0;
  EGLint minor = 0;
  if (g_egl_display == EGL_NO_DISPLAY ||
      !eglInitialize(g_egl_display, &major, &minor) ||
      !eglBindAPI(EGL_OPENGL_API)) {
    return false;
  }
  static const EGLint config_attributes[] = {
      EGL_RED_SIZE, 8, EGL_GREEN_SIZE, 8, EGL_BLUE_SIZE, 8,
      EGL_RENDERABLE_TYPE, EGL_OPENGL_BIT,
      EGL_SURFACE_TYPE, EGL_WINDOW_BIT,
      EGL_NONE,
  };
  EGLint config_count = 0;
  if (!eglChooseConfig(g_egl_display, config_attributes, &g_egl_config, 1,
                       &config_count) ||
      config_count == 0) {
    return false;
  }
  g_egl_surface = eglCreateWindowSurface(
      g_egl_display, g_egl_config,
      reinterpret_cast<EGLNativeWindowType>(g_window), nullptr);
  static const EGLint context_attributes[] = {
      EGL_CONTEXT_MAJOR_VERSION, 2,
      EGL_NONE,
  };
  g_egl_context = eglCreateContext(g_egl_display, g_egl_config, EGL_NO_CONTEXT,
                                   context_attributes);
  if (g_egl_surface == EGL_NO_SURFACE || g_egl_context == EGL_NO_CONTEXT ||
      !eglMakeCurrent(g_egl_display, g_egl_surface, g_egl_surface,
                      g_egl_context)) {
    return false;
  }
  eglSwapInterval(g_egl_display, 1);
  const char* renderer =
      reinterpret_cast<const char*>(glGetString(GL_RENDERER));
  const char* vendor = reinterpret_cast<const char*>(glGetString(GL_VENDOR));
  const char* version = reinterpret_cast<const char*>(glGetString(GL_VERSION));
  if (renderer != nullptr) {
    std::strncpy(g_gl_renderer_name, renderer,
                 sizeof(g_gl_renderer_name) - 1);
    g_gl_renderer_name[sizeof(g_gl_renderer_name) - 1] = '\0';
  }
  g_hardware_gpu = IsHardwareGlRenderer(renderer);
  DebugPrintf("VyseTV: EGL %ld.%ld; GL vendor=%s; renderer=%s; version=%s\n",
              static_cast<long>(major), static_cast<long>(minor),
              vendor != nullptr ? vendor : "unknown",
              renderer != nullptr ? renderer : "unknown",
              version != nullptr ? version : "unknown");
  DebugPrintf("VyseTV: graphics tier=%s (Mesa selects the Gallium driver "
              "from the window's display)\n",
              g_hardware_gpu ? "hardware GPU" : "software GL");
  return true;
}

bool FlutterGlMakeCurrent(void*) {
  return g_egl_display != EGL_NO_DISPLAY &&
         g_egl_surface != EGL_NO_SURFACE &&
         g_egl_context != EGL_NO_CONTEXT &&
         eglMakeCurrent(g_egl_display, g_egl_surface, g_egl_surface,
                        g_egl_context);
}

bool FlutterGlClearCurrent(void*) {
  return g_egl_display != EGL_NO_DISPLAY &&
         eglMakeCurrent(g_egl_display, EGL_NO_SURFACE, EGL_NO_SURFACE,
                        EGL_NO_CONTEXT);
}

bool FlutterGlPresent(void*) {
  return g_egl_display != EGL_NO_DISPLAY &&
         g_egl_surface != EGL_NO_SURFACE &&
         eglSwapBuffers(g_egl_display, g_egl_surface);
}

uint32_t FlutterGlFbo(void*) {
  return 0;
}

void* FlutterGlProcResolver(void*, const char* name) {
  return GetGlProcAddress(nullptr, name);
}

#ifndef GL_FRAMEBUFFER
#define GL_FRAMEBUFFER 0x8D40
#endif
#ifndef GL_COLOR_ATTACHMENT0
#define GL_COLOR_ATTACHMENT0 0x8CE0
#endif
#ifndef GL_FRAMEBUFFER_COMPLETE
#define GL_FRAMEBUFFER_COMPLETE 0x8CD5
#endif

void (*g_gl_gen_framebuffers)(GLsizei, GLuint*) = nullptr;
void (*g_gl_delete_framebuffers)(GLsizei, const GLuint*) = nullptr;
void (*g_gl_bind_framebuffer)(GLenum, GLuint) = nullptr;
void (*g_gl_framebuffer_texture)(GLenum, GLenum, GLenum, GLuint, GLint) =
    nullptr;
GLenum (*g_gl_check_framebuffer)(GLenum) = nullptr;

extern mpv_handle* g_mpv;
extern mpv_render_context* g_mpv_renderer;
extern uint64_t g_render_calls;
extern int64_t g_render_us;
extern int64_t g_render_max_us;
void StatusPrintf(const char* format, ...);

void VideoGlDropTexture() {
  if (g_video_gl_fbo != 0) {
    g_gl_delete_framebuffers(1, &g_video_gl_fbo);
    g_video_gl_fbo = 0;
  }
  if (g_video_gl_texture != 0) {
    glDeleteTextures(1, &g_video_gl_texture);
    g_video_gl_texture = 0;
  }
  g_video_gl_width = 0;
  g_video_gl_height = 0;
  g_video_gl_drawn = false;
}

bool VideoGlSize(uint32_t width, uint32_t height) {
  if (width == g_video_gl_width && height == g_video_gl_height) {
    return true;
  }
  VideoGlDropTexture();
  glGenTextures(1, &g_video_gl_texture);
  glBindTexture(GL_TEXTURE_2D, g_video_gl_texture);
  glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MIN_FILTER, GL_LINEAR);
  glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MAG_FILTER, GL_LINEAR);
  glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_S, GL_CLAMP_TO_EDGE);
  glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_T, GL_CLAMP_TO_EDGE);
  glTexImage2D(GL_TEXTURE_2D, 0, GL_RGBA8, width, height, 0, GL_RGBA,
               GL_UNSIGNED_BYTE, nullptr);
  g_gl_gen_framebuffers(1, &g_video_gl_fbo);
  g_gl_bind_framebuffer(GL_FRAMEBUFFER, g_video_gl_fbo);
  g_gl_framebuffer_texture(GL_FRAMEBUFFER, GL_COLOR_ATTACHMENT0, GL_TEXTURE_2D,
                           g_video_gl_texture, 0);
  const bool complete =
      g_gl_check_framebuffer(GL_FRAMEBUFFER) == GL_FRAMEBUFFER_COMPLETE;
  g_gl_bind_framebuffer(GL_FRAMEBUFFER, 0);
  if (!complete) {
    StatusPrintf("VyseTV: a video texture of %lu x %lu is not renderable\n",
                 static_cast<unsigned long>(width),
                 static_cast<unsigned long>(height));
    VideoGlDropTexture();
    return false;
  }
  g_video_gl_width = width;
  g_video_gl_height = height;
  return true;
}

// Flutter's render thread, its context current.
bool VideoGlFrame(size_t wanted_width, size_t wanted_height,
                  FlutterOpenGLTexture* texture) {
  if (g_mpv_renderer == nullptr) {
    return false;
  }
  uint32_t width = g_video_native_width.load(std::memory_order_acquire);
  uint32_t height = g_video_native_height.load(std::memory_order_acquire);
  if (width == 0 || height == 0) {
    width = wanted_width != 0 ? static_cast<uint32_t>(wanted_width)
                              : InnerWidth();
    height = wanted_height != 0 ? static_cast<uint32_t>(wanted_height)
                                : InnerHeight();
  }
  if (width == 0 || height == 0 || !VideoGlSize(width, height)) {
    return false;
  }
  const bool fresh = (mpv_render_context_update(g_mpv_renderer) &
                      MPV_RENDER_UPDATE_FRAME) != 0;
  if (fresh || !g_video_gl_drawn) {
    const int64_t start_us = mpv_get_time_us(g_mpv);
    mpv_opengl_fbo fbo = {
        .fbo = static_cast<int>(g_video_gl_fbo),
        .w = static_cast<int>(width),
        .h = static_cast<int>(height),
        .internal_format = GL_RGBA8,
    };
    int flip_y = 0;
    mpv_render_param render_params[] = {
        {MPV_RENDER_PARAM_OPENGL_FBO, &fbo},
        {MPV_RENDER_PARAM_FLIP_Y, &flip_y},
        {MPV_RENDER_PARAM_INVALID, nullptr},
    };
    if (mpv_render_context_render(g_mpv_renderer, render_params) >= 0) {
      g_video_gl_drawn = true;
    }
    g_gl_bind_framebuffer(GL_FRAMEBUFFER, 0);
    const int64_t taken = mpv_get_time_us(g_mpv) - start_us;
    ++g_render_calls;
    g_render_us += taken;
    g_render_max_us = std::max(g_render_max_us, taken);
  }
  if (!g_video_gl_drawn) {
    return false;
  }
  texture->target = GL_TEXTURE_2D;
  texture->name = g_video_gl_texture;
  texture->format = GL_RGBA8;
  texture->user_data = nullptr;
  texture->destruction_callback = nullptr;
  texture->width = width;
  texture->height = height;
  return true;
}

// mpv's OpenGL renderer is made and freed where Flutter's context is
// current: as a task on the render thread, which the caller waits for.
struct VideoGlTask {
  bool create = false;
  bool done = false;
  bool ok = false;
};
pthread_mutex_t g_video_gl_mutex = PTHREAD_MUTEX_INITIALIZER;
pthread_cond_t g_video_gl_cond = PTHREAD_COND_INITIALIZER;

void VideoGlRunTask(void* data) {
  auto* task = static_cast<VideoGlTask*>(data);
  bool ok = eglMakeCurrent(g_egl_display, g_egl_surface, g_egl_surface,
                           g_egl_context);
  if (ok && task->create) {
    g_gl_gen_framebuffers = reinterpret_cast<decltype(g_gl_gen_framebuffers)>(
        GetGlProcAddress(nullptr, "glGenFramebuffers"));
    g_gl_delete_framebuffers =
        reinterpret_cast<decltype(g_gl_delete_framebuffers)>(
            GetGlProcAddress(nullptr, "glDeleteFramebuffers"));
    g_gl_bind_framebuffer = reinterpret_cast<decltype(g_gl_bind_framebuffer)>(
        GetGlProcAddress(nullptr, "glBindFramebuffer"));
    g_gl_framebuffer_texture =
        reinterpret_cast<decltype(g_gl_framebuffer_texture)>(
            GetGlProcAddress(nullptr, "glFramebufferTexture2D"));
    g_gl_check_framebuffer =
        reinterpret_cast<decltype(g_gl_check_framebuffer)>(
            GetGlProcAddress(nullptr, "glCheckFramebufferStatus"));
    ok = g_gl_gen_framebuffers != nullptr &&
         g_gl_delete_framebuffers != nullptr &&
         g_gl_bind_framebuffer != nullptr &&
         g_gl_framebuffer_texture != nullptr &&
         g_gl_check_framebuffer != nullptr;
    if (ok) {
      mpv_opengl_init_params gl_init = {
          .get_proc_address = GetGlProcAddress,
          .get_proc_address_ctx = nullptr,
      };
      const char* gl_api = MPV_RENDER_API_TYPE_OPENGL;
      mpv_render_param gl_params[] = {
          {MPV_RENDER_PARAM_API_TYPE, const_cast<char*>(gl_api)},
          {MPV_RENDER_PARAM_OPENGL_INIT_PARAMS, &gl_init},
          {MPV_RENDER_PARAM_INVALID, nullptr},
      };
      const int created =
          mpv_render_context_create(&g_mpv_renderer, g_mpv, gl_params);
      if (created < 0) {
        g_mpv_renderer = nullptr;
        StatusPrintf("VyseTV: mpv has no OpenGL renderer here: %s\n",
                     mpv_error_string(created));
        ok = false;
      }
    } else {
      StatusPrintf("VyseTV: OpenGL has no framebuffer objects for video\n");
    }
  } else if (ok) {
    if (g_mpv_renderer != nullptr) {
      mpv_render_context_free(g_mpv_renderer);
      g_mpv_renderer = nullptr;
    }
    VideoGlDropTexture();
  }
  pthread_mutex_lock(&g_video_gl_mutex);
  task->ok = ok;
  task->done = true;
  pthread_cond_broadcast(&g_video_gl_cond);
  pthread_mutex_unlock(&g_video_gl_mutex);
}

bool VideoGlOnRenderThread(bool create) {
  VideoGlTask task;
  task.create = create;
  if (g_engine == nullptr ||
      FlutterEnginePostRenderThreadTask(g_engine, VideoGlRunTask, &task) !=
          kSuccess) {
    return false;
  }
  pthread_mutex_lock(&g_video_gl_mutex);
  while (!task.done) {
    pthread_cond_wait(&g_video_gl_cond, &g_video_gl_mutex);
  }
  pthread_mutex_unlock(&g_video_gl_mutex);
  return task.ok;
}

#ifdef VYSE_WITH_CEF
bool WebTexture(FlutterOpenGLTexture* texture);
#endif

bool FlutterGlExternalTexture(void*, int64_t texture_id, size_t width,
                              size_t height, FlutterOpenGLTexture* texture) {
  constexpr int64_t kVideoTextureId = 1;
#ifdef VYSE_WITH_CEF
  if (texture_id == 2 && texture != nullptr) {
    return WebTexture(texture);
  }
#endif
  if (texture_id != kVideoTextureId || texture == nullptr) {
    return false;
  }
  if (g_video_gl) {
    return VideoGlFrame(width, height, texture);
  }

  bool available = false;
  ObtainSemaphore(&g_surface_lock);
  if (g_video_pixels != nullptr && g_video_width != 0 &&
      g_video_height != 0) {
    if (g_flutter_video_texture == 0) {
      glGenTextures(1, &g_flutter_video_texture);
      glBindTexture(GL_TEXTURE_2D, g_flutter_video_texture);
      glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MIN_FILTER, GL_LINEAR);
      glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MAG_FILTER, GL_LINEAR);
      glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_S, GL_CLAMP_TO_EDGE);
      glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_T, GL_CLAMP_TO_EDGE);
    } else {
      glBindTexture(GL_TEXTURE_2D, g_flutter_video_texture);
    }
    glPixelStorei(GL_UNPACK_ALIGNMENT, 4);
    if (g_flutter_video_texture_width != g_video_width ||
        g_flutter_video_texture_height != g_video_height) {
      glTexImage2D(GL_TEXTURE_2D, 0, GL_RGBA8, g_video_width, g_video_height, 0,
                   GL_BGRA, GL_UNSIGNED_BYTE, g_video_pixels);
      g_flutter_video_texture_width = g_video_width;
      g_flutter_video_texture_height = g_video_height;
    } else {
      glTexSubImage2D(GL_TEXTURE_2D, 0, 0, 0, g_video_width, g_video_height,
                      GL_BGRA, GL_UNSIGNED_BYTE, g_video_pixels);
    }
    texture->target = GL_TEXTURE_2D;
    texture->name = g_flutter_video_texture;
    // Flutter's Skia external-texture bridge requires a sized backend format.
    // GL_RGBA describes the upload layout, but GL_RGBA8 describes the actual
    // texture storage that Skia borrows.
    texture->format = GL_RGBA8;
    texture->user_data = nullptr;
    texture->destruction_callback = nullptr;
    texture->width = g_video_width;
    texture->height = g_video_height;
    available = true;
  }
  ReleaseSemaphore(&g_surface_lock);
  return available;
}

void MarkVideoTextureFrameAvailable() {
  if (g_flutter_gpu_renderer && g_engine != nullptr) {
    FlutterEngineMarkExternalTextureFrameAvailable(g_engine, 1);
  }
}

void ShutdownGpuContext() {
  if (g_egl_display != EGL_NO_DISPLAY && g_egl_context != EGL_NO_CONTEXT &&
      g_egl_surface != EGL_NO_SURFACE) {
    eglMakeCurrent(g_egl_display, g_egl_surface, g_egl_surface,
                   g_egl_context);
    if (g_flutter_video_texture != 0) {
      glDeleteTextures(1, &g_flutter_video_texture);
      g_flutter_video_texture = 0;
    }
  }
  if (g_egl_display != EGL_NO_DISPLAY) {
    eglMakeCurrent(g_egl_display, EGL_NO_SURFACE, EGL_NO_SURFACE,
                   EGL_NO_CONTEXT);
  }
  if (g_egl_context != EGL_NO_CONTEXT) {
    eglDestroyContext(g_egl_display, g_egl_context);
  }
  if (g_egl_surface != EGL_NO_SURFACE) {
    eglDestroySurface(g_egl_display, g_egl_surface);
  }
  if (g_egl_display != EGL_NO_DISPLAY) {
    eglTerminate(g_egl_display);
  }
  g_egl_context = EGL_NO_CONTEXT;
  g_egl_surface = EGL_NO_SURFACE;
  g_egl_display = EGL_NO_DISPLAY;
  g_hardware_gpu = false;
  g_flutter_gpu_renderer = false;
  g_flutter_video_texture_width = 0;
  g_flutter_video_texture_height = 0;
  if (GLBase != nullptr) {
    CloseLibrary(GLBase);
    GLBase = nullptr;
  }
  if (EGLBase != nullptr) {
    CloseLibrary(EGLBase);
    EGLBase = nullptr;
  }
}

bool EnsureSurfaceBuffer(uint8_t** buffer, size_t* capacity, size_t size) {
  if (*capacity >= size) {
    return true;
  }
  auto* replacement = static_cast<uint8_t*>(AllocVec(size, MEMF_ANY));
  if (replacement == nullptr) {
    return false;
  }
  if (*buffer != nullptr) {
    FreeVec(*buffer);
  }
  *buffer = replacement;
  *capacity = size;
  return true;
}

void DrawComposedLocked() {
  if (g_window == nullptr || g_ui_pixels == nullptr) {
    return;
  }

  const uint32_t copy_width = std::min(g_ui_width, InnerWidth());
  const uint32_t copy_height = std::min(g_ui_height, InnerHeight());
  const bool has_video = g_video_pixels != nullptr &&
                         g_video_width == g_ui_width &&
                         g_video_height == g_ui_height;
  if (!has_video) {
    WritePixelArray(g_ui_pixels, 0, 0, static_cast<UWORD>(g_ui_stride),
                    g_window->RPort, g_window->BorderLeft,
                    g_window->BorderTop, static_cast<UWORD>(copy_width),
                    static_cast<UWORD>(copy_height), RECTFMT_RGBA32);
    return;
  }

  const size_t size = g_ui_stride * g_ui_height;
  if (!EnsureSurfaceBuffer(&g_composed_pixels, &g_composed_capacity, size)) {
    return;
  }
  for (uint32_t y = 0; y < copy_height; ++y) {
    const auto* ui = g_ui_pixels + y * g_ui_stride;
    const uint32_t video_y = g_video_flipped ? copy_height - 1 - y : y;
    const auto* video = g_video_pixels + video_y * g_ui_stride;
    auto* output = g_composed_pixels + y * g_ui_stride;
    for (uint32_t x = 0; x < copy_width; ++x) {
      const unsigned alpha = ui[x * 4 + 3];
      const unsigned inverse = 255 - alpha;
      output[x * 4 + 0] =
          static_cast<uint8_t>((ui[x * 4 + 0] * alpha +
                                video[x * 4 + 2] * inverse + 127) /
                               255);
      output[x * 4 + 1] =
          static_cast<uint8_t>((ui[x * 4 + 1] * alpha +
                                video[x * 4 + 1] * inverse + 127) /
                               255);
      output[x * 4 + 2] =
          static_cast<uint8_t>((ui[x * 4 + 2] * alpha +
                                video[x * 4 + 0] * inverse + 127) /
                               255);
      output[x * 4 + 3] = 255;
    }
  }
  WritePixelArray(g_composed_pixels, 0, 0,
                  static_cast<UWORD>(g_ui_stride), g_window->RPort,
                  g_window->BorderLeft, g_window->BorderTop,
                  static_cast<UWORD>(copy_width),
                  static_cast<UWORD>(copy_height), RECTFMT_RGBA32);
}

void PrepareUiArgbLocked() {
  const size_t size = g_ui_stride * g_ui_height;
  if (!EnsureSurfaceBuffer(&g_ui_argb_pixels, &g_ui_argb_capacity, size)) {
    return;
  }
  for (uint32_t y = 0; y < g_ui_height; ++y) {
    const auto* source = g_ui_pixels + y * g_ui_stride;
    auto* destination = g_ui_argb_pixels + y * g_ui_stride;
    for (uint32_t x = 0; x < g_ui_width; ++x) {
      destination[x * 4 + 0] = source[x * 4 + 3];
      destination[x * 4 + 1] = source[x * 4 + 2];
      destination[x * 4 + 2] = source[x * 4 + 1];
      destination[x * 4 + 3] = source[x * 4 + 0];
    }
  }
}

void DrawGpuOverlayLocked() {
  if (g_window == nullptr || g_ui_argb_pixels == nullptr) {
    return;
  }
  const uint32_t copy_width = std::min(g_ui_width, InnerWidth());
  const uint32_t copy_height = std::min(g_ui_height, InnerHeight());
  g_window->RPort->DrawMode = JAM1;
  WritePixelArrayAlpha(g_ui_argb_pixels, 0, 0,
                       static_cast<UWORD>(g_ui_stride), g_window->RPort,
                       g_window->BorderLeft, g_window->BorderTop,
                       static_cast<UWORD>(copy_width),
                       static_cast<UWORD>(copy_height), 0xffffffffU);
}

bool Present(void*, const void* allocation, size_t row_bytes, size_t height) {
  if (g_window == nullptr) {
    return false;
  }

  const size_t size = row_bytes * height;
  ObtainSemaphore(&g_surface_lock);
  if (EnsureSurfaceBuffer(&g_ui_pixels, &g_ui_capacity, size)) {
    std::memcpy(g_ui_pixels, allocation, size);
    g_ui_stride = row_bytes;
    g_ui_width = static_cast<uint32_t>(row_bytes / 4);
    g_ui_height = static_cast<uint32_t>(height);
    if (g_gl_renderer && g_gpu_frame_presented) {
      PrepareUiArgbLocked();
      DrawGpuOverlayLocked();
    } else {
      DrawComposedLocked();
    }
  }
  ReleaseSemaphore(&g_surface_lock);
  g_frames.fetch_add(1, std::memory_order_relaxed);
  return true;
}

int64_t VideoRead(void* cookie, char* buffer, uint64_t bytes) {
  auto* stream = static_cast<VideoStream*>(cookie);
  const uint64_t available =
      static_cast<uint64_t>(kVideoBytes - stream->position);
  bytes = std::min(bytes, available);
  for (uint64_t i = 0; i < bytes; ++i) {
    const int64_t offset = stream->position + i;
    const int frame = static_cast<int>(offset / kFrameBytes);
    const int pixel_byte = static_cast<int>(offset % kFrameBytes);
    const int pixel = pixel_byte / 4;
    const int component = pixel_byte & 3;
    const int x = pixel % kVideoWidth;
    const int y = pixel / kVideoWidth;
    switch (component) {
      case 0:
        buffer[i] = static_cast<char>((x + frame * 3) & 255);
        break;
      case 1:
        buffer[i] = static_cast<char>((y * 2 + frame) & 255);
        break;
      case 2:
        buffer[i] = static_cast<char>(96 + ((x ^ y) & 63));
        break;
      default:
        buffer[i] = static_cast<char>(255);
        break;
    }
  }
  stream->position += static_cast<int64_t>(bytes);
  return static_cast<int64_t>(bytes);
}

int64_t VideoSeek(void* cookie, int64_t offset) {
  auto* stream = static_cast<VideoStream*>(cookie);
  if (offset < 0 || offset > kVideoBytes) {
    return MPV_ERROR_GENERIC;
  }
  stream->position = offset;
  return offset;
}

int64_t VideoSize(void*) {
  return kVideoBytes;
}

void VideoClose(void*) {}

int VideoOpen(void* user_data, char*, mpv_stream_cb_info* info) {
  auto* stream = static_cast<VideoStream*>(user_data);
  stream->position = 0;
  info->cookie = stream;
  info->read_fn = VideoRead;
  info->seek_fn = VideoSeek;
  info->size_fn = VideoSize;
  info->close_fn = VideoClose;
  info->cancel_fn = nullptr;
  return 0;
}

void WakePlayer(void*) {
  if (g_main_task != nullptr && g_player_signal_mask != 0) {
    Signal(g_main_task, g_player_signal_mask);
  }
}

extern bool g_render_thread_running;
extern pthread_mutex_t g_render_mutex;
extern pthread_cond_t g_render_cond;
extern bool g_render_wake;

void WakeRenderer(void*) {
  if (g_video_gl) {
    MarkVideoTextureFrameAvailable();
    return;
  }
  if (g_render_thread_running) {
    pthread_mutex_lock(&g_render_mutex);
    g_render_wake = true;
    pthread_cond_signal(&g_render_cond);
    pthread_mutex_unlock(&g_render_mutex);
    return;
  }
  g_render_pending.store(true, std::memory_order_release);
  WakePlayer(nullptr);
}

void ReclaimLiveAudio() {
  for (auto& slot : g_live_audio_slots) {
    if (slot.pending &&
        CheckIO(reinterpret_cast<struct IORequest*>(slot.request))) {
      WaitIO(reinterpret_cast<struct IORequest*>(slot.request));
      ++g_live_audio_reclaims;
      if (g_debug && (g_live_audio_reclaims <= 8 ||
                      g_live_audio_reclaims % 100 == 0)) {
        DebugPrintf(
            "VyseTV: AHI reclaim seq=%lu frames=%ld error=%ld actual=%lu\n",
            slot.sequence, static_cast<long>(slot.frames),
            static_cast<long>(slot.request->ahir_Std.io_Error),
            static_cast<unsigned long>(slot.request->ahir_Std.io_Actual));
      }
      slot.pending = false;
      slot.frames = 0;
    }
  }
}

struct AHIRequest* LastLiveAudioRequest() {
  LiveAudioSlot* last = nullptr;
  for (auto& slot : g_live_audio_slots) {
    if (slot.pending &&
        (last == nullptr || slot.sequence > last->sequence)) {
      last = &slot;
    }
  }
  return last != nullptr ? last->request : nullptr;
}

bool InitializeLiveAudio() {
  if (g_live_audio_open) {
    return true;
  }
  g_live_audio_port = CreateMsgPort();
  if (g_live_audio_port == nullptr) {
    return false;
  }
  g_live_audio_base_request = reinterpret_cast<struct AHIRequest*>(
      CreateIORequest(g_live_audio_port, sizeof(struct AHIRequest)));
  if (g_live_audio_base_request == nullptr) {
    return false;
  }
  g_live_audio_base_request->ahir_Version = 4;
  if (OpenDevice(AHINAME, AHI_DEFAULT_UNIT,
                 reinterpret_cast<struct IORequest*>(
                     g_live_audio_base_request),
                 0) != 0) {
    return false;
  }
  g_live_audio_open = true;
  if (g_debug) {
    DebugPuts("VyseTV: ahi.device unit 0 opened");
  }
  g_live_audio_slots[0].request = g_live_audio_base_request;
  for (int index = 1; index < kLiveAudioSlots; ++index) {
    g_live_audio_slots[index].request =
        static_cast<struct AHIRequest*>(
            AllocVec(sizeof(struct AHIRequest), MEMF_ANY));
    if (g_live_audio_slots[index].request == nullptr) {
      return false;
    }
    CopyMem(g_live_audio_base_request, g_live_audio_slots[index].request,
            sizeof(struct AHIRequest));
  }
  for (auto& slot : g_live_audio_slots) {
    slot.data = AllocVec(kLiveAudioFrames * 4, MEMF_PUBLIC | MEMF_CLEAR);
    if (slot.data == nullptr) {
      return false;
    }
  }
  return true;
}

void StopLiveAudio() {
  for (auto& slot : g_live_audio_slots) {
    if (slot.pending) {
      auto* request = reinterpret_cast<struct IORequest*>(slot.request);
      if (CheckIO(request) == nullptr) {
        AbortIO(request);
      }
      WaitIO(request);
    }
    slot.pending = false;
    slot.frames = 0;
  }
  if (g_live_audio_open) {
    CloseDevice(reinterpret_cast<struct IORequest*>(
        g_live_audio_base_request));
    g_live_audio_open = false;
  }
  for (int index = 1; index < kLiveAudioSlots; ++index) {
    if (g_live_audio_slots[index].request != nullptr) {
      FreeVec(g_live_audio_slots[index].request);
      g_live_audio_slots[index].request = nullptr;
    }
  }
  if (g_live_audio_base_request != nullptr) {
    DeleteIORequest(reinterpret_cast<struct IORequest*>(
        g_live_audio_base_request));
    g_live_audio_base_request = nullptr;
  }
  if (g_live_audio_port != nullptr) {
    DeleteMsgPort(g_live_audio_port);
    g_live_audio_port = nullptr;
  }
  for (auto& slot : g_live_audio_slots) {
    if (slot.data != nullptr) {
      FreeVec(slot.data);
      slot.data = nullptr;
    }
  }
  g_live_audio_sequence = 0;
}

LiveAudioSlot* AcquireLiveAudioSlot() {
  ReclaimLiveAudio();
  for (auto& slot : g_live_audio_slots) {
    if (!slot.pending) {
      return &slot;
    }
  }

  // ahi.device's linked-write contract is a double buffer: submit the new
  // request after the previous one, then wait for the older request before
  // reusing it.  Merely polling a deeper queue can leave the final linked
  // request waiting forever and causes all later decoded audio to be dropped.
  LiveAudioSlot* oldest = nullptr;
  for (auto& slot : g_live_audio_slots) {
    if (slot.pending &&
        (oldest == nullptr || slot.sequence < oldest->sequence)) {
      oldest = &slot;
    }
  }
  if (oldest == nullptr) {
    return nullptr;
  }
  WaitIO(reinterpret_cast<struct IORequest*>(oldest->request));
  ++g_live_audio_reclaims;
  if (g_debug && (g_live_audio_reclaims <= 8 ||
                  g_live_audio_reclaims % 100 == 0)) {
    DebugPrintf(
        "VyseTV: AHI waited seq=%lu frames=%ld error=%ld actual=%lu\n",
        oldest->sequence, static_cast<long>(oldest->frames),
        static_cast<long>(oldest->request->ahir_Std.io_Error),
        static_cast<unsigned long>(oldest->request->ahir_Std.io_Actual));
  }
  oldest->pending = false;
  oldest->frames = 0;
  return oldest;
}

void SubmitLiveAudio(LiveAudioSlot* slot, int frames) {
  if (slot == nullptr || frames <= 0) {
    return;
  }
  auto* request = slot->request;
  request->ahir_Std.io_Message.mn_Node.ln_Pri = 0;
  request->ahir_Std.io_Command = CMD_WRITE;
  request->ahir_Std.io_Data = slot->data;
  request->ahir_Std.io_Length = frames * 4;
  request->ahir_Std.io_Offset = 0;
  request->ahir_Frequency = 48000;
  request->ahir_Type = AHIST_S16S;
  request->ahir_Volume = 0x10000;
  request->ahir_Position = 0x8000;
  request->ahir_Link = LastLiveAudioRequest();
  slot->frames = frames;
  slot->sequence = ++g_live_audio_sequence;
  slot->pending = true;
  SendIO(reinterpret_cast<struct IORequest*>(request));
  g_live_audio_samples += frames;
}

void StopLiveDecoder() {
  StopLiveAudio();
  if (g_live_audio_frame != nullptr) {
    av_frame_free(&g_live_audio_frame);
  }
  if (g_live_audio_decoder != nullptr) {
    avcodec_free_context(&g_live_audio_decoder);
  }
  if (g_live_resampler != nullptr) {
    swr_free(&g_live_resampler);
  }
  if (g_live_packet != nullptr) {
    av_packet_free(&g_live_packet);
  }
  if (g_live_frame != nullptr) {
    av_frame_free(&g_live_frame);
  }
  if (g_live_transfer_frame != nullptr) {
    av_frame_free(&g_live_transfer_frame);
  }
  if (g_live_video_decoder != nullptr) {
    avcodec_free_context(&g_live_video_decoder);
  }
  if (g_live_hw_device != nullptr) {
    av_buffer_unref(&g_live_hw_device);
  }
  if (g_live_format != nullptr) {
    avformat_close_input(&g_live_format);
  }
  if (g_live_scaler != nullptr) {
    sws_freeContext(g_live_scaler);
    g_live_scaler = nullptr;
  }
  g_live_video_stream = -1;
  g_live_audio_stream = -1;
  g_live_decoded_frames = 0;
  g_live_input_packets = 0;
  g_live_input_bytes = 0;
  g_live_audio_samples = 0;
  g_live_audio_frames = 0;
  g_live_audio_reclaims = 0;
  g_live_hardware_decode = false;
  g_live_decoder_logged = false;
  g_active_decoder.store(0, std::memory_order_release);
}

bool StartLiveDecoder(const char* uri) {
  StopLiveDecoder();
  g_active_stream_uri = uri != nullptr ? uri : "";
  StatusPrintf("VyseTV: decoder requested stream=%s engine=FFmpeg policy=%s "
              "threads=%ld\n",
              g_active_stream_uri.c_str(), g_decode_preference,
              static_cast<long>(g_decode_threads));
  if (!g_ffmpeg_network_scope.Initialize()) {
    DebugPuts("VyseTV: bsdsocket.library could not be opened for live playback");
    return false;
  }
  if (g_debug) {
    av_log_set_level(AV_LOG_INFO);
    av_log_set_callback(FfmpegLogCallback);
  } else {
    av_log_set_level(AV_LOG_QUIET);
  }
  avformat_network_init();
  AVDictionary* options = nullptr;
  av_dict_set(&options, "rw_timeout", "10000000", 0);
  int result = avformat_open_input(&g_live_format, uri, nullptr, &options);
  av_dict_free(&options);
  if (result >= 0) {
    result = avformat_find_stream_info(g_live_format, nullptr);
  }
  if (result < 0) {
    char detail[AV_ERROR_MAX_STRING_SIZE] = {};
    av_strerror(result, detail, sizeof(detail));
    DebugPrintf("VyseTV: FFmpeg live input failed: %s\n", detail);
    StopLiveDecoder();
    return false;
  }
  const AVCodec* decoder = nullptr;
  g_live_video_stream = av_find_best_stream(
      g_live_format, AVMEDIA_TYPE_VIDEO, -1, -1, &decoder, 0);
  if (g_live_video_stream < 0 || decoder == nullptr) {
    DebugPuts("VyseTV: FFmpeg live input has no video stream");
    StopLiveDecoder();
    return false;
  }
  g_live_video_decoder = avcodec_alloc_context3(decoder);
  if (g_live_video_decoder == nullptr ||
      avcodec_parameters_to_context(
          g_live_video_decoder,
          g_live_format->streams[g_live_video_stream]->codecpar) < 0) {
    DebugPuts("VyseTV: FFmpeg video decoder context setup failed");
    StopLiveDecoder();
    return false;
  }
  g_live_video_decoder->thread_count = g_decode_threads;
  g_active_decoder.store(1, std::memory_order_release);
  // AROS exposes each display driver's decoder through gfx.hidd.  libva's
  // built-in AROS driver maps that interface to FFmpeg's VA-API device.  Give
  // the decoder the device when the display offers one; FFmpeg then chooses a
  // VA surface for supported codecs and silently retains its software format
  // when the active driver has no matching decoder.
  int hw_result = AVERROR(ENOSYS);
  if (std::strcmp(g_decode_preference, "software") != 0) {
    hw_result = av_hwdevice_ctx_create(
        &g_live_hw_device, AV_HWDEVICE_TYPE_VAAPI, nullptr, nullptr, 0);
  }
  if (hw_result >= 0 && g_live_hw_device != nullptr) {
    g_live_video_decoder->hw_device_ctx = av_buffer_ref(g_live_hw_device);
    DebugPuts("VyseTV: live decoder VA-API device opened through gfx.hidd");
  } else {
    char detail[AV_ERROR_MAX_STRING_SIZE] = {};
    av_strerror(hw_result, detail, sizeof(detail));
    DebugPrintf("VyseTV: live decoder hardware unavailable (%s); using software\n",
                detail);
    av_buffer_unref(&g_live_hw_device);
  }
  if (avcodec_open2(g_live_video_decoder, decoder, nullptr) < 0) {
    DebugPuts("VyseTV: FFmpeg video decoder could not open");
    StopLiveDecoder();
    return false;
  }
  g_live_frame = av_frame_alloc();
  g_live_transfer_frame = av_frame_alloc();
  g_live_packet = av_packet_alloc();
  if (g_live_frame == nullptr || g_live_transfer_frame == nullptr ||
      g_live_packet == nullptr) {
    DebugPuts("VyseTV: FFmpeg live frame allocation failed");
    StopLiveDecoder();
    return false;
  }

  const AVCodec* audio_decoder = nullptr;
  g_live_audio_stream = av_find_best_stream(
      g_live_format, AVMEDIA_TYPE_AUDIO, -1, -1, &audio_decoder, 0);
  if (g_live_audio_stream >= 0 && audio_decoder != nullptr) {
    g_live_audio_decoder = avcodec_alloc_context3(audio_decoder);
    if (g_live_audio_decoder != nullptr &&
        avcodec_parameters_to_context(
            g_live_audio_decoder,
            g_live_format->streams[g_live_audio_stream]->codecpar) >= 0) {
      g_live_audio_decoder->thread_count = 1;
      if (avcodec_open2(g_live_audio_decoder, audio_decoder, nullptr) >= 0) {
        g_live_audio_frame = av_frame_alloc();
        AVChannelLayout output_layout = AV_CHANNEL_LAYOUT_STEREO;
        if (g_live_audio_frame != nullptr &&
            swr_alloc_set_opts2(
                &g_live_resampler, &output_layout, AV_SAMPLE_FMT_S16, 48000,
                &g_live_audio_decoder->ch_layout,
                g_live_audio_decoder->sample_fmt,
                g_live_audio_decoder->sample_rate, 0, nullptr) >= 0 &&
            swr_init(g_live_resampler) >= 0 && InitializeLiveAudio()) {
          DebugPrintf("VyseTV: live audio opened: %s %d Hz\n",
                      audio_decoder->name, g_live_audio_decoder->sample_rate);
        } else {
          StopLiveAudio();
          if (g_live_resampler != nullptr) {
            swr_free(&g_live_resampler);
          }
          if (g_live_audio_frame != nullptr) {
            av_frame_free(&g_live_audio_frame);
          }
          avcodec_free_context(&g_live_audio_decoder);
          g_live_audio_stream = -1;
          DebugPuts("VyseTV: live audio unavailable; continuing video");
        }
      } else {
        avcodec_free_context(&g_live_audio_decoder);
        g_live_audio_stream = -1;
      }
    } else {
      avcodec_free_context(&g_live_audio_decoder);
      g_live_audio_stream = -1;
    }
  }
  DebugPrintf("VyseTV: native FFmpeg live playback opened: %s (%s %dx%d)\n",
              uri, decoder->name, g_live_video_decoder->width,
              g_live_video_decoder->height);
  return true;
}

void RenderLiveDecoderFrame() {
  if (g_live_format == nullptr || g_live_video_decoder == nullptr ||
      g_live_packet == nullptr || g_live_frame == nullptr) {
    return;
  }
  ReclaimLiveAudio();
  // Consume through the next video frame instead of tying network throughput
  // to Flutter's roughly 60 Hz platform tick.  The old 24-packet ceiling
  // limited an MPEG-TS input to about 2.17 Mbit/s (24 * 188 * 8 * 60), so a
  // clean 2.2 Mbit/s SD channel already fell behind and ordinary HD channels
  // lost most of their transport packets.  A live source normally reaches a
  // frame every 33-42 ms; keep a high corruption guard so malformed input
  // cannot monopolize the platform task forever.
  for (int packet_count = 0; packet_count < 1024; ++packet_count) {
    int result = avcodec_receive_frame(g_live_video_decoder, g_live_frame);
    if (result == 0) {
      AVFrame* display_frame = g_live_frame;
      if (g_live_frame->format == AV_PIX_FMT_VAAPI) {
        av_frame_unref(g_live_transfer_frame);
        const int transfer_result =
            av_hwframe_transfer_data(g_live_transfer_frame, g_live_frame, 0);
        if (transfer_result < 0) {
          char detail[AV_ERROR_MAX_STRING_SIZE] = {};
          av_strerror(transfer_result, detail, sizeof(detail));
          DebugPrintf("VyseTV: VA-API frame readback failed: %s\n", detail);
          av_frame_unref(g_live_frame);
          return;
        }
        display_frame = g_live_transfer_frame;
        if (!g_live_hardware_decode) {
          g_live_hardware_decode = true;
          g_active_decoder.store(2, std::memory_order_release);
          g_live_decoder_logged = true;
          DebugPrintf("VyseTV: decoder active stream=%s codec=%s "
                      "path=VA-API/gfx.hidd-copy %dx%d -> %s\n",
                      g_active_stream_uri.c_str(),
                      g_live_video_decoder->codec != nullptr
                          ? g_live_video_decoder->codec->name
                          : "unknown",
                      g_live_frame->width, g_live_frame->height,
                      av_get_pix_fmt_name(
                          static_cast<AVPixelFormat>(display_frame->format)));
        }
      } else if (!g_live_decoder_logged) {
        g_live_decoder_logged = true;
        DebugPrintf("VyseTV: decoder active stream=%s codec=%s "
                    "path=software format=%s\n",
                    g_active_stream_uri.c_str(),
                    g_live_video_decoder->codec != nullptr
                        ? g_live_video_decoder->codec->name
                        : "unknown",
                    av_get_pix_fmt_name(
                        static_cast<AVPixelFormat>(display_frame->format)));
      }
      const uint32_t width = InnerWidth();
      const uint32_t height = InnerHeight();
      const size_t stride = static_cast<size_t>(width) * 4;
      const size_t size = stride * height;
      ObtainSemaphore(&g_surface_lock);
      if (EnsureSurfaceBuffer(&g_video_pixels, &g_video_capacity, size)) {
        g_live_scaler = sws_getCachedContext(
            g_live_scaler, display_frame->width, display_frame->height,
            static_cast<AVPixelFormat>(display_frame->format), width, height,
            AV_PIX_FMT_BGRA, SWS_BILINEAR, nullptr, nullptr, nullptr);
        if (g_live_scaler != nullptr) {
          uint8_t* destination[] = {g_video_pixels};
          int destination_stride[] = {static_cast<int>(stride)};
          sws_scale(g_live_scaler, display_frame->data,
                    display_frame->linesize, 0, display_frame->height,
                    destination, destination_stride);
          g_video_width = width;
          g_video_height = height;
          g_video_flipped = false;
          if (!g_flutter_gpu_renderer) {
            DrawComposedLocked();
          }
          ++g_live_decoded_frames;
          if (g_debug && (g_live_decoded_frames == 1 ||
                          g_live_decoded_frames % 250 == 0)) {
            DebugPrintf("VyseTV: decoded live frame %llu input=%llu packets "
                        "%llu bytes audio=%llu frames/%llu samples\n",
                        static_cast<unsigned long long>(
                            g_live_decoded_frames),
                        static_cast<unsigned long long>(g_live_input_packets),
                        static_cast<unsigned long long>(g_live_input_bytes),
                        static_cast<unsigned long long>(g_live_audio_frames),
                        static_cast<unsigned long long>(g_live_audio_samples));
          }
        }
      }
      ReleaseSemaphore(&g_surface_lock);
      MarkVideoTextureFrameAvailable();
      av_frame_unref(g_live_transfer_frame);
      av_frame_unref(g_live_frame);
      return;
    }
    if (result != AVERROR(EAGAIN) && result != AVERROR_EOF) {
      return;
    }
    av_packet_unref(g_live_packet);
    result = av_read_frame(g_live_format, g_live_packet);
    if (result < 0) {
      return;
    }
    ++g_live_input_packets;
    if (g_live_packet->size > 0) {
      g_live_input_bytes += static_cast<uint64_t>(g_live_packet->size);
    }
    if (g_live_packet->stream_index == g_live_video_stream) {
      avcodec_send_packet(g_live_video_decoder, g_live_packet);
    } else if (g_live_packet->stream_index == g_live_audio_stream &&
               g_live_audio_decoder != nullptr &&
               g_live_audio_frame != nullptr &&
               g_live_resampler != nullptr) {
      avcodec_send_packet(g_live_audio_decoder, g_live_packet);
      while (avcodec_receive_frame(g_live_audio_decoder,
                                   g_live_audio_frame) == 0) {
        LiveAudioSlot* slot = AcquireLiveAudioSlot();
        if (slot != nullptr) {
          uint8_t* output[] = {static_cast<uint8_t*>(slot->data)};
          const int converted = swr_convert(
              g_live_resampler, output, kLiveAudioFrames,
              const_cast<const uint8_t**>(g_live_audio_frame->extended_data),
              g_live_audio_frame->nb_samples);
          if (converted > 0) {
            ++g_live_audio_frames;
            if (g_debug && (g_live_audio_frames <= 4 ||
                            g_live_audio_frames % 100 == 0)) {
              const auto* samples = static_cast<const int16_t*>(slot->data);
              int peak = 0;
              uint64_t absolute_sum = 0;
              for (int index = 0; index < converted * 2; ++index) {
                const int value = samples[index] < 0 ? -samples[index]
                                                     : samples[index];
                peak = std::max(peak, value);
                absolute_sum += static_cast<uint64_t>(value);
              }
              DebugPrintf(
                  "VyseTV: decoded audio frame=%llu samples=%ld peak=%ld "
                  "meanabs=%llu\n",
                  static_cast<unsigned long long>(g_live_audio_frames),
                  static_cast<long>(converted), static_cast<long>(peak),
                  static_cast<unsigned long long>(
                      absolute_sum / static_cast<uint64_t>(converted * 2)));
            }
            SubmitLiveAudio(slot, converted);
          }
        }
        av_frame_unref(g_live_audio_frame);
      }
    }
  }
}

bool StartPlayer(const char* uri) {
  StopPlayer();
  if (!g_network_mpv && (std::strncmp(uri, "http://", 7) == 0 ||
                         std::strncmp(uri, "https://", 8) == 0)) {
    return StartLiveDecoder(uri);
  }
  g_mpv = mpv_create();
  if (g_mpv == nullptr) {
    return false;
  }
  mpv_set_option_string(g_mpv, "terminal", "no");
  g_active_stream_uri = uri != nullptr ? uri : "";
  // Debug launches are the native media-engine trace path.  Keep normal
  // launches silent, but retain every libmpv/FFmpeg decision when diagnostics
  // are requested so a network or decoder stall can be followed end to end.
  mpv_request_log_messages(g_mpv, g_debug ? "info" : "warn");
  mpv_set_option_string(g_mpv, "vo", "libmpv");
  // "automatic" decodes in software for now.  Measured on an RX 9060 XT:
  // with the UI rendering on the same GPU every decoder submission takes
  // 8-12 ms (under 1 ms when the decoder has the GPU alone), so copy-back
  // decoding of 480p30 H.264 falls behind real time, while software decoding
  // stays in sync.  "hardware" still selects it.
  // Copy mode works with both the OpenGL renderer and the software fallback:
  // decode stays in the display driver, then libmpv copies the frame into its
  // normal renderer.  This avoids assuming Linux DRM/DMABUF interop on AROS.
  mpv_set_option_string(g_mpv, "hwdec",
                        std::strcmp(g_decode_preference, "software") == 0
                            ? "no"
                            : (std::strcmp(g_decode_preference, "hardware") == 0
                                   ? "vaapi-copy"
                                   : "no"));
  mpv_set_option_string(g_mpv, "hwdec-codecs", "all");
  StatusPrintf("VyseTV: decoder requested stream=%s engine=libmpv policy=%s "
              "threads=%ld\n",
              g_active_stream_uri.c_str(), g_decode_preference,
              static_cast<long>(g_decode_threads));
  // Let FFmpeg use the machine by default.  The old forced value of one
  // saturated a single DUT core on 720p60 MPEG-2 while every other core sat
  // idle.  --decode-threads=1 remains available for reproducing the older
  // H.264 SMP corruption report.
  // Left to itself FFmpeg starts a worker per CPU; its workers are placed
  // on the upper half of the CPUs less the renderer's, so ask for that many.
  int decode_thread_count = g_decode_threads;
  if (decode_thread_count == 0 && av_cpu_count() >= 8) {
    decode_thread_count = av_cpu_count() / 2 - 1;
  }
  char decode_threads[8];
  std::snprintf(decode_threads, sizeof(decode_threads), "%d",
                decode_thread_count);
  mpv_set_option_string(g_mpv, "vd-lavc-threads", decode_threads);
  const bool generated = std::strncmp(uri, "vyse-demo://", 12) == 0;
  if (generated) {
    mpv_set_option_string(g_mpv, "loop-file", "inf");
    mpv_set_option_string(g_mpv, "ao", "null");
    mpv_set_option_string(g_mpv, "demuxer", "rawvideo");
    mpv_set_option_string(g_mpv, "demuxer-rawvideo-w", "320");
    mpv_set_option_string(g_mpv, "demuxer-rawvideo-h", "180");
    mpv_set_option_string(g_mpv, "demuxer-rawvideo-mp-format", "rgba");
    mpv_set_option_string(g_mpv, "demuxer-rawvideo-fps", "30");
  } else {
    mpv_set_option_string(g_mpv, "ao", "ahi");
  }
  if (std::strncmp(uri, "http://", 7) == 0 ||
      std::strncmp(uri, "https://", 8) == 0) {
    // A live stream arrives no faster than it plays: start with a reserve,
    // and after running dry wait for one again instead of stuttering.
    mpv_set_option_string(g_mpv, "cache", "yes");
    mpv_set_option_string(g_mpv, "cache-pause", "yes");
    mpv_set_option_string(g_mpv, "cache-pause-initial", "yes");
    mpv_set_option_string(g_mpv, "cache-pause-wait", "3.0");
    mpv_set_option_string(g_mpv, "demuxer-readahead-secs", "6");
  }
  if (mpv_stream_cb_add_ro(g_mpv, "vyse-demo", &g_video_stream, VideoOpen) <
          0 ||
      mpv_initialize(g_mpv) < 0) {
    return false;
  }
  g_active_decoder.store(1, std::memory_order_release);
  mpv_observe_property(g_mpv, 1, "hwdec-current", MPV_FORMAT_STRING);
  g_video_native_width.store(0, std::memory_order_release);
  g_video_native_height.store(0, std::memory_order_release);
  mpv_observe_property(g_mpv, 2, "dwidth", MPV_FORMAT_INT64);
  mpv_observe_property(g_mpv, 3, "dheight", MPV_FORMAT_INT64);

  g_gl_renderer = false;
  g_gpu_frame_presented = false;
  g_mpv_renderer = nullptr;
  g_video_gl = g_flutter_gpu_renderer && g_hardware_gpu &&
               g_video_gl_allowed && VideoGlOnRenderThread(true);
  if (g_video_gl) {
    // made on Flutter's render thread
  } else if (!g_flutter_gpu_renderer && g_egl_context != EGL_NO_CONTEXT &&
      eglMakeCurrent(g_egl_display, g_egl_surface, g_egl_surface,
                     g_egl_context)) {
    mpv_opengl_init_params gl_init = {
        .get_proc_address = GetGlProcAddress,
        .get_proc_address_ctx = nullptr,
    };
    const char* gl_api = MPV_RENDER_API_TYPE_OPENGL;
    mpv_render_param gl_params[] = {
        {MPV_RENDER_PARAM_API_TYPE, const_cast<char*>(gl_api)},
        {MPV_RENDER_PARAM_OPENGL_INIT_PARAMS, &gl_init},
        {MPV_RENDER_PARAM_INVALID, nullptr},
    };
    g_gl_renderer =
        mpv_render_context_create(&g_mpv_renderer, g_mpv, gl_params) >= 0;
  }
  if (!g_gl_renderer && !g_video_gl) {
    const char* sw_api = MPV_RENDER_API_TYPE_SW;
    mpv_render_param sw_params[] = {
        {MPV_RENDER_PARAM_API_TYPE, const_cast<char*>(sw_api)},
        {MPV_RENDER_PARAM_INVALID, nullptr},
    };
    if (mpv_render_context_create(&g_mpv_renderer, g_mpv, sw_params) < 0) {
      return false;
    }
  }
  if (!g_gl_renderer && !g_video_gl && g_flutter_gpu_renderer) {
    StartRenderThread();
  }
  mpv_set_wakeup_callback(g_mpv, WakePlayer, nullptr);
  mpv_render_context_set_update_callback(g_mpv_renderer, WakeRenderer,
                                         nullptr);
  const char* load[] = {"loadfile", uri, nullptr};
  if (mpv_command(g_mpv, load) < 0) {
    return false;
  }
  StatusPrintf("VyseTV: native libmpv %s playback started: %s\n",
              g_video_gl
                  ? "GPU-rendered"
                  : g_gl_renderer
                        ? (g_hardware_gpu ? "hardware-GPU OpenGL"
                                          : "software OpenGL")
                        : "CPU-buffered software",
              uri);
  return true;
}

uint64_t g_render_calls = 0;
int64_t g_render_us = 0;
int64_t g_render_max_us = 0;

// libmpv hands out a frame at the moment it is due and waits 200 ms for it
// to be rendered before giving it up.  The platform loop also runs Flutter's
// tasks and the window's messages and cannot answer that fast, so the
// software renderer has a thread of its own: it renders into a second buffer
// and swaps it with the one the Flutter texture reads.
pthread_t g_render_thread;
bool g_render_thread_running = false;
pthread_mutex_t g_render_mutex = PTHREAD_MUTEX_INITIALIZER;
pthread_cond_t g_render_cond = PTHREAD_COND_INITIALIZER;
bool g_render_wake = false;
bool g_render_quit = false;
uint8_t* g_video_back = nullptr;
size_t g_video_back_capacity = 0;

void* RenderThreadMain(void*) {
  for (;;) {
    pthread_mutex_lock(&g_render_mutex);
    while (!g_render_wake && !g_render_quit) {
      pthread_cond_wait(&g_render_cond, &g_render_mutex);
    }
    const bool quit = g_render_quit;
    g_render_wake = false;
    pthread_mutex_unlock(&g_render_mutex);
    if (quit) {
      break;
    }
    if ((mpv_render_context_update(g_mpv_renderer) &
         MPV_RENDER_UPDATE_FRAME) == 0) {
      continue;
    }
    const uint32_t width = InnerWidth();
    const uint32_t height = InnerHeight();
    size_t stride = static_cast<size_t>(width) * 4;
    const size_t size = stride * height;
    if (width == 0 || height == 0 ||
        !EnsureSurfaceBuffer(&g_video_back, &g_video_back_capacity, size)) {
      continue;
    }
    const int64_t start_us = mpv_get_time_us(g_mpv);
    int dimensions[] = {static_cast<int>(width), static_cast<int>(height)};
    const char* format = "bgra";
    mpv_render_param render_params[] = {
        {MPV_RENDER_PARAM_SW_SIZE, dimensions},
        {MPV_RENDER_PARAM_SW_FORMAT, const_cast<char*>(format)},
        {MPV_RENDER_PARAM_SW_STRIDE, &stride},
        {MPV_RENDER_PARAM_SW_POINTER, g_video_back},
        {MPV_RENDER_PARAM_INVALID, nullptr},
    };
    if (mpv_render_context_render(g_mpv_renderer, render_params) >= 0) {
      ObtainSemaphore(&g_surface_lock);
      std::swap(g_video_pixels, g_video_back);
      std::swap(g_video_capacity, g_video_back_capacity);
      g_video_width = width;
      g_video_height = height;
      g_video_flipped = false;
      ReleaseSemaphore(&g_surface_lock);
      MarkVideoTextureFrameAvailable();
    }
    const int64_t taken = mpv_get_time_us(g_mpv) - start_us;
    ++g_render_calls;
    g_render_us += taken;
    g_render_max_us = std::max(g_render_max_us, taken);
  }
  return nullptr;
}

void StartRenderThread() {
  g_render_wake = false;
  g_render_quit = false;
  // AROS keeps a thread on its creator's CPU; this one must not share the
  // platform loop's.
  pthread_attr_t attributes;
  bool placed = false;
  const int cpus = av_cpu_count();
  if (cpus > 1 && pthread_attr_init(&attributes) == 0) {
    cpu_set_t set;
    CPU_ZERO(&set);
    CPU_SET(cpus - 1, &set);
    if (pthread_attr_setaffinity_np(&attributes, sizeof(set), &set) == 0) {
      placed = pthread_create(&g_render_thread, &attributes, RenderThreadMain,
                              nullptr) == 0;
    }
    pthread_attr_destroy(&attributes);
  }
  g_render_thread_running =
      placed ||
      pthread_create(&g_render_thread, nullptr, RenderThreadMain, nullptr) ==
          0;
}

void StopRenderThread() {
  if (!g_render_thread_running) {
    return;
  }
  pthread_mutex_lock(&g_render_mutex);
  g_render_quit = true;
  pthread_cond_signal(&g_render_cond);
  pthread_mutex_unlock(&g_render_mutex);
  pthread_join(g_render_thread, nullptr);
  g_render_thread_running = false;
  ObtainSemaphore(&g_surface_lock);
  if (g_video_back != nullptr) {
    FreeVec(g_video_back);
    g_video_back = nullptr;
    g_video_back_capacity = 0;
  }
  ReleaseSemaphore(&g_surface_lock);
}

void RenderPlayerFrame() {
  if (g_mpv_renderer == nullptr || g_render_thread_running ||
      g_video_gl) {
    return;
  }
  const int64_t render_start_us = mpv_get_time_us(g_mpv);
  struct RenderTimer {
    int64_t start;
    ~RenderTimer() {
      const int64_t taken = mpv_get_time_us(g_mpv) - start;
      ++g_render_calls;
      g_render_us += taken;
      g_render_max_us = std::max(g_render_max_us, taken);
    }
  } render_timer{render_start_us};
  mpv_render_context_update(g_mpv_renderer);
  const uint32_t width = InnerWidth();
  const uint32_t height = InnerHeight();
  size_t stride = static_cast<size_t>(width) * 4;
  const size_t size = stride * height;

  ObtainSemaphore(&g_surface_lock);
  bool rendered = false;
  if (g_gl_renderer &&
      eglMakeCurrent(g_egl_display, g_egl_surface, g_egl_surface,
                     g_egl_context)) {
      mpv_opengl_fbo fbo = {
          .fbo = 0,
          .w = static_cast<int>(width),
          .h = static_cast<int>(height),
          .internal_format = 0,
      };
      int flip = 1;
      mpv_render_param render_params[] = {
          {MPV_RENDER_PARAM_OPENGL_FBO, &fbo},
          {MPV_RENDER_PARAM_FLIP_Y, &flip},
          {MPV_RENDER_PARAM_INVALID, nullptr},
      };
      if (mpv_render_context_render(g_mpv_renderer, render_params) >= 0) {
        rendered = eglSwapBuffers(g_egl_display, g_egl_surface);
        if (rendered) {
          mpv_render_context_report_swap(g_mpv_renderer);
          g_gpu_frame_presented = true;
          PrepareUiArgbLocked();
          DrawGpuOverlayLocked();
        }
      }
  } else if (EnsureSurfaceBuffer(&g_video_pixels, &g_video_capacity, size)) {
      int dimensions[] = {static_cast<int>(width), static_cast<int>(height)};
      const char* format = "bgra";
      mpv_render_param render_params[] = {
          {MPV_RENDER_PARAM_SW_SIZE, dimensions},
          {MPV_RENDER_PARAM_SW_FORMAT, const_cast<char*>(format)},
          {MPV_RENDER_PARAM_SW_STRIDE, &stride},
          {MPV_RENDER_PARAM_SW_POINTER, g_video_pixels},
          {MPV_RENDER_PARAM_INVALID, nullptr},
      };
      rendered =
          mpv_render_context_render(g_mpv_renderer, render_params) >= 0;
      g_video_flipped = false;
    if (rendered) {
      g_video_width = width;
      g_video_height = height;
      if (!g_flutter_gpu_renderer) {
        DrawComposedLocked();
      }
    }
  }
  ReleaseSemaphore(&g_surface_lock);
  if (rendered) {
    MarkVideoTextureFrameAvailable();
  }
}

void DrainPlayerEvents() {
  if (g_mpv == nullptr) {
    return;
  }
  // Every few seconds, the figures that tell smooth playback from a player
  // that is falling behind.
  static int64_t next_status_us = 0;
  const int64_t now_us = mpv_get_time_us(g_mpv);
  if (now_us >= next_status_us) {
    next_status_us = now_us + 5000000;
    double avsync = 0.0;
    double cache = 0.0;
    int64_t vo_drops = 0;
    int64_t decoder_drops = 0;
    int64_t mistimed = 0;
    if (mpv_get_property(g_mpv, "avsync", MPV_FORMAT_DOUBLE, &avsync) >= 0) {
      mpv_get_property(g_mpv, "demuxer-cache-duration", MPV_FORMAT_DOUBLE,
                       &cache);
      mpv_get_property(g_mpv, "frame-drop-count", MPV_FORMAT_INT64, &vo_drops);
      mpv_get_property(g_mpv, "decoder-frame-drop-count", MPV_FORMAT_INT64,
                       &decoder_drops);
      mpv_get_property(g_mpv, "mistimed-frame-count", MPV_FORMAT_INT64,
                       &mistimed);
      double audio_pts = 0.0, time_pos = 0.0, vf_fps = 0.0, speed = 0.0;
      mpv_get_property(g_mpv, "audio-pts", MPV_FORMAT_DOUBLE, &audio_pts);
      mpv_get_property(g_mpv, "time-pos", MPV_FORMAT_DOUBLE, &time_pos);
      mpv_get_property(g_mpv, "estimated-vf-fps", MPV_FORMAT_DOUBLE, &vf_fps);
      mpv_get_property(g_mpv, "audio-speed-correction", MPV_FORMAT_DOUBLE,
                       &speed);
      StatusPrintf("VyseTV: clocks wall=%.1f s audio-pts=%.2f time-pos=%.2f "
                   "vf-fps=%.1f audio-speed=%.3f\n",
                   now_us / 1e6, audio_pts, time_pos, vf_fps, speed);
      StatusPrintf("VyseTV: playback avsync=%+.3f s cache=%.1f s dropped "
                   "vo=%lld decoder=%lld mistimed=%lld renders=%llu "
                   "avg=%lld us max=%lld us\n",
                   avsync, cache, static_cast<long long>(vo_drops),
                   static_cast<long long>(decoder_drops),
                   static_cast<long long>(mistimed),
                   static_cast<unsigned long long>(g_render_calls),
                   static_cast<long long>(
                       g_render_calls ? g_render_us / (int64_t)g_render_calls
                                      : 0),
                   static_cast<long long>(g_render_max_us));
      g_render_calls = 0;
      g_render_us = 0;
      g_render_max_us = 0;
    }
  }
  for (;;) {
    mpv_event* event = mpv_wait_event(g_mpv, 0);
    if (event->event_id == MPV_EVENT_NONE) {
      break;
    }
    if (event->event_id == MPV_EVENT_END_FILE) {
      auto* end = static_cast<mpv_event_end_file*>(event->data);
      StatusPrintf("VyseTV: libmpv end-file reason=%d error=%d\n", end->reason,
                  end->error);
    } else if (event->event_id == MPV_EVENT_LOG_MESSAGE) {
      auto* log = static_cast<mpv_event_log_message*>(event->data);
      if (std::strstr(log->text, "cc_dec:") != nullptr) {
        continue;
      }
      if (log->log_level <= MPV_LOG_LEVEL_WARN) {
        StatusPrintf("[libmpv:%s:%s] %s", log->prefix, log->level, log->text);
      } else {
        DebugPrintf("[libmpv:%s:%s] %s", log->prefix, log->level, log->text);
      }
    } else if (event->event_id == MPV_EVENT_PROPERTY_CHANGE) {
      auto* property = static_cast<mpv_event_property*>(event->data);
      if (property != nullptr && property->name != nullptr &&
          property->format == MPV_FORMAT_INT64 && property->data != nullptr) {
        const int64_t value = *static_cast<int64_t*>(property->data);
        if (value > 0 && value <= 8192) {
          if (std::strcmp(property->name, "dwidth") == 0) {
            g_video_native_width.store(static_cast<uint32_t>(value),
                                       std::memory_order_release);
          } else if (std::strcmp(property->name, "dheight") == 0) {
            g_video_native_height.store(static_cast<uint32_t>(value),
                                        std::memory_order_release);
          }
        }
      }
      if (property != nullptr && property->name != nullptr &&
          std::strcmp(property->name, "hwdec-current") == 0 &&
          property->format == MPV_FORMAT_STRING && property->data != nullptr) {
        const char* value = *static_cast<char**>(property->data);
        const bool hardware = value != nullptr && value[0] != '\0' &&
                              std::strcmp(value, "no") != 0;
        g_active_decoder.store(hardware ? 2 : 1, std::memory_order_release);
        char* codec = mpv_get_property_string(g_mpv, "video-codec");
        StatusPrintf("VyseTV: decoder active stream=%s codec=%s path=%s "
                    "mpv-hwdec=%s\n",
                    g_active_stream_uri.c_str(),
                    codec != nullptr && codec[0] != '\0' ? codec : "unknown",
                    hardware ? "hardware-copy" : "software",
                    hardware ? value : "no");
        mpv_free(codec);
      }
    }
  }
}

void StopPlayer() {
  StopLiveDecoder();
  if (g_mpv_renderer != nullptr) {
    mpv_render_context_set_update_callback(g_mpv_renderer, nullptr, nullptr);
    StopRenderThread();
    if (g_video_gl) {
      g_video_gl = false;
      VideoGlOnRenderThread(false);
    }
    if (g_mpv_renderer != nullptr) {
      mpv_render_context_free(g_mpv_renderer);
      g_mpv_renderer = nullptr;
    }
  }
  g_gl_renderer = false;
  g_gpu_frame_presented = false;
  g_active_stream_uri.clear();
  if (g_mpv != nullptr) {
    mpv_terminate_destroy(g_mpv);
    g_mpv = nullptr;
  }
  g_active_decoder.store(0, std::memory_order_release);
}

void FfmpegLogCallback(void*, int level, const char* format, va_list args) {
  if (!g_debug || level > AV_LOG_DEBUG) return;
  char message[768] = {};
  std::vsnprintf(message, sizeof(message), format, args);
  DebugPrintf("[FFmpeg] %s", message);
}

std::vector<uint8_t> NativeFetch(const uint8_t* address, size_t size) {
  constexpr size_t kMaximumResponse = 64 * 1024 * 1024;
  const std::string url(reinterpret_cast<const char*>(address), size);
  constexpr char kHttp[] = "http://";
  constexpr char kHttps[] = "https://";
  if (url.compare(0, sizeof(kHttps) - 1, kHttps) == 0) {
    if (!g_ffmpeg_network_scope.Initialize()) {
      const std::string message = "ERR\nbsdsocket.library is unavailable";
      return std::vector<uint8_t>(message.begin(), message.end());
    }
    if (g_debug) {
      av_log_set_level(AV_LOG_DEBUG);
      av_log_set_callback(FfmpegLogCallback);
    }
    avformat_network_init();
    AVIOContext* input = nullptr;
    const int open_result =
        avio_open2(&input, url.c_str(), AVIO_FLAG_READ, nullptr, nullptr);
    if (open_result < 0 || input == nullptr) {
      char detail[AV_ERROR_MAX_STRING_SIZE] = {};
      av_strerror(open_result, detail, sizeof(detail));
      const std::string message =
          std::string("ERR\nSecure network request failed: ") + detail;
      return std::vector<uint8_t>(message.begin(), message.end());
    }
    std::vector<uint8_t> response{'O', 'K', '\n'};
    uint8_t buffer[16384];
    int count = 0;
    while ((count = avio_read(input, buffer, sizeof(buffer))) > 0) {
      if (response.size() + static_cast<size_t>(count) >
          kMaximumResponse + 3) {
        avio_closep(&input);
        const std::string message = "ERR\nResponse exceeds 64 MiB";
        return std::vector<uint8_t>(message.begin(), message.end());
      }
      response.insert(response.end(), buffer, buffer + count);
    }
    avio_closep(&input);
    if (count < 0 && count != AVERROR_EOF) {
      char detail[AV_ERROR_MAX_STRING_SIZE] = {};
      av_strerror(count, detail, sizeof(detail));
      const std::string message =
          std::string("ERR\nSecure network read failed: ") + detail;
      return std::vector<uint8_t>(message.begin(), message.end());
    }
    return response;
  }
  if (url.compare(0, sizeof(kHttp) - 1, kHttp) != 0) {
    const std::string message = "ERR\nOnly HTTP and HTTPS URLs are supported";
    return std::vector<uint8_t>(message.begin(), message.end());
  }

  const size_t authority_start = sizeof(kHttp) - 1;
  const size_t path_start = url.find('/', authority_start);
  std::string authority = url.substr(
      authority_start, path_start == std::string::npos
                           ? std::string::npos
                           : path_start - authority_start);
  const std::string path =
      path_start == std::string::npos ? "/" : url.substr(path_start);
  unsigned port = 80;
  const size_t port_separator = authority.rfind(':');
  if (port_separator != std::string::npos) {
    port = static_cast<unsigned>(
        std::strtoul(authority.c_str() + port_separator + 1, nullptr, 10));
    authority.resize(port_separator);
  }
  if (authority.empty() || port == 0 || port > 65535) {
    const std::string message = "ERR\nInvalid HTTP URL";
    return std::vector<uint8_t>(message.begin(), message.end());
  }

  VyseSocketBase = OpenLibrary("bsdsocket.library", 4);
  if (VyseSocketBase == nullptr) {
    const std::string message = "ERR\nbsdsocket.library is unavailable";
    return std::vector<uint8_t>(message.begin(), message.end());
  }
  ULONG address_value = inet_addr(authority.c_str());
  if (address_value == INADDR_NONE) {
    const hostent* host = gethostbyname(authority.c_str());
    if (host == nullptr || host->h_addr_list == nullptr ||
        host->h_addr_list[0] == nullptr) {
      CloseLibrary(VyseSocketBase);
      VyseSocketBase = nullptr;
      const std::string message = "ERR\nHost lookup failed";
      return std::vector<uint8_t>(message.begin(), message.end());
    }
    std::memcpy(&address_value, host->h_addr_list[0], sizeof(address_value));
  }

  const int fd = socket(AF_INET, SOCK_STREAM, 0);
  sockaddr_in server = {};
  server.sin_len = sizeof(server);
  server.sin_family = AF_INET;
  server.sin_port = htons(static_cast<UWORD>(port));
  server.sin_addr.s_addr = address_value;
  if (fd < 0 || connect(fd, reinterpret_cast<sockaddr*>(&server),
                        sizeof(server)) != 0) {
    if (fd >= 0) CloseSocket(fd);
    CloseLibrary(VyseSocketBase);
    VyseSocketBase = nullptr;
    const std::string message = "ERR\nCould not connect to HTTP server";
    return std::vector<uint8_t>(message.begin(), message.end());
  }

  const std::string request = "GET " + path +
      " HTTP/1.0\r\nHost: " + authority +
      "\r\nUser-Agent: VyseTV-AROS/1.0\r\nConnection: close\r\n\r\n";
  size_t sent = 0;
  while (sent < request.size()) {
    const LONG count = send(fd, request.data() + sent, request.size() - sent, 0);
    if (count <= 0) break;
    sent += static_cast<size_t>(count);
  }

  std::vector<uint8_t> raw;
  uint8_t buffer[16384];
  for (;;) {
    const LONG count = recv(fd, buffer, sizeof(buffer), 0);
    if (count <= 0) break;
    if (raw.size() + static_cast<size_t>(count) > kMaximumResponse) {
      CloseSocket(fd);
      CloseLibrary(VyseSocketBase);
      VyseSocketBase = nullptr;
      const std::string message = "ERR\nResponse exceeds 64 MiB";
      return std::vector<uint8_t>(message.begin(), message.end());
    }
    raw.insert(raw.end(), buffer, buffer + count);
  }
  CloseSocket(fd);
  CloseLibrary(VyseSocketBase);
  VyseSocketBase = nullptr;

  static const uint8_t separator[] = {'\r', '\n', '\r', '\n'};
  const auto body = std::search(raw.begin(), raw.end(), std::begin(separator),
                                std::end(separator));
  const bool success = raw.size() >= 12 && raw[9] == '2';
  if (!success || body == raw.end()) {
    const std::string message = "ERR\nHTTP server returned an error";
    return std::vector<uint8_t>(message.begin(), message.end());
  }
  std::vector<uint8_t> response{'O', 'K', '\n'};
  response.insert(response.end(), body + sizeof(separator), raw.end());
  return response;
}

bool NativePathWritable(const uint8_t* path_bytes, size_t size) {
  std::string path(reinterpret_cast<const char*>(path_bytes), size);
  const size_t colon = path.find(':');
  if (colon != std::string::npos) {
    path.resize(colon + 1);
  }
  if (path.empty()) {
    return false;
  }
  const BPTR lock = Lock(path.c_str(), ACCESS_READ);
  if (lock == BNULL) {
    return false;
  }
  InfoData info{};
  // Match AROS Prefs semantics: persistent writes are only safe once the
  // backing volume is fully validated.  LiveCD media reports write-protected,
  // while a filesystem that is still validating must not be written either.
  const bool writable =
      Info(lock, &info) && info.id_DiskState == ID_VALIDATED;
  UnLock(lock);
  return writable;
}

bool SaveGraphicsPreference(const char* value) {
  static const char* const paths[] = {
      "ENVARC:VyseTV/graphics-backend", "PROGDIR:graphics-backend",
      "T:vysetv-graphics-backend"};
  static const char* const roots[] = {"ENVARC:", "PROGDIR:", "T:"};
  for (size_t index = 0; index < std::size(paths); ++index) {
    if (!NativePathWritable(reinterpret_cast<const uint8_t*>(roots[index]),
                            std::strlen(roots[index]))) {
      continue;
    }
    if (index == 0) {
      const BPTR directory = CreateDir("ENVARC:VyseTV");
      if (directory != BNULL) {
        UnLock(directory);
      }
    }
    FILE* output = std::fopen(paths[index], "w");
    if (output == nullptr) {
      continue;
    }
    const bool wrote_data = std::fprintf(output, "%s\n", value) > 0;
    const bool written = std::fclose(output) == 0 && wrote_data;
    if (written) {
      std::strcpy(g_graphics_preference, value);
      return true;
    }
  }
  return false;
}

#ifdef VYSE_WITH_CEF
#include "web_view.inc"
#endif

// Apps register themselves with a file of Key=Value lines each, named by
// their id, in ENVARC:VyseTV/Providers (or Providers beside the program).
// Nothing here knows any app by name.
constexpr const char* kAppDirectories[] = {"ENVARC:VyseTV/Providers",
                                           "PROGDIR:Providers"};

bool ValidAppId(const std::string& id) {
  if (id.empty() || id.size() > 30) {
    return false;
  }
  for (const char c : id) {
    if (!((c >= 'a' && c <= 'z') || (c >= '0' && c <= '9') || c == '-' ||
          c == '_')) {
      return false;
    }
  }
  return true;
}

bool ReadAppFile(const std::string& id, std::string* text) {
  for (const char* directory : kAppDirectories) {
    const std::string path = std::string(directory) + "/" + id;
    const BPTR input = Open(path.c_str(), MODE_OLDFILE);
    if (input == BNULL) continue;
    char buffer[2048];
    LONG length;
    text->clear();
    while ((length = Read(input, buffer, sizeof(buffer))) > 0 &&
           text->size() < 64 * 1024) {
      text->append(buffer, static_cast<size_t>(length));
    }
    Close(input);
    return true;
  }
  return false;
}

std::string ListApps() {
  std::string result;
  std::vector<std::string> seen;
  for (const char* directory : kAppDirectories) {
    const BPTR lock = Lock(directory, ACCESS_READ);
    if (lock == BNULL) continue;
    auto* info = static_cast<struct FileInfoBlock*>(
        AllocDosObject(DOS_FIB, nullptr));
    if (info != nullptr && Examine(lock, info)) {
      while (ExNext(lock, info)) {
        const std::string id(reinterpret_cast<const char*>(info->fib_FileName));
        if (info->fib_DirEntryType >= 0 || !ValidAppId(id) ||
            std::find(seen.begin(), seen.end(), id) != seen.end()) {
          continue;
        }
        std::string text;
        if (!ReadAppFile(id, &text)) continue;
        seen.push_back(id);
        result += "[" + id + "]\n";
        size_t start = 0;
        while (start < text.size()) {
          size_t end = text.find('\n', start);
          if (end == std::string::npos) end = text.size();
          std::string line = text.substr(start, end - start);
          if (!line.empty() && line.back() == '\r') line.pop_back();
          // what an app runs is nobody's business but the launcher's
          if (!line.empty() && line[0] != '[' && line[0] != ';' &&
              line.rfind("Command=", 0) != 0) {
            result += line + "\n";
          }
          start = end + 1;
        }
      }
    }
    if (info != nullptr) FreeDosObject(DOS_FIB, info);
    UnLock(lock);
  }
  return result;
}

std::string LaunchApp(const std::string& id) {
  std::string text;
  if (!ValidAppId(id) || !ReadAppFile(id, &text)) {
    return "ok=0\nerror=This app is not installed.\n";
  }
  std::string command;
  size_t start = 0;
  while (start < text.size()) {
    size_t end = text.find('\n', start);
    if (end == std::string::npos) end = text.size();
    if (text.compare(start, 8, "Command=") == 0) {
      command = text.substr(start + 8, end - start - 8);
      if (!command.empty() && command.back() == '\r') command.pop_back();
      break;
    }
    start = end + 1;
  }
#ifdef VYSE_WITH_CEF
  // An app with an address is shown inside the media center, unless its
  // file asks for a window of its own.
  std::string url;
  std::string agent;
  std::string platform;
  bool window = false;
  for (size_t at = 0; at < text.size();) {
    size_t end = text.find('\n', at);
    if (end == std::string::npos) end = text.size();
    std::string line = text.substr(at, end - at);
    if (!line.empty() && line.back() == '\r') line.pop_back();
    if (line.rfind("Url=", 0) == 0) url = line.substr(4);
    if (line.rfind("UserAgent=", 0) == 0) agent = line.substr(10);
    if (line.rfind("Platform=", 0) == 0) platform = line.substr(9);
    if (line == "Present=window") window = true;
    at = end + 1;
  }
  if (!url.empty() && !window && g_flutter_gpu_renderer) {
    if (WebOpen(url.c_str(), id.c_str(), agent.c_str(), platform.c_str())) {
      StatusPrintf("VyseTV: app %s opening inside: %s\n", id.c_str(),
                   url.c_str());
      return "ok=1\nembedded=1\n";
    }
    return "ok=0\nerror=Another app is still open.\n";
  }
#endif
  if (command.empty()) {
    return "ok=0\nerror=This app has nothing to start.\n";
  }
  const BPTR input = Open("NIL:", MODE_OLDFILE);
  const BPTR output = Open("NIL:", MODE_NEWFILE);
  const LONG result = SystemTags(
      reinterpret_cast<CONST_STRPTR>(command.c_str()), SYS_Asynch, TRUE,
      SYS_Input, reinterpret_cast<IPTR>(input), SYS_Output,
      reinterpret_cast<IPTR>(output), NP_StackSize, 1048576, TAG_DONE);
  StatusPrintf("VyseTV: app %s started: %s\n", id.c_str(),
               result == 0 ? "yes" : "no");
  if (result != 0) {
    // an asynchronous command that did not start leaves its files to us
    if (input != BNULL) Close(input);
    if (output != BNULL) Close(output);
    return "ok=0\nerror=The app could not be started.\n";
  }
  return "ok=1\n";
}

bool SaveDecodePreference(const char* name, const char* value) {
  const std::string paths[] = {
      std::string("ENVARC:VyseTV/") + name,
      std::string("PROGDIR:") + name,
      std::string("T:vysetv-") + name};
  static const char* const roots[] = {"ENVARC:", "PROGDIR:", "T:"};
  for (size_t index = 0; index < std::size(paths); ++index) {
    if (!NativePathWritable(reinterpret_cast<const uint8_t*>(roots[index]),
                            std::strlen(roots[index]))) {
      continue;
    }
    if (index == 0) {
      const BPTR directory = CreateDir("ENVARC:VyseTV");
      if (directory != BNULL) UnLock(directory);
    }
    const BPTR output = Open(paths[index].c_str(), MODE_NEWFILE);
    if (output == BNULL) continue;
    const LONG value_length = static_cast<LONG>(std::strlen(value));
    const bool wrote_data = Write(output, value, value_length) == value_length &&
                            Write(output, "\n", 1) == 1;
    Close(output);
    const bool written = wrote_data;
    if (written) return true;
  }
  return false;
}

void PlatformMessage(const FlutterPlatformMessage* message, void*) {
  constexpr char kChannel[] = "vysetv/player";
  constexpr char kHdhomerunChannel[] = "vysetv/hdhomerun";
  constexpr char kNetworkChannel[] = "vysetv/network";
  constexpr char kStorageChannel[] = "vysetv/storage";
  constexpr char kGraphicsChannel[] = "vysetv/graphics";
  constexpr char kDecodingChannel[] = "vysetv/decoding";
  constexpr char kWindowChannel[] = "vysetv/window";
  constexpr char kAppsChannel[] = "vysetv/apps";
  constexpr char kVideoChannel[] = "vysetv/video";
#ifdef VYSE_WITH_CEF
  // From the media center's keyboard to the page of the open app.
  if (message != nullptr && message->channel != nullptr &&
      std::strcmp(message->channel, "vysetv/web") == 0) {
    const std::string command(
        message->message != nullptr
            ? reinterpret_cast<const char*>(message->message)
            : "",
        message->message != nullptr ? message->message_size : 0);
    if (command.rfind("text:", 0) == 0) {
      WebType(command.substr(5));
    } else if (command == "key:backspace") {
      WebPress(0x08, 0x2a, 0);
    } else if (command == "key:enter") {
      WebPress(0x0d, 0x28, '\r');
    } else if (command == "key:tab") {
      WebPress(0x09, 0x2b, 0);
    } else if (command == "keyboard:close") {
      WebKeyboardPutAway();
    } else if (command == "close") {
      WebClose();
    }
    if (message->response_handle != nullptr) {
      FlutterEngineSendPlatformMessageResponse(
          g_engine, message->response_handle,
          reinterpret_cast<const uint8_t*>("ok=1\n"), 5);
    }
    return;
  }
#endif
  constexpr char kDiscover[] = "discover";
  constexpr char kPlay[] = "play-demo";
  constexpr char kPlayUri[] = "play-uri:";
  constexpr char kStop[] = "stop";
  if (message != nullptr && message->channel != nullptr &&
      std::strcmp(message->channel, kChannel) == 0) {
    if (message->message_size == sizeof(kPlay) - 1 &&
        std::memcmp(message->message, kPlay, sizeof(kPlay) - 1) == 0) {
      std::strcpy(g_pending_uri, "vyse-demo://pattern");
      g_start_player.store(true, std::memory_order_release);
      WakePlayer(nullptr);
    } else if (message->message_size > sizeof(kPlayUri) - 1 &&
               std::memcmp(message->message, kPlayUri,
                           sizeof(kPlayUri) - 1) == 0) {
      const size_t uri_size = std::min(
          message->message_size - (sizeof(kPlayUri) - 1),
          sizeof(g_pending_uri) - 1);
      std::memcpy(g_pending_uri,
                  message->message + (sizeof(kPlayUri) - 1), uri_size);
      g_pending_uri[uri_size] = '\0';
      g_start_player.store(true, std::memory_order_release);
      WakePlayer(nullptr);
    } else if (message->message_size == sizeof(kStop) - 1 &&
               std::memcmp(message->message, kStop, sizeof(kStop) - 1) == 0) {
      g_stop_player.store(true, std::memory_order_release);
      WakePlayer(nullptr);
    }
  }
  if (message != nullptr && message->channel != nullptr &&
      std::strcmp(message->channel, kHdhomerunChannel) == 0 &&
      message->message_size == sizeof(kDiscover) - 1 &&
      std::memcmp(message->message, kDiscover, sizeof(kDiscover) - 1) == 0) {
    const std::string response = NativeHdhomerunDiscover();
    if (message->response_handle != nullptr) {
      FlutterEngineSendPlatformMessageResponse(
          g_engine, message->response_handle,
          reinterpret_cast<const uint8_t*>(response.data()), response.size());
    }
    return;
  }
  if (message != nullptr && message->channel != nullptr &&
      std::strcmp(message->channel, kNetworkChannel) == 0 &&
      message->message != nullptr && message->message_size != 0) {
    DebugPrintf("VyseTV: native fetch scheme=%s bytes=%lu\n",
                message->message_size >= 8 &&
                        std::memcmp(message->message, "https://", 8) == 0
                    ? "https"
                    : "http",
                static_cast<unsigned long>(message->message_size));
    const std::vector<uint8_t> response =
        NativeFetch(message->message, message->message_size);
    if (message->response_handle != nullptr) {
      FlutterEngineSendPlatformMessageResponse(
          g_engine, message->response_handle, response.data(), response.size());
    }
    return;
  }
  if (message != nullptr && message->channel != nullptr &&
      std::strcmp(message->channel, kGraphicsChannel) == 0) {
    std::string response;
    if (message->message != nullptr && message->message_size > 4 &&
        std::memcmp(message->message, "set:", 4) == 0) {
      std::string value(reinterpret_cast<const char*>(message->message + 4),
                        message->message_size - 4);
      const bool valid = value == "automatic" || value == "opengl" ||
                         value == "software";
      response = valid && SaveGraphicsPreference(value.c_str())
                     ? "saved=1\n"
                     : "saved=0\n";
    }
    const char* active = g_flutter_gpu_renderer ? "OpenGL" : "Software";
    response += "selected=";
    response += g_graphics_preference;
    response += "\nactive=";
    response += active;
    response += "\nrenderer=";
    response += g_gl_renderer_name;
    response += "\nhardware=";
    response += g_hardware_gpu ? "1\n" : "0\n";
    if (message->response_handle != nullptr) {
      FlutterEngineSendPlatformMessageResponse(
          g_engine, message->response_handle,
          reinterpret_cast<const uint8_t*>(response.data()), response.size());
    }
    return;
  }
  if (message != nullptr && message->channel != nullptr &&
      std::strcmp(message->channel, kDecodingChannel) == 0) {
    std::string response;
    if (message->message != nullptr && message->message_size > 9) {
      const std::string command(
          reinterpret_cast<const char*>(message->message),
          message->message_size);
      if (command.rfind("set-mode:", 0) == 0) {
        const std::string value = command.substr(9);
        const bool valid = value == "automatic" || value == "hardware" ||
                           value == "software";
        const bool saved = valid &&
            SaveDecodePreference("decode-backend", value.c_str());
        if (saved) std::strcpy(g_decode_preference, value.c_str());
        response = saved ? "saved=1\n" : "saved=0\n";
      } else if (command.rfind("set-threads:", 0) == 0) {
        const std::string value = command.substr(12);
        char* end = nullptr;
        const long requested = std::strtol(value.c_str(), &end, 10);
        const bool valid = end != value.c_str() && *end == '\0' &&
                           requested >= 0 && requested <= 64;
        const bool saved = valid &&
            SaveDecodePreference("decode-threads", value.c_str());
        if (saved) g_decode_threads = static_cast<int>(requested);
        response = saved ? "saved=1\n" : "saved=0\n";
      }
    }
    response += "mode=";
    response += g_decode_preference;
    response += "\nthreads=";
    response += std::to_string(g_decode_threads);
    response += "\nactive=";
    const int active_decoder =
        g_active_decoder.load(std::memory_order_acquire);
    response += active_decoder == 2
                    ? "VA-API / gfx.hidd"
                    : (active_decoder == 1 ? "Software" : "Idle");
    response += "\n";
    if (message->response_handle != nullptr) {
      FlutterEngineSendPlatformMessageResponse(
          g_engine, message->response_handle,
          reinterpret_cast<const uint8_t*>(response.data()), response.size());
    }
    return;
  }
  if (message != nullptr && message->channel != nullptr &&
      std::strcmp(message->channel, kAppsChannel) == 0) {
    const std::string command(
        message->message != nullptr
            ? reinterpret_cast<const char*>(message->message)
            : "",
        message->message != nullptr ? message->message_size : 0);
    const std::string response = command.rfind("launch:", 0) == 0
                                     ? LaunchApp(command.substr(7))
                                     : ListApps();
    if (message->response_handle != nullptr) {
      FlutterEngineSendPlatformMessageResponse(
          g_engine, message->response_handle,
          reinterpret_cast<const uint8_t*>(response.data()), response.size());
    }
    return;
  }
  if (message != nullptr && message->channel != nullptr &&
      std::strcmp(message->channel, kVideoChannel) == 0) {
    const std::string command(
        message->message != nullptr
            ? reinterpret_cast<const char*>(message->message)
            : "",
        message->message != nullptr ? message->message_size : 0);
    std::string response;
    if (command == "set-render:gpu" || command == "set-render:cpu") {
      const char* value = command.c_str() + 11;
      const bool saved = SaveDecodePreference("video-render", value);
      if (saved) g_video_gl_allowed = std::strcmp(value, "gpu") == 0;
      response = saved ? "saved=1\n" : "saved=0\n";
    }
    response += "render=";
    response += g_video_gl_allowed ? "gpu\n" : "cpu\n";
    response += "active=";
    response += g_mpv == nullptr ? "idle\n" : (g_video_gl ? "gpu\n" : "cpu\n");
    if (message->response_handle != nullptr) {
      FlutterEngineSendPlatformMessageResponse(
          g_engine, message->response_handle,
          reinterpret_cast<const uint8_t*>(response.data()), response.size());
    }
    return;
  }
  if (message != nullptr && message->channel != nullptr &&
      std::strcmp(message->channel, kWindowChannel) == 0) {
    bool success = true;
    if (message->message != nullptr && message->message_size != 0) {
      const std::string command(
          reinterpret_cast<const char*>(message->message),
          message->message_size);
      if (command == "toggle") {
        success = SetFullscreen(!g_fullscreen);
      } else if (command == "fullscreen") {
        success = SetFullscreen(true);
      } else if (command == "windowed") {
        success = SetFullscreen(false);
      } else if (command != "query") {
        success = false;
      }
    }
    const std::string response =
        std::string("ok=") + (success ? "1\n" : "0\n") +
        "fullscreen=" + (g_fullscreen ? "1\n" : "0\n");
    if (message->response_handle != nullptr) {
      FlutterEngineSendPlatformMessageResponse(
          g_engine, message->response_handle,
          reinterpret_cast<const uint8_t*>(response.data()), response.size());
    }
    return;
  }
  if (message != nullptr && message->channel != nullptr &&
      std::strcmp(message->channel, kStorageChannel) == 0 &&
      message->message != nullptr && message->message_size != 0) {
    static constexpr uint8_t kWritable[] = {'1'};
    static constexpr uint8_t kReadOnly[] = {'0'};
    const bool writable =
        NativePathWritable(message->message, message->message_size);
    DebugPrintf("VyseTV: settings volume writable=%s\n",
                writable ? "yes" : "no");
    if (message->response_handle != nullptr) {
      FlutterEngineSendPlatformMessageResponse(
          g_engine, message->response_handle,
          writable ? kWritable : kReadOnly, 1);
    }
    return;
  }
  if (message != nullptr && message->response_handle != nullptr) {
    FlutterEngineSendPlatformMessageResponse(g_engine,
                                             message->response_handle, nullptr,
                                             0);
  }
}

void Log(const char* tag, const char* message, void*) {
  DebugPrintf("[%s] %s\n", tag != nullptr ? tag : "VyseTV",
              message != nullptr ? message : "");
}

void RootIsolate(void*) {
  DebugPuts("VyseTV: Flutter root isolate created");
}

void SendMetrics() {
  FlutterWindowMetricsEvent metrics = {};
  metrics.struct_size = sizeof(metrics);
  metrics.width = InnerWidth();
  metrics.height = InnerHeight();
  metrics.pixel_ratio = 1.0;
  const auto result = FlutterEngineSendWindowMetricsEvent(g_engine, &metrics);
  if (result != kSuccess) {
    DebugPrintf("VyseTV: window metrics failed: %d\n", result);
  }
  if (g_mpv_renderer != nullptr) {
    g_render_pending.store(true, std::memory_order_release);
    WakePlayer(nullptr);
  }
}

// The keys a remote has - arrows, OK, Back - and Tab, handed to Flutter the
// way its Linux embedder does: the key itself, then the same key on the
// flutter/keyevent channel, which is what sets the focus system going.
void SendNavigationKey(UWORD code, UWORD qualifier) {
  struct Key {
    UWORD raw;
    uint64_t physical;
    uint64_t logical;
    unsigned keyval;
    unsigned scancode;
  };
  static constexpr Key keys[] = {
      {0x4c, 0x00070052, 0x100000304, 0xff52, 111},  // up
      {0x4d, 0x00070051, 0x100000301, 0xff54, 116},  // down
      {0x4e, 0x0007004f, 0x100000303, 0xff53, 114},  // right
      {0x4f, 0x00070050, 0x100000302, 0xff51, 113},  // left
      {0x44, 0x00070028, 0x10000000d, 0xff0d, 36},   // return
      {0x43, 0x00070058, 0x20000020d, 0xff8d, 104},  // enter (keypad)
      {0x45, 0x00070029, 0x10000001b, 0xff1b, 9},    // escape
      {0x41, 0x0007002a, 0x100000008, 0xff08, 22},   // backspace
      {0x42, 0x0007002b, 0x100000009, 0xff09, 23},   // tab
  };
  if (g_engine == nullptr) {
    return;
  }
  const bool up = (code & 0x80) != 0;
  const UWORD raw = code & 0x7f;
  for (const Key& key : keys) {
    if (key.raw != raw) continue;
    FlutterKeyEvent event = {};
    event.struct_size = sizeof(event);
    event.timestamp = static_cast<double>(FlutterEngineGetCurrentTime()) / 1000.0;
    event.type = up ? kFlutterKeyEventTypeUp
                    : ((qualifier & IEQUALIFIER_REPEAT) != 0
                           ? kFlutterKeyEventTypeRepeat
                           : kFlutterKeyEventTypeDown);
    event.physical = key.physical;
    event.logical = key.logical;
    event.character = nullptr;
    event.synthesized = false;
    FlutterEngineSendKeyEvent(g_engine, &event, nullptr, nullptr);

    char json[192];
    const int length = std::snprintf(
        json, sizeof(json),
        "{\"type\":\"%s\",\"keymap\":\"linux\",\"toolkit\":\"gtk\","
        "\"keyCode\":%u,\"scanCode\":%u,\"modifiers\":0}",
        up ? "keyup" : "keydown", key.keyval, key.scancode);
    FlutterPlatformMessage keyevent = {};
    keyevent.struct_size = sizeof(keyevent);
    keyevent.channel = "flutter/keyevent";
    keyevent.message = reinterpret_cast<const uint8_t*>(json);
    keyevent.message_size = static_cast<size_t>(length);
    FlutterEngineSendPlatformMessage(g_engine, &keyevent);
    return;
  }
}

constexpr ULONG kWindowEvents =
    IDCMP_CLOSEWINDOW | IDCMP_NEWSIZE | IDCMP_REFRESHWINDOW |
    IDCMP_MOUSEMOVE |
    IDCMP_MOUSEBUTTONS | IDCMP_RAWKEY;

struct Window* OpenFullscreenWindow(struct Screen* screen) {
  if (screen == nullptr) {
    return nullptr;
  }
  return OpenWindowTags(
      nullptr, WA_Title, reinterpret_cast<IPTR>("VyseTV"), WA_CustomScreen,
      reinterpret_cast<IPTR>(screen), WA_Left, 0, WA_Top, 0, WA_Width,
      screen->Width, WA_Height, screen->Height, WA_Borderless, TRUE,
      WA_Activate, TRUE, WA_SimpleRefresh, TRUE,
      WA_ReportMouse, TRUE, WA_IDCMP, kWindowEvents, TAG_DONE);
}

struct Window* OpenRestoredWindow(struct Screen* screen,
                                  const struct IBox& box) {
  if (screen == nullptr) {
    return nullptr;
  }
  return OpenWindowTags(
      nullptr, WA_Title, reinterpret_cast<IPTR>("VyseTV"), WA_CustomScreen,
      reinterpret_cast<IPTR>(screen), WA_Left, box.Left, WA_Top, box.Top,
      WA_Width, box.Width, WA_Height, box.Height, WA_MinWidth, 420,
      WA_MinHeight, 260, WA_MaxWidth, ~0u, WA_MaxHeight, ~0u, WA_CloseGadget,
      TRUE, WA_DragBar, TRUE, WA_DepthGadget, TRUE, WA_SizeGadget, TRUE,
      WA_Activate, TRUE, WA_SimpleRefresh, TRUE,
      WA_ReportMouse, TRUE, WA_IDCMP, kWindowEvents, TAG_DONE);
}

void NotifyFullscreenChanged() {
  if (g_engine == nullptr) {
    return;
  }
  static constexpr char kChannel[] = "vysetv/window-state";
  const char* state = g_fullscreen ? "fullscreen=1" : "fullscreen=0";
  FlutterPlatformMessage message = {};
  message.struct_size = sizeof(message);
  message.channel = kChannel;
  message.message = reinterpret_cast<const uint8_t*>(state);
  message.message_size = std::strlen(state);
  FlutterEngineSendPlatformMessage(g_engine, &message);
}

struct SurfaceSwapRequest {
  struct Window* old_window = nullptr;
  struct Window* new_window = nullptr;
  bool fullscreen = false;
  bool success = false;
  std::atomic_bool completed = false;
};

SurfaceSwapRequest g_surface_swap;
bool g_surface_swap_pending = false;

void SwapEglWindowSurface(void* opaque) {
  auto* request = static_cast<SurfaceSwapRequest*>(opaque);
  EGLSurface new_surface = eglCreateWindowSurface(
      g_egl_display, g_egl_config,
      reinterpret_cast<EGLNativeWindowType>(request->new_window), nullptr);
  request->success =
      new_surface != EGL_NO_SURFACE &&
      eglMakeCurrent(g_egl_display, new_surface, new_surface, g_egl_context);
  if (request->success) {
    EGLSurface old_surface = g_egl_surface;
    g_egl_surface = new_surface;
    eglDestroySurface(g_egl_display, old_surface);
  } else if (new_surface != EGL_NO_SURFACE) {
    eglDestroySurface(g_egl_display, new_surface);
  }
  request->completed.store(true, std::memory_order_release);
  Signal(g_main_task, g_player_signal_mask);
}

void CompleteSurfaceSwap() {
  if (!g_surface_swap_pending ||
      !g_surface_swap.completed.load(std::memory_order_acquire)) {
    return;
  }
  if (!g_surface_swap.success) {
    CloseWindow(g_surface_swap.new_window);
    DebugPuts("VyseTV: could not move EGL to replacement window");
    g_surface_swap_pending = false;
    return;
  }

  g_window = g_surface_swap.new_window;
  g_fullscreen = g_surface_swap.fullscreen;
  g_pointer_added = false;
  WindowToFront(g_window);
  ActivateWindow(g_window);
  CloseWindow(g_surface_swap.old_window);
  SendMetrics();
  NotifyFullscreenChanged();
  FlutterEngineScheduleFrame(g_engine);
  DebugPrintf("VyseTV: fullscreen=%s size=%lux%lu\\n",
              g_fullscreen ? "yes" : "no",
              static_cast<unsigned long>(InnerWidth()),
              static_cast<unsigned long>(InnerHeight()));
  g_surface_swap_pending = false;
}

bool SetFullscreen(bool fullscreen) {
  if (g_window == nullptr || fullscreen == g_fullscreen) {
    return true;
  }
  if (g_surface_swap_pending) {
    return false;
  }

  struct Window* old_window = g_window;
  struct Screen* screen = old_window->WScreen;
  if (fullscreen) {
    g_windowed_box.Left = old_window->LeftEdge;
    g_windowed_box.Top = old_window->TopEdge;
    g_windowed_box.Width = old_window->Width;
    g_windowed_box.Height = old_window->Height;
    g_windowed_box_valid = true;
  }
  struct Window* new_window =
      fullscreen
          ? OpenFullscreenWindow(screen)
          : OpenRestoredWindow(screen, g_windowed_box_valid
                                           ? g_windowed_box
                                           : IBox{48, 48, 652, 382});
  if (new_window == nullptr) {
    DebugPuts("VyseTV: could not open replacement fullscreen window");
    return false;
  }

  g_surface_swap.old_window = old_window;
  g_surface_swap.new_window = new_window;
  g_surface_swap.fullscreen = fullscreen;
  g_surface_swap.success = false;
  g_surface_swap.completed.store(false, std::memory_order_relaxed);
  g_surface_swap_pending = true;

  if (g_egl_display != EGL_NO_DISPLAY &&
      g_egl_surface != EGL_NO_SURFACE &&
      g_egl_context != EGL_NO_CONTEXT) {
    const FlutterEngineResult posted = FlutterEnginePostRenderThreadTask(
        g_engine, SwapEglWindowSurface, &g_surface_swap);
    if (posted != kSuccess) {
      g_surface_swap_pending = false;
      CloseWindow(new_window);
      DebugPuts("VyseTV: could not schedule EGL fullscreen transition");
      return false;
    }
    return true;
  }

  g_surface_swap.success = true;
  g_surface_swap.completed.store(true, std::memory_order_release);
  CompleteSurfaceSwap();
  return true;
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
    add.device = 1;
    add.device_kind = kFlutterPointerDeviceKindMouse;
    add.view_id = 0;
    g_pointer_added = true;
  }

  auto& event = events[count++];
  event.struct_size = sizeof(event);
  event.phase = phase;
  event.timestamp = FlutterEngineGetCurrentTime() / 1000u;
  event.x = x;
  event.y = y;
  event.device = 1;
  event.device_kind = kFlutterPointerDeviceKindMouse;
  event.buttons = g_mouse_buttons;
  event.view_id = 0;
  DebugPrintf("VyseTV: pointer phase=%d window=%d,%d flutter=%.0f,%.0f buttons=%lld\n",
              static_cast<int>(phase), static_cast<int>(window_x),
              static_cast<int>(window_y), x, y,
              static_cast<long long>(g_mouse_buttons));
  const auto result = FlutterEngineSendPointerEvent(g_engine, events, count);
  if (result != kSuccess) {
    DebugPrintf("VyseTV: pointer event failed: %d\n", result);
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

    switch (message_class) {
      case IDCMP_CLOSEWINDOW:
        keep_running = false;
        break;
      case IDCMP_NEWSIZE:
        SendMetrics();
#ifdef VYSE_WITH_CEF
        WebResized();
#endif
        break;
      case IDCMP_REFRESHWINDOW:
        // Simple-refresh windows must always complete Intuition's refresh
        // protocol.  The Flutter renderer then submits a complete frame, so
        // pixels exposed by moving another window away are restored in both
        // EGL and software modes.
        BeginRefresh(g_window);
        EndRefresh(g_window, TRUE);
        FlutterEngineScheduleFrame(g_engine);
        if (g_mpv_renderer != nullptr) {
          g_render_pending.store(true, std::memory_order_release);
          WakePlayer(nullptr);
        }
        break;
#ifdef VYSE_WITH_CEF
      case IDCMP_MOUSEMOVE:
        if (WebActive() && !WebKeyboardOpen()) {
          WebPointer(kWebMove, mouse_x, mouse_y, message->Qualifier, 0, 0, 0);
          break;
        }
        SendPointer(g_mouse_buttons != 0 ? kMove : kHover, mouse_x, mouse_y);
        break;
#else
      case IDCMP_MOUSEMOVE:
        SendPointer(g_mouse_buttons != 0 ? kMove : kHover, mouse_x, mouse_y);
        break;
#endif
      case IDCMP_MOUSEBUTTONS:
#ifdef VYSE_WITH_CEF
        if (WebActive() && !WebKeyboardOpen()) {
          if (code == SELECTDOWN || code == SELECTUP) {
            WebPointer(kWebClick, mouse_x, mouse_y, message->Qualifier,
                       MBT_LEFT, code == SELECTUP, 0);
          } else if (code == MENUDOWN || code == MENUUP) {
            WebPointer(kWebClick, mouse_x, mouse_y, message->Qualifier,
                       MBT_RIGHT, code == MENUUP, 0);
          }
          break;
        }
#endif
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
      case IDCMP_RAWKEY:
        // Some pc keyboards expose F11 as HELP through the legacy i8042
        // table, while USB keyboards use RAWKEY_F11 directly.
        if (code == RAWKEY_F11 || code == RAWKEY_HELP) {
          SetFullscreen(!g_fullscreen);
#ifdef VYSE_WITH_CEF
        } else if (WebActive()) {
          // Escape leaves the app; everything else is the page's.  While
          // the media center's keyboard is up, Escape puts that away and
          // the arrows and OK move about on it.
          const UWORD raw = code & 0x7f;
          if (code == 0x50) {
            // F1 brings the keyboard up or sends it away; a page does not
            // always say that it wants text.
            WebKeyboardToggle();
          } else if (WebKeyboardOpen() && code == RAWKEY_ESCAPE) {
            WebKeyboardPutAway();
          } else if (WebKeyboardOpen() &&
                     ((raw >= 0x4c && raw <= 0x4f) || raw == 0x44 ||
                      raw == 0x43)) {
            SendNavigationKey(code, message->Qualifier);
          } else if (code == RAWKEY_ESCAPE) {
            WebClose();
          } else if (code == 0x7a || code == 0x7b) {
            WebPointer(kWebWheel, mouse_x, mouse_y, message->Qualifier, 0, 0,
                       code == 0x7a ? 120 : -120);
          } else if ((code & 0x7f) != RAWKEY_ESCAPE) {
            WebKey(code, message->Qualifier);
          }
#endif
        } else if (code == RAWKEY_ESCAPE && g_fullscreen) {
          SetFullscreen(false);
        } else {
          SendNavigationKey(code, message->Qualifier);
        }
        break;
    }
    ReplyMsg(&message->ExecMessage);
  }
  return keep_running;
}

}  // namespace

int main(int argc, char** argv) {
  LoadGraphicsPreference();
  LoadDecodePreferences();
  ConfigureArguments(argc, argv);
  OpenDebugConsole();
  DebugConsoleScope debug_console_scope;
  FreeTypeLibraryScope freetype_library_scope;
  if (!freetype_library_scope.Initialize()) {
    return 8;
  }
  if (!g_compression_library_scope.Initialize()) {
    return 8;
  }
  InitSemaphore(&g_surface_lock);
  InitSemaphore(&g_task_lock);
  g_main_task = FindTask(nullptr);
  g_player_signal = AllocSignal(-1);
  if (g_player_signal >= 0) {
    g_player_signal_mask = 1UL << g_player_signal;
  }
  if (!InitializePlatformTimer()) {
    DebugPuts("VyseTV: unable to open timer.device for Flutter tasks");
    if (g_player_signal >= 0) {
      FreeSignal(g_player_signal);
    }
    return 9;
  }
  IntuitionBase = reinterpret_cast<struct IntuitionBase*>(
      OpenLibrary("intuition.library", 36));
  CyberGfxBase = OpenLibrary("cybergraphics.library", 41);
  if (IntuitionBase == nullptr || CyberGfxBase == nullptr) {
    DebugPuts("VyseTV: Intuition or CyberGraphX is unavailable");
    if (g_player_signal >= 0) {
      FreeSignal(g_player_signal);
    }
    ShutdownPlatformTimer();
    return 10;
  }

  g_window = OpenWindowTags(
      nullptr, WA_Title, reinterpret_cast<IPTR>("VyseTV"), WA_Left, 48,
      WA_Top, 48, WA_InnerWidth, 640, WA_InnerHeight, 360, WA_MinWidth, 420,
      WA_MinHeight, 260, WA_MaxWidth, ~0u, WA_MaxHeight, ~0u, WA_CloseGadget,
      TRUE, WA_DragBar, TRUE, WA_DepthGadget, TRUE, WA_SizeGadget, TRUE,
      WA_Activate, TRUE, WA_SimpleRefresh, TRUE,
      WA_ReportMouse, TRUE, WA_IDCMP,
      kWindowEvents,
      TAG_DONE);
  if (g_window == nullptr) {
    DebugPuts("VyseTV: unable to open the native window");
    CloseLibrary(CyberGfxBase);
    CloseLibrary(reinterpret_cast<struct Library*>(IntuitionBase));
    if (g_player_signal >= 0) {
      FreeSignal(g_player_signal);
    }
    ShutdownPlatformTimer();
    return 11;
  }

  if (std::strcmp(g_graphics_preference, "software") != 0 &&
      !InitializeGpuContext()) {
    DebugPuts("VyseTV: EGL unavailable, using libmpv software rendering");
  }

  FlutterRendererConfig renderer = {};
  if (g_egl_context != EGL_NO_CONTEXT) {
    g_flutter_gpu_renderer = true;
    // InitializeGpuContext probes the active Mesa driver on the platform
    // thread. Release it before Flutter's raster thread claims the context.
    eglMakeCurrent(g_egl_display, EGL_NO_SURFACE, EGL_NO_SURFACE,
                   EGL_NO_CONTEXT);
    renderer.type = kOpenGL;
    renderer.open_gl.struct_size = sizeof(renderer.open_gl);
    renderer.open_gl.make_current = FlutterGlMakeCurrent;
    renderer.open_gl.clear_current = FlutterGlClearCurrent;
    renderer.open_gl.present = FlutterGlPresent;
    renderer.open_gl.fbo_callback = FlutterGlFbo;
    renderer.open_gl.gl_proc_resolver = FlutterGlProcResolver;
    renderer.open_gl.gl_external_texture_frame_callback =
        FlutterGlExternalTexture;
    DebugPrintf("VyseTV: Flutter GPU compositor active on %s\n",
                g_gl_renderer_name);
  } else {
    renderer.type = kSoftware;
    renderer.software.struct_size = sizeof(renderer.software);
    renderer.software.surface_present_callback = Present;
  }

  FlutterProjectArgs project = {};
  project.struct_size = sizeof(project);
  project.assets_path = "PROGDIR:assets";
  project.icu_data_path = "PROGDIR:icudtl.dat";
  project.vm_snapshot_data = kDartSnapshotData;
  project.vm_snapshot_instructions = kDartSnapshotText;
  project.isolate_snapshot_data = kDartSnapshotData;
  project.isolate_snapshot_instructions = kDartSnapshotText;
  project.root_isolate_create_callback = RootIsolate;
  project.log_message_callback = g_debug ? Log : nullptr;
  project.log_tag = "VyseTV";
  project.platform_message_callback = PlatformMessage;
  const char* dart_arguments[4] = {};
  char player_title_argument[288] = {};
  int dart_argument_count = 0;
  if (g_start_live_tv) {
    dart_arguments[dart_argument_count++] = "--live-tv";
  }
  if (g_start_player.load(std::memory_order_relaxed)) {
    dart_arguments[dart_argument_count++] = "--native-player";
    std::snprintf(player_title_argument, sizeof(player_title_argument),
                  "--player-title=%s", g_pending_title);
    dart_arguments[dart_argument_count++] = player_title_argument;
  }
  project.dart_entrypoint_argc = dart_argument_count;
  project.dart_entrypoint_argv = dart_arguments;

  FlutterTaskRunnerDescription platform_runner = {};
  platform_runner.struct_size = sizeof(platform_runner);
  platform_runner.runs_task_on_current_thread_callback =
      RunsPlatformTasksOnCurrentThread;
  platform_runner.post_task_callback = PostPlatformTask;
  platform_runner.identifier = reinterpret_cast<size_t>(g_main_task);
  FlutterCustomTaskRunners task_runners = {};
  task_runners.struct_size = sizeof(task_runners);
  task_runners.platform_task_runner = &platform_runner;
  project.custom_task_runners = &task_runners;

  auto result = FlutterEngineInitialize(FLUTTER_ENGINE_VERSION, &renderer,
                                        &project, nullptr, &g_engine);
  if (result == kSuccess) {
    result = FlutterEngineRunInitialized(g_engine);
  }
  if (result == kSuccess && g_flutter_gpu_renderer) {
    result = FlutterEngineRegisterExternalTexture(g_engine, 1);
  }
#ifdef VYSE_WITH_CEF
  if (result == kSuccess && g_flutter_gpu_renderer) {
    FlutterEngineRegisterExternalTexture(g_engine, 2);
  }
#endif
  if (result != kSuccess) {
    DebugPrintf("VyseTV: Flutter startup failed: %d\n", result);
    if (g_engine != nullptr) {
      FlutterEngineShutdown(g_engine);
    }
    ShutdownGpuContext();
    CloseWindow(g_window);
    CloseLibrary(CyberGfxBase);
    CloseLibrary(reinterpret_cast<struct Library*>(IntuitionBase));
    if (g_player_signal >= 0) {
      FreeSignal(g_player_signal);
    }
    ShutdownPlatformTimer();
    return 20;
  }

  SendMetrics();
  if (g_start_player.load(std::memory_order_acquire)) {
    WakePlayer(nullptr);
  }
  bool keep_running = true;
  while (keep_running) {
    ArmNextPlatformTask();
    const ULONG window_signal = 1UL << g_window->UserPort->mp_SigBit;
    const ULONG signals =
        Wait(window_signal | g_player_signal_mask | g_task_timer_mask |
             SIGBREAKF_CTRL_C);
    FinishPlatformTimer((signals & g_task_timer_mask) == 0);
    DrainPlatformTasks();
    if ((signals & SIGBREAKF_CTRL_C) != 0) {
      break;
    }
    if ((signals & window_signal) != 0) {
      keep_running = HandleMessages();
    }
    if ((signals & g_player_signal_mask) != 0) {
#ifdef VYSE_WITH_CEF
      WebPlatformTick();
#endif
      CompleteSurfaceSwap();
      if (g_stop_player.exchange(false, std::memory_order_acq_rel)) {
        StopPlayer();
      }
      if (g_start_player.exchange(false, std::memory_order_acq_rel) &&
          (!g_ffmpeg_network_scope.Initialize() || !StartPlayer(g_pending_uri))) {
        DebugPuts("VyseTV: native libmpv playback failed to start");
      }
      if (g_render_pending.exchange(false, std::memory_order_acq_rel)) {
        RenderPlayerFrame();
      }
      DrainPlayerEvents();
    }
    // libmpv callbacks may originate in an AROS compatibility worker.  Poll
    // the event and render queues from the native platform task as well, so
    // playback does not depend on a foreign worker successfully signalling
    // an Exec task.  ArmNextPlatformTask supplies the 16 ms player tick.
    if (g_live_format != nullptr) {
      RenderLiveDecoderFrame();
    } else if (g_mpv != nullptr) {
      DrainPlayerEvents();
      RenderPlayerFrame();
    }
  }

#ifdef VYSE_WITH_CEF
  // The engine may still call into this program: stay until it has let go.
  WebClose();
  for (int tenth = 0;
       tenth < 450 && g_web_state.load(std::memory_order_acquire) != kWebIdle;
       ++tenth) {
    Delay(5);
  }
#endif
  StopPlayer();
  if (g_flutter_gpu_renderer && g_engine != nullptr) {
    FlutterEngineUnregisterExternalTexture(g_engine, 1);
  }
  DrainPlatformTasks(true);
  result = FlutterEngineShutdown(g_engine);
  DebugPrintf("VyseTV: shutdown=%d frames=%lu\n", result,
              static_cast<unsigned long>(
                  g_frames.load(std::memory_order_relaxed)));
  g_engine = nullptr;
  if (g_ui_pixels != nullptr) {
    FreeVec(g_ui_pixels);
  }
  if (g_ui_argb_pixels != nullptr) {
    FreeVec(g_ui_argb_pixels);
  }
  if (g_video_pixels != nullptr) {
    FreeVec(g_video_pixels);
  }
  if (g_composed_pixels != nullptr) {
    FreeVec(g_composed_pixels);
  }
  if (g_player_signal >= 0) {
    FreeSignal(g_player_signal);
  }
  ShutdownPlatformTimer();
  ShutdownGpuContext();
  CloseWindow(g_window);
  g_window = nullptr;
  CloseLibrary(CyberGfxBase);
  CloseLibrary(reinterpret_cast<struct Library*>(IntuitionBase));
  return result == kSuccess &&
                 g_frames.load(std::memory_order_relaxed) != 0
             ? 0
             : 21;
}
