# Opus

原生跨平台 Apple Music 风格音乐播放器，覆盖 **macOS 26+、iOS 26+ 与 iPadOS 26+**。  
前端基于 SwiftUI 原生复刻 Apple Music 的视觉层次与 Liquid Glass 交互体验；后端由 Rust 核心引擎（`opusCore`）驱动，保留 **Bilibili + 五平台多音源聚合解析（网易云 / QQ / 酷狗 / 酷我 / 咪咕）**，并内置 **网易云音乐与酷狗音乐账号登录**，用于同步账号公开资料、个人歌单与个性化推荐流。

---

## 核心特性

### 1. Apple Music 风格原生前端（macOS / iOS / iPadOS）
- **一致的视觉语言与深浅色体系**：提供「跟随系统 / 浅色 / 深色」三种外观模式及「跟随系统 / 简体中文 / English」即时中英语言偏好，遵循纯白与深邃黑底色、标志性绯红强调色（`#FA233B` / `#FF375F`）及跟随系统透明度的 macOS/iOS 26+ 原生 Liquid Glass 液态玻璃材质。应用图标统一采用亮白液态玻璃双音符母版。
- **macOS & iPadOS 桌面/平板布局**：
  - 左侧分组导航侧栏：`主页`、`搜索`、可折叠的`资料库`（最近添加、艺人、专辑、歌曲、喜爱歌曲、最近播放）与可折叠的`播放列表`（本地歌单及展示真实歌单封面的网易云 / 酷狗云端同步歌单）。
  - 底部居中悬浮 Liquid Glass 播放控制胶囊（与播放页样式与互斥播放模式完全统一），主页右上角头像合并账号登录与设置入口，最近添加页提供歌单导入入口。
- **iPhone 移动端布局**：
  - 底部三标签悬浮 Liquid Glass 导航栏（`主页` · `资料库` · `搜索`）与悬浮迷你播放条。
  - 专为小屏优化的资料库聚合入口、手势下滑收起的竖版「正在播放」页与系统文件导入。
- **主页发现流与资料库视图**：
  - 竖版编辑风轮播头卡（每日推荐、相似歌曲、艺人精选、私人漫游、私人雷达）、三行多列推荐曲目书架、推荐歌单与账号同步歌单。
  - 完整的艺人详情页（全幅背景模糊头图 + 热门歌曲 + 专辑）、专辑详情页、所有歌曲与最近添加视图。

### 2. 正在播放页、AMLL 逐字歌词与黑胶模式
- **Apple Music 26 桌面/平板全屏布局与音质徽章**：桌面与横屏平板复刻 Apple Music 26 角落悬浮液态玻璃胶囊（左上关闭与全屏、右上 AirPlay 与音量、右下歌词与待播清单切换），显示标准音质分级标签（`Hi-Res` / `无损` / `高品` / `标准` / `流畅` / `试听`），播放页与外层播放条保持随机与循环模式互斥一致。
- **歌曲平滑过渡（Crossfade）**：基于双 `AVPlayer` 等功率交叉淡入淡出引擎（设置中可开关并自定义 1–12 秒过渡时长），自动衔接曲目结尾与手动切歌。
- **官方 AMLL 逐字动态歌词**：通过内嵌离线 `WKWebView` 运行 `@applemusic-like-lyrics/core` `DomLyricPlayer`，支持逐字/逐音节扫光、长音节缩放辉光、背景人声（`x-bg`）、译文/罗马音、对唱分栏、渐进模糊与点按跳转。歌词按 **AMLL 精修 TTML → 网易云 YRC → QQ 加密 QRC → LRC 回退** 多源匹配并本地缓存。
- **拟物黑胶与节拍水波纹**：关闭歌词后自动切换为居中黑胶唱片视图，实时分析音频低频鼓点驱动由中心向外扩散的水波纹动效（支持在设置中开关）。
- **全屏沉浸模式（macOS）**：支持按 `F` 键一键进入/退出全屏；在全屏播放页静置鼠标后自动隐藏控制按钮与光标（支持在设置中开关）。

### 3. 网易云音乐 & 酷狗音乐账号同步
- **多种安全登录方式**：
  - **网易云音乐**：支持 App 二维码扫码登录（实时展示扫码昵称与头像状态）、内嵌独立无痕官方网页登录以及手动 Cookie 登录。
  - **酷狗音乐**：支持 App 二维码扫码登录与账号凭据登录。
- **同步范围**：获取并展示账号公开信息（头像、昵称、UID、等级/会员标识、个性签名），拉取用户个人歌单与收藏歌单、每日推荐、私人雷达与精选推荐歌单；云端歌单支持直接浏览、播放或一键保存至本地资料库。
- **音源解耦与隐私**：账号登录仅用于同步资料、歌单与推荐，**实际音频解析与播放完整保留 Opus 原有多音源引擎**；所有账号会话仅保存在本机应用数据目录，不上传至任何第三方服务器。

### 4. 多音源播放核心与缓存引擎（`opusCore`）
- **双音源体系**：
  - **Bilibili**：WBI 签名搜索、DASH 高码率音频流解析与视频/收藏夹导入。
  - **五平台聚合解析（网易云 / QQ / 酷狗 / 酷我 / 咪咕）**：搜索结果本地降噪重排（过滤翻唱/伴奏/Live/串烧），冷解析采用有界并发竞速与首个完整音频胜出策略，结合带签名 QQ 搜索跨源保守恢复、试听片段识别及 B 站兜底检索。
- **流畅切歌体验**：支持同曲 single-flight 合并与下一首后台低优先级预取；默认列表循环，遇到无可用音源的曲目自动安全跳过；音频、封面、波形与歌词全部持久化缓存于本机，并支持在设置页分类清理。
- **歌单导入**：支持粘贴网易云 / QQ / 酷狗（含 `gcid_` 分享链接）/ B 站链接（上限 2000 首）、文本曲目列表以及 `.txt` / `.m3u` / `.m3u8` / `.json` 本地歌单文件。

### 5. Apple 生态原生集成
- 完整接入 `MPNowPlayingInfoCenter` 与 `MPRemoteCommandCenter`（系统媒体键、控制中心、锁屏进度拖动与喜爱星标交互）。
- iOS / iPadOS 采用 `AVAudioSession` `.longFormAudio` 策略原生支持 **锁屏与灵动岛（Dynamic Island）正在播放**（封面缩略图、动态声波、展开控制与喜爱星标）、后台播放、耳机拔出中断处理与原生 AirPlay 路由选择器。
- macOS 支持关闭主窗口后继续后台播放（可配置）及完整键盘快捷键。

---

## 系统架构

```text
┌─────────────────────────── Opus App (SwiftUI, macOS / iOS / iPadOS) ───────────────────────────┐
│  RootView · SidebarView · HomeView · LibraryViews · SearchView · CollectionDetailView          │
│  NowPlayingView · LyricsView (AMLL WKWebView) · PlayerBarView · QueueView · AccountSheet       │
│  SettingsView · ImportPlaylistSheet · AppModel (@Observable, @MainActor)                       │
│  PlayerEngine (AVPlayer) · AudioBeatAnalyzer · NowPlayingCenter · ArtworkStore                 │
│  CoreBridge ──► CAuraCore (C 头文件 + modulemap / XCFramework)                                  │
└──────────────────────────────────────────────┬─────────────────────────────────────────────────┘
                                               │ C ABI · JSON Envelope (snake_case <-> camelCase)
┌──────────────────────────────────────────────▼─────────────────────────────────────────────────┐
│                                 libauracore.a (Rust · opusCore)                                │
│  lib.rs (Core + C ABI) · accounts.rs (网易云/酷狗登录与发现流) · queue.rs · library.rs           │
│  playlist.rs · cache.rs · lyrics.rs · waveform.rs · metadata.rs · http.rs                      │
│  adapters/{bilibili, lx, music_playlists}.rs                                                   │
└────────────────────────────────────────────────────────────────────────────────────────────────┘
```

- **跨语言协议**：所有 FFI 调用统一返回 `{"ok": true, "data": ..., "error": null}` JSON 信封；`opusCore` 负责网络请求、协议加解密（纯 Rust 实现）、缓存与状态机持久化，Swift 层专注 UI、音频输出与系统交互。
- **数据目录**：macOS 默认位于 `~/Library/Application Support/AuraMusic`（iOS 位于应用沙盒 `Application Support/AuraMusic`，可通过环境变量 `AURA_DATA_DIR` 覆盖）：
  - `library.json`（本地歌单 / 喜爱歌曲 / 最近播放）
  - `queue.json`（播放队列、进度与循环状态）
  - `accounts.json`（本机网易云 / 酷狗会话与公开资料）
  - `cache/{audio, meta, covers, waveforms, lyrics}/`（分级本地缓存）

---

## 目录结构

```text
music-player/
├── opusCore/                           # Rust 核心库（staticlib + rlib + CLI）
│   └── src/
│       ├── lib.rs                      # Core 入口与 C ABI 导出
│       ├── model.rs                    # 曲目、歌单、账号与发现流数据模型
│       ├── accounts.rs                 # 网易云 / 酷狗扫码与 Cookie 登录、公开资料、云端歌单与推荐
│       ├── adapters/
│       │   ├── bilibili.rs             # Bilibili 搜索、DASH 音频解析与收藏夹
│       │   ├── lx.rs                   # 五平台搜索、重排、多路并发解析与跨源恢复
│       │   └── music_playlists.rs      # 外部平台歌单链接解析
│       ├── queue.rs                    # 队列状态机与异步合并写盘
│       ├── library.rs                  # 资料库管理与持久化
│       ├── playlist.rs                 # 链接 / 文本 / 文件歌单导入与引导歌单
│       ├── lyrics.rs                   # AMLL TTML / YRC / QRC / LRC 多源歌词引擎
│       ├── cache.rs                    # 音频、封面、波形与歌词缓存管理
│       ├── waveform.rs                 # 音频波形峰值分析
│       ├── metadata.rs                 # 本地音频标签与封面提取
│       └── bin/aura-cli.rs             # 命令行调试工具
├── opusMusic/                          # macOS Swift Package（同时为 iOS 共享 Swift 源码）
│   ├── Sources/
│   │   ├── CAuraCore/                  # C 头文件、module.modulemap 与静态库输出目录
│   │   └── AuraMusic/
│   │       ├── AppModel.swift          # 全局状态、导航栈、账号与发现流调度
│   │       ├── CoreBridge.swift        # Swift <-> Rust FFI 桥接层
│   │       ├── Models.swift            # Swift 数据模型
│   │       ├── PlayerEngine.swift      # AVPlayer 音频播放引擎
│   │       ├── AudioBeatAnalyzer.swift # 实时节拍能量分析（黑胶水波纹）
│   │       ├── ArtworkStore.swift      # 分桶缩略图内存/磁盘封面缓存
│   │       ├── Platform.swift          # macOS / iOS 跨平台适配层
│   │       ├── Theme.swift             # Apple Music 视觉主题与 Liquid Glass 样式
│   │       ├── System/NowPlayingCenter.swift
│   │       └── Views/                  # HomeView、SidebarView、LibraryViews、AccountSheet、NowPlayingView 等
│   ├── LyricsWeb/                      # AMLL 歌词 WebView 桥接源码
│   └── Resources/                      # Info.plist、图标资源与离线 AMLL 资源包
├── opusIOS/                            # iOS & iPadOS Universal Xcode 工程（详见 opusIOS/README.md）
├── scripts/
│   ├── build.sh                        # macOS 一键构建脚本（Rust -> Swift -> dist/Opus.app）
│   └── build-ios.sh                    # iOS / iPadOS XCFramework 构建脚本
├── docs/                               # 音频解析性能与动态歌词技术笔记
└── .github/workflows/                  # iOS / iPadOS 自动构建与发布工作流
```

---

## 构建与运行

### 环境要求
- **macOS**：macOS 26+、Swift 6 命令行工具（或 Xcode 26+）、Rust 1.80+；可选 `ffmpeg`（用于部分格式的波形解析兜底）。
- **iOS / iPadOS**：Xcode 26+、Rust 1.80+（含 `aarch64-apple-ios` 与 `aarch64-apple-ios-sim` targets）。

### 构建 macOS 应用

```bash
# Release 构建并打包为 dist/Opus.app
./scripts/build.sh release
open dist/Opus.app

# Debug 构建（包含命令行界面冒烟测试入口）
./scripts/build.sh debug
```

> 说明：仅安装 Command Line Tools 而未安装完整 Xcode 时，`SwiftUIMacros` 插件不可用；项目通过 `Compat.swift` 中的 `typealias AuraState = SwiftUI.State` 保持 Command Line Tools 与 Xcode 双环境无缝编译。

### 构建 iOS & iPadOS 应用

详细步骤请参阅 [opusIOS/README.md](opusIOS/README.md)：

```bash
# 1. 编译 Rust XCFramework（真机 + 模拟器）与离线 AMLL 资源
./scripts/build-ios.sh release

# 2. 在 Xcode 26+ 中打开 opusIOS/opusIOS.xcodeproj 选择开发团队并运行
open opusIOS/opusIOS.xcodeproj
```

### Rust 单元测试与命令行工具

```bash
cd opusCore

# 运行核心单元测试
cargo test --lib

# 使用 aura-cli 进行搜索、账号登录、发现流与歌单调试
cargo run --bin aura-cli -- --data /tmp/opus-cli <subcommand>
# 常用子命令：
#   search <bilibili|netease|qq|kugou|kuwo|migu> <关键词> [limit]
#   resolve <source> <id> [title] [artist] [duration_ms] [extra]
#   lyrics <歌名> [歌手] [duration_ms] [source]
#   accounts
#   qr-create <netease|kugou>
#   discover
#   remote-playlist <netease|kugou> <playlist_id>
#   import <link|text|file> <payload> [name] [source]
#   library | queue | cache [stats|clear <what>] | bootstrap | version
```

---

## 快捷键（macOS）

| 功能 | 快捷键 |
| --- | --- |
| 播放 / 暂停 | `Space` 或 `⌘⇧P` |
| 下一首 / 上一首 | `⌘→` / `⌘←` |
| 随机播放 / 切换循环模式 | `⌘⇧S` / `⌘⇧R` |
| 打开或收起「正在播放」 | `⌘⇧N`（`Esc` 关闭当前浮层） |
| 切换全屏 / 沉浸式播放页 | `F` |
| 显示或隐藏歌词（切换黑胶视图） | `⌘⇧G` |
| 显示或隐藏播放队列 | `⌥⌘Q` |
| 喜爱 / 取消喜爱当前歌曲 | `⌘⇧L` |
| 主页 / 搜索 / 喜爱歌曲 / 最近播放 | `⌘1` / `⌘2` / `⌘3` / `⌘4` |
| 导入歌单 | `⌘I` |
| 打开设置 | `⌘,` |

---

## 技术文档与说明

- [音频解析与切歌性能说明](docs/audio-resolution.md)：并发竞速解析、签名搜索跨源恢复、single-flight 与预取基准。
- [Apple Music 播放内核与动态歌词笔记](docs/apple-music-re-and-lyrics.md)：动态逐字歌词架构选型与渲染性能优化记录。
- [iOS & iPadOS 构建说明](opusIOS/README.md)：Universal 工程结构、签名配置与多端适配细节。

### 已知限制与声明
- 在线音源解析、公开歌单读取与账号接口依赖于对应音乐平台的公开网络协议，可用性、码率及试听限制会随平台策略变化。
- 内嵌歌词引擎组件 `@applemusic-like-lyrics/core` 遵循 AGPL-3.0-only 开源许可（对应 LICENSE 文件随离线资源与安装包一同分发）。
- 本项目仅供个人学习、技术研究与日常音乐欣赏使用，请勿用于商业用途或大规模抓取。
