# PureMusic

面向 macOS（Apple Silicon, macOS 14.0+）的极简原生网易云音乐客户端。全原生 Swift / AppKit / SwiftUI / AVFoundation 编写，零第三方依赖，采用**双进程拆壳架构**，后台常驻播放内存控制在 **~34 MB**（相比 Electron 方案降低 95%+）。

## 功能特性

- **账号与歌单**：支持网易云 `MUSIC_U` Cookie 登录（本地 `0600` 权限持久化，无需钥匙串弹窗），自动加载「我喜欢」全部歌单（首屏 200 首 + 后台分批补齐）、红心收藏/取消、全库关键词搜索。
- **高保真播放**：支持 `无损 (FLAC) / 极高 / 较高 / 标准` 音质切换，开启 `AVURLAssetPreferPreciseDurationAndTimingKey` 与零容差 `seek`，解决远程 FLAC 流跳转/续播时钟漂移；支持过期音源自动重试、断点续播、顺序/单曲循环/随机播放与静音记忆。
- **原生歌词与交互**：
  - 全屏歌词抽屉：支持翻译双语展示、自动居中滚动、点击任意歌词行精准跳转、LRC `[offset:±ms]` 偏移与 `[mm:ss:xx]` 兼容。
  - 悬浮播放列表抽屉：毛玻璃悬浮卡片、自动定位当前播放曲目、单曲移除与一键清空。
  - 底部控制栏：拖拽预览进度条（松手提交 `seek`），音量/音质/播放模式均为 0.3s 防误触 hover 毛玻璃浮层。
- **macOS 顶栏与系统集成**：
  - 紧凑型顶栏歌词（`112pt`）：采用纯 `CATextLayer` + GPU `CABasicAnimation`，实现长歌词 60/120fps 丝滑横向滚动与卡拉 OK 双层进度高亮。
  - 悬停切换 4 键播控（上一首 / 播放暂停 / 下一首 / 唤起主窗口），右键打开快捷菜单；兼容 macOS 27 `NSStatusItem.view` 自定义视图渲染。
  - 接入 `MPNowPlayingInfoCenter` 与 `MPRemoteCommandCenter`，支持系统媒体键与控制中心播控。

## 双进程拆壳架构

应用包 `PureMusic.app` 内包含两个独立编译的二进制，彻底剥离后台常驻进程的 SwiftUI / Metal / 图片缓存开销：

```mermaid
flowchart LR
  subgraph Core["PureMusic 后台常驻进程 (.accessory, ~34 MB)"]
    CM["CoreMain.swift\n生命周期与顶栏管理"]
    PE["PlayerEngine.swift\nAVPlayer / MediaPlayer / 状态机"]
    API["NeteaseAPI.swift + NeteaseCrypto.swift\nweapi 加密与网易云接口"]
    SB["StatusBarPlayerView.swift\nCATextLayer GPU 滚动歌词"]
    SRV["IPCSocketServer\nUnix Domain Socket (0600)"]
    CM --> PE
    CM --> SB
    CM <--> SRV
    PE --> API
  end

  subgraph UI["PureMusicUI 前台按需进程 (.regular, 关窗 10s 后自退)"]
    UM["UIMain.swift\nPureMusicWindow 与窗口生命周期"]
    CV["ContentView.swift\nSwiftUI 主界面 / 抽屉 / 浮层"]
    PS["PlayerStore.swift\n状态代理 (ObservableObject)"]
    IC["ImageCache.swift\n20 MB 封面缓存"]
    CLI["IPCSocketClient"]
    UM --> CV
    CV --> PS
    CV --> IC
    PS <--> CLI
  end

  SRV <-->|"NDJSON / ipc.sock"| CLI
```

### 进程生命周期

1. **启动**：`PureMusic` 作为 `.accessory` 后台守护进程启动，初始化 `IPCSocketServer`、顶栏视图与上次播放状态，并拉起子进程 `PureMusicUI`。
2. **重入唤起**：再次启动 `PureMusic.app` 时，新进程通过 `IPCSocketClient.sendOneShot(.showWindow)` 通知已有 Core 进程激活或重新拉起 `PureMusicUI`，自身立即退出。
3. **后台回收**：关闭主窗口（`Cmd+W` / 点击红灯）后，`PureMusicUI` 隐藏窗口并在 **10 秒后自动退出**，由操作系统彻底回收 SwiftUI、Metal 与封面图缓存内存；最小化到程序坞（`Cmd+M`）保持 UI 进程存活。
4. **完全退出**：通过 `Cmd+Q` 或顶栏右键「退出 PureMusic」发送 `.quit`，Core 进程保存当前播放进度后同步关闭 `PureMusicUI` 与 socket。

### IPC 通信协议（`IPCProtocol.swift`）

- 通道：用户私有 Unix Domain Socket `~/Library/Application Support/PureMusic/ipc.sock`（权限 `0600`，路径超长时回退 `/tmp/puremusic-<uid>.sock`）。
- 编码：按换行符分隔的 JSON（NDJSON），`IPCSocketServer` 支持多客户端连接池，单次唤起不会踢断已连接的 UI 窗口。
- 同步策略：
  - 首次连接与歌单/曲目/状态变更：推送完整 `PlayerSnapshot`。
  - 播放进度与歌词换行：推送轻量 `.progress(currentTime, duration, currentLyricIndex)`，避免高频序列化完整歌单。

## 目录与模块说明

```text
PureMusic/
├── build.sh                         # 零依赖 swiftc 双二进制编译、打包与 ad-hoc 签名脚本
├── Resources/                       # 静态资源（AppIcon.icns / tray-icon / iconfont / remixicon）
└── Sources/
    ├── Models.swift                 # 共享数据模型（Song / UserProfile / PlayMode / AudioQuality / LyricLine）
    ├── IPCProtocol.swift            # NDJSON 协议定义、Unix Domain Socket 服务端与客户端
    ├── NeteaseCrypto.swift          # 网易云 weapi AES-CBC + 1024-bit RSA 加密实现
    ├── NeteaseAPI.swift             # 账号、我喜欢、搜索、音源解析（/url/v1 + 回退）与 LRC 解析
    ├── PlayerEngine.swift           # 核心播放引擎（AVPlayer、FLAC 精确寻址、NowPlaying、状态持久化）
    ├── StatusBarPlayerView.swift    # macOS 顶栏视图（CATextLayer GPU 连续滚动 + 悬停 4 键播控）
    ├── CoreMain.swift               # 后台守护进程入口（不链接 SwiftUI / CoreText）
    ├── PlayerStore.swift            # 前台 UI 侧状态镜像与指令转发层
    ├── ImageCache.swift             # 20 MB NSCache 封面缓存与无 URLCache 的独立网络会话
    ├── AppIcons.swift               # 图标字体注册与矢量图标渲染组件
    ├── ContentView.swift            # 主窗口视图（顶栏搜索、歌曲列表、歌词/队列抽屉、底栏浮层）
    └── UIMain.swift                 # 前台 UI 进程入口、PureMusicWindow 标题栏点击穿透与自退调度
```

## 构建与运行

### 环境要求

- macOS 14.0+（Apple Silicon / ARM64）
- 已安装 Xcode Command Line Tools（提供 `swiftc` 与 `codesign`）

### 编译打包

```bash
bash build.sh
```

构建完成后会在 `dist/PureMusic.app` 生成可执行应用包（约 `4.3 MB`），脚本会自动校验 Core 二进制未链接 `SwiftUI` 并执行 ad-hoc 签名。

### 运行与更新提示

由于 Core 进程在关窗后常驻后台，重新编译覆盖 `PureMusic.app` 后，需先右键顶栏选择 **退出 PureMusic**（或按 `Cmd+Q`）结束旧进程，再重新打开新包。

## 本地数据存储

- **登录 Cookie**：`~/Library/Application Support/PureMusic/cookie`（`0600` 权限，仅当前用户可读）
- **IPC Socket**：`~/Library/Application Support/PureMusic/ipc.sock`（`0600` 权限，退出时清理）
- **播放偏好与断点**：`UserDefaults`（保存音量、播放模式、音质、当前标签页、上次播放歌曲与时间）

## 开发约束与已知细节

- **直接 `swiftc` 编译约束**：项目不使用 Xcode 工程或 SwiftPM，源码中避免使用 `@State` 宏（状态统一收敛在 `ContentUIState: ObservableObject` 中）。
- **macOS 自动填充抑制**：`UIMain` 启动时显式关闭 `NSAutoFillHeuristicControllerEnabled` 与 `NSAutomaticTextCompletionEnabled`，避免系统拉起额外的 `自动填充 (PureMusic)` XPC 辅助进程。
- **顶栏点击坐标**：macOS 27 `NSStatusBarWindow` 场景下 `mouseDown` 的 `event.locationInWindow` 存在横向偏移，`StatusBarPlayerView` 统一通过 `NSEvent.mouseLocation` 经屏幕坐标转换定位按钮槽位。
