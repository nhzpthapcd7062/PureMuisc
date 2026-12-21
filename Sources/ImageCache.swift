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

  private var inFlight: [NSURL: Task<CGImage?, Never>] = [:]

  private init() {}

  func image(for url: URL) -> CGImage? {
    cache.object(forKey: url as NSURL)
  }

  func load(url: URL) async -> CGImage? {
    let key = url as NSURL
    if let cached = cache.object(forKey: key) {
      return cached
    }
    if let existing = inFlight[key] {
      return await existing.value
    }
    let imgSession = session
    let task = Task.detached(priority: .utility) { () -> CGImage? in
      guard let (data, resp) = try? await imgSession.data(from: url),
            (resp as? HTTPURLResponse).map({ (200..<300).contains($0.statusCode) }) ?? true else {
        return nil
      }
      return Self.decodeCGImage(from: data)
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

  private nonisolated static func decodeCGImage(from data: Data) -> CGImage? {
    guard let src = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
    let opts: [CFString: Any] = [
      kCGImageSourceShouldCache: true,
      kCGImageSourceShouldCacheImmediately: true
    ]
    return CGImageSourceCreateImageAtIndex(src, 0, opts as CFDictionary)
  }

  func clear() {
    for task in inFlight.values {
      task.cancel()
    }
    inFlight.removeAll()
    cache.removeAllObjects()
    session.flush(completionHandler: {})
  }
}

final class CachedCoverNSView: NSView {
  private var currentURL: URL?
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

  func configure(url: URL?, cornerRadius: CGFloat) {
    layer?.cornerRadius = cornerRadius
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
    loadTask = Task { @MainActor [weak self] in
      let img = await ImageCache.shared.load(url: url)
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

  func makeNSView(context: Context) -> CachedCoverNSView {
    let v = CachedCoverNSView()
    v.configure(url: url, cornerRadius: cornerRadius)
    return v
  }

  func updateNSView(_ nsView: CachedCoverNSView, context: Context) {
    nsView.configure(url: url, cornerRadius: cornerRadius)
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
      let img = await ImageCache.shared.load(url: url)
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
        Color(nsColor: .windowBackgroundColor)
        if let img = loader.cgImage {
          Image(decorative: img, scale: 1.0)
            .resizable()
            .scaledToFill()
            .frame(width: geo.size.width, height: geo.size.height)
            .scaleEffect(1.4)
            .saturation(1.55)
            .blur(radius: 76)
            .opacity(0.42)
            .animation(.easeInOut(duration: 0.6), value: url)
        }
        Rectangle()
          .fill(.ultraThinMaterial)
          .opacity(0.64)
      }
      .frame(width: geo.size.width, height: geo.size.height)
      .clipped()
    }
    .onAppear { loader.load(url: url) }
    .onChange(of: url) { _, newURL in loader.load(url: newURL) }
  }
}
