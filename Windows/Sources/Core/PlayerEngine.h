#pragma once

#include <windows.h>
#include <mfmediaengine.h>
#include <windows.media.h>
#include <wrl/client.h>

#include <atomic>
#include <cstdint>
#include <functional>
#include <optional>
#include <string>
#include <unordered_set>
#include <vector>

#include "Shared/Models.h"

namespace pm {

class PlayerEngine {
public:
  static PlayerEngine& shared();

  void initialize(HWND messageHwnd, std::function<void(std::function<void()>)> postMain);
  void shutdown();

  // State (accessed strictly on main Win32 UI thread)
  std::optional<UserProfile> user;
  std::vector<Song> favoriteSongs;
  std::vector<Song> searchResults;
  std::unordered_set<int64_t> likedIds;

  std::vector<Song> queue;
  int currentIndex = -1;
  std::optional<Song> currentSong;
  bool isPlaying = false;
  bool isLoadingSong = false;
  double currentTime = 0.0;
  double duration = 0.0;
  float volume = 0.8f;
  PlayMode playMode = PlayMode::Sequence;
  AudioQuality quality = AudioQuality::Higher;
  std::optional<AudioQuality> actualQuality;
  std::string statusMessage;
  std::vector<LyricLine> lyrics;
  int currentLyricIndex = -1;
  bool isLoadingLyrics = false;

  // Callbacks
  std::function<void()> onPlaybackChanged;
  std::function<void()> onLyricsChanged;
  std::function<void()> onLibraryChanged;
  std::function<void()> onQueueChanged;
  std::function<void()> onLyricChanged;
  std::function<void(double progress)> onLyricProgress;

  // Actions
  void bootstrapAccount();
  void loginWithCookieAsync(uint64_t reqId, const std::string& cookie, std::function<void(uint64_t, bool)> done);
  void logout();
  void searchAsync(uint64_t reqId, const std::string& keyword, std::function<void(uint64_t)> done);

  void play(const Song& song,
            const std::vector<Song>* list = nullptr,
            std::optional<double> startAt = std::nullopt,
            bool isAutoSkip = false,
            bool isRetry = false);
  void togglePlay();
  void next(bool isAutoSkip = false);
  void prev();
  void seek(double seconds);
  void setVolume(float vol);
  void toggleMute();
  void setQuality(AudioQuality newQuality);
  void setPlayMode(PlayMode newMode);
  void toggleLike(const Song& song);
  void removeFromQueue(int64_t songId);
  void clearQueue();
  void clearStatus();

  // Timers & events from CoreMain message loop
  void onProgressTick();
  void onPauseReleaseTimer();
  void saveState();

  std::string currentLyricText() const;
  double currentLyricSpan() const;
  double currentLyricProgress() const;
  PlaybackState makePlaybackState() const;
  PlayerSnapshot makeSnapshot() const;

private:
  PlayerEngine() = default;

  void loadState();
  void initMediaEngine();
  void initSMTC(HWND hwnd);
  void updateSMTC();
  void syncLyricIndex(double time);
  void handleTrackEnded();
  void handlePlaybackError();
  void handleUnavailableTrack(const Song& song);
  void schedulePauseRelease();
  void cancelPauseRelease();
  void releaseMediaSource();
  bool isCurrentSongInQueue() const;
  void refreshAccountAndFavoritesAsync(std::function<void(bool)> done = nullptr);
  std::wstring stateFilePath() const;

  HWND msgHwnd_ = nullptr;
  std::function<void(std::function<void()>)> postMain_;

  Microsoft::WRL::ComPtr<IMFMediaEngine> mediaEngine_;
  Microsoft::WRL::ComPtr<ABI::Windows::Media::ISystemMediaTransportControls> smtc_;
  EventRegistrationToken smtcToken_{};
  bool mfStarted_ = false;
  bool hasLoadedSource_ = false;
  std::optional<double> pendingSeekAfterLoad_;
  std::optional<double> pendingResumeTime_;
  bool shouldPlayAfterLoad_ = false;
  int lastSavedBucket_ = -1;
  int consecutiveFailures_ = 0;
  bool hasRetriedExpiredURL_ = false;
  float lastNonZeroVolume_ = 0.8f;

  std::atomic<uint64_t> playGeneration_{0};
  std::atomic<uint64_t> lyricGeneration_{0};
  std::atomic<uint64_t> searchGeneration_{0};
  std::atomic<uint64_t> loginGeneration_{0};
  std::atomic<uint64_t> favoritesGeneration_{0};
};

}  // namespace pm
