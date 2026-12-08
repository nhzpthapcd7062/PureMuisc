import Foundation

struct Song: Identifiable, Codable, Equatable, Hashable {
  let id: Int
  let name: String
  let artist: String
  let album: String
  let coverURL: String
  let durationMs: Int

  var durationSec: Double {
    Double(durationMs) / 1000.0
  }

  var coverThumbURL: URL? {
    guard !coverURL.isEmpty else { return nil }
    let sep = coverURL.contains("?") ? "&" : "?"
    return URL(string: "\(coverURL)\(sep)param=120y120")
  }

  var coverLargeURL: URL? {
    guard !coverURL.isEmpty else { return nil }
    let sep = coverURL.contains("?") ? "&" : "?"
    return URL(string: "\(coverURL)\(sep)param=480y480")
  }
}

struct UserProfile: Codable, Equatable {
  let uid: Int
  let nickname: String
  let avatarURL: String
}

enum PlayMode: String, CaseIterable {
  case sequence = "顺序播放"
  case loopOne = "单曲循环"
  case shuffle = "随机播放"

  func next() -> PlayMode {
    switch self {
    case .sequence: return .shuffle
    case .shuffle: return .loopOne
    case .loopOne: return .sequence
    }
  }
}

enum AudioQuality: String, CaseIterable, Identifiable {
  case standard = "standard"
  case higher = "higher"
  case exhigh = "exhigh"
  case lossless = "lossless"

  var id: String { rawValue }

  var label: String {
    switch self {
    case .standard: return "标准"
    case .higher: return "较高"
    case .exhigh: return "极高"
    case .lossless: return "无损"
    }
  }
}

struct LyricLine: Identifiable, Codable, Equatable {
  let id: Int
  let time: Double
  let text: String
  let translation: String
}

func formatTime(_ seconds: Double) -> String {
  guard seconds.isFinite && seconds >= 0 else { return "00:00" }
  let total = Int(seconds)
  return String(format: "%02d:%02d", total / 60, total % 60)
}
