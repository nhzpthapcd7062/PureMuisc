# PureMusic

macOS 原生网易云音乐客户端（Apple Silicon，macOS 14.0+）。纯 Swift 编写，零第三方依赖，后台常驻内存约 26 MB。

## 运行效果（macOS）

<video src="MacOS/video/demo.mp4" controls autoplay loop muted playsinline width="100%"></video>

> 当前预览器不支持内联播放时，可直接打开 [MacOS/video/demo.mp4](MacOS/video/demo.mp4)。

## 构建和运行（macOS）

需要 macOS 14.0+（ARM64）和 Xcode Command Line Tools。

```bash
bash MacOS/build.sh
```

打包结果在 `MacOS/dist/PureMusic.app`（约 4.9 MB）。

> 重新编译后，如果旧版本还在后台跑，先右键顶栏点 **退出 PureMusic**（或 `Cmd+Q`），再打开新包。

## 主要功能

- **登录和歌单**：粘贴网易云 `MUSIC_U` Cookie 登录，自动拉取「我喜欢」全部歌曲（先出前 200 首，剩下的后台补齐），支持红心收藏和全库搜索。
- **播放**：支持 `无损 / 极高 / 较高 / 标准` 音质、精准进度条拖拽、失效链接自动重试、无音源自动跳过、暂停 60 秒释放播放器并记住断点、顺序/单曲/随机播放、音量滚轮调节。
- **歌词和队列**：
  - 歌词页：根据封面取主色做氛围背景和逐字进度高亮，支持双语翻译、自动居中滚动、点击任意行跳转。
  - 播放列表：右侧毛玻璃抽屉，支持定位当前歌、单曲删除和一键清空。
- **顶栏和系统媒体键**：顶栏常驻滚动歌词（没词时缩成小图标），鼠标移上去切 4 键播控，右键开菜单；支持键盘媒体键和系统控制中心。

## 快捷键

| 快捷键 | 作用 |
| :--- | :--- |
| `Space` | 播放 / 暂停 |
| `←` / `→` | 快退 / 快进 5 秒 |
| `⌘←` / `⌘→` | 上一首 / 下一首 |
| `↑` / `↓` | 音量 ±5% |
| `⌘F` | 搜索 |
| `⌘L` | 打开 / 关闭歌词页 |
| `⌘⇧P` | 打开 / 关闭播放列表 |
| `Esc` | 依次关闭队列 / 歌词页 / 搜索栏 |
| `⌘W` / `⌘M` / `⌘Q` | 关窗转后台 / 最小化 / 彻底退出 |

## 双进程结构

为了压内存，App 拆成两个独立进程，通过本地 Unix Socket（NDJSON）通信：

- **`PureMusic`（后台常驻）**：负责播放、网易云接口和顶栏歌词，不链接 `SwiftUI`。
- **`PureMusicUI`（前台按需）**：负责主窗口界面，关窗 10 秒后自动退出，把 SwiftUI 和 Metal 内存全部还给系统；点顶栏或重开 App 时再拉起。

```text
PureMusic/
├── MacOS/                                # macOS 客户端（Swift / SwiftUI / AppKit）
│   ├── build.sh                          # swiftc 编译、打包、ad-hoc 签名
│   ├── Resources/                        # 图标资源（AppIcon.icns / icon.png / tray-icon）
│   ├── video/
│   │   └── demo.mp4                      # 客户端页面演示视频
│   └── Sources/
│       ├── Shared/
│       │   ├── Models.swift              # 数据模型（歌曲、账号、音质、播放模式、歌词）
│       │   └── IPCProtocol.swift         # 进程通信协议 + 非阻塞 Unix Socket
│       ├── Core/                         # 后台进程（零 SwiftUI）
│       │   ├── CoreMain.swift            # 入口、顶栏菜单、拉起/管理 UI 进程
│       │   ├── PlayerEngine.swift        # AVPlayer 播放控制、断点、系统媒体键
│       │   ├── NeteaseAPI.swift          # 网易云接口与 LRC 解析
│       │   ├── NeteaseCrypto.swift       # weapi AES + RSA 加密
│       │   └── StatusBarPlayerView.swift # 顶栏滚动歌词与悬停播控
│       └── UI/                           # 前台进程（关窗 10s 自退）
│           ├── UIMain.swift              # 入口、窗口快捷键、标题栏点击处理
│           ├── ContentView.swift         # 主界面、列表、歌词页、队列抽屉、底栏
│           ├── PlayerStore.swift         # UI 状态同步与高频播放时钟
│           ├── ImageCache.swift          # 8 MB 内存 + 磁盘封面缓存、封面取色
│           └── AppIcons.swift            # Canvas 手绘矢量图标
├── Android/                              # Android 客户端（待开发）
└── Windows/                              # Windows 客户端（待开发）
```

## 本地文件

- **Cookie**：`~/Library/Application Support/PureMusic/cookie`（`0600` 权限）
- **IPC Socket**：`~/Library/Application Support/PureMusic/ipc.sock`（路径过长时退到 `/tmp/puremusic-<uid>.sock`）
- **封面缓存**：`~/Library/Caches/PureMusic/covers`（超 400 张自动清到 350 张 / 40 MB）
- **偏好与断点**：`UserDefaults`（音量、音质、播放模式、上次播放歌曲和进度、窗口大小位置）

## 开发注意点

- 直接用 `swiftc` 编译，不走 Xcode 工程，源码里不要用 `@State` 宏（UI 状态放 `ContentUIState` / `HoverStore`）。
- 默认窗口 `960×720`（最小 `760×520`），`UIMain` 里关了 `hosting.sizingOptions` 防止 SwiftUI 把窗口缩回最小尺寸。
- 启动时关了 macOS 自动填充，防止系统多起一个辅助 XPC 进程。
- 顶栏按钮点击用 `NSEvent.mouseLocation` 转坐标，绕开 macOS 27 `NSStatusBarWindow` 的横向偏移。
