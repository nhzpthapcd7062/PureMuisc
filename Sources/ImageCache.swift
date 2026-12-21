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
  private var currentURL: URL?
  private var task: Task<Void, Never>?

  func load(url: URL?) {
    guard currentURL != url else { return }
    currentURL = url
    task?.cancel()
    task = nil
    guard let url else {
      cgImage = nil
      return
    }
    if let cached = ImageCache.shared.image(for: url) {
      cgImage = cached
      return
    }
    task = Task { @MainActor [weak self] in
      let img = await ImageCache.shared.load(url: url, maxPixelSize: 240)
      guard !Task.isCancelled, let self, self.currentURL == url else { return }
      self.cgImage = img
    }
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
