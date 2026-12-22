#pragma once

#include <cmath>
#include <cstdint>
#include <cstdio>
#include <optional>
#include <string>
#include <string_view>
#include <vector>

#include "Shared/Json.h"

namespace pm {

struct Song {
  int64_t id = 0;
  std::string name;
  std::string artist;
  std::string album;
  std::string coverURL;
  int64_t durationMs = 0;

  double durationSec() const { return static_cast<double>(durationMs) / 1000.0; }

  std::string coverThumbURL() const {
    if (coverURL.empty()) return {};
    return coverURL + (coverURL.find('?') != std::string::npos ? "&" : "?") + "param=120y120";
  }

  std::string coverLargeURL() const {
    if (coverURL.empty()) return {};
    return coverURL + (coverURL.find('?') != std::string::npos ? "&" : "?") + "param=480y480";
  }

  Json toJson() const {
    Json o = Json::object();
    o.set("id", id);
    o.set("name", name);
    o.set("artist", artist);
    o.set("album", album);
    o.set("coverURL", coverURL);
    o.set("durationMs", durationMs);
    return o;
  }

  static std::optional<Song> fromJson(const Json& j) {
    if (!j.isObject()) return std::nullopt;
    const auto* idNode = j.find("id");
    const auto* nameNode = j.find("name");
    if (!idNode || !nameNode) return std::nullopt;
    Song s;
    s.id = idNode->asInt();
    s.name = nameNode->asString();
    if (const auto* v = j.find("artist")) s.artist = v->asString();
    if (const auto* v = j.find("album")) s.album = v->asString();
    if (const auto* v = j.find("coverURL")) s.coverURL = v->asString();
    if (const auto* v = j.find("durationMs")) s.durationMs = v->asInt();
    return s;
  }
};

struct UserProfile {
  int64_t uid = 0;
  std::string nickname;
  std::string avatarURL;

  Json toJson() const {
    Json o = Json::object();
    o.set("uid", uid);
    o.set("nickname", nickname);
    o.set("avatarURL", avatarURL);
    return o;
  }

  static std::optional<UserProfile> fromJson(const Json& j) {
    if (!j.isObject()) return std::nullopt;
    const auto* uidNode = j.find("uid");
    const auto* nameNode = j.find("nickname");
    if (!uidNode || !nameNode) return std::nullopt;
    UserProfile u;
    u.uid = uidNode->asInt();
    u.nickname = nameNode->asString();
    if (const auto* v = j.find("avatarURL")) u.avatarURL = v->asString();
    return u;
  }
};

enum class PlayMode {
  Sequence,
  LoopOne,
  Shuffle,
};

inline std::string_view playModeRaw(PlayMode mode) {
  switch (mode) {
    case PlayMode::Sequence: return "顺序播放";
    case PlayMode::LoopOne: return "单曲循环";
    case PlayMode::Shuffle: return "随机播放";
  }
  return "顺序播放";
}

inline std::optional<PlayMode> parsePlayMode(std::string_view raw) {
  if (raw == "顺序播放") return PlayMode::Sequence;
  if (raw == "单曲循环") return PlayMode::LoopOne;
  if (raw == "随机播放") return PlayMode::Shuffle;
  return std::nullopt;
}

inline PlayMode nextPlayMode(PlayMode mode) {
  switch (mode) {
    case PlayMode::Sequence: return PlayMode::Shuffle;
    case PlayMode::Shuffle: return PlayMode::LoopOne;
    case PlayMode::LoopOne: return PlayMode::Sequence;
  }
  return PlayMode::Sequence;
}

enum class AudioQuality {
  Standard,
  Higher,
  Exhigh,
  Lossless,
};

inline std::string_view audioQualityRaw(AudioQuality q) {
  switch (q) {
    case AudioQuality::Standard: return "standard";
    case AudioQuality::Higher: return "higher";
    case AudioQuality::Exhigh: return "exhigh";
    case AudioQuality::Lossless: return "lossless";
  }
  return "higher";
}

inline std::string_view audioQualityLabel(AudioQuality q) {
  switch (q) {
    case AudioQuality::Standard: return "标准";
    case AudioQuality::Higher: return "较高";
    case AudioQuality::Exhigh: return "极高";
    case AudioQuality::Lossless: return "无损";
  }
  return "较高";
}

inline std::optional<AudioQuality> parseAudioQuality(std::string_view raw) {
  if (raw == "standard") return AudioQuality::Standard;
  if (raw == "higher") return AudioQuality::Higher;
  if (raw == "exhigh") return AudioQuality::Exhigh;
  if (raw == "lossless") return AudioQuality::Lossless;
  return std::nullopt;
}

struct LyricLine {
  int id = 0;
  double time = 0.0;
  std::string text;
  std::string translation;

  Json toJson() const {
    Json o = Json::object();
    o.set("id", id);
    o.set("time", time);
    o.set("text", text);
    o.set("translation", translation);
    return o;
  }

  static std::optional<LyricLine> fromJson(const Json& j) {
    if (!j.isObject()) return std::nullopt;
    LyricLine l;
    if (const auto* v = j.find("id")) l.id = static_cast<int>(v->asInt());
    if (const auto* v = j.find("time")) l.time = v->asDouble();
    if (const auto* v = j.find("text")) l.text = v->asString();
    if (const auto* v = j.find("translation")) l.translation = v->asString();
    return l;
  }
};

struct PlaybackState {
  int currentIndex = -1;
  std::optional<Song> currentSong;
  bool isPlaying = false;
  bool isLoadingSong = false;
  double currentTime = 0.0;
  double duration = 0.0;
  float volume = 0.8f;
  std::string playMode = std::string(playModeRaw(PlayMode::Sequence));
  std::string quality = std::string(audioQualityRaw(AudioQuality::Higher));
  std::optional<std::string> actualQuality;
  std::string statusMessage;
  int currentLyricIndex = -1;
  bool isLoadingLyrics = false;

  Json toJson() const {
    Json o = Json::object();
    o.set("currentIndex", currentIndex);
    o.set("currentSong", currentSong ? currentSong->toJson() : Json(nullptr));
    o.set("isPlaying", isPlaying);
    o.set("isLoadingSong", isLoadingSong);
    o.set("currentTime", currentTime);
    o.set("duration", duration);
    o.set("volume", static_cast<double>(volume));
    o.set("playMode", playMode);
    o.set("quality", quality);
    o.set("actualQuality", actualQuality ? Json(*actualQuality) : Json(nullptr));
    o.set("statusMessage", statusMessage);
    o.set("currentLyricIndex", currentLyricIndex);
    o.set("isLoadingLyrics", isLoadingLyrics);
    return o;
  }
};

struct PlayerSnapshot {
  std::optional<UserProfile> user;
  std::vector<Song> favoriteSongs;
  std::vector<Song> searchResults;
  std::vector<int64_t> likedIds;
  std::vector<Song> queue;
  std::vector<LyricLine> lyrics;
  PlaybackState playback;

  Json toJson() const {
    Json o = Json::object();
    o.set("user", user ? user->toJson() : Json(nullptr));
    Json favs = Json::array();
    for (const auto& s : favoriteSongs) favs.push(s.toJson());
    o.set("favoriteSongs", std::move(favs));
    Json search = Json::array();
    for (const auto& s : searchResults) search.push(s.toJson());
    o.set("searchResults", std::move(search));
    Json likes = Json::array();
    for (int64_t id : likedIds) likes.push(id);
    o.set("likedIds", std::move(likes));
    Json q = Json::array();
    for (const auto& s : queue) q.push(s.toJson());
    o.set("queue", std::move(q));
    Json lyr = Json::array();
    for (const auto& l : lyrics) lyr.push(l.toJson());
    o.set("lyrics", std::move(lyr));
    o.set("playback", playback.toJson());
    return o;
  }
};

inline std::string formatTime(double seconds) {
  if (!std::isfinite(seconds) || seconds < 0.0) return "00:00";
  int total = static_cast<int>(seconds);
  char buf[16];
  std::snprintf(buf, sizeof(buf), "%02d:%02d", total / 60, total % 60);
  return std::string(buf);
}

}  // namespace pm
