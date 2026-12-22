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
  private let lyricEdgeMaskLayer = CAGradientLayer()
  private let lyricContentLayer = CALayer()
  private let lyricBaseLayer = CATextLayer()
  private let lyricHighlightLayer = CATextLayer()
  private let lyricHighlightMaskLayer = CALayer()
  private let lyricFont = NSFont.systemFont(ofSize: 12, weight: .regular)

  private let controlsContainer = NSView()
  private let prevView = NSImageView()
  private let playView = NSImageView()
  private let nextView = NSImageView()
  private let appIconView = NSImageView()
  private let fallbackIconView = NSImageView()
  private var playSymbolImage: NSImage?
  private var pauseSymbolImage: NSImage?

  private var trackingArea: NSTrackingArea?
  private var isHovering: Bool = false
  private var hoveredSlot: Int? = nil
  private var pressedSlot: Int? = nil
  private var pressResetTask: Task<Void, Never>?
  private var lyricText: String = ""
  private var lyricProgress: Double = 0
  private var lyricLineDuration: Double = 4.0
  private var measuredLyricWidth: CGFloat = 0
  private var isPlaying: Bool = false
  private var animStartMediaTime: CFTimeInterval = 0
  private var animStartProgress: Double = 0
  private var lastLayoutSize: NSSize = .zero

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
    lyricEdgeMaskLayer.startPoint = CGPoint(x: 0, y: 0.5)
    lyricEdgeMaskLayer.endPoint = CGPoint(x: 1, y: 0.5)
    lyricEdgeMaskLayer.colors = [
      NSColor.clear.cgColor,
      NSColor.black.cgColor,
      NSColor.black.cgColor,
      NSColor.clear.cgColor
    ]
    lyricEdgeMaskLayer.locations = [0.0, 0.09, 0.91, 1.0]
    addSubview(lyricClipView)

    lyricContentLayer.anchorPoint = CGPoint(x: 0, y: 0)
    lyricClipView.layer?.addSublayer(lyricContentLayer)

    configureLyricLayer(lyricBaseLayer, color: NSColor.labelColor.withAlphaComponent(0.75))
    lyricContentLayer.addSublayer(lyricBaseLayer)

    configureLyricLayer(lyricHighlightLayer, color: highlightLyricColor)
    lyricHighlightMaskLayer.backgroundColor = NSColor.black.cgColor
    lyricHighlightMaskLayer.anchorPoint = CGPoint(x: 0, y: 0)
    lyricHighlightLayer.mask = lyricHighlightMaskLayer
    lyricContentLayer.addSublayer(lyricHighlightLayer)

    playSymbolImage = symbolImage("play", size: 13)
    pauseSymbolImage = symbolImage("pause", size: 13)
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

  private func configureLyricLayer(_ layer: CATextLayer, color: NSColor) {
    layer.font = lyricFont
    layer.fontSize = lyricFont.pointSize
    layer.foregroundColor = color.cgColor
    layer.alignmentMode = .center
    layer.truncationMode = .none
    layer.isWrapped = false
    layer.contentsScale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2.0
  }

  override func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    effectiveAppearance.performAsCurrentDrawingAppearance {
      lyricBaseLayer.foregroundColor = NSColor.labelColor.withAlphaComponent(0.75).cgColor
      lyricHighlightLayer.foregroundColor = highlightLyricColor.cgColor
    }
  }

  override func viewDidChangeBackingProperties() {
    super.viewDidChangeBackingProperties()
    let scale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2.0
    lyricBaseLayer.contentsScale = scale
    lyricHighlightLayer.contentsScale = scale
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

  func update(lyric: String, isPlaying: Bool, lyricProgress: Double, lineDuration: Double) {
    let textChanged = lyric != self.lyricText
    let playStateChanged = isPlaying != self.isPlaying
    let durationChanged = abs(lineDuration - self.lyricLineDuration) > 0.1
    self.lyricText = lyric
    self.isPlaying = isPlaying
    self.lyricProgress = min(max(lyricProgress, 0), 1)
    self.lyricLineDuration = max(0.8, lineDuration)

    if textChanged {
      CATransaction.begin()
      CATransaction.setDisableActions(true)
      lyricBaseLayer.string = lyric
      lyricHighlightLayer.string = lyric
      CATransaction.commit()
      let attrs: [NSAttributedString.Key: Any] = [.font: lyricFont]
      measuredLyricWidth = lyric.isEmpty ? 0 : ceil((lyric as NSString).size(withAttributes: attrs).width) + 4
    }
    if playStateChanged {
      playView.image = isPlaying ? pauseSymbolImage : playSymbolImage
    }

    refreshAppearanceAndWidth()
    if textChanged {
      layoutLyricStaticGeometry()
      restartLyricAnimation()
    } else if playStateChanged || durationChanged {
      restartLyricAnimation()
    }
  }

  func syncLyricProgress(_ progress: Double, lineDuration: Double) {
    let clamped = min(max(progress, 0), 1)
    let newDur = max(0.8, lineDuration)
    self.lyricProgress = clamped
    self.lyricLineDuration = newDur
    guard !lyricClipView.isHidden, isPlaying else { return }
    let elapsed = CACurrentMediaTime() - animStartMediaTime
    let estimated = min(max(animStartProgress + elapsed / newDur, 0), 1)
    if abs(estimated - clamped) > 0.12 {
      restartLyricAnimation()
    }
  }

  private func stopLyricAnimations() {
    lyricContentLayer.removeAnimation(forKey: "lyricScroll")
    lyricHighlightMaskLayer.removeAnimation(forKey: "karaokeSweep")
  }

  private func layoutLyricStaticGeometry() {
    let clipW = lyricClipView.bounds.width
    let h = lyricClipView.bounds.height
    guard clipW > 0, h > 0 else { return }
    let textH = ceil(lyricFont.ascender - lyricFont.descender + lyricFont.leading) + 2
    let textY = floor((h - textH) / 2)
    let overflows = measuredLyricWidth > clipW + 1
    let contentW = overflows ? measuredLyricWidth : clipW
    let scale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2.0

    CATransaction.begin()
    CATransaction.setDisableActions(true)
    lyricBaseLayer.contentsScale = scale
    lyricHighlightLayer.contentsScale = scale
    lyricBaseLayer.alignmentMode = overflows ? .left : .center
    lyricHighlightLayer.alignmentMode = overflows ? .left : .center
    lyricEdgeMaskLayer.frame = CGRect(x: 0, y: 0, width: clipW, height: h)
    lyricClipView.layer?.mask = overflows ? lyricEdgeMaskLayer : nil
    lyricContentLayer.position = CGPoint(x: 0, y: 0)
    lyricContentLayer.bounds = CGRect(x: 0, y: 0, width: contentW, height: h)
    lyricBaseLayer.frame = CGRect(x: 0, y: textY, width: contentW, height: textH)
    lyricHighlightLayer.frame = CGRect(x: 0, y: textY, width: contentW, height: textH)
    CATransaction.commit()
  }

  private func restartLyricAnimation() {
    stopLyricAnimations()
    guard !lyricClipView.isHidden else { return }
    let clipW = lyricClipView.bounds.width
    let h = lyricClipView.bounds.height
    guard clipW > 0, h > 0 else { return }

    let overflows = measuredLyricWidth > clipW + 1
    let overflow = max(0, measuredLyricWidth - clipW)
    let textStartInContent: CGFloat = overflows ? 0 : max(0, (clipW - measuredLyricWidth) / 2)
    let textH = lyricHighlightLayer.bounds.height > 0 ? lyricHighlightLayer.bounds.height : h

    let p = min(max(lyricProgress, 0), 1)
    let normalizedScroll = min(max((p - 0.15) / 0.70, 0), 1)
    let startX: CGFloat = overflows ? -overflow * CGFloat(normalizedScroll) : 0
    let startHighlightW = measuredLyricWidth * CGFloat(p)

    CATransaction.begin()
    CATransaction.setDisableActions(true)
    lyricContentLayer.transform = CATransform3DMakeTranslation(startX, 0, 0)
    lyricHighlightMaskLayer.position = CGPoint(x: textStartInContent, y: 0)
    lyricHighlightMaskLayer.bounds = CGRect(x: 0, y: 0, width: startHighlightW, height: textH)
    CATransaction.commit()

    animStartMediaTime = CACurrentMediaTime()
    animStartProgress = p

    guard isPlaying else { return }
    let remainingLine = max(0.05, (1.0 - p) * lyricLineDuration)

    if measuredLyricWidth > 0, p < 0.995 {
      let sweep = CABasicAnimation(keyPath: "bounds.size.width")
      sweep.fromValue = startHighlightW
      sweep.toValue = measuredLyricWidth
      sweep.duration = remainingLine
      sweep.timingFunction = CAMediaTimingFunction(name: .linear)
      sweep.fillMode = .forwards
      sweep.isRemovedOnCompletion = false
      lyricHighlightMaskLayer.add(sweep, forKey: "karaokeSweep")
    }

    if overflows, p < 0.85 {
      let delay = max(0, (0.15 - p) * lyricLineDuration)
      let scrollDur = max(0.05, (0.85 - max(p, 0.15)) * lyricLineDuration)
      let scroll = CABasicAnimation(keyPath: "transform.translation.x")
      scroll.fromValue = startX
      scroll.toValue = -overflow
      scroll.beginTime = CACurrentMediaTime() + delay
      scroll.duration = scrollDur
      scroll.timingFunction = CAMediaTimingFunction(name: .linear)
      scroll.fillMode = .both
      scroll.isRemovedOnCompletion = false
      lyricContentLayer.add(scroll, forKey: "lyricScroll")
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
      let isPressed = pressedSlot == idx
      let isHovered = hoveredSlot == idx
      iv.layer?.backgroundColor = isPressed
        ? NSColor.labelColor.withAlphaComponent(0.28).cgColor
        : (isHovered ? NSColor.labelColor.withAlphaComponent(0.14).cgColor : NSColor.clear.cgColor)
      if isPressed {
        let cx = iv.bounds.midX
        let cy = iv.bounds.midY
        var t = CATransform3DMakeTranslation(cx, cy, 0)
        t = CATransform3DScale(t, 0.86, 0.86, 1)
        t = CATransform3DTranslate(t, -cx, -cy, 0)
        iv.layer?.transform = t
      } else {
        iv.layer?.transform = CATransform3DIdentity
      }
    }
  }

  private func currentLocalPoint(from event: NSEvent) -> NSPoint {
    if let win = self.window {
      let winPt = win.convertPoint(fromScreen: NSEvent.mouseLocation)
      return convert(winPt, from: nil)
    }
    return convert(event.locationInWindow, from: nil)
  }

  override func mouseDown(with event: NSEvent) {
    let local = currentLocalPoint(from: event)
    let isRight = event.modifierFlags.contains(.control)
    handleDirectClick(isRightClick: isRight, localPoint: local)
  }

  override func rightMouseDown(with event: NSEvent) {
    let local = currentLocalPoint(from: event)
    handleDirectClick(isRightClick: true, localPoint: local)
  }

  func handleDirectClick(isRightClick: Bool, localPoint: NSPoint) {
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
    let wasLyricHidden = lyricClipView.isHidden
    fallbackIconView.isHidden = !showIdleIcon
    lyricClipView.isHidden = isHovering || lyricText.isEmpty
    controlsContainer.isHidden = !isHovering
    if !isHovering {
      hoveredSlot = nil
      pressedSlot = nil
      updateSlotHighlights()
    }
    if lyricClipView.isHidden {
      stopLyricAnimations()
    } else if wasLyricHidden {
      restartLyricAnimation()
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
    if lastLayoutSize != bounds.size {
      lastLayoutSize = bounds.size
      layoutLyricStaticGeometry()
      restartLyricAnimation()
    }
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
    if !isHovering {
      isHovering = true
      refreshAppearanceAndWidth()
    }
    let local = currentLocalPoint(from: event)
    hoveredSlot = slotIndex(at: local)
    updateSlotHighlights()
  }

  override func mouseMoved(with event: NSEvent) {
    guard isHovering else { return }
    let local = currentLocalPoint(from: event)
    let next = slotIndex(at: local)
    if next != hoveredSlot {
      hoveredSlot = next
      updateSlotHighlights()
    }
  }

  override func mouseExited(with event: NSEvent) {
    guard isHovering else { return }
    isHovering = false
    refreshAppearanceAndWidth()
  }
}
