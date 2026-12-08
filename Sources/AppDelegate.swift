import AppKit
import Darwin
import SwiftUI

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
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
    setupMainMenu()
    setupMenuBarIcon()

    let engine = PlayerEngine.shared
    engine.onStateChanged = { [weak self] in
      self?.updateStatusBar()
    }
    engine.onLyricChanged = { [weak self] in
      self?.updateStatusBar()
    }
    engine.onLyricProgress = { [weak self] progress in
      self?.statusBarView?.updateLyricProgress(progress, animated: true)
    }
    engine.bootstrapAccount()
    showMainWindow()
  }

  func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
    if !flag {
      showMainWindow()
    }
    return true
  }

  func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
    // 关闭/销毁主窗口后保持后台常驻播放与菜单栏切歌
    return false
  }

  func applicationWillTerminate(_ notification: Notification) {
    PlayerEngine.shared.savePlaybackState()
  }

  // MARK: - Main Menu (启用 Cmd+C / Cmd+V / Cmd+A / Cmd+X / Cmd+W 等系统快捷键)

  private func setupMainMenu() {
    let mainMenu = NSMenu()

    let appMenuItem = NSMenuItem()
    mainMenu.addItem(appMenuItem)
    let appMenu = NSMenu()
    appMenu.addItem(withTitle: "退出 PureMusic", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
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

  // MARK: - Menu Bar Tray

  private func setupMenuBarIcon() {
    statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    let view = StatusBarPlayerView(frame: NSRect(x: 0, y: 0, width: 30, height: NSStatusBar.system.thickness))
    view.onPrev = { PlayerEngine.shared.prev() }
    view.onTogglePlay = { PlayerEngine.shared.togglePlay() }
    view.onNext = { PlayerEngine.shared.next() }
    view.onOpenApp = { [weak self] in
      self?.showMainWindow()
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

  @objc private func menuShowWindow() { showMainWindow() }
  @objc private func menuQuit() { NSApp.terminate(nil) }

  // MARK: - Completely Destroyable Foreground Window

  func showMainWindow() {
    cancelDestroyTimer()
    if NSApp.activationPolicy() != .regular {
      NSApp.setActivationPolicy(.regular)
    }

    if let win = mainWindow {
      if win.isMiniaturized { win.deminiaturize(nil) }
      win.makeKeyAndOrderFront(nil)
      NSApp.activate(ignoringOtherApps: true)
      return
    }

    let hosting = NSHostingController(rootView: ContentView(ui: ContentUIState()))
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

  private func scheduleWindowDestroy() {
    cancelDestroyTimer()
    let task = DispatchWorkItem { [weak self] in
      Task { @MainActor in
        self?.destroyMainWindow()
      }
    }
    destroyTimer = task
    DispatchQueue.main.asyncAfter(deadline: .now() + backgroundDestroyDelay, execute: task)
  }

  private func cancelDestroyTimer() {
    destroyTimer?.cancel()
    destroyTimer = nil
  }

  private func destroyMainWindow() {
    guard let win = mainWindow else { return }
    win.delegate = nil
    win.contentViewController = nil
    win.close()
    mainWindow = nil
    URLCache.shared.removeAllCachedResponses()
    URLSession.shared.flush(completionHandler: {})
    NeteaseAPI.shared.clearCache()
    ImageCache.shared.clear()
    malloc_zone_pressure_relief(nil, 0)
    if NSApp.activationPolicy() != .accessory {
      NSApp.setActivationPolicy(.accessory)
    }
  }

  // MARK: - NSWindowDelegate

  func windowShouldClose(_ sender: NSWindow) -> Bool {
    sender.orderOut(nil)
    NSApp.setActivationPolicy(.accessory)
    scheduleWindowDestroy()
    return false
  }

  func windowDidMiniaturize(_ notification: Notification) {
    scheduleWindowDestroy()
  }

  func windowDidDeminiaturize(_ notification: Notification) {
    cancelDestroyTimer()
  }

  func windowDidBecomeKey(_ notification: Notification) {
    cancelDestroyTimer()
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
    let app = NSApplication.shared
    let delegate = AppDelegate()
    app.delegate = delegate
    app.run()
  }
}
