import Combine
import Foundation

@MainActor
final class PlayerStore: ObservableObject {
  @Published var user: UserProfile?
  @Published var favoriteSongs: [Song] = []
  @Published var searchResults: [Song] = []
  @Published var likedIds: Set<Int> = []

  @Published var queue: [Song] = []
  @Published var currentIndex: Int = -1
  @Published var currentSong: Song?
  @Published var isPlaying: Bool = false
  @Published var isLoadingSong: Bool = false
  @Published var currentTime: Double = 0
  @Published var duration: Double = 0
  @Published var volume: Float = 0.8 {
    didSet {
      guard !isApplyingRemote else { return }
      if let local = localEngine {
        local.volume = volume
      } else {
        ipcClient?.send(.setVolume(volume: volume))
      }
    }
  }
  @Published var playMode: PlayMode = .sequence {
    didSet {
      guard !isApplyingRemote else { return }
      if let local = localEngine {
        local.playMode = playMode
      } else {
        ipcClient?.send(.setPlayMode(raw: playMode.rawValue))
      }
    }
  }
  @Published var quality: AudioQuality = .higher
  @Published var actualQuality: AudioQuality? = nil
  @Published var statusMessage: String = ""
  @Published var lyrics: [LyricLine] = []
  @Published var currentLyricIndex: Int = -1
  @Published var isLoadingLyrics: Bool = false

  private var localEngine: PlayerEngine?
  private var ipcClient: IPCSocketClient?
  private var cancellables: Set<AnyCancellable> = []
  private var isApplyingRemote: Bool = false
  private var pendingLoginContinuation: CheckedContinuation<Bool, Never>?
  private var pendingSearchContinuation: CheckedContinuation<Void, Never>?

  init(local engine: PlayerEngine) {
    self.localEngine = engine
    syncFromLocal(engine)
    engine.objectWillChange
      .receive(on: DispatchQueue.main)
      .sink { [weak self, weak engine] _ in
        guard let self, let engine else { return }
        DispatchQueue.main.async {
          self.syncFromLocal(engine)
        }
      }
      .store(in: &cancellables)
  }

  init(ipc client: IPCSocketClient) {
    self.ipcClient = client
  }

  private func syncFromLocal(_ e: PlayerEngine) {
    isApplyingRemote = true
    user = e.user
    favoriteSongs = e.favoriteSongs
    searchResults = e.searchResults
    likedIds = e.likedIds
    queue = e.queue
    currentIndex = e.currentIndex
    currentSong = e.currentSong
    isPlaying = e.isPlaying
    isLoadingSong = e.isLoadingSong
    currentTime = e.currentTime
    duration = e.duration
    volume = e.volume
    playMode = e.playMode
    quality = e.quality
    actualQuality = e.actualQuality
    statusMessage = e.statusMessage
    lyrics = e.lyrics
    currentLyricIndex = e.currentLyricIndex
    isLoadingLyrics = e.isLoadingLyrics
    isApplyingRemote = false
  }

  func applySnapshot(_ s: PlayerSnapshot) {
    isApplyingRemote = true
    user = s.user
    favoriteSongs = s.favoriteSongs
    searchResults = s.searchResults
    likedIds = Set(s.likedIds)
    queue = s.queue
    currentIndex = s.currentIndex
    currentSong = s.currentSong
    isPlaying = s.isPlaying
    isLoadingSong = s.isLoadingSong
    currentTime = s.currentTime
    duration = s.duration
    volume = s.volume
    playMode = PlayMode(rawValue: s.playMode) ?? .sequence
    quality = AudioQuality(rawValue: s.quality) ?? .higher
    actualQuality = s.actualQuality.flatMap { AudioQuality(rawValue: $0) }
    statusMessage = s.statusMessage
    lyrics = s.lyrics
    currentLyricIndex = s.currentLyricIndex
    isLoadingLyrics = s.isLoadingLyrics
    isApplyingRemote = false
  }

  func applyProgress(currentTime: Double, duration: Double, currentLyricIndex: Int) {
    self.currentTime = currentTime
    self.duration = duration
    self.currentLyricIndex = currentLyricIndex
  }

  func completeLogin(ok: Bool) {
    pendingLoginContinuation?.resume(returning: ok)
    pendingLoginContinuation = nil
  }

  func completeSearch() {
    pendingSearchContinuation?.resume()
    pendingSearchContinuation = nil
  }

  // MARK: - Actions

  func isLiked(_ songId: Int) -> Bool {
    likedIds.contains(songId)
  }

  func play(song: Song, in list: [Song]? = nil) {
    if let local = localEngine {
      local.play(song: song, in: list)
    } else {
      ipcClient?.send(.play(song: song, list: list))
    }
  }

  func togglePlay() {
    if let local = localEngine {
      local.togglePlay()
    } else {
      ipcClient?.send(.togglePlay)
    }
  }

  func next() {
    if let local = localEngine {
      local.next()
    } else {
      ipcClient?.send(.next)
    }
  }

  func prev() {
    if let local = localEngine {
      local.prev()
    } else {
      ipcClient?.send(.prev)
    }
  }

  func seek(to seconds: Double) {
    currentTime = seconds
    if let local = localEngine {
      local.seek(to: seconds)
    } else {
      ipcClient?.send(.seek(seconds: seconds))
    }
  }

  func toggleMute() {
    if let local = localEngine {
      local.toggleMute()
    } else {
      ipcClient?.send(.toggleMute)
    }
  }

  func setQuality(_ q: AudioQuality) {
    quality = q
    if let local = localEngine {
      local.setQuality(q)
    } else {
      ipcClient?.send(.setQuality(raw: q.rawValue))
    }
  }

  func toggleLike(_ song: Song) {
    if let local = localEngine {
      local.toggleLike(song)
    } else {
      if likedIds.contains(song.id) {
        likedIds.remove(song.id)
      } else {
        likedIds.insert(song.id)
      }
      ipcClient?.send(.toggleLike(song: song))
    }
  }

  func removeFromQueue(song: Song) {
    if let local = localEngine {
      local.removeFromQueue(song: song)
    } else {
      queue.removeAll { $0.id == song.id }
      ipcClient?.send(.removeFromQueue(songId: song.id))
    }
  }

  func clearQueue() {
    if let local = localEngine {
      local.queue.removeAll()
      local.currentIndex = -1
    } else {
      queue.removeAll()
      currentIndex = -1
      ipcClient?.send(.clearQueue)
    }
  }

  func clearStatus() {
    statusMessage = ""
    if let local = localEngine {
      local.statusMessage = ""
    } else {
      ipcClient?.send(.clearStatus)
    }
  }

  func search(_ keyword: String) async {
    if let local = localEngine {
      await local.search(keyword)
      return
    }
    await withCheckedContinuation { cont in
      pendingSearchContinuation?.resume()
      pendingSearchContinuation = cont
      ipcClient?.send(.search(keyword: keyword))
    }
  }

  func loginWithCookie(_ cookie: String) async -> Bool {
    if let local = localEngine {
      return await local.loginWithCookie(cookie)
    }
    return await withCheckedContinuation { cont in
      pendingLoginContinuation?.resume(returning: false)
      pendingLoginContinuation = cont
      ipcClient?.send(.login(cookie: cookie))
    }
  }

  func logout() {
    if let local = localEngine {
      local.logout()
    } else {
      ipcClient?.send(.logout)
    }
  }
}
