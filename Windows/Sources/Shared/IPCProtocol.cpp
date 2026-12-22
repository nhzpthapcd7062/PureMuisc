#include "Shared/IPCProtocol.h"

#include <sddl.h>

#include <algorithm>
#include <memory>

namespace pm {

namespace {

constexpr size_t kMaxBufferBytes = 4 * 1024 * 1024;

std::string currentUserSidString() {
  HANDLE token = nullptr;
  if (!OpenProcessToken(GetCurrentProcess(), TOKEN_QUERY, &token)) return "default";
  DWORD len = 0;
  GetTokenInformation(token, TokenUser, nullptr, 0, &len);
  std::vector<BYTE> buf(len);
  std::string result = "default";
  if (len > 0 && GetTokenInformation(token, TokenUser, buf.data(), len, &len)) {
    auto* user = reinterpret_cast<TOKEN_USER*>(buf.data());
    LPSTR sidStr = nullptr;
    if (ConvertSidToStringSidA(user->User.Sid, &sidStr) && sidStr) {
      result = sidStr;
      LocalFree(sidStr);
    }
  }
  CloseHandle(token);
  return result;
}

bool createUserOnlySecurityAttributes(SECURITY_ATTRIBUTES& sa, PSECURITY_DESCRIPTOR& sd) {
  std::string sid = currentUserSidString();
  std::string sddl = "D:P(A;;GA;;;" + sid + ")";
  if (!ConvertStringSecurityDescriptorToSecurityDescriptorA(
          sddl.c_str(), SDDL_REVISION_1, &sd, nullptr)) {
    return false;
  }
  sa.nLength = sizeof(SECURITY_ATTRIBUTES);
  sa.lpSecurityDescriptor = sd;
  sa.bInheritHandle = FALSE;
  return true;
}

std::string playSourceRaw(PlaySource src) {
  switch (src) {
    case PlaySource::Favorites: return "favorites";
    case PlaySource::Search: return "search";
    case PlaySource::Queue: return "queue";
  }
  return "queue";
}

std::optional<PlaySource> parsePlaySource(std::string_view raw) {
  if (raw == "favorites") return PlaySource::Favorites;
  if (raw == "search") return PlaySource::Search;
  if (raw == "queue") return PlaySource::Queue;
  return std::nullopt;
}

}  // namespace

std::wstring ipcPipeName() {
  static const std::wstring name = [] {
    std::string sid = currentUserSidString();
    std::wstring wsid(sid.begin(), sid.end());
    return L"\\\\.\\pipe\\PureMusic." + wsid;
  }();
  return name;
}

Json IPCCommand::toJson() const {
  Json o = Json::object();
  switch (type) {
    case IPCCommandType::ShowWindow: o.set("cmd", "showWindow"); break;
    case IPCCommandType::Play:
      o.set("cmd", "play");
      if (song) o.set("song", song->toJson());
      if (source) o.set("source", playSourceRaw(*source));
      break;
    case IPCCommandType::TogglePlay: o.set("cmd", "togglePlay"); break;
    case IPCCommandType::Next: o.set("cmd", "next"); break;
    case IPCCommandType::Prev: o.set("cmd", "prev"); break;
    case IPCCommandType::Seek:
      o.set("cmd", "seek");
      o.set("seconds", seconds);
      break;
    case IPCCommandType::SetVolume:
      o.set("cmd", "setVolume");
      o.set("volume", static_cast<double>(volume));
      break;
    case IPCCommandType::ToggleMute: o.set("cmd", "toggleMute"); break;
    case IPCCommandType::SetQuality:
      o.set("cmd", "setQuality");
      o.set("raw", text);
      break;
    case IPCCommandType::SetPlayMode:
      o.set("cmd", "setPlayMode");
      o.set("raw", text);
      break;
    case IPCCommandType::ToggleLike:
      o.set("cmd", "toggleLike");
      if (song) o.set("song", song->toJson());
      break;
    case IPCCommandType::RemoveFromQueue:
      o.set("cmd", "removeFromQueue");
      o.set("songId", songId);
      break;
    case IPCCommandType::ClearQueue: o.set("cmd", "clearQueue"); break;
    case IPCCommandType::ClearStatus: o.set("cmd", "clearStatus"); break;
    case IPCCommandType::Search:
      o.set("cmd", "search");
      o.set("id", requestId);
      o.set("keyword", text);
      break;
    case IPCCommandType::Login:
      o.set("cmd", "login");
      o.set("id", requestId);
      o.set("cookie", text);
      break;
    case IPCCommandType::Logout: o.set("cmd", "logout"); break;
    case IPCCommandType::Quit: o.set("cmd", "quit"); break;
  }
  return o;
}

std::optional<IPCCommand> IPCCommand::fromJson(const Json& j) {
  const auto* cmdNode = j.find("cmd");
  if (!cmdNode || !cmdNode->isString()) return std::nullopt;
  const std::string& name = cmdNode->asString();
  IPCCommand cmd;
  if (name == "showWindow") {
    cmd.type = IPCCommandType::ShowWindow;
  } else if (name == "play") {
    cmd.type = IPCCommandType::Play;
    const auto* songNode = j.find("song");
    if (!songNode) return std::nullopt;
    cmd.song = Song::fromJson(*songNode);
    if (!cmd.song) return std::nullopt;
    if (const auto* src = j.find("source"); src && src->isString()) {
      cmd.source = parsePlaySource(src->asString());
    }
  } else if (name == "togglePlay") {
    cmd.type = IPCCommandType::TogglePlay;
  } else if (name == "next") {
    cmd.type = IPCCommandType::Next;
  } else if (name == "prev") {
    cmd.type = IPCCommandType::Prev;
  } else if (name == "seek") {
    cmd.type = IPCCommandType::Seek;
    if (const auto* s = j.find("seconds")) cmd.seconds = s->asDouble();
  } else if (name == "setVolume") {
    cmd.type = IPCCommandType::SetVolume;
    if (const auto* v = j.find("volume")) cmd.volume = static_cast<float>(v->asDouble());
  } else if (name == "toggleMute") {
    cmd.type = IPCCommandType::ToggleMute;
  } else if (name == "setQuality") {
    cmd.type = IPCCommandType::SetQuality;
    if (const auto* r = j.find("raw")) cmd.text = r->asString();
  } else if (name == "setPlayMode") {
    cmd.type = IPCCommandType::SetPlayMode;
    if (const auto* r = j.find("raw")) cmd.text = r->asString();
  } else if (name == "toggleLike") {
    cmd.type = IPCCommandType::ToggleLike;
    const auto* songNode = j.find("song");
    if (!songNode) return std::nullopt;
    cmd.song = Song::fromJson(*songNode);
    if (!cmd.song) return std::nullopt;
  } else if (name == "removeFromQueue") {
    cmd.type = IPCCommandType::RemoveFromQueue;
    if (const auto* id = j.find("songId")) cmd.songId = id->asInt();
  } else if (name == "clearQueue") {
    cmd.type = IPCCommandType::ClearQueue;
  } else if (name == "clearStatus") {
    cmd.type = IPCCommandType::ClearStatus;
  } else if (name == "search") {
    cmd.type = IPCCommandType::Search;
    if (const auto* id = j.find("id")) cmd.requestId = static_cast<uint64_t>(id->asInt());
    if (const auto* kw = j.find("keyword")) cmd.text = kw->asString();
  } else if (name == "login") {
    cmd.type = IPCCommandType::Login;
    if (const auto* id = j.find("id")) cmd.requestId = static_cast<uint64_t>(id->asInt());
    if (const auto* ck = j.find("cookie")) cmd.text = ck->asString();
  } else if (name == "logout") {
    cmd.type = IPCCommandType::Logout;
  } else if (name == "quit") {
    cmd.type = IPCCommandType::Quit;
  } else {
    return std::nullopt;
  }
  return cmd;
}

Json IPCEvent::snapshot(const PlayerSnapshot& snap) {
  Json o = Json::object();
  o.set("event", "snapshot");
  o.set("data", snap.toJson());
  return o;
}

Json IPCEvent::playback(const PlaybackState& state) {
  Json o = Json::object();
  o.set("event", "playback");
  o.set("data", state.toJson());
  return o;
}

Json IPCEvent::progress(double currentTime, double duration, int currentLyricIndex) {
  Json o = Json::object();
  o.set("event", "progress");
  o.set("currentTime", currentTime);
  o.set("duration", duration);
  o.set("currentLyricIndex", currentLyricIndex);
  return o;
}

Json IPCEvent::lyrics(const std::vector<LyricLine>& lines, int currentIndex, bool isLoading) {
  Json o = Json::object();
  o.set("event", "lyrics");
  Json arr = Json::array();
  for (const auto& l : lines) arr.push(l.toJson());
  o.set("lines", std::move(arr));
  o.set("currentIndex", currentIndex);
  o.set("isLoading", isLoading);
  return o;
}

Json IPCEvent::library(const std::optional<UserProfile>& user,
                       const std::vector<Song>& favoriteSongs,
                       const std::vector<int64_t>& likedIds) {
  Json o = Json::object();
  o.set("event", "library");
  o.set("user", user ? user->toJson() : Json(nullptr));
  Json favs = Json::array();
  for (const auto& s : favoriteSongs) favs.push(s.toJson());
  o.set("favoriteSongs", std::move(favs));
  Json likes = Json::array();
  for (int64_t id : likedIds) likes.push(id);
  o.set("likedIds", std::move(likes));
  return o;
}

Json IPCEvent::queue(const std::vector<Song>& songs, int currentIndex) {
  Json o = Json::object();
  o.set("event", "queue");
  Json arr = Json::array();
  for (const auto& s : songs) arr.push(s.toJson());
  o.set("songs", std::move(arr));
  o.set("currentIndex", currentIndex);
  return o;
}

Json IPCEvent::searchResults(uint64_t id, const std::vector<Song>& songs, const std::string& statusMessage) {
  Json o = Json::object();
  o.set("event", "searchResults");
  o.set("id", id);
  Json arr = Json::array();
  for (const auto& s : songs) arr.push(s.toJson());
  o.set("songs", std::move(arr));
  o.set("statusMessage", statusMessage);
  return o;
}

Json IPCEvent::loginResult(uint64_t id, bool ok) {
  Json o = Json::object();
  o.set("event", "loginResult");
  o.set("id", id);
  o.set("ok", ok);
  return o;
}

Json IPCEvent::showWindow() {
  Json o = Json::object();
  o.set("event", "showWindow");
  return o;
}

Json IPCEvent::shutdown() {
  Json o = Json::object();
  o.set("event", "shutdown");
  return o;
}

IPCPipeServer::IPCPipeServer() {
  stopEvent_ = CreateEventW(nullptr, TRUE, FALSE, nullptr);
}

IPCPipeServer::~IPCPipeServer() {
  stop();
  if (stopEvent_) CloseHandle(stopEvent_);
}

bool IPCPipeServer::start() {
  if (running_.exchange(true)) return true;
  ResetEvent(stopEvent_);
  acceptThread_ = std::thread([this] { acceptLoop(); });
  return true;
}

void IPCPipeServer::stop() {
  if (!running_.exchange(false)) return;
  SetEvent(stopEvent_);
  if (acceptThread_.joinable()) acceptThread_.join();

  std::vector<std::shared_ptr<Client>> snapshot;
  {
    std::lock_guard<std::mutex> lock(clientsMutex_);
    snapshot = std::move(clients_);
    clientCount_.store(0, std::memory_order_relaxed);
  }
  for (auto& c : snapshot) {
    CancelIoEx(c->pipe, nullptr);
    DisconnectNamedPipe(c->pipe);
    CloseHandle(c->pipe);
    if (c->readerThread.joinable()) c->readerThread.join();
  }
}

bool IPCPipeServer::writeFrame(HANDLE pipe, const std::string& frame) {
  size_t sent = 0;
  HANDLE ev = CreateEventW(nullptr, TRUE, FALSE, nullptr);
  if (!ev) return false;
  while (sent < frame.size()) {
    OVERLAPPED ov{};
    ov.hEvent = ev;
    ResetEvent(ev);
    DWORD written = 0;
    BOOL ok = WriteFile(
        pipe,
        frame.data() + sent,
        static_cast<DWORD>(frame.size() - sent),
        &written,
        &ov);
    if (!ok) {
      if (GetLastError() != ERROR_IO_PENDING) {
        CloseHandle(ev);
        return false;
      }
      if (!GetOverlappedResult(pipe, &ov, &written, TRUE)) {
        CloseHandle(ev);
        return false;
      }
    }
    if (written == 0) {
      CloseHandle(ev);
      return false;
    }
    sent += written;
  }
  CloseHandle(ev);
  return true;
}

void IPCPipeServer::send(const Json& event, uint64_t targetClientId) {
  if (targetClientId == 0 && !hasConnectedClient()) return;
  std::string frame = event.dump();
  frame.push_back('\n');

  std::vector<std::shared_ptr<Client>> targets;
  {
    std::lock_guard<std::mutex> lock(clientsMutex_);
    for (const auto& c : clients_) {
      if (targetClientId == 0 || c->id == targetClientId) {
        targets.push_back(c);
      }
    }
  }
  for (const auto& c : targets) {
    std::lock_guard<std::mutex> wlock(c->writeMutex);
    writeFrame(c->pipe, frame);
  }
}

void IPCPipeServer::acceptLoop() {
  const std::wstring pipeName = ipcPipeName();
  SECURITY_ATTRIBUTES sa{};
  PSECURITY_DESCRIPTOR sd = nullptr;
  SECURITY_ATTRIBUTES* saPtr = createUserOnlySecurityAttributes(sa, sd) ? &sa : nullptr;

  HANDLE connectEvent = CreateEventW(nullptr, TRUE, FALSE, nullptr);
  while (running_.load(std::memory_order_relaxed)) {
    HANDLE pipe = CreateNamedPipeW(
        pipeName.c_str(),
        PIPE_ACCESS_DUPLEX | FILE_FLAG_OVERLAPPED,
        PIPE_TYPE_BYTE | PIPE_READMODE_BYTE | PIPE_WAIT,
        8,
        65536,
        65536,
        0,
        saPtr);
    if (pipe == INVALID_HANDLE_VALUE) {
      Sleep(50);
      continue;
    }

    OVERLAPPED ov{};
    ov.hEvent = connectEvent;
    ResetEvent(connectEvent);
    BOOL connected = ConnectNamedPipe(pipe, &ov);
    if (!connected) {
      DWORD err = GetLastError();
      if (err == ERROR_IO_PENDING) {
        HANDLE waits[2] = {connectEvent, stopEvent_};
        DWORD w = WaitForMultipleObjects(2, waits, FALSE, INFINITE);
        if (w != WAIT_OBJECT_0) {
          CancelIoEx(pipe, &ov);
          CloseHandle(pipe);
          break;
        }
        DWORD dummy = 0;
        if (!GetOverlappedResult(pipe, &ov, &dummy, FALSE)) {
          CloseHandle(pipe);
          continue;
        }
      } else if (err != ERROR_PIPE_CONNECTED) {
        CloseHandle(pipe);
        continue;
      }
    }

    auto client = std::make_shared<Client>();
    client->id = nextClientId_.fetch_add(1, std::memory_order_relaxed);
    client->pipe = pipe;
    {
      std::lock_guard<std::mutex> lock(clientsMutex_);
      clients_.push_back(client);
      clientCount_.store(clients_.size(), std::memory_order_relaxed);
    }
    if (onClientConnected) onClientConnected(client->id);
    client->readerThread = std::thread([this, client] { readerLoop(client); });
  }

  CloseHandle(connectEvent);
  if (sd) LocalFree(sd);
}

void IPCPipeServer::readerLoop(std::shared_ptr<Client> client) {
  HANDLE ev = CreateEventW(nullptr, TRUE, FALSE, nullptr);
  std::string buffer;
  char scratch[8192];

  while (running_.load(std::memory_order_relaxed)) {
    OVERLAPPED ov{};
    ov.hEvent = ev;
    ResetEvent(ev);
    DWORD bytesRead = 0;
    BOOL ok = ReadFile(client->pipe, scratch, sizeof(scratch), &bytesRead, &ov);
    if (!ok) {
      DWORD err = GetLastError();
      if (err == ERROR_IO_PENDING) {
        HANDLE waits[2] = {ev, stopEvent_};
        DWORD w = WaitForMultipleObjects(2, waits, FALSE, INFINITE);
        if (w != WAIT_OBJECT_0 || !GetOverlappedResult(client->pipe, &ov, &bytesRead, FALSE)) {
          break;
        }
      } else {
        break;
      }
    }
    if (bytesRead == 0) break;

    buffer.append(scratch, bytesRead);
    if (buffer.size() > kMaxBufferBytes) break;

    size_t start = 0;
    while (true) {
      size_t nl = buffer.find('\n', start);
      if (nl == std::string::npos) break;
      if (nl > start) {
        std::string_view line(buffer.data() + start, nl - start);
        if (auto parsed = Json::parse(line)) {
          if (auto cmd = IPCCommand::fromJson(*parsed); cmd && onCommand) {
            onCommand(std::move(*cmd));
          }
        }
      }
      start = nl + 1;
    }
    if (start > 0) {
      buffer.erase(0, start);
    }
  }

  CloseHandle(ev);
  removeClient(client->id);
}

void IPCPipeServer::removeClient(uint64_t id) {
  std::shared_ptr<Client> removed;
  bool isEmpty = false;
  {
    std::lock_guard<std::mutex> lock(clientsMutex_);
    auto it = std::find_if(clients_.begin(), clients_.end(), [id](const auto& c) { return c->id == id; });
    if (it != clients_.end()) {
      removed = *it;
      clients_.erase(it);
    }
    clientCount_.store(clients_.size(), std::memory_order_relaxed);
    isEmpty = clients_.empty();
  }
  if (removed) {
    if (removed->readerThread.joinable() && removed->readerThread.get_id() == std::this_thread::get_id()) {
      removed->readerThread.detach();
    }
    DisconnectNamedPipe(removed->pipe);
    CloseHandle(removed->pipe);
  }
  if (isEmpty && running_.load(std::memory_order_relaxed) && onAllClientsDisconnected) {
    onAllClientsDisconnected();
  }
}

IPCPipeClient::~IPCPipeClient() {
  disconnect();
}

bool IPCPipeClient::sendOneShot(const IPCCommand& cmd) {
  const std::wstring name = ipcPipeName();
  HANDLE pipe = CreateFileW(name.c_str(), GENERIC_WRITE, 0, nullptr, OPEN_EXISTING, 0, nullptr);
  if (pipe == INVALID_HANDLE_VALUE) return false;
  std::string frame = cmd.toJson().dump();
  frame.push_back('\n');
  DWORD written = 0;
  BOOL ok = WriteFile(pipe, frame.data(), static_cast<DWORD>(frame.size()), &written, nullptr);
  FlushFileBuffers(pipe);
  CloseHandle(pipe);
  return ok && written == frame.size();
}

bool IPCPipeClient::connect() {
  const std::wstring name = ipcPipeName();
  HANDLE pipe = CreateFileW(
      name.c_str(),
      GENERIC_READ | GENERIC_WRITE,
      0,
      nullptr,
      OPEN_EXISTING,
      FILE_FLAG_OVERLAPPED,
      nullptr);
  if (pipe == INVALID_HANDLE_VALUE) return false;
  pipe_ = pipe;
  connected_.store(true, std::memory_order_relaxed);
  readerThread_ = std::thread([this] { readerLoop(); });
  return true;
}

void IPCPipeClient::disconnect() {
  if (!connected_.exchange(false)) return;
  if (pipe_ != INVALID_HANDLE_VALUE) {
    CancelIoEx(pipe_, nullptr);
    CloseHandle(pipe_);
    pipe_ = INVALID_HANDLE_VALUE;
  }
  if (readerThread_.joinable()) {
    if (readerThread_.get_id() == std::this_thread::get_id()) {
      readerThread_.detach();
    } else {
      readerThread_.join();
    }
  }
}

bool IPCPipeClient::send(const IPCCommand& cmd) {
  if (!connected_.load(std::memory_order_relaxed) || pipe_ == INVALID_HANDLE_VALUE) return false;
  std::string frame = cmd.toJson().dump();
  frame.push_back('\n');
  std::lock_guard<std::mutex> lock(writeMutex_);
  HANDLE ev = CreateEventW(nullptr, TRUE, FALSE, nullptr);
  if (!ev) return false;
  size_t sent = 0;
  while (sent < frame.size()) {
    OVERLAPPED ov{};
    ov.hEvent = ev;
    ResetEvent(ev);
    DWORD written = 0;
    BOOL ok = WriteFile(pipe_, frame.data() + sent, static_cast<DWORD>(frame.size() - sent), &written, &ov);
    if (!ok) {
      if (GetLastError() != ERROR_IO_PENDING || !GetOverlappedResult(pipe_, &ov, &written, TRUE)) {
        CloseHandle(ev);
        return false;
      }
    }
    sent += written;
  }
  CloseHandle(ev);
  return true;
}

void IPCPipeClient::readerLoop() {
  HANDLE ev = CreateEventW(nullptr, TRUE, FALSE, nullptr);
  std::string buffer;
  char scratch[16384];
  while (connected_.load(std::memory_order_relaxed)) {
    OVERLAPPED ov{};
    ov.hEvent = ev;
    ResetEvent(ev);
    DWORD bytesRead = 0;
    BOOL ok = ReadFile(pipe_, scratch, sizeof(scratch), &bytesRead, &ov);
    if (!ok) {
      if (GetLastError() != ERROR_IO_PENDING || !GetOverlappedResult(pipe_, &ov, &bytesRead, TRUE)) {
        break;
      }
    }
    if (bytesRead == 0) break;
    buffer.append(scratch, bytesRead);
    if (buffer.size() > kMaxBufferBytes) break;

    size_t start = 0;
    while (true) {
      size_t nl = buffer.find('\n', start);
      if (nl == std::string::npos) break;
      if (nl > start) {
        std::string_view line(buffer.data() + start, nl - start);
        if (auto parsed = Json::parse(line); parsed && onEvent) {
          onEvent(*parsed);
        }
      }
      start = nl + 1;
    }
    if (start > 0) buffer.erase(0, start);
  }
  CloseHandle(ev);
  if (connected_.exchange(false) && onDisconnected) {
    onDisconnected();
  }
}

}  // namespace pm
