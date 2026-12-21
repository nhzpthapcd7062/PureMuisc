import Foundation
import os

final class NeteaseAPI: @unchecked Sendable {
  static let shared = NeteaseAPI()

  private let legacyCookieKey = "puremusic.music_u_cookie"
  private let session: URLSession
  private let cookieLock = OSAllocatedUnfairLock<String?>(initialState: nil)

  private static let formAllowed: CharacterSet = {
    var set = CharacterSet.alphanumerics
    set.insert(charactersIn: "-._~")
    return set
  }()
  private static let offsetRegex = try! NSRegularExpression(
    pattern: #"\[offset:\s*([+-]?\d+)\s*\]"#,
    options: .caseInsensitive
  )
  private static let timeTagRegex = try! NSRegularExpression(
    pattern: #"\[(\d{1,2}):(\d{2})(?:[\.:](\d{1,3}))?\]"#
  )

  private var cookieFileURL: URL {
    let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
      .appendingPathComponent("PureMusic", isDirectory: true)
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir.appendingPathComponent("cookie")
  }

  var rawCookie: String {
    get {
      if let cached = cookieLock.withLock({ $0 }) { return cached }
      let loaded: String
      if let saved = try? String(contentsOf: cookieFileURL, encoding: .utf8),
         !saved.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
        loaded = saved.trimmingCharacters(in: .whitespacesAndNewlines)
      } else if let legacy = UserDefaults.standard.string(forKey: legacyCookieKey), !legacy.isEmpty {
        writeCookieFile(legacy)
        loaded = legacy
      } else {
        loaded = ""
      }
      cookieLock.withLock { $0 = loaded }
      return loaded
    }
    set {
      let trimmed = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
      cookieLock.withLock { $0 = trimmed }
      writeCookieFile(trimmed)
      UserDefaults.standard.set(trimmed, forKey: legacyCookieKey)
    }
  }

  private init() {
    let config = URLSessionConfiguration.default
    config.timeoutIntervalForRequest = 12
    config.httpShouldSetCookies = false
    config.urlCache = nil
    self.session = URLSession(configuration: config)
  }

  func clearCache() {
    session.flush(completionHandler: {})
  }

  private func writeCookieFile(_ value: String) {
    let url = cookieFileURL
    if value.isEmpty {
      try? FileManager.default.removeItem(at: url)
      return
    }
    try? value.write(to: url, atomically: true, encoding: .utf8)
    try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
  }

  private func buildCookieHeader() -> String {
    var parts = ["os=pc", "appver=3.1.17.204416", "__remember_me=true"]
    let saved = rawCookie
    if !saved.isEmpty {
      parts.insert(saved.contains("MUSIC_U=") ? saved : "MUSIC_U=\(saved)", at: 0)
    }
    return parts.joined(separator: "; ")
  }

  private func formEncode(_ value: String) -> String {
    value.addingPercentEncoding(withAllowedCharacters: Self.formAllowed) ?? value
  }

  private func weapiPost(_ path: String, data: [String: Any]) async throws -> [String: Any] {
    guard let url = URL(string: "https://music.163.com\(path)") else {
      throw URLError(.badURL)
    }
    var payload = data
    payload["csrf_token"] = ""

    let encrypted = NeteaseCrypto.weapi(payload)
    let body = "params=\(formEncode(encrypted.params))&encSecKey=\(formEncode(encrypted.encSecKey))"

    var req = URLRequest(url: url)
    req.httpMethod = "POST"
    req.httpBody = Data(body.utf8)
    req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
    req.setValue("https://music.163.com", forHTTPHeaderField: "Referer")
    req.setValue(
      "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/124.0.0.0 Safari/537.36",
      forHTTPHeaderField: "User-Agent"
    )
    req.setValue(buildCookieHeader(), forHTTPHeaderField: "Cookie")

    let (resData, response) = try await session.data(for: req)
    if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
      throw NSError(
        domain: "NeteaseAPI",
        code: http.statusCode,
        userInfo: [NSLocalizedDescriptionKey: "HTTP \(http.statusCode)"]
      )
    }
    guard let json = try JSONSerialization.jsonObject(with: resData) as? [String: Any] else {
      throw URLError(.cannotParseResponse)
    }
    return json
  }

  private static func parseSong(_ dict: [String: Any]) -> Song? {
    guard let id = dict["id"] as? Int, let name = dict["name"] as? String else { return nil }
    let ar = (dict["ar"] as? [[String: Any]]) ?? (dict["artists"] as? [[String: Any]]) ?? []
    let artist = ar.compactMap { $0["name"] as? String }.joined(separator: " / ")
    let al = (dict["al"] as? [String: Any]) ?? (dict["album"] as? [String: Any]) ?? [:]
    let album = (al["name"] as? String) ?? ""
    let cover = ((al["picUrl"] as? String) ?? "").replacingOccurrences(of: "http://", with: "https://")
    let dt = (dict["dt"] as? Int) ?? (dict["duration"] as? Int) ?? 0
    return Song(id: id, name: name, artist: artist.isEmpty ? "未知歌手" : artist, album: album, coverURL: cover, durationMs: dt)
  }

  func fetchAccount() async throws -> UserProfile? {
    let json = try await weapiPost("/weapi/nuser/account/get", data: [:])
    guard let profile = json["profile"] as? [String: Any],
          let uid = profile["userId"] as? Int,
          let nickname = profile["nickname"] as? String else {
      return nil
    }
    let avatar = ((profile["avatarUrl"] as? String) ?? "").replacingOccurrences(of: "http://", with: "https://")
    return UserProfile(uid: uid, nickname: nickname, avatarURL: avatar)
  }

  func searchSongs(keyword: String, limit: Int = 30) async throws -> [Song] {
    let json = try await weapiPost("/weapi/cloudsearch/get/web", data: [
      "s": keyword,
      "type": 1,
      "limit": limit,
      "offset": 0,
      "total": true
    ])
    let songs = ((json["result"] as? [String: Any])?["songs"] as? [[String: Any]]) ?? []
    return songs.compactMap(Self.parseSong)
  }

  func fetchLikedIds(uid: Int) async throws -> [Int] {
    let json = try await weapiPost("/weapi/song/like/get", data: ["uid": uid])
    return (json["ids"] as? [Int]) ?? []
  }

  func fetchSongDetails(ids: [Int]) async throws -> [Song] {
    guard !ids.isEmpty else { return [] }
    let batchSize = 200
    let batches: [[Int]] = stride(from: 0, to: ids.count, by: batchSize).map {
      Array(ids[$0..<min($0 + batchSize, ids.count)])
    }
    if batches.count == 1 {
      return try await fetchSongDetailBatch(batches[0])
    }
    var ordered = [[Song]](repeating: [], count: batches.count)
    try await withThrowingTaskGroup(of: (Int, [Song]).self) { group in
      for (idx, batch) in batches.enumerated() {
        group.addTask { (idx, try await self.fetchSongDetailBatch(batch)) }
      }
      for try await (idx, songs) in group {
        ordered[idx] = songs
      }
    }
    return ordered.flatMap { $0 }
  }

  private func fetchSongDetailBatch(_ batch: [Int]) async throws -> [Song] {
    let cParam = "[" + batch.map { "{\"id\":\($0)}" }.joined(separator: ",") + "]"
    let json = try await weapiPost("/weapi/v3/song/detail", data: ["c": cParam])
    let songs = (json["songs"] as? [[String: Any]]) ?? []
    return songs.compactMap(Self.parseSong)
  }

  func likeSong(id: Int, like: Bool) async throws -> Bool {
    let json = try await weapiPost("/weapi/radio/like", data: [
      "alg": "itembased",
      "trackId": id,
      "like": like,
      "time": "3"
    ])
    return (json["code"] as? Int) == 200
  }

  func fetchSongURL(id: Int, level: String = "higher") async throws -> (url: URL, actualQuality: AudioQuality?)? {
    if let json = try? await weapiPost("/weapi/song/enhance/player/url/v1", data: [
      "ids": "[\(id)]",
      "level": level,
      "encodeType": "flac"
    ]),
       let first = (json["data"] as? [[String: Any]])?.first,
       let urlStr = first["url"] as? String, !urlStr.isEmpty,
       let url = URL(string: urlStr.replacingOccurrences(of: "http://", with: "https://")) {
      let returnedLevel = (first["level"] as? String).flatMap(AudioQuality.init(rawValue:))
      return (url, returnedLevel)
    }

    let fallback = try await weapiPost("/weapi/song/enhance/player/url", data: [
      "ids": "[\(id)]",
      "br": 320000
    ])
    guard let first = (fallback["data"] as? [[String: Any]])?.first,
          let urlStr = first["url"] as? String, !urlStr.isEmpty,
          let url = URL(string: urlStr.replacingOccurrences(of: "http://", with: "https://")) else {
      return nil
    }
    let br = (first["br"] as? Int) ?? 0
    let inferred: AudioQuality = br >= 900000 ? .lossless : (br >= 300000 ? .exhigh : (br >= 180000 ? .higher : .standard))
    return (url, inferred)
  }

  func fetchLyrics(songId: Int) async throws -> [LyricLine] {
    let json = try await weapiPost("/weapi/song/lyric", data: [
      "id": songId,
      "lv": -1,
      "tv": -1
    ])
    let rawLrc = ((json["lrc"] as? [String: Any])?["lyric"] as? String) ?? ""
    let rawTrans = ((json["tlyric"] as? [String: Any])?["lyric"] as? String) ?? ""
    return Self.parseLRC(rawLrc, translationLrc: rawTrans)
  }

  private static func parseLRC(_ lrc: String, translationLrc: String) -> [LyricLine] {
    func extractLines(_ text: String) -> [(Double, String)] {
      guard !text.isEmpty else { return [] }
      var result: [(Double, String)] = []
      var offsetSec = 0.0
      for rawLine in text.components(separatedBy: .newlines) {
        let ns = rawLine as NSString
        let fullRange = NSRange(location: 0, length: ns.length)
        if let om = offsetRegex.firstMatch(in: rawLine, range: fullRange),
           let ms = Double(ns.substring(with: om.range(at: 1))) {
          offsetSec = ms / 1000.0
        }
        let matches = timeTagRegex.matches(in: rawLine, range: fullRange)
        guard !matches.isEmpty else { continue }
        let content = timeTagRegex.stringByReplacingMatches(
          in: rawLine,
          range: fullRange,
          withTemplate: ""
        ).trimmingCharacters(in: .whitespaces)
        guard !content.isEmpty else { continue }
        for m in matches {
          let minVal = Double(ns.substring(with: m.range(at: 1))) ?? 0
          let secVal = Double(ns.substring(with: m.range(at: 2))) ?? 0
          var msVal = 0.0
          if m.range(at: 3).location != NSNotFound {
            let frac = ns.substring(with: m.range(at: 3))
            msVal = (Double(frac) ?? 0) / pow(10.0, Double(frac.count))
          }
          result.append((max(0, minVal * 60.0 + secVal + msVal - offsetSec), content))
        }
      }
      return result.sorted { $0.0 < $1.0 }
    }

    let mainLines = extractLines(lrc)
    var transByTime: [Int: String] = [:]
    for (t, s) in extractLines(translationLrc) {
      transByTime[Int((t * 10).rounded())] = s
    }
    return mainLines.enumerated().map { idx, pair in
      let key = Int((pair.0 * 10).rounded())
      let tr = transByTime[key] ?? transByTime[key - 1] ?? transByTime[key + 1] ?? ""
      return LyricLine(id: idx, time: pair.0, text: pair.1, translation: tr)
    }
  }
}
