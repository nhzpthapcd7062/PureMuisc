import AppKit
import SwiftUI

@MainActor
final class ImageCache {
  static let shared = ImageCache()

  private let cache: NSCache<NSURL, NSImage> = {
    let c = NSCache<NSURL, NSImage>()
    c.totalCostLimit = 20 * 1024 * 1024 // 20 MB 上限，窗口销毁时清空
    return c
  }()

  private let session: URLSession = {
    let config = URLSessionConfiguration.ephemeral
    config.urlCache = nil
    config.timeoutIntervalForRequest = 10
    return URLSession(configuration: config)
  }()

  private var inFlight: [NSURL: Task<NSImage?, Never>] = [:]

  private init() {}

  func image(for url: URL) -> NSImage? {
    cache.object(forKey: url as NSURL)
  }

  func load(url: URL) async -> NSImage? {
    let key = url as NSURL
    if let cached = cache.object(forKey: key) {
      return cached
    }
    if let existing = inFlight[key] {
      return await existing.value
    }
    let imgSession = session
    let task = Task<NSImage?, Never> {
      guard let (data, resp) = try? await imgSession.data(from: url),
            (resp as? HTTPURLResponse).map({ (200..<300).contains($0.statusCode) }) ?? true,
            let img = NSImage(data: data) else {
        return nil
      }
      return img
    }
    inFlight[key] = task
    let img = await task.value
    inFlight.removeValue(forKey: key)
    if let img {
      let cost = Int(img.size.width * img.size.height * 4)
      cache.setObject(img, forKey: key, cost: max(cost, 4096))
    }
    return img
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
    if let cached = ImageCache.shared.image(for: url) {
      layer?.contents = cached
      return
    }
    layer?.contents = nil
    loadTask = Task { @MainActor [weak self] in
      let img = await ImageCache.shared.load(url: url)
      guard !Task.isCancelled, let self, self.currentURL == url else { return }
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
