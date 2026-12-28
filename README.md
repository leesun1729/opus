<div align="center">

<img src="docs/media/hero-showcase.png" alt="Opus — Native Liquid Glass Music Player for macOS, iOS, and iPadOS" width="100%" />

<h1>Opus</h1>

<p><strong>原生跨平台 Liquid Glass 音乐播放器 · SwiftUI + Rust</strong></p>

<p>
  <a href="https://github.com/leesun1729/opus/releases/tag/v0.7.0"><img src="https://img.shields.io/badge/release-v0.7.0-FA2D48?style=flat-square&logo=apple&logoColor=white" alt="Release v0.7.0" /></a>
  <img src="https://img.shields.io/badge/platform-macOS%2026%2B%20%7C%20iOS%2026%2B%20%7C%20iPadOS%2026%2B-111116?style=flat-square" alt="Platforms" />
  <img src="https://img.shields.io/badge/engine-SwiftUI%20%2B%20Rust%20opusCore-EA580C?style=flat-square&logo=rust&logoColor=white" alt="Engine" />
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-MIT-2563EB?style=flat-square" alt="MIT License" /></a>
</p>

<p>
  <a href="https://github.com/leesun1729/opus/releases/tag/v0.7.0">下载发布版</a> ·
  <a href="#宣传片与动态预览">宣传片</a> ·
  <a href="#界面与交互画廊">功能展示</a> ·
  <a href="#核心特性">核心特性</a> ·
  <a href="#安装与从源码构建">构建指南</a> ·
  <a href="#免责声明">免责声明</a> ·
  <a href="#开源协议与第三方许可">开源协议</a>
</p>

</div>

---

## 宣传片与动态预览

<p align="center">
  <img src="docs/media/demo-launch.gif" alt="Opus 1080p60 Launch Film Highlight Montage" width="92%" />
</p>

<p align="center">
  <a href="https://github.com/leesun1729/opus/releases/download/v0.7.0/opus-launch.mp4">
    <img src="docs/media/video-poster.png" alt="点击观看 Opus 1080p 60fps 完整宣传片（含原创配乐）" width="92%" />
  </a>
  <br />
  <sub>点击海报观看完整 <strong>28 秒 · 1080p · 60 fps</strong> 实录动效宣传片（含真实账号录屏、文字跳跃、水墨转移与原创 118 BPM 配乐，−14.5 LUFS 母带响度）· <a href="promo/CREDITS.md">制作与素材说明</a></sub>
</p>

---

## 界面与交互画廊

<table>
  <tr>
    <td width="50%" align="center">
      <img src="docs/media/mac-home.png" alt="macOS 深色主页" width="100%" /><br />
      <sub><strong>macOS 主页</strong> — 原生 Liquid Glass 玻璃侧边栏与自适应浅/深色主题</sub>
    </td>
    <td width="50%" align="center">
      <img src="docs/media/mac-playlist.png" alt="macOS 全窗口封面氛围歌单" width="100%" /><br />
      <sub><strong>全窗口封面氛围渲染</strong> — 主色调从封面无缝蔓延至侧边栏与工具栏</sub>
    </td>
  </tr>
  <tr>
    <td width="50%" align="center">
      <img src="docs/media/mac-lyrics.png" alt="AMLL 逐字歌词" width="100%" /><br />
      <sub><strong>AMLL 逐字歌词</strong> — 弹簧景深模糊与逐字高亮同步（支持译文与音译）</sub>
    </td>
    <td width="50%" align="center">
      <img src="docs/media/mac-vinyl.png" alt="拟物黑胶与节拍水波纹" width="100%" /><br />
      <sub><strong>拟物黑胶模式</strong> — 透明压纹唱片、唱臂与随节拍扩散的光学水波纹</sub>
    </td>
  </tr>
</table>

<p align="center">
  <img src="docs/media/demo-lyrics-vinyl.gif" alt="AMLL 歌词切换至黑胶节拍水波纹演示" width="84%" /><br />
  <sub>逐字歌词 → 拟物黑胶与节拍水波纹无缝切换</sub>
</p>

<p align="center">
  <img src="docs/media/ios-trio.png" alt="iPhone 18 Pro 三联界面" width="96%" /><br />
  <sub><strong>iOS 26 原生体验</strong> — 每日推荐、无边界原比例渐变封面播放页、全屏氛围歌单与浮动 Liquid Glass 标签栏</sub>
</p>

<p align="center">
  <img src="docs/media/ipad-home.png" alt="iPad Pro 13 英寸主页" width="84%" /><br />
  <sub><strong>iPadOS 26 适配</strong> — 为大屏重新编排的顶部胶囊导航、推荐流与曲库布局</sub>
</p>

---

## 核心特性

- **原生 Liquid Glass 设计语言** — 完整复刻现代 Apple Music 的视觉层次、玻璃透明度与浅/深色系统同步；macOS、iOS 与 iPadOS 共享统一的设计规范。
- **全屏封面氛围与无边界渲染** — 歌单、每日推荐、私人雷达与艺人页面均支持封面主色调全屏沉浸渲染；iOS 播放页保留原图比例并向四周自然光学虚化渐变。
- **AMLL 逐字歌词与黑胶水波纹** — 内置离线 [AMLL](https://github.com/Steve-xmh/applemusic-like-lyrics) 逐字歌词引擎，支持弹簧景深与沉浸自动隐藏；关闭歌词时切换为拟物黑胶盘与实时节拍水波纹（均提供独立开关）。
- **多源聚合与高音质优先** — 智能聚合公开音源与歌词匹配，优先播放高品、无损及 Hi-Res 音质版本，并在 UI 中提供清晰的音质标签。
- **云端账号与歌单同步** — 支持网易云音乐与酷狗音乐登录，自动拉取完整歌单列表（含分页）及封面同步，支持云端歌单自定义排序、删除与恢复。
- **Rust 原生核心引擎** — 零 Electron 依赖。播放调度、多源搜索、歌词解析、音频解析、歌单导入与缓存均由 Rust 静态库 `opusCore` 驱动，macOS 安装包仅约 **4 MB**。
- **原生系统集成** — 支持锁屏控制中心与媒体键、灵动岛/Now Playing 元数据同步、中英文语言偏好切换与歌曲平滑过渡。

---

## 系统架构

```text
┌─────────────────────────────────────────────────────────────────┐
│                    SwiftUI Native Shells                        │
│        macOS (opusMusic)   ·   iOS & iPadOS (opusIOS)           │
│     Liquid Glass UI · AVPlayer · NowPlayingCenter · AMLL        │
└───────────────────────────────┬─────────────────────────────────┘
                                │  C FFI (static library / xcframework)
┌───────────────────────────────▼─────────────────────────────────┐
│                      Rust Core (opusCore)                       │
│   Multi-source Aggregation · Lyrics Matching · Playlist Import  │
│      NetEase & Kugou Account Sync · Cache · Waveform/Audio      │
└─────────────────────────────────────────────────────────────────┘
```

| 目录 | 说明 |
| --- | --- |
| `opusCore/` | Rust 核心库 `auracore` 与调试工具 `aura-cli`（含完整单元测试） |
| `opusMusic/` | SwiftUI 共享视图、状态模型、AMLL 离线歌词资源与 macOS 目标 |
| `opusIOS/` | iOS 26 / iPadOS 26 Xcode 工程与 `CAuraCore.xcframework` |
| `scripts/` | macOS 一键构建与打包脚本（`build.sh`） |
| `promo/` | 本项目宣传片与 README 视觉资产的可复现构建源码（`score.py`、`render.swift`、`mix.py`、`make_gifs.sh`） |

---

## 安装与从源码构建

### 下载预编译安装包

前往 [GitHub Releases · v0.7.0](https://github.com/leesun1729/opus/releases/tag/v0.7.0) 获取：

- **`opus-v0.7.0.dmg`** — macOS 26+（Apple Silicon，约 4.0 MB）
- **`opus-v0.7.0-ios-ipados.ipa`** — iOS 26+ / iPadOS 26+（需自签或侧载，约 6.1 MB）
- **`opus-launch.mp4`** — 1080p 60fps 宣传片（26 秒，约 18 MB）

> [!NOTE]
> macOS 应用使用 ad-hoc 签名。若首次打开提示“无法验证开发者”，请在终端执行：
> ```bash
> xattr -cr /Applications/Opus.app
> ```

### 从源码构建 macOS 版本

环境要求：macOS 26+、Xcode / Command Line Tools、Rust 工具链（`cargo`）、Node.js（可选，用于重建 AMLL 歌词包）。

```bash
# 克隆仓库
git clone https://github.com/leesun1729/opus.git
cd opus

# 运行 Rust 核心测试
cargo test --manifest-path opusCore/Cargo.toml --lib

# 构建 Release 版本并生成 dist/Opus.app
./scripts/build.sh release
```

### 从源码构建 iOS / iPadOS 版本

使用 Xcode 打开 `opusIOS/opusIOS.xcodeproj`，选择 Scheme `opusIOS` 并配置你的签名团队即可在真机或模拟器运行（模拟器需 `ARCHS=arm64 ONLY_ACTIVE_ARCH=YES`）。

---

## 快捷键一览（macOS）

| 快捷键 | 功能 |
| --- | --- |
| `Space` | 播放 / 暂停 |
| `F` | 播放页全屏切换 |
| `⌘ + ←` / `⌘ + →` | 上一首 / 下一首 |
| `⇧ + ⌘ + P` | 播放 / 暂停（菜单栏） |

---

## 免责声明

> [!WARNING]
> **请在使用本项目前仔细阅读以下条款：**
>
> 1. **学习与研究用途**：Opus 是一款开源的跨平台原生播放器界面与音频工程学习项目，仅用于技术交流、SwiftUI / Rust 跨端架构研究与个人测试，不提供任何商业化音频服务。
> 2. **内容与版权归属**：本软件本身**不存储、不托管、不上传、不分发**任何受版权保护的音频、歌词或专辑封面文件。运行及演示画面中所展示的歌曲、专辑封面、歌词与元数据均来自第三方公开网络接口，其著作权及相关权利完全归原版权方与权利人所有。
> 3. **用户合规责任**：使用本软件访问第三方服务、同步个人账号歌单或导入播放列表时，使用者应自行遵守所在地法律法规及对应平台的服务条款，切勿将本项目用于任何侵权、盗版传播或非法用途。
> 4. **支持正版音乐**：若您喜爱某位艺人的作品，请前往官方音乐平台购买或订阅正版音源以支持创作者。
> 5. **侵权反馈与移除**：本项目无意侵犯任何组织或个人的合法权益。如权利方认为本仓库的内容、文档或演示材料涉及侵权，请通过 [GitHub Issues](https://github.com/leesun1729/opus/issues) 联系，我们将在核实后第一时间配合修改或移除。
> 6. **无担保声明**：本软件按“原样”（AS IS）提供，作者不对因使用或无法使用本软件而产生的任何直接或间接损失承担责任。

---

## 开源协议与第三方许可

### 本项目协议

Opus 自身源代码基于 **[MIT License](LICENSE)** 开源（Copyright © 2026 `leesun1729`）。

### 第三方组件许可声明

本仓库在 `opusMusic/Resources/amll/` 下随附了离线预构建的 Apple Music-Like Lyrics (AMLL) 歌词渲染组件，其各自遵循 **AGPL-3.0-only** 开源协议：

- `@applemusic-like-lyrics/core` — `AGPL-3.0-only`（详见 [`LICENSE-amll-core-AGPL-3.0.txt`](opusMusic/Resources/amll/LICENSE-amll-core-AGPL-3.0.txt)）
- `@applemusic-like-lyrics/lyric` — `AGPL-3.0-only`（详见 [`LICENSE-amll-lyric-AGPL-3.0.txt`](opusMusic/Resources/amll/LICENSE-amll-lyric-AGPL-3.0.txt)）

若您对本项目进行二次分发或构建衍生作品，请同时遵守上述 **MIT** 与 **AGPL-3.0-only** 协议的相关条款。

### 宣传片与视觉资产

`docs/media/` 中的展示图、动图以及 `opus-launch.mp4` 中的原创配乐与音效均由本项目 `promo/` 目录下的脚本程序化生成与合成，详情见 [`promo/CREDITS.md`](promo/CREDITS.md)。实机截图中出现的专辑封面、曲目名称与歌词片段仅用于展示播放器界面功能，不包含在本项目 MIT 授权范围内。
