import AppKit
import SwiftUI

enum MainTab: String, CaseIterable {
  case favorites = "我喜欢"
  case search = "搜索结果"
}

@MainActor
final class HoverStore: ObservableObject {
  @Published var songId: Int? = nil
  @Published var queueSongId: Int? = nil
  @Published var lyricId: Int? = nil
  @Published var control: String? = nil
  @Published var bottomCover: Bool = false

  func setControl(_ id: String, _ hovering: Bool) {
    if hovering {
      control = id
    } else if control == id {
      control = nil
    }
  }
}

@MainActor
final class ContentUIState: ObservableObject {
  let hover = HoverStore()
  let ambientCover = AmbientCoverLoader()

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
  @Published var showVolumePopover: Bool = false
  @Published var showQualityPopover: Bool = false
  @Published var showPlayModePopover: Bool = false
  @Published var showLoginSheet: Bool = false
  @Published var cookieInput: String = ""
  @Published var loginError: String = ""
  @Published var isLoggingIn: Bool = false
  @Published var queueLocateTrigger: Int = 0
  @Published var listLocateTrigger: Int = 0
  @Published var highlightedSongId: Int? = nil
  @Published var highlightedQueueSongId: Int? = nil
  @Published var hudIcon: String? = nil
  @Published var hudProgress: Double? = nil
  @Published var hudLabel: String? = nil
  private var volumeHoverTask: Task<Void, Never>?
  private var qualityHoverTask: Task<Void, Never>?
  private var playModeHoverTask: Task<Void, Never>?
  private var hudDismissTask: Task<Void, Never>?
  private var listPulseTask: Task<Void, Never>?
  private var queuePulseTask: Task<Void, Never>?

  private func pulseSong(_ keyPath: ReferenceWritableKeyPath<ContentUIState, Int?>, task: ReferenceWritableKeyPath<ContentUIState, Task<Void, Never>?>, id: Int) {
    self[keyPath: task]?.cancel()
    withAnimation(.easeOut(duration: 0.18)) { self[keyPath: keyPath] = id }
    self[keyPath: task] = Task { @MainActor [weak self] in
      try? await Task.sleep(nanoseconds: 720_000_000)
      guard !Task.isCancelled, let self, self[keyPath: keyPath] == id else { return }
      withAnimation(.easeOut(duration: 0.35)) { self[keyPath: keyPath] = nil }
    }
  }

  func pulseListSong(_ id: Int) { pulseSong(\.highlightedSongId, task: \.listPulseTask, id: id) }
  func pulseQueueSong(_ id: Int) { pulseSong(\.highlightedQueueSongId, task: \.queuePulseTask, id: id) }

  func showHUD(icon: String, progress: Double? = nil, label: String? = nil) {
    hudDismissTask?.cancel()
    hudIcon = icon
    hudProgress = progress
    hudLabel = label
    hudDismissTask = Task { @MainActor [weak self] in
      try? await Task.sleep(nanoseconds: 850_000_000)
      guard !Task.isCancelled else { return }
      withAnimation(.easeOut(duration: 0.22)) {
        self?.hudIcon = nil
        self?.hudProgress = nil
        self?.hudLabel = nil
      }
    }
  }

  private func schedulePopover(_ keyPath: ReferenceWritableKeyPath<ContentUIState, Bool>, task: ReferenceWritableKeyPath<ContentUIState, Task<Void, Never>?>, hovering: Bool) {
    self[keyPath: task]?.cancel()
    self[keyPath: task] = nil
    guard self[keyPath: keyPath] != hovering else { return }
    let delay: UInt64 = hovering ? 300_000_000 : 180_000_000
    self[keyPath: task] = Task { @MainActor [weak self] in
      try? await Task.sleep(nanoseconds: delay)
      guard !Task.isCancelled else { return }
      self?[keyPath: keyPath] = hovering
    }
  }

  func setVolumeHover(_ hovering: Bool) { schedulePopover(\.showVolumePopover, task: \.volumeHoverTask, hovering: hovering) }
  func setQualityHover(_ hovering: Bool) { schedulePopover(\.showQualityPopover, task: \.qualityHoverTask, hovering: hovering) }
  func setPlayModeHover(_ hovering: Bool) { schedulePopover(\.showPlayModePopover, task: \.playModeHoverTask, hovering: hovering) }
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
      if ui.showLyricDrawer {
        AmbientCoverBackdrop(loader: ui.ambientCover, url: engine.currentSong?.coverThumbURL)
          .ignoresSafeArea()
          .allowsHitTesting(false)
          .transition(.opacity)
          .zIndex(0)
      } else {
        ListAmbientWashView(loader: ui.ambientCover, url: engine.currentSong?.coverThumbURL)
          .ignoresSafeArea()
          .allowsHitTesting(false)
          .zIndex(0)
      }

      VStack(spacing: 0) {
        ZStack(alignment: .trailing) {
          VStack(spacing: 0) {
            TopBarView(
              engine: engine,
              ui: ui,
              hover: ui.hover,
              onSearch: runSearch,
              onToggleSearch: toggleSearchBar,
              onOpenLogin: openLoginSheet
            )
            Rectangle()
              .fill(Color.primary.opacity(0.07))
              .frame(height: 0.5)
            mainListArea
          }
          .opacity(ui.showLyricDrawer ? 0 : 1)
          .allowsHitTesting(!ui.showLyricDrawer)
          .disabled(ui.showLyricDrawer)
          .zIndex(0)

          if ui.showLyricDrawer {
            lyricDrawer
              .background(Color.black.opacity(0.001))
              .zIndex(1)
              .transition(.opacity.combined(with: .move(edge: .bottom)))
          }
          if ui.showQueueDrawer {
            QueueDrawerView(engine: engine, ui: ui, hover: ui.hover)
              .zIndex(2)
              .transition(.move(edge: .trailing).combined(with: .opacity))
          }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .clipped()
        .zIndex(0)
        .animation(.spring(response: 0.28, dampingFraction: 0.88), value: ui.showQueueDrawer)
        .animation(.spring(response: 0.34, dampingFraction: 0.90), value: ui.showLyricDrawer)

        BottomPlayBarView(engine: engine, ui: ui, hover: ui.hover, immersive: ui.showLyricDrawer)
          .zIndex(10)
      }
      .zIndex(1)

      if let icon = ui.hudIcon {
        ActionHUDView(icon: icon, progress: ui.hudProgress, label: ui.hudLabel)
          .padding(.bottom, 84)
          .transition(.opacity.combined(with: .scale(scale: 0.90)))
          .zIndex(20)
          .allowsHitTesting(false)
      }
    }
    .background(WindowVibrancyView())
    .animation(.easeInOut(duration: 0.30), value: ui.showLyricDrawer)
    .animation(.spring(response: 0.24, dampingFraction: 0.85), value: ui.hudIcon)
    .ignoresSafeArea(.container, edges: .top)
    .frame(minWidth: 760, minHeight: 520)
    .sheet(isPresented: $ui.showLoginSheet) {
      loginSheet
        .interactiveDismissDisabled(true)
    }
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

      if displayedSongs.isEmpty && ui.isSearching {
        ProgressView()
          .controlSize(.regular)
          .frame(maxWidth: .infinity, maxHeight: .infinity)
      } else if displayedSongs.isEmpty {
        emptyState
      } else {
        SongListView(
          songs: displayedSongs,
          source: ui.selectedTab == .favorites ? .favorites : .search,
          engine: engine,
          ui: ui,
          hover: ui.hover
        )
        .opacity(ui.isSearching ? 0.45 : 1.0)
        .animation(.easeOut(duration: 0.16), value: ui.isSearching)
      }
    }
  }

  private var emptyState: some View {
    VStack(spacing: 12) {
      ZStack {
        Circle()
          .fill(.ultraThinMaterial)
          .frame(width: 56, height: 56)
          .overlay(Circle().stroke(Color.primary.opacity(0.08), lineWidth: 0.5))
        AppIcon(glyph: ui.selectedTab == .search ? .search : .music, size: 24)
          .foregroundStyle(.secondary.opacity(0.55))
      }
      if ui.selectedTab == .favorites && engine.user == nil {
        Button {
          openLoginSheet()
        } label: {
          Text("登录")
            .font(.system(size: 12.5, weight: .medium))
            .padding(.horizontal, 16)
            .padding(.vertical, 6)
            .background(Color.accentColor.opacity(0.14))
            .foregroundStyle(Color.accentColor)
            .clipShape(Capsule())
        }
        .buttonStyle(PressScaleButtonStyle())
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
  }

  private var lyricDrawer: some View {
    VStack(spacing: 0) {
      Color.clear.frame(height: 28)

      GeometryReader { geo in
        let coverSize = min(max(min(geo.size.width * 0.28, geo.size.height * 0.50), 220), 360)
        let isWide = geo.size.width >= 1040
        let colSpacing = max(32, min(geo.size.width * 0.06, 72))
        let stageMaxW = min(geo.size.width - 48, 1180)

        HStack(spacing: colSpacing) {
          VStack(spacing: 16) {
            LyricStageCoverView(
              url: engine.currentSong?.coverLargeURL,
              songId: engine.currentSong?.id,
              size: coverSize,
              isPlaying: engine.isPlaying
            )

            VStack(spacing: 5) {
              Text(engine.currentSong?.name ?? "")
                .font(.system(size: isWide ? 21 : 17, weight: .bold))
                .foregroundStyle(.white)
                .lineLimit(2)
                .multilineTextAlignment(.center)
              Text(engine.currentSong?.artist ?? "")
                .font(.system(size: isWide ? 14 : 12.5, weight: .medium))
                .foregroundStyle(.white.opacity(0.66))
                .lineLimit(1)
            }
            .frame(maxWidth: coverSize + 24)
          }
          .frame(width: coverSize + 24)

          LyricScrollView(
            clock: engine.clock,
            hover: ui.hover,
            ambientCover: ui.ambientCover,
            lyrics: engine.lyrics,
            isLoadingLyrics: engine.isLoadingLyrics,
            isWide: isWide,
            viewportHeight: geo.size.height,
            onSeek: { engine.seek(to: $0) }
          )
          .frame(maxWidth: .infinity, maxHeight: .infinity)
          .clipped()
        }
        .frame(maxWidth: stageMaxW, maxHeight: .infinity)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .clipped()
  }

  private var loginSheet: some View {
    let trimmedInput = ui.cookieInput.trimmingCharacters(in: .whitespacesAndNewlines)
    let canSubmit = !ui.isLoggingIn && !trimmedInput.isEmpty

    return VStack(spacing: 12) {
      // Header: account identity + top-right close only
      HStack(spacing: 10) {
        ZStack(alignment: .bottomTrailing) {
          if let user = engine.user, !user.avatarURL.isEmpty, let avatarURL = URL(string: user.avatarURL) {
            CachedCoverView(url: avatarURL, cornerRadius: 18, maxPixelSize: 120)
              .frame(width: 36, height: 36)
              .clipShape(Circle())
              .overlay(Circle().stroke(Color.primary.opacity(0.12), lineWidth: 0.5))
          } else {
            ZStack {
              Circle()
                .fill(engine.user == nil ? Color.primary.opacity(0.08) : Color.green.opacity(0.15))
              AppIcon(glyph: engine.user == nil ? .user : .userFill, size: 16)
                .foregroundStyle(engine.user == nil ? Color.secondary : Color.green)
            }
            .frame(width: 36, height: 36)
          }

          if engine.user != nil {
            Circle()
              .fill(Color.green)
              .frame(width: 9, height: 9)
              .overlay(Circle().stroke(Color(nsColor: .windowBackgroundColor), lineWidth: 1.5))
              .offset(x: 1, y: 1)
          }
        }

        VStack(alignment: .leading, spacing: 2) {
          if let user = engine.user {
            Text(user.nickname)
              .font(.system(size: 14, weight: .semibold))
              .lineLimit(1)
            Text("UID \(String(user.uid))")
              .font(.system(size: 11, design: .monospaced))
              .foregroundStyle(.secondary)
          } else {
            Text("账号登录")
              .font(.system(size: 14, weight: .semibold))
            Text("MUSIC_U")
              .font(.system(size: 11, design: .monospaced))
              .foregroundStyle(.secondary)
          }
        }

        Spacer(minLength: 8)

        Button {
          ui.showLoginSheet = false
        } label: {
          AppIcon(glyph: .close, size: 12)
            .foregroundStyle(.secondary)
            .frame(width: 24, height: 24)
            .background(Color.primary.opacity(0.07))
            .clipShape(Circle())
            .contentShape(Circle())
        }
        .buttonStyle(PressScaleButtonStyle())
      }

      // Recessed credential editor with dedicated top micro-bar (zero overlap with text/scrollbar)
      VStack(spacing: 0) {
        HStack(spacing: 6) {
          Text("MUSIC_U")
            .font(.system(size: 10.5, weight: .medium, design: .monospaced))
            .foregroundStyle(.secondary.opacity(0.85))
          Spacer()
          if !ui.cookieInput.isEmpty {
            Button {
              ui.cookieInput = ""
              ui.loginError = ""
            } label: {
              AppIcon(glyph: .closeCircle, size: 12.5)
                .foregroundStyle(.secondary)
                .frame(width: 22, height: 22)
                .contentShape(Rectangle())
            }
            .buttonStyle(PressScaleButtonStyle())
            .help("清空")
          }
          Button {
            if let text = NSPasteboard.general.string(forType: .string) {
              ui.cookieInput = text.trimmingCharacters(in: .whitespacesAndNewlines)
              ui.loginError = ""
            }
          } label: {
            Image(systemName: "doc.on.clipboard")
              .font(.system(size: 11.5, weight: .medium))
              .foregroundStyle(.secondary)
              .frame(width: 22, height: 22)
              .contentShape(Rectangle())
          }
          .buttonStyle(PressScaleButtonStyle())
          .help("粘贴")
        }
        .padding(.leading, 10)
        .padding(.trailing, 6)
        .frame(height: 28)
        .background(Color.primary.opacity(0.03))

        Rectangle()
          .fill(Color.primary.opacity(0.07))
          .frame(height: 0.5)

        TextEditor(text: $ui.cookieInput)
          .autocorrectionDisabled(true)
          .font(.system(size: 11, design: .monospaced))
          .scrollContentBackground(.hidden)
          .scrollIndicators(.hidden)
          .padding(.horizontal, 6)
          .padding(.vertical, 6)
          .frame(height: 88)
      }
      .background(Color.primary.opacity(0.04))
      .clipShape(RoundedRectangle(cornerRadius: 10))
      .overlay(
        RoundedRectangle(cornerRadius: 10)
          .stroke(
            ui.loginError.isEmpty ? Color.primary.opacity(0.11) : Color.red.opacity(0.45),
            lineWidth: 0.8
          )
      )

      // Balanced footer: logout + error on left, primary submit on right
      HStack(spacing: 8) {
        if engine.user != nil {
          Button {
            engine.logout()
            ui.cookieInput = ""
            ui.loginError = ""
          } label: {
            Text("退出")
              .font(.system(size: 12, weight: .medium))
              .foregroundStyle(Color.red.opacity(0.88))
              .padding(.horizontal, 12)
              .frame(height: 28)
              .background(Color.red.opacity(0.10))
              .clipShape(RoundedRectangle(cornerRadius: 7))
              .contentShape(RoundedRectangle(cornerRadius: 7))
          }
          .buttonStyle(PressScaleButtonStyle())
        }

        if !ui.loginError.isEmpty {
          Text(ui.loginError)
            .font(.system(size: 11))
            .foregroundStyle(.red)
            .lineLimit(1)
        }

        Spacer(minLength: 8)

        Button {
          ui.isLoggingIn = true
          ui.loginError = ""
          Task {
            let ok = await engine.loginWithCookie(trimmedInput)
            ui.isLoggingIn = false
            if ok {
              ui.showLoginSheet = false
            } else {
              ui.loginError = "Cookie 无效"
            }
          }
        } label: {
          HStack(spacing: 6) {
            if ui.isLoggingIn {
              ProgressView()
                .controlSize(.small)
                .tint(.white)
            }
            Text("登录")
              .font(.system(size: 12.5, weight: .semibold))
          }
          .foregroundStyle(canSubmit ? Color.white : Color.secondary)
          .padding(.horizontal, 18)
          .frame(height: 28)
          .background(canSubmit ? Color.accentColor : Color.primary.opacity(0.08))
          .clipShape(RoundedRectangle(cornerRadius: 7))
          .contentShape(RoundedRectangle(cornerRadius: 7))
        }
        .buttonStyle(PressScaleButtonStyle())
        .disabled(!canSubmit)
      }
    }
    .padding(12)
    .frame(width: 380)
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

private struct TopBarView: View {
  @ObservedObject var engine: PlayerStore
  @ObservedObject var ui: ContentUIState
  @ObservedObject var hover: HoverStore
  let onSearch: () -> Void
  let onToggleSearch: () -> Void
  let onOpenLogin: () -> Void

  var body: some View {
    HStack(spacing: 6) {
      Button {
        ui.selectedTab = .favorites
        ui.showSearchBar = false
      } label: {
        HStack(spacing: 4) {
          AppIcon(glyph: ui.selectedTab == .favorites ? .heartFill : .heartLine, size: 15)
            .foregroundStyle(ui.selectedTab == .favorites ? Color.red : Color.secondary)
          if !engine.favoriteSongs.isEmpty {
            Text("\(engine.favoriteSongs.count)")
              .font(.system(size: 11, weight: .medium, design: .monospaced))
              .foregroundStyle(ui.selectedTab == .favorites ? Color.primary.opacity(0.88) : Color.secondary)
          }
        }
        .padding(.horizontal, 9)
        .frame(height: 26)
        .background(
          ui.selectedTab == .favorites
            ? Color.primary.opacity(0.09)
            : (hover.control == "top.fav" ? Color.primary.opacity(0.055) : Color.clear)
        )
        .clipShape(Capsule())
        .overlay(
          Capsule().stroke(
            ui.selectedTab == .favorites ? Color.primary.opacity(0.08) : Color.clear,
            lineWidth: 0.5
          )
        )
      }
      .buttonStyle(PressScaleButtonStyle())
      .onHover { hover.setControl("top.fav", $0) }
      .overlay {
        TitlebarActionOverlay(isEnabled: !ui.showLyricDrawer) {
          ui.selectedTab = .favorites
          ui.showSearchBar = false
        }
      }
      .help("我喜欢")

      HStack(spacing: 5) {
        Button(action: onToggleSearch) {
          AppIcon(glyph: .search, size: 14.5)
            .foregroundStyle(ui.selectedTab == .search ? Color.primary : Color.secondary)
            .frame(width: 24, height: 26)
        }
        .buttonStyle(.plain)
        .overlay {
          TitlebarActionOverlay(isEnabled: !ui.showLyricDrawer) {
            onToggleSearch()
          }
        }
        .help("搜索 (⌘F)")

        if ui.showSearchBar {
          TextField("搜索...", text: $ui.searchText)
            .textFieldStyle(.plain)
            .autocorrectionDisabled(true)
            .font(.system(size: 12))
            .onSubmit(onSearch)
          if ui.isSearching {
            ProgressView()
              .controlSize(.mini)
              .frame(width: 18, height: 18)
          } else if !ui.searchText.isEmpty {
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
      }
      .padding(.leading, 3)
      .padding(.trailing, ui.showSearchBar ? 7 : 3)
      .frame(width: ui.showSearchBar ? 248 : 30, height: 26, alignment: .leading)
      .background(
        ui.showSearchBar
          ? Color(nsColor: .controlBackgroundColor).opacity(0.88)
          : (ui.selectedTab == .search
              ? Color.primary.opacity(0.09)
              : (hover.control == "top.search" ? Color.primary.opacity(0.055) : Color.clear))
      )
      .clipShape(Capsule())
      .overlay(
        Capsule().stroke(
          ui.showSearchBar
            ? Color.accentColor.opacity(0.45)
            : (ui.selectedTab == .search ? Color.primary.opacity(0.08) : Color.clear),
          lineWidth: ui.showSearchBar ? 1 : 0.5
        )
      )
      .shadow(color: ui.showSearchBar ? Color.accentColor.opacity(0.10) : .clear, radius: 6, y: 1)
      .onHover { hover.setControl("top.search", $0) }

      Spacer(minLength: 8)

      if let currentId = engine.currentSong?.id,
         (ui.selectedTab == .favorites ? engine.favoriteSongs : engine.searchResults).contains(where: { $0.id == currentId }) {
        Button {
          ui.listLocateTrigger += 1
        } label: {
          Image(systemName: "scope")
            .font(.system(size: 12.5, weight: .medium))
            .foregroundStyle(hover.control == "top.locate" ? Color.primary : Color.secondary)
            .frame(width: 28, height: 26)
            .background(hover.control == "top.locate" ? Color.primary.opacity(0.07) : Color.clear)
            .clipShape(Capsule())
        }
        .buttonStyle(PressScaleButtonStyle())
        .onHover { hover.setControl("top.locate", $0) }
        .overlay {
          TitlebarActionOverlay(isEnabled: !ui.showLyricDrawer) {
            ui.listLocateTrigger += 1
          }
        }
        .help("定位当前曲目")
      }

      Button(action: onOpenLogin) {
        AppIcon(glyph: engine.user == nil ? .user : .userFill, size: 15)
          .foregroundStyle(engine.user == nil ? Color.secondary : Color.green)
          .frame(width: 28, height: 26)
          .background(
            hover.control == "top.user"
              ? Color.primary.opacity(0.10)
              : Color.primary.opacity(0.05)
          )
          .clipShape(Capsule())
          .overlay(
            Capsule().stroke(Color.primary.opacity(0.06), lineWidth: 0.5)
          )
      }
      .buttonStyle(PressScaleButtonStyle())
      .onHover { hover.setControl("top.user", $0) }
      .overlay {
        TitlebarActionOverlay(isEnabled: !ui.showLyricDrawer) {
          onOpenLogin()
        }
      }
      .help(engine.user?.nickname ?? "登录")
    }
    .animation(.spring(response: 0.24, dampingFraction: 0.86), value: ui.showSearchBar)
    .padding(.leading, 80)
    .padding(.trailing, 12)
    .padding(.top, 7)
    .padding(.bottom, 7)
  }
}

private struct SongListView: View {
  let songs: [Song]
  let source: PlaySource
  @ObservedObject var engine: PlayerStore
  @ObservedObject var ui: ContentUIState
  @ObservedObject var hover: HoverStore

  var body: some View {
    GeometryReader { geo in
      let showAlbum = geo.size.width >= 780
      let albumColW = max(136, min(geo.size.width * 0.24, 240))
      ScrollViewReader { proxy in
        ScrollView(showsIndicators: false) {
          LazyVStack(spacing: 3) {
            ForEach(Array(songs.enumerated()), id: \.element.id) { idx, song in
              let isCurrent = engine.currentSong?.id == song.id
              SongRow(
                index: idx + 1,
                song: song,
                isCurrent: isCurrent,
                isPlaying: isCurrent && engine.isPlaying,
                isLiked: engine.isLiked(song.id),
                isHovered: hover.songId == song.id,
                isLikeHovered: hover.control == "row.like.\(song.id)",
                isHighlighted: ui.highlightedSongId == song.id,
                showAlbumColumn: showAlbum,
                albumColumnWidth: albumColW,
                onPlay: {
                  guard !ui.showLyricDrawer else { return }
                  if isCurrent {
                    engine.togglePlay()
                  } else {
                    engine.play(song: song, source: source)
                  }
                },
                onToggleLike: {
                  guard !ui.showLyricDrawer else { return }
                  engine.toggleLike(song)
                },
                onHoverChange: { hovering in
                  if hovering {
                    hover.songId = song.id
                  } else if hover.songId == song.id {
                    hover.songId = nil
                  }
                },
                onLikeHoverChange: { hovering in
                  hover.setControl("row.like.\(song.id)", hovering)
                }
              )
              .equatable()
              .id(song.id)
            }
          }
          .padding(.horizontal, 10)
          .padding(.vertical, 8)
          .frame(width: geo.size.width)
          .background(HideScrollbarsAnchor())
        }
        .onHover { inside in
          if !inside {
            hover.songId = nil
          }
        }
        .scrollIndicators(.hidden)
        .mask(
          LinearGradient(
            stops: [
              .init(color: .clear, location: 0.0),
              .init(color: .black, location: 0.015),
              .init(color: .black, location: 0.985),
              .init(color: .clear, location: 1.0)
            ],
            startPoint: .top,
            endPoint: .bottom
          )
        )
        .clipped()
        .onChange(of: ui.listLocateTrigger) { _, _ in
          if let currentId = engine.currentSong?.id {
            withAnimation(.easeOut(duration: 0.28)) {
              proxy.scrollTo(currentId, anchor: .center)
            }
            ui.pulseListSong(currentId)
          }
        }
      }
    }
  }
}

private struct QueueDrawerView: View {
  @ObservedObject var engine: PlayerStore
  @ObservedObject var ui: ContentUIState
  @ObservedObject var hover: HoverStore

  var body: some View {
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
        if engine.currentSong != nil && !engine.queue.isEmpty {
          Button {
            ui.queueLocateTrigger += 1
          } label: {
            Image(systemName: "scope")
              .font(.system(size: 12.5, weight: .medium))
              .foregroundStyle(.secondary)
              .frame(width: 24, height: 24)
              .background(hover.control == "queue.locate" ? Color.primary.opacity(0.08) : Color.clear)
              .clipShape(Circle())
              .contentShape(Circle())
          }
          .buttonStyle(PressScaleButtonStyle())
          .onHover { hover.setControl("queue.locate", $0) }
          .help("定位当前曲目")
        }
        if !engine.queue.isEmpty {
          Button {
            withAnimation(.easeOut(duration: 0.2)) {
              engine.clearQueue()
            }
          } label: {
            AppIcon(glyph: .delete, size: 14)
              .foregroundStyle(hover.control == "queue.clear" ? Color.red.opacity(0.85) : Color.secondary)
              .frame(width: 24, height: 24)
              .background(hover.control == "queue.clear" ? Color.red.opacity(0.12) : Color.clear)
              .clipShape(Circle())
              .contentShape(Circle())
          }
          .buttonStyle(PressScaleButtonStyle())
          .onHover { hover.setControl("queue.clear", $0) }
          .help("清空")
        }
        Button {
          ui.showQueueDrawer = false
        } label: {
          AppIcon(glyph: .close, size: 13)
            .foregroundStyle(.secondary)
            .frame(width: 24, height: 24)
            .background(
              hover.control == "queue.close"
                ? Color.primary.opacity(0.12)
                : Color.primary.opacity(0.06)
            )
            .clipShape(Circle())
            .contentShape(Circle())
        }
        .buttonStyle(PressScaleButtonStyle())
        .onHover { hover.setControl("queue.close", $0) }
      }
      .padding(.horizontal, 12)
      .padding(.vertical, 9)

      Divider()
        .opacity(0.45)

      if engine.queue.isEmpty {
        VStack(spacing: 6) {
          AppIcon(glyph: .music, size: 24)
            .foregroundStyle(.secondary.opacity(0.35))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
      } else {
        ScrollViewReader { proxy in
          ScrollView(showsIndicators: false) {
            LazyVStack(spacing: 2) {
              ForEach(engine.queue) { song in
                let isCurrent = engine.currentSong?.id == song.id
                let isHovered = hover.queueSongId == song.id
                HStack(spacing: 8) {
                  Capsule()
                    .fill(isCurrent ? Color.accentColor : Color.clear)
                    .frame(width: 3, height: isCurrent ? 16 : 0)
                    .animation(.spring(response: 0.28, dampingFraction: 0.8), value: isCurrent)

                  ZStack {
                    Color.primary.opacity(0.07)
                    CachedCoverView(url: song.coverThumbURL, cornerRadius: 6)
                    if isCurrent {
                      Color.black.opacity(0.38)
                      if isHovered {
                        AppIcon(glyph: engine.isPlaying ? .pause : .play, size: 13)
                          .foregroundStyle(.white)
                      } else {
                        EqualizerBarsView(isPlaying: engine.isPlaying)
                      }
                    } else if isHovered {
                      Color.black.opacity(0.35)
                      AppIcon(glyph: .play, size: 13)
                        .foregroundStyle(.white)
                    }
                  }
                  .frame(width: 34, height: 34)
                  .clipShape(RoundedRectangle(cornerRadius: 6))
                  .overlay(
                    RoundedRectangle(cornerRadius: 6)
                      .stroke(Color.primary.opacity(0.08), lineWidth: 0.5)
                  )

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
                    let removeHovered = hover.control == "queue.rm.\(song.id)"
                    Button {
                      withAnimation(.easeOut(duration: 0.2)) {
                        engine.removeFromQueue(song: song)
                      }
                    } label: {
                      AppIcon(glyph: .close, size: 12)
                        .foregroundStyle(removeHovered ? Color.red.opacity(0.85) : Color.secondary)
                        .frame(width: 22, height: 22)
                        .background(removeHovered ? Color.red.opacity(0.12) : Color.primary.opacity(0.08))
                        .clipShape(Circle())
                        .contentShape(Circle())
                    }
                    .buttonStyle(PressScaleButtonStyle())
                    .onHover { hover.setControl("queue.rm.\(song.id)", $0) }
                    .transition(.opacity)
                  } else {
                    Text(formatTime(song.durationSec))
                      .font(.system(size: 10.5, design: .monospaced))
                      .foregroundStyle(.secondary.opacity(0.7))
                  }
                }
                .padding(.leading, 4)
                .padding(.trailing, 8)
                .padding(.vertical, 5)
                .background(
                  RoundedRectangle(cornerRadius: 8)
                    .fill(
                      ui.highlightedQueueSongId == song.id
                        ? Color.accentColor.opacity(0.22)
                        : (isCurrent
                            ? Color.accentColor.opacity(0.11)
                            : (isHovered ? Color.primary.opacity(0.06) : Color.clear))
                    )
                    .transaction { $0.animation = nil }
                )
                .overlay(
                  RoundedRectangle(cornerRadius: 8)
                    .stroke(
                      ui.highlightedQueueSongId == song.id
                        ? Color.accentColor.opacity(0.55)
                        : (isCurrent ? Color.accentColor.opacity(0.20) : Color.clear),
                      lineWidth: ui.highlightedQueueSongId == song.id ? 1 : 0.5
                    )
                )
                .contentShape(Rectangle())
                .onHover { hovering in
                  if hovering {
                    hover.queueSongId = song.id
                  } else if hover.queueSongId == song.id {
                    hover.queueSongId = nil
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
          .onHover { inside in
            if !inside {
              hover.queueSongId = nil
            }
          }
          .scrollIndicators(.hidden)
          .mask(
            LinearGradient(
              stops: [
                .init(color: .clear, location: 0.0),
                .init(color: .black, location: 0.03),
                .init(color: .black, location: 0.96),
                .init(color: .clear, location: 1.0)
              ],
              startPoint: .top,
              endPoint: .bottom
            )
          )
          .clipped()
          .onAppear {
            if let currentId = engine.currentSong?.id {
              proxy.scrollTo(currentId, anchor: .center)
            }
          }
          .onChange(of: ui.queueLocateTrigger) { _, _ in
            if let currentId = engine.currentSong?.id {
              withAnimation(.easeOut(duration: 0.25)) {
                proxy.scrollTo(currentId, anchor: .center)
              }
              ui.pulseQueueSong(currentId)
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
}

private struct BottomPlayBarView: View {
  @ObservedObject var engine: PlayerStore
  @ObservedObject var ui: ContentUIState
  @ObservedObject var hover: HoverStore
  var immersive: Bool = false

  private var iconTint: Color { immersive ? .white.opacity(0.86) : .primary.opacity(0.84) }
  private var hoverBg: Color { immersive ? .white.opacity(0.14) : .primary.opacity(0.08) }

  var body: some View {
    VStack(spacing: 0) {
      PlaybackProgressBarView(clock: engine.clock, immersive: immersive) { seconds in
        engine.seek(to: seconds)
      }

      HStack(spacing: 12) {
        Group {
          if immersive {
            Button {
              ui.showLyricDrawer = false
            } label: {
              Image(systemName: "chevron.down")
                .font(.system(size: 13.5, weight: .semibold))
                .foregroundStyle(.white.opacity(0.75))
                .frame(width: 30, height: 30)
                .background(hover.control == "bar.exit" ? Color.white.opacity(0.14) : Color.white.opacity(0.07))
                .clipShape(Circle())
            }
            .buttonStyle(PressScaleButtonStyle())
            .onHover { hover.setControl("bar.exit", $0) }
            .help("退出歌词 (Esc)")
          } else {
            HStack(spacing: 10) {
              ZStack {
                Color.primary.opacity(0.08)
                AppIcon(glyph: .music, size: 18).foregroundStyle(.secondary)
                CachedCoverView(url: engine.currentSong?.coverThumbURL, cornerRadius: 8)
                  .id(engine.currentSong?.id)
                  .transition(.opacity)
                if engine.currentSong != nil && hover.bottomCover {
                  Color.black.opacity(0.28)
                  ZStack {
                    Circle()
                      .fill(.ultraThinMaterial)
                      .frame(width: 24, height: 24)
                      .overlay(Circle().stroke(Color.white.opacity(0.28), lineWidth: 0.5))
                    Image(systemName: "chevron.up")
                      .font(.system(size: 11, weight: .bold))
                      .foregroundStyle(.white)
                  }
                  .transition(.scale(scale: 0.85).combined(with: .opacity))
                }
              }
              .animation(.easeInOut(duration: 0.22), value: engine.currentSong?.id)
              .frame(width: 44, height: 44)
              .clipShape(RoundedRectangle(cornerRadius: 8))
              .overlay(
                RoundedRectangle(cornerRadius: 8)
                  .stroke(Color.primary.opacity(0.10), lineWidth: 0.5)
              )
              .scaleEffect(engine.currentSong != nil && hover.bottomCover ? 1.04 : 1.0)
              .shadow(
                color: engine.isPlaying ? Color.black.opacity(0.20) : .clear,
                radius: 5,
                y: 2
              )

              VStack(alignment: .leading, spacing: 3) {
                Text(engine.currentSong?.name ?? "PureMusic")
                  .font(.system(size: 13, weight: .medium))
                  .lineLimit(1)
                Text(engine.currentSong?.artist ?? "")
                  .font(.system(size: 11))
                  .foregroundStyle(.secondary)
                  .lineLimit(1)
              }
            }
            .padding(.horizontal, 5)
            .padding(.vertical, 4)
            .background(
              RoundedRectangle(cornerRadius: 9)
                .fill(engine.currentSong != nil && hover.bottomCover ? Color.primary.opacity(0.055) : Color.clear)
            )
            .contentShape(RoundedRectangle(cornerRadius: 9))
            .onHover { hovering in
              withAnimation(.easeOut(duration: 0.14)) {
                hover.bottomCover = hovering
              }
            }
            .onTapGesture {
              guard engine.currentSong != nil else { return }
              ui.showLyricDrawer.toggle()
            }
            .help("歌词 (⌘L)")
          }
        }
        .frame(maxWidth: .infinity, alignment: .leading)

        Spacer()

        HStack(spacing: 12) {
          Button { engine.prev() } label: {
            AppIcon(glyph: .prev, size: 20)
              .foregroundStyle(iconTint)
              .frame(width: 32, height: 32)
              .background(hover.control == "bar.prev" ? hoverBg : Color.clear)
              .clipShape(Circle())
          }
          .buttonStyle(PressScaleButtonStyle())
          .onHover { hover.setControl("bar.prev", $0) }
          .help("上一首 (⌘←)")

          Button { engine.togglePlay() } label: {
            let active = engine.isPlaying
            ZStack {
              Circle()
                .fill(
                  immersive
                    ? (active
                        ? Color.white.opacity(hover.control == "bar.play" ? 0.90 : 1.0)
                        : Color.white.opacity(hover.control == "bar.play" ? 0.24 : 0.16))
                    : (active
                        ? Color.accentColor.opacity(hover.control == "bar.play" ? 0.92 : 1.0)
                        : Color.primary.opacity(hover.control == "bar.play" ? 0.15 : 0.09))
                )
                .shadow(
                  color: active ? (immersive ? Color.white.opacity(0.22) : Color.accentColor.opacity(0.30)) : Color.clear,
                  radius: 8,
                  y: 2
                )
              if engine.isLoadingSong {
                ProgressView()
                  .controlSize(.small)
                  .tint(immersive ? (active ? .black : .white) : (active ? .white : .primary))
              } else {
                AppIcon(glyph: active ? .pause : .play, size: 21)
                  .foregroundStyle(
                    immersive
                      ? (active ? Color.black.opacity(0.88) : Color.white)
                      : (active ? Color.white : Color.primary)
                  )
                  .offset(x: active ? 0 : 1)
              }
            }
            .frame(width: 38, height: 38)
          }
          .buttonStyle(PressScaleButtonStyle())
          .onHover { hover.setControl("bar.play", $0) }

          Button { engine.next() } label: {
            AppIcon(glyph: .next, size: 20)
              .foregroundStyle(iconTint)
              .frame(width: 32, height: 32)
              .background(hover.control == "bar.next" ? hoverBg : Color.clear)
              .clipShape(Circle())
          }
          .buttonStyle(PressScaleButtonStyle())
          .onHover { hover.setControl("bar.next", $0) }
          .help("下一首 (⌘→)")

          Button {
            engine.toggleMute()
          } label: {
            Image(systemName: engine.volume == 0 ? "speaker.slash.fill" : (engine.volume < 0.5 ? "speaker.wave.1.fill" : "speaker.wave.2.fill"))
              .font(.system(size: 14.5, weight: .medium))
              .foregroundStyle(iconTint)
              .frame(width: 30, height: 30)
              .background(
                (hover.control == "bar.vol" || ui.showVolumePopover)
                  ? hoverBg
                  : Color.clear
              )
              .clipShape(Circle())
              .contentShape(Circle())
          }
          .buttonStyle(PressScaleButtonStyle())
          .onHover { hovering in
            hover.setControl("bar.vol", hovering)
            ui.setVolumeHover(hovering)
          }
          .overlay {
            ScrollWheelOverlay { delta in
              let next = min(max(engine.volume + Float(delta) * 0.04, 0), 1)
              engine.volume = next
              let icon = next == 0 ? "speaker.slash.fill" : (next < 0.5 ? "speaker.wave.1.fill" : "speaker.wave.2.fill")
              ui.showHUD(icon: icon, progress: Double(next))
            }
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
            .foregroundStyle(immersive ? Color.white.opacity(0.86) : Color.primary.opacity(0.85))
            .padding(.horizontal, 7)
            .padding(.vertical, 2.5)
            .background(
              (hover.control == "bar.quality" || ui.showQualityPopover)
                ? hoverBg
                : Color.clear
            )
            .clipShape(RoundedRectangle(cornerRadius: 5))
            .overlay(
              RoundedRectangle(cornerRadius: 5)
                .stroke(immersive ? Color.white.opacity(0.28) : Color.primary.opacity(0.22), lineWidth: 1)
            )
            .contentShape(Rectangle())
            .onTapGesture {
              ui.showQualityPopover.toggle()
            }
            .onHover { hovering in
              hover.setControl("bar.quality", hovering)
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
              .foregroundStyle(iconTint)
              .frame(width: 28, height: 28)
              .background(
                (hover.control == "bar.mode" || ui.showPlayModePopover)
                  ? hoverBg
                  : Color.clear
              )
              .clipShape(Circle())
              .contentShape(Circle())
          }
          .buttonStyle(PressScaleButtonStyle())
          .onHover { hovering in
            hover.setControl("bar.mode", hovering)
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
                .foregroundStyle(engine.isLiked(current.id) ? Color.red : iconTint)
                .frame(width: 28, height: 28)
                .background(hover.control == "bar.like" ? hoverBg : Color.clear)
                .clipShape(Circle())
                .contentShape(Circle())
            }
            .buttonStyle(PressScaleButtonStyle())
            .onHover { hover.setControl("bar.like", $0) }
          }

          Button {
            ui.showQueueDrawer.toggle()
          } label: {
            AppIcon(glyph: .list, size: 18)
              .foregroundStyle(
                ui.showQueueDrawer
                  ? (immersive ? Color.white : Color.accentColor)
                  : iconTint
              )
              .frame(width: 28, height: 28)
              .background(
                ui.showQueueDrawer
                  ? (immersive ? Color.white.opacity(0.20) : Color.accentColor.opacity(0.14))
                  : (hover.control == "bar.queue" ? hoverBg : Color.clear)
              )
              .clipShape(Circle())
              .contentShape(Circle())
          }
          .buttonStyle(PressScaleButtonStyle())
          .onHover { hover.setControl("bar.queue", $0) }
          .help("播放列表 (⌘⇧P)")
        }
        .frame(maxWidth: .infinity, alignment: .trailing)
      }
      .padding(.horizontal, immersive ? 20 : 12)
      .frame(height: 62)
    }
    .background {
      if !immersive {
        Rectangle().fill(.bar)
      }
    }
    .overlay(alignment: .top) {
      if !immersive {
        Rectangle()
          .fill(Color.primary.opacity(0.08))
          .frame(height: 0.5)
      }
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
        let hovered = hover.control == "pop.q.\(q.rawValue)"
        Button {
          engine.setQuality(q)
          ui.showQualityPopover = false
        } label: {
          Text(q.label)
            .font(.system(size: 11.5, weight: selected ? .semibold : .regular))
            .foregroundStyle(selected ? Color.accentColor : Color.primary.opacity(0.85))
            .frame(maxWidth: .infinity)
            .padding(.vertical, 5)
            .background(
              selected
                ? Color.accentColor.opacity(0.14)
                : (hovered ? Color.primary.opacity(0.08) : Color.clear)
            )
            .clipShape(RoundedRectangle(cornerRadius: 7))
            .contentShape(Rectangle())
        }
        .buttonStyle(PressScaleButtonStyle())
        .onHover { hover.setControl("pop.q.\(q.rawValue)", $0) }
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
        let hovered = hover.control == "pop.m.\(mode.rawValue)"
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
          .background(
            selected
              ? Color.accentColor.opacity(0.14)
              : (hovered ? Color.primary.opacity(0.08) : Color.clear)
          )
          .clipShape(RoundedRectangle(cornerRadius: 7))
          .contentShape(Rectangle())
        }
        .buttonStyle(PressScaleButtonStyle())
        .onHover { hover.setControl("pop.m.\(mode.rawValue)", $0) }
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

  private func playModeGlyph(_ mode: PlayMode) -> IconGlyph {
    switch mode {
    case .sequence: return .repeatAll
    case .loopOne: return .repeatOne
    case .shuffle: return .shuffle
    }
  }
}

private struct PlaybackProgressBarView: View {
  @ObservedObject var clock: PlaybackClock
  var immersive: Bool = false
  let onSeek: (Double) -> Void

  var body: some View {
    VStack(spacing: 0) {
      GeometryReader { geo in
        let progress = clock.duration > 0 ? min(max(clock.currentTime / clock.duration, 0), 1) : 0
        let displayedProgress = clock.draggingProgress ?? progress
        let active = clock.isHoveringScrubber || clock.draggingProgress != nil
        let trackH: CGFloat = active ? 5 : (immersive ? 3.5 : 3)
        let thumbX = geo.size.width * displayedProgress
        let previewRatio = clock.draggingProgress ?? clock.hoverProgress
        let radius: CGFloat = immersive ? 3 : 0

        ZStack(alignment: .leading) {
          Color.clear
            .frame(height: 12)

          RoundedRectangle(cornerRadius: radius)
            .fill(immersive ? Color.white.opacity(0.18) : Color.primary.opacity(0.10))
            .frame(height: trackH)
            .frame(maxHeight: .infinity, alignment: .top)

          if let hoverP = clock.hoverProgress, clock.draggingProgress == nil, clock.duration > 0 {
            RoundedRectangle(cornerRadius: radius)
              .fill(immersive ? Color.white.opacity(0.28) : Color.primary.opacity(0.16))
              .frame(width: max(0, geo.size.width * hoverP), height: trackH)
              .frame(maxHeight: .infinity, alignment: .top)
          }

          RoundedRectangle(cornerRadius: radius)
            .fill(immersive ? Color.white.opacity(0.92) : Color.accentColor)
            .frame(width: max(0, thumbX), height: trackH)
            .frame(maxHeight: .infinity, alignment: .top)

          if clock.duration > 0 {
            Circle()
              .fill(Color.white)
              .frame(width: 11, height: 11)
              .shadow(color: .black.opacity(0.32), radius: 3, y: 1)
              .scaleEffect(active ? 1.0 : 0.01)
              .opacity(active ? 1.0 : 0.0)
              .animation(.easeOut(duration: 0.14), value: active)
              .offset(x: min(max(thumbX - 5.5, 0), max(geo.size.width - 11, 0)), y: -3)
              .frame(maxHeight: .infinity, alignment: .top)
              .allowsHitTesting(false)
          }

          if let preview = previewRatio, clock.duration > 0 {
            let px = geo.size.width * preview
            let bubbleX = min(max(px, 28), max(geo.size.width - 28, 28))
            Text(formatTime(preview * clock.duration))
              .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
              .foregroundStyle(.primary)
              .padding(.horizontal, 7)
              .padding(.vertical, 3)
              .background(.ultraThickMaterial)
              .clipShape(Capsule())
              .overlay(Capsule().stroke(Color.primary.opacity(0.14), lineWidth: 0.5))
              .shadow(color: .black.opacity(0.22), radius: 6, y: 2)
              .position(x: bubbleX, y: -14)
              .transaction { $0.animation = nil }
              .allowsHitTesting(false)
          }
        }
        .contentShape(Rectangle())
        .onContinuousHover { phase in
          switch phase {
          case .active(let loc):
            clock.hoverProgress = min(max(loc.x / max(geo.size.width, 1), 0), 1)
            if !clock.isHoveringScrubber {
              clock.isHoveringScrubber = true
            }
          case .ended:
            clock.hoverProgress = nil
            if clock.isHoveringScrubber {
              clock.isHoveringScrubber = false
            }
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
      .frame(height: 8)
      .padding(.horizontal, immersive ? 20 : 0)

      HStack {
        let previewTime = clock.draggingProgress.map { $0 * clock.duration } ?? clock.currentTime
        Text(clock.duration > 0 ? formatTime(previewTime) : "00:00")
        Spacer()
        Text(clock.duration > 0 ? formatTime(clock.duration) : "00:00")
      }
      .font(.system(size: 10, design: .monospaced))
      .foregroundStyle(immersive ? Color.white.opacity(0.58) : Color.secondary.opacity(0.82))
      .padding(.horizontal, immersive ? 20 : 12)
      .padding(.top, 2)
    }
  }
}

private struct LyricScrollView: View {
  @ObservedObject var clock: PlaybackClock
  @ObservedObject var hover: HoverStore
  @ObservedObject var ambientCover: AmbientCoverLoader
  let lyrics: [LyricLine]
  let isLoadingLyrics: Bool
  let isWide: Bool
  let viewportHeight: CGFloat
  let onSeek: (Double) -> Void

  var body: some View {
    if isLoadingLyrics {
      ProgressView()
        .tint(.white)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    } else if lyrics.isEmpty {
      AppIcon(glyph: .music, size: 36)
        .foregroundStyle(.white.opacity(0.28))
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    } else {
      let edgePad = max(120, viewportHeight * 0.36)
      ScrollViewReader { proxy in
        ScrollView(showsIndicators: false) {
          LazyVStack(alignment: .leading, spacing: isWide ? 14 : 10) {
            Color.clear.frame(height: edgePad)
            ForEach(lyrics) { line in
              let active = line.id == clock.currentLyricIndex
              let hovered = hover.lyricId == line.id
              let dist = clock.currentLyricIndex >= 0 ? abs(line.id - clock.currentLyricIndex) : 0
              let idleOpacity = max(0.24, 0.48 - Double(max(0, dist - 1)) * 0.06)
              let blurRadius: CGFloat = (active || hovered || dist <= 1) ? 0 : min(CGFloat(dist - 1) * 0.6, 2.0)

              HStack(alignment: .center, spacing: 10) {
                VStack(alignment: .leading, spacing: 4) {
                  Text(line.text)
                    .font(.system(size: active ? (isWide ? 28 : 23) : (isWide ? 22 : 18), weight: active ? .bold : .semibold))
                    .foregroundStyle(
                      active
                        ? Color.white.opacity(0.45)
                        : (hovered ? Color.white.opacity(0.86) : Color.white.opacity(idleOpacity))
                    )
                    .fixedSize(horizontal: false, vertical: true)
                    .overlay(alignment: .leading) {
                      if active {
                        let nextTime = (line.id + 1 < lyrics.count)
                          ? lyrics[line.id + 1].time
                          : max(clock.duration, line.time + 4.0)
                        let span = max(0.8, nextTime - line.time)
                        let now = clock.draggingProgress.map { $0 * clock.duration } ?? clock.currentTime
                        let progress = CGFloat(min(max((now - line.time) / span, 0), 1))
                        Text(line.text)
                          .font(.system(size: isWide ? 28 : 23, weight: .bold))
                          .foregroundStyle(
                            LinearGradient(
                              colors: ambientCover.lyricAccentColors,
                              startPoint: .leading,
                              endPoint: .trailing
                            )
                          )
                          .fixedSize(horizontal: false, vertical: true)
                          .mask(alignment: .leading) {
                            GeometryReader { textGeo in
                              let w = textGeo.size.width
                              let feather: CGFloat = min(18, w * 0.12)
                              let fillW = (w + feather) * progress
                              HStack(spacing: 0) {
                                Color.black
                                  .frame(width: max(0, fillW - feather))
                                LinearGradient(
                                  colors: [.black, .clear],
                                  startPoint: .leading,
                                  endPoint: .trailing
                                )
                                .frame(width: feather)
                              }
                              .animation(clock.draggingProgress == nil ? .linear(duration: 0.52) : nil, value: progress)
                            }
                          }
                          .allowsHitTesting(false)
                      }
                    }
                  if !line.translation.isEmpty {
                    Text(line.translation)
                      .font(.system(size: active ? (isWide ? 16 : 14) : (isWide ? 14 : 12.5), weight: .medium))
                      .foregroundStyle(
                        active
                          ? Color.white.opacity(0.76)
                          : (hovered ? Color.white.opacity(0.64) : Color.white.opacity(idleOpacity * 0.78))
                      )
                      .fixedSize(horizontal: false, vertical: true)
                  }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .blur(radius: blurRadius)

                Text(formatTime(line.time))
                  .font(.system(size: 11, weight: .medium, design: .monospaced))
                  .foregroundStyle(.white.opacity(0.62))
                  .frame(width: 42, alignment: .trailing)
                  .opacity(hovered && !active ? 1 : 0)
                  .transaction { $0.animation = nil }
              }
              .padding(.horizontal, 12)
              .padding(.vertical, 8)
              .background(
                RoundedRectangle(cornerRadius: 10)
                  .fill(hovered ? Color.white.opacity(0.09) : Color.clear)
                  .transaction { $0.animation = nil }
              )
              .contentShape(Rectangle())
              .animation(.easeOut(duration: 0.26), value: active)
              .onHover { isHover in
                if isHover {
                  hover.lyricId = line.id
                } else if hover.lyricId == line.id {
                  hover.lyricId = nil
                }
              }
              .onTapGesture {
                hover.lyricId = nil
                onSeek(line.time)
              }
              .id(line.id)
            }
            Color.clear.frame(height: edgePad)
          }
          .padding(.horizontal, 8)
          .background(HideScrollbarsAnchor())
        }
        .onHover { inside in
          if !inside {
            hover.lyricId = nil
          }
        }
        .scrollIndicators(.hidden)
        .mask(
          LinearGradient(
            stops: [
              .init(color: .clear, location: 0.0),
              .init(color: .black, location: 0.14),
              .init(color: .black, location: 0.84),
              .init(color: .clear, location: 1.0)
            ],
            startPoint: .top,
            endPoint: .bottom
          )
        )
        .onChange(of: clock.currentLyricIndex) { _, newIdx in
          guard newIdx >= 0 else { return }
          withAnimation(.easeOut(duration: 0.32)) {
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
  var tint: Color = .white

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
      Capsule().fill(tint).frame(width: 2.5, height: h0)
      Capsule().fill(tint).frame(width: 2.5, height: h1)
      Capsule().fill(tint).frame(width: 2.5, height: h2)
    }
    .frame(height: 14, alignment: .bottom)
    .animation(.easeInOut(duration: 0.15), value: h0)
  }
}

private struct SongRow: View, Equatable {
  let index: Int
  let song: Song
  let isCurrent: Bool
  let isPlaying: Bool
  let isLiked: Bool
  let isHovered: Bool
  let isLikeHovered: Bool
  let isHighlighted: Bool
  let showAlbumColumn: Bool
  let albumColumnWidth: CGFloat
  let onPlay: () -> Void
  let onToggleLike: () -> Void
  let onHoverChange: (Bool) -> Void
  let onLikeHoverChange: (Bool) -> Void

  static func == (lhs: SongRow, rhs: SongRow) -> Bool {
    lhs.index == rhs.index
      && lhs.song.id == rhs.song.id
      && lhs.isCurrent == rhs.isCurrent
      && lhs.isPlaying == rhs.isPlaying
      && lhs.isLiked == rhs.isLiked
      && lhs.isHovered == rhs.isHovered
      && lhs.isLikeHovered == rhs.isLikeHovered
      && lhs.isHighlighted == rhs.isHighlighted
      && lhs.showAlbumColumn == rhs.showAlbumColumn
      && lhs.albumColumnWidth == rhs.albumColumnWidth
  }

  var body: some View {
    HStack(spacing: 10) {
      ZStack {
        if isHovered {
          AppIcon(glyph: (isCurrent && isPlaying) ? .pause : .play, size: 13.5)
            .foregroundStyle(isCurrent ? Color.accentColor : Color.primary)
        } else if isCurrent {
          EqualizerBarsView(isPlaying: isPlaying, tint: Color.accentColor)
        } else {
          Text("\(index)")
            .font(.system(size: 11, weight: .medium, design: .monospaced))
            .foregroundStyle(.secondary.opacity(0.55))
        }
      }
      .frame(width: 24, height: 24)
      .transaction { $0.animation = nil }

      ZStack {
        Color.primary.opacity(0.06)
        CachedCoverView(url: song.coverThumbURL, cornerRadius: 7)
      }
      .frame(width: 40, height: 40)
      .clipShape(RoundedRectangle(cornerRadius: 7))
      .overlay(
        RoundedRectangle(cornerRadius: 7)
          .stroke(
            isCurrent ? Color.accentColor.opacity(0.34) : Color.primary.opacity(0.08),
            lineWidth: isCurrent ? 1 : 0.5
          )
      )
      .scaleEffect(isHovered ? 1.03 : 1.0)
      .shadow(
        color: (isCurrent && isPlaying)
          ? Color.accentColor.opacity(0.28)
          : (isHovered ? Color.black.opacity(0.16) : Color.black.opacity(0.06)),
        radius: isCurrent ? 7 : (isHovered ? 5 : 2),
        y: isCurrent ? 2 : 1
      )
      .animation(.easeOut(duration: 0.14), value: isHovered)

      VStack(alignment: .leading, spacing: 2.5) {
        Text(song.name)
          .font(.system(size: 13, weight: isCurrent ? .semibold : .medium))
          .foregroundStyle(isCurrent ? Color.accentColor : Color.primary)
          .lineLimit(1)
        Text(showAlbumColumn ? song.artist : "\(song.artist) · \(song.album)")
          .font(.system(size: 11.5))
          .foregroundStyle(.secondary)
          .lineLimit(1)
      }
      .frame(maxWidth: .infinity, alignment: .leading)

      if showAlbumColumn {
        Text(song.album)
          .font(.system(size: 11.5))
          .foregroundStyle(.secondary.opacity(0.72))
          .lineLimit(1)
          .frame(width: albumColumnWidth, alignment: .leading)
      }

      HStack(spacing: 4) {
        Button(action: onToggleLike) {
          AppIcon(glyph: isLiked ? .heartFill : .heartLine, size: 15.5)
            .foregroundStyle(isLiked ? .red : (isLikeHovered ? .primary.opacity(0.85) : .secondary.opacity(0.75)))
            .scaleEffect(isLiked ? 1.0 : 0.92)
            .animation(.spring(response: 0.26, dampingFraction: 0.52), value: isLiked)
            .frame(width: 28, height: 28)
            .background(isLikeHovered ? Color.primary.opacity(0.08) : Color.clear)
            .clipShape(Circle())
            .contentShape(Circle())
        }
        .buttonStyle(PressScaleButtonStyle())
        .onHover(perform: onLikeHoverChange)
        .opacity((isLiked || isHovered) ? 1.0 : 0.0)
        .allowsHitTesting(isLiked || isHovered)
        .transaction { $0.animation = nil }

        Text(formatTime(song.durationSec))
          .font(.system(size: 11, design: .monospaced))
          .foregroundStyle(isCurrent ? Color.accentColor.opacity(0.85) : Color.secondary.opacity(0.68))
          .frame(width: 40, alignment: .trailing)
      }
    }
    .padding(.leading, 12)
    .padding(.trailing, 10)
    .padding(.vertical, 7)
    .background {
      ZStack(alignment: .leading) {
        if isHighlighted {
          RoundedRectangle(cornerRadius: 9)
            .fill(Color.accentColor.opacity(0.22))
        } else if isCurrent {
          RoundedRectangle(cornerRadius: 9)
            .fill(
              LinearGradient(
                colors: [Color.accentColor.opacity(0.14), Color.accentColor.opacity(0.05)],
                startPoint: .leading,
                endPoint: .trailing
              )
            )
        } else if isHovered {
          RoundedRectangle(cornerRadius: 9)
            .fill(Color.primary.opacity(0.055))
            .transaction { $0.animation = nil }
        }

        if isCurrent {
          Capsule()
            .fill(Color.accentColor)
            .frame(width: 3, height: 20)
            .padding(.leading, 3)
            .shadow(color: Color.accentColor.opacity(0.45), radius: 4)
        }
      }
    }
    .overlay(
      RoundedRectangle(cornerRadius: 9)
        .stroke(
          isHighlighted
            ? Color.accentColor.opacity(0.55)
            : (isCurrent ? Color.accentColor.opacity(0.24) : Color.clear),
          lineWidth: isHighlighted ? 1 : 0.5
        )
    )
    .contentShape(RoundedRectangle(cornerRadius: 9))
    .onHover(perform: onHoverChange)
    .onTapGesture(perform: onPlay)
    .contextMenu {
      Button(isCurrent && isPlaying ? "暂停" : "播放") { onPlay() }
      Button(isLiked ? "取消喜欢" : "喜欢") { onToggleLike() }
      Divider()
      Button("拷贝歌名") {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString("\(song.name) - \(song.artist)", forType: .string)
      }
    }
  }
}

private final class HideScrollbarsNSView: NSView {
  private weak var configuredScrollView: NSScrollView?

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    configuredScrollView = nil
    hideEnclosingScrollbars()
    DispatchQueue.main.async { [weak self] in self?.hideEnclosingScrollbars() }
  }

  override func layout() {
    super.layout()
    if configuredScrollView == nil { hideEnclosingScrollbars() }
  }

  private func hideEnclosingScrollbars() {
    var cur: NSView? = superview
    while let v = cur {
      if let sv = v as? NSScrollView {
        configuredScrollView = sv
        var changed = false
        if sv.scrollerStyle != .overlay { sv.scrollerStyle = .overlay; changed = true }
        if sv.hasVerticalScroller { sv.hasVerticalScroller = false; changed = true }
        if sv.hasHorizontalScroller { sv.hasHorizontalScroller = false; changed = true }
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

private struct LyricStageCoverView: View {
  let url: URL?
  let songId: Int?
  let size: CGFloat
  let isPlaying: Bool

  var body: some View {
    let radius: CGFloat = size >= 300 ? 18 : 14
    ZStack {
      Color.white.opacity(0.08)
      AppIcon(glyph: .music, size: 52).foregroundStyle(.white.opacity(0.35))
      CachedCoverView(url: url, cornerRadius: radius)
        .id(songId)
        .transition(.opacity)
    }
    .frame(width: size, height: size)
    .clipShape(RoundedRectangle(cornerRadius: radius))
    .overlay(
      RoundedRectangle(cornerRadius: radius)
        .stroke(Color.white.opacity(0.22), lineWidth: 0.5)
    )
    .scaleEffect(isPlaying ? 1.0 : 0.93)
    .shadow(
      color: .black.opacity(isPlaying ? 0.42 : 0.18),
      radius: isPlaying ? 36 : 12,
      y: isPlaying ? 18 : 6
    )
    .shadow(
      color: .black.opacity(isPlaying ? 0.22 : 0.10),
      radius: 6,
      y: 2
    )
    .animation(.spring(response: 0.42, dampingFraction: 0.8), value: isPlaying)
    .animation(.easeInOut(duration: 0.28), value: songId)
  }
}

private struct ActionHUDView: View {
  let icon: String
  let progress: Double?
  let label: String?

  var body: some View {
    HStack(spacing: 8) {
      Image(systemName: icon)
        .font(.system(size: 13.5, weight: .semibold))
        .foregroundStyle(.primary)
      if let progress {
        ZStack(alignment: .leading) {
          Capsule()
            .fill(Color.primary.opacity(0.16))
            .frame(width: 72, height: 4)
          Capsule()
            .fill(Color.accentColor)
            .frame(width: max(0, 72 * CGFloat(min(max(progress, 0), 1))), height: 4)
        }
        .animation(.easeOut(duration: 0.12), value: progress)
      } else if let label {
        Text(label)
          .font(.system(size: 12, weight: .semibold, design: .monospaced))
          .foregroundStyle(.primary)
      }
    }
    .padding(.horizontal, 12)
    .padding(.vertical, 8)
    .background(.ultraThickMaterial)
    .clipShape(Capsule())
    .overlay(Capsule().stroke(Color.primary.opacity(0.14), lineWidth: 0.5))
    .shadow(color: .black.opacity(0.24), radius: 12, y: 4)
  }
}

private struct WindowVibrancyView: NSViewRepresentable {
  func makeNSView(context: Context) -> NSVisualEffectView {
    let v = NSVisualEffectView()
    v.material = .underWindowBackground
    v.blendingMode = .behindWindow
    v.state = .followsWindowActiveState
    return v
  }
  func updateNSView(_ nsView: NSVisualEffectView, context: Context) {}
}

private final class ScrollWheelNSView: NSView {
  var onScroll: ((CGFloat) -> Void)?
  private var monitor: Any?

  override func hitTest(_ point: NSPoint) -> NSView? { nil }

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    if window != nil {
      installMonitor()
    } else {
      removeMonitor()
    }
  }

  private func installMonitor() {
    guard monitor == nil else { return }
    monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
      guard let self, let win = self.window, event.window === win else { return event }
      let pt = self.convert(event.locationInWindow, from: nil)
      guard self.bounds.contains(pt) else { return event }
      let delta = event.scrollingDeltaY
      if abs(delta) > 0.1 {
        let step: CGFloat = event.hasPreciseScrollingDeltas ? (delta / 24.0) : delta
        self.onScroll?(step)
        return nil
      }
      return event
    }
  }

  private func removeMonitor() {
    if let monitor {
      NSEvent.removeMonitor(monitor)
      self.monitor = nil
    }
  }

  deinit {
    if let monitor {
      NSEvent.removeMonitor(monitor)
    }
  }
}

private struct ScrollWheelOverlay: NSViewRepresentable {
  let onScroll: (CGFloat) -> Void
  func makeNSView(context: Context) -> ScrollWheelNSView {
    let v = ScrollWheelNSView()
    v.onScroll = onScroll
    return v
  }
  func updateNSView(_ nsView: ScrollWheelNSView, context: Context) {
    nsView.onScroll = onScroll
  }
}

private struct ListAmbientWashView: View {
  @ObservedObject var loader: AmbientCoverLoader
  let url: URL?

  var body: some View {
    GeometryReader { geo in
      if let img = loader.cgImage {
        Image(decorative: img, scale: 1.0)
          .resizable()
          .scaledToFill()
          .frame(width: geo.size.width, height: 220)
          .scaleEffect(1.35)
          .saturation(1.45)
          .blur(radius: 68)
          .opacity(0.14)
          .clipped()
          .mask(
            LinearGradient(
              colors: [.black, .black.opacity(0.45), .clear],
              startPoint: .top,
              endPoint: .bottom
            )
          )
          .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
          .animation(.easeInOut(duration: 0.65), value: url)
      }
    }
    .onAppear { loader.load(url: url) }
    .onChange(of: url) { _, newURL in loader.load(url: newURL) }
  }
}

private struct HideScrollbarsAnchor: NSViewRepresentable {
  func makeNSView(context: Context) -> HideScrollbarsNSView { HideScrollbarsNSView() }
  func updateNSView(_ nsView: HideScrollbarsNSView, context: Context) {}
}
