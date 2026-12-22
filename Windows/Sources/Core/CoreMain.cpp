#include <windows.h>
#include <roapi.h>
#include <shellapi.h>
#include <shlwapi.h>

#include <deque>
#include <functional>
#include <mutex>
#include <string>

#include "Core/PlayerEngine.h"
#include "Shared/IPCProtocol.h"

namespace pm {

namespace {

constexpr UINT WM_APP_RUN_MAIN = WM_APP + 1;
constexpr UINT WM_APP_TRAY = WM_APP + 2;
constexpr UINT WM_APP_UI_EXITED = WM_APP + 3;

constexpr UINT_PTR kTimerProgress = 1001;
constexpr UINT_PTR kTimerPauseRelease = 1002;

constexpr UINT kTrayIconId = 1;
constexpr UINT kMenuShowWindow = 2001;
constexpr UINT kMenuTogglePlay = 2002;
constexpr UINT kMenuNext = 2003;
constexpr UINT kMenuQuit = 2004;

std::wstring utf8ToWide(std::string_view s) {
  if (s.empty()) return {};
  int len = MultiByteToWideChar(CP_UTF8, 0, s.data(), static_cast<int>(s.size()), nullptr, 0);
  std::wstring out(len, L'\0');
  MultiByteToWideChar(CP_UTF8, 0, s.data(), static_cast<int>(s.size()), out.data(), len);
  return out;
}

class CoreApp {
public:
  int run(HINSTANCE hInstance) {
    hInstance_ = hInstance;
    WNDCLASSEXW wc{};
    wc.cbSize = sizeof(wc);
    wc.lpfnWndProc = &CoreApp::wndProc;
    wc.hInstance = hInstance;
    wc.lpszClassName = L"PureMusicCoreWindow";
    RegisterClassExW(&wc);

    hwnd_ = CreateWindowExW(
        0,
        wc.lpszClassName,
        L"PureMusicCore",
        WS_OVERLAPPED,
        0, 0, 0, 0,
        nullptr,
        nullptr,
        hInstance,
        this);
    if (!hwnd_) return 1;

    setupTrayIcon();
    setupEngineAndIPC();

    SetTimer(hwnd_, kTimerProgress, 500, nullptr);
    PlayerEngine::shared().bootstrapAccount();
    openUIProcess();

    MSG msg{};
    while (GetMessageW(&msg, nullptr, 0, 0) > 0) {
      TranslateMessage(&msg);
      DispatchMessageW(&msg);
    }

    cleanup();
    return 0;
  }

  void postMain(std::function<void()> task) {
    {
      std::lock_guard<std::mutex> lock(queueMutex_);
      mainQueue_.push_back(std::move(task));
    }
    if (hwnd_) PostMessageW(hwnd_, WM_APP_RUN_MAIN, 0, 0);
  }

private:
  static LRESULT CALLBACK wndProc(HWND hwnd, UINT msg, WPARAM wp, LPARAM lp) {
    auto* self = reinterpret_cast<CoreApp*>(GetWindowLongPtrW(hwnd, GWLP_USERDATA));
    if (msg == WM_NCCREATE) {
      auto* cs = reinterpret_cast<CREATESTRUCTW*>(lp);
      self = static_cast<CoreApp*>(cs->lpCreateParams);
      SetWindowLongPtrW(hwnd, GWLP_USERDATA, reinterpret_cast<LONG_PTR>(self));
    }
    if (!self) return DefWindowProcW(hwnd, msg, wp, lp);

    switch (msg) {
      case WM_APP_RUN_MAIN:
        self->drainMainQueue();
        return 0;
      case WM_APP_TRAY:
        self->handleTrayMessage(lp);
        return 0;
      case WM_APP_UI_EXITED:
        self->onUIProcessExited();
        return 0;
      case WM_TIMER:
        if (wp == kTimerProgress) {
          PlayerEngine::shared().onProgressTick();
        } else if (wp == kTimerPauseRelease) {
          PlayerEngine::shared().onPauseReleaseTimer();
        }
        return 0;
      case WM_COMMAND:
        self->handleMenuCommand(LOWORD(wp));
        return 0;
      case WM_DESTROY:
        PostQuitMessage(0);
        return 0;
      default:
        return DefWindowProcW(hwnd, msg, wp, lp);
    }
  }

  static VOID CALLBACK uiExitCallback(PVOID ctx, BOOLEAN) {
    auto* self = static_cast<CoreApp*>(ctx);
    if (self && self->hwnd_) PostMessageW(self->hwnd_, WM_APP_UI_EXITED, 0, 0);
  }

  void drainMainQueue() {
    std::deque<std::function<void()>> tasks;
    {
      std::lock_guard<std::mutex> lock(queueMutex_);
      tasks.swap(mainQueue_);
    }
    for (auto& fn : tasks) fn();
  }

  void setupEngineAndIPC() {
    auto& engine = PlayerEngine::shared();
    engine.initialize(hwnd_, [this](std::function<void()> fn) { postMain(std::move(fn)); });

    engine.onPlaybackChanged = [this] {
      updateTrayTooltip();
      ipcServer_.send(IPCEvent::playback(PlayerEngine::shared().makePlaybackState()));
    };
    engine.onLyricsChanged = [this] {
      auto& e = PlayerEngine::shared();
      ipcServer_.send(IPCEvent::lyrics(e.lyrics, e.currentLyricIndex, e.isLoadingLyrics));
    };
    engine.onLibraryChanged = [this] {
      auto& e = PlayerEngine::shared();
      std::vector<int64_t> ids(e.likedIds.begin(), e.likedIds.end());
      ipcServer_.send(IPCEvent::library(e.user, e.favoriteSongs, ids));
    };
    engine.onQueueChanged = [this] {
      auto& e = PlayerEngine::shared();
      ipcServer_.send(IPCEvent::queue(e.queue, e.currentIndex));
    };
    engine.onLyricChanged = [this] {
      auto& e = PlayerEngine::shared();
      ipcServer_.send(IPCEvent::progress(e.currentTime, e.duration, e.currentLyricIndex));
    };
    engine.onLyricProgress = [this](double) {
      auto& e = PlayerEngine::shared();
      ipcServer_.send(IPCEvent::progress(e.currentTime, e.duration, e.currentLyricIndex));
    };

    ipcServer_.onClientConnected = [this](uint64_t clientId) {
      postMain([this, clientId] {
        ipcServer_.send(IPCEvent::snapshot(PlayerEngine::shared().makeSnapshot()), clientId);
      });
    };
    ipcServer_.onCommand = [this](IPCCommand cmd) {
      postMain([this, cmd = std::move(cmd)] { handleCommand(cmd); });
    };
    ipcServer_.start();
  }

  void handleCommand(const IPCCommand& cmd) {
    auto& engine = PlayerEngine::shared();
    switch (cmd.type) {
      case IPCCommandType::ShowWindow:
        openUIProcess();
        break;
      case IPCCommandType::Play:
        if (cmd.song) {
          const std::vector<Song>* list = nullptr;
          if (cmd.source == PlaySource::Favorites) list = &engine.favoriteSongs;
          else if (cmd.source == PlaySource::Search) list = &engine.searchResults;
          engine.play(*cmd.song, list);
        }
        break;
      case IPCCommandType::TogglePlay:
        engine.togglePlay();
        break;
      case IPCCommandType::Next:
        engine.next();
        break;
      case IPCCommandType::Prev:
        engine.prev();
        break;
      case IPCCommandType::Seek:
        engine.seek(cmd.seconds);
        break;
      case IPCCommandType::SetVolume:
        engine.setVolume(cmd.volume);
        break;
      case IPCCommandType::ToggleMute:
        engine.toggleMute();
        ipcServer_.send(IPCEvent::playback(engine.makePlaybackState()));
        break;
      case IPCCommandType::SetQuality:
        if (auto q = parseAudioQuality(cmd.text)) engine.setQuality(*q);
        break;
      case IPCCommandType::SetPlayMode:
        if (auto m = parsePlayMode(cmd.text)) engine.setPlayMode(*m);
        break;
      case IPCCommandType::ToggleLike:
        if (cmd.song) engine.toggleLike(*cmd.song);
        break;
      case IPCCommandType::RemoveFromQueue:
        engine.removeFromQueue(cmd.songId);
        break;
      case IPCCommandType::ClearQueue:
        engine.clearQueue();
        break;
      case IPCCommandType::ClearStatus:
        engine.clearStatus();
        break;
      case IPCCommandType::Search:
        engine.searchAsync(cmd.requestId, cmd.text, [this](uint64_t id) {
          auto& e = PlayerEngine::shared();
          ipcServer_.send(IPCEvent::searchResults(id, e.searchResults, e.statusMessage));
        });
        break;
      case IPCCommandType::Login:
        engine.loginWithCookieAsync(cmd.requestId, cmd.text, [this](uint64_t id, bool ok) {
          ipcServer_.send(IPCEvent::loginResult(id, ok));
        });
        break;
      case IPCCommandType::Logout:
        engine.logout();
        break;
      case IPCCommandType::Quit:
        DestroyWindow(hwnd_);
        break;
    }
  }

  void openUIProcess() {
    if (uiProcess_) {
      DWORD exitCode = 0;
      if (GetExitCodeProcess(uiProcess_, &exitCode) && exitCode == STILL_ACTIVE) {
        if (ipcServer_.hasConnectedClient()) ipcServer_.send(IPCEvent::showWindow());
        return;
      }
      onUIProcessExited();
    }

    wchar_t exePath[MAX_PATH]{};
    GetModuleFileNameW(nullptr, exePath, MAX_PATH);
    PathRemoveFileSpecW(exePath);
    std::wstring uiExe = std::wstring(exePath) + L"\\PureMusicUI.exe";
    if (!PathFileExistsW(uiExe.c_str())) return;

    STARTUPINFOW si{};
    si.cb = sizeof(si);
    PROCESS_INFORMATION pi{};
    if (CreateProcessW(uiExe.c_str(), nullptr, nullptr, nullptr, FALSE, 0, nullptr, nullptr, &si, &pi)) {
      CloseHandle(pi.hThread);
      uiProcess_ = pi.hProcess;
      RegisterWaitForSingleObject(&uiWaitHandle_, uiProcess_, &CoreApp::uiExitCallback, this, INFINITE, WT_EXECUTEONLYONCE);
    }
  }

  void onUIProcessExited() {
    if (uiWaitHandle_) {
      UnregisterWaitEx(uiWaitHandle_, nullptr);
      uiWaitHandle_ = nullptr;
    }
    if (uiProcess_) {
      CloseHandle(uiProcess_);
      uiProcess_ = nullptr;
    }
    PlayerEngine::shared().searchResults.clear();
    PlayerEngine::shared().searchResults.shrink_to_fit();
    SetProcessWorkingSetSize(GetCurrentProcess(), static_cast<SIZE_T>(-1), static_cast<SIZE_T>(-1));
  }

  void setupTrayIcon() {
    trayData_.cbSize = sizeof(trayData_);
    trayData_.hWnd = hwnd_;
    trayData_.uID = kTrayIconId;
    trayData_.uFlags = NIF_MESSAGE | NIF_ICON | NIF_TIP;
    trayData_.uCallbackMessage = WM_APP_TRAY;
    trayData_.hIcon = LoadIconW(nullptr, IDI_APPLICATION);
    wcscpy_s(trayData_.szTip, L"PureMusic");
    Shell_NotifyIconW(NIM_ADD, &trayData_);
  }

  void updateTrayTooltip() {
    auto& e = PlayerEngine::shared();
    std::wstring tip = L"PureMusic";
    if (e.currentSong) {
      tip = utf8ToWide(e.currentSong->name + " - " + e.currentSong->artist);
      if (tip.size() >= 127) tip.resize(127);
    }
    wcscpy_s(trayData_.szTip, tip.c_str());
    Shell_NotifyIconW(NIM_MODIFY, &trayData_);
  }

  void handleTrayMessage(LPARAM lp) {
    if (lp == WM_LBUTTONUP) {
      openUIProcess();
    } else if (lp == WM_RBUTTONUP) {
      HMENU menu = CreatePopupMenu();
      auto& e = PlayerEngine::shared();
      std::wstring title = e.currentSong ? utf8ToWide(e.currentSong->name + " - " + e.currentSong->artist) : L"未播放";
      AppendMenuW(menu, MF_STRING | MF_DISABLED | MF_GRAYED, 0, title.c_str());
      AppendMenuW(menu, MF_SEPARATOR, 0, nullptr);
      AppendMenuW(menu, MF_STRING, kMenuTogglePlay, e.isPlaying ? L"暂停" : L"播放");
      AppendMenuW(menu, MF_STRING, kMenuNext, L"下一首");
      AppendMenuW(menu, MF_SEPARATOR, 0, nullptr);
      AppendMenuW(menu, MF_STRING, kMenuShowWindow, L"显示主窗口");
      AppendMenuW(menu, MF_STRING, kMenuQuit, L"退出 PureMusic");

      POINT pt{};
      GetCursorPos(&pt);
      SetForegroundWindow(hwnd_);
      TrackPopupMenu(menu, TPM_BOTTOMALIGN | TPM_LEFTALIGN, pt.x, pt.y, 0, hwnd_, nullptr);
      DestroyMenu(menu);
    }
  }

  void handleMenuCommand(UINT cmdId) {
    switch (cmdId) {
      case kMenuShowWindow:
        openUIProcess();
        break;
      case kMenuTogglePlay:
        PlayerEngine::shared().togglePlay();
        break;
      case kMenuNext:
        PlayerEngine::shared().next();
        break;
      case kMenuQuit:
        DestroyWindow(hwnd_);
        break;
      default:
        break;
    }
  }

  void cleanup() {
    KillTimer(hwnd_, kTimerProgress);
    KillTimer(hwnd_, kTimerPauseRelease);
    Shell_NotifyIconW(NIM_DELETE, &trayData_);
    ipcServer_.send(IPCEvent::shutdown());
    if (uiWaitHandle_) {
      UnregisterWaitEx(uiWaitHandle_, INVALID_HANDLE_VALUE);
      uiWaitHandle_ = nullptr;
    }
    if (uiProcess_) {
      TerminateProcess(uiProcess_, 0);
      CloseHandle(uiProcess_);
      uiProcess_ = nullptr;
    }
    PlayerEngine::shared().shutdown();
    ipcServer_.stop();
  }

  HINSTANCE hInstance_ = nullptr;
  HWND hwnd_ = nullptr;
  NOTIFYICONDATAW trayData_{};
  IPCPipeServer ipcServer_;
  HANDLE uiProcess_ = nullptr;
  HANDLE uiWaitHandle_ = nullptr;
  std::mutex queueMutex_;
  std::deque<std::function<void()>> mainQueue_;
};

}  // namespace

}  // namespace pm

int WINAPI wWinMain(HINSTANCE hInstance, HINSTANCE, PWSTR, int) {
  pm::IPCCommand showCmd;
  showCmd.type = pm::IPCCommandType::ShowWindow;
  if (pm::IPCPipeClient::sendOneShot(showCmd)) {
    return 0;
  }

  RoInitialize(RO_INIT_SINGLETHREADED);
  int code = pm::CoreApp().run(hInstance);
  RoUninitialize();
  return code;
}
