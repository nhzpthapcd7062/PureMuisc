#pragma once

#include <cstdint>
#include <mutex>
#include <optional>
#include <string>
#include <vector>

#include "Shared/Models.h"

namespace pm {

struct ResolvedSongURL {
  std::string url;
  std::optional<AudioQuality> actualQuality;
};

class NeteaseAPI {
public:
  static NeteaseAPI& shared();

  std::string rawCookie();
  void setRawCookie(const std::string& cookie);
  std::wstring dataDirectory();

  std::optional<UserProfile> fetchAccount(std::string* errorOut = nullptr);
  std::vector<Song> searchSongs(const std::string& keyword, int limit = 30, std::string* errorOut = nullptr);
  std::vector<int64_t> fetchLikedIds(int64_t uid, std::string* errorOut = nullptr);
  std::vector<Song> fetchSongDetails(const std::vector<int64_t>& ids, std::string* errorOut = nullptr);
  bool likeSong(int64_t id, bool like);
  std::optional<ResolvedSongURL> fetchSongURL(int64_t id, std::string_view level = "higher");
  std::vector<LyricLine> fetchLyrics(int64_t songId);

  static std::vector<LyricLine> parseLRC(const std::string& lrc, const std::string& translationLrc);

private:
  NeteaseAPI();
  ~NeteaseAPI();

  std::optional<Json> weapiPost(const std::wstring& path, Json data, std::string* errorOut = nullptr);
  std::vector<Song> fetchSongDetailBatch(const std::vector<int64_t>& batch, std::string* errorOut);
  std::string buildCookieHeader();
  std::wstring cookieFilePath();

  void* session_ = nullptr;
  std::mutex cookieMutex_;
  bool cookieLoaded_ = false;
  std::string cookieCache_;
};

}  // namespace pm
