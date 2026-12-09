import AppKit
import SwiftUI

enum MainTab: String, CaseIterable {
  case favorites = "我喜欢"
  case search = "搜索结果"
}

@MainActor
final class ContentUIState: ObservableObject {
  @Published var selectedTab: MainTab = {
    if let raw = UserDefaults.standard.string(forKey: "puremusic.selectedTab"),
       let tab = MainTab(rawValue: raw) {
      return tab
    }
    return .favorites
  }() {
    didSet {
      UserDefaults.standard.set(selectedTab.rawValue, forKey: "puremusic.selectedTab")
    }
  }
  @Published var searchText: String = ""
  @Published var showSearchBar: Bool = false
  @Published var isSearching: Bool = false
  @Published var showQueueDrawer: Bool = false
  @Published var showLyricDrawer: Bool = false
  @Published var hoveredQueueSongId: Int? = nil
  @Published var showVolumePopover: Bool = false
  @Published var showQualityPopover: Bool = false
  @Published var showPlayModePopover: Bool = false
  @Published var showLoginSheet: Bool = false
  @Published var cookieInput: String = ""
  @Published var loginError: String = ""
  @Published var isLoggingIn: Bool = false
  @Published var draggingProgress: Double? = nil
  private var volumeHoverTask: Task<Void, Never>?
  private var qualityHoverTask: Task<Void, Never>?
  private var playModeHoverTask: Task<Void, Never>?

  func setVolumeHover(_ hovering: Bool) {
    volumeHoverTask?.cancel()
    volumeHoverTask = nil
    if hovering {
      guard !showVolumePopover else { return }
      volumeHoverTask = Task { @MainActor [weak self] in
        try? await Task.sleep(nanoseconds: 300_000_000)
        guard !Task.isCancelled else { return }
        self?.showVolumePopover = true
      }
    } else {
      guard showVolumePopover else { return }
      volumeHoverTask = Task { @MainActor [weak self] in
        try? await Task.sleep(nanoseconds: 180_000_000)
        guard !Task.isCancelled else { return }
        self?.showVolumePopover = false
      }
    }
  }

  func setQualityHover(_ hovering: Bool) {
    qualityHoverTask?.cancel()
    qualityHoverTask = nil
    if hovering {
      guard !showQualityPopover else { return }
      qualityHoverTask = Task { @MainActor [weak self] in
        try? await Task.sleep(nanoseconds: 300_000_000)
        guard !Task.isCancelled else { return }
        self?.showQualityPopover = true
      }
    } else {
      guard showQualityPopover else { return }
      qualityHoverTask = Task { @MainActor [weak self] in
        try? await Task.sleep(nanoseconds: 180_000_000)
        guard !Task.isCancelled else { return }
        self?.showQualityPopover = false
      }
    }
  }

  func setPlayModeHover(_ hovering: Bool) {
    playModeHoverTask?.cancel()
    playModeHoverTask = nil
    if hovering {
      guard !showPlayModePopover else { return }
      playModeHoverTask = Task { @MainActor [weak self] in
        try? await Task.sleep(nanoseconds: 300_000_000)
        guard !Task.isCancelled else { return }
        self?.showPlayModePopover = true
      }
    } else {
      guard showPlayModePopover else { return }
      playModeHoverTask = Task { @MainActor [weak self] in
        try? await Task.sleep(nanoseconds: 180_000_000)
        guard !Task.isCancelled else { return }
        self?.showPlayModePopover = false
      }
    }
  }
}

struct ContentView: View {
  @ObservedObject var engine: PlayerStore
  @ObservedObject var ui: ContentUIState

  var body: some View {
    VStack(spacing: 0) {
      ZStack(alignment: .trailing) {
        VStack(spacing: 0) {
          topBar
          Divider()
          mainListArea
        }
        .zIndex(0)

        if ui.showLyricDrawer {
          lyricDrawer
            .zIndex(1)
            .transition(.move(edge: .bottom))
        }
        if ui.showQueueDrawer {
          queueDrawer
            .zIndex(2)
            .transition(.move(edge: .trailing).combined(with: .opacity))
        }
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity)
      .clipped()
      .zIndex(0)
      .animation(.easeOut(duration: 0.2), value: ui.showQueueDrawer)
      .animation(.easeOut(duration: 0.22), value: ui.showLyricDrawer)

      bottomPlayBar
        .zIndex(10)
    }
    .ignoresSafeArea(.container, edges: .top)
    .frame(minWidth: 760, minHeight: 520)
    .sheet(isPresented: $ui.showLoginSheet) {
      loginSheet
        .interactiveDismissDisabled(true)
    }
  }

  private var topBar: some View {
    HStack(spacing: 6) {
      Spacer(minLength: 8)

      HStack(spacing: 6) {
        if ui.showSearchBar {
          TextField("搜索歌曲或歌手...", text: $ui.searchText)
            .textFieldStyle(.plain)
            .autocorrectionDisabled(true)
            .font(.system(size: 12))
            .onSubmit {
              runSearch()
            }
          if !ui.searchText.isEmpty {
            Button {
              ui.searchText = ""
            } label: {
              AppIcon(glyph: .closeCircle, size: 13)
                .foregroundStyle(.secondary)
                .frame(width: 18, height: 18)
            }
            .buttonStyle(.plain)
            .overlay {
              TitlebarActionOverlay(isEnabled: !ui.showLyricDrawer) {
                ui.searchText = ""
              }
            }
          }
        }

        Button {
          if ui.selectedTab == .search && ui.showSearchBar && ui.searchText.isEmpty {
            ui.showSearchBar = false
          } else {
            ui.selectedTab = .search
            ui.showSearchBar = true
          }
        } label: {
          AppIcon(glyph: .search, size: 15)
            .foregroundStyle(ui.selectedTab == .search ? Color.primary : Color.secondary)
            .frame(width: 24, height: 24)
        }
        .buttonStyle(.plain)
        .overlay {
          TitlebarActionOverlay(isEnabled: !ui.showLyricDrawer) {
            if ui.selectedTab == .search && ui.showSearchBar && ui.searchText.isEmpty {
              ui.showSearchBar = false
            } else {
              ui.selectedTab = .search
              ui.showSearchBar = true
            }
          }
        }
        .help("搜索")
      }
      .padding(.leading, ui.showSearchBar ? 10 : 2)
      .padding(.trailing, 2)
      .frame(width: ui.showSearchBar ? 240 : 28, height: 24, alignment: .trailing)
      .background(
        ui.showSearchBar
          ? Color(nsColor: .controlBackgroundColor)
          : (ui.selectedTab == .search ? Color.primary.opacity(0.08) : Color.clear)
      )
      .clipShape(Capsule())
      .overlay(
        Capsule().stroke(
          ui.showSearchBar ? Color.primary.opacity(0.12) : Color.clear,
          lineWidth: 1
        )
      )

      Button {
        ui.selectedTab = .favorites
        ui.showSearchBar = false
      } label: {
        AppIcon(glyph: ui.selectedTab == .favorites ? .heartFill : .heartLine, size: 16)
          .foregroundStyle(ui.selectedTab == .favorites ? Color.red : Color.secondary)
          .frame(width: 28, height: 24)
          .background(ui.selectedTab == .favorites ? Color.primary.opacity(0.08) : Color.clear)
          .clipShape(Capsule())
      }
      .buttonStyle(.plain)
      .overlay {
        TitlebarActionOverlay(isEnabled: !ui.showLyricDrawer) {
          ui.selectedTab = .favorites
          ui.showSearchBar = false
        }
      }
      .help("我喜欢")

      Button {
        ui.cookieInput = engine.savedCookieText()
        ui.loginError = ""
        ui.showLoginSheet = true
      } label: {
        AppIcon(glyph: engine.user == nil ? .user : .userFill, size: 15)
          .foregroundStyle(engine.user == nil ? Color.secondary : Color.green)
          .frame(width: 28, height: 24)
          .background(Color.primary.opacity(0.06))
          .clipShape(Capsule())
      }
      .buttonStyle(.plain)
      .overlay {
        TitlebarActionOverlay(isEnabled: !ui.showLyricDrawer) {
          ui.cookieInput = engine.savedCookieText()
          ui.loginError = ""
          ui.showLoginSheet = true
        }
      }
      .help(engine.user.map { "已登录：\($0.nickname)" } ?? "Cookie 登录")
    }
    .animation(.easeOut(duration: 0.18), value: ui.showSearchBar)
    .padding(.leading, 84)
    .padding(.trailing, 12)
    .padding(.top, 3)
    .padding(.bottom, 5)
  }

  private var displayedSongs: [Song] {
    switch ui.selectedTab {
    case .favorites: return engine.favoriteSongs
    case .search: return engine.searchResults
    }
  }

  private var mainListArea: some View {
    VStack(spacing: 0) {
      if !engine.statusMessage.isEmpty {
        HStack {
          Text(engine.statusMessage)
            .font(.system(size: 12))
            .foregroundStyle(.orange)
          Spacer()
          Button {
            engine.clearStatus()
          } label: {
            AppIcon(glyph: .close, size: 13)
              .foregroundStyle(.secondary)
          }
          .buttonStyle(.plain)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(Color.orange.opacity(0.08))
      }

      if ui.isSearching {
        ProgressView()
          .frame(maxWidth: .infinity, maxHeight: .infinity)
      } else if displayedSongs.isEmpty {
        emptyState
      } else {
        GeometryReader { geo in
          ScrollView(showsIndicators: false) {
            LazyVStack(spacing: 2) {
              ForEach(displayedSongs) { song in
                SongRow(
                  song: song,
                  isCurrent: engine.currentSong?.id == song.id,
                  isLiked: engine.isLiked(song.id),
                  onPlay: { engine.play(song: song, in: displayedSongs) },
                  onToggleLike: { engine.toggleLike(song) }
                )
              }
            }
            .padding(.horizontal, 4)
            .padding(.vertical, 6)
            .frame(width: geo.size.width)
            .background(HideScrollbarsAnchor())
          }
          .scrollIndicators(.hidden)
          .clipped()
        }
      }
    }
  }

  private var emptyState: some View {
    VStack(spacing: 8) {
      AppIcon(glyph: ui.selectedTab == .search ? .search : .music, size: 32)
        .foregroundStyle(.secondary.opacity(0.45))
      if ui.selectedTab == .search {
        Text("输入关键词后按回车搜索")
          .font(.system(size: 13))
          .foregroundStyle(.secondary)
      } else if engine.user == nil {
        Text("点击右上角通过网易云 Cookie 登录")
          .font(.system(size: 13))
          .foregroundStyle(.secondary)
      } else {
        Text("暂无歌曲")
          .font(.system(size: 13))
          .foregroundStyle(.secondary)
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
  }

  private var queueDrawer: some View {
    VStack(spacing: 0) {
      HStack(spacing: 6) {
        Text("播放列表")
          .font(.system(size: 13, weight: .semibold))
        Text("\(engine.queue.count)")
          .font(.system(size: 10.5, weight: .medium, design: .monospaced))
          .foregroundStyle(.secondary)
          .padding(.horizontal, 6)
          .padding(.vertical, 1.5)
          .background(Color.primary.opacity(0.06))
          .clipShape(Capsule())
        Spacer()
        if !engine.queue.isEmpty {
          Button {
            engine.clearQueue()
          } label: {
            AppIcon(glyph: .delete, size: 14)
              .foregroundStyle(.secondary)
              .frame(width: 22, height: 22)
              .contentShape(Circle())
          }
          .buttonStyle(.plain)
          .help("清空列表")
        }
        Button {
          ui.showQueueDrawer = false
        } label: {
          AppIcon(glyph: .close, size: 13)
            .foregroundStyle(.secondary)
            .frame(width: 22, height: 22)
            .background(Color.primary.opacity(0.06))
            .clipShape(Circle())
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .keyboardShortcut(.cancelAction)
      }
      .padding(.horizontal, 12)
      .padding(.vertical, 9)

      Divider()
        .opacity(0.5)

      if engine.queue.isEmpty {
        VStack(spacing: 6) {
          AppIcon(glyph: .music, size: 24)
            .foregroundStyle(.secondary.opacity(0.4))
          Text("播放列表为空")
            .font(.system(size: 12))
            .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
      } else {
        ScrollViewReader { proxy in
          ScrollView(showsIndicators: false) {
            LazyVStack(spacing: 2) {
              ForEach(engine.queue) { song in
                let isCurrent = engine.currentSong?.id == song.id
                let isHovered = ui.hoveredQueueSongId == song.id
                HStack(spacing: 8) {
                  ZStack {
                    Color.primary.opacity(0.07)
                    CachedCoverView(url: song.coverThumbURL, cornerRadius: 6)
                    if isCurrent {
                      Color.black.opacity(0.35)
                      AppIcon(glyph: engine.isPlaying ? .pause : .play, size: 13)
                        .foregroundStyle(.white)
                    }
                  }
                  .frame(width: 34, height: 34)
                  .clipShape(RoundedRectangle(cornerRadius: 6))

                  VStack(alignment: .leading, spacing: 2) {
                    Text(song.name)
                      .font(.system(size: 12.5, weight: isCurrent ? .semibold : .regular))
                      .foregroundStyle(isCurrent ? Color.accentColor : Color.primary)
                      .lineLimit(1)
                    Text(song.artist)
                      .font(.system(size: 11))
                      .foregroundStyle(.secondary)
                      .lineLimit(1)
                  }

                  Spacer(minLength: 6)

                  if isHovered {
                    Button {
                      engine.removeFromQueue(song: song)
                    } label: {
                      AppIcon(glyph: .close, size: 12)
                        .foregroundStyle(.secondary)
                        .frame(width: 22, height: 22)
                        .background(Color.primary.opacity(0.07))
                        .clipShape(Circle())
                        .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .help("从列表移除")
                  } else {
                    Text(formatTime(song.durationSec))
                      .font(.system(size: 10.5, design: .monospaced))
                      .foregroundStyle(.secondary.opacity(0.7))
                  }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .background(
                  isCurrent
                    ? Color.accentColor.opacity(0.12)
                    : (isHovered ? Color.primary.opacity(0.05) : Color.clear)
                )
                .clipShape(RoundedRectangle(cornerRadius: 8))
                .contentShape(Rectangle())
                .onHover { hovering in
                  if hovering {
                    ui.hoveredQueueSongId = song.id
                  } else if ui.hoveredQueueSongId == song.id {
                    ui.hoveredQueueSongId = nil
                  }
                }
                .onTapGesture {
                  engine.play(song: song)
                }
                .id(song.id)
              }
            }
            .padding(6)
            .background(HideScrollbarsAnchor())
          }
          .scrollIndicators(.hidden)
          .clipped()
          .onAppear {
            if let currentId = engine.currentSong?.id {
              proxy.scrollTo(currentId, anchor: .center)
            }
          }
        }
      }
    }
    .frame(width: 320)
    .frame(maxHeight: .infinity)
    .background(.ultraThickMaterial)
    .clipShape(RoundedRectangle(cornerRadius: 12))
    .overlay(
      RoundedRectangle(cornerRadius: 12)
        .stroke(Color.primary.opacity(0.12), lineWidth: 1)
    )
    .shadow(color: .black.opacity(0.24), radius: 16, x: 0, y: 4)
    .padding(.top, 38)
    .padding(.trailing, 10)
    .padding(.bottom, 10)
  }

  private var lyricDrawer: some View {
    VStack(spacing: 0) {
      HStack {
        Spacer()
        Button {
          ui.showLyricDrawer = false
        } label: {
          AppIcon(glyph: .close, size: 15)
            .foregroundStyle(.secondary)
            .frame(width: 24, height: 24)
            .background(Color.primary.opacity(0.06))
            .clipShape(Circle())
        }
        .buttonStyle(.plain)
        .overlay {
          TitlebarActionOverlay {
            ui.showLyricDrawer = false
          }
        }
        .keyboardShortcut(.cancelAction)
      }
      .padding(.leading, 84)
      .padding(.trailing, 12)
      .padding(.top, 3)
      .padding(.bottom, 5)

      HStack(spacing: 12) {
        VStack(spacing: 10) {
          ZStack {
            Color.primary.opacity(0.08)
            AppIcon(glyph: .music, size: 48).foregroundStyle(.secondary.opacity(0.5))
            CachedCoverView(url: engine.currentSong?.coverLargeURL, cornerRadius: 14)
          }
          .frame(width: 220, height: 220)
          .clipShape(RoundedRectangle(cornerRadius: 14))
          .shadow(color: .black.opacity(0.18), radius: 14, y: 6)

          Text(engine.currentSong?.name ?? "未播放")
            .font(.system(size: 15, weight: .semibold))
            .lineLimit(2)
            .multilineTextAlignment(.center)
          Text(engine.currentSong?.artist ?? "")
            .font(.system(size: 12))
            .foregroundStyle(.secondary)
            .lineLimit(1)
        }
        .frame(width: 260)
        .padding(12)

        Group {
          if engine.isLoadingLyrics {
            ProgressView()
              .frame(maxWidth: .infinity, maxHeight: .infinity)
          } else if engine.lyrics.isEmpty {
            Text("暂无歌词")
              .font(.system(size: 14))
              .foregroundStyle(.secondary)
              .frame(maxWidth: .infinity, maxHeight: .infinity)
          } else {
            ScrollViewReader { proxy in
              ScrollView(showsIndicators: false) {
                LazyVStack(alignment: .leading, spacing: 14) {
                  Color.clear.frame(height: 80)
                  ForEach(engine.lyrics) { line in
                    let active = line.id == engine.currentLyricIndex
                    VStack(alignment: .leading, spacing: 3) {
                      Text(line.text)
                        .font(.system(size: active ? 18 : 15, weight: active ? .semibold : .regular))
                        .foregroundStyle(active ? Color.primary : Color.secondary.opacity(0.65))
                      if !line.translation.isEmpty {
                        Text(line.translation)
                          .font(.system(size: active ? 13 : 12))
                          .foregroundStyle(active ? Color.secondary : Color.secondary.opacity(0.45))
                      }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                    .onTapGesture {
                      engine.seek(to: line.time)
                    }
                    .id(line.id)
                  }
                  Color.clear.frame(height: 120)
                }
                .padding(.horizontal, 12)
              }
              .scrollIndicators(.hidden)
              .onChange(of: engine.currentLyricIndex) { _, newIdx in
                guard newIdx >= 0 else { return }
                withAnimation(.easeOut(duration: 0.25)) {
                  proxy.scrollTo(newIdx, anchor: .center)
                }
              }
              .onAppear {
                if engine.currentLyricIndex >= 0 {
                  proxy.scrollTo(engine.currentLyricIndex, anchor: .center)
                }
              }
            }
          }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .clipped()
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .background(Color(nsColor: .windowBackgroundColor))
  }

  private var bottomPlayBar: some View {
    VStack(spacing: 0) {
      GeometryReader { geo in
        let progress = engine.duration > 0 ? min(max(engine.currentTime / engine.duration, 0), 1) : 0
        let displayedProgress = ui.draggingProgress ?? progress
        ZStack(alignment: .leading) {
          Rectangle().fill(Color.primary.opacity(0.08))
          Rectangle().fill(Color.accentColor)
            .frame(width: geo.size.width * displayedProgress)
        }
        .contentShape(Rectangle())
        .gesture(
          DragGesture(minimumDistance: 0)
            .onChanged { value in
              guard engine.duration > 0 else { return }
              ui.draggingProgress = min(max(value.location.x / max(geo.size.width, 1), 0), 1)
            }
            .onEnded { value in
              guard engine.duration > 0 else {
                ui.draggingProgress = nil
                return
              }
              let ratio = min(max(value.location.x / max(geo.size.width, 1), 0), 1)
              ui.draggingProgress = nil
              engine.seek(to: ratio * engine.duration)
            }
        )
      }
      .frame(height: 4)

      HStack {
        let previewTime = ui.draggingProgress.map { $0 * engine.duration } ?? engine.currentTime
        Text(engine.duration > 0 ? formatTime(previewTime) : "00:00")
        Spacer()
        Text(engine.duration > 0 ? formatTime(engine.duration) : "00:00")
      }
      .font(.system(size: 10, design: .monospaced))
      .foregroundStyle(.secondary)
      .padding(.horizontal, 12)
      .padding(.top, 4)

      HStack(spacing: 12) {
        HStack(spacing: 10) {
          ZStack {
            Color.primary.opacity(0.08)
            AppIcon(glyph: .music, size: 18).foregroundStyle(.secondary)
            CachedCoverView(url: engine.currentSong?.coverThumbURL, cornerRadius: 8)
          }
          .frame(width: 44, height: 44)
          .clipShape(RoundedRectangle(cornerRadius: 8))

          VStack(alignment: .leading, spacing: 3) {
            Text(engine.currentSong?.name ?? "未播放")
              .font(.system(size: 13, weight: .medium))
              .lineLimit(1)
            Text(engine.currentSong?.artist ?? "PureMusic")
              .font(.system(size: 11))
              .foregroundStyle(.secondary)
              .lineLimit(1)
          }
        }
        .frame(width: 240, alignment: .leading)
        .contentShape(Rectangle())
        .onTapGesture {
          guard engine.currentSong != nil else { return }
          ui.showLyricDrawer.toggle()
        }
        .help("展开 / 收起歌词")

        Spacer()

        HStack(spacing: 16) {
          Button { engine.prev() } label: {
            AppIcon(glyph: .prev, size: 22)
              .frame(width: 32, height: 32)
          }
          .buttonStyle(.plain)

          Button { engine.togglePlay() } label: {
            ZStack {
              if engine.isLoadingSong {
                ProgressView().controlSize(.small)
              } else {
                AppIcon(glyph: engine.isPlaying ? .pause : .play, size: 28)
              }
            }
            .frame(width: 36, height: 36)
          }
          .buttonStyle(.plain)

          Button { engine.next() } label: {
            AppIcon(glyph: .next, size: 22)
              .frame(width: 32, height: 32)
          }
          .buttonStyle(.plain)

          Button {
            engine.toggleMute()
          } label: {
            Image(systemName: engine.volume == 0 ? "speaker.slash.fill" : (engine.volume < 0.5 ? "speaker.wave.1.fill" : "speaker.wave.2.fill"))
              .font(.system(size: 15, weight: .medium))
              .foregroundStyle(.primary.opacity(0.85))
              .frame(width: 28, height: 28)
              .contentShape(Rectangle())
          }
          .buttonStyle(.plain)
          .onHover { ui.setVolumeHover($0) }
          .overlay(alignment: .bottom) {
            if ui.showVolumePopover {
              volumePopover
                .offset(y: -34)
                .transition(.opacity.combined(with: .scale(scale: 0.92, anchor: .bottom)))
            }
          }
          .animation(.easeOut(duration: 0.14), value: ui.showVolumePopover)
        }

        Spacer()

        HStack(spacing: 10) {
          Text((engine.actualQuality ?? engine.quality).label)
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(.primary.opacity(0.85))
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .overlay(
              RoundedRectangle(cornerRadius: 4)
                .stroke(Color.primary.opacity(0.25), lineWidth: 1)
            )
            .contentShape(Rectangle())
            .onTapGesture {
              ui.showQualityPopover.toggle()
            }
            .onHover { ui.setQualityHover($0) }
            .overlay(alignment: .bottom) {
              if ui.showQualityPopover {
                qualityPopover
                  .offset(y: -30)
                  .transition(.opacity.combined(with: .scale(scale: 0.92, anchor: .bottom)))
              }
            }
            .animation(.easeOut(duration: 0.14), value: ui.showQualityPopover)

          Button {
            engine.playMode = engine.playMode.next()
          } label: {
            AppIcon(glyph: playModeGlyph(engine.playMode), size: 19)
              .foregroundStyle(.primary.opacity(0.8))
              .frame(width: 24, height: 24)
              .contentShape(Rectangle())
          }
          .buttonStyle(.plain)
          .onHover { ui.setPlayModeHover($0) }
          .overlay(alignment: .bottom) {
            if ui.showPlayModePopover {
              playModePopover
                .offset(y: -30)
                .transition(.opacity.combined(with: .scale(scale: 0.92, anchor: .bottom)))
            }
          }
          .animation(.easeOut(duration: 0.14), value: ui.showPlayModePopover)

          if let current = engine.currentSong {
            Button {
              engine.toggleLike(current)
            } label: {
              AppIcon(glyph: engine.isLiked(current.id) ? .heartFill : .heartLine, size: 19)
                .foregroundStyle(engine.isLiked(current.id) ? Color.red : Color.primary.opacity(0.8))
                .frame(width: 24, height: 24)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
          }

          Button {
            ui.showQueueDrawer.toggle()
          } label: {
            AppIcon(glyph: .list, size: 19)
              .foregroundStyle(ui.showQueueDrawer ? Color.green : Color.primary.opacity(0.8))
              .frame(width: 24, height: 24)
              .contentShape(Rectangle())
          }
          .buttonStyle(.plain)
          .help("播放列表")
        }
        .frame(width: 200, alignment: .trailing)
      }
      .padding(.horizontal, 12)
      .frame(height: 68)
    }
    .background(Color(nsColor: .windowBackgroundColor))
  }

  private var volumePopover: some View {
    VStack(spacing: 8) {
      Text("\(Int(round(engine.volume * 100)))")
        .font(.system(size: 10, weight: .medium, design: .monospaced))
        .foregroundStyle(.secondary)

      GeometryReader { geo in
        let h = geo.size.height
        let ratio = CGFloat(min(max(engine.volume, 0), 1))
        let fillH = h * ratio
        ZStack(alignment: .bottom) {
          Capsule()
            .fill(Color.primary.opacity(0.14))
            .frame(width: 4)
          Capsule()
            .fill(Color.accentColor)
            .frame(width: 4, height: fillH)
          Circle()
            .fill(Color.white)
            .frame(width: 12, height: 12)
            .shadow(color: .black.opacity(0.25), radius: 2, y: 1)
            .offset(y: -(fillH - 6))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .contentShape(Rectangle())
        .gesture(
          DragGesture(minimumDistance: 0)
            .onChanged { value in
              let next = 1.0 - (value.location.y / max(h, 1))
              engine.volume = Float(min(max(next, 0), 1))
            }
        )
      }
      .frame(width: 20, height: 84)
    }
    .padding(.vertical, 10)
    .frame(width: 34)
    .background(.ultraThickMaterial)
    .clipShape(Capsule())
    .overlay(
      Capsule()
        .stroke(Color.primary.opacity(0.14), lineWidth: 1)
    )
    .shadow(color: .black.opacity(0.24), radius: 10, y: 4)
    .onHover { ui.setVolumeHover($0) }
  }

  private var qualityPopover: some View {
    VStack(spacing: 2) {
      ForEach(Array(AudioQuality.allCases.reversed())) { q in
        let selected = engine.quality == q
        Button {
          engine.setQuality(q)
          ui.showQualityPopover = false
        } label: {
          Text(q.label)
            .font(.system(size: 11.5, weight: selected ? .semibold : .regular))
            .foregroundStyle(selected ? Color.accentColor : Color.primary.opacity(0.85))
            .frame(maxWidth: .infinity)
            .padding(.vertical, 5)
            .background(selected ? Color.accentColor.opacity(0.14) : Color.clear)
            .clipShape(RoundedRectangle(cornerRadius: 7))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
      }
    }
    .padding(5)
    .frame(width: 64)
    .background(.ultraThickMaterial)
    .clipShape(RoundedRectangle(cornerRadius: 12))
    .overlay(
      RoundedRectangle(cornerRadius: 12)
        .stroke(Color.primary.opacity(0.14), lineWidth: 1)
    )
    .shadow(color: .black.opacity(0.24), radius: 10, y: 4)
    .onHover { ui.setQualityHover($0) }
  }

  private var playModePopover: some View {
    VStack(spacing: 2) {
      ForEach(PlayMode.allCases, id: \.self) { mode in
        let selected = engine.playMode == mode
        Button {
          engine.playMode = mode
          ui.showPlayModePopover = false
        } label: {
          HStack(spacing: 6) {
            AppIcon(glyph: playModeGlyph(mode), size: 14)
            Text(mode.rawValue)
              .font(.system(size: 11.5, weight: selected ? .semibold : .regular))
          }
          .foregroundStyle(selected ? Color.accentColor : Color.primary.opacity(0.85))
          .frame(maxWidth: .infinity, alignment: .leading)
          .padding(.horizontal, 8)
          .padding(.vertical, 5)
          .background(selected ? Color.accentColor.opacity(0.14) : Color.clear)
          .clipShape(RoundedRectangle(cornerRadius: 7))
          .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
      }
    }
    .padding(5)
    .frame(width: 96)
    .background(.ultraThickMaterial)
    .clipShape(RoundedRectangle(cornerRadius: 12))
    .overlay(
      RoundedRectangle(cornerRadius: 12)
        .stroke(Color.primary.opacity(0.14), lineWidth: 1)
    )
    .shadow(color: .black.opacity(0.24), radius: 10, y: 4)
    .onHover { ui.setPlayModeHover($0) }
  }

  private var loginSheet: some View {
    VStack(alignment: .leading, spacing: 10) {
      HStack {
        Text(engine.user == nil ? "Cookie 登录网易云" : "账号管理")
          .font(.system(size: 15, weight: .semibold))
        Spacer()
        Button {
          ui.showLoginSheet = false
        } label: {
          AppIcon(glyph: .close, size: 17)
            .foregroundStyle(.secondary)
            .frame(width: 24, height: 24)
        }
        .buttonStyle(.plain)
      }

      if let user = engine.user {
        HStack {
          Text("已登录：\(user.nickname) (UID: \(user.uid))")
            .font(.system(size: 12))
          Spacer()
          Button("退出登录", role: .destructive) {
            engine.logout()
            ui.cookieInput = ""
          }
        }
      }

      HStack {
        Text("粘贴网易云 MUSIC_U 值或完整 Cookie：")
          .font(.system(size: 12))
          .foregroundStyle(.secondary)
        Spacer()
        Button("从剪贴板粘贴") {
          if let text = NSPasteboard.general.string(forType: .string) {
            ui.cookieInput = text
          }
        }
        .font(.system(size: 11))
        .buttonStyle(.link)
      }

      TextEditor(text: $ui.cookieInput)
        .autocorrectionDisabled(true)
        .font(.system(size: 11, design: .monospaced))
        .frame(height: 96)
        .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.primary.opacity(0.15)))

      if !ui.loginError.isEmpty {
        Text(ui.loginError)
          .font(.system(size: 11))
          .foregroundStyle(.red)
      }

      HStack {
        Spacer()
        Button(ui.isLoggingIn ? "验证中..." : "保存并登录") {
          ui.isLoggingIn = true
          ui.loginError = ""
          Task {
            let ok = await engine.loginWithCookie(ui.cookieInput)
            ui.isLoggingIn = false
            if ok {
              ui.showLoginSheet = false
            } else {
              ui.loginError = "验证失败，请检查 MUSIC_U 是否有效"
            }
          }
        }
        .buttonStyle(.borderedProminent)
        .disabled(ui.isLoggingIn || ui.cookieInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
      }
    }
    .padding(12)
    .frame(width: 440)
  }

  private func playModeGlyph(_ mode: PlayMode) -> IconGlyph {
    switch mode {
    case .sequence: return .repeatAll
    case .loopOne: return .repeatOne
    case .shuffle: return .shuffle
    }
  }

  private func runSearch() {
    let kw = ui.searchText.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !kw.isEmpty else { return }
    ui.selectedTab = .search
    ui.isSearching = true
    Task {
      await engine.search(kw)
      ui.isSearching = false
    }
  }
}

private struct SongRow: View {
  let song: Song
  let isCurrent: Bool
  let isLiked: Bool
  let onPlay: () -> Void
  let onToggleLike: () -> Void

  var body: some View {
    HStack(spacing: 10) {
      ZStack {
        Color.primary.opacity(0.06)
        CachedCoverView(url: song.coverThumbURL, cornerRadius: 6)
      }
      .frame(width: 38, height: 38)
      .clipShape(RoundedRectangle(cornerRadius: 6))

      VStack(alignment: .leading, spacing: 2) {
        Text(song.name)
          .font(.system(size: 13, weight: isCurrent ? .semibold : .regular))
          .foregroundStyle(isCurrent ? Color.accentColor : Color.primary)
          .lineLimit(1)
        Text("\(song.artist) · \(song.album)")
          .font(.system(size: 11))
          .foregroundStyle(.secondary)
          .lineLimit(1)
      }

      Spacer(minLength: 8)

      HStack(spacing: 0) {
        Button(action: onToggleLike) {
          AppIcon(glyph: isLiked ? .heartFill : .heartLine, size: 16)
            .foregroundStyle(isLiked ? .red : .secondary)
            .frame(width: 28, height: 24)
        }
        .buttonStyle(.plain)

        Text(formatTime(song.durationSec))
          .font(.system(size: 10.5, design: .monospaced))
          .foregroundStyle(.secondary)
          .frame(width: 34, alignment: .trailing)
      }
    }
    .padding(.horizontal, 8)
    .padding(.vertical, 6)
    .background(isCurrent ? Color.accentColor.opacity(0.1) : Color.clear)
    .clipShape(RoundedRectangle(cornerRadius: 8))
    .contentShape(Rectangle())
    .onTapGesture(perform: onPlay)
  }
}

private final class HideScrollbarsNSView: NSView {
  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    hideEnclosingScrollbars()
    DispatchQueue.main.async { [weak self] in
      self?.hideEnclosingScrollbars()
    }
  }

  override func layout() {
    super.layout()
    hideEnclosingScrollbars()
  }

  private func hideEnclosingScrollbars() {
    var cur: NSView? = superview
    while let v = cur {
      if let sv = v as? NSScrollView {
        var changed = false
        if sv.scrollerStyle != .overlay {
          sv.scrollerStyle = .overlay
          changed = true
        }
        if sv.hasVerticalScroller {
          sv.hasVerticalScroller = false
          changed = true
        }
        if sv.hasHorizontalScroller {
          sv.hasHorizontalScroller = false
          changed = true
        }
        sv.verticalScroller?.alphaValue = 0
        sv.verticalScroller?.isHidden = true
        sv.horizontalScroller?.alphaValue = 0
        sv.horizontalScroller?.isHidden = true
        if changed {
          sv.tile()
          sv.needsLayout = true
          sv.layoutSubtreeIfNeeded()
        }
        return
      }
      cur = v.superview
    }
  }
}

private struct HideScrollbarsAnchor: NSViewRepresentable {
  func makeNSView(context: Context) -> HideScrollbarsNSView { HideScrollbarsNSView() }
  func updateNSView(_ nsView: HideScrollbarsNSView, context: Context) {}
}
