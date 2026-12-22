import AppKit
import ImageIO
import SwiftUI

@MainActor
final class ImageCache {
  static let shared = ImageCache()

  private let cache: NSCache<NSURL, CGImage> = {
    let c = NSCache<NSURL, CGImage>()
    c.totalCostLimit = 8 * 1024 * 1024
    c.countLimit = 200
    return c
  }()

  private let session: URLSession = {
    let config = URLSessionConfiguration.ephemeral
    config.urlCache = nil
    config.timeoutIntervalForRequest = 10
    return URLSession(configuration: config)
  }()

  private nonisolated static let diskCacheDir: URL = {
    let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
      .appendingPathComponent("PureMusic/covers", isDirectory: true)
    try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
    return base
  }()

  private var inFlight: [NSURL: Task<CGImage?, Never>] = [:]

  private init() {
    Task.detached(priority: .background) {
      Self.pruneDiskCacheIfNeeded()
    }
  }

  func image(for url: URL) -> CGImage? {
    cache.object(forKey: url as NSURL)
  }

  func load(url: URL, maxPixelSize: Int = 240) async -> CGImage? {
    let key = url as NSURL
    if let cached = cache.object(forKey: key) {
      return cached
    }
    if let existing = inFlight[key] {
      return await existing.value
    }
    let imgSession = session
    let task = Task.detached(priority: .utility) { () -> CGImage? in
      let fileURL = Self.diskPath(for: url)
      if let diskData = try? Data(contentsOf: fileURL),
         let decoded = Self.decodeCGImage(from: diskData, maxPixelSize: maxPixelSize) {
        return decoded
      }
      guard let (data, resp) = try? await imgSession.data(from: url),
            (resp as? HTTPURLResponse).map({ (200..<300).contains($0.statusCode) }) ?? true else {
        return nil
      }
      try? data.write(to: fileURL, options: .atomic)
      return Self.decodeCGImage(from: data, maxPixelSize: maxPixelSize)
    }
    inFlight[key] = task
    let img = await task.value
    inFlight.removeValue(forKey: key)
    if let img {
      let cost = img.bytesPerRow * img.height
      cache.setObject(img, forKey: key, cost: max(cost, 4096))
    }
    return img
  }

  private nonisolated static func diskPath(for url: URL) -> URL {
    // 64-bit FNV-1a hash of URL string for zero-dependency collision-resistant filenames
    var hash: UInt64 = 14695981039346656037
    for byte in url.absoluteString.utf8 {
      hash ^= UInt64(byte)
      hash &*= 1099511628211
    }
    return diskCacheDir.appendingPathComponent(String(hash, radix: 16))
  }

  private nonisolated static func pruneDiskCacheIfNeeded() {
    let fm = FileManager.default
    guard let urls = try? fm.contentsOfDirectory(
      at: diskCacheDir,
      includingPropertiesForKeys: [.contentModificationDateKey, .fileSizeKey],
      options: .skipsHiddenFiles
    ), urls.count > 400 else { return }

    let items: [(URL, Date, Int)] = urls.compactMap { u in
      guard let rv = try? u.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey]) else { return nil }
      return (u, rv.contentModificationDate ?? .distantPast, rv.fileSize ?? 0)
    }.sorted { $0.1 > $1.1 }

    var totalBytes = 0
    for (idx, item) in items.enumerated() {
      totalBytes += item.2
      if idx >= 350 || totalBytes > 40 * 1024 * 1024 {
        try? fm.removeItem(at: item.0)
      }
    }
  }

  private nonisolated static func decodeCGImage(from data: Data, maxPixelSize: Int) -> CGImage? {
    guard let src = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
    let opts: [CFString: Any] = [
      kCGImageSourceCreateThumbnailFromImageAlways: true,
      kCGImageSourceShouldCacheImmediately: true,
      kCGImageSourceCreateThumbnailWithTransform: true,
      kCGImageSourceThumbnailMaxPixelSize: maxPixelSize
    ]
    return CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary)
      ?? CGImageSourceCreateImageAtIndex(src, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary)
  }

  func clear() {
    for task in inFlight.values { task.cancel() }
    inFlight.removeAll()
    cache.removeAllObjects()
    session.flush(completionHandler: {})
  }
}

final class CachedCoverNSView: NSView {
  private var currentURL: URL?
  private var maxPixelSize: Int = 240
  private var loadTask: Task<Void, Never>?

  override init(frame frameRect: NSRect) {
    super.init(frame: frameRect)
    wantsLayer = true
    layer?.contentsGravity = .resizeAspectFill
    layer?.masksToBounds = true
  }

  required init?(coder: NSCoder) {
    fatalError("init(coder:) has not been implemented")
  }

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    if window == nil {
      loadTask?.cancel()
      loadTask = nil
      layer?.contents = nil
    } else if layer?.contents == nil, let url = currentURL {
      loadImage(url: url)
    }
  }

  func configure(url: URL?, cornerRadius: CGFloat, maxPixelSize: Int) {
    layer?.cornerRadius = cornerRadius
    self.maxPixelSize = maxPixelSize
    if currentURL == url { return }
    currentURL = url
    loadTask?.cancel()
    loadTask = nil

    guard let url else {
      layer?.contents = nil
      return
    }
    loadImage(url: url)
  }

  private func loadImage(url: URL) {
    if let cached = ImageCache.shared.image(for: url) {
      layer?.contents = cached
      return
    }
    layer?.contents = nil
    let px = maxPixelSize
    loadTask = Task { @MainActor [weak self] in
      let img = await ImageCache.shared.load(url: url, maxPixelSize: px)
      guard !Task.isCancelled, let self, self.currentURL == url, self.window != nil else { return }
      self.layer?.contents = img
    }
  }

  deinit {
    loadTask?.cancel()
  }
}

struct CachedCoverView: NSViewRepresentable {
  let url: URL?
  var cornerRadius: CGFloat = 6
  var maxPixelSize: Int = 960

  func makeNSView(context: Context) -> CachedCoverNSView {
    let v = CachedCoverNSView()
    v.configure(url: url, cornerRadius: cornerRadius, maxPixelSize: maxPixelSize)
    return v
  }

  func updateNSView(_ nsView: CachedCoverNSView, context: Context) {
    nsView.configure(url: url, cornerRadius: cornerRadius, maxPixelSize: maxPixelSize)
  }
}

@MainActor
final class AmbientCoverLoader: ObservableObject {
  @Published var cgImage: CGImage?
  @Published var lyricAccentColors: [Color] = [.white, .white]
  private var currentURL: URL?
  private var task: Task<Void, Never>?

  func load(url: URL?) {
    guard currentURL != url else { return }
    currentURL = url
    task?.cancel()
    task = nil
    guard let url else {
      cgImage = nil
      lyricAccentColors = [.white, .white]
      return
    }
    if let cached = ImageCache.shared.image(for: url) {
      cgImage = cached
      lyricAccentColors = Self.extractAccentColors(from: cached)
      return
    }
    task = Task { @MainActor [weak self] in
      let img = await ImageCache.shared.load(url: url, maxPixelSize: 240)
      guard !Task.isCancelled, let self, self.currentURL == url else { return }
      self.cgImage = img
      self.lyricAccentColors = img.map(Self.extractAccentColors(from:)) ?? [.white, .white]
    }
  }

  private nonisolated static func extractAccentColors(from image: CGImage) -> [Color] {
    let size = 24
    var pixels = [UInt8](repeating: 0, count: size * size * 4)
    let colorSpace = CGColorSpaceCreateDeviceRGB()
    guard let ctx = CGContext(
      data: &pixels,
      width: size,
      height: size,
      bitsPerComponent: 8,
      bytesPerRow: size * 4,
      space: colorSpace,
      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ) else {
      return [.white, .white]
    }
    ctx.interpolationQuality = .low
    ctx.draw(image, in: CGRect(x: 0, y: 0, width: size, height: size))

    let bins = 36
    var binScore = [Double](repeating: 0, count: bins)
    var binSin = [Double](repeating: 0, count: bins)
    var binCos = [Double](repeating: 0, count: bins)
    var binSat = [Double](repeating: 0, count: bins)

    for i in stride(from: 0, to: pixels.count, by: 4) {
      let a = pixels[i + 3]
      guard a > 128 else { continue }
      let r = Double(pixels[i]) / 255.0
      let g = Double(pixels[i + 1]) / 255.0
      let b = Double(pixels[i + 2]) / 255.0
      let maxC = max(r, g, b)
      let minC = min(r, g, b)
      let delta = maxC - minC
      guard maxC >= 0.14, delta > 0.01 else { continue }
      let sat = delta / maxC
      guard sat >= 0.15, !(maxC > 0.96 && sat < 0.22) else { continue }

      var hue: Double
      if maxC == r {
        hue = ((g - b) / delta).truncatingRemainder(dividingBy: 6.0)
      } else if maxC == g {
        hue = (b - r) / delta + 2.0
      } else {
        hue = (r - g) / delta + 4.0
      }
      hue /= 6.0
      if hue < 0 { hue += 1.0 }

      let bin = min(bins - 1, Int(hue * Double(bins)))
      let w = sat * sat * (0.4 + 0.6 * maxC) * (1.0 - abs(maxC - 0.58) * 0.6)
      let angle = hue * 2.0 * .pi
      binScore[bin] += w
      binSin[bin] += sin(angle) * w
      binCos[bin] += cos(angle) * w
      binSat[bin] += sat * w
    }

    var bestBin = -1
    var bestScore = 0.0
    for b in 0..<bins where binScore[b] > bestScore {
      bestScore = binScore[b]
      bestBin = b
    }
    guard bestBin >= 0, bestScore >= 1.2 else {
      return [.white, .white]
    }
    var avgHue = atan2(binSin[bestBin], binCos[bestBin]) / (2.0 * .pi)
    if avgHue < 0 { avgHue += 1.0 }
    let avgSat = binSat[bestBin] / bestScore
    let s1 = min(max(avgSat * 1.15, 0.48), 0.82)
    let s2 = max(0.22, s1 * 0.52)
    return [
      Color(hue: avgHue, saturation: s1, brightness: 0.96),
      Color(hue: avgHue, saturation: s2, brightness: 1.0)
    ]
  }
}

struct AmbientCoverBackdrop: View {
  @ObservedObject var loader: AmbientCoverLoader
  let url: URL?

  var body: some View {
    GeometryReader { geo in
      ZStack {
        Color(red: 0.08, green: 0.08, blue: 0.10)
        if let img = loader.cgImage {
          Image(decorative: img, scale: 1.0)
            .resizable()
            .scaledToFill()
            .frame(width: geo.size.width, height: geo.size.height)
            .scaleEffect(1.55)
            .offset(x: -geo.size.width * 0.14, y: -geo.size.height * 0.10)
            .saturation(1.8)
            .blur(radius: 90)
            .opacity(0.62)

          Image(decorative: img, scale: 1.0)
            .resizable()
            .scaledToFill()
            .frame(width: geo.size.width, height: geo.size.height)
            .rotationEffect(.degrees(180))
            .scaleEffect(1.45)
            .offset(x: geo.size.width * 0.18, y: geo.size.height * 0.16)
            .saturation(1.5)
            .blur(radius: 105)
            .opacity(0.45)
        }
        RadialGradient(
          colors: [Color.black.opacity(0.18), Color.black.opacity(0.56)],
          center: .center,
          startRadius: min(geo.size.width, geo.size.height) * 0.15,
          endRadius: max(geo.size.width, geo.size.height) * 0.82
        )
      }
      .frame(width: geo.size.width, height: geo.size.height)
      .clipped()
      .animation(.easeInOut(duration: 0.7), value: url)
    }
    .onAppear { loader.load(url: url) }
    .onChange(of: url) { _, newURL in loader.load(url: newURL) }
  }
}
