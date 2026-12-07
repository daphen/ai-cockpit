#include "TermView.h"

#include <QPainter>
#include <QPainterPath>
#include <QKeyEvent>
#include <QMouseEvent>
#include <QWheelEvent>
#include <QFontMetrics>
#include <QGuiApplication>
#include <QClipboard>
#include <QFileSystemWatcher>
#include <QCoreApplication>
#include <QLocalSocket>
#include <QQuickWindow>
#include <QString>
#include <cmath>

#include <signal.h>    // killpg on teardown, SIGPIPE
#include <sys/wait.h>
#include <sys/prctl.h>
#include <unistd.h>
#include <poll.h>
#include <fcntl.h>
#include <time.h>
#include <algorithm>
#include <fstream>
#include <sstream>
#include <string>
#include <vector>
#include <cstdlib>
#include <cstring>
#include <cstdio>
#include <cerrno>

static QByteArray cockpitEnv(const char *name) {
  const QByteArray current = qgetenv((QByteArray("COCKPIT_") + name).constData());
  return current.isEmpty() ? qgetenv((QByteArray("HEIDR_") + name).constData()) : current;
}

namespace {

bool liveNvimSocket(const QString &path) {
  QLocalSocket probe;
  probe.connectToServer(path);
  const bool live = probe.waitForConnected(150);
  probe.abort();
  return live;
}

QString nvimSocketForInstance() {
  QByteArray instance = qgetenv("COCKPIT_INSTANCE");
  if (instance.isEmpty()) instance = QByteArray("pid-") + QByteArray::number(::getpid());
  for (char &c : instance)
    if (!((c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') ||
          (c >= '0' && c <= '9') || c == '-' || c == '_' || c == '.')) c = '_';
  instance = instance.left(48);
  const QByteArray runtime = qgetenv("XDG_RUNTIME_DIR");
  const QString base = runtime.isEmpty() ? QStringLiteral("/tmp") : QString::fromUtf8(runtime);
  return base + QStringLiteral("/cockpit-nvim-") + QString::fromUtf8(instance) + QStringLiteral(".sock");
}

class NvimOwner {
public:
  bool ensure(const QString &socket) {
    if (pid_ > 0) {
      int status = 0;
      if (::waitpid(pid_, &status, WNOHANG) == 0)
        return socket_ == socket && liveNvimSocket(socket);
      pid_ = -1;
    }
    // Native :restart replaces our child while preserving the socket we own.
    if (liveNvimSocket(socket)) return socket_ == socket;
    const QByteArray path = socket.toUtf8();
    ::unlink(path.constData());

    pid_ = ::fork();
    if (pid_ < 0) return false;
    if (pid_ == 0) {
      ::prctl(PR_SET_PDEATHSIG, SIGTERM);
      if (::getppid() == 1) _exit(1);
      ::setsid();
      ::unsetenv("NVIM");
      ::setenv("TERM", "xterm-256color", 1);
      ::setenv("COLORTERM", "truecolor", 1);
      ::setenv("COCKPIT_COCKPIT", "1", 1);
      ::setenv("HEIDR_COCKPIT", "1", 1);
      ::setenv("NVIM_LISTEN_ADDRESS", path.constData(), 1);
      ::execlp("nvim", "nvim", "--headless", "--listen", path.constData(),
               "--cmd", "let $NVIM_LISTEN_ADDRESS = v:servername",
               "-c", "set shortmess+=I", (char *)nullptr);
      _exit(127);
    }
    socket_ = socket;
    if (!shutdownHook_) {
      QObject::connect(QCoreApplication::instance(), &QCoreApplication::aboutToQuit,
                       [this] { shutdown(); });
      shutdownHook_ = true;
    }
    for (int i = 0; i < 60; ++i) {
      if (liveNvimSocket(socket_)) return true;
      int status = 0;
      if (::waitpid(pid_, &status, WNOHANG) == pid_) {
        pid_ = -1;
        break;
      }
      struct timespec ts { 0, 50 * 1000 * 1000 };
      ::nanosleep(&ts, nullptr);
    }
    shutdown();
    return false;
  }

  void shutdown() {
    if (pid_ > 0) {
      ::killpg(pid_, SIGTERM);
      for (int i = 0; i < 50; ++i) {
        if (::waitpid(pid_, nullptr, WNOHANG) == pid_) { pid_ = -1; break; }
        struct timespec ts { 0, 10 * 1000 * 1000 };
        ::nanosleep(&ts, nullptr);
      }
      if (pid_ > 0) {
        ::killpg(pid_, SIGKILL);
        ::waitpid(pid_, nullptr, 0);
        pid_ = -1;
      }
    }
    if (!socket_.isEmpty()) ::unlink(socket_.toUtf8().constData());
  }

private:
  pid_t pid_ = -1;
  QString socket_;
  bool shutdownHook_ = false;
};

NvimOwner &nvimOwner() {
  static NvimOwner owner;
  return owner;
}

}

// librio's callbacks may fire on its PTY IO thread, which rio_surface_free does not
// join — so a raw TermView* in userdata could dangle for a moment during teardown.
// Callbacks carry an opaque id instead and resolve it here; the destructor unregisters
// under the same lock, after which no callback can reach the dying object.
namespace {
std::mutex g_bridgeMtx;
std::unordered_map<uintptr_t, TermView *> g_bridges;
uintptr_t g_nextBridge = 1;
}

// Default 16-color palette (xterm), overridden by the theme file in loadThemeColors.
static const rio_rgb_s kDefaultAnsi[16] = {
  {0x00, 0x00, 0x00}, {0xcd, 0x00, 0x00}, {0x00, 0xcd, 0x00}, {0xcd, 0xcd, 0x00},
  {0x00, 0x00, 0xee}, {0xcd, 0x00, 0xcd}, {0x00, 0xcd, 0xcd}, {0xe5, 0xe5, 0xe5},
  {0x7f, 0x7f, 0x7f}, {0xff, 0x00, 0x00}, {0x00, 0xff, 0x00}, {0xff, 0xff, 0x00},
  {0x5c, 0x5c, 0xff}, {0xff, 0x00, 0xff}, {0x00, 0xff, 0xff}, {0xff, 0xff, 0xff},
};

static inline QColor toQ(const rio_rgb_s &c) { return QColor(c.r, c.g, c.b); }
static inline QColor toQ(const rio_color_s &c) { return QColor(c.r, c.g, c.b); }
static inline QRgb toRgb(const rio_rgb_s &c) { return qRgb(c.r, c.g, c.b); }
static inline QRgb toRgb(const rio_color_s &c) { return qRgb(c.r, c.g, c.b); }
static inline bool isBatchableAscii(uint32_t cp) {
  return (cp >= '0' && cp <= '9') || (cp >= 'A' && cp <= 'Z') ||
         (cp >= 'a' && cp <= 'z') || cp == '_';
}

// rio-vt StyleFlags (librio.h: rio_cell_s.style_flags bits 0..10).
enum : uint16_t {
  kStyleInverse   = 1u << 0,
  kStyleBold      = 1u << 1,
  kStyleItalic    = 1u << 2,
  kStyleDim       = 1u << 3,
  kStyleHidden    = 1u << 4,
  kStyleStrikeout = 1u << 5,
  kStyleUnderlineAny = (1u << 6) | (1u << 7) | (1u << 8) | (1u << 9) | (1u << 10),
};

TermView::TermView(QQuickItem *parent) : QQuickPaintedItem(parent) {
  setFlag(ItemHasContents, true);
  setAcceptedMouseButtons(Qt::AllButtons);
  setFocus(true);

  nvimSocket_ = nvimSocketForInstance();
  if (cockpitEnv("COCKPIT_CMD").isEmpty() && !nvimOwner().ensure(nvimSocket_))
    qFatal("TermView refused live or unavailable nvim socket: %s", qPrintable(nvimSocket_));

  // Match the RAIL's text rendering so the two panes look like one app: same family,
  // sized in PIXELS like QsLib does (Theme.fontSize + n), and the DEFAULT hinting
  // preference. PreferNoHinting was chosen to imitate kitty, but the rail's QML Text
  // uses Quickshell's forced NativeRendering with default hinting, so the terminal
  // read visibly lighter/softer than the panel beside it.
  font_ = QFont("GeistMono Nerd Font");
  font_.setStyleHint(QFont::Monospace);
  // Tunable at runtime so rendering can be judged side by side without a rebuild:
  //   COCKPIT_HINTING = none | slight | full | default (default: rail-like)
  //   COCKPIT_FONT_PX = <pixels>                        (default: 17 ≈ 13pt at 96dpi)
  {
    const QByteArray h = cockpitEnv("HINTING");
    QFont::HintingPreference hp = QFont::PreferDefaultHinting;
    if (h == "none")   hp = QFont::PreferNoHinting;
    if (h == "slight") hp = QFont::PreferVerticalHinting;   // vertical stems only
    if (h == "full")   hp = QFont::PreferFullHinting;
    font_.setHintingPreference(hp);
    bool ok = false;
    const int px = cockpitEnv("FONT_PX").toInt(&ok);
    font_.setPixelSize(ok && px >= 8 && px <= 48 ? px : 17);
  }
  // kitty's `symbol_map U+E000-U+E4FF QsIcons` has no Qt equivalent, and the range
  // collides with the Nerd Font's Seti block — so without an explicit per-codepoint
  // font the rail's Nucleo icons silently render as the WRONG glyph.
  iconFont_ = QFont("QsIcons");
  iconFont_.setHintingPreference(font_.hintingPreference());
  iconFont_.setPixelSize(font_.pixelSize());

  QFontMetricsF fm(font_);
  const double natural = fm.height();
  baseCellW_ = fm.horizontalAdvance(QChar('M'));
  baseCellH_ = natural * 1.25;                // kitty modify_font cell_height 125%
  baseAscent_ = fm.ascent() + (baseCellH_ - natural) / 2.0;   // center glyph in cell
  applyMetrics(1.0);
  setImplicitSize(cols_ * cellW_ + padL_ + padR_,
                  rows_ * cellH_ + padT_ + padB_);

  // librio's wake pipes are written from signal handlers and expect EPIPE, so the
  // host must not die on SIGPIPE (librio.h). Once per process.
  static bool s_sigpipeIgnored = false;
  if (!s_sigpipeIgnored) { ::signal(SIGPIPE, SIG_IGN); s_sigpipeIgnored = true; }

  // A self-pipe lets librio's IO thread (wakeup_cb) and the GUI thread break the
  // worker's blocking poll(). Created BEFORE the surface: the child starts talking
  // the moment it is spawned.
  if (pipe(wakePipe_) != 0) qFatal("wake pipe failed");
  for (int i = 0; i < 2; ++i) {
    fcntl(wakePipe_[i], F_SETFL, fcntl(wakePipe_[i], F_GETFL) | O_NONBLOCK);
    fcntl(wakePipe_[i], F_SETFD, fcntl(wakePipe_[i], F_GETFD) | FD_CLOEXEC);
  }

  // Colors are process-wide in librio (one theme resolves every surface's cells);
  // this process hosts one terminal, so that is exactly the desktop theme.
  loadThemeColors();  // fg/bg/cursor + palette 0-15 for the current theme mode
  applyThemeColors();

  // Live light/dark flip: reload colors when ~/.config/theme_mode changes.
  themeWatcher_ = new QFileSystemWatcher(this);
  {
    const char *home = getenv("HOME");
    QString tm = QString::fromStdString(std::string(home ? home : "") + "/.config/theme_mode");
    themeWatcher_->addPath(tm);
    connect(themeWatcher_, &QFileSystemWatcher::fileChanged, this, [this, tm](const QString &) {
      { std::lock_guard<std::mutex> lk(cmdMtx_); themeReload_ = true; }
      wakeWorker();   // colours are re-resolved on the worker's next snapshot
      if (!themeWatcher_->files().contains(tm)) themeWatcher_->addPath(tm);  // re-arm after rewrite
    });
  }

  startFrontend();
}

QString TermView::localNvimSocket() const { return nvimSocketForInstance(); }

QString TermView::clipboardText(const QString &kind) const {
  return QGuiApplication::clipboard()->text(kind == "*" ? QClipboard::Selection : QClipboard::Clipboard);
}

void TermView::setNvimSocket(const QString &socket) {
  const QString next = socket.isEmpty() ? localNvimSocket() : socket;
  if (next == nvimSocket_) return;
  stopFrontend();
  nvimSocket_ = next;
  startFrontend();
  emit nvimSocketChanged();
}

void TermView::startFrontend() {
  quit_.store(false);
  closed_.store(false);
  kittyCache_.clear();
  backFrame_ = QImage();
  { std::lock_guard<std::mutex> lk(frameMtx_); frame_ = QImage(); }
  {
    std::lock_guard<std::mutex> lk(g_bridgeMtx);
    bridgeId_ = g_nextBridge++;
    g_bridges[bridgeId_] = this;
  }
  rio_runtime_config_s rc{};
  rc.userdata = reinterpret_cast<void *>(bridgeId_);
  rc.wakeup_cb = &TermView::onWakeup;
  rc.action_cb = &TermView::onAction;
  rc.clipboard_write_cb = &TermView::onClipboardWrite;
  rc.close_surface_cb = &TermView::onCloseSurface;
  engine_ = rio_engine_new(&rc);
  if (!engine_) qFatal("rio_engine_new failed");
  applyThemeColors();
  createSurface();
  wViewW_ = width() > 0 ? (int)width() : (int)(cols_ * cellW_ + padL_ + padR_);
  wViewH_ = height() > 0 ? (int)height() : (int)(rows_ * cellH_ + padT_ + padB_);
  worker_ = std::thread(&TermView::workerLoop, this);
}

TermView::~TermView() {
  stopFrontend();
  if (wakePipe_[0] >= 0) ::close(wakePipe_[0]);
  if (wakePipe_[1] >= 0) ::close(wakePipe_[1]);
}

void TermView::stopFrontend() {
  quit_.store(true);
  wakeWorker();
  if (worker_.joinable()) worker_.join();   // frees the render state on its way out
  {
    std::lock_guard<std::mutex> lk(g_bridgeMtx);
    g_bridges.erase(bridgeId_);   // no callback reaches this object past here
  }
  // Hang up the pty and SIGHUP the shell (librio does both), then take the whole
  // tree with us. The child is a SESSION LEADER, so its pgid is its pid and one
  // killpg reaches fish and everything it started. Hanging up alone was not enough —
  // nvim survived it, so every relaunch of the cockpit orphaned another editor (30 of
  // them after an afternoon of restarts), and those orphans still hold the nvim
  // server socket, which is what made live-follow land in the wrong place.
  if (surface_) { rio_surface_free(surface_); surface_ = nullptr; }
  if (child_ > 0) {
    ::killpg(child_, SIGHUP);
    bool gone = false;
    for (int i = 0; i < 20; ++i) {                 // ~200ms for a clean exit
      const pid_t r = ::waitpid(child_, nullptr, WNOHANG);
      if (r == child_ || (r < 0 && errno == ECHILD)) { gone = true; break; }  // ECHILD: librio reaped it
      struct timespec ts { 0, 10 * 1000 * 1000 };
      ::nanosleep(&ts, nullptr);
    }
    if (!gone) { ::killpg(child_, SIGKILL); ::waitpid(child_, nullptr, 0); }
    child_ = -1;
  }
  if (engine_) { rio_engine_free(engine_); engine_ = nullptr; }
}

void TermView::onWakeup(void *userdata, rio_surface_id_t) {
  // IO thread. Only flag/schedule here — never call back into rio_* (librio.h).
  std::lock_guard<std::mutex> lk(g_bridgeMtx);
  auto it = g_bridges.find(reinterpret_cast<uintptr_t>(userdata));
  if (it != g_bridges.end()) it->second->wakeWorker();
}

void TermView::onClipboardWrite(void *userdata, rio_surface_id_t, uint8_t kind, const char *utf8) {
  const QString text = QString::fromUtf8(utf8);
  std::lock_guard<std::mutex> lk(g_bridgeMtx);
  auto it = g_bridges.find(reinterpret_cast<uintptr_t>(userdata));
  if (it == g_bridges.end()) return;
  QMetaObject::invokeMethod(it->second, [text, kind] {
    QGuiApplication::clipboard()->setText(text, kind == 1 ? QClipboard::Selection : QClipboard::Clipboard);
  }, Qt::QueuedConnection);
}

void TermView::onAction(void *userdata, rio_surface_id_t, rio_action_s action) {
  if (action.tag != RIO_ACTION_CURSOR_BLINKING_CHANGE) return;
  std::lock_guard<std::mutex> lk(g_bridgeMtx);
  auto it = g_bridges.find(reinterpret_cast<uintptr_t>(userdata));
  if (it != g_bridges.end()) it->second->wakeWorker();
}

void TermView::onCloseSurface(void *userdata, rio_surface_id_t) {
  std::lock_guard<std::mutex> lk(g_bridgeMtx);
  auto it = g_bridges.find(reinterpret_cast<uintptr_t>(userdata));
  if (it == g_bridges.end()) return;
  it->second->closed_.store(true);
  it->second->wakeWorker();   // present the child's final frame, then stop
}

void TermView::setActive(bool a) {
  if (a == active_.load()) return;
  active_.store(a);
  emit activeChanged();
  { std::lock_guard<std::mutex> lk(cmdMtx_); repaintReq_ = true; }
  wakeWorker();   // worker re-renders so the cursor shows/hides immediately
}

static bool parseHex(const std::string &s, rio_rgb_s &out) {
  unsigned r, g, b;
  if (s.size() < 7 || s[0] != '#') return false;
  if (sscanf(s.c_str(), "#%2x%2x%2x", &r, &g, &b) != 3) return false;
  out.r = (uint8_t)r; out.g = (uint8_t)g; out.b = (uint8_t)b;
  return true;
}

void TermView::loadThemeColors() {
  // Reset before overriding: defaults for anything the theme file leaves out.
  for (int i = 0; i < 16; ++i) colors_.ansi[i] = kDefaultAnsi[i];
  colors_.foreground = {0xdd, 0xdd, 0xdd};
  colors_.background = {0x1e, 0x1e, 0x2e};
  colors_.cursor     = {0xdd, 0xdd, 0xdd};
  const char *home = getenv("HOME");
  if (!home) return;
  // Current theme mode (light/dark) → the matching generated kitty palette.
  std::string mode = "dark";
  {
    std::ifstream mf(std::string(home) + "/.config/theme_mode");
    std::string m;
    if (mf && std::getline(mf, m)) {
      m.erase(0, m.find_first_not_of(" \t\r\n"));
      auto e = m.find_last_not_of(" \t\r\n");
      if (e != std::string::npos) m.erase(e + 1);
      if (m == "light" || m == "dark") mode = m;
    }
  }
  std::ifstream f(std::string(home) + "/.config/kitty/" + mode + "-theme.auto.conf");
  if (!f) return;
  std::string line;
  while (std::getline(f, line)) {
    std::istringstream is(line);
    std::string key, val;
    if (!(is >> key >> val)) continue;
    rio_rgb_s c;
    if (!parseHex(val, c)) continue;
    if (key == "background") colors_.background = c;
    else if (key == "foreground") colors_.foreground = c;
    else if (key == "cursor") colors_.cursor = c;
    else if (key.rfind("color", 0) == 0) {
      // librio takes the 16 ANSI slots; 16-255 are the fixed xterm cube it owns.
      int idx = atoi(key.c_str() + 5);
      if (idx >= 0 && idx < 16) colors_.ansi[idx] = c;
    }
  }
}

void TermView::applyThemeColors() {
  // Process-wide: cells re-resolve on the next snapshot read, no re-snapshot needed.
  rio_set_colors(&colors_);
}

void TermView::createSurface() {
  // librio spawns the child itself (inheriting this process's environment, plus TERM
  // and COLORTERM which it sets: rio's terminfo when installed, else xterm-256color),
  // so the cockpit's own variables are exported here before the spawn.
  setenv("COCKPIT_COCKPIT", "1", 1);
  setenv("HEIDR_COCKPIT", "1", 1);
  // nvim RPC socket so the rail can open files in the running nvim (nvim-follow).
  setenv("NVIM_LISTEN_ADDRESS", nvimSocket_.toUtf8().constData(), 1);

  const char *sh = getenv("SHELL");
  if (!sh || !*sh) sh = "/bin/bash";
  // Auto-launch nvim in the pane; drop to a login shell when it exits.
  // Override with COCKPIT_COCKPIT_CMD; the legacy HEIDR_ name still works.
  // Never unlink before binding: nvim handles stale sockets, while the private path above
  // prevents a live instance from being stolen.
  const QByteArray cmdEnv = cockpitEnv("COCKPIT_CMD");
  const char *cmd = cmdEnv.constData();
  if (!cmd || !*cmd) cmd = nvimSocket_ == localNvimSocket()
    ? "nvim --server \"$NVIM_LISTEN_ADDRESS\" --remote-ui; exec \"$SHELL\" -l"
    : "exec sh -c 'while :; do nvim --server \"$NVIM_LISTEN_ADDRESS\" --remote-ui; sleep 1; done'";
  // A named program is spawned as given (no login wrapper), so `-l -c` reproduces
  // the login shell the cockpit always had.
  const char *args[] = { "-l", "-c", cmd };

  rio_surface_config_s sc{};
  sc.shell = sh;
  sc.working_dir = nullptr;   // inherit
  sc.cols = (uint16_t)cols_;
  sc.rows = (uint16_t)rows_;
  // DEVICE cell sizes: kitty-graphics placements map pixels onto cells from these.
  sc.pixel_width  = (uint16_t)(cols_ * cellWD_);
  sc.pixel_height = (uint16_t)(rows_ * cellHD_);
  sc.scrollback = 10000;
  sc.args = args;
  sc.args_len = 3;
  surface_ = rio_surface_new(engine_, &sc);
  if (!surface_) qFatal("rio_surface_new failed");
  child_ = (pid_t)rio_surface_child_pid(surface_);   // remember it so teardown can take the shell tree with us
}

void TermView::wakeWorker() {
  if (wakePipe_[1] >= 0) { char b = 1; ssize_t w = ::write(wakePipe_[1], &b, 1); (void)w; }
}

void TermView::workerLoop() {
  // Render-state calls must all come from one thread (librio.h) — this one.
  state_ = rio_render_state_new(surface_);
  if (!state_) { qWarning("rio_render_state_new failed"); return; }
  int lastCols = cols_, lastRows = rows_;
  bool dirty = true;   // first frame

  while (!quit_.load()) {
    struct pollfd fd;
    fd.fd = wakePipe_[0]; fd.events = POLLIN; fd.revents = 0;
    // No wait on the first pass: present the initial frame before the child speaks.
    int pr = ::poll(&fd, 1, dirty ? 0 : -1);
    if (pr < 0) { if (errno == EINTR) continue; break; }
    if (quit_.load()) break;

    if (fd.revents & POLLIN) {
      char drain[256]; while (::read(wakePipe_[0], drain, sizeof(drain)) > 0) {}
      // librio coalesces one nvim redraw burst into one wakeup and buffers
      // synchronized updates (mode 2026) inside the parser, so any wake is a frame
      // worth presenting — no mid-burst half frames to gate here.
      dirty = true;
    }

    bool doResize = false, doTheme = false, doRepaint = false;
    decltype(resize_) rz{};
    {
      std::lock_guard<std::mutex> lk(cmdMtx_);
      if (resize_.pending) { rz = resize_; resize_.pending = false; doResize = true; }
      doTheme = themeReload_;   themeReload_ = false;
      doRepaint = repaintReq_;  repaintReq_ = false;
    }
    if (doTheme)   { loadThemeColors(); applyThemeColors(); dirty = true; }
    if (doResize) {
      if (std::abs(rz.dpr - wDpr_) > 0.001) { wDpr_ = rz.dpr; applyMetrics(wDpr_); }
      if (rz.cols != lastCols || rz.rows != lastRows) {
        cols_ = rz.cols; rows_ = rz.rows;
        // librio reflows the grid AND pushes TIOCSWINSZ (SIGWINCH → shell/nvim reflow).
        // DEVICE pixel sizes: kitty-graphics placements compute pixel rects from these,
        // and the worker paints in device pixels — logical here would blit images at
        // 1/dpr scale.
        rio_surface_resize(surface_, (uint16_t)cols_, (uint16_t)rows_,
                           (uint16_t)(cols_ * cellWD_), (uint16_t)(rows_ * cellHD_));
        lastCols = cols_; lastRows = rows_;
      }
      wViewW_ = rz.viewW; wViewH_ = rz.viewH;
      dirty = true;
    }
    if (doRepaint) dirty = true;

    if (!dirty) continue;

    rio_render_state_update(state_);
    renderFrame(backFrame_);
    rio_render_state_reset_dirty(state_);
    { std::lock_guard<std::mutex> lk(frameMtx_); std::swap(frame_, backFrame_); }
    dirty = false;
    QMetaObject::invokeMethod(this, [this] { update(); }, Qt::QueuedConnection);

    if (closed_.load()) break;   // child exited (shell/nvim): its final frame is up
  }
  rio_render_state_free(state_);
  state_ = nullptr;
}

void TermView::pasteText(const QString &t) {
  if (t.isEmpty() || !surface_) return;
  const QByteArray u = t.toUtf8();
  // Bracketed when the program enabled mode 2004; input entry points are thread-safe.
  rio_surface_paste(surface_, u.constData(), (size_t)u.size());
}

// Snap the cell box + padding to whole DEVICE pixels for this ratio. Everything the
// renderer positions is a multiple of cellW/cellH offset by the pads, so if those are
// exact device-pixel multiples then every glyph origin is too — which is what keeps
// stem weights identical across columns instead of alternating crisp/smeared.
// Qt applies DPR to textureSize itself; this API takes logical dimensions.
void TermView::syncTextureSize(qreal dpr) {
  if (dpr <= 0) dpr = 1.0;
  const qreal wantW = width() * dpr, wantH = height() * dpr;
  const bool exact = std::abs(wantW - std::round(wantW)) <= 0.01 &&
                     std::abs(wantH - std::round(wantH)) <= 0.01;
  // Only report a mismatch that SURVIVES: Qt hands out dpr 1, then 2, then the real
  // ratio during startup, and the item re-snaps at each step. Warning on the way through
  // told me the mapping was broken when the settled state was already exact.
  if (!exact) {
    QMetaObject::invokeMethod(this, [this] {
      const qreal r = guiDpr_ > 0 ? guiDpr_ : 1.0;
      const qreal w = width() * r, h = height() * r;
      if (std::abs(w - std::round(w)) > 0.01 || std::abs(h - std::round(h)) > 0.01)
        qWarning("TermView: settled size %gx%g at dpr %g is not device-pixel exact — "
                 "frames resample, glyph stems will look uneven", width(), height(), r);
    }, Qt::QueuedConnection);
  }
  const int tw = std::max(1, (int)std::round(width()));
  const int th = std::max(1, (int)std::round(height()));
  if (textureSize() != QSize(tw, th)) setTextureSize(QSize(tw, th));
}

void TermView::applyMetrics(qreal dpr) {
  if (dpr <= 0) dpr = 1.0;
  // Metrics are measured on the DEVICE-sized font and kept as integers; the logical
  // mirrors are exact divisions. Measuring at the render size (instead of scaling
  // logical measurements) is kitty's model — a face's advance at 30px is not 1.75x
  // its advance at 17px, and the mismatch is where fractional cell drift came from.
  fontD_ = font_;
  fontD_.setPixelSize(std::max(1, (int)std::round(font_.pixelSize() * dpr)));
  fontBoldD_ = fontD_;
  fontBoldD_.setBold(true);
  iconFontD_ = iconFont_;
  iconFontD_.setPixelSize(fontD_.pixelSize());
  QFontMetricsF dm(fontD_);
  QFontMetricsF dbm(fontBoldD_);
  const qreal natural = dm.height();
  cellWD_ = std::max(1, (int)std::round(dm.horizontalAdvance(QChar('M'))));
  const QString tenM = QStringLiteral("MMMMMMMMMM");
  exactCellAdvance_ =
    std::abs(dm.horizontalAdvance(QChar('M')) - cellWD_) < 0.01 &&
    std::abs(dm.horizontalAdvance(tenM) - 10.0 * cellWD_) < 0.05 &&
    std::abs(dbm.horizontalAdvance(tenM) - 10.0 * cellWD_) < 0.05;
  cellHD_ = std::max(1, (int)std::round(natural * 1.25));   // kitty modify_font cell_height 125%
  ascD_   = (int)std::round(dm.ascent() + (cellHD_ - natural) / 2.0);  // center glyph in cell
  padTD_  = (int)std::round(18 * dpr); padRD_ = (int)std::round(basePadR_ * dpr);
  padBD_  = 0; padLD_ = (int)std::round(basePadL_ * dpr);
  cellW_  = cellWD_ / dpr;  cellH_ = cellHD_ / dpr;  ascent_ = ascD_ / dpr;
  padT_   = padTD_ / dpr;   padR_  = padRD_ / dpr;   padB_ = 0; padL_ = padLD_ / dpr;
  hugGridRight(width());
  basePadT_ = padT_; basePadB_ = padB_;
}

void TermView::geometryChange(const QRectF &n, const QRectF &o) {
  QQuickPaintedItem::geometryChange(n, o);
  if (n.size() == o.size()) return;
  relayoutGrid();
}

// Re-derive the grid from the CURRENT size and the CURRENT cell metrics. Both inputs
// move: the size on a window resize, and the metrics whenever the device-pixel ratio
// lands (applyMetrics snaps cellW_/cellH_ to the ratio). The ctor lays out at ratio 1
// and the real ratio arrives after the first frame, so on a fresh window the grid was
// sized with ratio-1 cells and rows*cellH_ no longer filled the height — the strip of
// dead space under the statusline that vanished the moment you resized anything.
void TermView::relayoutGrid() {
  if (cellW_ <= 0 || cellH_ <= 0) return;
  const qreal w = width(), h = height();
  if (w <= 0 || h <= 0) return;
  const int c = std::max(1, (int)((w - basePadL_ - basePadR_) / cellW_));
  // The fractional-cell leftover used to pile up on the RIGHT, so lualine stopped
  // up to a cell short of the rail divider — bias it onto the left edge instead,
  // keeping the grid's right edge hugged at exactly basePadR_.
  hugGridRight(w);
  // Rows never divide the height exactly, and the remainder used to pile up at the
  // bottom as a dead band below the statusline — with the cursor occasionally drawn
  // into it, which is what the stray dash past the lualine was. Split the remainder
  // top/bottom so it reads as symmetric padding instead of a gap.
  const int r = std::max(1, (int)((h - basePadT_ - basePadB_) / cellH_));
  centerGrid(h, r);
  const qreal dpr = window() ? window()->effectiveDevicePixelRatio() : 1.0;
  syncTextureSize(dpr);
  {
    std::lock_guard<std::mutex> lk(cmdMtx_);
    resize_ = { true, c, r, (int)w, (int)h, dpr };
  }
  wakeWorker();   // worker applies rio_surface_resize (grid + TIOCSWINSZ) + re-renders
}

// Distribute the vertical remainder around the grid. basePad* is the design padding
// (kitty's window_padding_width); anything left over after whole rows is shared between
// top and bottom so no unexplained strip survives at one edge.
void TermView::hugGridRight(qreal viewW) {
  if (cellW_ <= 0 || viewW <= 0) return;
  const int c = std::max(1, (int)((viewW - basePadL_ - basePadR_) / cellW_));
  qreal slack = viewW - basePadL_ - basePadR_ - c * cellW_;
  if (slack < 0) slack = 0;
  padL_ = basePadL_ + slack;
  padR_ = basePadR_;
  const qreal d = guiDpr_ > 0 ? guiDpr_ : 1.0;
  padLD_ = (int)std::round(padL_ * d);
  padRD_ = (int)std::round(padR_ * d);
}

void TermView::centerGrid(qreal viewH, int rows) {
  const qreal used = rows * cellH_;
  qreal slack = viewH - used - basePadT_ - basePadB_;
  if (slack < 0) slack = 0;
  const qreal half = std::floor(slack / 2.0);
  padT_ = basePadT_ + half;
  padB_ = basePadB_ + (slack - half);
  // The worker paints with the DEVICE pads — keep them in step with the centering.
  const qreal d = guiDpr_ > 0 ? guiDpr_ : 1.0;
  padTD_ = (int)std::round(padT_ * d);
  padBD_ = (int)std::round(padB_ * d);
}

bool TermView::drawBoxChar(QPainter *p, qreal x, qreal y, uint32_t cp, const QColor &fg) {
  // One antialiased pen for EVERY segment (straight, tee, corner) so lines and
  // corners have identical weight — kitty-style uniform box-drawing. Pixel-snap
  // the center lines (+0.5) so 1px strokes stay crisp.
  const qreal t = std::max<qreal>(1.0, cellWD_ / 8.0);
  const qreal mx = std::floor(x + cellWD_ / 2.0) + 0.5;
  const qreal my = std::floor(y + cellHD_ / 2.0) + 0.5;
  const qreal x0 = x, x2 = x + cellWD_, y0 = y, y2 = y + cellHD_;
  p->save();
  p->setRenderHint(QPainter::Antialiasing, true);
  QPen pen(fg); pen.setWidthF(t); pen.setCapStyle(Qt::FlatCap); pen.setJoinStyle(Qt::MiterJoin);
  p->setPen(pen); p->setBrush(Qt::NoBrush);
  auto H = [&](qreal a, qreal b) { p->drawLine(QPointF(a, my), QPointF(b, my)); };
  auto V = [&](qreal a, qreal b) { p->drawLine(QPointF(mx, a), QPointF(mx, b)); };
  bool ok = true;
  switch (cp) {
    case 0x2500: H(x0, x2); break;                       // ─
    case 0x2502: V(y0, y2); break;                       // │
    case 0x250C: H(mx, x2); V(my, y2); break;            // ┌
    case 0x2510: H(x0, mx); V(my, y2); break;            // ┐
    case 0x2514: H(mx, x2); V(y0, my); break;            // └
    case 0x2518: H(x0, mx); V(y0, my); break;            // ┘
    case 0x251C: V(y0, y2); H(mx, x2); break;            // ├
    case 0x2524: V(y0, y2); H(x0, mx); break;            // ┤
    case 0x252C: H(x0, x2); V(my, y2); break;            // ┬
    case 0x2534: H(x0, x2); V(y0, my); break;            // ┴
    case 0x253C: H(x0, x2); V(y0, y2); break;            // ┼
    case 0x256D: case 0x256E: case 0x256F: case 0x2570: {   // ╭ ╮ ╯ ╰ rounded
      pen.setJoinStyle(Qt::RoundJoin); p->setPen(pen);
      const qreal r = std::min(cellWD_, cellHD_) * 0.4;
      QPainterPath pp;
      if (cp == 0x256D)      { pp.moveTo(x2, my); pp.lineTo(mx + r, my); pp.arcTo(QRectF(mx, my, 2 * r, 2 * r), 90, 90);          pp.lineTo(mx, y2); }
      else if (cp == 0x256E) { pp.moveTo(x0, my); pp.lineTo(mx - r, my); pp.arcTo(QRectF(mx - 2 * r, my, 2 * r, 2 * r), 90, -90);  pp.lineTo(mx, y2); }
      else if (cp == 0x2570) { pp.moveTo(x2, my); pp.lineTo(mx + r, my); pp.arcTo(QRectF(mx, my - 2 * r, 2 * r, 2 * r), 270, -90); pp.lineTo(mx, y0); }
      else                   { pp.moveTo(x0, my); pp.lineTo(mx - r, my); pp.arcTo(QRectF(mx - 2 * r, my - 2 * r, 2 * r, 2 * r), 270, 90); pp.lineTo(mx, y0); }
      p->drawPath(pp);
      break;
    }
    default: ok = false;
  }
  p->restore();
  return ok;
}

bool TermView::drawBlockChar(QPainter *p, qreal x, qreal y, uint32_t cp, const QColor &fg) {
  const int x2 = x + cellWD_, y2 = y + cellHD_;
  const int midx = x + cellWD_ / 2, midy = y + cellHD_ / 2;
  switch (cp) {
    case 0x2588: p->fillRect(x, y, cellWD_, cellHD_, fg); return true;         // █ full
    case 0x2580: p->fillRect(x, y, cellWD_, cellHD_ / 2, fg); return true;     // ▀ upper half
    case 0x2584: p->fillRect(x, midy, cellWD_, y2 - midy, fg); return true;   // ▄ lower half
    case 0x2590: p->fillRect(midx, y, x2 - midx, cellHD_, fg); return true;   // ▐ right half
    case 0x2591: case 0x2592: case 0x2593: {                                 // ░ ▒ ▓ shades
      QColor c = fg; c.setAlphaF(cp == 0x2591 ? 0.25 : cp == 0x2592 ? 0.5 : 0.75);
      p->fillRect(x, y, cellWD_, cellHD_, c); return true;
    }
    case 0x2589: case 0x258A: case 0x258B: case 0x258C:                      // ▉▊▋▌▍▎▏ left
    case 0x258D: case 0x258E: case 0x258F: {
      int w = std::max(1, (int)qRound(cellWD_ * ((0x2590 - cp) / 8.0)));
      p->fillRect(x, y, w, cellHD_, fg); return true;
    }
    case 0x2581: case 0x2582: case 0x2583: case 0x2585:                      // ▁▂▃▄▅▆▇ lower
    case 0x2586: case 0x2587: {
      int h = std::max(1, (int)qRound(cellHD_ * ((cp - 0x2580) / 8.0)));
      p->fillRect(x, y2 - h, cellWD_, h, fg); return true;
    }
    default: return false;   // quadrants/eighths (2594-259F) are rare → font glyph
  }
}

bool TermView::drawPowerline(QPainter *p, qreal x, qreal y, uint32_t cp, const QColor &fg) {
  const qreal w = cellWD_, h = cellHD_;
  const qreal x0 = x, x1 = x + w, y0 = y, y1 = y + h, ym = y + h / 2.0;
  p->save();
  p->setRenderHint(QPainter::Antialiasing, true);
  p->setPen(Qt::NoPen);
  p->setBrush(fg);
  bool handled = true;
  switch (cp) {
    case 0xE0B0: { QPointF pts[3] = {{x0, y0}, {x1, ym}, {x0, y1}}; p->drawConvexPolygon(pts, 3); break; }  //
    case 0xE0B2: { QPointF pts[3] = {{x1, y0}, {x0, ym}, {x1, y1}}; p->drawConvexPolygon(pts, 3); break; }  //
    case 0xE0B4: { QPainterPath pp; pp.moveTo(x0, y0); pp.arcTo(QRectF(x0 - w, y0, 2 * w, h), 90, -180); pp.closeSubpath(); p->drawPath(pp); break; }  //
    case 0xE0B6: { QPainterPath pp; pp.moveTo(x1, y0); pp.arcTo(QRectF(x1 - w, y0, 2 * w, h), 90, 180); pp.closeSubpath(); p->drawPath(pp); break; }  //
    case 0xE0B1: case 0xE0B3: {  // thin chevron outlines
      QPen pen(fg); pen.setWidthF(1.5); p->setPen(pen); p->setBrush(Qt::NoBrush);
      if (cp == 0xE0B1) { p->drawLine(QPointF(x0, y0), QPointF(x1, ym)); p->drawLine(QPointF(x1, ym), QPointF(x0, y1)); }
      else              { p->drawLine(QPointF(x1, y0), QPointF(x0, ym)); p->drawLine(QPointF(x0, ym), QPointF(x1, y1)); }
      break;
    }
    case 0xE0B5: case 0xE0B7: {  // thin half-circle outlines
      QPen pen(fg); pen.setWidthF(1.5); p->setPen(pen); p->setBrush(Qt::NoBrush);
      if (cp == 0xE0B5) p->drawArc(QRectF(x0 - w, y0, 2 * w, h), 90 * 16, -180 * 16);
      else              p->drawArc(QRectF(x1 - w, y0, 2 * w, h), 90 * 16, 180 * 16);
      break;
    }
    default: handled = false;
  }
  p->restore();
  return handled;
}

void TermView::paint(QPainter *outP) {
  // GUI/scene-graph thread: only blit the frame the worker rasterized. All the
  // heavy work (VT parse + glyph raster) happens off this thread in workerLoop.
  //
  // The worker caches the device-pixel-ratio and previously only refreshed it on a
  // RESIZE, so plugging into a differently-scaled display (or any scale change with
  // no geometry change) left it rasterizing at the old ratio — the frame then got
  // stretched into the item and the text looked blotchy/pixelated rather than merely
  // soft. Re-check the live ratio here and hand the worker a fresh one when it drifts.
  const qreal liveDpr = window() ? window()->effectiveDevicePixelRatio() : 1.0;
  // Publish the ratio to the GUI thread. itemChange() fires before the window is mapped,
  // where effectiveDevicePixelRatio() still reads 1, and screenChanged never fires when
  // the window opens on its final screen — so paint() is the only place that reliably
  // knows. Queued, because this runs on the render thread.
  if (liveDpr > 0 && std::abs(liveDpr - guiDpr_) > 0.001) {
    QMetaObject::invokeMethod(this, [this, liveDpr] {
      if (std::abs(liveDpr - guiDpr_) <= 0.001) return;
      guiDpr_ = liveDpr;
      // Re-snap the cell metrics to the ratio we just learned, then rebuild the grid on
      // them. Without this the row count keeps the ratio-1 metrics until something else
      // resizes the window.
      applyMetrics(guiDpr_);
      relayoutGrid();
      emit dprChanged();
    }, Qt::QueuedConnection);
  }
  if (liveDpr > 0 && std::abs(liveDpr - lastDpr_) > 0.01) {
    lastDpr_ = liveDpr;
    syncTextureSize(liveDpr);
    {
      std::lock_guard<std::mutex> lk(cmdMtx_);
      resize_ = { true, cols_, rows_, (int)width(), (int)height(), liveDpr };
    }
    wakeWorker();
  }
  QImage f;
  { std::lock_guard<std::mutex> lk(frameMtx_); f = frame_; }
  if (f.isNull()) { outP->fillRect(boundingRect(), toQ(colors_.background)); return; }
  outP->setRenderHint(QPainter::SmoothPixmapTransform, false);
  outP->drawImage(QPointF(0, 0), f);
}


const QImage *TermView::kittyImage(uint32_t imageId) {
  uint32_t w = 0, h = 0; uint64_t stamp = 0;
  if (!rio_render_state_kitty_image_info(state_, imageId, &w, &h, &stamp) || !w || !h)
    return nullptr;
  auto it = kittyCache_.find(imageId);
  if (it != kittyCache_.end() && it->second.stamp == stamp && !it->second.img.isNull())
    return &it->second.img;
  // Retransmitted (new stamp) or first sight: copy the pixels out once. RGBA8888 rows
  // are w*4 bytes, already 4-aligned, so librio can fill the QImage buffer directly.
  QImage img((int)w, (int)h, QImage::Format_RGBA8888);
  if (img.isNull() || (size_t)img.bytesPerLine() != (size_t)w * 4) return nullptr;
  const size_t got = rio_render_state_kitty_image_rgba(state_, imageId, img.bits(),
                                                       (size_t)img.sizeInBytes());
  if (got == 0) return nullptr;
  KittyCached &c = kittyCache_[imageId];
  c.stamp = stamp; c.img = std::move(img);
  return &c.img;
}

void TermView::renderFrame(QImage &img) {
  // Worker thread. Render into a DPR-aware image (glyphs rasterize at the real
  // density with an identity transform), which paint() then blits 1:1.
  const qreal ratio = wDpr_ > 0 ? wDpr_ : 1.0;
  const int vw = std::max(1, wViewW_), vh = std::max(1, wViewH_);
  const QSize wantSize(std::max(1, (int)std::round(vw * ratio)),
                       std::max(1, (int)std::round(vh * ratio)));
  if (img.size() != wantSize || img.format() != QImage::Format_RGB32 || !img.isDetached())
    img = QImage(wantSize, QImage::Format_RGB32);   // OPAQUE: alpha blending softens glyph edges
  else
    img.setDevicePixelRatio(1.0);   // IDENTITY transform while painting; DPR re-applied at end

  // Effective defaults (an app may have OSC-overridden fg/bg/cursor). Cells already
  // follow the override; this is for the pane ground and the cursor.
  rio_rgb_s fgD = colors_.foreground, bgD = colors_.background, curD = colors_.cursor;
  rio_render_state_dynamic_color(state_, 0, &fgD);
  rio_render_state_dynamic_color(state_, 1, &bgD);
  rio_render_state_dynamic_color(state_, 2, &curD);
  const QRgb defBgRgb = toRgb(bgD);
  const QColor defBg = toQ(bgD), curColor = toQ(curD);
  (void)fgD;

  img.fill(defBgRgb);
  QPainter localPainter(&img);
  QPainter *p = &localPainter;

  const int lines = std::min<int>(rows_, rio_render_state_lines(state_));
  const int cols  = std::min<int>(cols_, rio_render_state_columns(state_));
  const rio_cursor_s cur = rio_render_state_cursor(state_);
  const uint8_t curShape = rio_render_state_cursor_shape(state_);
  const int thin = std::max(1, (int)std::round(ratio));   // 1 logical px, in device px

  // Two passes: fill EVERY background first, then draw glyphs on top. A glyph
  // can overhang its cell (wide Nerd icons horizontally, descenders vertically);
  // if a neighbor's background were filled after the glyph, it would clip that
  // overhang. Separating the passes lets overhangs survive.
  glyphs_.clear();
  if (glyphs_.capacity() < (size_t)lines * cols) glyphs_.reserve((size_t)lines * cols);
  // Run state for merged background fills (see the fill below).
  bool runActive = false; QRgb runColor = 0; int runRow = -1, runStartCol = 0, runEndCol = -1;

  for (int row = 0; row < lines; ++row) {
    const qreal y = padTD_ + row * cellHD_;
    for (int col = 0; col < cols; ++col) {
      const rio_cell_s cell = rio_render_state_cell(state_, (uint16_t)row, (uint16_t)col);
      // librio resolves every color (named, indexed, RGB) to r/g/b for us; only the
      // attribute effects that depend on the pair stay host-side.
      QRgb fg = toRgb(cell.fg);
      QRgb effBg = toRgb(cell.bg);
      if (cell.style_flags & kStyleInverse) std::swap(fg, effBg);
      if (cell.style_flags & kStyleDim)
        fg = qRgb((qRed(fg) + qRed(effBg)) >> 1,
                  (qGreen(fg) + qGreen(effBg)) >> 1,
                  (qBlue(fg) + qBlue(effBg)) >> 1);

      // Backgrounds accumulate into RUNS instead of one rect per cell. Per-cell fills
      // leave a hairline seam wherever a cell edge lands off the device-pixel grid, which
      // is what striped the markdown heading blocks with vertical gaps. One rect per run
      // of identical colour has no interior edges to seam, and draws far less.
      if (effBg != defBgRgb) {
        if (runActive && effBg == runColor && runRow == row && col == runEndCol + 1) {
          runEndCol = col;                       // extend
        } else {
          if (runActive)
            p->fillRect(padLD_ + runStartCol * cellWD_, padTD_ + runRow * cellHD_,
                        (runEndCol - runStartCol + 1) * cellWD_, cellHD_, QColor::fromRgb(runColor));
          runActive = true; runColor = effBg; runRow = row;
          runStartCol = col; runEndCol = col;
        }
      } else if (runActive) {
        p->fillRect(padLD_ + runStartCol * cellWD_, padTD_ + runRow * cellHD_,
                    (runEndCol - runStartCol + 1) * cellWD_, cellHD_, QColor::fromRgb(runColor));
        runActive = false;
      }

      if (cell.style_flags & kStyleHidden) continue;
      const bool hasText = cell.codepoint > 0x20;   // blanks + wide-char spacers draw nothing
      const bool decorated = cell.style_flags & (kStyleUnderlineAny | kStyleStrikeout);
      if (!hasText && !decorated) continue;
      // U+10EEEE is a kitty image PLACEHOLDER, not text: the image blits over these
      // cells later in this paint. Drawing it painted the cell's foreground — which
      // encodes the image id — as a coloured block that then showed through every
      // transparent pixel of the image (the nvim masthead came out hatched).
      if (cell.codepoint == 0x10EEEEu) continue;
      const qreal x = padLD_ + col * cellWD_;
      Glyph g{x, y, row, col, hasText ? cell.codepoint : 0u, fg, cell.style_flags, QString()};
      if (hasText && (cell.style_flags & RIO_CELL_HAS_CLUSTER)) {
        // Combining marks / grapheme clusters: draw the whole cluster, not the base.
        uint32_t buf[16];
        const size_t n = rio_render_state_cell_cluster(state_, (uint16_t)row, (uint16_t)col, buf, 16);
        if (n > 0)
          g.cluster = QString::fromUcs4(reinterpret_cast<const char32_t *>(buf),
                                        (int)std::min<size_t>(n, 16));
      }
      glyphs_.push_back(std::move(g));
    }
  }

  if (runActive)                                  // flush a run that ended at the last cell
    p->fillRect(padLD_ + runStartCol * cellWD_, padTD_ + runRow * cellHD_,
                (runEndCol - runStartCol + 1) * cellWD_, cellHD_, QColor::fromRgb(runColor));

  int curFontKind = 0;   // 1 = regular, 2 = bold, 3 = icon
  bool hasPen = false;
  QRgb curPen = 0;
  QString singleChar(1, QChar(' '));
  QString runBuf;
  runBuf.reserve(cols);

  const size_t glyphCount = glyphs_.size();
  for (size_t gi = 0; gi < glyphCount; ++gi) {
    const Glyph &g = glyphs_[gi];
    if (g.cp) {
      if (g.cp >= 0x2500 && g.cp <= 0x257F && drawBoxChar(p, g.x, g.y, g.cp, QColor::fromRgb(g.fg)))
        continue;  // procedural box-drawing fills the cell; skip the glyph
      if (g.cp >= 0x2580 && g.cp <= 0x259F && drawBlockChar(p, g.x, g.y, g.cp, QColor::fromRgb(g.fg)))
        continue;  // procedural block elements fill the cell; skip the glyph
      if (g.cp >= 0xE0B0 && g.cp <= 0xE0B7 && drawPowerline(p, g.x, g.y, g.cp, QColor::fromRgb(g.fg)))
        continue;  // procedural powerline separators (smooth, seamless)
      // U+E000-U+E4FF = the QsIcons range (see the ctor); everything else uses the
      // text face. Mirrors kitty's symbol_map so the rail's icons match the editor's.
      const bool isIcon = g.cp >= 0xE000 && g.cp <= 0xE4FF;
      const int wantFont = isIcon ? 3 : ((g.flags & kStyleBold) ? 2 : 1);
      if (curFontKind != wantFont) {
        p->setFont(wantFont == 3 ? iconFontD_ : (wantFont == 2 ? fontBoldD_ : fontD_));
        curFontKind = wantFont;
      }
      if (!hasPen || curPen != g.fg) {
        p->setPen(QColor::fromRgb(g.fg));
        curPen = g.fg;
        hasPen = true;
      }
      if (exactCellAdvance_ && !isIcon && g.cluster.isEmpty() && isBatchableAscii(g.cp)) {
        runBuf.clear();
        runBuf.append(QChar(static_cast<char16_t>(g.cp)));
        size_t end = gi;
        while (end + 1 < glyphCount) {
          const Glyph &nx = glyphs_[end + 1];
          if (nx.row != g.row || nx.col != glyphs_[end].col + 1 ||
              nx.fg != g.fg || (nx.flags & kStyleBold) != (g.flags & kStyleBold) ||
              !nx.cluster.isEmpty() || !isBatchableAscii(nx.cp))
            break;
          runBuf.append(QChar(static_cast<char16_t>(nx.cp)));
          ++end;
        }
        p->drawText(QPointF(g.x, g.y + ascD_), runBuf);
        for (size_t k = gi; k <= end; ++k) {
          const Glyph &dk = glyphs_[k];
          if (dk.flags & kStyleUnderlineAny)
            p->fillRect(QRectF(dk.x, std::min<qreal>(dk.y + ascD_ + thin, dk.y + cellHD_ - thin), cellWD_, thin), QColor::fromRgb(dk.fg));
          if (dk.flags & kStyleStrikeout)
            p->fillRect(QRectF(dk.x, dk.y + std::round(ascD_ * 0.66), cellWD_, thin), QColor::fromRgb(dk.fg));
        }
        gi = end;
        continue;
      }
      if (!g.cluster.isEmpty()) {
        p->drawText(QPointF(g.x, g.y + ascD_), g.cluster);
      } else if (g.cp <= 0xFFFFu) {
        singleChar[0] = QChar(static_cast<char16_t>(g.cp));
        p->drawText(QPointF(g.x, g.y + ascD_), singleChar);
      } else {
        p->drawText(QPointF(g.x, g.y + ascD_),
                    QString::fromUcs4(reinterpret_cast<const char32_t *>(&g.cp), 1));
      }
    }
    // Decorations: one style of underline (nvim's spell/diagnostic marks) and
    // strikeout, both a logical pixel thick, kept inside the cell.
    if (g.flags & kStyleUnderlineAny)
      p->fillRect(QRectF(g.x, std::min<qreal>(g.y + ascD_ + thin, g.y + cellHD_ - thin), cellWD_, thin), QColor::fromRgb(g.fg));
    if (g.flags & kStyleStrikeout)
      p->fillRect(QRectF(g.x, g.y + std::round(ascD_ * 0.66), cellWD_, thin), QColor::fromRgb(g.fg));
  }

  // Cursor: honor the app's requested shape (nvim swaps block/beam by mode); librio
  // reports HIDDEN for DECTCEM and while the view is scrolled into history.
  if (curShape != RIO_CURSOR_HIDDEN && cur.column < cols && cur.line < lines) {
    const QRectF rect((padLD_ + cur.column * cellWD_) / ratio, (padTD_ + cur.line * cellHD_) / ratio,
                      cellWD_ / ratio, cellHD_ / ratio);
    if (rect != drawnCursor_) {
      drawnCursor_ = rect;
      QMetaObject::invokeMethod(this, [this, rect] { cursorRect_ = rect; emit cursorRectChanged(); },
                                Qt::QueuedConnection);
    }
  }
  if (active_.load() && curShape != RIO_CURSOR_HIDDEN &&
      cur.column < cols && cur.line < lines) {   // hidden when the rail has focus
    const qreal x = padLD_ + cur.column * cellWD_, y = padTD_ + cur.line * cellHD_;
    const int bar = std::max(1, (int)std::round(2 * ratio));
    switch (curShape) {
      case RIO_CURSOR_BEAM:
        p->fillRect(x, y, bar, cellHD_, curColor);  // beam (insert mode)
        break;
      case RIO_CURSOR_UNDERLINE:
        p->fillRect(x, y + cellHD_ - bar, cellWD_, bar, curColor);
        break;
      default: {  // BLOCK: fill, redraw the glyph under it in the bg color
        p->fillRect(x, y, cellWD_, cellHD_, curColor);
        const rio_cell_s cell = rio_render_state_cell(state_, cur.line, cur.column);
        if (cell.codepoint > 0x20 && cell.codepoint != 0x10EEEEu && !(cell.style_flags & kStyleHidden)) {
          QString text;
          if (cell.style_flags & RIO_CELL_HAS_CLUSTER) {
            uint32_t buf[16];
            const size_t n = rio_render_state_cell_cluster(state_, cur.line, cur.column, buf, 16);
            if (n > 0) text = QString::fromUcs4(reinterpret_cast<const char32_t *>(buf),
                                                (int)std::min<size_t>(n, 16));
          }
          if (text.isEmpty())
            text = QString::fromUcs4(reinterpret_cast<const char32_t *>(&cell.codepoint), 1);
          p->setFont(fontD_);
          p->setPen(defBg);
          p->drawText(QPointF(x, y + ascD_), text);
        }
        break;
      }
    }
  }

  // Kitty graphics: blit image placements over the cells (dashboard banner,
  // image.nvim, etc.). librio resolves both direct placements and unicode-placeholder
  // (U+10EEEE) runs to pixel rects for our DEVICE cell size; z-ordered lowest first.
  {
    static const bool kittyDbg = !cockpitEnv("KITTY_DEBUG").isEmpty();
    const size_t n = rio_render_state_kitty_count(state_);
    size_t blitted = 0;
    std::vector<uint32_t> seen;
    if (n) p->setRenderHint(QPainter::SmoothPixmapTransform, true);
    for (size_t i = 0; i < n; ++i) {
      rio_kitty_placement_s pl{};
      if (!rio_render_state_kitty_placement(state_, i, (float)cellWD_, (float)cellHD_, &pl)) continue;
      const QImage *src = kittyImage(pl.image_id);
      if (!src) continue;
      seen.push_back(pl.image_id);
      QRectF srcR(pl.src_x * src->width(), pl.src_y * src->height(),
                  pl.src_w * src->width(), pl.src_h * src->height());
      QRectF dstR(padLD_ + (qreal)pl.x, padTD_ + (qreal)pl.y, pl.width, pl.height);
      p->drawImage(dstR, *src, srcR);
      blitted++;
    }
    // Drop cached pixels for images no longer on screen; a reappearance re-copies.
    for (auto it = kittyCache_.begin(); it != kittyCache_.end();) {
      if (std::find(seen.begin(), seen.end(), it->first) == seen.end()) it = kittyCache_.erase(it);
      else ++it;
    }
    if (kittyDbg && n)
      fprintf(stderr, "[kitty] placements=%zu blitted=%zu cached=%zu\n", n, blitted, kittyCache_.size());
  }

  localPainter.end();
  img.setDevicePixelRatio(ratio);   // paint() blits this 1:1 onto the item texture
}

// Report the key as the platform delivered it; librio decides what the terminal
// receives (application cursor mode, kitty keyboard flags, modifyOtherKeys live there).
bool TermView::sendKey(QKeyEvent *e, uint32_t action) {
  if (!surface_) return false;
  rio_key_event_s ev{};
  ev.action = action;
  const Qt::KeyboardModifiers m = e->modifiers();
  if (m & Qt::ShiftModifier)   ev.mods |= RIO_MOD_SHIFT;
  if (m & Qt::ControlModifier) ev.mods |= RIO_MOD_CTRL;
  if (m & Qt::AltModifier)     ev.mods |= RIO_MOD_ALT;
  if (m & Qt::MetaModifier)    ev.mods |= RIO_MOD_SUPER;

  const QByteArray text = e->text().toUtf8();
  const int k = e->key();
  switch (k) {
    case Qt::Key_Return:
    case Qt::Key_Enter:     ev.tag = RIO_KEY_ENTER; break;
    case Qt::Key_Tab:       ev.tag = RIO_KEY_TAB; break;
    case Qt::Key_Backtab:   ev.tag = RIO_KEY_TAB; ev.mods |= RIO_MOD_SHIFT; break;
    case Qt::Key_Backspace: ev.tag = RIO_KEY_BACKSPACE; break;
    case Qt::Key_Escape:    ev.tag = RIO_KEY_ESCAPE; break;
    case Qt::Key_Up:        ev.tag = RIO_KEY_UP; break;
    case Qt::Key_Down:      ev.tag = RIO_KEY_DOWN; break;
    case Qt::Key_Left:      ev.tag = RIO_KEY_LEFT; break;
    case Qt::Key_Right:     ev.tag = RIO_KEY_RIGHT; break;
    case Qt::Key_Home:      ev.tag = RIO_KEY_HOME; break;
    case Qt::Key_End:       ev.tag = RIO_KEY_END; break;
    case Qt::Key_PageUp:    ev.tag = RIO_KEY_PAGE_UP; break;
    case Qt::Key_PageDown:  ev.tag = RIO_KEY_PAGE_DOWN; break;
    case Qt::Key_Insert:    ev.tag = RIO_KEY_INSERT; break;
    case Qt::Key_Delete:    ev.tag = RIO_KEY_DELETE; break;
    case Qt::Key_CapsLock:  ev.tag = RIO_KEY_CAPS_LOCK; break;
    case Qt::Key_Shift:     ev.tag = RIO_KEY_SHIFT_LEFT; break;     // Qt does not tell left from right
    case Qt::Key_Control:   ev.tag = RIO_KEY_CONTROL_LEFT; break;
    case Qt::Key_Alt:       ev.tag = RIO_KEY_ALT_LEFT; break;
    case Qt::Key_Meta:      ev.tag = RIO_KEY_SUPER_LEFT; break;
    default:
      if (k >= Qt::Key_F1 && k <= Qt::Key_F12) {
        ev.tag = RIO_KEY_F;
        ev.function_key = (uint8_t)(k - Qt::Key_F1 + 1);
      } else if (k > 0 && k < 0x01000000) {
        // A character key. Qt reports the shifted symbol as an UPPERCASE Latin-1 code
        // (Key_A for both a and A); librio wants the unshifted name and produced text.
        ev.tag = RIO_KEY_CHAR;
        ev.codepoint = k <= 0xFFFF ? (uint32_t)QChar((ushort)k).toLower().unicode() : (uint32_t)k;
      } else if (!text.isEmpty()) {
        ev.tag = RIO_KEY_NONE;   // text-only event (input method commit, dead-key result)
      } else {
        return false;
      }
  }
  if (!text.isEmpty()) { ev.text = text.constData(); ev.text_len = (size_t)text.size(); }
  return rio_surface_key(surface_, &ev);
}

void TermView::keyPressEvent(QKeyEvent *e) {
  const bool ctrl = e->modifiers() & Qt::ControlModifier;
  const bool shift = e->modifiers() & Qt::ShiftModifier;
  // Ctrl+Shift+V / Shift+Insert → paste clipboard (before any key encoding).
  if ((ctrl && shift && e->key() == Qt::Key_V) ||
      (shift && e->key() == Qt::Key_Insert)) {
    pasteText(QGuiApplication::clipboard()->text(QClipboard::Clipboard));
    return;
  }
  if (sendKey(e, e->isAutoRepeat() ? RIO_KEY_ACTION_REPEAT : RIO_KEY_ACTION_PRESS)) e->accept();
  else QQuickPaintedItem::keyPressEvent(e);
}

void TermView::keyReleaseEvent(QKeyEvent *e) {
  // Dropped by librio unless the program asked for key release events (kitty protocol).
  if (sendKey(e, RIO_KEY_ACTION_RELEASE)) e->accept();
  else QQuickPaintedItem::keyReleaseEvent(e);
}

void TermView::mousePressEvent(QMouseEvent *e) {
  forceActiveFocus();
  if (e->button() == Qt::MiddleButton) {
    auto *cb = QGuiApplication::clipboard();
    QString t = cb->supportsSelection() ? cb->text(QClipboard::Selection)
                                        : cb->text(QClipboard::Clipboard);
    pasteText(t);
    return;
  }
  QQuickPaintedItem::mousePressEvent(e);
}

void TermView::wheelEvent(QWheelEvent *e) {
  if (!surface_) { QQuickPaintedItem::wheelEvent(e); return; }
  // Wheel notches are 120 units = 3 lines; touchpads deliver fractions, so carry the
  // remainder across events instead of dropping small deltas.
  wheelAccum_ += e->angleDelta().y();
  const int lines = wheelAccum_ / 40;
  if (lines == 0) { e->accept(); return; }
  wheelAccum_ -= lines * 40;
  const QPointF pos = e->position();
  const int col = std::clamp((int)((pos.x() - padL_) / std::max<qreal>(1, cellW_)), 0, std::max(0, cols_ - 1));
  const int row = std::clamp((int)((pos.y() - padT_) / std::max<qreal>(1, cellH_)), 0, std::max(0, rows_ - 1));
  uint8_t mods = 0;
  if (e->modifiers() & Qt::ShiftModifier)   mods |= RIO_MOD_SHIFT;
  if (e->modifiers() & Qt::ControlModifier) mods |= RIO_MOD_CTRL;
  if (e->modifiers() & Qt::AltModifier)     mods |= RIO_MOD_ALT;
  // librio dispatches: a mouse report when the program asked for it (nvim does), cursor
  // keys on the alternate screen with alternate-scroll, else the scrollback view.
  rio_surface_scroll_wheel(surface_, lines, (uint16_t)col, (uint16_t)row, mods);
  { std::lock_guard<std::mutex> lk(cmdMtx_); repaintReq_ = true; }
  wakeWorker();
  e->accept();
}

void TermView::itemChange(ItemChange change, const ItemChangeData &data) {
  QQuickPaintedItem::itemChange(change, data);
  if (change != ItemSceneChange || !data.window) return;
  auto publish = [this] {
    if (!window()) return;
    const qreal r = window()->effectiveDevicePixelRatio();
    if (r > 0 && std::abs(r - guiDpr_) > 0.001) {
      guiDpr_ = r;
      applyMetrics(guiDpr_);
      relayoutGrid();
      emit dprChanged();
    }
  };
  publish();
  // Follow the window across monitors: a different screen means a different ratio, and
  // the size has to re-snap for the mapping to stay 1:1.
  connect(data.window, &QQuickWindow::screenChanged, this, publish);
  connect(data.window, &QWindow::screenChanged, this, publish);
}
