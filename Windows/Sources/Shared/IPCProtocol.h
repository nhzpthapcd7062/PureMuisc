#pragma once

#include <windows.h>

#include <atomic>
#include <cstdint>
#include <functional>
#include <memory>
#include <mutex>
#include <optional>
#include <string>
#include <thread>
#include <vector>

#include "Shared/Models.h"

namespace pm {

enum class PlaySource {
  Favorites,
  Search,
  Queue,
};

enum class IPCCommandType {
  ShowWindow,
  Play,
  TogglePlay,
  Next,
  Prev,
  Seek,
  SetVolume,
  ToggleMute,
  SetQuality,
  SetPlayMode,
  ToggleLike,
  RemoveFromQueue,
  ClearQueue,
  ClearStatus,
  Search,
  Login,
  Logout,
  Quit,
};

struct IPCCommand {
  IPCCommandType type = IPCCommandType::ShowWindow;
  uint64_t requestId = 0;
  std::optional<Song> song;
  std::optional<PlaySource> source;
  double seconds = 0.0;
  float volume = 0.8f;
  int64_t songId = 0;
  std::string text;

  Json toJson() const;
  static std::optional<IPCCommand> fromJson(const Json& j);
};

struct IPCEvent {
  static Json snapshot(const PlayerSnapshot& snap);
  static Json playback(const PlaybackState& state);
  static Json progress(double currentTime, double duration, int currentLyricIndex);
  static Json lyrics(const std::vector<LyricLine>& lines, int currentIndex, bool isLoading);
  static Json library(const std::optional<UserProfile>& user,
                      const std::vector<Song>& favoriteSongs,
                      const std::vector<int64_t>& likedIds);
  static Json queue(const std::vector<Song>& songs, int currentIndex);
  static Json searchResults(uint64_t id, const std::vector<Song>& songs, const std::string& statusMessage);
  static Json loginResult(uint64_t id, bool ok);
  static Json showWindow();
  static Json shutdown();
};

std::wstring ipcPipeName();

class IPCPipeServer {
public:
  IPCPipeServer();
  ~IPCPipeServer();

  std::function<void(uint64_t clientId)> onClientConnected;
  std::function<void()> onAllClientsDisconnected;
  std::function<void(IPCCommand)> onCommand;

  bool start();
  void stop();
  bool hasConnectedClient() const { return clientCount_.load(std::memory_order_relaxed) > 0; }
  void send(const Json& event, uint64_t targetClientId = 0);

private:
  struct Client {
    uint64_t id = 0;
    HANDLE pipe = INVALID_HANDLE_VALUE;
    std::mutex writeMutex;
    std::thread readerThread;
  };

  void acceptLoop();
  void readerLoop(std::shared_ptr<Client> client);
  void removeClient(uint64_t id);
  static bool writeFrame(HANDLE pipe, const std::string& frame);

  std::atomic<bool> running_{false};
  std::atomic<size_t> clientCount_{0};
  std::atomic<uint64_t> nextClientId_{1};
  HANDLE stopEvent_ = nullptr;
  std::thread acceptThread_;
  std::mutex clientsMutex_;
  std::vector<std::shared_ptr<Client>> clients_;
};

class IPCPipeClient {
public:
  IPCPipeClient() = default;
  ~IPCPipeClient();

  std::function<void(const Json&)> onEvent;
  std::function<void()> onDisconnected;

  static bool sendOneShot(const IPCCommand& cmd);

  bool connect();
  void disconnect();
  bool send(const IPCCommand& cmd);

private:
  void readerLoop();

  std::atomic<bool> connected_{false};
  HANDLE pipe_ = INVALID_HANDLE_VALUE;
  std::mutex writeMutex_;
  std::thread readerThread_;
};

}  // namespace pm
