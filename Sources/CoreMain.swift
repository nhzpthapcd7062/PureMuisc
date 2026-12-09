import AppKit
import Darwin

@MainActor
final class CoreAppDelegate: NSObject, NSApplicationDelegate {
  private var statusItem: NSStatusItem!
  private var statusBarView: StatusBarPlayerView!
  private let ipcServer = IPCSocketServer()
  private var uiProcess: Process?

  func applicationDidFinishLaunching(_ notification: Notification) {
    NSApp.setActivationPolicy(.accessory)
    setupMenuBarIcon()

    let engine = PlayerEngine.shared
    engine.onStateChanged = { [weak self] in
      self?.updateStatusBar()
      self?.pushSnapshot()
    }
    engine.onLyricChanged = { [weak self] in
      self?.updateStatusBar()
      self?.ipcServer.send(.progress(
        currentTime: engine.currentTime,
        duration: engine.duration,
        currentLyricIndex: engine.currentLyricIndex
      ))
    }
    engine.onLyricProgress = { [weak self] progress in
      self?.statusBarView?.syncLyricProgress(progress, lineDuration: engine.currentLyricSpan)
      self?.ipcServer.send(.progress(
        currentTime: engine.currentTime,
        duration: engine.duration,
        currentLyricIndex: engine.currentLyricIndex
      ))
    }

    ipcServer.onClientConnected = { [weak self] fd in
      guard let self else { return }
      self.pushSnapshot(to: fd)
      self.activateUIProcess()
    }
    ipcServer.onCommand = { [weak self] cmd in
      self?.handleCommand(cmd)
    }
    _ = ipcServer.start()

    engine.bootstrapAccount()
    openUIProcess()
  }

  func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
    false
  }

  func applicationWillTerminate(_ notification: Notification) {
    PlayerEngine.shared.savePlaybackState()
    ipcServer.send(.shutdown)
    if let proc = uiProcess, proc.isRunning {
      proc.terminate()
    }
    ipcServer.stop()
  }

  private func pushSnapshot(to fd: Int32? = nil) {
    guard ipcServer.hasConnectedClient else { return }
    ipcServer.send(.snapshot(PlayerEngine.shared.makeSnapshot()), to: fd)
  }

  private func activateUIProcess() {
    if let pid = uiProcess?.processIdentifier, uiProcess?.isRunning == true {
      NSRunningApplication(processIdentifier: pid)?.activate(options: .activateAllWindows)
    }
  }

  private func openUIProcess() {
    if let proc = uiProcess, !proc.isRunning {
      uiProcess = nil
    }
    if let proc = uiProcess, proc.isRunning {
      if ipcServer.hasConnectedClient {
        ipcServer.send(.showWindow)
      }
      activateUIProcess()
      return
    }
    let uiURL = Bundle.main.bundleURL.appendingPathComponent("Contents/MacOS/PureMusicUI")
    let proc = Process()
    proc.executableURL = uiURL
    proc.terminationHandler = { [weak self] _ in
      Task { @MainActor in
        self?.uiProcess = nil
        NeteaseAPI.shared.clearCache()
        malloc_zone_pressure_relief(nil, 0)
      }
    }
    do {
      try proc.run()
      uiProcess = proc
    } catch {}
  }

  private func handleCommand(_ cmd: IPCCommand) {
    let engine = PlayerEngine.shared
    switch cmd {
    case .showWindow:
      openUIProcess()
    case .play(let song, let list):
      engine.play(song: song, in: list)
    case .togglePlay:
      engine.togglePlay()
    case .next:
      engine.next()
    case .prev:
      engine.prev()
    case .seek(let seconds):
      engine.seek(to: seconds)
      pushSnapshot()
    case .setVolume(let vol):
      engine.volume = vol
      pushSnapshot()
    case .toggleMute:
      engine.toggleMute()
      pushSnapshot()
    case .setQuality(let raw):
      if let q = AudioQuality(rawValue: raw) {
        engine.setQuality(q)
      }
    case .setPlayMode(let raw):
      if let m = PlayMode(rawValue: raw) {
        engine.playMode = m
        pushSnapshot()
      }
    case .toggleLike(let song):
      engine.toggleLike(song)
    case .removeFromQueue(let songId):
      if let target = engine.queue.first(where: { $0.id == songId }) {
        engine.removeFromQueue(song: target)
        pushSnapshot()
      }
    case .clearQueue:
      engine.queue.removeAll()
      engine.currentIndex = -1
      pushSnapshot()
    case .clearStatus:
      engine.statusMessage = ""
      pushSnapshot()
    case .search(let keyword):
      Task { [weak self] in
        await engine.search(keyword)
        self?.pushSnapshot()
        self?.ipcServer.send(.searchDone)
      }
    case .login(let cookie):
      Task { [weak self] in
        let ok = await engine.loginWithCookie(cookie)
        self?.pushSnapshot()
        self?.ipcServer.send(.loginResult(ok: ok))
      }
    case .logout:
      engine.logout()
    case .quit:
      NSApp.terminate(nil)
    }
  }

  // MARK: - Menu Bar Tray

  private func setupMenuBarIcon() {
    statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    let thickness = NSStatusBar.system.thickness
    let view = StatusBarPlayerView(frame: NSRect(x: 0, y: 0, width: 30, height: thickness))
    view.autoresizingMask = [.width, .height]
    view.onPrev = { PlayerEngine.shared.prev() }
    view.onTogglePlay = { PlayerEngine.shared.togglePlay() }
    view.onNext = { PlayerEngine.shared.next() }
    view.onOpenApp = { [weak self] in
      self?.openUIProcess()
    }
    view.onOpenMenu = { [weak self] anchor in
      self?.showTrayMenu(from: anchor)
    }
    view.onWidthChanged = { [weak self] width in
      guard let self else { return }
      self.statusItem.length = width
      let h = self.statusBarView.frame.height > 0 ? self.statusBarView.frame.height : NSStatusBar.system.thickness
      if abs(self.statusBarView.frame.width - width) > 0.5 {
        self.statusBarView.frame = NSRect(x: 0, y: 0, width: width, height: h)
      }
    }
    statusBarView = view
    statusItem.view = view
    updateStatusBar()
  }

  private func updateStatusBar() {
    let engine = PlayerEngine.shared
    statusBarView?.update(
      lyric: engine.currentLyricText,
      isPlaying: engine.isPlaying,
      lyricProgress: engine.currentLyricProgress,
      lineDuration: engine.currentLyricSpan
    )
  }

  private func showTrayMenu(from anchor: NSView) {
    let engine = PlayerEngine.shared
    let menu = NSMenu()

    let songTitle = engine.currentSong.map { "\($0.name) - \($0.artist)" } ?? "未播放"
    let infoItem = NSMenuItem(title: songTitle, action: nil, keyEquivalent: "")
    infoItem.isEnabled = false
    menu.addItem(infoItem)
    menu.addItem(.separator())

    let showItem = NSMenuItem(title: "显示主窗口", action: #selector(menuShowWindow), keyEquivalent: "")
    showItem.target = self
    menu.addItem(showItem)

    let quitItem = NSMenuItem(title: "退出 PureMusic", action: #selector(menuQuit), keyEquivalent: "q")
    quitItem.target = self
    menu.addItem(quitItem)

    menu.popUp(positioning: nil, at: NSPoint(x: 0, y: -6), in: anchor)
  }

  @objc private func menuShowWindow() { openUIProcess() }
  @objc private func menuQuit() { NSApp.terminate(nil) }
}

@main
struct PureMusicCoreLauncher {
  static func main() {
    signal(SIGPIPE, SIG_IGN)
    if IPCSocketClient.sendOneShot(.showWindow) {
      return
    }
    let app = NSApplication.shared
    let delegate = CoreAppDelegate()
    app.delegate = delegate
    app.run()
  }
}
