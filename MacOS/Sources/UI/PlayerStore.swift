import Foundation

@MainActor
final class PlaybackClock: ObservableObject {
  @Published var currentTime: Double = 0
  @Published var duration: Double = 0
  @Published var currentLyricIndex: Int = -1
  @Published var draggingProgress: Double? = nil
  @Published var hoverProgress: Double? = nil
  @Published var isHoveringScrubber: Bool = false
}

@MainActor
final class PlayerStore: ObservableObject {
  let clock = PlaybackClock()

  @Published var user: UserProfile?
  @Published var favoriteSongs: [Song] = []
  @Published var searchResults: [Song] = []
  @Published var likedIds: Set<Int> = []

  @Published var queue: [Song] = []
  @Published var currentIndex: Int = -1
  @Published var currentSong: Song?
  @Published var isPlaying: Bool = false
  @Published var isLoadingSong: Bool = false
  @Published var volume: Float = 0.8 {
    didSet {
      guard !isApplyingRemote else { return }
      ipcClient.send(.setVolume(volume: volume))
    }
  }
  @Published var playMode: PlayMode = .sequence {
    didSet {
      guard !isApplyingRemote else { return }
      ipcClient.send(.setPlayMode(raw: playMode.rawValue))
    }
  }
  @Published var quality: AudioQuality = .higher
  @Published var actualQuality: AudioQuality? = nil
  @Published var statusMessage: String = ""
  @Published var lyrics: [LyricLine] = []
  @Published var isLoadingLyrics: Bool = false

  private let ipcClient: IPCSocketClient
  private var isApplyingRemote: Bool = false
  private var nextRequestId: UInt64 = 0
  private var pendingLogin: (id: UInt64, cont: CheckedContinuation<(isLatest: Bool, ok: Bool), Never>)?
  private var pendingSearch: (id: UInt64, cont: CheckedContinuation<Bool, Never>)?

  init(ipc client: IPCSocketClient) {
    self.ipcClient = client
  }

  func cancelPendingContinuations() {
    pendingLogin?.cont.resume(returning: (false, false))
    pendingLogin = nil
    pendingSearch?.cont.resume(returning: false)
    pendingSearch = nil
  }

  func savedCookieText() -> String {
    let url = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
      .appendingPathComponent("PureMusic", isDirectory: true)
      .appendingPathComponent("cookie")
    if let text = try? String(contentsOf: url, encoding: .utf8) {
      return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }
    return UserDefaults.standard.string(forKey: "puremusic.music_u_cookie") ?? ""
  }

  func applySnapshot(_ s: PlayerSnapshot) {
    user = s.user
    favoriteSongs = s.favoriteSongs
    searchResults = s.searchResults
    likedIds = Set(s.likedIds)
    queue = s.queue
    lyrics = s.lyrics
    applyPlayback(s.playback)
  }

  func applyPlayback(_ p: PlaybackState) {
    isApplyingRemote = true
    currentIndex = p.currentIndex
    currentSong = p.currentSong
    isPlaying = p.isPlaying
    isLoadingSong = p.isLoadingSong
    volume = p.volume
    playMode = PlayMode(rawValue: p.playMode) ?? .sequence
    quality = AudioQuality(rawValue: p.quality) ?? .higher
    actualQuality = p.actualQuality.flatMap(AudioQuality.init(rawValue:))
    statusMessage = p.statusMessage
    isLoadingLyrics = p.isLoadingLyrics
    isApplyingRemote = false

    clock.currentTime = p.currentTime
    clock.duration = p.duration
    if clock.currentLyricIndex != p.currentLyricIndex {
      clock.currentLyricIndex = p.currentLyricIndex
    }
  }

  func applyLyrics(lines: [LyricLine], currentIndex: Int, isLoading: Bool) {
    lyrics = lines
    isLoadingLyrics = isLoading
    if clock.currentLyricIndex != currentIndex {
      clock.currentLyricIndex = currentIndex
    }
  }

  func applyLibrary(user: UserProfile?, favoriteSongs: [Song], likedIds: [Int]) {
    self.user = user
    self.favoriteSongs = favoriteSongs
    self.likedIds = Set(likedIds)
  }

  func applyQueue(songs: [Song], currentIndex: Int) {
    self.queue = songs
    self.currentIndex = currentIndex
  }

  func applySearchResults(id: UInt64, songs: [Song], statusMessage: String) {
    if let pending = pendingSearch, pending.id != id { return }
    self.searchResults = songs
    self.statusMessage = statusMessage
    if let pending = pendingSearch, pending.id == id {
      pendingSearch = nil
      pending.cont.resume(returning: true)
    }
  }

  func applyProgress(currentTime: Double, duration: Double, currentLyricIndex: Int) {
    clock.currentTime = currentTime
    clock.duration = duration
    if clock.currentLyricIndex != currentLyricIndex {
      clock.currentLyricIndex = currentLyricIndex
    }
  }

  func completeLogin(id: UInt64, ok: Bool) {
    guard let pending = pendingLogin, pending.id == id else { return }
    pendingLogin = nil
    pending.cont.resume(returning: (true, ok))
  }

  // MARK: - Actions

  func isLiked(_ songId: Int) -> Bool {
    likedIds.contains(songId)
  }

  func play(song: Song, source: PlaySource? = nil) {
    ipcClient.send(.play(song: song, source: source))
  }

  func togglePlay() { ipcClient.send(.togglePlay) }
  func next() { ipcClient.send(.next) }
  func prev() { ipcClient.send(.prev) }

  func seek(to seconds: Double) {
    clock.currentTime = seconds
    ipcClient.send(.seek(seconds: seconds))
  }

  func toggleMute() { ipcClient.send(.toggleMute) }

  func setQuality(_ q: AudioQuality) {
    quality = q
    ipcClient.send(.setQuality(raw: q.rawValue))
  }

  func toggleLike(_ song: Song) {
    if likedIds.contains(song.id) {
      likedIds.remove(song.id)
    } else {
      likedIds.insert(song.id)
    }
    ipcClient.send(.toggleLike(song: song))
  }

  func removeFromQueue(song: Song) {
    if let idx = queue.firstIndex(where: { $0.id == song.id }) {
      queue.remove(at: idx)
      if idx < currentIndex {
        currentIndex -= 1
      } else if idx == currentIndex {
        currentIndex = queue.isEmpty ? -1 : idx - 1
      }
    }
    ipcClient.send(.removeFromQueue(songId: song.id))
  }

  func clearQueue() {
    queue.removeAll()
    currentIndex = -1
    ipcClient.send(.clearQueue)
  }

  func clearStatus() {
    statusMessage = ""
    ipcClient.send(.clearStatus)
  }

  @discardableResult
  func search(_ keyword: String) async -> Bool {
    nextRequestId &+= 1
    let id = nextRequestId
    return await withCheckedContinuation { cont in
      pendingSearch?.cont.resume(returning: false)
      pendingSearch = (id, cont)
      ipcClient.send(.search(id: id, keyword: keyword))
    }
  }

  func loginWithCookie(_ cookie: String) async -> (isLatest: Bool, ok: Bool) {
    nextRequestId &+= 1
    let id = nextRequestId
    return await withCheckedContinuation { cont in
      pendingLogin?.cont.resume(returning: (false, false))
      pendingLogin = (id, cont)
      ipcClient.send(.login(id: id, cookie: cookie))
    }
  }

  func logout() { ipcClient.send(.logout) }
}
