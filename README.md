# Opus

原生 macOS / iOS / iPadOS 音乐播放器：**SwiftUI 界面（macOS & iOS 26+ Liquid Glass）+ Rust 音频核心 + Bilibili / LX 音乐源（网易云、QQ、酷狗、酷我、咪咕）**。

`Opus` 由此前的 Aura Music 更名而来，保留原生 SwiftUI + Rust 实现（`opusCore/`、`opusMusic/`、`opusIOS/`、`scripts/`、`docs/`）。应用图标、设置页与侧栏等处统一采用 **Apple Music 官方单色液态玻璃双音符图标**：始终是亮白玻璃底配深色音符，**深色模式的 Logo 也不反相为暗底白符**。图标直接由本机 Music.app 的 CoreUI 图层栈渲染为 1024 × 1024 高分辨率母版，不用截图放大或重新描摹；macOS 程序坞、应用内标识与 iOS 图标资源共用这套亮色母版。

---

## 亮点

- **Apple Music 风格界面与深浅色适配**：支持「跟随系统 / 浅色 / 深色」三种外观模式（设置页「外观」一键切换，默认跟随系统；统一设置 `NSApp.appearance`，SwiftUI 与 AppKit 控件、菜单、弹窗、导入面板和歌词同步生效）。深色保持沉浸式暗色渐变与毛玻璃质感；浅色使用柔和浅粉/浅紫氛围背景、浅灰毛玻璃与深墨色文字，正在播放页使用封面模糊+浅色薄纱背景，歌词（AMLL）在浅色下自动切为深色歌词文字并停用 `plus-lighter` 加亮混合。**程序坞与界面内的 Opus 标识在浅色和深色外观下都保持亮白底黑音符，不随深色切换反相**；专辑配色背景、均衡器跳动指示与流畅弹簧动画均保留。
- **复刻 Apple Music「正在播放」页**：全幅动态模糊专辑背景；左侧（或隐藏歌词时的居中单栏）为圆角大封面、歌名 + 歌手、右上角收藏红心与「…」更多按钮、细进度条、左中右「已播放 · 音质/格式 · 剩余」时间行、纯白无底 shuffle / 上一首 / 播放暂停 / 下一首 / repeat 控件，以及底部居中的「歌词 · 播放输出 · 队列」三个按钮（已移除底部音量调节轨，音量仍可在播放条右侧与播放输出面板调节）；暂停时封面轻微缩小，播放/切歌保留弹簧动画与迷你播放条封面无缝过渡。
- **Apple Music 风格逐字歌词（AMLL 方案 D）**：「正在播放」页右侧歌词由内嵌 `WKWebView` 运行官方 `@applemusic-like-lyrics/core` `DomLyricPlayer` 渲染（构建产物 `amll.js` 约 118 KB，已去除未使用的 Pixi 依赖并随包附带 AGPL-3.0 LICENSE）。支持真实逐字/逐音节扫光、长音节缩放与辉光强调、背景人声小字副行（`x-bg`）、罗马音、对唱左右分栏（`ttm:agent` 中 `type="person"` 歌手）、远端行渐进模糊与弹簧滚动；点按歌词行直接跳转播放进度。歌词源按 **AMLL 精修 TTML 库 → 网易云 YRC（多候选重试）→ QQ 加密 QRC → 普通 LRC 逐行回退** 顺序多源匹配，带磁盘缓存（`lyrics_v2:`）。仅向 WebView 发送稀疏时钟锚点（实测约 0.7 次/秒校准），帧推进在页面内 `requestAnimationFrame` 本地完成；支持点按跳转、「减弱动态效果」（跟随系统 Reduce Motion）与设置中的歌词动态/翻译开关（设置页有实时循环预览）。隐藏歌词后播放页切换为居中单栏布局并销毁 WebView 释放内存。
- **后台播放与设置**：关闭最后一个窗口后播放器仍驻留后台继续播放，点按程序坞图标或「设置…」可重开窗口；可在设置中改为关窗即退出。设置页集中管理外观（跟随系统/浅色/深色）、播放音量、关窗行为、歌词动态与翻译、缓存占用及清理，并即时保存。
- **原生 Liquid Glass**：使用 macOS 26 的 `.glassEffect(_:in:)`（含 `.tint` / `.interactive()`）构建侧栏、播放条、迷你播放键、队列浮层、正在播放页收起按钮与各种胶囊按钮。
- **Rust 核心（`opusCore`）**：音源解析、下载与缓存、播放队列状态机、歌单持久化、元数据（`lofty`）、波形（`symphonia`，缺格式时回退 `ffmpeg`）全部在 Rust 中完成，通过 C ABI + JSON 信封与 Swift 通信。
- **双音源体系**：Bilibili + LX 音乐源（参考 [pdone/lx-music-source](https://github.com/pdone/lx-music-source) 的聚合解析思路）
  - **Bilibili**：WBI 签名搜索、DASH 无损/高码率音频解析并下载为 `.m4a`、视频链接（含多 P）导入、收藏夹导入。
  - **LX 音乐源（网易云 / QQ / 酷狗 / 酷我 / 咪咕）**：实时搜索 + 本地重排（排除翻唱、伴奏、Live、钢琴版、串烧等噪声，优先原版）。解析时并行请求各线路、并发下载校验，**第一个完整且通过时长校验的音源立即返回**；HYW 只作为有超时上限的机会候选，QQ 并行尝试 vkeys / xunhuisi，酷狗并行尝试移动直链 / tracker，其他平台可经带签名的 QQ 搜索跨源恢复（标题与歌手必须匹配，宁可不播也不拿错歌凑数）。下载后嗅探真实格式、修正码率元数据、探测真实时长并识别试听片段。
- **导入歌单**：链接导入（网易云 / QQ / 酷狗歌单与单曲、酷狗 `gcid_…` 分享歌单、B 站视频/收藏夹，统一上限 2000 首）、文本列表导入（每行一首，最多 2000 行，可按 B 站或 LX 五大平台匹配）、文件导入（TXT / M3U / M3U8 / JSON，支持本地音频文件与拖放）。导入结果的歌单页顶部会保留完整数量说明（平台标注数、实际上限、去重/屏蔽/未匹配原因），本次未匹配明细可展开查看。
- **系统集成**：媒体键与系统「正在播放」中心（`MPNowPlayingInfoCenter` / `MPRemoteCommandCenter`）、系统菜单与快捷键、空格键播放/暂停、Esc 返回。

---

## 架构

```
┌──────────────────────────────── Opus.app (SwiftUI) ────────────────────────────┐
│  RootView / SidebarView / HomeView / SearchView / CollectionDetailView          │
│  NowPlayingView / LyricsPanel / PlayerBarView / QueuePanel / ImportPlaylistSheet│
│  BrandLogo (OpusLogo) / AppModel (@Observable, @MainActor)                     │
│  PlayerEngine (AVPlayer)   NowPlayingCenter (媒体键 / 锁屏)   ArtworkStore      │
│  CoreBridge ── CAuraCore (C 头文件 + module.modulemap)                          │
└───────────────────────────────────────┬─────────────────────────────────────────┘
                                        │ C ABI · JSON envelope
┌───────────────────────────────────────▼─────────────────────────────────────────┐
│                          libauracore.a (Rust, opusCore)                         │
│  lib.rs (Core + C ABI)   queue.rs   library.rs   playlist.rs   cache.rs         │
│  lyrics.rs   waveform.rs   metadata.rs   http.rs                                │
│  adapters/{bilibili,lx,music_playlists}.rs                                      │
└─────────────────────────────────────────────────────────────────────────────────┘
```

- **所有跨语言调用统一返回** `{"ok":true,"data":...,"error":null}`；Swift 侧使用 `convertFromSnakeCase` 解码，编码请求时同样转换为 snake_case。`Track.extra` 会随请求往返传递（例如 QQ 音乐备用解析所需的 media mid）。
- **数据目录**：`~/Library/Application Support/AuraMusic`（为兼容旧版本资料库保留原路径，可用环境变量 `AURA_DATA_DIR` 覆盖）
  - `library.json`（歌单 / 收藏 / 最近播放）、`queue.json`（队列与播放位置）、`config.json`（可选配置）
  - `cache/audio/` 音频缓存、`cache/meta/` 音频缓存旁路元数据（音质、码率、时长、是否试听）、`cache/covers/` 封面缓存、`cache/waveforms/` 波形缓存、`cache/lyrics/` 歌词缓存（仅缓存非空结果）
  - 旧版本资料库中的抖音 / 汽水曲目会在打开时自动清理；若曾移除旧歌单，会重新触发歌单引导。
- **播放流程**：Swift 调用 `aura_resolve` → Rust 解析/下载/缓存并计算波形 → Swift 用 `AVPlayer` 播放本地缓存文件；队列状态由 Rust 维护并持久化。**默认循环模式为列表循环（`all`）**：列表最后一首自然播完后自动从头循环（播放最后一首时会后台预取第 1 首以减少回头停顿）；可在播放条 / 正在播放页切换单曲循环或关闭重复，显式选择的「关闭重复」会被记住（旧版本默认 `off` 的队列配置在升级后首次加载时一次性迁移为 `all`）。主动播放中若遇到无可用音源或解码失败的曲目，播放器不再卡死暂停，而是提示并自动跳过到下一首（按上一首触发时向后跳过），同时追踪已尝试位置与连续跳过上限，避免全部无源或列表循环时死循环。当前曲目解析成功后，Swift 在后台低优先级预取下一首网络曲目（含 Bilibili 与 LX 平台）；播放与预取同时命中同一首歌时由 Rust 的 single-flight 合并为一次解析/一次缓存写入，预取结果不替换当前播放、歌词或历史。
- **性能优化要点**：队列与资料库持久化改为每实例单个后台写盘线程合并突发写入（`Drop` 时同步落盘保证不丢状态），主线程队列/收藏/播放记录操作不再同步重写整个 JSON；`atomic_write` 使用唯一临时文件 + 原子 `rename`（不再先删目标文件）；`QueueView` 过 FFI 只序列化一次 `tracks`（`up_next` 由 Swift 按 `upNextIndices` 映射），收藏/播放记录/单歌单编辑只返回变更部分而非全库 `LibraryState`，`CoreBridge` 直接由 C 字符串字节构造 `Data` 少两份全量拷贝；收藏与最近播放在 `AppModel` 中作为独立观察属性更新，避免刷新歌单视图；`performImport` 与 `recordPlay` 更新带代际/序号保护，旧快照不会覆盖刚导入的歌单；队列面板改 `LazyVStack` 只构建可见行；封面使用有 128 MB 上限的 `NSCache` 按像素尺寸分桶缓存 ImageIO 缩略图、后台并发限流 6 个并共享同一在途任务，单个封面完成只刷新对应行，播放条/正在播放页的进度条独立子视图承接 5 Hz 时钟、歌词非当前行用 `.equatable()` 跳过 30 Hz 重建且不再依赖 `currentTime` 刷新整棵歌词视图；首页歌单卡片修正了「其他歌单播放时点本卡片会暂停」的逻辑问题。

---

## 目录结构

```
opusCore/                     Rust crate（staticlib + rlib + CLI）
  src/lib.rs                  Core 业务与 C ABI 导出
  src/model.rs                数据模型（Track / QueueView / Playlist …）
  src/adapters/bilibili.rs    Bilibili 搜索 / DASH 解析 / 收藏夹
  src/adapters/lx.rs          LX 音乐源：五平台搜索、重排、多路解析、试听识别
  src/adapters/music_playlists.rs  网易云 / QQ / 酷狗（含 gcid）歌单链接解析
  src/queue.rs                队列状态机（随机、循环、移动、持久化）
  src/library.rs              歌单 / 收藏 / 最近播放（含旧音源迁移）
  src/playlist.rs             歌单导入（link / text / file）与 LX 引导歌单
  src/cache.rs                缓存读写与清理
  src/lyrics.rs               多源歌词编排：AMLL TTML → 网易云 YRC → QQ QRC → LRC 回退，匹配打分、翻译合并、缓存
  src/waveform.rs             波形峰值（RMS 动态归一化）
  src/metadata.rs             本地音频元数据与内嵌封面
  src/bin/aura-cli.rs         命令行调试工具
opusMusic/                    Swift Package（可执行目标）
  Sources/CAuraCore/          C 头文件、modulemap、libauracore.a（构建产物）
  Sources/AuraMusic/          AppModel、CoreBridge、PlayerEngine、NowPlayingCenter、Theme…
  Sources/AuraMusic/Views/    全部界面视图；SettingsView、LyricsView（挂载 AMLLLyricsView / WKWebView + AMLL）
  Sources/AuraMusic/System/   NowPlayingCenter（媒体键 / Now Playing）
  Resources/                  Info.plist、AppIcon.icns、OpusIcon.png、离线 AMLL 资源
opusIOS/                      iOS & iPadOS Universal Xcode 工程与资源
scripts/build.sh              一键构建 Rust → Swift → dist/Opus.app
scripts/build-ios.sh          构建 iOS/iPadOS Rust XCFramework 与 AMLL 资源
dist/Opus.app                 macOS 构建产物（由 scripts/build.sh 生成）
```

---

## 构建与运行

环境要求：macOS 26+（Liquid Glass API 需 macOS 26+ SDK）、Swift 6.x 命令行工具、Rust 1.8x+；可选 `ffmpeg`（波形解析回退）。

```bash
./scripts/build.sh release     # 构建 Rust release 库 + Swift release 可执行文件并打包为 dist/Opus.app
open dist/Opus.app             # 启动
```

> `aura-cli` 仅作为调试工具留在 `opusCore/target/`，不会打包进 `Opus.app`，应用包只包含图形界面本体和必要资源（约 12 MB）。

调试构建（包含 `AURA_DEMO` 界面冒烟脚本）：

```bash
./scripts/build.sh debug       # dist/Opus.app 为 debug 版本
AURA_DATA_DIR=/tmp/opus-demo AURA_DEMO=nowplaying ./dist/Opus.app/Contents/MacOS/Opus
```

> 说明：本机仅安装了 Command Line Tools，工具链缺少 `SwiftUIMacros` 编译器插件，无法展开 macOS 26 SDK 中作为宏声明的 `@State`。`SwiftUI.State` 仍是完整的属性包装器，项目在 `Compat.swift` 中通过 `typealias AuraState = SwiftUI.State` 使用 `@AuraState` 绕开该问题；安装完整 Xcode 后可改回 `@State`。

### Rust CLI

```bash
cd opusCore && cargo run --bin aura-cli -- --data /tmp/opus-cli-test <命令>
#  search <bilibili|netease|qq|kugou|kuwo|migu> <关键词> [limit]
#  resolve <source> <id> [title] [artist] [duration_ms] [extra]
#  cover <url>
#  lyrics <歌名> [歌手] [duration_ms] [source]
#  waveform <path>
#  import <link|text|file> <payload> [name] [source]
#  library / queue / cache [stats|clear <what>] / bootstrap / warmup / version
cargo test --lib
```

---

## 使用说明

### 首次启动

首次启动会自动调用 `bootstrap`（后台执行，不阻塞首屏）：从 B 站检索热门华语歌曲生成「华语流行 · 每日精选」，同时通过 LX 音乐源（网易云搜索，带请求节流与重试）生成「华语热歌 · 音乐源精选」。**这两个是固定 8 个查询词生成的一次性引导歌单，不会每天刷新，也不是个性化「每日推荐」**。若任一引导歌单缺失（例如资料库从旧版迁移后），下次启动会继续补齐；两个歌单都生成成功后不再重复。

### 导入歌单（⌘I）

- **链接导入**
  - 网易云音乐歌单：`https://music.163.com/playlist?id=…`、`https://music.163.com/#/playlist?id=…`、`https://y.music.163.com/m/playlist?id=…`；也支持网易云单曲链接 `https://music.163.com/song?id=…`
  - QQ音乐歌单：`https://y.qq.com/n/ryqq/playlist/<id>`、`https://i.y.qq.com/n2/m/share/details/taoge.html?id=<id>`
  - 酷狗音乐歌单：`https://www.kugou.com/yy/special/single/<id>.html`、`https://m.kugou.com/plist/list/<id>`，以及移动端分享链接 `https://m.kugou.com/songlist/gcid_…/?src_cid=gcid_…`（含完整分享文案）
  - 上述链接均可直接粘贴完整分享文案（自动提取首个链接）与短链（`163cn.tv`、`c6.y.qq.com`、`t1.kugou.com` 等会先跟随重定向）
  - `https://www.bilibili.com/video/BV…` 或 `BV号`（视频多 P 自动拆分为多首）、`https://b23.tv/…` 短链、B 站收藏夹链接（含 `fid`，以及新版 `medialist/detail/ml…`、`/list/ml…` 链接）
  - 外部平台歌单统一最多读取前 **2000** 个去重曲目（`model::MAX_IMPORT_TRACKS` / `MAX_EXTERNAL_TRACKS`；B站收藏夹同样 2000 首）。带有平台曲目 id 的条目直接生成对应来源的 `Track`（保留封面、专辑、时长与 `extra`），播放时由 LX 音乐源按 id 解析，无需逐首搜索；缺失 id 的条目回退到同平台 LX 搜索，再回退 Bilibili 搜索匹配。未匹配曲目会在导入结果中列出（歌单页底部「未匹配 / 未导入明细」可展开），平台标注数与实际导入数的差异原因在歌单页顶部说明中展示。
- **文本列表**：每行一首（`歌手 歌名` 或 `歌名 - 歌手`），最多 **2000** 行（与链接导入一致；超出部分不静默丢弃，会在说明中写明超出的行数未导入）；可选择用 Bilibili 或网易云 / QQ / 酷狗 / 酷我 / 咪咕（LX 音乐源）匹配；序号前缀（`1. `、`2、`）会被自动清理。匹配时非网易云来源 4 线程并发、网易云保持串行限流；连续 8 行请求出错会自动停止剩余匹配并报告未尝试行数。
- **歌单文件**：`.txt`、`.m3u` / `.m3u8`（支持本地音频文件、`file://`、远程链接、`#EXTINF` 标题）、`.json`（曲目对象数组或字符串数组，支持拖拽文件到面板）。

### 快捷键

| 操作 | 快捷键 |
| --- | --- |
| 播放 / 暂停 | 空格（或在任意界面 ⌘⇧P） |
| 下一首 / 上一首 | ⌘→ / ⌘← |
| 随机播放 / 切换循环模式 | ⌘⇧S / ⌘⇧R |
| 打开或收起「正在播放」 | ⌘⇧N（Esc 关闭队列 / 正在播放） |
| 显示或隐藏播放队列 | ⌥⌘Q |
| 显示或隐藏歌词（在「正在播放」中切换歌词 / 歌曲信息） | ⌘⇧G |
| 收藏当前歌曲 | ⌘⇧L |
| 现在就听 / 搜索 / 我的收藏 / 最近播放 | ⌘1 / ⌘2 / ⌘3 / ⌘4 |
| 导入歌单 | ⌘I |
| 设置 | ⌘, |

**正在播放页与动态歌词**：打开任意歌曲的「正在播放」页，默认显示双栏布局：左侧为播放控制列（大封面、标题、进度、播放控件与底部功能按钮），右侧为 AMLL 动态歌词（点底部歌词按钮、右上「…」菜单或 ⌘⇧G 可隐藏歌词，此时播放控制列居中显示为单栏，歌词 WebView 随之销毁释放内存）。点按任意歌词行可跳转到该句；切换歌曲时自动重新匹配。匹配时会清理 B 站视频标题中的修饰词（如「Hi-Res」「4K修复」「MV」等），提取《歌名》与歌手线索并结合时长打分。歌词源顺序：AMLL 精修 TTML 库（含逐音节、背景人声 `x-bg`、翻译、罗马音、对唱）→ 网易云多候选 YRC → QQ 加密 QRC 解密 → QQ/网易云普通 LRC（AMLL 逐行模式展示）；无结果或出错会显示提示，不影响播放。右上「…」菜单提供收藏、显示/隐藏歌词、下一首播放、专辑信息与播放队列；底部 AirPlay 按钮打开「播放输出」面板（当前输出与静音开关）。

媒体键（播放/暂停、上一首、下一首）、系统 Now Playing 卡片与进度拖动均已接入。播放条右侧可调节音量与静音；音量也会在设置中保存与恢复。队列面板支持拖拽重排、立即播放、移到下一首、移除与清空。歌单内曲目支持拖拽排序、重命名/删除歌单、从歌单移除、收藏与「添加到歌单」右键菜单；大歌单使用懒加载列表，只构建可见行，收藏状态用集合查找。设置页可查看缓存占用并分别清理音频缓存、封面缓存、曲库索引或全部缓存。

### 窗口、后台播放与设置

- **关闭窗口不退出**：默认关闭播放器窗口只释放窗口视图；应用级模型、播放队列与 `AVPlayer` 保持存活，正在播放的歌曲不中断。点按 Dock 图标或菜单「设置…」会新建或前置主窗口。可在「设置 → 播放与窗口 → 关闭窗口后继续播放」关闭此行为；之后关闭最后一个窗口即退出。
- **设置页**：侧栏底部齿轮或 ⌘, 打开。包含关窗行为、持久化音量、歌词动态效果、翻译显示、自包含逐行歌词预览、缓存占用与分类清理、版本信息及恢复默认设置。开关同时遵守系统「减弱动态效果」；关闭歌词动态效果后仍按播放进度点亮当前行，但不扫光、不缩放。

---

## 平台适配器说明

### Bilibili

- 搜索：`/x/web-interface/search/all/v2`（WBI 签名，`wbi_img` 密钥缓存 10 小时）。
- 播放地址：`/x/player/playurl` DASH（`fnval=4048&qn=127&fourk=1`），下载对应音频流保存为 `.m4a` 并缓存。
- 收藏夹：`/x/v3/fav/resource/list` 分页抓取。
- 音源来自公开投稿视频，实际音质取决于投稿者上传的内容。

### LX 音乐源（`adapters/lx.rs`）

参考 [pdone/lx-music-source](https://github.com/pdone/lx-music-source) 的「多平台聚合解析」思路，支持 `netease` / `qq` / `kugou` / `kuwo` / `migu`：

- **搜索**
  - 网易云：`POST https://music.163.com/api/cloudsearch/pc`（每页 100，多词查询最多取 200/300 首候选池），请求间隔 ≥450 ms 串行节流并带退避重试；`search/get` POST 作为兜底。
  - QQ：优先使用带桌面客户端协议签名的 `POST https://u.y.qq.com/cgi-bin/musics.fcg?sign=…`（`DoSearchForQQMusicDesktop`，每次生成独立 `searchid` / `guid` 并计算 `zzc` 签名），避免匿名未签名搜索的 `code 2001` 限额；旧版 `client_search_cp` 作为回退。记录 `file.media_mid` 到 `extra`。
  - 酷狗：`GET https://songsearch.kugou.com/song_search_v2`（移动端参数，同接口也用于引导歌单与文本匹配）。
  - 酷我：`GET http://search.kuwo.cn/r.s`（宽松 JSON 解析），多取一页候选后本地重排。
  - 咪咕：`POST https://app.c.nf.migu.cn/MIGUM2.0/v1.0/content/search_all.do`（以 `copyrightId` 作为曲目 id；搜索阶段时长常为 0，以解析阶段探测为准）。
  - 所有平台统一使用 `score_search_track` / `pick_best_lx` 重排：完整命中关键词、歌名精确等于查询词、歌手精确匹配加分；对「原唱 / 翻唱 / 伴奏 / KTV / DJ / 钢琴 / 吉他 / Live / 现场 / 演唱会 / 串烧 / remix / cover / beat / instrumental / 升调 / 降调」等在查询词未出现时扣分；过短（<45 s）或过长（>10 分钟）曲目降权；过滤网易云标题含换行或超长垃圾条目。
- **并发解析（`resolve_lx_inner`）**：不再按顺序等待一条线路的多次重试。每次冷解析由 Core 建一个事件通道，`LxMusic::start_resolution` 启动独立线路线程；查到 URL 后立即为去重后的候选启动独立下载线程。单个下载用音频魔数嗅探真实格式（`mp3` / `m4a` / `flac` 等），`lofty` 探测真实时长；第一个通过完整性、真实时长校验的候选立即写缓存、计算波形并返回，慢线路不再挡路。冷解析总等待上限为 16 秒，各 HTTP 请求另有更短超时。
  1. **HYW（仅机会候选）**：`GET https://23.254.145.153/api/music/url`，每次冷解析只发一个 320k 请求、4 秒超时，不再让它的多次重试排在直连线路前。它可能返回 502 或上游超时，不再被当作主通道。
  2. **QQ**：vkeys 与 xunhuisi 两条线路并发，各自给 4 秒 / 7 秒请求超时；vkeys 内部先请求 320k 再视情况请求 128k，xunhuisi 使用曲目 `mid`。若返回质量标记，以真实下载文件为准修正格式与时长。
  3. **酷狗**：移动 `m.kugou.com/app/i/getSongInfo.php`（`url` + `backup_url`）与 `trackercdn.kugou.com/i/v2/` 并发。两者分别可能用 kbps / bps 上报码率，`kugou_rate` 统一换算；`bitRate=0` 输出「标准」且不再显示 `0k` / `0kbps`。
  4. **网易云**：外链 `music.163.com/song/media/outer/url` 与其余线路并发作为机会候选；它可能跳转到 HTML 页面或仅给试听，必须经音频嗅探与真实时长校验，不能假充成功。
  5. **跨源恢复**：非 QQ 曲目只要有歌名，就在独立线程用带签名的 QQ 搜索找同名同歌手录音；标题按字母数字规范化后要求完整相等，或原标题后有空白/标点分隔的版本说明（如 `舍得-《…》` 可接受，`晴天娃娃` 不能冒充 `晴天`）；有歌手元数据时还要求规范化歌手匹配，并优先选时长最接近的结果。找到才用该 QQ `mid` 走第 2 条线路，来源标记 `QQ跨源·…`；搜不到或歌手不同就诚实失败。
  6. **酷我公开解析（机会候选）**：仅酷狗 / 酷我 / 咪咕曲目追加 oiapi Kuwo 备用查询，严格校验返回歌名与歌手。该接口可能只返回低码率或 410 失效链接，不参与网易云 / QQ 高码率竞速，失败会被快速淘汰。
  7. **B站备用音源搜索**：当上述 LX 线路全部失败、超时或仅返回试听片段时，自动在 Bilibili 继续搜索匹配完整音源（先按「歌名 + 歌手」，无合格候选再回退歌名查询；严格边界匹配标题、排除伴奏/合集/一小时循环/短片段/错曲，并校验音频魔数与时长）。匹配成功后缓存到原曲目键下，保留原曲目元数据与歌词匹配，音质标记 `B站 · …`；Bilibili 原视频失效时亦支持排除原 BV 号搜索替代上传。
  8. 下载时附带平台 Referer（`adapters::referer_for_url`）；先完成的赢家由 Core 独占写音频、元数据与波形，其余在飞任务的结果被丢弃。
- **试听识别**：解析接口标记为试听，或真实时长 ≤80 s（期望 ≥100 s），或真实时长不足期望 65% 时，视为试听片段；会继续等待其他完整候选，只有全部失败或超时且没有完整流时才回退首个试听并提示「当前音源仅提供试听片段（source）」。
- **缓存与同曲合并**：缓存命中直接返回（`cached=true`），不请求网络。冷解析期间同一 `source:id` 的并发调用由 `single_flight` 合并：一个调用者负责解析，其余等待同一结果；发布并清理映射后，成功结果由磁盘缓存复用，失败允许下次显式播放重试。这样 Swift 的播放与后台预取同时请求一首歌时不会重复下载，也避免同时写同一个临时文件。

### 网易云 / QQ / 酷狗音乐（歌单链接解析）

- **网易云音乐**：`/api/v6/playlist/detail` 获取歌单名、封面、创建者与完整 `trackIds` 列表（普通歌单 `tracks` 内联通常只有前 10 首，`trackIds` 为全量 ID），先按 `trackIds` 去重再取前 2000 个 ID，以 100 个一批、最多 4 个并发调用 `/api/v3/song/detail`（表单 `c`），每批失败最多重试 3 次，单批失败不再丢弃其他批次结果，并用内联曲目补充；歌曲按原 `trackIds` 顺序输出。缺失详情（多为平台下架/无版权）与失败批次数都会写入说明。单曲链接走同一详情接口。
- **QQ音乐**：主接口改为 `POST https://u.y.qq.com/cgi-bin/musicu.fcg`（`module: music.srfDissInfo.DissInfo`、`method: CgiGetDiss`，匿名无需签名，`song_begin`/`song_num` 分页，`dirinfo.title`/`picurl` 元数据，`songlist` 为 `mid/title/singer/album/file.media_mid` 结构，同时兼容扁平旧字段），按 `song_begin` 翻页直到取满或达到 2000 上限；旧 `fcg_ucc_getcdinfo_byids_cp.fcg`（带匿名 `g_tk=5381`）作为兜底（旧接口对部分歌单会返回 `msg="check privacy error!"` 且无 `cdlist`）。`id` 取 `mid`、`extra` 取 `strMediaMid`/`media_mid`（与 LX 搜索一致）。
- **酷狗音乐**：
  - 普通歌单：分享编码 id 先用移动页 `m.kugou.com/plist/list/<id>/?json=true` 解析出数字 `specialid` 与元数据；歌曲列表走 `http://mobilecdn.kugou.com/api/v3/special/song?specialid=<id>&page=…&pagesize=100`；失败时回退桌面页面 `www.kugou.com/yy/special/single/<id>.html` 内嵌数据。
  - **`gcid_…` 分享歌单**：先抓取移动分享页 `https://m.kugou.com/songlist/<gcid>/`，解析 `window.$output` 获得歌单名、封面、创建者、简介、内嵌预览 `info.songs`（H5 仅内嵌 10 首）以及 **`listinfo.specialid`**。解析顺序：① `specialid > 0` 时直接走移动端 `special/song` 全量分页（去重、单页失败重试并保留已成功页、不再限制 5 页，2000 上限）；② 页面内嵌显式 `collection_…` ID 时走 `pubsongscdn.kugou.com/v2/get_other_list_file` 公开集合接口；③ 仅当 `specialid == 0`（如默认「喜欢」歌单）时并发探测 `collection_3_<uid>_<idx>_0`（idx 1..24），**严格要求同 `uid` + 名称匹配（「喜欢」对应 `…喜欢的音乐`）+ 与 H5 内嵌歌曲 hash 有重合**，再经 `get_other_list_file_nofilt` 分页拉全并跳过 `{shield:1}` 屏蔽项；④ 若仍未找到（酷狗官方对未登录的部分个人云端歌单只开放前 10 首预览），回退内嵌 10 首并在歌单说明中明确写明是平台未登录预览限制（建议导出歌单文件用「歌单文件」导入），不再静默当作全量。
- 解析出的外部歌单曲目保留平台 id、`extra` 与封面，直接交给 LX 音乐源播放；不再逐首转搜 B 站。

---

## 已知限制

- LX 音乐源依赖第三方解析与各平台公开搜索接口，可用性、音质（320k / 128k）与是否仅提供试听随平台策略、风控和曲目 VIP 状态变化。当前实现会并发尝试可用线路，并在 16 秒总等待上限内取首个完整音频；**仍不能保证每个曲目都能恢复**。实测样本里一首酷狗网络曲目只有失效的 128k 直链，第三方备用返回同歌手但歌名不同的《幻昼》，已拒绝错曲并显示具体错误。详细设计与可复现数据见 [音频解析与切歌性能](docs/audio-resolution.md)。
- 酷我搜索索引噪声较大，部分原版曲目可能不在前列；网易云公开搜索接口有频率限制，自动引导与批量匹配已做节流与重试，但短时间高频刷新仍可能触发限流。
- 封面、音频、波形与歌词均缓存在本地。首次冷播放仍取决于当时网络与线路，实测修复后成功曲目为 0.85–11.17 秒（不同批次有波动）；缓存热切歌可复用本地文件。播放当前曲目时会预取队列下一首，因此等预取完成再切下一首可命中磁盘缓存（基准为 21 ms）；连续快速跳过、预取尚未完成或下一首本身失败时仍可能等待或报错。
- 歌词来源优先级：AMLL 公开精修 TTML 库（`api.amll.dev`，含逐音节时间、背景人声、罗马音、翻译、对唱）→ 网易云公开 YRC → QQ 加密 QRC（`lyrics-crypto` 解密）→ 普通 LRC 回退。只有普通 LRC 的歌由 AMLL 以逐行模式（非逐字）显示，不伪造词时间。AMLL TTML 库为社区共建数据，冷缓存首次请求约 1–3 秒。AMLL 组件许可证为 AGPL-3.0-only（LICENSE 已随 `Resources/amll/` 与 app bundle 附带），如对外分发衍生作品需遵守其开源条款。接口可用性随平台策略变化。
- 网易云 / QQ / 酷狗歌单链接与 B站收藏夹、文本列表导入统一上限为 **2000** 首/行；酷我 / 咪咕目前仅支持搜索与文本列表匹配，不支持歌单链接解析。部分酷狗个人云歌单（`specialid=0` 且非默认喜欢集合）在未登录时被酷狗官方限制只返回前 10 首预览，此时界面会在歌单说明里明确标注（可用「歌单文件」导入酷狗导出的文件绕过）。
- 外部歌单只读取公开接口，无需登录，也不下载原平台音频；平台接口字段或访问策略变化可能导致读取失败。
- 本项目仅供个人学习与音乐欣赏，请勿用于商业用途或大规模抓取。

---

## 开发提示

- **JSON 字段命名**：Rust 结构体为 snake_case；Swift `Codable` 模型为 camelCase，`CoreBridge` 编码/解码均做了自动转换。
- **波形**：每 250 ms 计算 RMS 响度，按 96 个桶求均值后归一化（`(0.08 + 0.92 * n^1.2)`），比峰值法动态范围更好看；结果写入 `cache/waveforms/`。
- **品牌 Logo**：官方图标由 Music.app 的 CoreUI 图标图层栈渲染为 1024 px，保留系统的亮白液态玻璃背景、深色高光音符、圆角、内缘与投影，不手绘替代。应用只采用亮白底黑音符版：`OpusIcon.png` 是裁去透明外留白后的应用内母版，`OpusLogo` 在浅色及深色模式都加载它，不加调色或描边；`AppIcon.icns` 由完整 1024 px 母版生成全尺寸 iconset 后以 `iconutil` 打包，`AppSettings.syncDockIcon` 始终设置这枚程序坞图标，不再监听外观切换。`OpusBrandMark` 仅作为资源缺失时的白底黑音符矢量回退。iOS 的 `AppIcon.appiconset` 同样只发布亮色母版，深色主屏幕自动沿用白底黑音符图标。
- **动态歌词（当前方案 D：`WKWebView` + 官方 AMLL DomLyricPlayer）**：`LyricsPanel`（`Views/LyricsView.swift`）挂载 `AMLLLyricsView`（`Views/AMLLLyricsView.swift`），通过本地自定义 `WKURLSchemeHandler`（`opus-amll://lyrics/index.html`）加载 `Resources/amll/` 内离线资源，不访问网络也不授予本地文件读取权限；JS 桥源码在 `opusMusic/LyricsWeb/src/main.js`（`node build.mjs` 打包，`scripts/build.sh` 在存在 `LyricsWeb/node_modules` 时自动构建，否则使用已生成的 `Resources/amll`）。性能关键点：① SwiftUI 不订阅 `engine.currentTime` 做逐帧刷新，仅用 `PlayerEngine.addTickObserver` 做漂移校准（偏差 >50ms 且间隔 ≥0.25s 或每 1.5s 心跳，实测约 0.7 次 RPC/秒）并监听 `.auraPlayerDidSeek` 即时同步 seek；② 媒体时间在 WebView 的 `requestAnimationFrame` 内按锚点本地外推；③ 只在播放/暂停/动效开关切换时调用 `player.resume()`/`pause()`，避免每帧遍历全部 WAAPI 动画；④ 隐藏歌词时销毁视图并 `dispose()` 释放 WebView 与 WebContent 进程；⑤ 点击歌词行通过 `line-click` 映射回原始行起点回调 `model.seek(to:)`。早期 Core Animation 的 `LyricLayerView.swift` 方案已移除，Apple 逆向证据见 [歌词研究与实现](docs/apple-music-re-and-lyrics.md)。
- **Apple Music 播放页布局**：`NowPlayingView` 使用 `GeometryReader` 按窗口宽高计算两栏布局：歌词开启时左控制列（约 392–560 pt）与右歌词列（360–820 pt）之间随窗口宽度保留 72–150 pt 栏间距，宽屏/全屏下多余宽度作为两侧对称留白，避免歌词被拉伸或紧贴封面；两栏内容均在各自栏内居中显示（左侧标题与进度条跟封面同宽居中，歌词逐行水平居中），关闭歌词时为居中单栏（列宽最大 500、封面最大 460）。非封面区域高度按 264 pt 预留（已去掉音量轨），封面尺寸取 `min(列宽 − 32, 可用高度 − 264, 460)`，在 1040×680 最小窗口下仍保证进度条、播放控件与底部按钮全部可见。歌词模式下点击底部歌词按钮、`…` 菜单或按 ⌘⇧G 均会以弹簧动画在双栏与单栏之间切换。
- **调试脚本**：debug 构建下设置 `AURA_DEMO=<home|nowplaying|nowplaying_info|search|search_lx|search_qq|queue_np|queue|import|import_link|playlist|favorites|import_run|settings|large_playlist|lyrics_demo|window_lifecycle|window_quit|autoskip_failure|repeat_loop|import_verify>` 可由 `DebugHarness.swift` 驱动 AppModel 进入对应界面，便于截图冒烟测试（release 构建不包含；`autoskip_failure`、`repeat_loop`、`import_verify` 跑完会自动 `NSApp.terminate` 退出，适合 CI 断言日志）。注意 demo 模式不调用 `startup()`，脚本入口会把 `isBootstrapping` 直接置 `false` 立即执行场景（不会空等 60 秒）。`AURA_SEARCH_QUERY` 可指定 `search_lx` / `search_qq` 的查询词；`AURA_WINDOW_SIZE=1040x680` 可强制窗口尺寸；`AURA_IMPORT_URL=<链接>` 可指定 `import_link` 场景导入链接；`AURA_SCROLL_BOTTOM=1` 可滚动设置页到底部；`AURA_LYRICS_START`、`AURA_LYRICS_PAUSE=1` 可定位并暂停自包含歌词演示（含片尾长音样例）；`AURA_LYRICS_PLAIN=1` 去掉演示样例的词时间以验证经典 LRC 兜底，配合 `AURA_LYRICS_LONG=1` 可验证长句自动换行。
- **音频并发/预取基准**：正常 debug 含 `prefetch_switch`（只操作隔离的 `AURA_DATA_DIR`），设置 `AURA_PREFETCH_TRACKS=/绝对路径/tracks.json` 播放 3 首真实网络曲目，日志记录冷解析、后台预取、切歌与引擎就绪耗时；`AURA_PREFETCH_SWITCH_DELAY_MS=100` 可测播放与预取正在解析同一首歌时的合并。纯释放优化基准另加 `swift build -c release -Xswiftc -DAURA_BENCH`；默认 `./scripts/build.sh release` 不定义该标志，交付包不含基准入口。复现方式、隔离数据与实测结果见 [音频解析与切歌性能](docs/audio-resolution.md)。
