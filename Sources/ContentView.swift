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
  @Published var hoveredSongId: Int? = nil
  @Published var hoveredQueueSongId: Int? = nil
  @Published var hoveredLyricId: Int? = nil
  @Published var hoveredControl: String? = nil
  @Published var isHoveringBottomCover: Bool = false
  @Published var showVolumePopover: Bool = false
  @Published var showQualityPopover: Bool = false
  @Published var showPlayModePopover: Bool = false
  @Published var showLoginSheet: Bool = false
  @Published var cookieInput: String = ""
  @Published var loginError: String = ""
  @Published var isLoggingIn: Bool = false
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

  func setHoveredControl(_ id: String, _ hovering: Bool) {
    if hovering {
      hoveredControl = id
    } else if hoveredControl == id {
      hoveredControl = nil
    }
  }
}

private struct PressScaleButtonStyle: ButtonStyle {
  func makeBody(configuration: Configuration) -> some View {
    configuration.label
      .scaleEffect(configuration.isPressed ? 0.92 : 1.0)
      .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
  }
}

struct ContentView: View {
  @ObservedObject var engine: PlayerStore
  @ObservedObject var ui: ContentUIState

  var body: some View {
    ZStack(alignment: .bottom) {
      VStack(spacing: 0) {
        ZStack(alignment: .trailing) {
          VStack(spacing: 0) {
            topBar
            Divider().opacity(0.45)
            mainListArea
          }
          .zIndex(0)

          if ui.showLyricDrawer {
            lyricDrawer
              .zIndex(1)
              .transition(.move(edge: .bottom).combined(with: .opacity))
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
        .animation(.spring(response: 0.28, dampingFraction: 0.88), value: ui.showQueueDrawer)
        .animation(.spring(response: 0.32, dampingFraction: 0.9), value: ui.showLyricDrawer)

        bottomPlayBar
          .zIndex(10)
      }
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
          toggleSearchBar()
        } label: {
          AppIcon(glyph: .search, size: 15)
            .foregroundStyle(ui.selectedTab == .search ? Color.primary : Color.secondary)
            .frame(width: 24, height: 24)
        }
        .buttonStyle(.plain)
        .overlay {
          TitlebarActionOverlay(isEnabled: !ui.showLyricDrawer) {
            toggleSearchBar()
          }
        }
        .help("搜索 (⌘F)")
      }
      .padding(.leading, ui.showSearchBar ? 10 : 2)
      .padding(.trailing, 2)
      .frame(width: ui.showSearchBar ? 240 : 28, height: 24, alignment: .trailing)
      .background(
        ui.showSearchBar
          ? Color(nsColor: .controlBackgroundColor)
          : (ui.selectedTab == .search
              ? Color.primary.opacity(0.09)
              : (ui.hoveredControl == "top.search" ? Color.primary.opacity(0.06) : Color.clear))
      )
      .clipShape(Capsule())
      .overlay(
        Capsule().stroke(
          ui.showSearchBar ? Color.primary.opacity(0.14) : Color.clear,
          lineWidth: 1
        )
      )
      .onHover { ui.setHoveredControl("top.search", $0) }

      Button {
        ui.selectedTab = .favorites
        ui.showSearchBar = false
      } label: {
        AppIcon(glyph: ui.selectedTab == .favorites ? .heartFill : .heartLine, size: 16)
          .foregroundStyle(ui.selectedTab == .favorites ? Color.red : Color.secondary)
          .frame(width: 28, height: 24)
          .background(
            ui.selectedTab == .favorites
              ? Color.primary.opacity(0.09)
              : (ui.hoveredControl == "top.fav" ? Color.primary.opacity(0.06) : Color.clear)
          )
          .clipShape(Capsule())
      }
      .buttonStyle(PressScaleButtonStyle())
      .onHover { ui.setHoveredControl("top.fav", $0) }
      .overlay {
        TitlebarActionOverlay(isEnabled: !ui.showLyricDrawer) {
          ui.selectedTab = .favorites
          ui.showSearchBar = false
        }
      }
      .help("我喜欢")

      Button {
        openLoginSheet()
      } label: {
        AppIcon(glyph: engine.user == nil ? .user : .userFill, size: 15)
          .foregroundStyle(engine.user == nil ? Color.secondary : Color.green)
          .frame(width: 28, height: 24)
          .background(
            ui.hoveredControl == "top.user"
              ? Color.primary.opacity(0.10)
              : Color.primary.opacity(0.05)
          )
          .clipShape(Capsule())
      }
      .buttonStyle(PressScaleButtonStyle())
      .onHover { ui.setHoveredControl("top.user", $0) }
      .overlay {
        TitlebarActionOverlay(isEnabled: !ui.showLyricDrawer) {
          openLoginSheet()
        }
      }
      .help(engine.user.map { "已登录：\($0.nickname)" } ?? "Cookie 登录")
    }
    .animation(.spring(response: 0.24, dampingFraction: 0.86), value: ui.showSearchBar)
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
            let source: PlaySource = ui.selectedTab == .favorites ? .favorites : .search
            LazyVStack(spacing: 2) {
              ForEach(displayedSongs) { song in
                let isCurrent = engine.currentSong?.id == song.id
                SongRow(
                  song: song,
                  isCurrent: isCurrent,
                  isPlaying: isCurrent && engine.isPlaying,
                  isLiked: engine.isLiked(song.id),
                  isHovered: ui.hoveredSongId == song.id,
                  onPlay: {
                    if isCurrent {
                      engine.togglePlay()
                    } else {
                      engine.play(song: song, source: source)
                    }
                  },
                  onToggleLike: { engine.toggleLike(song) },
                  onHoverChange: { hovering in
                    if hovering {
                      ui.hoveredSongId = song.id
                    } else if ui.hoveredSongId == song.id {
                      ui.hoveredSongId = nil
                    }
                  }
                )
                .equatable()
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
    VStack(spacing: 10) {
      AppIcon(glyph: ui.selectedTab == .search ? .search : .music, size: 34)
        .foregroundStyle(.secondary.opacity(0.38))
      if ui.selectedTab == .search {
        Text("输入关键词按回车搜索")
          .font(.system(size: 13))
          .foregroundStyle(.secondary)
      } else if engine.user == nil {
        Button {
          openLoginSheet()
        } label: {
          Text("登录网易云")
            .font(.system(size: 12.5, weight: .medium))
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(Color.accentColor.opacity(0.14))
            .foregroundStyle(Color.accentColor)
            .clipShape(Capsule())
        }
        .buttonStyle(PressScaleButtonStyle())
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
              .frame(width: 24, height: 24)
              .background(ui.hoveredControl == "queue.clear" ? Color.primary.opacity(0.08) : Color.clear)
              .clipShape(Circle())
              .contentShape(Circle())
          }
          .buttonStyle(PressScaleButtonStyle())
          .onHover { ui.setHoveredControl("queue.clear", $0) }
          .help("清空列表")
        }
        Button {
          ui.showQueueDrawer = false
        } label: {
          AppIcon(glyph: .close, size: 13)
            .foregroundStyle(.secondary)
            .frame(width: 24, height: 24)
            .background(
              ui.hoveredControl == "queue.close"
                ? Color.primary.opacity(0.12)
                : Color.primary.opacity(0.06)
            )
            .clipShape(Circle())
            .contentShape(Circle())
        }
        .buttonStyle(PressScaleButtonStyle())
        .onHover { ui.setHoveredControl("queue.close", $0) }
      }
      .padding(.horizontal, 12)
      .padding(.vertical, 9)

      Divider()
        .opacity(0.45)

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
                      Color.black.opacity(0.38)
                      EqualizerBarsView(isPlaying: engine.isPlaying)
                    } else if isHovered {
                      Color.black.opacity(0.35)
                      AppIcon(glyph: .play, size: 13)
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
                        .background(Color.primary.opacity(0.08))
                        .clipShape(Circle())
                        .contentShape(Circle())
                    }
                    .buttonStyle(PressScaleButtonStyle())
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
                    : (isHovered ? Color.primary.opacity(0.06) : Color.clear)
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
                  if isCurrent {
                    engine.togglePlay()
                  } else {
                    engine.play(song: song)
                  }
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
    .shadow(color: .black.opacity(0.24), radius: 18, x: 0, y: 6)
    .padding(.top, 38)
    .padding(.trailing, 10)
    .padding(.bottom, 10)
  }

  private var lyricDrawer: some View {
    ZStack {
      Color(nsColor: .windowBackgroundColor)

      if let bgURL = engine.currentSong?.coverThumbURL {
        CachedCoverView(url: bgURL, cornerRadius: 0)
          .scaleEffect(1.4)
          .blur(radius: 68)
          .opacity(0.26)
          .allowsHitTesting(false)
      }

      Rectangle()
        .fill(.regularMaterial)
        .opacity(0.84)
        .allowsHitTesting(false)

      VStack(spacing: 0) {
        HStack {
          Spacer()
          Button {
            ui.showLyricDrawer = false
          } label: {
            AppIcon(glyph: .close, size: 14)
              .foregroundStyle(.secondary)
              .frame(width: 24, height: 24)
              .background(
                ui.hoveredControl == "lyric.close"
                  ? Color.primary.opacity(0.14)
                  : Color.primary.opacity(0.07)
              )
              .clipShape(Circle())
          }
          .buttonStyle(PressScaleButtonStyle())
          .onHover { ui.setHoveredControl("lyric.close", $0) }
          .overlay {
            TitlebarActionOverlay {
              ui.showLyricDrawer = false
            }
          }
        }
        .padding(.leading, 84)
        .padding(.trailing, 12)
        .padding(.top, 3)
        .padding(.bottom, 5)

        HStack(spacing: 12) {
          VStack(spacing: 12) {
            ZStack {
              Color.primary.opacity(0.08)
              AppIcon(glyph: .music, size: 48).foregroundStyle(.secondary.opacity(0.45))
              CachedCoverView(url: engine.currentSong?.coverLargeURL, cornerRadius: 14)
            }
            .frame(width: 228, height: 228)
            .clipShape(RoundedRectangle(cornerRadius: 14))
            .overlay(
              RoundedRectangle(cornerRadius: 14)
                .stroke(Color.white.opacity(0.14), lineWidth: 0.5)
            )
            .scaleEffect(engine.isPlaying ? 1.0 : 0.93)
            .shadow(
              color: .black.opacity(engine.isPlaying ? 0.28 : 0.14),
              radius: engine.isPlaying ? 24 : 10,
              y: engine.isPlaying ? 12 : 4
            )
            .animation(.spring(response: 0.42, dampingFraction: 0.8), value: engine.isPlaying)

            VStack(spacing: 4) {
              Text(engine.currentSong?.name ?? "未播放")
                .font(.system(size: 16, weight: .semibold))
                .lineLimit(2)
                .multilineTextAlignment(.center)
              Text(engine.currentSong?.artist ?? "")
                .font(.system(size: 12.5))
                .foregroundStyle(.secondary)
                .lineLimit(1)
            }
            .padding(.horizontal, 8)
          }
          .frame(width: 280)
          .padding(12)

          LyricScrollView(
            clock: engine.clock,
            ui: ui,
            lyrics: engine.lyrics,
            isLoadingLyrics: engine.isLoadingLyrics,
            onSeek: { engine.seek(to: $0) }
          )
          .frame(maxWidth: .infinity, maxHeight: .infinity)
          .clipped()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .clipped()
  }

  private var bottomPlayBar: some View {
    VStack(spacing: 0) {
      PlaybackProgressBarView(clock: engine.clock) { seconds in
        engine.seek(to: seconds)
      }

      HStack(spacing: 12) {
        HStack(spacing: 10) {
          ZStack {
            Color.primary.opacity(0.08)
            AppIcon(glyph: .music, size: 18).foregroundStyle(.secondary)
            CachedCoverView(url: engine.currentSong?.coverThumbURL, cornerRadius: 8)
            if engine.currentSong != nil && ui.isHoveringBottomCover {
              Color.black.opacity(0.42)
              Image(systemName: ui.showLyricDrawer ? "chevron.down" : "chevron.up")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(.white)
                .transition(.opacity)
            }
          }
          .frame(width: 44, height: 44)
          .clipShape(RoundedRectangle(cornerRadius: 8))
          .overlay(
            RoundedRectangle(cornerRadius: 8)
              .stroke(Color.primary.opacity(0.08), lineWidth: 0.5)
          )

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
        .onHover { hovering in
          withAnimation(.easeOut(duration: 0.14)) {
            ui.isHoveringBottomCover = hovering
          }
        }
        .onTapGesture {
          guard engine.currentSong != nil else { return }
          ui.showLyricDrawer.toggle()
        }
        .help("歌词 (⌘L)")

        Spacer()

        HStack(spacing: 12) {
          Button { engine.prev() } label: {
            AppIcon(glyph: .prev, size: 20)
              .foregroundStyle(.primary.opacity(0.88))
              .frame(width: 32, height: 32)
              .background(ui.hoveredControl == "bar.prev" ? Color.primary.opacity(0.08) : Color.clear)
              .clipShape(Circle())
          }
          .buttonStyle(PressScaleButtonStyle())
          .onHover { ui.setHoveredControl("bar.prev", $0) }

          Button { engine.togglePlay() } label: {
            ZStack {
              Circle()
                .fill(
                  ui.hoveredControl == "bar.play"
                    ? Color.primary.opacity(0.15)
                    : Color.primary.opacity(0.09)
                )
              if engine.isLoadingSong {
                ProgressView().controlSize(.small)
              } else {
                AppIcon(glyph: engine.isPlaying ? .pause : .play, size: 22)
                  .foregroundStyle(.primary)
                  .offset(x: engine.isPlaying ? 0 : 1)
              }
            }
            .frame(width: 36, height: 36)
          }
          .buttonStyle(PressScaleButtonStyle())
          .onHover { ui.setHoveredControl("bar.play", $0) }

          Button { engine.next() } label: {
            AppIcon(glyph: .next, size: 20)
              .foregroundStyle(.primary.opacity(0.88))
              .frame(width: 32, height: 32)
              .background(ui.hoveredControl == "bar.next" ? Color.primary.opacity(0.08) : Color.clear)
              .clipShape(Circle())
          }
          .buttonStyle(PressScaleButtonStyle())
          .onHover { ui.setHoveredControl("bar.next", $0) }

          Button {
            engine.toggleMute()
          } label: {
            Image(systemName: engine.volume == 0 ? "speaker.slash.fill" : (engine.volume < 0.5 ? "speaker.wave.1.fill" : "speaker.wave.2.fill"))
              .font(.system(size: 14.5, weight: .medium))
              .foregroundStyle(.primary.opacity(0.82))
              .frame(width: 30, height: 30)
              .background(
                (ui.hoveredControl == "bar.vol" || ui.showVolumePopover)
                  ? Color.primary.opacity(0.08)
                  : Color.clear
              )
              .clipShape(Circle())
              .contentShape(Circle())
          }
          .buttonStyle(PressScaleButtonStyle())
          .onHover { hovering in
            ui.setHoveredControl("bar.vol", hovering)
            ui.setVolumeHover(hovering)
          }
          .overlay(alignment: .bottom) {
            if ui.showVolumePopover {
              volumePopover
                .offset(y: -36)
                .transition(.opacity.combined(with: .scale(scale: 0.92, anchor: .bottom)))
            }
          }
          .animation(.easeOut(duration: 0.14), value: ui.showVolumePopover)
        }

        Spacer()

        HStack(spacing: 8) {
          Text((engine.actualQuality ?? engine.quality).label)
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(.primary.opacity(0.85))
            .padding(.horizontal, 7)
            .padding(.vertical, 2.5)
            .background(
              (ui.hoveredControl == "bar.quality" || ui.showQualityPopover)
                ? Color.primary.opacity(0.08)
                : Color.clear
            )
            .clipShape(RoundedRectangle(cornerRadius: 5))
            .overlay(
              RoundedRectangle(cornerRadius: 5)
                .stroke(Color.primary.opacity(0.22), lineWidth: 1)
            )
            .contentShape(Rectangle())
            .onTapGesture {
              ui.showQualityPopover.toggle()
            }
            .onHover { hovering in
              ui.setHoveredControl("bar.quality", hovering)
              ui.setQualityHover(hovering)
            }
            .overlay(alignment: .bottom) {
              if ui.showQualityPopover {
                qualityPopover
                  .offset(y: -32)
                  .transition(.opacity.combined(with: .scale(scale: 0.92, anchor: .bottom)))
              }
            }
            .animation(.easeOut(duration: 0.14), value: ui.showQualityPopover)

          Button {
            engine.playMode = engine.playMode.next()
          } label: {
            AppIcon(glyph: playModeGlyph(engine.playMode), size: 18)
              .foregroundStyle(.primary.opacity(0.82))
              .frame(width: 28, height: 28)
              .background(
                (ui.hoveredControl == "bar.mode" || ui.showPlayModePopover)
                  ? Color.primary.opacity(0.08)
                  : Color.clear
              )
              .clipShape(Circle())
              .contentShape(Circle())
          }
          .buttonStyle(PressScaleButtonStyle())
          .onHover { hovering in
            ui.setHoveredControl("bar.mode", hovering)
            ui.setPlayModeHover(hovering)
          }
          .overlay(alignment: .bottom) {
            if ui.showPlayModePopover {
              playModePopover
                .offset(y: -32)
                .transition(.opacity.combined(with: .scale(scale: 0.92, anchor: .bottom)))
            }
          }
          .animation(.easeOut(duration: 0.14), value: ui.showPlayModePopover)

          if let current = engine.currentSong {
            Button {
              engine.toggleLike(current)
            } label: {
              AppIcon(glyph: engine.isLiked(current.id) ? .heartFill : .heartLine, size: 18)
                .foregroundStyle(engine.isLiked(current.id) ? Color.red : Color.primary.opacity(0.82))
                .frame(width: 28, height: 28)
                .background(ui.hoveredControl == "bar.like" ? Color.primary.opacity(0.08) : Color.clear)
                .clipShape(Circle())
                .contentShape(Circle())
            }
            .buttonStyle(PressScaleButtonStyle())
            .onHover { ui.setHoveredControl("bar.like", $0) }
          }

          Button {
            ui.showQueueDrawer.toggle()
          } label: {
            AppIcon(glyph: .list, size: 18)
              .foregroundStyle(ui.showQueueDrawer ? Color.accentColor : Color.primary.opacity(0.82))
              .frame(width: 28, height: 28)
              .background(
                ui.showQueueDrawer
                  ? Color.accentColor.opacity(0.14)
                  : (ui.hoveredControl == "bar.queue" ? Color.primary.opacity(0.08) : Color.clear)
              )
              .clipShape(Circle())
              .contentShape(Circle())
          }
          .buttonStyle(PressScaleButtonStyle())
          .onHover { ui.setHoveredControl("bar.queue", $0) }
          .help("播放列表 (⌘⇧P)")
        }
        .frame(width: 200, alignment: .trailing)
      }
      .padding(.horizontal, 12)
      .frame(height: 64)
    }
    .background(.bar)
    .overlay(alignment: .top) {
      Rectangle()
        .fill(Color.primary.opacity(0.08))
        .frame(height: 0.5)
    }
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

  private func toggleSearchBar() {
    if ui.selectedTab == .search && ui.showSearchBar && ui.searchText.isEmpty {
      ui.showSearchBar = false
    } else {
      ui.selectedTab = .search
      ui.showSearchBar = true
      DispatchQueue.main.asyncAfter(deadline: .now() + 0.06) {
        if let win = NSApp.keyWindow as? PureMusicWindow {
          win.focusFirstSearchField()
        }
      }
    }
  }

  private func openLoginSheet() {
    ui.cookieInput = engine.savedCookieText()
    ui.loginError = ""
    ui.showLoginSheet = true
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

private struct PlaybackProgressBarView: View {
  @ObservedObject var clock: PlaybackClock
  let onSeek: (Double) -> Void

  var body: some View {
    VStack(spacing: 0) {
      GeometryReader { geo in
        let progress = clock.duration > 0 ? min(max(clock.currentTime / clock.duration, 0), 1) : 0
        let displayedProgress = clock.draggingProgress ?? progress
        let active = clock.isHoveringScrubber || clock.draggingProgress != nil
        let trackH: CGFloat = active ? 5 : 3
        let thumbX = geo.size.width * displayedProgress

        ZStack(alignment: .leading) {
          Color.clear
            .frame(height: 14)

          Rectangle()
            .fill(Color.primary.opacity(0.09))
            .frame(height: trackH)

          Rectangle()
            .fill(Color.accentColor)
            .frame(width: max(0, thumbX), height: trackH)

          if active && clock.duration > 0 {
            Circle()
              .fill(Color.white)
              .frame(width: 11, height: 11)
              .shadow(color: .black.opacity(0.32), radius: 3, y: 1)
              .offset(x: min(max(thumbX - 5.5, 0), max(geo.size.width - 11, 0)))
              .transition(.scale.combined(with: .opacity))
          }

          if let drag = clock.draggingProgress, clock.duration > 0 {
            let bubbleX = min(max(thumbX, 28), max(geo.size.width - 28, 28))
            Text(formatTime(drag * clock.duration))
              .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
              .foregroundStyle(.primary)
              .padding(.horizontal, 7)
              .padding(.vertical, 3)
              .background(.ultraThickMaterial)
              .clipShape(Capsule())
              .overlay(Capsule().stroke(Color.primary.opacity(0.14), lineWidth: 0.5))
              .shadow(color: .black.opacity(0.22), radius: 6, y: 2)
              .position(x: bubbleX, y: -12)
              .allowsHitTesting(false)
          }
        }
        .frame(maxHeight: .infinity, alignment: .center)
        .contentShape(Rectangle())
        .onHover { hovering in
          withAnimation(.easeOut(duration: 0.14)) {
            clock.isHoveringScrubber = hovering
          }
        }
        .gesture(
          DragGesture(minimumDistance: 0)
            .onChanged { value in
              guard clock.duration > 0 else { return }
              clock.draggingProgress = min(max(value.location.x / max(geo.size.width, 1), 0), 1)
            }
            .onEnded { value in
              guard clock.duration > 0 else {
                clock.draggingProgress = nil
                return
              }
              let ratio = min(max(value.location.x / max(geo.size.width, 1), 0), 1)
              clock.draggingProgress = nil
              onSeek(ratio * clock.duration)
            }
        )
      }
      .frame(height: 10)
      .offset(y: -3)

      HStack {
        let previewTime = clock.draggingProgress.map { $0 * clock.duration } ?? clock.currentTime
        Text(clock.duration > 0 ? formatTime(previewTime) : "00:00")
        Spacer()
        Text(clock.duration > 0 ? formatTime(clock.duration) : "00:00")
      }
      .font(.system(size: 10, design: .monospaced))
      .foregroundStyle(.secondary.opacity(0.85))
      .padding(.horizontal, 12)
      .padding(.top, 1)
    }
  }
}

private struct LyricScrollView: View {
  @ObservedObject var clock: PlaybackClock
  @ObservedObject var ui: ContentUIState
  let lyrics: [LyricLine]
  let isLoadingLyrics: Bool
  let onSeek: (Double) -> Void

  var body: some View {
    if isLoadingLyrics {
      ProgressView()
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    } else if lyrics.isEmpty {
      Text("暂无歌词")
        .font(.system(size: 14))
        .foregroundStyle(.secondary)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    } else {
      ScrollViewReader { proxy in
        ScrollView(showsIndicators: false) {
          LazyVStack(alignment: .leading, spacing: 6) {
            Color.clear.frame(height: 110)
            ForEach(lyrics) { line in
              let active = line.id == clock.currentLyricIndex
              let hovered = ui.hoveredLyricId == line.id
              HStack(alignment: .center, spacing: 8) {
                VStack(alignment: .leading, spacing: 3) {
                  Text(line.text)
                    .font(.system(size: active ? 19 : 15, weight: active ? .semibold : .regular))
                    .foregroundStyle(
                      active
                        ? Color.primary
                        : (hovered ? Color.primary.opacity(0.82) : Color.secondary.opacity(0.58))
                    )
                  if !line.translation.isEmpty {
                    Text(line.translation)
                      .font(.system(size: active ? 13 : 12))
                      .foregroundStyle(
                        active
                          ? Color.secondary.opacity(0.9)
                          : (hovered ? Color.secondary.opacity(0.72) : Color.secondary.opacity(0.42))
                      )
                  }
                }
                Spacer(minLength: 8)
                if hovered && !active {
                  Text(formatTime(line.time))
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundStyle(.secondary.opacity(0.75))
                    .transition(.opacity)
                }
              }
              .padding(.horizontal, 10)
              .padding(.vertical, 6)
              .background(hovered ? Color.primary.opacity(0.06) : Color.clear)
              .clipShape(RoundedRectangle(cornerRadius: 8))
              .contentShape(Rectangle())
              .animation(.easeOut(duration: 0.2), value: active)
              .onHover { isHover in
                if isHover {
                  ui.hoveredLyricId = line.id
                } else if ui.hoveredLyricId == line.id {
                  ui.hoveredLyricId = nil
                }
              }
              .onTapGesture {
                onSeek(line.time)
              }
              .id(line.id)
            }
            Color.clear.frame(height: 140)
          }
          .padding(.horizontal, 12)
          .background(HideScrollbarsAnchor())
        }
        .scrollIndicators(.hidden)
        .mask(
          LinearGradient(
            stops: [
              .init(color: .clear, location: 0.0),
              .init(color: .black, location: 0.10),
              .init(color: .black, location: 0.88),
              .init(color: .clear, location: 1.0)
            ],
            startPoint: .top,
            endPoint: .bottom
          )
        )
        .onChange(of: clock.currentLyricIndex) { _, newIdx in
          guard newIdx >= 0 else { return }
          withAnimation(.easeOut(duration: 0.28)) {
            proxy.scrollTo(newIdx, anchor: .center)
          }
        }
        .onAppear {
          if clock.currentLyricIndex >= 0 {
            proxy.scrollTo(clock.currentLyricIndex, anchor: .center)
          }
        }
      }
    }
  }
}

private struct EqualizerBarsView: View {
  let isPlaying: Bool

  var body: some View {
    if isPlaying {
      TimelineView(.periodic(from: .now, by: 0.16)) { context in
        let tick = Int(context.date.timeIntervalSinceReferenceDate / 0.16)
        bars(
          h0: barHeight(seed: tick, offset: 0),
          h1: barHeight(seed: tick, offset: 2),
          h2: barHeight(seed: tick, offset: 4)
        )
      }
    } else {
      bars(h0: 4, h1: 7, h2: 5)
    }
  }

  private func barHeight(seed: Int, offset: Int) -> CGFloat {
    let pattern: [CGFloat] = [5, 11, 7, 13, 6, 10, 12, 5]
    return pattern[(seed + offset) % pattern.count]
  }

  private func bars(h0: CGFloat, h1: CGFloat, h2: CGFloat) -> some View {
    HStack(alignment: .bottom, spacing: 2) {
      Capsule().fill(Color.white).frame(width: 2.5, height: h0)
      Capsule().fill(Color.white).frame(width: 2.5, height: h1)
      Capsule().fill(Color.white).frame(width: 2.5, height: h2)
    }
    .frame(height: 14, alignment: .bottom)
    .animation(.easeInOut(duration: 0.15), value: h0)
  }
}

private struct SongRow: View, Equatable {
  let song: Song
  let isCurrent: Bool
  let isPlaying: Bool
  let isLiked: Bool
  let isHovered: Bool
  let onPlay: () -> Void
  let onToggleLike: () -> Void
  let onHoverChange: (Bool) -> Void

  static func == (lhs: SongRow, rhs: SongRow) -> Bool {
    lhs.song.id == rhs.song.id
      && lhs.isCurrent == rhs.isCurrent
      && lhs.isPlaying == rhs.isPlaying
      && lhs.isLiked == rhs.isLiked
      && lhs.isHovered == rhs.isHovered
  }

  var body: some View {
    HStack(spacing: 10) {
      ZStack {
        Color.primary.opacity(0.06)
        CachedCoverView(url: song.coverThumbURL, cornerRadius: 6)
        if isCurrent {
          Color.black.opacity(0.38)
          if isHovered {
            AppIcon(glyph: isPlaying ? .pause : .play, size: 15)
              .foregroundStyle(.white)
          } else {
            EqualizerBarsView(isPlaying: isPlaying)
          }
        } else if isHovered {
          Color.black.opacity(0.36)
          AppIcon(glyph: .play, size: 15)
            .foregroundStyle(.white)
        }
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
            .foregroundStyle(isLiked ? .red : (isHovered ? .primary.opacity(0.75) : .secondary.opacity(0.7)))
            .frame(width: 28, height: 24)
        }
        .buttonStyle(PressScaleButtonStyle())

        Text(formatTime(song.durationSec))
          .font(.system(size: 10.5, design: .monospaced))
          .foregroundStyle(.secondary.opacity(0.85))
          .frame(width: 34, alignment: .trailing)
      }
    }
    .padding(.horizontal, 8)
    .padding(.vertical, 6)
    .background(
      isCurrent
        ? Color.accentColor.opacity(0.11)
        : (isHovered ? Color.primary.opacity(0.05) : Color.clear)
    )
    .clipShape(RoundedRectangle(cornerRadius: 8))
    .contentShape(Rectangle())
    .onHover(perform: onHoverChange)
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
