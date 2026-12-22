import AppKit
import Darwin
import SwiftUI

@MainActor
final class UIAppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
  private let ipcClient = IPCSocketClient()
  private var store: PlayerStore!
  private let uiState = ContentUIState()
  private var mainWindow: NSWindow?
  private var exitTimer: DispatchWorkItem?
  private let backgroundExitDelay: TimeInterval = 10.0

  func applicationDidFinishLaunching(_ notification: Notification) {
    UserDefaults.standard.set(false, forKey: "NSAutoFillHeuristicControllerEnabled")
    UserDefaults.standard.set(false, forKey: "NSAutomaticTextCompletionEnabled")
    NSApp.setActivationPolicy(.regular)
    if let appIcon = Bundle.main.image(forResource: NSImage.Name("AppIcon")) {
      NSApp.applicationIconImage = appIcon
    }
    setupMainMenu()

    store = PlayerStore(ipc: ipcClient)
    ipcClient.onEvent = { [weak self] event in
      self?.handleEvent(event)
    }
    ipcClient.onDisconnected = { [weak self] in
      self?.store.cancelPendingContinuations()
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

  private func setupMainMenu() {
    let mainMenu = NSMenu()

    let appMenuItem = NSMenuItem()
    mainMenu.addItem(appMenuItem)
    let appMenu = NSMenu()
    appMenu.addItem(withTitle: "退出 PureMusic", action: #selector(quitEntireApp), keyEquivalent: "q")
    appMenuItem.submenu = appMenu

    let editMenuItem = NSMenuItem()
    mainMenu.addItem(editMenuItem)
    let editMenu = NSMenu(title: "编辑")
    editMenu.addItem(withTitle: "撤销", action: Selector(("undo:")), keyEquivalent: "z")
    editMenu.addItem(withTitle: "剪切", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
    editMenu.addItem(withTitle: "拷贝", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
    editMenu.addItem(withTitle: "粘贴", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
    editMenu.addItem(withTitle: "全选", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
    editMenu.addItem(.separator())
    let findItem = NSMenuItem(title: "搜索", action: #selector(focusSearchBar), keyEquivalent: "f")
    editMenu.addItem(findItem)
    editMenuItem.submenu = editMenu

    let viewMenuItem = NSMenuItem()
    mainMenu.addItem(viewMenuItem)
    let viewMenu = NSMenu(title: "视图")
    viewMenu.addItem(withTitle: "歌词", action: #selector(toggleLyrics), keyEquivalent: "l")
    let queueItem = NSMenuItem(title: "播放列表", action: #selector(toggleQueue), keyEquivalent: "p")
    queueItem.keyEquivalentModifierMask = [.command, .shift]
    viewMenu.addItem(queueItem)
    viewMenuItem.submenu = viewMenu

    let windowMenuItem = NSMenuItem()
    mainMenu.addItem(windowMenuItem)
    let windowMenu = NSMenu(title: "窗口")
    windowMenu.addItem(withTitle: "关闭窗口", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
    windowMenu.addItem(withTitle: "最小化", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
    windowMenuItem.submenu = windowMenu

    NSApp.mainMenu = mainMenu
  }

  @objc private func focusSearchBar() {
    uiState.showLyricDrawer = false
    uiState.selectedTab = .search
    uiState.showSearchBar = true
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.06) { [weak self] in
      if let win = self?.mainWindow as? PureMusicWindow {
        win.focusFirstSearchField()
      }
    }
  }

  @objc private func toggleLyrics() {
    guard store.currentSong != nil else { return }
    uiState.showLyricDrawer.toggle()
  }

  @objc private func toggleQueue() {
    uiState.showQueueDrawer.toggle()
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
    case .playback(let state):
      store.applyPlayback(state)
    case .progress(let t, let d, let lyricIdx):
      store.applyProgress(currentTime: t, duration: d, currentLyricIndex: lyricIdx)
    case .lyrics(let lines, let idx, let loading):
      store.applyLyrics(lines: lines, currentIndex: idx, isLoading: loading)
    case .library(let user, let favorites, let likedIds):
      store.applyLibrary(user: user, favoriteSongs: favorites, likedIds: likedIds)
    case .queue(let songs, let idx):
      store.applyQueue(songs: songs, currentIndex: idx)
    case .searchResults(let id, let songs, let status):
      store.applySearchResults(id: id, songs: songs, statusMessage: status)
    case .loginResult(let id, let ok):
      store.completeLogin(id: id, ok: ok)
    case .showWindow:
      showMainWindow()
    case .shutdown:
      store.cancelPendingContinuations()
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
      win.orderFrontRegardless()
      win.makeKeyAndOrderFront(nil)
      NSApp.activate()
      DispatchQueue.main.async {
        win.makeKeyAndOrderFront(nil)
        NSApp.activate()
      }
      return
    }

    let hosting = NSHostingController(rootView: ContentView(engine: store, ui: uiState))
    hosting.sizingOptions = []
    let win = PureMusicWindow(
      contentRect: NSRect(x: 0, y: 0, width: 960, height: 720),
      styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
      backing: .buffered,
      defer: false
    )
    win.onSpacePressed = { [weak self] in
      self?.store.togglePlay()
    }
    win.onSeekDelta = { [weak self] delta in
      guard let self, self.store.currentSong != nil else { return }
      let dur = self.store.clock.duration
      guard dur > 0 else { return }
      let target = min(max(0, self.store.clock.currentTime + delta), dur)
      self.store.seek(to: target)
      self.uiState.showHUD(
        icon: delta > 0 ? "goforward.5" : "gobackward.5",
        label: formatTime(target)
      )
    }
    win.onPrevTrack = { [weak self] in
      self?.store.prev()
    }
    win.onNextTrack = { [weak self] in
      self?.store.next()
    }
    win.onVolumeDelta = { [weak self] delta in
      guard let self else { return }
      let next = min(max(self.store.volume + delta, 0), 1)
      self.store.volume = next
      let icon = next == 0 ? "speaker.slash.fill" : (next < 0.5 ? "speaker.wave.1.fill" : "speaker.wave.2.fill")
      self.uiState.showHUD(icon: icon, progress: Double(next))
    }
    win.onEscapePressed = { [weak self] in
      guard let ui = self?.uiState else { return false }
      if ui.showQueueDrawer {
        ui.showQueueDrawer = false
        return true
      }
      if ui.showLyricDrawer {
        ui.showLyricDrawer = false
        return true
      }
      if ui.showSearchBar {
        ui.showSearchBar = false
        return true
      }
      return false
    }
    win.title = ""
    win.titleVisibility = .hidden
    win.titlebarAppearsTransparent = true
    win.isOpaque = false
    win.backgroundColor = .clear
    win.isMovableByWindowBackground = false
    win.isReleasedWhenClosed = false
    win.delegate = self
    win.contentMinSize = NSSize(width: 760, height: 520)
    win.contentViewController = hosting
    win.setContentSize(NSSize(width: 960, height: 720))
    win.center()
    win.setFrameAutosaveName("PureMusicMainWindow")
    win.orderFrontRegardless()
    win.makeKeyAndOrderFront(nil)
    NSApp.activate()
    DispatchQueue.main.async {
      win.makeKeyAndOrderFront(nil)
      NSApp.activate()
    }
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
    ImageCache.shared.clear()
    scheduleProcessExit()
    return false
  }

  func windowDidMiniaturize(_ notification: Notification) {
    cancelExitTimer()
  }

  func windowDidDeminiaturize(_ notification: Notification) {
    cancelExitTimer()
  }

  func windowDidBecomeKey(_ notification: Notification) {
    cancelExitTimer()
  }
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
  var onSpacePressed: (() -> Void)?
  var onEscapePressed: (() -> Bool)?
  var onSeekDelta: ((Double) -> Void)?
  var onPrevTrack: (() -> Void)?
  var onNextTrack: (() -> Void)?
  var onVolumeDelta: ((Float) -> Void)?

  override func sendEvent(_ event: NSEvent) {
    if event.type == .keyDown {
      let mods = event.modifierFlags.intersection([.command, .option, .control, .shift])
      if mods.isEmpty && !isEditingText() {
        switch event.keyCode {
        case 49:
          onSpacePressed?()
          return
        case 53:
          if onEscapePressed?() == true { return }
        case 123:
          onSeekDelta?(-5)
          return
        case 124:
          onSeekDelta?(5)
          return
        case 125:
          onVolumeDelta?(-0.05)
          return
        case 126:
          onVolumeDelta?(0.05)
          return
        default:
          break
        }
      } else if mods == .command && !isEditingText() {
        switch event.keyCode {
        case 123:
          onPrevTrack?()
          return
        case 124:
          onNextTrack?()
          return
        default:
          break
        }
      } else if mods.isEmpty && event.keyCode == 53 && isEditingText() {
        makeFirstResponder(nil)
        _ = onEscapePressed?()
        return
      }
    }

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

  func focusFirstSearchField() {
    guard let content = contentView, let tf = findEditableTextField(in: content) else { return }
    makeFirstResponder(tf)
  }

  private func isEditingText() -> Bool {
    guard let responder = firstResponder else { return false }
    return responder is NSTextView || responder is NSTextField
  }

  private func findEditableTextField(in view: NSView) -> NSTextField? {
    if let tf = view as? NSTextField, tf.isEditable, !tf.isHidden {
      return tf
    }
    for sub in view.subviews {
      if let found = findEditableTextField(in: sub) {
        return found
      }
    }
    return nil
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
struct PureMusicUILauncher {
  static func main() {
    signal(SIGPIPE, SIG_IGN)
    let app = NSApplication.shared
    let delegate = UIAppDelegate()
    app.delegate = delegate
    app.run()
  }
}
