// A web page shown inside the media center.
//
// The page lives in the resident browser engine (CEFHost), which this
// program joins as one more client: it opens a session, has the engine make
// a browser with no window of its own, and is handed each painted frame as a
// BGRA buffer.  The frame goes into Flutter's texture 2; keys and the
// pointer go the other way.
//
// Rules of that engine, all followed below:
//  - a client never initialises, pumps or shuts down the engine;
//  - everything done to a browser is done on the engine's UI runner, by
//    posting a task to it;
//  - the engine calls the handlers here from its own tasks, so this code
//    must stay loaded until the browser is closed and every reference the
//    engine took has been given back; only then is the session closed.
//
// Included by main.cc inside its anonymous namespace when VYSE_WITH_CEF is
// defined.

constexpr int64_t kWebTextureId = 2;

struct SignalSemaphore g_web_lock;
bool g_web_lock_ready = false;
uint8_t* g_web_pixels = nullptr;
size_t g_web_capacity = 0;
uint32_t g_web_width = 0;
uint32_t g_web_height = 0;
GLuint g_web_texture = 0;
uint32_t g_web_texture_width = 0;
uint32_t g_web_texture_height = 0;

std::atomic<uint32_t> g_web_view_width{0};
std::atomic<uint32_t> g_web_view_height{0};

// idle -> opening -> shown -> closing -> idle
enum WebState { kWebIdle, kWebOpening, kWebShown, kWebClosing };
std::atomic<int> g_web_state{kWebIdle};
std::atomic<bool> g_web_frame_pending{false};
std::atomic<bool> g_web_first_frame{false};
std::atomic<int> g_web_report{0};  // 1 shown, 2 closed, 3 failed
// A text field in the page has the focus: the media center shows its
// keyboard, and the arrows and OK are that keyboard's until it is put away.
std::atomic<bool> g_web_keyboard{false};
std::atomic<bool> g_web_keyboard_report{false};
char g_web_error[96] = "";
char g_web_url[2048] = "";
char g_web_profile[CEF_HOST_NAME_MAX] = "";
// What the page is told it runs on, for sites that serve a television
// layout only to a television; empty leaves the engine's own.
char g_web_agent[384] = "";
char g_web_platform[48] = "";

cef_task_runner_t* g_web_runner = nullptr;
cef_request_context_t* g_web_context = nullptr;
cef_browser_t* g_web_browser = nullptr;
std::atomic<bool> g_web_browser_closed{false};
std::atomic<bool> g_web_close_wanted{false};
std::atomic<long> g_web_references{0};  // beyond the handlers' own

pthread_t g_web_thread;
pthread_mutex_t g_web_mutex = PTHREAD_MUTEX_INITIALIZER;
pthread_cond_t g_web_cond = PTHREAD_COND_INITIALIZER;

cef_client_t g_web_client;
cef_render_handler_t g_web_render;
cef_life_span_handler_t g_web_life;

void WebWake() {
  pthread_mutex_lock(&g_web_mutex);
  pthread_cond_broadcast(&g_web_cond);
  pthread_mutex_unlock(&g_web_mutex);
  WakePlayer(nullptr);
}

// The handlers are static; what is counted is what the engine holds.
void CEF_CALLBACK WebAddRef(cef_base_ref_counted_t*) {
  g_web_references.fetch_add(1, std::memory_order_acq_rel);
}
int CEF_CALLBACK WebRelease(cef_base_ref_counted_t*) {
  g_web_references.fetch_sub(1, std::memory_order_acq_rel);
  return 0;
}
int CEF_CALLBACK WebHasOneRef(cef_base_ref_counted_t*) {
  return g_web_references.load(std::memory_order_acquire) == 0;
}
int CEF_CALLBACK WebHasAtLeastOneRef(cef_base_ref_counted_t*) {
  return 1;
}
void WebBase(cef_base_ref_counted_t* base, size_t size) {
  base->size = size;
  base->add_ref = WebAddRef;
  base->release = WebRelease;
  base->has_one_ref = WebHasOneRef;
  base->has_at_least_one_ref = WebHasAtLeastOneRef;
}

void WebReleaseBrowser(cef_browser_t* browser) {
  if (browser != nullptr && browser->base.release != nullptr) {
    browser->base.release(&browser->base);
  }
}

cef_life_span_handler_t* CEF_CALLBACK WebGetLife(cef_client_t*) {
  g_web_life.base.add_ref(&g_web_life.base);
  return &g_web_life;
}
cef_render_handler_t* CEF_CALLBACK WebGetRender(cef_client_t*) {
  g_web_render.base.add_ref(&g_web_render.base);
  return &g_web_render;
}

void CEF_CALLBACK WebViewRect(cef_render_handler_t*, cef_browser_t* browser,
                              cef_rect_t* rect) {
  rect->x = 0;
  rect->y = 0;
  rect->width = std::max<int>(
      16, static_cast<int>(g_web_view_width.load(std::memory_order_acquire)));
  rect->height = std::max<int>(
      16, static_cast<int>(g_web_view_height.load(std::memory_order_acquire)));
  WebReleaseBrowser(browser);
}

// An engine task; the buffer is the engine's and good only for this call.
void CEF_CALLBACK WebPaint(cef_render_handler_t*, cef_browser_t* browser,
                           cef_paint_element_type_t type, size_t,
                           const cef_rect_t*, const void* buffer, int width,
                           int height) {
  if (type == PET_VIEW && buffer != nullptr && width > 0 && height > 0) {
    const size_t size = static_cast<size_t>(width) * height * 4;
    ObtainSemaphore(&g_web_lock);
    if (size > g_web_capacity) {
      if (g_web_pixels != nullptr) FreeVec(g_web_pixels);
      g_web_pixels = static_cast<uint8_t*>(AllocVec(size, MEMF_ANY));
      g_web_capacity = g_web_pixels != nullptr ? size : 0;
    }
    if (g_web_pixels != nullptr) {
      std::memcpy(g_web_pixels, buffer, size);
      g_web_width = static_cast<uint32_t>(width);
      g_web_height = static_cast<uint32_t>(height);
    }
    ReleaseSemaphore(&g_web_lock);
    g_web_frame_pending.store(true, std::memory_order_release);
    if (!g_web_first_frame.exchange(true, std::memory_order_acq_rel)) {
      g_web_report.store(1, std::memory_order_release);
    }
    WakePlayer(nullptr);
  }
  WebReleaseBrowser(browser);
}

void WebDevTools(cef_browser_host_t* host, const std::string& message) {
  host->send_dev_tools_message(host, message.data(), message.size());
}

// The browser starts on an empty page so that its identity and colour
// scheme are in place before the app's first request leaves.
void CEF_CALLBACK WebKeyboardWanted(cef_render_handler_t*,
                                    cef_browser_t* browser,
                                    cef_text_input_mode_t mode) {
  const bool wanted = mode != CEF_TEXT_INPUT_MODE_NONE;
  if (g_web_keyboard.exchange(wanted, std::memory_order_acq_rel) != wanted) {
    g_web_keyboard_report.store(true, std::memory_order_release);
    WakePlayer(nullptr);
  }
  WebReleaseBrowser(browser);
}

void CEF_CALLBACK WebCreated(cef_life_span_handler_t*,
                             cef_browser_t* browser) {
  g_web_browser = browser;
  cef_browser_host_t* host = browser->get_host(browser);
  if (host != nullptr) {
    host->set_focus(host, 1);
    if (g_web_agent[0] != '\0') {
      std::string message =
          "{\"id\":1,\"method\":\"Emulation.setUserAgentOverride\","
          "\"params\":{\"userAgent\":\"";
      message += g_web_agent;
      message += "\"";
      if (g_web_platform[0] != '\0') {
        message += ",\"platform\":\"";
        message += g_web_platform;
        message += "\"";
      }
      message += "}}";
      WebDevTools(host, message);
    }
    // The media center is dark; pages that can follow do.
    WebDevTools(host,
                "{\"id\":2,\"method\":\"Emulation.setEmulatedMedia\","
                "\"params\":{\"features\":[{\"name\":"
                "\"prefers-color-scheme\",\"value\":\"dark\"}]}}");
    host->base.release(&host->base);
  }
  cef_frame_t* frame = browser->get_main_frame(browser);
  if (frame != nullptr) {
    static cef_char_t url[2048];
    size_t length = 0;
    for (; g_web_url[length] != '\0' && length < 2047; ++length) {
      url[length] = static_cast<cef_char_t>(
          static_cast<unsigned char>(g_web_url[length]));
    }
    url[length] = 0;
    cef_string_t address = {};
    address.str = url;
    address.length = length;
    address.dtor = nullptr;
    frame->load_url(frame, &address);
    frame->base.release(&frame->base);
  }
  WebWake();
}

void CEF_CALLBACK WebClosed(cef_life_span_handler_t*, cef_browser_t* browser) {
  g_web_browser = nullptr;
  WebReleaseBrowser(browser);
  g_web_browser_closed.store(true, std::memory_order_release);
  WebWake();
}

// One piece of work for the engine's UI runner.  The runner owns the
// reference it is posted with and gives it back when the task has run.
struct WebTask {
  cef_task_t task;
  std::atomic<long> references;
  int kind;
  cef_key_event_t key;
  cef_mouse_event_t mouse;
  int button;
  int up;
  int delta;
};
enum WebTaskKind {
  kWebCreate, kWebClose, kWebKey, kWebMove, kWebClick, kWebWheel, kWebResize,
};

void CEF_CALLBACK WebTaskAddRef(cef_base_ref_counted_t* base) {
  reinterpret_cast<WebTask*>(base)->references.fetch_add(1);
}
int CEF_CALLBACK WebTaskRelease(cef_base_ref_counted_t* base) {
  auto* task = reinterpret_cast<WebTask*>(base);
  if (task->references.fetch_sub(1) == 1) {
    delete task;
    return 1;
  }
  return 0;
}
int CEF_CALLBACK WebTaskHasOneRef(cef_base_ref_counted_t* base) {
  return reinterpret_cast<WebTask*>(base)->references.load() == 1;
}
int CEF_CALLBACK WebTaskHasAtLeastOneRef(cef_base_ref_counted_t* base) {
  return reinterpret_cast<WebTask*>(base)->references.load() >= 1;
}

void CEF_CALLBACK WebTaskRun(cef_task_t* self) {
  auto* task = reinterpret_cast<WebTask*>(self);
  if (task->kind == kWebCreate) {
    cef_window_info_t info = {};
    info.size = sizeof(info);
    info.windowless_rendering_enabled = 1;
    info.bounds.width =
        static_cast<int>(g_web_view_width.load(std::memory_order_acquire));
    info.bounds.height =
        static_cast<int>(g_web_view_height.load(std::memory_order_acquire));
    cef_browser_settings_t settings = {};
    settings.size = sizeof(settings);
    settings.windowless_frame_rate = 30;
    static cef_char_t blank[] = u"about:blank";
    cef_string_t address = {};
    address.str = blank;
    address.length = 11;
    address.dtor = nullptr;
    g_web_client.base.add_ref(&g_web_client.base);
    g_web_context->base.base.add_ref(&g_web_context->base.base);
    if (!CEFCreateBrowser(&info, &g_web_client, &address, &settings, nullptr,
                          g_web_context)) {
      std::strcpy(g_web_error, "The page could not be created.");
      g_web_browser_closed.store(true, std::memory_order_release);
      g_web_report.store(3, std::memory_order_release);
      WebWake();
    }
    return;
  }
  cef_browser_t* browser = g_web_browser;
  cef_browser_host_t* host =
      browser != nullptr ? browser->get_host(browser) : nullptr;
  if (host == nullptr) {
    return;
  }
  switch (task->kind) {
    case kWebClose:
      host->close_browser(host, 1);
      break;
    case kWebKey:
      host->send_key_event(host, &task->key);
      break;
    case kWebMove:
      host->send_mouse_move_event(host, &task->mouse, 0);
      break;
    case kWebClick:
      if (!task->up) host->set_focus(host, 1);
      host->send_mouse_click_event(
          host, &task->mouse,
          static_cast<cef_mouse_button_type_t>(task->button), task->up, 1);
      break;
    case kWebWheel:
      host->send_mouse_wheel_event(host, &task->mouse, 0, task->delta);
      break;
    case kWebResize:
      host->was_resized(host);
      break;
  }
  host->base.release(&host->base);
}

WebTask* WebNewTask(int kind) {
  auto* task = new WebTask();
  std::memset(&task->task, 0, sizeof(task->task));
  task->task.base.size = sizeof(task->task);
  task->task.base.add_ref = WebTaskAddRef;
  task->task.base.release = WebTaskRelease;
  task->task.base.has_one_ref = WebTaskHasOneRef;
  task->task.base.has_at_least_one_ref = WebTaskHasAtLeastOneRef;
  task->task.execute = WebTaskRun;
  task->references.store(1);
  task->kind = kind;
  task->key = {};
  task->mouse = {};
  task->button = 0;
  task->up = 0;
  task->delta = 0;
  return task;
}

bool WebPost(WebTask* task) {
  cef_task_runner_t* runner = g_web_runner;
  if (runner == nullptr) {
    delete task;
    return false;
  }
  return runner->post_task(runner, &task->task) != 0;
}

LONG WebHostRequest(struct CEFHostRequest* request, ULONG command) {
  request->command = command;
  const LONG posted = CEFHostPostRequest(request);
  if (posted != CEF_HOST_OK) {
    return posted;
  }
  WaitPort(request->message.mn_ReplyPort);
  if (GetMsg(request->message.mn_ReplyPort) != &request->message) {
    return CEF_HOST_INVALID;
  }
  return request->result;
}

bool WebHostPresent() {
  Forbid();
  const bool present = FindPort(CEF_HOST_PORT) != nullptr;
  Permit();
  return present;
}

void WebFail(const char* text) {
  std::strncpy(g_web_error, text, sizeof(g_web_error) - 1);
  g_web_error[sizeof(g_web_error) - 1] = '\0';
  g_web_report.store(3, std::memory_order_release);
  g_web_state.store(kWebIdle, std::memory_order_release);
  WakePlayer(nullptr);
}

// The session belongs to this thread from the first request to the last:
// its reply port is here, and it is this thread that waits until the engine
// has let go of everything before the session is closed.
void* WebSessionMain(void*) {
  static struct CEFHostRequest request;
  if (!WebHostPresent()) {
    // The engine is started the way the browser's own launcher starts it.
    const BPTR input = Open("NIL:", MODE_OLDFILE);
    const BPTR output = Open("NIL:", MODE_NEWFILE);
    if (SystemTags(reinterpret_cast<CONST_STRPTR>("Execute S:CEFHost-Run"),
                   SYS_Asynch, TRUE, SYS_Input, reinterpret_cast<IPTR>(input),
                   SYS_Output, reinterpret_cast<IPTR>(output), NP_StackSize,
                   1048576, TAG_DONE) != 0) {
      if (input != BNULL) Close(input);
      if (output != BNULL) Close(output);
    }
    for (int tenth = 0; tenth < 1200 && !WebHostPresent(); ++tenth) {
      if (g_web_close_wanted.load(std::memory_order_acquire)) break;
      Delay(5);
    }
  }
  if (!WebHostPresent()) {
    WebFail("The browser engine did not start.");
    return nullptr;
  }
  struct MsgPort* reply = CreateMsgPort();
  if (CEFBase == nullptr) {
    CEFBase = OpenLibrary(reinterpret_cast<CONST_STRPTR>(CEFNAME), CEFVERSION);
  }
  if (reply == nullptr || CEFBase == nullptr) {
    if (reply != nullptr) DeleteMsgPort(reply);
    WebFail("The browser engine is not installed.");
    return nullptr;
  }
  std::memset(&request, 0, sizeof(request));
  request.message.mn_Length = sizeof(request);
  request.message.mn_ReplyPort = reply;
  request.protocol = CEF_HOST_PROTOCOL;
  std::strcpy(request.application, "MediaCenter");
  std::strncpy(request.profile, g_web_profile, sizeof(request.profile) - 1);
  if (WebHostRequest(&request, CEF_HOST_OPEN) != CEF_HOST_OK) {
    DeleteMsgPort(reply);
    WebFail("The browser engine refused this app.");
    return nullptr;
  }
  const IPTR session = request.session;
  g_web_context = static_cast<cef_request_context_t*>(request.context);
  g_web_runner = static_cast<cef_task_runner_t*>(request.ui_runner);
  StatusPrintf("VyseTV: web session open for %s (profile %s)\n", g_web_url,
               g_web_profile);

  WebPost(WebNewTask(kWebCreate));

  // Until asked to close; then until the browser is gone and the engine
  // holds nothing of ours.
  pthread_mutex_lock(&g_web_mutex);
  while (!g_web_close_wanted.load(std::memory_order_acquire) &&
         !g_web_browser_closed.load(std::memory_order_acquire)) {
    pthread_cond_wait(&g_web_cond, &g_web_mutex);
  }
  pthread_mutex_unlock(&g_web_mutex);
  g_web_state.store(kWebClosing, std::memory_order_release);
  if (!g_web_browser_closed.load(std::memory_order_acquire)) {
    // A browser still being made is closed as soon as it exists.
    for (int tenth = 0; tenth < 100 && g_web_browser == nullptr &&
                        !g_web_browser_closed.load(std::memory_order_acquire);
         ++tenth) {
      Delay(5);
    }
    WebPost(WebNewTask(kWebClose));
  }
  bool drained = false;
  for (int tenth = 0; tenth < 300; ++tenth) {
    if (g_web_browser_closed.load(std::memory_order_acquire) &&
        g_web_references.load(std::memory_order_acquire) <= 0) {
      drained = true;
      break;
    }
    Delay(5);
  }
  // A request through the same queue: answered after every task before it.
  const LONG barrier = WebHostRequest(&request, CEF_HOST_STATS);
  StatusPrintf("VyseTV: web session closing: browser gone %s, engine still "
               "holds %ld, barrier %ld\n",
               drained ? "yes" : "no",
               g_web_references.load(std::memory_order_acquire),
               static_cast<long>(barrier));
  g_web_runner = nullptr;
  g_web_context = nullptr;
  request.session = session;
  WebHostRequest(&request, CEF_HOST_CLOSE);
  DeleteMsgPort(reply);
  g_web_report.store(2, std::memory_order_release);
  g_web_state.store(kWebIdle, std::memory_order_release);
  WakePlayer(nullptr);
  return nullptr;
}

// Text that goes into a quoted string unchanged.
bool WebPlainText(const char* text, size_t limit) {
  if (std::strlen(text) >= limit) {
    return false;
  }
  for (const char* c = text; *c != '\0'; ++c) {
    if (*c == '"' || *c == '\\' || static_cast<unsigned char>(*c) < 0x20) {
      return false;
    }
  }
  return true;
}

bool WebOpen(const char* url, const char* profile, const char* agent,
             const char* platform) {
  int expected = kWebIdle;
  if (url == nullptr || std::strlen(url) >= sizeof(g_web_url) ||
      std::strlen(profile) >= sizeof(g_web_profile) ||
      !WebPlainText(agent, sizeof(g_web_agent)) ||
      !WebPlainText(platform, sizeof(g_web_platform)) ||
      !g_web_state.compare_exchange_strong(expected, kWebOpening)) {
    return false;
  }
  if (!g_web_lock_ready) {
    InitSemaphore(&g_web_lock);
    g_web_lock_ready = true;
    std::memset(&g_web_client, 0, sizeof(g_web_client));
    std::memset(&g_web_render, 0, sizeof(g_web_render));
    std::memset(&g_web_life, 0, sizeof(g_web_life));
    WebBase(&g_web_client.base, sizeof(g_web_client));
    g_web_client.get_life_span_handler = WebGetLife;
    g_web_client.get_render_handler = WebGetRender;
    WebBase(&g_web_render.base, sizeof(g_web_render));
    g_web_render.get_view_rect = WebViewRect;
    g_web_render.on_paint = WebPaint;
    g_web_render.on_virtual_keyboard_requested = WebKeyboardWanted;
    WebBase(&g_web_life.base, sizeof(g_web_life));
    g_web_life.on_after_created = WebCreated;
    g_web_life.on_before_close = WebClosed;
  }
  std::strcpy(g_web_url, url);
  std::strcpy(g_web_profile, profile);
  std::strcpy(g_web_agent, agent);
  std::strcpy(g_web_platform, platform);
  g_web_view_width.store(InnerWidth(), std::memory_order_release);
  g_web_view_height.store(InnerHeight(), std::memory_order_release);
  g_web_browser_closed.store(false, std::memory_order_release);
  g_web_close_wanted.store(false, std::memory_order_release);
  g_web_first_frame.store(false, std::memory_order_release);
  g_web_keyboard.store(false, std::memory_order_release);
  g_web_keyboard_report.store(false, std::memory_order_release);
  g_web_references.store(0, std::memory_order_release);
  ObtainSemaphore(&g_web_lock);
  g_web_width = 0;
  g_web_height = 0;
  ReleaseSemaphore(&g_web_lock);
  pthread_attr_t attributes;
  pthread_attr_init(&attributes);
  pthread_attr_setdetachstate(&attributes, PTHREAD_CREATE_DETACHED);
  const bool started =
      pthread_create(&g_web_thread, &attributes, WebSessionMain, nullptr) == 0;
  pthread_attr_destroy(&attributes);
  if (!started) {
    g_web_state.store(kWebIdle, std::memory_order_release);
  }
  return started;
}

void WebClose() {
  if (g_web_state.load(std::memory_order_acquire) == kWebIdle) {
    return;
  }
  g_web_close_wanted.store(true, std::memory_order_release);
  WebWake();
}

bool WebActive() {
  const int state = g_web_state.load(std::memory_order_acquire);
  return state == kWebOpening || state == kWebShown;
}

unsigned WebModifiers(UWORD qualifier) {
  unsigned flags = 0;
  if (qualifier & (IEQUALIFIER_LSHIFT | IEQUALIFIER_RSHIFT)) {
    flags |= EVENTFLAG_SHIFT_DOWN;
  }
  if (qualifier & IEQUALIFIER_CONTROL) flags |= EVENTFLAG_CONTROL_DOWN;
  if (qualifier & (IEQUALIFIER_LALT | IEQUALIFIER_RALT)) {
    flags |= EVENTFLAG_ALT_DOWN;
  }
  if (qualifier & IEQUALIFIER_LEFTBUTTON) flags |= EVENTFLAG_LEFT_MOUSE_BUTTON;
  if (qualifier & IEQUALIFIER_RBUTTON) flags |= EVENTFLAG_RIGHT_MOUSE_BUTTON;
  return flags;
}

// A key for the page.  The engine wants the Windows virtual key, the USB
// usage of the physical key and, for a key that types, its character.
void WebKey(UWORD code, UWORD qualifier) {
  struct Key {
    UWORD raw;
    int windows;
    int usage;
  };
  static constexpr Key keys[] = {
      {0x4c, 0x26, 0x52}, {0x4d, 0x28, 0x51}, {0x4e, 0x27, 0x4f},
      {0x4f, 0x25, 0x50}, {0x44, 0x0d, 0x28}, {0x43, 0x0d, 0x58},
      {0x41, 0x08, 0x2a}, {0x42, 0x09, 0x2b}, {0x40, 0x20, 0x2c},
      {0x46, 0x2e, 0x4c},
  };
  const bool up = (code & 0x80) != 0;
  const UWORD raw = code & 0x7f;
  int windows = 0;
  int usage = 0;
  for (const Key& key : keys) {
    if (key.raw == raw) {
      windows = key.windows;
      usage = key.usage;
    }
  }
  char typed = 0;
  if (!up) {
    struct InputEvent event = {};
    event.ie_Class = IECLASS_RAWKEY;
    event.ie_Code = raw;
    event.ie_Qualifier = qualifier;
    char buffer[8];
    if (MapRawKey(&event, reinterpret_cast<STRPTR>(buffer), sizeof(buffer),
                  nullptr) == 1) {
      typed = buffer[0];
    }
  }
  if (windows == 0) {
    struct InputEvent event = {};
    event.ie_Class = IECLASS_RAWKEY;
    event.ie_Code = raw;
    char buffer[8];
    if (MapRawKey(&event, reinterpret_cast<STRPTR>(buffer), sizeof(buffer),
                  nullptr) != 1) {
      return;
    }
    const char plain = buffer[0];
    if (plain >= 'a' && plain <= 'z') {
      windows = plain - 'a' + 'A';
      usage = 0x04 + (plain - 'a');
    } else if (plain >= '1' && plain <= '9') {
      windows = plain;
      usage = 0x1e + (plain - '1');
    } else if (plain == '0') {
      windows = '0';
      usage = 0x27;
    } else {
      windows = static_cast<unsigned char>(plain);
    }
  }
  WebTask* task = WebNewTask(kWebKey);
  task->key.size = sizeof(task->key);
  task->key.type = up ? KEYEVENT_KEYUP : KEYEVENT_RAWKEYDOWN;
  task->key.modifiers = WebModifiers(qualifier);
  task->key.windows_key_code = windows;
  task->key.native_key_code = usage != 0 ? (0x070000 | usage) : 0;
  WebPost(task);
  if (!up && typed != 0 &&
      (static_cast<unsigned char>(typed) >= 0x20 || typed == '\r')) {
    WebTask* character = WebNewTask(kWebKey);
    character->key.size = sizeof(character->key);
    character->key.type = KEYEVENT_CHAR;
    character->key.modifiers = WebModifiers(qualifier);
    character->key.windows_key_code = static_cast<unsigned char>(typed);
    character->key.character = static_cast<unsigned char>(typed);
    character->key.unmodified_character = static_cast<unsigned char>(typed);
    WebPost(character);
  }
}

bool WebKeyboardOpen() {
  return WebActive() && g_web_keyboard.load(std::memory_order_acquire);
}

void WebKeyboardPutAway() {
  if (g_web_keyboard.exchange(false, std::memory_order_acq_rel)) {
    g_web_keyboard_report.store(true, std::memory_order_release);
    WakePlayer(nullptr);
  }
}

// The viewer asks for the keyboard, or sends it away.
void WebKeyboardToggle() {
  g_web_keyboard.store(!g_web_keyboard.load(std::memory_order_acquire),
                       std::memory_order_release);
  g_web_keyboard_report.store(true, std::memory_order_release);
  WakePlayer(nullptr);
}

// From the media center's own keyboard: text as typed, or one of its keys.
void WebType(const std::string& text) {
  for (const char c : text) {
    const unsigned char value = static_cast<unsigned char>(c);
    if (value < 0x20 || value > 0x7e) continue;
    WebTask* task = WebNewTask(kWebKey);
    task->key.size = sizeof(task->key);
    task->key.type = KEYEVENT_CHAR;
    task->key.windows_key_code = value;
    task->key.character = value;
    task->key.unmodified_character = value;
    WebPost(task);
  }
}

void WebPress(int windows, int usage, int character) {
  for (int step = 0; step < 3; ++step) {
    if (step == 1 && character == 0) continue;
    WebTask* task = WebNewTask(kWebKey);
    task->key.size = sizeof(task->key);
    task->key.type = step == 0 ? KEYEVENT_RAWKEYDOWN
                               : (step == 1 ? KEYEVENT_CHAR : KEYEVENT_KEYUP);
    task->key.windows_key_code = step == 1 ? character : windows;
    task->key.native_key_code = step == 1 ? 0 : (0x070000 | usage);
    if (step == 1) {
      task->key.character = character;
      task->key.unmodified_character = character;
    }
    WebPost(task);
  }
}

void WebPointer(int kind, WORD window_x, WORD window_y, UWORD qualifier,
                int button, int up, int delta) {
  WebTask* task = WebNewTask(kind);
  task->mouse.x = window_x - g_window->BorderLeft;
  task->mouse.y = window_y - g_window->BorderTop;
  task->mouse.modifiers = WebModifiers(qualifier);
  task->button = button;
  task->up = up;
  task->delta = delta;
  WebPost(task);
}

void WebResized() {
  if (!WebActive()) {
    return;
  }
  g_web_view_width.store(InnerWidth(), std::memory_order_release);
  g_web_view_height.store(InnerHeight(), std::memory_order_release);
  WebPost(WebNewTask(kWebResize));
}

// Flutter's render thread, its context current.
bool WebTexture(FlutterOpenGLTexture* texture) {
  bool available = false;
  if (!g_web_lock_ready) {
    return false;
  }
  ObtainSemaphore(&g_web_lock);
  if (g_web_pixels != nullptr && g_web_width != 0 && g_web_height != 0) {
    if (g_web_texture == 0) {
      glGenTextures(1, &g_web_texture);
      glBindTexture(GL_TEXTURE_2D, g_web_texture);
      glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MIN_FILTER, GL_LINEAR);
      glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MAG_FILTER, GL_LINEAR);
      glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_S, GL_CLAMP_TO_EDGE);
      glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_T, GL_CLAMP_TO_EDGE);
    } else {
      glBindTexture(GL_TEXTURE_2D, g_web_texture);
    }
    glPixelStorei(GL_UNPACK_ALIGNMENT, 4);
    if (g_web_texture_width != g_web_width ||
        g_web_texture_height != g_web_height) {
      glTexImage2D(GL_TEXTURE_2D, 0, GL_RGBA8, g_web_width, g_web_height, 0,
                   GL_BGRA, GL_UNSIGNED_BYTE, g_web_pixels);
      g_web_texture_width = g_web_width;
      g_web_texture_height = g_web_height;
    } else {
      glTexSubImage2D(GL_TEXTURE_2D, 0, 0, 0, g_web_width, g_web_height,
                      GL_BGRA, GL_UNSIGNED_BYTE, g_web_pixels);
    }
    texture->target = GL_TEXTURE_2D;
    texture->name = g_web_texture;
    texture->format = GL_RGBA8;
    texture->user_data = nullptr;
    texture->destruction_callback = nullptr;
    texture->width = g_web_width;
    texture->height = g_web_height;
    available = true;
  }
  ReleaseSemaphore(&g_web_lock);
  return available;
}

// The platform loop: pass on what the engine's tasks and the session thread
// left for it.
void WebPlatformTick() {
  if (g_web_frame_pending.exchange(false, std::memory_order_acq_rel) &&
      g_engine != nullptr) {
    FlutterEngineMarkExternalTextureFrameAvailable(g_engine, kWebTextureId);
  }
  if (g_web_keyboard_report.exchange(false, std::memory_order_acq_rel) &&
      g_engine != nullptr) {
    const char* text = g_web_keyboard.load(std::memory_order_acquire)
                           ? "keyboard:1"
                           : "keyboard:0";
    FlutterPlatformMessage message = {};
    message.struct_size = sizeof(message);
    message.channel = "vysetv/web-state";
    message.message = reinterpret_cast<const uint8_t*>(text);
    message.message_size = std::strlen(text);
    FlutterEngineSendPlatformMessage(g_engine, &message);
  }
  const int report = g_web_report.exchange(0, std::memory_order_acq_rel);
  if (report == 0 || g_engine == nullptr) {
    return;
  }
  if (report == 1) {
    int opening = kWebOpening;
    g_web_state.compare_exchange_strong(opening, kWebShown);
  }
  std::string text = report == 1 ? "shown" : (report == 2 ? "closed" : "failed:");
  if (report == 3) {
    text += g_web_error;
  }
  FlutterPlatformMessage message = {};
  message.struct_size = sizeof(message);
  message.channel = "vysetv/web-state";
  message.message = reinterpret_cast<const uint8_t*>(text.data());
  message.message_size = text.size();
  FlutterEngineSendPlatformMessage(g_engine, &message);
}
