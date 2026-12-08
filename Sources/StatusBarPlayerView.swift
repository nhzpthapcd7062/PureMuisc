import AppKit
import QuartzCore

@MainActor
final class StatusBarPlayerView: NSView {
  var onPrev: (() -> Void)?
  var onTogglePlay: (() -> Void)?
  var onNext: (() -> Void)?
  var onOpenApp: (() -> Void)?
  var onOpenMenu: ((NSView) -> Void)?
  var onWidthChanged: ((CGFloat) -> Void)?

  private let lyricClipView = NSView()
  private let lyricContentView = NSView()
  private let lyricLabel = NSTextField(labelWithString: "")
  private let lyricHighlightClipView = NSView()
  private let lyricHighlightLabel = NSTextField(labelWithString: "")

  private let controlsContainer = NSView()
  private let prevView = NSImageView()
  private let playView = NSImageView()
  private let nextView = NSImageView()
  private let appIconView = NSImageView()
  private let fallbackIconView = NSImageView()

  private var trackingArea: NSTrackingArea?
  private var isHovering: Bool = false
  private var hoveredSlot: Int? = nil
  private var pressedSlot: Int? = nil
  private var pressResetTask: Task<Void, Never>?
  private var lyricText: String = ""
  private var lyricProgress: Double = 0
  private var measuredLyricWidth: CGFloat = 0
  private var isPlaying: Bool = false

  private let compactWidth: CGFloat = 112
  private let idleWidth: CGFloat = 26
  private let controlBtnWidth: CGFloat = 24
  private let controlSpacing: CGFloat = 2
  private let horizontalPad: CGFloat = 6

  private var controlViews: [NSImageView] {
    [prevView, playView, nextView, appIconView]
  }

  private var controlsWidth: CGFloat {
    controlBtnWidth * 4 + controlSpacing * 3
  }

  private var highlightLyricColor: NSColor {
    let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
    return isDark
      ? NSColor(srgbRed: 0.28, green: 0.92, blue: 0.60, alpha: 1.0)
      : NSColor(srgbRed: 0.06, green: 0.65, blue: 0.42, alpha: 1.0)
  }

  override init(frame frameRect: NSRect) {
    super.init(frame: frameRect)
    setupViews()
  }

  required init?(coder: NSCoder) {
    fatalError("init(coder:) has not been implemented")
  }

  private func setupViews() {
    lyricClipView.wantsLayer = true
    lyricClipView.layer?.masksToBounds = true
    addSubview(lyricClipView)

    lyricContentView.wantsLayer = true
    lyricClipView.addSubview(lyricContentView)

    configureLyricLabel(lyricLabel, color: NSColor.labelColor.withAlphaComponent(0.75))
    lyricContentView.addSubview(lyricLabel)

    lyricHighlightClipView.wantsLayer = true
    lyricHighlightClipView.layer?.masksToBounds = true
    lyricContentView.addSubview(lyricHighlightClipView)

    configureLyricLabel(lyricHighlightLabel, color: highlightLyricColor)
    lyricHighlightClipView.addSubview(lyricHighlightLabel)

    configureIconView(prevView, symbol: "backward.end")
    configureIconView(playView, symbol: "play")
    configureIconView(nextView, symbol: "forward.end")

    appIconView.wantsLayer = true
    appIconView.layer?.cornerRadius = 5
    appIconView.layer?.masksToBounds = true
    appIconView.imageScaling = .scaleNone
    appIconView.imageAlignment = .alignCenter
    appIconView.image = trayIconImage(size: 16)

    controlsContainer.isHidden = true
    for iv in controlViews {
      controlsContainer.addSubview(iv)
    }
    addSubview(controlsContainer)

    fallbackIconView.imageScaling = .scaleNone
    fallbackIconView.imageAlignment = .alignCenter
    fallbackIconView.image = trayIconImage(size: 18)
    addSubview(fallbackIconView)
  }

  private func configureLyricLabel(_ label: NSTextField, color: NSColor) {
    label.font = NSFont.systemFont(ofSize: 12, weight: .regular)
    label.textColor = color
    label.lineBreakMode = .byClipping
    label.alignment = .center
    label.maximumNumberOfLines = 1
    label.wantsLayer = true
  }

  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    lyricHighlightLabel.textColor = highlightLyricColor
  }

  private func trayIconImage(size: CGFloat) -> NSImage? {
    if let img = Bundle.main.image(forResource: NSImage.Name("tray-icon")) {
      let copy = img.copy() as? NSImage ?? img
      copy.size = NSSize(width: size, height: size)
      copy.isTemplate = false
      return copy
    }
    return symbolImage("music.note", size: size - 2)
  }

  private func configureIconView(_ iv: NSImageView, symbol: String) {
    iv.wantsLayer = true
    iv.layer?.cornerRadius = 5
    iv.layer?.masksToBounds = true
    iv.imageScaling = .scaleNone
    iv.imageAlignment = .alignCenter
    iv.image = symbolImage(symbol, size: 13)
  }

  private func symbolImage(_ name: String, size: CGFloat) -> NSImage? {
    let cfg = NSImage.SymbolConfiguration(pointSize: size, weight: .medium)
    guard let img = NSImage(systemSymbolName: name, accessibilityDescription: nil)?.withSymbolConfiguration(cfg) else {
      return nil
    }
    img.isTemplate = true
    return img
  }

  func update(lyric: String, isPlaying: Bool, lyricProgress: Double) {
    let textChanged = lyric != self.lyricText
    self.lyricText = lyric
    self.isPlaying = isPlaying
    self.lyricProgress = min(max(lyricProgress, 0), 1)

    if textChanged {
      lyricLabel.stringValue = lyric
      lyricHighlightLabel.stringValue = lyric
      let attrs: [NSAttributedString.Key: Any] = [.font: lyricLabel.font ?? NSFont.systemFont(ofSize: 12)]
      measuredLyricWidth = lyric.isEmpty ? 0 : ceil((lyric as NSString).size(withAttributes: attrs).width) + 2
    }
    lyricHighlightLabel.textColor = highlightLyricColor
    playView.image = symbolImage(isPlaying ? "pause" : "play", size: 13)

    refreshAppearanceAndWidth()
    applyLyricProgressLayout(animated: !textChanged)
  }

  func updateLyricProgress(_ progress: Double, animated: Bool) {
    self.lyricProgress = min(max(progress, 0), 1)
    guard !lyricClipView.isHidden else { return }
    applyLyricProgressLayout(animated: animated)
  }

  private func targetLyricOffsetX() -> CGFloat {
    let clipW = lyricClipView.bounds.width
    let overflow = measuredLyricWidth - clipW
    guard overflow > 1 else { return 0 }
    let normalized = min(max((lyricProgress - 0.15) / 0.70, 0), 1)
    return -overflow * CGFloat(normalized)
  }

  private func applyLyricProgressLayout(animated: Bool) {
    let clipW = lyricClipView.bounds.width
    let h = lyricClipView.bounds.height
    let textH = ceil(lyricLabel.intrinsicContentSize.height)
    let textY = floor((h - textH) / 2)
    let overflows = measuredLyricWidth > clipW + 1
    let contentW = overflows ? measuredLyricWidth : clipW

    lyricLabel.alignment = overflows ? .left : .center
    lyricHighlightLabel.alignment = overflows ? .left : .center

    let contentX = overflows ? targetLyricOffsetX() : 0
    let targetContentFrame = NSRect(x: contentX, y: 0, width: contentW, height: h)

    let textStartInContent: CGFloat = overflows ? 0 : max(0, (clipW - measuredLyricWidth) / 2)
    let highlightW = measuredLyricWidth * CGFloat(lyricProgress)
    let targetHighlightFrame = NSRect(x: textStartInContent, y: 0, width: highlightW, height: h)

    lyricLabel.frame = NSRect(x: 0, y: textY, width: contentW, height: textH)
    lyricHighlightLabel.frame = NSRect(x: -textStartInContent, y: textY, width: contentW, height: textH)

    if animated && isPlaying {
      NSAnimationContext.runAnimationGroup { ctx in
        ctx.duration = 0.48
        ctx.timingFunction = CAMediaTimingFunction(name: .linear)
        lyricContentView.animator().frame = targetContentFrame
        lyricHighlightClipView.animator().frame = targetHighlightFrame
      }
    } else {
      lyricContentView.frame = targetContentFrame
      lyricHighlightClipView.frame = targetHighlightFrame
    }
  }

  override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

  override func hitTest(_ point: NSPoint) -> NSView? {
    let local = convert(point, from: superview)
    return bounds.contains(local) ? self : nil
  }

  private func slotIndex(at localPoint: NSPoint) -> Int? {
    guard !controlsContainer.isHidden else { return nil }
    let x = localPoint.x - controlsContainer.frame.minX
    guard x >= 0, x <= controlsWidth else { return nil }
    let slot = controlBtnWidth + controlSpacing
    let idx = Int(x / slot)
    return (0..<4).contains(idx) ? idx : nil
  }

  private func flashPressedSlot(_ index: Int) {
    pressedSlot = index
    updateSlotHighlights()
    pressResetTask?.cancel()
    pressResetTask = Task { @MainActor [weak self] in
      try? await Task.sleep(nanoseconds: 160_000_000)
      guard !Task.isCancelled else { return }
      self?.pressedSlot = nil
      self?.updateSlotHighlights()
    }
  }

  private func updateSlotHighlights() {
    for (idx, iv) in controlViews.enumerated() {
      if pressedSlot == idx {
        iv.layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(0.28).cgColor
      } else if hoveredSlot == idx {
        iv.layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(0.14).cgColor
      } else {
        iv.layer?.backgroundColor = NSColor.clear.cgColor
      }
    }
  }

  func handleDirectClick(isRightClick: Bool, localPoint: NSPoint) {
    (superview as? NSStatusBarButton)?.highlight(false)
    if isRightClick {
      onOpenMenu?(self)
      return
    }
    if !isHovering && lyricText.isEmpty {
      onOpenApp?()
      return
    }
    guard !controlsContainer.isHidden else {
      onOpenApp?()
      return
    }
    let idx = slotIndex(at: localPoint) ?? {
      let x = localPoint.x - controlsContainer.frame.minX
      let slot = controlBtnWidth + controlSpacing
      return min(max(Int(x / slot), 0), 3)
    }()
    flashPressedSlot(idx)
    switch idx {
    case 0: onPrev?()
    case 1: onTogglePlay?()
    case 2: onNext?()
    default: onOpenApp?()
    }
  }

  private func refreshAppearanceAndWidth() {
    let showIdleIcon = !isHovering && lyricText.isEmpty
    fallbackIconView.isHidden = !showIdleIcon
    lyricClipView.isHidden = isHovering || lyricText.isEmpty
    controlsContainer.isHidden = !isHovering
    if !isHovering {
      hoveredSlot = nil
      pressedSlot = nil
      updateSlotHighlights()
    }

    let targetWidth = showIdleIcon ? idleWidth : compactWidth
    onWidthChanged?(targetWidth)
    needsLayout = true
  }

  override func layout() {
    super.layout()
    let h = bounds.height
    fallbackIconView.frame = bounds

    let controlsX = floor((bounds.width - controlsWidth) / 2)
    controlsContainer.frame = NSRect(x: controlsX, y: 0, width: controlsWidth, height: h)
    let btnH: CGFloat = min(20, max(16, h - 2))
    let btnY: CGFloat = floor((h - btnH) / 2)
    for (i, iv) in controlViews.enumerated() {
      let bx = CGFloat(i) * (controlBtnWidth + controlSpacing)
      iv.frame = NSRect(x: bx, y: btnY, width: controlBtnWidth, height: btnH)
    }

    let clipW = max(0, bounds.width - horizontalPad * 2)
    lyricClipView.frame = NSRect(x: horizontalPad, y: 0, width: clipW, height: h)
    applyLyricProgressLayout(animated: false)
  }

  override func updateTrackingAreas() {
    super.updateTrackingAreas()
    if let trackingArea {
      removeTrackingArea(trackingArea)
    }
    let area = NSTrackingArea(
      rect: bounds,
      options: [.mouseEnteredAndExited, .mouseMoved, .activeAlways, .inVisibleRect],
      owner: self,
      userInfo: nil
    )
    addTrackingArea(area)
    trackingArea = area
  }

  override func mouseEntered(with event: NSEvent) {
    (superview as? NSStatusBarButton)?.highlight(false)
    if !isHovering {
      isHovering = true
      refreshAppearanceAndWidth()
    }
    let local = convert(event.locationInWindow, from: nil)
    hoveredSlot = slotIndex(at: local)
    updateSlotHighlights()
  }

  override func mouseMoved(with event: NSEvent) {
    guard isHovering else { return }
    let local = convert(event.locationInWindow, from: nil)
    let next = slotIndex(at: local)
    if next != hoveredSlot {
      hoveredSlot = next
      updateSlotHighlights()
    }
  }

  override func mouseExited(with event: NSEvent) {
    (superview as? NSStatusBarButton)?.highlight(false)
    guard isHovering else { return }
    isHovering = false
    refreshAppearanceAndWidth()
  }
}
