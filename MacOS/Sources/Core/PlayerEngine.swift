import AppKit
import AVFoundation
import Foundation
import MediaPlayer

@MainActor
final class PlayerEngine {
  static let shared = PlayerEngine()

  var user: UserProfile?
  var favoriteSongs: [Song] = []
  var searchResults: [Song] = []
  var likedIds: Set<Int> = []

  var queue: [Song] = []
  var currentIndex: Int = -1
  var currentSong: Song?
  var isPlaying: Bool = false
  var isLoadingSong: Bool = false
  var currentTime: Double = 0
  var duration: Double = 0
  var volume: Float = 0.8 {
    didSet {
      if volume > 0 { lastNonZeroVolume = volume }
      player.volume = volume
      UserDefaults.standard.set(volume, forKey: "puremusic.volume")
    }
  }
  var playMode: PlayMode = .sequence {
    didSet { UserDefaults.standard.set(playMode.rawValue, forKey: "puremusic.playMode") }
  }
  var quality: AudioQuality = .higher {
    didSet { UserDefaults.standard.set(quality.rawValue, forKey: "puremusic.quality") }
  }
  var actualQuality: AudioQuality? = nil
  var statusMessage: String = ""
  var lyrics: [LyricLine] = []
  var currentLyricIndex: Int = -1
  var isLoadingLyrics: Bool = false

  var onPlaybackChanged: (() -> Void)?
  var onLyricsChanged: (() -> Void)?
  var onLibraryChanged: (() -> Void)?
  var onQueueChanged: (() -> Void)?
  var onLyricChanged: (() -> Void)?
  var onLyricProgress: ((Double) -> Void)?

  var currentLyricText: String {
    if currentLyricIndex >= 0, currentLyricIndex < lyrics.count {
      let text = lyrics[currentLyricIndex].text.trimmingCharacters(in: .whitespacesAndNewlines)
      if !text.isEmpty { return text }
    }
    return currentSong.map { "\($0.name) - \($0.artist)" } ?? ""
  }

  var currentLyricSpan: Double {
    guard currentLyricIndex >= 0, currentLyricIndex < lyrics.count else { return 4.0 }
    let start = lyrics[currentLyricIndex].time
    let nextTime = (currentLyricIndex + 1 < lyrics.count)
      ? lyrics[currentLyricIndex + 1].time
      : max(duration, start + 4.0)
    return max(0.8, nextTime - start)
  }

  var currentLyricProgress: Double {
    guard currentLyricIndex >= 0, currentLyricIndex < lyrics.count else { return 0 }
    return min(max((currentTime - lyrics[currentLyricIndex].time) / currentLyricSpan, 0), 1)
  }

  private let player = AVPlayer()
  private var timeObserver: Any?
  private var endObserver: NSObjectProtocol?
  private var itemStatusObserver: NSKeyValueObservation?
  private var playTask: Task<Void, Never>?
  private var lyricTask: Task<Void, Never>?
  private var artworkTask: Task<Void, Never>?
  private var pauseReleaseTask: Task<Void, Never>?
  private var favoritesBatchTask: Task<Void, Never>?
  private var currentArtwork: (songId: Int, image: NSImage)?
  private let artworkSession: URLSession = {
    let cfg = URLSessionConfiguration.ephemeral
    cfg.urlCache = nil
    cfg.timeoutIntervalForRequest = 8
    return URLSession(configuration: cfg)
  }()
  private var pendingResumeTime: Double? = nil
  private var lastSavedSec: Int = -1
  private var consecutiveFailures: Int = 0
  private var hasRetriedExpiredURL: Bool = false
  private var lastNonZeroVolume: Float = 0.8

  private init() {
    let defaults = UserDefaults.standard
    if defaults.object(forKey: "puremusic.volume") != nil {
      self.volume = defaults.float(forKey: "puremusic.volume")
      if self.volume > 0 { self.lastNonZeroVolume = self.volume }
    }
    if let savedMode = defaults.string(forKey: "puremusic.playMode"),
       let parsedMode = PlayMode(rawValue: savedMode) {
      self.playMode = parsedMode
    }
    if let savedQuality = defaults.string(forKey: "puremusic.quality"),
       let parsedQuality = AudioQuality(rawValue: savedQuality) {
      self.quality = parsedQuality
    }
    player.volume = volume
    restoreSavedPlayback()
    setupRemoteCommands()
    setupTimeObserver()
  }

  func saveCurrentSong() {
    let defaults = UserDefaults.standard
    if let song = currentSong, let encoded = try? JSONEncoder().encode(song) {
      defaults.set(encoded, forKey: "puremusic.lastSong")
      defaults.set(currentTime, forKey: "puremusic.lastTime")
    }
  }

  func savePlaybackTime() {
    guard currentSong != nil else { return }
    UserDefaults.standard.set(currentTime, forKey: "puremusic.lastTime")
  }

  private func restoreSavedPlayback() {
    let defaults = UserDefaults.standard
    guard let data = defaults.data(forKey: "puremusic.lastSong"),
          let song = try? JSONDecoder().decode(Song.self, from: data) else {
      return
    }
    let savedTime = defaults.double(forKey: "puremusic.lastTime")
    currentSong = song
    duration = song.durationSec
    currentTime = savedTime.isFinite && savedTime > 0 ? min(savedTime, song.durationSec) : 0
    pendingResumeTime = currentTime > 0 ? currentTime : nil
    lyricTask = Task { [weak self] in
      guard let self else { return }
      let fetched = (try? await NeteaseAPI.shared.fetchLyrics(songId: song.id)) ?? []
      guard !Task.isCancelled else { return }
      self.lyrics = fetched
      self.syncLyricIndex(for: self.currentTime)
      self.onLyricsChanged?()
    }
  }

  func bootstrapAccount() {
    guard !NeteaseAPI.shared.rawCookie.isEmpty else { return }
    Task { await refreshAccountAndFavorites() }
  }

  func loginWithCookie(_ cookie: String) async -> Bool {
    NeteaseAPI.shared.rawCookie = cookie
    let ok = await refreshAccountAndFavorites()
    if !ok {
      statusMessage = "Cookie 无效或已过期"
      onPlaybackChanged?()
    }
    return ok
  }

  func logout() {
    favoritesBatchTask?.cancel()
    favoritesBatchTask = nil
    NeteaseAPI.shared.rawCookie = ""
    user = nil
    favoriteSongs = []
    likedIds = []
    statusMessage = "已退出登录"
    onLibraryChanged?()
    onPlaybackChanged?()
  }

  @discardableResult
  func refreshAccountAndFavorites() async -> Bool {
    favoritesBatchTask?.cancel()
    favoritesBatchTask = nil
    do {
      guard let profile = try await NeteaseAPI.shared.fetchAccount() else {
        user = nil
        onLibraryChanged?()
        return false
      }
      user = profile
      let ids = try await NeteaseAPI.shared.fetchLikedIds(uid: profile.uid)
      likedIds = Set(ids)
      let initialSongs = try await NeteaseAPI.shared.fetchSongDetails(ids: Array(ids.prefix(200)))
      favoriteSongs = initialSongs
      if queue.isEmpty && !initialSongs.isEmpty {
        queue = initialSongs
        if let currentId = currentSong?.id,
           let idx = queue.firstIndex(where: { $0.id == currentId }) {
          currentIndex = idx
        }
        onQueueChanged?()
      }
      statusMessage = ""
      onLibraryChanged?()
      onPlaybackChanged?()

      if ids.count > 200 {
        let restIds = Array(ids.dropFirst(200))
        favoritesBatchTask = Task { [weak self] in
          guard let rest = try? await NeteaseAPI.shared.fetchSongDetails(ids: restIds),
                !Task.isCancelled, !rest.isEmpty else { return }
          guard let self, self.user?.uid == profile.uid else { return }
          let existing = Set(self.favoriteSongs.map(\.id))
          let unique = rest.filter { !existing.contains($0.id) }
          if !unique.isEmpty {
            self.favoriteSongs.append(contentsOf: unique)
            self.onLibraryChanged?()
          }
        }
      }
      return true
    } catch {
      statusMessage = "账号加载失败: \(error.localizedDescription)"
      onPlaybackChanged?()
      return false
    }
  }

  func search(_ keyword: String) async {
    let trimmed = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return }
    do {
      let songs = try await NeteaseAPI.shared.searchSongs(keyword: trimmed)
      guard !Task.isCancelled else { return }
      searchResults = songs
      statusMessage = songs.isEmpty ? "没有找到相关歌曲" : ""
    } catch {
      guard !Task.isCancelled else { return }
      statusMessage = "搜索失败: \(error.localizedDescription)"
    }
  }

  func play(
    song: Song,
    in list: [Song]? = nil,
    startAt: Double? = nil,
    isAutoSkip: Bool = false,
    isRetry: Bool = false
  ) {
    cancelPauseRelease()
    if !isAutoSkip && !isRetry {
      consecutiveFailures = 0
    }
    var queueModified = false
    if let list, !list.isEmpty {
      queue = list
      queueModified = true
    } else if !queue.contains(where: { $0.id == song.id }) {
      queue.insert(song, at: 0)
      queueModified = true
    }
    if let idx = queue.firstIndex(where: { $0.id == song.id }) {
      currentIndex = idx
    }
    currentSong = song
    duration = song.durationSec
    currentTime = startAt ?? 0
    pendingResumeTime = nil
    lastSavedSec = -1
    isLoadingSong = true
    saveCurrentSong()
    statusMessage = ""
    hasRetriedExpiredURL = isRetry
    if !isRetry {
      lyrics = []
      currentLyricIndex = -1
      isLoadingLyrics = true
      onLyricsChanged?()
    }
    if queueModified {
      onQueueChanged?()
    }
    onPlaybackChanged?()

    if !isRetry {
      lyricTask?.cancel()
      lyricTask = Task { [weak self] in
        guard let self else { return }
        let fetched = (try? await NeteaseAPI.shared.fetchLyrics(songId: song.id)) ?? []
        guard !Task.isCancelled else { return }
        self.lyrics = fetched
        self.isLoadingLyrics = false
        self.syncLyricIndex(for: self.currentTime)
        self.onLyricsChanged?()
      }
    }

    playTask?.cancel()
    playTask = Task { [weak self] in
      guard let self else { return }
      do {
        guard let resolved = try await NeteaseAPI.shared.fetchSongURL(id: song.id, level: self.quality.rawValue) else {
          if !Task.isCancelled { self.handleUnavailableTrack(song) }
          return
        }
        guard !Task.isCancelled else { return }
        self.consecutiveFailures = 0
        self.actualQuality = resolved.actualQuality ?? self.quality

        let item = self.attachPlayerItem(url: resolved.url, song: song)
        player.replaceCurrentItem(with: item)
        player.volume = volume
        if let startAt, startAt > 1 {
          await player.seek(
            to: CMTime(seconds: startAt, preferredTimescale: 600),
            toleranceBefore: .zero,
            toleranceAfter: .zero
          )
        }
        player.play()
        isPlaying = true
        isLoadingSong = false
        updateNowPlaying()
        onPlaybackChanged?()
      } catch {
        if !Task.isCancelled {
          isLoadingSong = false
          isPlaying = false
          statusMessage = "播放失败: \(error.localizedDescription)"
          onPlaybackChanged?()
        }
      }
    }
  }

  func togglePlay() {
    if let song = currentSong, player.currentItem == nil {
      play(song: song, startAt: pendingResumeTime ?? currentTime)
      return
    }
    if currentSong == nil {
      if let first = queue.first ?? favoriteSongs.first {
        play(song: first, in: queue.isEmpty ? favoriteSongs : nil)
      }
      return
    }
    if isPlaying {
      player.pause()
      isPlaying = false
      savePlaybackTime()
      schedulePauseRelease()
    } else {
      cancelPauseRelease()
      player.play()
      isPlaying = true
    }
    updateNowPlaying()
    onPlaybackChanged?()
  }

  private func cancelPauseRelease() {
    pauseReleaseTask?.cancel()
    pauseReleaseTask = nil
  }

  private func schedulePauseRelease() {
    cancelPauseRelease()
    pauseReleaseTask = Task { [weak self] in
      try? await Task.sleep(nanoseconds: 60_000_000_000)
      guard !Task.isCancelled, let self else { return }
      guard !self.isPlaying, !self.isLoadingSong,
            self.player.timeControlStatus == .paused,
            self.player.currentItem != nil else { return }
      self.releaseCurrentPlayerItem()
    }
  }

  private func releaseCurrentPlayerItem() {
    pendingResumeTime = currentTime
    savePlaybackTime()
    if let endObserver {
      NotificationCenter.default.removeObserver(endObserver)
      self.endObserver = nil
    }
    itemStatusObserver?.invalidate()
    itemStatusObserver = nil
    player.replaceCurrentItem(with: nil)
  }

  func toggleMute() {
    if volume > 0 {
      lastNonZeroVolume = volume
      volume = 0
    } else {
      volume = lastNonZeroVolume > 0 ? lastNonZeroVolume : 0.8
    }
  }

  private var isCurrentSongInQueue: Bool {
    currentIndex >= 0 && currentIndex < queue.count && queue[currentIndex].id == currentSong?.id
  }

  func next(isAutoSkip: Bool = false) {
    guard !queue.isEmpty else { return }
    let nextIdx: Int
    switch playMode {
    case .shuffle:
      if queue.count > 1 {
        if isCurrentSongInQueue {
          let r = Int.random(in: 0..<(queue.count - 1))
          nextIdx = r >= currentIndex ? r + 1 : r
        } else {
          nextIdx = Int.random(in: 0..<queue.count)
        }
      } else {
        nextIdx = 0
      }
    case .sequence, .loopOne:
      nextIdx = (currentIndex + 1) % queue.count
    }
    play(song: queue[nextIdx], isAutoSkip: isAutoSkip)
  }

  private func handleUnavailableTrack(_ song: Song) {
    isLoadingSong = false
    isPlaying = false
    consecutiveFailures += 1
    let maxSkips = min(5, max(1, queue.count - 1))
    guard queue.count > 1, consecutiveFailures <= maxSkips else {
      statusMessage = "暂无可播放音源：\(song.name)（已停止自动跳过）"
      onPlaybackChanged?()
      return
    }
    statusMessage = "暂无可播放音源，已跳过：\(song.name)"
    onPlaybackChanged?()
    playTask = Task { [weak self] in
      try? await Task.sleep(nanoseconds: 300_000_000)
      guard !Task.isCancelled else { return }
      self?.next(isAutoSkip: true)
    }
  }

  func prev() {
    guard !queue.isEmpty else { return }
    let prevIdx: Int
    if isCurrentSongInQueue {
      prevIdx = currentIndex <= 0 ? queue.count - 1 : currentIndex - 1
    } else {
      prevIdx = (currentIndex >= 0 && currentIndex < queue.count) ? currentIndex : queue.count - 1
    }
    play(song: queue[prevIdx])
  }

  private func handleTrackEnded() {
    if playMode == .loopOne, currentSong != nil {
      cancelPauseRelease()
      seek(to: 0)
      player.play()
      isPlaying = true
      updateNowPlaying()
      onPlaybackChanged?()
      return
    }
    next()
  }

  func setQuality(_ newQuality: AudioQuality) {
    guard quality != newQuality else { return }
    quality = newQuality
    guard let song = currentSong else {
      onPlaybackChanged?()
      return
    }
    cancelPauseRelease()
    let resumeTime = currentTime
    let shouldPlay = isPlaying
    playTask?.cancel()
    isLoadingSong = true
    onPlaybackChanged?()
    playTask = Task { [weak self] in
      guard let self else { return }
      do {
        guard let resolved = try await NeteaseAPI.shared.fetchSongURL(id: song.id, level: newQuality.rawValue) else {
          if !Task.isCancelled {
            isLoadingSong = false
            statusMessage = "切换音质失败，当前歌曲暂不支持 \(newQuality.label)"
            onPlaybackChanged?()
          }
          return
        }
        guard !Task.isCancelled else { return }
        self.actualQuality = resolved.actualQuality ?? newQuality
        let item = self.attachPlayerItem(url: resolved.url, song: song)
        player.replaceCurrentItem(with: item)
        player.volume = volume
        if resumeTime > 1 {
          await player.seek(
            to: CMTime(seconds: resumeTime, preferredTimescale: 600),
            toleranceBefore: .zero,
            toleranceAfter: .zero
          )
        }
        if shouldPlay {
          player.play()
        } else {
          schedulePauseRelease()
        }
        isPlaying = shouldPlay
        isLoadingSong = false
        updateNowPlaying()
        onPlaybackChanged?()
      } catch {
        if !Task.isCancelled {
          isLoadingSong = false
          statusMessage = "切换音质失败: \(error.localizedDescription)"
          onPlaybackChanged?()
        }
      }
    }
  }

  func seek(to seconds: Double) {
    guard seconds.isFinite && seconds >= 0 else { return }
    let target = CMTime(seconds: seconds, preferredTimescale: 600)
    if player.currentItem != nil {
      player.seek(to: target, toleranceBefore: .zero, toleranceAfter: .zero)
      if !isPlaying { schedulePauseRelease() }
    } else {
      pendingResumeTime = seconds
    }
    currentTime = seconds
    syncLyricIndex(for: seconds)
    onLyricProgress?(currentLyricProgress)
    savePlaybackTime()
    updateNowPlaying()
  }

  func removeFromQueue(song: Song) {
    guard let idx = queue.firstIndex(where: { $0.id == song.id }) else { return }
    queue.remove(at: idx)
    if idx < currentIndex {
      currentIndex -= 1
    } else if idx == currentIndex {
      currentIndex = queue.isEmpty ? -1 : idx - 1
    }
    onQueueChanged?()
  }

  func clearQueue() {
    queue.removeAll()
    currentIndex = -1
    onQueueChanged?()
  }

  func toggleLike(_ song: Song) {
    guard user != nil else {
      statusMessage = "请先通过 Cookie 登录网易云账号"
      onPlaybackChanged?()
      return
    }
    let nextState = !likedIds.contains(song.id)
    var removedIndex: Int? = nil
    if nextState {
      likedIds.insert(song.id)
      if !favoriteSongs.contains(where: { $0.id == song.id }) {
        favoriteSongs.insert(song, at: 0)
      }
    } else {
      likedIds.remove(song.id)
      if let idx = favoriteSongs.firstIndex(where: { $0.id == song.id }) {
        removedIndex = idx
        favoriteSongs.remove(at: idx)
      }
    }
    onLibraryChanged?()

    Task {
      let ok = (try? await NeteaseAPI.shared.likeSong(id: song.id, like: nextState)) ?? false
      if !ok {
        if nextState {
          likedIds.remove(song.id)
          favoriteSongs.removeAll { $0.id == song.id }
        } else {
          likedIds.insert(song.id)
          if !favoriteSongs.contains(where: { $0.id == song.id }) {
            let insertAt = min(removedIndex ?? 0, favoriteSongs.count)
            favoriteSongs.insert(song, at: insertAt)
          }
        }
        onLibraryChanged?()
      }
    }
  }

  private func setupTimeObserver() {
    let interval = CMTime(seconds: 0.5, preferredTimescale: 600)
    timeObserver = player.addPeriodicTimeObserver(forInterval: interval, queue: .main) { [weak self] time in
      Task { @MainActor in
        guard let self else { return }
        let sec = time.seconds
        if sec.isFinite && sec >= 0 {
          self.currentTime = sec
          self.syncLyricIndex(for: sec)
          if self.isPlaying {
            self.onLyricProgress?(self.currentLyricProgress)
          }
          let bucket = Int(sec) / 3
          if bucket != self.lastSavedSec {
            self.lastSavedSec = bucket
            self.savePlaybackTime()
          }
        }
        if let dur = self.player.currentItem?.duration.seconds, dur.isFinite && dur > 0 {
          self.duration = dur
        }
      }
    }
  }

  private func syncLyricIndex(for time: Double) {
    let count = lyrics.count
    guard count > 0 else {
      if currentLyricIndex != -1 {
        currentLyricIndex = -1
        onLyricChanged?()
      }
      return
    }
    let threshold = time + 0.15
    var idx = -1
    if currentLyricIndex >= 0 && currentLyricIndex < count && lyrics[currentLyricIndex].time <= threshold {
      if currentLyricIndex + 1 == count || lyrics[currentLyricIndex + 1].time > threshold {
        return
      }
      if currentLyricIndex + 2 == count || lyrics[currentLyricIndex + 2].time > threshold {
        idx = currentLyricIndex + 1
      }
    }
    if idx == -1 {
      var lo = 0
      var hi = count - 1
      while lo <= hi {
        let mid = (lo + hi) >> 1
        if lyrics[mid].time <= threshold {
          idx = mid
          lo = mid + 1
        } else {
          hi = mid - 1
        }
      }
    }
    if idx != currentLyricIndex {
      currentLyricIndex = idx
      onLyricChanged?()
    }
  }

  private func setupRemoteCommands() {
    let center = MPRemoteCommandCenter.shared()
    center.playCommand.addTarget { [weak self] _ in
      Task { @MainActor in if self?.isPlaying == false { self?.togglePlay() } }
      return .success
    }
    center.pauseCommand.addTarget { [weak self] _ in
      Task { @MainActor in if self?.isPlaying == true { self?.togglePlay() } }
      return .success
    }
    center.togglePlayPauseCommand.addTarget { [weak self] _ in
      Task { @MainActor in self?.togglePlay() }
      return .success
    }
    center.nextTrackCommand.addTarget { [weak self] _ in
      Task { @MainActor in self?.next() }
      return .success
    }
    center.previousTrackCommand.addTarget { [weak self] _ in
      Task { @MainActor in self?.prev() }
      return .success
    }
  }

  private func attachPlayerItem(url: URL, song: Song) -> AVPlayerItem {
    if let endObserver {
      NotificationCenter.default.removeObserver(endObserver)
    }
    itemStatusObserver?.invalidate()
    let asset = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
    let item = AVPlayerItem(asset: asset)
    item.preferredForwardBufferDuration = 5.0
    endObserver = NotificationCenter.default.addObserver(
      forName: .AVPlayerItemDidPlayToEndTime,
      object: item,
      queue: .main
    ) { [weak self] _ in
      Task { @MainActor in self?.handleTrackEnded() }
    }
    itemStatusObserver = item.observe(\.status, options: [.new]) { [weak self] observed, _ in
      guard observed.status == .failed else { return }
      Task { @MainActor in
        guard let self, self.currentSong?.id == song.id else { return }
        if !self.hasRetriedExpiredURL {
          self.play(song: song, startAt: self.currentTime, isRetry: true)
        } else {
          self.handleUnavailableTrack(song)
        }
      }
    }
    return item
  }

  private func updateNowPlaying() {
    guard let song = currentSong else { return }
    var info: [String: Any] = [
      MPMediaItemPropertyTitle: song.name,
      MPMediaItemPropertyArtist: song.artist,
      MPMediaItemPropertyAlbumTitle: song.album,
      MPMediaItemPropertyPlaybackDuration: duration,
      MPNowPlayingInfoPropertyElapsedPlaybackTime: currentTime,
      MPNowPlayingInfoPropertyPlaybackRate: isPlaying ? 1.0 : 0.0
    ]
    if let art = currentArtwork, art.songId == song.id {
      info[MPMediaItemPropertyArtwork] = MPMediaItemArtwork(boundsSize: art.image.size) { _ in art.image }
    }
    MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    if let coverURL = song.coverThumbURL, currentArtwork?.songId != song.id {
      artworkTask?.cancel()
      let session = artworkSession
      artworkTask = Task { [weak self] in
        guard let (data, _) = try? await session.data(from: coverURL),
              !Task.isCancelled,
              let img = NSImage(data: data) else { return }
        guard let self, self.currentSong?.id == song.id else { return }
        self.currentArtwork = (song.id, img)
        var current = MPNowPlayingInfoCenter.default().nowPlayingInfo ?? info
        current[MPMediaItemPropertyArtwork] = MPMediaItemArtwork(boundsSize: img.size) { _ in img }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = current
      }
    }
  }

  func makePlaybackState() -> PlaybackState {
    PlaybackState(
      currentIndex: currentIndex,
      currentSong: currentSong,
      isPlaying: isPlaying,
      isLoadingSong: isLoadingSong,
      currentTime: currentTime,
      duration: duration,
      volume: volume,
      playMode: playMode.rawValue,
      quality: quality.rawValue,
      actualQuality: actualQuality?.rawValue,
      statusMessage: statusMessage,
      currentLyricIndex: currentLyricIndex,
      isLoadingLyrics: isLoadingLyrics
    )
  }

  func makeSnapshot() -> PlayerSnapshot {
    PlayerSnapshot(
      user: user,
      favoriteSongs: favoriteSongs,
      searchResults: searchResults,
      likedIds: Array(likedIds),
      queue: queue,
      lyrics: lyrics,
      playback: makePlaybackState()
    )
  }
}
