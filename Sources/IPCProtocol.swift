import Darwin
import Foundation
import os

struct PlaybackState: Codable {
  let currentIndex: Int
  let currentSong: Song?
  let isPlaying: Bool
  let isLoadingSong: Bool
  let currentTime: Double
  let duration: Double
  let volume: Float
  let playMode: String
  let quality: String
  let actualQuality: String?
  let statusMessage: String
  let currentLyricIndex: Int
  let isLoadingLyrics: Bool
}

struct PlayerSnapshot: Codable {
  let user: UserProfile?
  let favoriteSongs: [Song]
  let searchResults: [Song]
  let likedIds: [Int]
  let queue: [Song]
  let lyrics: [LyricLine]
  let playback: PlaybackState
}

enum PlaySource: String, Codable {
  case favorites
  case search
  case queue
}

enum IPCCommand: Codable {
  case showWindow
  case play(song: Song, source: PlaySource?)
  case togglePlay
  case next
  case prev
  case seek(seconds: Double)
  case setVolume(volume: Float)
  case toggleMute
  case setQuality(raw: String)
  case setPlayMode(raw: String)
  case toggleLike(song: Song)
  case removeFromQueue(songId: Int)
  case clearQueue
  case clearStatus
  case search(keyword: String)
  case login(cookie: String)
  case logout
  case quit
}

enum IPCEvent: Codable {
  case snapshot(PlayerSnapshot)
  case playback(PlaybackState)
  case progress(currentTime: Double, duration: Double, currentLyricIndex: Int)
  case lyrics(lines: [LyricLine], currentIndex: Int, isLoading: Bool)
  case library(user: UserProfile?, favoriteSongs: [Song], likedIds: [Int])
  case queue(songs: [Song], currentIndex: Int)
  case searchResults(songs: [Song], statusMessage: String)
  case loginResult(ok: Bool)
  case showWindow
  case shutdown
}

enum IPCPath {
  static let socketPath: String = {
    let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
      .appendingPathComponent("PureMusic", isDirectory: true)
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let path = dir.appendingPathComponent("ipc.sock").path
    return path.utf8.count < 96 ? path : "/tmp/puremusic-\(getuid()).sock"
  }()
}

private func makeSockAddr(_ path: String) -> sockaddr_un? {
  var addr = sockaddr_un()
  addr.sun_family = sa_family_t(AF_UNIX)
  let bytes = Array(path.utf8)
  let maxLen = MemoryLayout.size(ofValue: addr.sun_path) - 1
  guard bytes.count <= maxLen else { return nil }
  withUnsafeMutableBytes(of: &addr.sun_path) { buf in
    for i in 0..<bytes.count { buf[i] = bytes[i] }
    buf[bytes.count] = 0
  }
  return addr
}

private func writeAll(fd: Int32, data: Data) -> Bool {
  guard fd >= 0 else { return false }
  return data.withUnsafeBytes { rawBuf -> Bool in
    guard let base = rawBuf.baseAddress else { return false }
    var sent = 0
    while sent < data.count {
      let n = Darwin.write(fd, base.advanced(by: sent), data.count - sent)
      if n <= 0 {
        if errno == EINTR { continue }
        return false
      }
      sent += n
    }
    return true
  }
}

private func drainLines(from buffer: inout Data, handle: (Data) -> Void) {
  var start = buffer.startIndex
  while let nl = buffer[start...].firstIndex(of: 0x0A) {
    if nl > start {
      handle(buffer[start..<nl])
    }
    start = buffer.index(after: nl)
  }
  if start > buffer.startIndex {
    if start == buffer.endIndex {
      buffer.removeAll(keepingCapacity: buffer.count <= 65536)
    } else {
      buffer.removeSubrange(buffer.startIndex..<start)
    }
  }
}

final class IPCSocketServer {
  private let queue = DispatchQueue(label: "com.puremusic.ipc.server")
  private let clientCount = OSAllocatedUnfairLock<Int>(initialState: 0)
  private var listenFD: Int32 = -1
  private var acceptSource: DispatchSourceRead?
  private var clients: [Int32: DispatchSourceRead] = [:]
  private var readBuffers: [Int32: Data] = [:]
  private var readScratch = [UInt8](repeating: 0, count: 8192)
  private let encoder = JSONEncoder()
  private let decoder = JSONDecoder()

  var onClientConnected: ((Int32) -> Void)?
  var onClientDisconnected: (() -> Void)?
  var onCommand: ((IPCCommand) -> Void)?

  var hasConnectedClient: Bool {
    clientCount.withLock { $0 > 0 }
  }

  func start() -> Bool {
    let path = IPCPath.socketPath
    Darwin.unlink(path)

    let fd = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
    guard fd >= 0 else { return false }

    guard var addr = makeSockAddr(path) else {
      Darwin.close(fd)
      return false
    }
    let addrLen = socklen_t(MemoryLayout<sockaddr_un>.size)
    let bindRes = withUnsafePointer(to: &addr) {
      $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
        Darwin.bind(fd, $0, addrLen)
      }
    }
    guard bindRes == 0 else {
      Darwin.close(fd)
      return false
    }
    Darwin.chmod(path, 0o600)
    guard Darwin.listen(fd, 8) == 0 else {
      Darwin.close(fd)
      return false
    }

    listenFD = fd
    let src = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
    src.setEventHandler { [weak self] in self?.acceptClient() }
    src.setCancelHandler { Darwin.close(fd) }
    src.resume()
    acceptSource = src
    return true
  }

  private func acceptClient() {
    let newFD = Darwin.accept(listenFD, nil, nil)
    guard newFD >= 0 else { return }

    readBuffers[newFD] = Data()
    let src = DispatchSource.makeReadSource(fileDescriptor: newFD, queue: queue)
    src.setEventHandler { [weak self] in self?.readFromClient(fd: newFD) }
    src.setCancelHandler { Darwin.close(newFD) }
    clients[newFD] = src
    clientCount.withLock { $0 = clients.count }
    src.resume()

    DispatchQueue.main.async { [weak self] in
      self?.onClientConnected?(newFD)
    }
  }

  private func readFromClient(fd: Int32) {
    let n = Darwin.read(fd, &readScratch, readScratch.count)
    if n <= 0 {
      if n < 0 && errno == EINTR { return }
      closeClientLocked(fd: fd)
      if clients.isEmpty {
        DispatchQueue.main.async { [weak self] in self?.onClientDisconnected?() }
      }
      return
    }
    var buf = readBuffers[fd] ?? Data()
    buf.append(readScratch, count: n)
    drainLines(from: &buf) { line in
      guard let cmd = try? decoder.decode(IPCCommand.self, from: line) else { return }
      DispatchQueue.main.async { [weak self] in self?.onCommand?(cmd) }
    }
    readBuffers[fd] = buf
  }

  func send(_ event: IPCEvent, to targetFD: Int32? = nil) {
    guard targetFD != nil || hasConnectedClient else { return }
    queue.async { [weak self] in
      guard let self else { return }
      let fds: [Int32] = if let targetFD {
        self.clients[targetFD] != nil ? [targetFD] : []
      } else {
        Array(self.clients.keys)
      }
      guard !fds.isEmpty, var payload = try? self.encoder.encode(event) else { return }
      payload.append(0x0A)
      for fd in fds where !writeAll(fd: fd, data: payload) {
        self.closeClientLocked(fd: fd)
      }
      if self.clients.isEmpty {
        DispatchQueue.main.async { [weak self] in self?.onClientDisconnected?() }
      }
    }
  }

  private func closeClientLocked(fd: Int32) {
    readBuffers.removeValue(forKey: fd)
    if let src = clients.removeValue(forKey: fd) {
      clientCount.withLock { $0 = clients.count }
      src.cancel()
    }
  }

  func stop() {
    queue.sync {
      for fd in Array(clients.keys) { closeClientLocked(fd: fd) }
      if let src = acceptSource {
        acceptSource = nil
        listenFD = -1
        src.cancel()
      } else if listenFD >= 0 {
        Darwin.close(listenFD)
        listenFD = -1
      }
    }
    Darwin.unlink(IPCPath.socketPath)
  }
}

final class IPCSocketClient {
  private let queue = DispatchQueue(label: "com.puremusic.ipc.client")
  private var sockFD: Int32 = -1
  private var readSource: DispatchSourceRead?
  private var readBuffer = Data()
  private var readScratch = [UInt8](repeating: 0, count: 16384)
  private let encoder = JSONEncoder()
  private let decoder = JSONDecoder()

  var onEvent: ((IPCEvent) -> Void)?
  var onDisconnected: (() -> Void)?

  static func sendOneShot(_ command: IPCCommand) -> Bool {
    let fd = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
    guard fd >= 0 else { return false }
    defer { Darwin.close(fd) }

    guard var addr = makeSockAddr(IPCPath.socketPath) else { return false }
    let addrLen = socklen_t(MemoryLayout<sockaddr_un>.size)
    let res = withUnsafePointer(to: &addr) {
      $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
        Darwin.connect(fd, $0, addrLen)
      }
    }
    guard res == 0, var payload = try? JSONEncoder().encode(command) else { return false }
    payload.append(0x0A)
    return writeAll(fd: fd, data: payload)
  }

  func connect() -> Bool {
    let fd = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
    guard fd >= 0 else { return false }

    guard var addr = makeSockAddr(IPCPath.socketPath) else {
      Darwin.close(fd)
      return false
    }
    let addrLen = socklen_t(MemoryLayout<sockaddr_un>.size)
    let res = withUnsafePointer(to: &addr) {
      $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
        Darwin.connect(fd, $0, addrLen)
      }
    }
    guard res == 0 else {
      Darwin.close(fd)
      return false
    }

    sockFD = fd
    let src = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
    src.setEventHandler { [weak self] in self?.readIncoming(fd: fd) }
    src.setCancelHandler { Darwin.close(fd) }
    src.resume()
    readSource = src
    return true
  }

  private func readIncoming(fd: Int32) {
    let n = Darwin.read(fd, &readScratch, readScratch.count)
    if n <= 0 {
      if n < 0 && errno == EINTR { return }
      disconnectLocked()
      DispatchQueue.main.async { [weak self] in self?.onDisconnected?() }
      return
    }
    readBuffer.append(readScratch, count: n)
    drainLines(from: &readBuffer) { line in
      guard let evt = try? decoder.decode(IPCEvent.self, from: line) else { return }
      DispatchQueue.main.async { [weak self] in self?.onEvent?(evt) }
    }
  }

  func send(_ command: IPCCommand) {
    queue.async { [weak self] in
      guard let self, self.sockFD >= 0,
            var payload = try? self.encoder.encode(command) else { return }
      payload.append(0x0A)
      if !writeAll(fd: self.sockFD, data: payload) {
        self.disconnectLocked()
        DispatchQueue.main.async { [weak self] in self?.onDisconnected?() }
      }
    }
  }

  private func disconnectLocked() {
    if let src = readSource {
      readSource = nil
      sockFD = -1
      src.cancel()
    } else if sockFD >= 0 {
      Darwin.close(sockFD)
      sockFD = -1
    }
  }

  func disconnect() {
    queue.sync { disconnectLocked() }
  }
}
