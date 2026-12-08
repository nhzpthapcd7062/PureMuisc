import AppKit
import Darwin
import SwiftUI

// MARK: - Core Daemon Process (Pure AppKit + AVFoundation + Menu Bar, Zero SwiftUI / Metal / NSWindow)

@MainActor
final class CoreAppDelegate: NSObject, NSApplicationDelegate {
  private var statusItem: NSStatusItem!
  private var statusBarView: StatusBarPlayerView!
  private var statusBarEventMonitor: Any?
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
      self?.pushSnapshot()
    }
    engine.onLyricProgress = { [weak self] progress in
      self?.statusBarView?.updateLyricProgress(progress, animated: true)
      self?.ipcServer.send(.progress(
        currentTime: engine.currentTime,
        duration: engine.duration,
        currentLyricIndex: engine.currentLyricIndex
      ))
    }

    ipcServer.onClientConnected = { [weak self] in
      self?.pushSnapshot()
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

  private func pushSnapshot() {
    guard ipcServer.hasConnectedClient else { return }
    ipcServer.send(.snapshot(PlayerEngine.shared.makeSnapshot()))
  }

  private func openUIProcess() {
    if ipcServer.hasConnectedClient {
      ipcServer.send(.showWindow)
      return
    }
    if let proc = uiProcess, proc.isRunning {
      return
    }
    guard let exeURL = Bundle.main.executableURL else { return }
    let proc = Process()
    proc.executableURL = exeURL
    proc.arguments = ["--ui"]
    proc.terminationHandler = { [weak self] _ in
      Task { @MainActor in
        self?.uiProcess = nil
        malloc_zone_pressure_relief(nil, 0)
      }
    }
    do {
      try proc.run()
      uiProcess = proc
    } catch {
      // Fallback: ignore if launch fails
    }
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
    let view = StatusBarPlayerView(frame: NSRect(x: 0, y: 0, width: 30, height: NSStatusBar.system.thickness))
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
      self?.statusItem.length = width
    }
    statusBarView = view

    if let button = statusItem.button {
      button.title = ""
      button.image = nil
      button.isBordered = false
      button.isEnabled = false
      button.appearsDisabled = false
      (button.cell as? NSButtonCell)?.highlightsBy = []
      (button.cell as? NSButtonCell)?.showsStateBy = []
      view.frame = button.bounds
      view.autoresizingMask = [.width, .height]
      button.addSubview(view)
    }
    installStatusBarEventMonitor()
    updateStatusBar()
  }

  private func installStatusBarEventMonitor() {
    if let monitor = statusBarEventMonitor {
      NSEvent.removeMonitor(monitor)
    }
    statusBarEventMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .leftMouseUp, .rightMouseDown]) { [weak self] event in
      guard let self,
            let statusWin = self.statusItem.button?.window,
            statusWin.isVisible else {
        return event
      }
      let screenPt = NSEvent.mouseLocation
      guard statusWin.frame.contains(screenPt) else {
        return event
      }
      let winPt = statusWin.convertPoint(fromScreen: screenPt)
      let localPt = self.statusBarView.convert(winPt, from: nil)
      guard self.statusBarView.bounds.contains(localPt) else {
        return event
      }
      if event.type == .leftMouseUp {
        return nil
      }
      let isRight = event.type == .rightMouseDown || event.modifierFlags.contains(.control)
      self.statusBarView.handleDirectClick(isRightClick: isRight, localPoint: localPt)
      return nil
    }
  }

  private func updateStatusBar() {
    let engine = PlayerEngine.shared
    statusBarView?.update(
      lyric: engine.currentLyricText,
      isPlaying: engine.isPlaying,
      lyricProgress: engine.currentLyricProgress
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

// MARK: - Ephemeral Foreground UI Process (--ui, exits 10s after window close so OS reclaims 100% SwiftUI/Metal RAM)

@MainActor
final class UIAppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
  private let ipcClient = IPCSocketClient()
  private var store: PlayerStore!
  private var mainWindow: NSWindow?
  private var exitTimer: DispatchWorkItem?
  private let backgroundExitDelay: TimeInterval = 10.0

  func applicationDidFinishLaunching(_ notification: Notification) {
    UserDefaults.standard.set(false, forKey: "NSAutoFillHeuristicControllerEnabled")
    UserDefaults.standard.set(false, forKey: "NSAutomaticTextCompletionEnabled")
    NSApp.setActivationPolicy(.regular)
    IconFontRegistry.registerBundledFonts()
    if let appIcon = Bundle.main.image(forResource: NSImage.Name("AppIcon")) {
      NSApp.applicationIconImage = appIcon
    }
    setupMainMenu(quitAction: #selector(quitEntireApp))

    store = PlayerStore(ipc: ipcClient)
    ipcClient.onEvent = { [weak self] event in
      self?.handleEvent(event)
    }
    ipcClient.onDisconnected = {
      NSApp.terminate(nil)
    }

    var connected = false
    for _ in 0..<15 {
      if ipcClient.connect() {
        connected = true
        break
      }
      usleep(50_000)
    }
    guard connected else {
      NSApp.terminate(nil)
      return
    }
    showMainWindow()
  }

  func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
    if !flag {
      showMainWindow()
    }
    return true
  }

  func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
    false
  }

  @objc private func quitEntireApp() {
    ipcClient.send(.quit)
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) {
      NSApp.terminate(nil)
    }
  }

  private func handleEvent(_ event: IPCEvent) {
    switch event {
    case .snapshot(let snap):
      store.applySnapshot(snap)
    case .progress(let t, let d, let lyricIdx):
      store.applyProgress(currentTime: t, duration: d, currentLyricIndex: lyricIdx)
    case .loginResult(let ok):
      store.completeLogin(ok: ok)
    case .searchDone:
      store.completeSearch()
    case .showWindow:
      showMainWindow()
    case .shutdown:
      NSApp.terminate(nil)
    }
  }

  private func showMainWindow() {
    cancelExitTimer()
    if NSApp.activationPolicy() != .regular {
      NSApp.setActivationPolicy(.regular)
    }

    if let win = mainWindow {
      if win.isMiniaturized { win.deminiaturize(nil) }
      win.makeKeyAndOrderFront(nil)
      NSApp.activate(ignoringOtherApps: true)
      return
    }

    let hosting = NSHostingController(rootView: ContentView(engine: store, ui: ContentUIState()))
    let win = PureMusicWindow(
      contentRect: NSRect(x: 0, y: 0, width: 960, height: 640),
      styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
      backing: .buffered,
      defer: false
    )
    win.title = ""
    win.titleVisibility = .hidden
    win.titlebarAppearsTransparent = true
    win.isMovableByWindowBackground = false
    win.center()
    win.isReleasedWhenClosed = false
    win.delegate = self
    win.contentViewController = hosting
    win.makeKeyAndOrderFront(nil)
    NSApp.activate(ignoringOtherApps: true)
    mainWindow = win
  }

  private func scheduleProcessExit() {
    cancelExitTimer()
    let task = DispatchWorkItem { [weak self] in
      Task { @MainActor in
        self?.ipcClient.disconnect()
        NSApp.terminate(nil)
      }
    }
    exitTimer = task
    DispatchQueue.main.asyncAfter(deadline: .now() + backgroundExitDelay, execute: task)
  }

  private func cancelExitTimer() {
    exitTimer?.cancel()
    exitTimer = nil
  }

  func windowShouldClose(_ sender: NSWindow) -> Bool {
    sender.orderOut(nil)
    NSApp.setActivationPolicy(.accessory)
    scheduleProcessExit()
    return false
  }

  func windowDidMiniaturize(_ notification: Notification) {
    scheduleProcessExit()
  }

  func windowDidDeminiaturize(_ notification: Notification) {
    cancelExitTimer()
  }

  func windowDidBecomeKey(_ notification: Notification) {
    cancelExitTimer()
  }
}

// MARK: - Single-Process Fallback (--single)

@MainActor
final class SingleProcessAppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
  private var statusItem: NSStatusItem!
  private var statusBarView: StatusBarPlayerView!
  private var statusBarEventMonitor: Any?
  private var mainWindow: NSWindow?
  private var destroyTimer: DispatchWorkItem?
  private let backgroundDestroyDelay: TimeInterval = 10.0

  func applicationDidFinishLaunching(_ notification: Notification) {
    UserDefaults.standard.set(false, forKey: "NSAutoFillHeuristicControllerEnabled")
    UserDefaults.standard.set(false, forKey: "NSAutomaticTextCompletionEnabled")
    NSApp.setActivationPolicy(.regular)
    IconFontRegistry.registerBundledFonts()
    if let appIcon = Bundle.main.image(forResource: NSImage.Name("AppIcon")) {
      NSApp.applicationIconImage = appIcon
    }
    setupMainMenu(quitAction: #selector(NSApplication.terminate(_:)))
    setupMenuBarIcon()

    let engine = PlayerEngine.shared
    engine.onStateChanged = { [weak self] in self?.updateStatusBar() }
    engine.onLyricChanged = { [weak self] in self?.updateStatusBar() }
    engine.onLyricProgress = { [weak self] p in self?.statusBarView?.updateLyricProgress(p, animated: true) }
    engine.bootstrapAccount()
    showMainWindow()
  }

  func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
    if !flag { showMainWindow() }
    return true
  }

  func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
  func applicationWillTerminate(_ notification: Notification) { PlayerEngine.shared.savePlaybackState() }

  private func setupMenuBarIcon() {
    statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    let view = StatusBarPlayerView(frame: NSRect(x: 0, y: 0, width: 30, height: NSStatusBar.system.thickness))
    view.onPrev = { PlayerEngine.shared.prev() }
    view.onTogglePlay = { PlayerEngine.shared.togglePlay() }
    view.onNext = { PlayerEngine.shared.next() }
    view.onOpenApp = { [weak self] in self?.showMainWindow() }
    view.onOpenMenu = { [weak self] anchor in self?.showTrayMenu(from: anchor) }
    view.onWidthChanged = { [weak self] width in self?.statusItem.length = width }
    statusBarView = view

    if let button = statusItem.button {
      button.title = ""
      button.image = nil
      button.isBordered = false
      button.isEnabled = false
      button.appearsDisabled = false
      (button.cell as? NSButtonCell)?.highlightsBy = []
      (button.cell as? NSButtonCell)?.showsStateBy = []
      view.frame = button.bounds
      view.autoresizingMask = [.width, .height]
      button.addSubview(view)
    }
    statusBarEventMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .leftMouseUp, .rightMouseDown]) { [weak self] event in
      guard let self, let statusWin = self.statusItem.button?.window, statusWin.isVisible else { return event }
      let screenPt = NSEvent.mouseLocation
      guard statusWin.frame.contains(screenPt) else { return event }
      let localPt = self.statusBarView.convert(statusWin.convertPoint(fromScreen: screenPt), from: nil)
      guard self.statusBarView.bounds.contains(localPt) else { return event }
      if event.type == .leftMouseUp { return nil }
      self.statusBarView.handleDirectClick(isRightClick: event.type == .rightMouseDown || event.modifierFlags.contains(.control), localPoint: localPt)
      return nil
    }
    updateStatusBar()
  }

  private func updateStatusBar() {
    let e = PlayerEngine.shared
    statusBarView?.update(lyric: e.currentLyricText, isPlaying: e.isPlaying, lyricProgress: e.currentLyricProgress)
  }

  private func showTrayMenu(from anchor: NSView) {
    let e = PlayerEngine.shared
    let menu = NSMenu()
    let infoItem = NSMenuItem(title: e.currentSong.map { "\($0.name) - \($0.artist)" } ?? "未播放", action: nil, keyEquivalent: "")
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

  @objc private func menuShowWindow() { showMainWindow() }
  @objc private func menuQuit() { NSApp.terminate(nil) }

  private func showMainWindow() {
    destroyTimer?.cancel()
    destroyTimer = nil
    if NSApp.activationPolicy() != .regular { NSApp.setActivationPolicy(.regular) }
    if let win = mainWindow {
      if win.isMiniaturized { win.deminiaturize(nil) }
      win.makeKeyAndOrderFront(nil)
      NSApp.activate(ignoringOtherApps: true)
      return
    }
    let hosting = NSHostingController(rootView: ContentView(engine: PlayerStore(local: PlayerEngine.shared), ui: ContentUIState()))
    let win = PureMusicWindow(
      contentRect: NSRect(x: 0, y: 0, width: 960, height: 640),
      styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
      backing: .buffered,
      defer: false
    )
    win.title = ""
    win.titleVisibility = .hidden
    win.titlebarAppearsTransparent = true
    win.isMovableByWindowBackground = false
    win.center()
    win.isReleasedWhenClosed = false
    win.delegate = self
    win.contentViewController = hosting
    win.makeKeyAndOrderFront(nil)
    NSApp.activate(ignoringOtherApps: true)
    mainWindow = win
  }

  func windowShouldClose(_ sender: NSWindow) -> Bool {
    sender.orderOut(nil)
    NSApp.setActivationPolicy(.accessory)
    destroyTimer?.cancel()
    let task = DispatchWorkItem { [weak self] in
      Task { @MainActor in
        guard let self, let win = self.mainWindow else { return }
        win.delegate = nil
        win.contentViewController = nil
        win.close()
        self.mainWindow = nil
        URLCache.shared.removeAllCachedResponses()
        URLSession.shared.flush(completionHandler: {})
        NeteaseAPI.shared.clearCache()
        ImageCache.shared.clear()
        malloc_zone_pressure_relief(nil, 0)
      }
    }
    destroyTimer = task
    DispatchQueue.main.asyncAfter(deadline: .now() + backgroundDestroyDelay, execute: task)
    return false
  }
}

// MARK: - Shared Menu & Titlebar Helpers

@MainActor
private func setupMainMenu(quitAction: Selector) {
  let mainMenu = NSMenu()

  let appMenuItem = NSMenuItem()
  mainMenu.addItem(appMenuItem)
  let appMenu = NSMenu()
  appMenu.addItem(withTitle: "退出 PureMusic", action: quitAction, keyEquivalent: "q")
  appMenuItem.submenu = appMenu

  let editMenuItem = NSMenuItem()
  mainMenu.addItem(editMenuItem)
  let editMenu = NSMenu(title: "编辑")
  editMenu.addItem(withTitle: "撤销", action: Selector(("undo:")), keyEquivalent: "z")
  editMenu.addItem(withTitle: "剪切", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
  editMenu.addItem(withTitle: "拷贝", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
  editMenu.addItem(withTitle: "粘贴", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
  editMenu.addItem(withTitle: "全选", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
  editMenuItem.submenu = editMenu

  let windowMenuItem = NSMenuItem()
  mainMenu.addItem(windowMenuItem)
  let windowMenu = NSMenu(title: "窗口")
  windowMenu.addItem(withTitle: "关闭窗口", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
  windowMenu.addItem(withTitle: "最小化", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
  windowMenuItem.submenu = windowMenu

  NSApp.mainMenu = mainMenu
}

final class TitlebarActionNSView: NSView {
  var onClick: (() -> Void)?
  var isActionEnabled: Bool = true

  override var mouseDownCanMoveWindow: Bool { false }
  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

  func performAction() {
    onClick?()
  }
}

struct TitlebarActionOverlay: NSViewRepresentable {
  var isEnabled: Bool = true
  let action: () -> Void

  func makeNSView(context: Context) -> TitlebarActionNSView {
    let v = TitlebarActionNSView()
    v.isActionEnabled = isEnabled
    v.onClick = action
    return v
  }

  func updateNSView(_ nsView: TitlebarActionNSView, context: Context) {
    nsView.isActionEnabled = isEnabled
    nsView.onClick = action
  }
}

final class PureMusicWindow: NSWindow {
  override func sendEvent(_ event: NSEvent) {
    if event.type == .leftMouseDown, let content = contentView {
      let winPt = event.locationInWindow
      if let target = findTitlebarAction(in: content, windowPoint: winPt) {
        target.performAction()
        return
      }
      if event.clickCount == 2,
         winPt.y >= frame.height - 32,
         winPt.x >= 76,
         !isTextInput(at: winPt, in: content) {
        performZoom(nil)
        return
      }
    }
    super.sendEvent(event)
  }

  private func isTextInput(at windowPoint: NSPoint, in content: NSView) -> Bool {
    guard let hit = content.hitTest(windowPoint) else { return false }
    var cur: NSView? = hit
    while let v = cur {
      if v is NSTextField || v is NSTextView {
        return true
      }
      cur = v.superview
    }
    return false
  }

  private func findTitlebarAction(in view: NSView, windowPoint: NSPoint) -> TitlebarActionNSView? {
    guard !view.isHidden, view.alphaValue > 0.01 else { return nil }
    for sub in view.subviews.reversed() {
      if let found = findTitlebarAction(in: sub, windowPoint: windowPoint) {
        return found
      }
    }
    if let actionView = view as? TitlebarActionNSView, actionView.isActionEnabled {
      let localPt = actionView.convert(windowPoint, from: nil)
      if actionView.bounds.contains(localPt) {
        return actionView
      }
    }
    return nil
  }
}

@main
struct PureMusicLauncher {
  static func main() {
    signal(SIGPIPE, SIG_IGN)
    let args = CommandLine.arguments
    let app = NSApplication.shared

    if args.contains("--ui") {
      let delegate = UIAppDelegate()
      app.delegate = delegate
      app.run()
      return
    }

    if args.contains("--single") {
      let delegate = SingleProcessAppDelegate()
      app.delegate = delegate
      app.run()
      return
    }

    // 已有后台内核运行时，直接发指令唤起前台 UI 并退出重复实例
    if IPCSocketClient.sendOneShot(.showWindow) {
      return
    }

    let delegate = CoreAppDelegate()
    app.delegate = delegate
    app.run()
  }
}
