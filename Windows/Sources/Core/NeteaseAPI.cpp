#include "Core/NeteaseAPI.h"

#include <windows.h>
#include <shlobj.h>
#include <winhttp.h>

#include <algorithm>
#include <cmath>
#include <cstdio>
#include <fstream>
#include <future>
#include <sstream>
#include <unordered_map>

#include "Core/NeteaseCrypto.h"

namespace pm {

namespace {

std::string trim(std::string_view sv) {
  size_t b = 0;
  while (b < sv.size() && (sv[b] == ' ' || sv[b] == '\t' || sv[b] == '\r' || sv[b] == '\n')) ++b;
  size_t e = sv.size();
  while (e > b && (sv[e - 1] == ' ' || sv[e - 1] == '\t' || sv[e - 1] == '\r' || sv[e - 1] == '\n')) --e;
  return std::string(sv.substr(b, e - b));
}

std::string replaceHttpWithHttps(std::string url) {
  if (url.rfind("http://", 0) == 0) {
    url.replace(0, 7, "https://");
  }
  return url;
}

std::string formEncode(std::string_view s) {
  static constexpr char kHex[] = "0123456789ABCDEF";
  std::string out;
  out.reserve(s.size() * 3 / 2);
  for (unsigned char c : s) {
    bool unreserved = (c >= 'A' && c <= 'Z') || (c >= 'a' && c <= 'z') ||
                      (c >= '0' && c <= '9') || c == '-' || c == '.' || c == '_' || c == '~';
    if (unreserved) {
      out.push_back(static_cast<char>(c));
    } else {
      out.push_back('%');
      out.push_back(kHex[c >> 4]);
      out.push_back(kHex[c & 0x0F]);
    }
  }
  return out;
}

std::wstring utf8ToWide(std::string_view s) {
  if (s.empty()) return {};
  int len = MultiByteToWideChar(CP_UTF8, 0, s.data(), static_cast<int>(s.size()), nullptr, 0);
  std::wstring out(len, L'\0');
  MultiByteToWideChar(CP_UTF8, 0, s.data(), static_cast<int>(s.size()), out.data(), len);
  return out;
}

std::optional<Song> parseSong(const Json& j) {
  if (!j.isObject()) return std::nullopt;
  const auto* idNode = j.find("id");
  const auto* nameNode = j.find("name");
  if (!idNode || !nameNode) return std::nullopt;

  Song s;
  s.id = idNode->asInt();
  s.name = nameNode->asString();

  const auto* ar = j.find("ar");
  if (!ar || !ar->isArray()) ar = j.find("artists");
  if (ar && ar->isArray()) {
    for (const auto& item : ar->asArray()) {
      if (const auto* n = item.find("name"); n && !n->asString().empty()) {
        if (!s.artist.empty()) s.artist += " / ";
        s.artist += n->asString();
      }
    }
  }
  if (s.artist.empty()) s.artist = "未知歌手";

  const auto* al = j.find("al");
  if (!al || !al->isObject()) al = j.find("album");
  if (al && al->isObject()) {
    if (const auto* n = al->find("name")) s.album = n->asString();
    if (const auto* pic = al->find("picUrl")) s.coverURL = replaceHttpWithHttps(pic->asString());
  }

  if (const auto* dt = j.find("dt")) {
    s.durationMs = dt->asInt();
  } else if (const auto* dur = j.find("duration")) {
    s.durationMs = dur->asInt();
  }
  return s;
}

}  // namespace

NeteaseAPI& NeteaseAPI::shared() {
  static NeteaseAPI instance;
  return instance;
}

NeteaseAPI::NeteaseAPI() {
  session_ = WinHttpOpen(
      L"Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/124.0.0.0 Safari/537.36",
      WINHTTP_ACCESS_TYPE_AUTOMATIC_PROXY,
      WINHTTP_NO_PROXY_NAME,
      WINHTTP_NO_PROXY_BYPASS,
      0);
  if (session_) {
    WinHttpSetTimeouts(session_, 8000, 8000, 12000, 12000);
    DWORD http2 = WINHTTP_PROTOCOL_FLAG_HTTP2;
    WinHttpSetOption(session_, WINHTTP_OPTION_ENABLE_HTTP_PROTOCOL, &http2, sizeof(http2));
  }
}

NeteaseAPI::~NeteaseAPI() {
  if (session_) WinHttpCloseHandle(session_);
}

std::wstring NeteaseAPI::dataDirectory() {
  PWSTR path = nullptr;
  std::wstring dir;
  if (SUCCEEDED(SHGetKnownFolderPath(FOLDERID_LocalAppData, 0, nullptr, &path)) && path) {
    dir = std::wstring(path) + L"\\PureMusic";
    CoTaskMemFree(path);
  } else {
    dir = L".\\PureMusicData";
  }
  CreateDirectoryW(dir.c_str(), nullptr);
  return dir;
}

std::wstring NeteaseAPI::cookieFilePath() {
  return dataDirectory() + L"\\cookie";
}

std::string NeteaseAPI::rawCookie() {
  std::lock_guard<std::mutex> lock(cookieMutex_);
  if (cookieLoaded_) return cookieCache_;
  cookieLoaded_ = true;
  std::ifstream in(cookieFilePath(), std::ios::binary);
  if (in) {
    std::ostringstream ss;
    ss << in.rdbuf();
    cookieCache_ = trim(ss.str());
  }
  return cookieCache_;
}

void NeteaseAPI::setRawCookie(const std::string& cookie) {
  std::string trimmed = trim(cookie);
  {
    std::lock_guard<std::mutex> lock(cookieMutex_);
    cookieCache_ = trimmed;
    cookieLoaded_ = true;
  }
  std::wstring path = cookieFilePath();
  if (trimmed.empty()) {
    DeleteFileW(path.c_str());
    return;
  }
  std::ofstream out(path, std::ios::binary | std::ios::trunc);
  if (out) out << trimmed;
}

std::string NeteaseAPI::buildCookieHeader() {
  std::string saved = rawCookie();
  std::string header;
  if (!saved.empty()) {
    header = (saved.find("MUSIC_U=") != std::string::npos) ? saved : ("MUSIC_U=" + saved);
    header += "; ";
  }
  header += "os=pc; appver=3.1.17.204416; __remember_me=true";
  return header;
}

std::optional<Json> NeteaseAPI::weapiPost(const std::wstring& path, Json data, std::string* errorOut) {
  if (!session_) {
    if (errorOut) *errorOut = "WinHTTP 未初始化";
    return std::nullopt;
  }

  data.set("csrf_token", "");
  auto encrypted = NeteaseCrypto::weapi(data);
  std::string body = "params=" + formEncode(encrypted.params) + "&encSecKey=" + formEncode(encrypted.encSecKey);

  HINTERNET conn = WinHttpConnect(session_, L"music.163.com", INTERNET_DEFAULT_HTTPS_PORT, 0);
  if (!conn) {
    if (errorOut) *errorOut = "连接 music.163.com 失败";
    return std::nullopt;
  }

  HINTERNET req = WinHttpOpenRequest(
      conn,
      L"POST",
      path.c_str(),
      nullptr,
      WINHTTP_NO_REFERER,
      WINHTTP_DEFAULT_ACCEPT_TYPES,
      WINHTTP_FLAG_SECURE);
  if (!req) {
    WinHttpCloseHandle(conn);
    if (errorOut) *errorOut = "创建请求失败";
    return std::nullopt;
  }

  DWORD disableFlags = WINHTTP_DISABLE_COOKIES;
  WinHttpSetOption(req, WINHTTP_OPTION_DISABLE_FEATURE, &disableFlags, sizeof(disableFlags));

  std::wstring headers =
      L"Content-Type: application/x-www-form-urlencoded\r\n"
      L"Referer: https://music.163.com\r\n"
      L"Cookie: " + utf8ToWide(buildCookieHeader()) + L"\r\n";

  BOOL ok = WinHttpSendRequest(
      req,
      headers.c_str(),
      static_cast<DWORD>(headers.size()),
      body.data(),
      static_cast<DWORD>(body.size()),
      static_cast<DWORD>(body.size()),
      0);
  if (!ok || !WinHttpReceiveResponse(req, nullptr)) {
    DWORD err = GetLastError();
    WinHttpCloseHandle(req);
    WinHttpCloseHandle(conn);
    if (errorOut) *errorOut = "网络请求失败 (" + std::to_string(err) + ")";
    return std::nullopt;
  }

  DWORD statusCode = 0;
  DWORD statusSize = sizeof(statusCode);
  WinHttpQueryHeaders(
      req,
      WINHTTP_QUERY_STATUS_CODE | WINHTTP_QUERY_FLAG_NUMBER,
      WINHTTP_HEADER_NAME_BY_INDEX,
      &statusCode,
      &statusSize,
      WINHTTP_NO_HEADER_INDEX);

  std::string response;
  DWORD avail = 0;
  while (WinHttpQueryDataAvailable(req, &avail) && avail > 0) {
    size_t oldSize = response.size();
    response.resize(oldSize + avail);
    DWORD read = 0;
    if (!WinHttpReadData(req, response.data() + oldSize, avail, &read)) {
      response.resize(oldSize);
      break;
    }
    response.resize(oldSize + read);
  }

  WinHttpCloseHandle(req);
  WinHttpCloseHandle(conn);

  if (statusCode < 200 || statusCode >= 300) {
    if (errorOut) *errorOut = "HTTP " + std::to_string(statusCode);
    return std::nullopt;
  }

  auto parsed = Json::parse(response);
  if (!parsed || !parsed->isObject()) {
    if (errorOut) *errorOut = "响应 JSON 解析失败";
    return std::nullopt;
  }
  return parsed;
}

std::optional<UserProfile> NeteaseAPI::fetchAccount(std::string* errorOut) {
  auto json = weapiPost(L"/weapi/nuser/account/get", Json::object(), errorOut);
  if (!json) return std::nullopt;
  const auto* profile = json->find("profile");
  if (!profile || !profile->isObject()) return std::nullopt;
  const auto* uidNode = profile->find("userId");
  const auto* nameNode = profile->find("nickname");
  if (!uidNode || !nameNode) return std::nullopt;

  UserProfile u;
  u.uid = uidNode->asInt();
  u.nickname = nameNode->asString();
  if (const auto* av = profile->find("avatarUrl")) {
    u.avatarURL = replaceHttpWithHttps(av->asString());
  }
  return u;
}

std::vector<Song> NeteaseAPI::searchSongs(const std::string& keyword, int limit, std::string* errorOut) {
  Json data = Json::object();
  data.set("s", keyword);
  data.set("type", 1);
  data.set("limit", limit);
  data.set("offset", 0);
  data.set("total", true);

  auto json = weapiPost(L"/weapi/cloudsearch/get/web", std::move(data), errorOut);
  if (!json) return {};
  const auto* result = json->find("result");
  const auto* songsNode = result ? result->find("songs") : nullptr;
  if (!songsNode || !songsNode->isArray()) return {};

  std::vector<Song> out;
  out.reserve(songsNode->asArray().size());
  for (const auto& item : songsNode->asArray()) {
    if (auto s = parseSong(item)) out.push_back(std::move(*s));
  }
  return out;
}

std::vector<int64_t> NeteaseAPI::fetchLikedIds(int64_t uid, std::string* errorOut) {
  Json data = Json::object();
  data.set("uid", uid);
  auto json = weapiPost(L"/weapi/song/like/get", std::move(data), errorOut);
  if (!json) return {};
  const auto* idsNode = json->find("ids");
  if (!idsNode || !idsNode->isArray()) return {};

  std::vector<int64_t> out;
  out.reserve(idsNode->asArray().size());
  for (const auto& v : idsNode->asArray()) out.push_back(v.asInt());
  return out;
}

std::vector<Song> NeteaseAPI::fetchSongDetailBatch(const std::vector<int64_t>& batch, std::string* errorOut) {
  std::string cParam = "[";
  for (size_t i = 0; i < batch.size(); ++i) {
    if (i > 0) cParam.push_back(',');
    cParam += "{\"id\":" + std::to_string(batch[i]) + "}";
  }
  cParam.push_back(']');

  Json data = Json::object();
  data.set("c", std::move(cParam));
  auto json = weapiPost(L"/weapi/v3/song/detail", std::move(data), errorOut);
  if (!json) return {};
  const auto* songsNode = json->find("songs");
  if (!songsNode || !songsNode->isArray()) return {};

  std::vector<Song> out;
  out.reserve(songsNode->asArray().size());
  for (const auto& item : songsNode->asArray()) {
    if (auto s = parseSong(item)) out.push_back(std::move(*s));
  }
  return out;
}

std::vector<Song> NeteaseAPI::fetchSongDetails(const std::vector<int64_t>& ids, std::string* errorOut) {
  if (ids.empty()) return {};
  constexpr size_t kBatchSize = 200;
  if (ids.size() <= kBatchSize) {
    return fetchSongDetailBatch(ids, errorOut);
  }

  std::vector<std::future<std::vector<Song>>> futures;
  for (size_t i = 0; i < ids.size(); i += kBatchSize) {
    size_t end = std::min(i + kBatchSize, ids.size());
    std::vector<int64_t> batch(ids.begin() + static_cast<ptrdiff_t>(i),
                               ids.begin() + static_cast<ptrdiff_t>(end));
    futures.push_back(std::async(std::launch::async, [this, b = std::move(batch)] {
      return fetchSongDetailBatch(b, nullptr);
    }));
  }

  std::vector<Song> all;
  all.reserve(ids.size());
  for (auto& f : futures) {
    auto chunk = f.get();
    all.insert(all.end(), std::make_move_iterator(chunk.begin()), std::make_move_iterator(chunk.end()));
  }
  return all;
}

bool NeteaseAPI::likeSong(int64_t id, bool like) {
  Json data = Json::object();
  data.set("alg", "itembased");
  data.set("trackId", id);
  data.set("like", like);
  data.set("time", "3");
  auto json = weapiPost(L"/weapi/radio/like", std::move(data));
  return json && json->find("code") && json->find("code")->asInt() == 200;
}

std::optional<ResolvedSongURL> NeteaseAPI::fetchSongURL(int64_t id, std::string_view level) {
  Json v1Data = Json::object();
  v1Data.set("ids", "[" + std::to_string(id) + "]");
  v1Data.set("level", std::string(level));
  v1Data.set("encodeType", "flac");

  if (auto json = weapiPost(L"/weapi/song/enhance/player/url/v1", std::move(v1Data))) {
    if (const auto* arr = json->find("data"); arr && arr->isArray() && !arr->asArray().empty()) {
      const auto& first = arr->asArray()[0];
      if (const auto* u = first.find("url"); u && !u->asString().empty()) {
        ResolvedSongURL res;
        res.url = replaceHttpWithHttps(u->asString());
        if (const auto* lv = first.find("level"); lv && lv->isString()) {
          res.actualQuality = parseAudioQuality(lv->asString());
        }
        return res;
      }
    }
  }

  Json fbData = Json::object();
  fbData.set("ids", "[" + std::to_string(id) + "]");
  fbData.set("br", 320000);
  auto fallback = weapiPost(L"/weapi/song/enhance/player/url", std::move(fbData));
  if (!fallback) return std::nullopt;
  const auto* arr = fallback->find("data");
  if (!arr || !arr->isArray() || arr->asArray().empty()) return std::nullopt;
  const auto& first = arr->asArray()[0];
  const auto* u = first.find("url");
  if (!u || u->asString().empty()) return std::nullopt;

  int64_t br = first.find("br") ? first.find("br")->asInt() : 0;
  AudioQuality inferred = br >= 900000 ? AudioQuality::Lossless
                                       : (br >= 300000 ? AudioQuality::Exhigh
                                                       : (br >= 180000 ? AudioQuality::Higher
                                                                       : AudioQuality::Standard));
  return ResolvedSongURL{replaceHttpWithHttps(u->asString()), inferred};
}

std::vector<LyricLine> NeteaseAPI::fetchLyrics(int64_t songId) {
  Json data = Json::object();
  data.set("id", songId);
  data.set("lv", -1);
  data.set("tv", -1);
  auto json = weapiPost(L"/weapi/song/lyric", std::move(data));
  if (!json) return {};
  std::string rawLrc;
  std::string rawTrans;
  if (const auto* lrc = json->find("lrc"); lrc && lrc->find("lyric")) {
    rawLrc = lrc->find("lyric")->asString();
  }
  if (const auto* tlrc = json->find("tlyric"); tlrc && tlrc->find("lyric")) {
    rawTrans = tlrc->find("lyric")->asString();
  }
  return parseLRC(rawLrc, rawTrans);
}

std::vector<LyricLine> NeteaseAPI::parseLRC(const std::string& lrc, const std::string& translationLrc) {
  auto extractLines = [](const std::string& text) -> std::vector<std::pair<double, std::string>> {
    if (text.empty()) return {};
    std::vector<std::pair<double, std::string>> result;
    double offsetSec = 0.0;
    size_t pos = 0;

    while (pos <= text.size()) {
      size_t end = text.find('\n', pos);
      if (end == std::string::npos) end = text.size();
      std::string_view line(text.data() + pos, end - pos);
      if (!line.empty() && line.back() == '\r') line.remove_suffix(1);
      pos = end + 1;

      // Parse [offset:±ms]
      if (line.size() > 9 && (line.rfind("[offset:", 0) == 0 || line.rfind("[OFFSET:", 0) == 0)) {
        size_t close = line.find(']');
        if (close != std::string_view::npos) {
          std::string msStr = trim(line.substr(8, close - 8));
          offsetSec = std::strtod(msStr.c_str(), nullptr) / 1000.0;
        }
      }

      // Parse all [mm:ss(.xxx)] time tags on the line
      std::vector<double> times;
      std::string content;
      size_t i = 0;
      while (i < line.size()) {
        if (line[i] == '[') {
          size_t close = line.find(']', i + 1);
          if (close != std::string_view::npos) {
            std::string_view tag = line.substr(i + 1, close - i - 1);
            size_t colon = tag.find(':');
            if (colon >= 1 && colon <= 2 && colon + 3 <= tag.size()) {
              bool digitsOk = true;
              for (size_t k = 0; k < colon; ++k) digitsOk &= (tag[k] >= '0' && tag[k] <= '9');
              digitsOk &= (tag[colon + 1] >= '0' && tag[colon + 1] <= '9');
              digitsOk &= (tag[colon + 2] >= '0' && tag[colon + 2] <= '9');
              if (digitsOk) {
                int mins = std::atoi(std::string(tag.substr(0, colon)).c_str());
                int secs = (tag[colon + 1] - '0') * 10 + (tag[colon + 2] - '0');
                double frac = 0.0;
                if (colon + 3 < tag.size() && (tag[colon + 3] == '.' || tag[colon + 3] == ':')) {
                  std::string_view f = tag.substr(colon + 4);
                  if (!f.empty() && f.size() <= 3) {
                    int fv = std::atoi(std::string(f).c_str());
                    frac = static_cast<double>(fv) / std::pow(10.0, static_cast<double>(f.size()));
                  }
                }
                times.push_back(std::max(0.0, mins * 60.0 + secs + frac - offsetSec));
                i = close + 1;
                continue;
              }
            }
          }
        }
        content.push_back(line[i++]);
      }

      std::string cleaned = trim(content);
      if (times.empty() || cleaned.empty()) continue;
      for (double t : times) result.emplace_back(t, cleaned);
    }

    std::stable_sort(result.begin(), result.end(), [](const auto& a, const auto& b) {
      return a.first < b.first;
    });
    return result;
  };

  auto mainLines = extractLines(lrc);
  std::unordered_map<int, std::string> transByTime;
  for (const auto& [t, s] : extractLines(translationLrc)) {
    transByTime[static_cast<int>(std::llround(t * 10.0))] = s;
  }

  std::vector<LyricLine> out;
  out.reserve(mainLines.size());
  for (size_t i = 0; i < mainLines.size(); ++i) {
    int key = static_cast<int>(std::llround(mainLines[i].first * 10.0));
    std::string tr;
    if (auto it = transByTime.find(key); it != transByTime.end()) tr = it->second;
    else if (auto it2 = transByTime.find(key - 1); it2 != transByTime.end()) tr = it2->second;
    else if (auto it3 = transByTime.find(key + 1); it3 != transByTime.end()) tr = it3->second;
    out.push_back(LyricLine{static_cast<int>(i), mainLines[i].first, mainLines[i].second, std::move(tr)});
  }
  return out;
}

}  // namespace pm
