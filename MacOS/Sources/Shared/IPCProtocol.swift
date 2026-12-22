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
  case search(id: UInt64, keyword: String)
  case login(id: UInt64, cookie: String)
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
  case searchResults(id: UInt64, songs: [Song], statusMessage: String)
  case loginResult(id: UInt64, ok: Bool)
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

private func configureSocket(_ fd: Int32, nonBlocking: Bool) {
  var one: Int32 = 1
  Darwin.setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
  if nonBlocking {
    let flags = Darwin.fcntl(fd, F_GETFL, 0)
    if flags >= 0 {
      _ = Darwin.fcntl(fd, F_SETFL, flags | O_NONBLOCK)
    }
  }
}

private func writeAllBlocking(fd: Int32, data: Data) -> Bool {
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

private enum NonBlockingWriteResult {
  case complete
  case wouldBlock
  case failed
}

private func flushNonBlocking(fd: Int32, buffer: inout Data) -> NonBlockingWriteResult {
  guard fd >= 0 else { return .failed }
  var offset = 0
  let total = buffer.count
  var result: NonBlockingWriteResult = .complete
  buffer.withUnsafeBytes { rawBuf in
    guard let base = rawBuf.baseAddress else { return }
    while offset < total {
      let n = Darwin.write(fd, base.advanced(by: offset), total - offset)
      if n > 0 {
        offset += n
      } else if n < 0 && errno == EINTR {
        continue
      } else if n < 0 && (errno == EAGAIN || errno == EWOULDBLOCK) {
        result = .wouldBlock
        return
      } else {
        result = .failed
        return
      }
    }
  }
  if offset > 0 {
    if offset >= total {
      buffer.removeAll(keepingCapacity: total <= 65536)
    } else {
      buffer.removeFirst(offset)
    }
  }
  return result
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
  private let maxBufferBytes = 4 * 1024 * 1024
  private var listenFD: Int32 = -1
  private var acceptSource: DispatchSourceRead?
  private var clients: [Int32: DispatchSourceRead] = [:]
  private var writeSources: [Int32: DispatchSourceWrite] = [:]
  private var readBuffers: [Int32: Data] = [:]
  private var writeBuffers: [Int32: Data] = [:]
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
    configureSocket(fd, nonBlocking: true)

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
    src.setEventHandler { [weak self] in self?.acceptClients() }
    src.setCancelHandler { Darwin.close(fd) }
    src.resume()
    acceptSource = src
    return true
  }

  private func acceptClients() {
    while true {
      let newFD = Darwin.accept(listenFD, nil, nil)
      if newFD < 0 {
        if errno == EINTR { continue }
        return
      }
      configureSocket(newFD, nonBlocking: true)
      readBuffers[newFD] = Data()
      writeBuffers[newFD] = Data()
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
  }

  private func readFromClient(fd: Int32) {
    guard clients[fd] != nil else { return }
    var buf = readBuffers[fd] ?? Data()
    while true {
      let n = Darwin.read(fd, &readScratch, readScratch.count)
      if n > 0 {
        buf.append(readScratch, count: n)
        if buf.count > maxBufferBytes {
          closeClientLocked(fd: fd)
          notifyIfEmptyLocked()
          return
        }
      } else if n == 0 {
        closeClientLocked(fd: fd)
        notifyIfEmptyLocked()
        return
      } else {
        if errno == EINTR { continue }
        if errno == EAGAIN || errno == EWOULDBLOCK { break }
        closeClientLocked(fd: fd)
        notifyIfEmptyLocked()
        return
      }
    }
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
      for fd in fds {
        self.enqueueWriteLocked(fd: fd, payload: payload)
      }
      self.notifyIfEmptyLocked()
    }
  }

  private func enqueueWriteLocked(fd: Int32, payload: Data) {
    guard clients[fd] != nil else { return }
    var buf = writeBuffers[fd] ?? Data()
    if buf.count + payload.count > maxBufferBytes {
      closeClientLocked(fd: fd)
      return
    }
    buf.append(payload)
    writeBuffers[fd] = buf
    flushClientWriteLocked(fd: fd)
  }

  private func flushClientWriteLocked(fd: Int32) {
    guard clients[fd] != nil, var buf = writeBuffers[fd] else { return }
    if buf.isEmpty {
      cancelWriteSourceLocked(fd: fd)
      return
    }
    let res = flushNonBlocking(fd: fd, buffer: &buf)
    writeBuffers[fd] = buf
    switch res {
    case .complete:
      cancelWriteSourceLocked(fd: fd)
    case .wouldBlock:
      ensureWriteSourceLocked(fd: fd)
    case .failed:
      closeClientLocked(fd: fd)
    }
  }

  private func ensureWriteSourceLocked(fd: Int32) {
    guard writeSources[fd] == nil, clients[fd] != nil else { return }
    let src = DispatchSource.makeWriteSource(fileDescriptor: fd, queue: queue)
    src.setEventHandler { [weak self] in
      guard let self else { return }
      self.flushClientWriteLocked(fd: fd)
      self.notifyIfEmptyLocked()
    }
    writeSources[fd] = src
    src.resume()
  }

  private func cancelWriteSourceLocked(fd: Int32) {
    if let ws = writeSources.removeValue(forKey: fd) {
      ws.cancel()
    }
  }

  private func notifyIfEmptyLocked() {
    if clients.isEmpty {
      DispatchQueue.main.async { [weak self] in self?.onClientDisconnected?() }
    }
  }

  private func closeClientLocked(fd: Int32) {
    cancelWriteSourceLocked(fd: fd)
    readBuffers.removeValue(forKey: fd)
    writeBuffers.removeValue(forKey: fd)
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
  private let maxBufferBytes = 4 * 1024 * 1024
  private var sockFD: Int32 = -1
  private var readSource: DispatchSourceRead?
  private var writeSource: DispatchSourceWrite?
  private var readBuffer = Data()
  private var writeBuffer = Data()
  private var readScratch = [UInt8](repeating: 0, count: 16384)
  private let encoder = JSONEncoder()
  private let decoder = JSONDecoder()

  var onEvent: ((IPCEvent) -> Void)?
  var onDisconnected: (() -> Void)?

  static func sendOneShot(_ command: IPCCommand) -> Bool {
    let fd = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
    guard fd >= 0 else { return false }
    defer { Darwin.close(fd) }
    configureSocket(fd, nonBlocking: false)
    var timeout = timeval(tv_sec: 1, tv_usec: 0)
    Darwin.setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))

    guard var addr = makeSockAddr(IPCPath.socketPath) else { return false }
    let addrLen = socklen_t(MemoryLayout<sockaddr_un>.size)
    let res = withUnsafePointer(to: &addr) {
      $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
        Darwin.connect(fd, $0, addrLen)
      }
    }
    guard res == 0, var payload = try? JSONEncoder().encode(command) else { return false }
    payload.append(0x0A)
    return writeAllBlocking(fd: fd, data: payload)
  }

  func connect() -> Bool {
    let fd = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
    guard fd >= 0 else { return false }
    configureSocket(fd, nonBlocking: false)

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
    configureSocket(fd, nonBlocking: true)

    sockFD = fd
    let src = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
    src.setEventHandler { [weak self] in self?.readIncoming(fd: fd) }
    src.setCancelHandler { Darwin.close(fd) }
    src.resume()
    readSource = src
    return true
  }

  private func readIncoming(fd: Int32) {
    guard sockFD == fd else { return }
    while true {
      let n = Darwin.read(fd, &readScratch, readScratch.count)
      if n > 0 {
        readBuffer.append(readScratch, count: n)
        if readBuffer.count > maxBufferBytes {
          disconnectLocked()
          DispatchQueue.main.async { [weak self] in self?.onDisconnected?() }
          return
        }
      } else if n == 0 {
        disconnectLocked()
        DispatchQueue.main.async { [weak self] in self?.onDisconnected?() }
        return
      } else {
        if errno == EINTR { continue }
        if errno == EAGAIN || errno == EWOULDBLOCK { break }
        disconnectLocked()
        DispatchQueue.main.async { [weak self] in self?.onDisconnected?() }
        return
      }
    }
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
      if self.writeBuffer.count + payload.count > self.maxBufferBytes {
        self.disconnectLocked()
        DispatchQueue.main.async { [weak self] in self?.onDisconnected?() }
        return
      }
      self.writeBuffer.append(payload)
      self.flushWriteLocked()
    }
  }

  private func flushWriteLocked() {
    guard sockFD >= 0 else { return }
    if writeBuffer.isEmpty {
      writeSource?.cancel()
      writeSource = nil
      return
    }
    switch flushNonBlocking(fd: sockFD, buffer: &writeBuffer) {
    case .complete:
      writeSource?.cancel()
      writeSource = nil
    case .wouldBlock:
      if writeSource == nil {
        let src = DispatchSource.makeWriteSource(fileDescriptor: sockFD, queue: queue)
        src.setEventHandler { [weak self] in self?.flushWriteLocked() }
        writeSource = src
        src.resume()
      }
    case .failed:
      disconnectLocked()
      DispatchQueue.main.async { [weak self] in self?.onDisconnected?() }
    }
  }

  private func disconnectLocked() {
    writeSource?.cancel()
    writeSource = nil
    readBuffer.removeAll(keepingCapacity: false)
    writeBuffer.removeAll(keepingCapacity: false)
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
