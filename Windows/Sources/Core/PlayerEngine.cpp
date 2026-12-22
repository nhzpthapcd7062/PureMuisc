#include "Core/PlayerEngine.h"

#include <mfapi.h>
#include <mferror.h>
#include <roapi.h>
#include <SystemMediaTransportControlsInterop.h>
#include <winstring.h>
#include <wrl/event.h>
#include <wrl/implements.h>

#include <algorithm>
#include <cmath>
#include <fstream>
#include <random>
#include <sstream>
#include <thread>

#include "Core/NeteaseAPI.h"

namespace pm {

namespace {

constexpr UINT_PTR kTimerPauseRelease = 1002;
constexpr UINT kPauseReleaseMs = 60000;

std::wstring utf8ToWide(std::string_view s) {
  if (s.empty()) return {};
  int len = MultiByteToWideChar(CP_UTF8, 0, s.data(), static_cast<int>(s.size()), nullptr, 0);
  std::wstring out(len, L'\0');
  MultiByteToWideChar(CP_UTF8, 0, s.data(), static_cast<int>(s.size()), out.data(), len);
  return out;
}

class MediaEngineNotify final
    : public Microsoft::WRL::RuntimeClass<
          Microsoft::WRL::RuntimeClassFlags<Microsoft::WRL::ClassicCom>,
          IMFMediaEngineNotify> {
public:
  explicit MediaEngineNotify(std::function<void(DWORD)> handler) : handler_(std::move(handler)) {}

  STDMETHODIMP EventNotify(DWORD event, DWORD_PTR, DWORD) override {
    if (handler_) handler_(event);
    return S_OK;
  }

private:
  std::function<void(DWORD)> handler_;
};

}  // namespace

PlayerEngine& PlayerEngine::shared() {
  static PlayerEngine instance;
  return instance;
}

void PlayerEngine::initialize(HWND messageHwnd, std::function<void(std::function<void()>)> postMain) {
  msgHwnd_ = messageHwnd;
  postMain_ = std::move(postMain);
  loadState();
  initMediaEngine();
  initSMTC(messageHwnd);
}

void PlayerEngine::shutdown() {
  saveState();
  cancelPauseRelease();
  if (smtc_ && smtcToken_.value != 0) {
    smtc_->remove_ButtonPressed(smtcToken_);
    smtcToken_.value = 0;
  }
  smtc_.Reset();
  if (mediaEngine_) {
    mediaEngine_->Shutdown();
    mediaEngine_.Reset();
  }
  if (mfStarted_) {
    MFShutdown();
    mfStarted_ = false;
  }
}

void PlayerEngine::initMediaEngine() {
  if (FAILED(MFStartup(MF_VERSION))) return;
  mfStarted_ = true;

  Microsoft::WRL::ComPtr<IMFMediaEngineClassFactory> factory;
  if (FAILED(CoCreateInstance(CLSID_MFMediaEngineClassFactory, nullptr, CLSCTX_INPROC_SERVER, IID_PPV_ARGS(&factory)))) {
    return;
  }

  Microsoft::WRL::ComPtr<IMFAttributes> attrs;
  if (FAILED(MFCreateAttributes(&attrs, 2))) return;

  auto notify = Microsoft::WRL::Make<MediaEngineNotify>([this](DWORD ev) {
    if (!postMain_) return;
    postMain_([this, ev] {
      switch (ev) {
        case MF_MEDIA_ENGINE_EVENT_LOADEDMETADATA:
          if (mediaEngine_) {
            double dur = mediaEngine_->GetDuration();
            if (std::isfinite(dur) && dur > 0.0) duration = dur;
            if (pendingSeekAfterLoad_ && *pendingSeekAfterLoad_ > 1.0) {
              mediaEngine_->SetCurrentTime(*pendingSeekAfterLoad_);
            }
            pendingSeekAfterLoad_.reset();
            if (shouldPlayAfterLoad_) {
              mediaEngine_->Play();
              isPlaying = true;
            } else {
              schedulePauseRelease();
            }
            isLoadingSong = false;
            updateSMTC();
            if (onPlaybackChanged) onPlaybackChanged();
          }
          break;
        case MF_MEDIA_ENGINE_EVENT_ENDED:
          handleTrackEnded();
          break;
        case MF_MEDIA_ENGINE_EVENT_ERROR:
          handlePlaybackError();
          break;
        default:
          break;
      }
    });
  });

  attrs->SetUnknown(MF_MEDIA_ENGINE_CALLBACK, notify.Get());
  attrs->SetUINT32(MF_MEDIA_ENGINE_AUDIO_CATEGORY, 3 /* AudioCategory_Media */);

  if (SUCCEEDED(factory->CreateInstance(MF_MEDIA_ENGINE_AUDIOONLY, attrs.Get(), &mediaEngine_))) {
    mediaEngine_->SetVolume(volume);
  }
}

void PlayerEngine::initSMTC(HWND hwnd) {
  if (!hwnd) return;
  HSTRING className = nullptr;
  constexpr wchar_t kSmtcClass[] = L"Windows.Media.SystemMediaTransportControls";
  if (FAILED(WindowsCreateString(kSmtcClass, static_cast<UINT32>(wcslen(kSmtcClass)), &className))) return;

  Microsoft::WRL::ComPtr<ISystemMediaTransportControlsInterop> interop;
  HRESULT hr = RoGetActivationFactory(className, IID_PPV_ARGS(&interop));
  WindowsDeleteString(className);
  if (FAILED(hr) || !interop) return;

  if (FAILED(interop->GetForWindow(hwnd, IID_PPV_ARGS(&smtc_))) || !smtc_) return;

  smtc_->put_IsEnabled(TRUE);
  smtc_->put_IsPlayEnabled(TRUE);
  smtc_->put_IsPauseEnabled(TRUE);
  smtc_->put_IsNextEnabled(TRUE);
  smtc_->put_IsPreviousEnabled(TRUE);

  using Handler = ABI::Windows::Foundation::ITypedEventHandler<
      ABI::Windows::Media::SystemMediaTransportControls*,
      ABI::Windows::Media::SystemMediaTransportControlsButtonPressedEventArgs*>;

  auto cb = Microsoft::WRL::Callback<Handler>(
      [this](ABI::Windows::Media::ISystemMediaTransportControls*,
             ABI::Windows::Media::ISystemMediaTransportControlsButtonPressedEventArgs* args) -> HRESULT {
        ABI::Windows::Media::SystemMediaTransportControlsButton btn;
        if (FAILED(args->get_Button(&btn)) || !postMain_) return S_OK;
        postMain_([this, btn] {
          switch (btn) {
            case ABI::Windows::Media::SystemMediaTransportControlsButton_Play:
              if (!isPlaying) togglePlay();
              break;
            case ABI::Windows::Media::SystemMediaTransportControlsButton_Pause:
              if (isPlaying) togglePlay();
              break;
            case ABI::Windows::Media::SystemMediaTransportControlsButton_Next:
              next();
              break;
            case ABI::Windows::Media::SystemMediaTransportControlsButton_Previous:
              prev();
              break;
            default:
              break;
          }
        });
        return S_OK;
      });
  smtc_->add_ButtonPressed(cb.Get(), &smtcToken_);
  updateSMTC();
}

void PlayerEngine::updateSMTC() {
  if (!smtc_) return;
  smtc_->put_PlaybackStatus(
      isPlaying ? ABI::Windows::Media::MediaPlaybackStatus_Playing
                : (currentSong ? ABI::Windows::Media::MediaPlaybackStatus_Paused
                               : ABI::Windows::Media::MediaPlaybackStatus_Stopped));
  if (!currentSong) return;

  Microsoft::WRL::ComPtr<ABI::Windows::Media::ISystemMediaTransportControlsDisplayUpdater> updater;
  if (FAILED(smtc_->get_DisplayUpdater(&updater)) || !updater) return;
  updater->put_Type(ABI::Windows::Media::MediaPlaybackType_Music);

  Microsoft::WRL::ComPtr<ABI::Windows::Media::IMusicDisplayProperties> props;
  if (SUCCEEDED(updater->get_MusicProperties(&props)) && props) {
    auto setStr = [](const std::string& utf8, auto setter) {
      std::wstring w = utf8ToWide(utf8);
      HSTRING hs = nullptr;
      if (SUCCEEDED(WindowsCreateString(w.c_str(), static_cast<UINT32>(w.size()), &hs))) {
        setter(hs);
        WindowsDeleteString(hs);
      }
    };
    setStr(currentSong->name, [&](HSTRING hs) { props->put_Title(hs); });
    setStr(currentSong->artist, [&](HSTRING hs) { props->put_Artist(hs); });
    setStr(currentSong->album, [&](HSTRING hs) { props->put_AlbumTitle(hs); });
  }
  updater->Update();
}

std::wstring PlayerEngine::stateFilePath() const {
  return NeteaseAPI::shared().dataDirectory() + L"\\state.json";
}

void PlayerEngine::saveState() {
  Json o = Json::object();
  o.set("volume", static_cast<double>(volume));
  o.set("playMode", std::string(playModeRaw(playMode)));
  o.set("quality", std::string(audioQualityRaw(quality)));
  if (currentSong) {
    o.set("lastSong", currentSong->toJson());
    o.set("lastTime", currentTime);
  }
  std::ofstream out(stateFilePath(), std::ios::binary | std::ios::trunc);
  if (out) out << o.dump();
}

void PlayerEngine::loadState() {
  std::ifstream in(stateFilePath(), std::ios::binary);
  if (!in) return;
  std::ostringstream ss;
  ss << in.rdbuf();
  auto parsed = Json::parse(ss.str());
  if (!parsed || !parsed->isObject()) return;

  if (const auto* v = parsed->find("volume")) {
    volume = std::clamp(static_cast<float>(v->asDouble(0.8)), 0.0f, 1.0f);
    if (volume > 0.0f) lastNonZeroVolume_ = volume;
  }
  if (const auto* m = parsed->find("playMode"); m && m->isString()) {
    if (auto pmMode = parsePlayMode(m->asString())) playMode = *pmMode;
  }
  if (const auto* q = parsed->find("quality"); q && q->isString()) {
    if (auto aq = parseAudioQuality(q->asString())) quality = *aq;
  }
  if (const auto* sNode = parsed->find("lastSong")) {
    if (auto song = Song::fromJson(*sNode)) {
      currentSong = *song;
      duration = song->durationSec();
      double savedTime = parsed->find("lastTime") ? parsed->find("lastTime")->asDouble(0.0) : 0.0;
      currentTime = (std::isfinite(savedTime) && savedTime > 0.0) ? std::min(savedTime, duration) : 0.0;
      if (currentTime > 0.0) pendingResumeTime_ = currentTime;

      uint64_t gen = ++lyricGeneration_;
      int64_t songId = song->id;
      std::thread([this, gen, songId] {
        auto fetched = NeteaseAPI::shared().fetchLyrics(songId);
        if (!postMain_) return;
        postMain_([this, gen, lines = std::move(fetched)]() mutable {
          if (lyricGeneration_.load() != gen) return;
          lyrics = std::move(lines);
          syncLyricIndex(currentTime);
          if (onLyricsChanged) onLyricsChanged();
        });
      }).detach();
    }
  }
}

void PlayerEngine::bootstrapAccount() {
  if (NeteaseAPI::shared().rawCookie().empty()) return;
  refreshAccountAndFavoritesAsync();
}

void PlayerEngine::loginWithCookieAsync(uint64_t reqId, const std::string& cookie, std::function<void(uint64_t, bool)> done) {
  uint64_t gen = ++loginGeneration_;
  NeteaseAPI::shared().setRawCookie(cookie);
  refreshAccountAndFavoritesAsync([this, gen, reqId, done = std::move(done)](bool ok) {
    if (loginGeneration_.load() != gen) return;
    if (!ok) {
      statusMessage = "Cookie 无效或已过期";
      if (onPlaybackChanged) onPlaybackChanged();
    }
    if (done) done(reqId, ok);
  });
}

void PlayerEngine::logout() {
  ++favoritesGeneration_;
  NeteaseAPI::shared().setRawCookie("");
  user.reset();
  favoriteSongs.clear();
  likedIds.clear();
  statusMessage = "已退出登录";
  if (onLibraryChanged) onLibraryChanged();
  if (onPlaybackChanged) onPlaybackChanged();
}

void PlayerEngine::refreshAccountAndFavoritesAsync(std::function<void(bool)> done) {
  uint64_t gen = ++favoritesGeneration_;
  std::thread([this, gen, done = std::move(done)]() mutable {
    std::string err;
    auto profile = NeteaseAPI::shared().fetchAccount(&err);
    if (!profile) {
      if (postMain_) {
        postMain_([this, gen, err = std::move(err), done = std::move(done)] {
          if (favoritesGeneration_.load() != gen) return;
          user.reset();
          if (!err.empty()) statusMessage = "账号加载失败: " + err;
          if (onLibraryChanged) onLibraryChanged();
          if (onPlaybackChanged) onPlaybackChanged();
          if (done) done(false);
        });
      }
      return;
    }

    auto ids = NeteaseAPI::shared().fetchLikedIds(profile->uid, &err);
    size_t firstCount = std::min<size_t>(200, ids.size());
    std::vector<int64_t> firstIds(ids.begin(), ids.begin() + static_cast<ptrdiff_t>(firstCount));
    auto initialSongs = NeteaseAPI::shared().fetchSongDetails(firstIds, &err);
    std::vector<int64_t> restIds;
    if (ids.size() > 200) {
      restIds.assign(ids.begin() + 200, ids.end());
    }

    if (postMain_) {
      postMain_([this, gen, profile = *profile, ids = std::move(ids),
                 initialSongs = std::move(initialSongs), done = std::move(done)]() mutable {
        if (favoritesGeneration_.load() != gen) return;
        user = profile;
        likedIds.clear();
        for (int64_t id : ids) likedIds.insert(id);
        favoriteSongs = std::move(initialSongs);
        if (queue.empty() && !favoriteSongs.empty()) {
          queue = favoriteSongs;
          if (currentSong) {
            auto it = std::find_if(queue.begin(), queue.end(), [&](const Song& s) { return s.id == currentSong->id; });
            if (it != queue.end()) currentIndex = static_cast<int>(it - queue.begin());
          }
          if (onQueueChanged) onQueueChanged();
        }
        statusMessage.clear();
        if (onLibraryChanged) onLibraryChanged();
        if (onPlaybackChanged) onPlaybackChanged();
        if (done) done(true);
      });
    }

    if (!restIds.empty()) {
      auto restSongs = NeteaseAPI::shared().fetchSongDetails(restIds);
      if (!restSongs.empty() && postMain_) {
        int64_t expectedUid = profile->uid;
        postMain_([this, gen, expectedUid, restSongs = std::move(restSongs)]() mutable {
          if (favoritesGeneration_.load() != gen || !user || user->uid != expectedUid) return;
          std::unordered_set<int64_t> existing;
          existing.reserve(favoriteSongs.size());
          for (const auto& s : favoriteSongs) existing.insert(s.id);
          bool added = false;
          for (auto& s : restSongs) {
            if (existing.insert(s.id).second) {
              favoriteSongs.push_back(std::move(s));
              added = true;
            }
          }
          if (added && onLibraryChanged) onLibraryChanged();
        });
      }
    }
  }).detach();
}

void PlayerEngine::searchAsync(uint64_t reqId, const std::string& keyword, std::function<void(uint64_t)> done) {
  uint64_t gen = ++searchGeneration_;
  std::thread([this, gen, reqId, keyword, done = std::move(done)]() mutable {
    std::string err;
    auto songs = NeteaseAPI::shared().searchSongs(keyword, 30, &err);
    if (!postMain_) return;
    postMain_([this, gen, reqId, songs = std::move(songs), err = std::move(err), done = std::move(done)]() mutable {
      if (searchGeneration_.load() != gen) return;
      searchResults = std::move(songs);
      if (!err.empty()) {
        statusMessage = "搜索失败: " + err;
      } else {
        statusMessage = searchResults.empty() ? "没有找到相关歌曲" : "";
      }
      if (done) done(reqId);
    });
  }).detach();
}

void PlayerEngine::play(const Song& song,
                        const std::vector<Song>* list,
                        std::optional<double> startAt,
                        bool isAutoSkip,
                        bool isRetry) {
  cancelPauseRelease();
  if (!isAutoSkip && !isRetry) consecutiveFailures_ = 0;

  bool queueModified = false;
  if (list && !list->empty()) {
    queue = *list;
    queueModified = true;
  } else if (std::none_of(queue.begin(), queue.end(), [&](const Song& s) { return s.id == song.id; })) {
    queue.insert(queue.begin(), song);
    queueModified = true;
  }
  auto it = std::find_if(queue.begin(), queue.end(), [&](const Song& s) { return s.id == song.id; });
  if (it != queue.end()) currentIndex = static_cast<int>(it - queue.begin());

  currentSong = song;
  duration = song.durationSec();
  currentTime = startAt.value_or(0.0);
  pendingResumeTime_.reset();
  lastSavedBucket_ = -1;
  isLoadingSong = true;
  statusMessage.clear();
  hasRetriedExpiredURL_ = isRetry;
  saveState();

  if (!isRetry) {
    lyrics.clear();
    currentLyricIndex = -1;
    isLoadingLyrics = true;
    if (onLyricsChanged) onLyricsChanged();

    uint64_t lGen = ++lyricGeneration_;
    int64_t songId = song.id;
    std::thread([this, lGen, songId] {
      auto fetched = NeteaseAPI::shared().fetchLyrics(songId);
      if (!postMain_) return;
      postMain_([this, lGen, lines = std::move(fetched)]() mutable {
        if (lyricGeneration_.load() != lGen) return;
        lyrics = std::move(lines);
        isLoadingLyrics = false;
        syncLyricIndex(currentTime);
        if (onLyricsChanged) onLyricsChanged();
      });
    }).detach();
  }

  if (queueModified && onQueueChanged) onQueueChanged();
  if (onPlaybackChanged) onPlaybackChanged();

  uint64_t pGen = ++playGeneration_;
  std::string level(audioQualityRaw(quality));
  std::thread([this, pGen, song, level = std::move(level), startAt] {
    auto resolved = NeteaseAPI::shared().fetchSongURL(song.id, level);
    if (!postMain_) return;
    postMain_([this, pGen, song, resolved = std::move(resolved), startAt] {
      if (playGeneration_.load() != pGen) return;
      if (!resolved) {
        handleUnavailableTrack(song);
        return;
      }
      consecutiveFailures_ = 0;
      actualQuality = resolved->actualQuality.value_or(quality);

      if (!mediaEngine_) {
        isLoadingSong = false;
        statusMessage = "音频引擎未就绪";
        if (onPlaybackChanged) onPlaybackChanged();
        return;
      }

      std::wstring wurl = utf8ToWide(resolved->url);
      BSTR bstr = SysAllocString(wurl.c_str());
      pendingSeekAfterLoad_ = startAt;
      shouldPlayAfterLoad_ = true;
      hasLoadedSource_ = true;
      mediaEngine_->SetSource(bstr);
      SysFreeString(bstr);
      mediaEngine_->SetVolume(volume);
      mediaEngine_->Load();
    });
  }).detach();
}

void PlayerEngine::togglePlay() {
  if (currentSong && !hasLoadedSource_) {
    play(*currentSong, nullptr, pendingResumeTime_.value_or(currentTime));
    return;
  }
  if (!currentSong) {
    if (!queue.empty()) {
      play(queue.front());
    } else if (!favoriteSongs.empty()) {
      play(favoriteSongs.front(), &favoriteSongs);
    }
    return;
  }
  if (!mediaEngine_) return;

  if (isPlaying) {
    mediaEngine_->Pause();
    isPlaying = false;
    saveState();
    schedulePauseRelease();
  } else {
    cancelPauseRelease();
    mediaEngine_->Play();
    isPlaying = true;
  }
  updateSMTC();
  if (onPlaybackChanged) onPlaybackChanged();
}

bool PlayerEngine::isCurrentSongInQueue() const {
  return currentSong && currentIndex >= 0 && currentIndex < static_cast<int>(queue.size()) &&
         queue[currentIndex].id == currentSong->id;
}

void PlayerEngine::next(bool isAutoSkip) {
  if (queue.empty()) return;
  int nextIdx = 0;
  if (playMode == PlayMode::Shuffle && queue.size() > 1) {
    thread_local std::mt19937 rng{std::random_device{}()};
    if (isCurrentSongInQueue()) {
      std::uniform_int_distribution<int> dist(0, static_cast<int>(queue.size()) - 2);
      int r = dist(rng);
      nextIdx = r >= currentIndex ? r + 1 : r;
    } else {
      std::uniform_int_distribution<int> dist(0, static_cast<int>(queue.size()) - 1);
      nextIdx = dist(rng);
    }
  } else {
    nextIdx = (currentIndex + 1) % static_cast<int>(queue.size());
  }
  play(queue[nextIdx], nullptr, std::nullopt, isAutoSkip);
}

void PlayerEngine::prev() {
  if (queue.empty()) return;
  int prevIdx = 0;
  if (isCurrentSongInQueue()) {
    prevIdx = currentIndex <= 0 ? static_cast<int>(queue.size()) - 1 : currentIndex - 1;
  } else {
    prevIdx = (currentIndex >= 0 && currentIndex < static_cast<int>(queue.size()))
                  ? currentIndex
                  : static_cast<int>(queue.size()) - 1;
  }
  play(queue[prevIdx]);
}

void PlayerEngine::seek(double seconds) {
  if (!std::isfinite(seconds) || seconds < 0.0) return;
  if (mediaEngine_ && hasLoadedSource_) {
    mediaEngine_->SetCurrentTime(seconds);
    if (!isPlaying) schedulePauseRelease();
  } else {
    pendingResumeTime_ = seconds;
  }
  currentTime = seconds;
  syncLyricIndex(seconds);
  if (onLyricProgress) onLyricProgress(currentLyricProgress());
  saveState();
}

void PlayerEngine::setVolume(float vol) {
  volume = std::clamp(vol, 0.0f, 1.0f);
  if (volume > 0.0f) lastNonZeroVolume_ = volume;
  if (mediaEngine_) mediaEngine_->SetVolume(volume);
  saveState();
}

void PlayerEngine::toggleMute() {
  if (volume > 0.0f) {
    lastNonZeroVolume_ = volume;
    setVolume(0.0f);
  } else {
    setVolume(lastNonZeroVolume_ > 0.0f ? lastNonZeroVolume_ : 0.8f);
  }
}

void PlayerEngine::setQuality(AudioQuality newQuality) {
  if (quality == newQuality) return;
  quality = newQuality;
  saveState();
  if (!currentSong) {
    if (onPlaybackChanged) onPlaybackChanged();
    return;
  }

  cancelPauseRelease();
  double resumeTime = currentTime;
  bool shouldPlay = isPlaying;
  Song song = *currentSong;
  isLoadingSong = true;
  if (onPlaybackChanged) onPlaybackChanged();

  uint64_t pGen = ++playGeneration_;
  std::string level(audioQualityRaw(newQuality));
  std::thread([this, pGen, song, newQuality, level = std::move(level), resumeTime, shouldPlay] {
    auto resolved = NeteaseAPI::shared().fetchSongURL(song.id, level);
    if (!postMain_) return;
    postMain_([this, pGen, newQuality, resolved = std::move(resolved), resumeTime, shouldPlay] {
      if (playGeneration_.load() != pGen) return;
      if (!resolved || !mediaEngine_) {
        isLoadingSong = false;
        statusMessage = std::string("切换音质失败，当前歌曲暂不支持 ") + std::string(audioQualityLabel(newQuality));
        if (onPlaybackChanged) onPlaybackChanged();
        return;
      }
      actualQuality = resolved->actualQuality.value_or(newQuality);
      std::wstring wurl = utf8ToWide(resolved->url);
      BSTR bstr = SysAllocString(wurl.c_str());
      pendingSeekAfterLoad_ = resumeTime;
      shouldPlayAfterLoad_ = shouldPlay;
      hasLoadedSource_ = true;
      mediaEngine_->SetSource(bstr);
      SysFreeString(bstr);
      mediaEngine_->SetVolume(volume);
      mediaEngine_->Load();
    });
  }).detach();
}

void PlayerEngine::setPlayMode(PlayMode newMode) {
  playMode = newMode;
  saveState();
  if (onPlaybackChanged) onPlaybackChanged();
}

void PlayerEngine::toggleLike(const Song& song) {
  if (!user) {
    statusMessage = "请先通过 Cookie 登录网易云账号";
    if (onPlaybackChanged) onPlaybackChanged();
    return;
  }
  bool nextState = likedIds.find(song.id) == likedIds.end();
  std::optional<size_t> removedIdx;
  if (nextState) {
    likedIds.insert(song.id);
    if (std::none_of(favoriteSongs.begin(), favoriteSongs.end(), [&](const Song& s) { return s.id == song.id; })) {
      favoriteSongs.insert(favoriteSongs.begin(), song);
    }
  } else {
    likedIds.erase(song.id);
    auto it = std::find_if(favoriteSongs.begin(), favoriteSongs.end(), [&](const Song& s) { return s.id == song.id; });
    if (it != favoriteSongs.end()) {
      removedIdx = static_cast<size_t>(it - favoriteSongs.begin());
      favoriteSongs.erase(it);
    }
  }
  if (onLibraryChanged) onLibraryChanged();

  std::thread([this, song, nextState, removedIdx] {
    bool ok = NeteaseAPI::shared().likeSong(song.id, nextState);
    if (ok || !postMain_) return;
    postMain_([this, song, nextState, removedIdx] {
      if (nextState) {
        likedIds.erase(song.id);
        favoriteSongs.erase(
            std::remove_if(favoriteSongs.begin(), favoriteSongs.end(), [&](const Song& s) { return s.id == song.id; }),
            favoriteSongs.end());
      } else {
        likedIds.insert(song.id);
        if (std::none_of(favoriteSongs.begin(), favoriteSongs.end(), [&](const Song& s) { return s.id == song.id; })) {
          size_t pos = std::min(removedIdx.value_or(0), favoriteSongs.size());
          favoriteSongs.insert(favoriteSongs.begin() + static_cast<ptrdiff_t>(pos), song);
        }
      }
      if (onLibraryChanged) onLibraryChanged();
    });
  }).detach();
}

void PlayerEngine::removeFromQueue(int64_t songId) {
  auto it = std::find_if(queue.begin(), queue.end(), [&](const Song& s) { return s.id == songId; });
  if (it == queue.end()) return;
  int idx = static_cast<int>(it - queue.begin());
  queue.erase(it);
  if (idx < currentIndex) {
    --currentIndex;
  } else if (idx == currentIndex) {
    currentIndex = queue.empty() ? -1 : idx - 1;
  }
  if (onQueueChanged) onQueueChanged();
}

void PlayerEngine::clearQueue() {
  queue.clear();
  currentIndex = -1;
  if (onQueueChanged) onQueueChanged();
}

void PlayerEngine::clearStatus() {
  statusMessage.clear();
  if (onPlaybackChanged) onPlaybackChanged();
}

void PlayerEngine::onProgressTick() {
  if (!mediaEngine_ || !hasLoadedSource_ || !isPlaying) return;
  double sec = mediaEngine_->GetCurrentTime();
  if (std::isfinite(sec) && sec >= 0.0) {
    currentTime = sec;
    syncLyricIndex(sec);
    if (onLyricProgress) onLyricProgress(currentLyricProgress());
    int bucket = static_cast<int>(sec) / 3;
    if (bucket != lastSavedBucket_) {
      lastSavedBucket_ = bucket;
      saveState();
    }
  }
  double dur = mediaEngine_->GetDuration();
  if (std::isfinite(dur) && dur > 0.0) duration = dur;
}

void PlayerEngine::schedulePauseRelease() {
  if (msgHwnd_) SetTimer(msgHwnd_, kTimerPauseRelease, kPauseReleaseMs, nullptr);
}

void PlayerEngine::cancelPauseRelease() {
  if (msgHwnd_) KillTimer(msgHwnd_, kTimerPauseRelease);
}

void PlayerEngine::onPauseReleaseTimer() {
  cancelPauseRelease();
  if (isPlaying || isLoadingSong || !hasLoadedSource_) return;
  releaseMediaSource();
}

void PlayerEngine::releaseMediaSource() {
  pendingResumeTime_ = currentTime;
  saveState();
  hasLoadedSource_ = false;
  if (mediaEngine_) {
    mediaEngine_->SetSource(nullptr);
  }
}

void PlayerEngine::handleTrackEnded() {
  if (playMode == PlayMode::LoopOne && currentSong && mediaEngine_) {
    cancelPauseRelease();
    seek(0.0);
    mediaEngine_->Play();
    isPlaying = true;
    updateSMTC();
    if (onPlaybackChanged) onPlaybackChanged();
    return;
  }
  next();
}

void PlayerEngine::handlePlaybackError() {
  if (!currentSong) return;
  Song song = *currentSong;
  if (!hasRetriedExpiredURL_) {
    play(song, nullptr, currentTime, false, true);
  } else {
    handleUnavailableTrack(song);
  }
}

void PlayerEngine::handleUnavailableTrack(const Song& song) {
  isLoadingSong = false;
  isPlaying = false;
  ++consecutiveFailures_;
  int maxSkips = std::min(5, std::max(1, static_cast<int>(queue.size()) - 1));
  if (queue.size() <= 1 || consecutiveFailures_ > maxSkips) {
    statusMessage = "暂无可播放音源：" + song.name + "（已停止自动跳过）";
    updateSMTC();
    if (onPlaybackChanged) onPlaybackChanged();
    return;
  }
  statusMessage = "暂无可播放音源，已跳过：" + song.name;
  updateSMTC();
  if (onPlaybackChanged) onPlaybackChanged();

  uint64_t pGen = ++playGeneration_;
  std::thread([this, pGen] {
    Sleep(300);
    if (!postMain_) return;
    postMain_([this, pGen] {
      if (playGeneration_.load() != pGen) return;
      next(true);
    });
  }).detach();
}

void PlayerEngine::syncLyricIndex(double time) {
  int count = static_cast<int>(lyrics.size());
  if (count == 0) {
    if (currentLyricIndex != -1) {
      currentLyricIndex = -1;
      if (onLyricChanged) onLyricChanged();
    }
    return;
  }
  double threshold = time + 0.15;
  int idx = -1;
  if (currentLyricIndex >= 0 && currentLyricIndex < count && lyrics[currentLyricIndex].time <= threshold) {
    if (currentLyricIndex + 1 == count || lyrics[currentLyricIndex + 1].time > threshold) return;
    if (currentLyricIndex + 2 == count || lyrics[currentLyricIndex + 2].time > threshold) idx = currentLyricIndex + 1;
  }
  if (idx == -1) {
    int lo = 0, hi = count - 1;
    while (lo <= hi) {
      int mid = (lo + hi) >> 1;
      if (lyrics[mid].time <= threshold) {
        idx = mid;
        lo = mid + 1;
      } else {
        hi = mid - 1;
      }
    }
  }
  if (idx != currentLyricIndex) {
    currentLyricIndex = idx;
    if (onLyricChanged) onLyricChanged();
  }
}

std::string PlayerEngine::currentLyricText() const {
  if (currentLyricIndex >= 0 && currentLyricIndex < static_cast<int>(lyrics.size())) {
    if (!lyrics[currentLyricIndex].text.empty()) return lyrics[currentLyricIndex].text;
  }
  if (currentSong) return currentSong->name + " - " + currentSong->artist;
  return {};
}

double PlayerEngine::currentLyricSpan() const {
  if (currentLyricIndex < 0 || currentLyricIndex >= static_cast<int>(lyrics.size())) return 4.0;
  double start = lyrics[currentLyricIndex].time;
  double nextTime = (currentLyricIndex + 1 < static_cast<int>(lyrics.size()))
                        ? lyrics[currentLyricIndex + 1].time
                        : std::max(duration, start + 4.0);
  return std::max(0.8, nextTime - start);
}

double PlayerEngine::currentLyricProgress() const {
  if (currentLyricIndex < 0 || currentLyricIndex >= static_cast<int>(lyrics.size())) return 0.0;
  return std::clamp((currentTime - lyrics[currentLyricIndex].time) / currentLyricSpan(), 0.0, 1.0);
}

PlaybackState PlayerEngine::makePlaybackState() const {
  PlaybackState s;
  s.currentIndex = currentIndex;
  s.currentSong = currentSong;
  s.isPlaying = isPlaying;
  s.isLoadingSong = isLoadingSong;
  s.currentTime = currentTime;
  s.duration = duration;
  s.volume = volume;
  s.playMode = std::string(playModeRaw(playMode));
  s.quality = std::string(audioQualityRaw(quality));
  if (actualQuality) s.actualQuality = std::string(audioQualityRaw(*actualQuality));
  s.statusMessage = statusMessage;
  s.currentLyricIndex = currentLyricIndex;
  s.isLoadingLyrics = isLoadingLyrics;
  return s;
}

PlayerSnapshot PlayerEngine::makeSnapshot() const {
  PlayerSnapshot snap;
  snap.user = user;
  snap.favoriteSongs = favoriteSongs;
  snap.searchResults = searchResults;
  snap.likedIds.assign(likedIds.begin(), likedIds.end());
  snap.queue = queue;
  snap.lyrics = lyrics;
  snap.playback = makePlaybackState();
  return snap;
}

}  // namespace pm
