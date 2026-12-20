# opus

原生 macOS 音乐播放器：**SwiftUI 界面（macOS 26+ Liquid Glass）+ Rust 音频核心 + Bilibili / LX 音乐源（网易云、QQ、酷狗、酷我、咪咕）**。

`opus` 由此前的 Aura Music 更名而来，当前仅保留原生 SwiftUI + Rust 实现（`opusCore/`、`opusMusic/`、`scripts/`、`docs/`）。应用图标与侧栏、空封面等处的 **opus** 标识采用经典 Apple Music 风格的红粉渐变圆角方块与白色双音符；资源为 `AppleMusicIcon.png`、`AppleMusicIcon.svg`、`AppIcon.icns`，由 `BrandLogo.swift` 的 `OpusLogo` 加载，缺失时才回退到旧的矢量 `OpusBrandMark`。

---

## 亮点

- **Apple Music 风格界面**：深色沉浸式布局、毛玻璃侧边栏与播放条、专辑配色背景、均衡器跳动指示、流畅弹簧动画。
- **复刻 Apple Music「正在播放」页**：全幅动态模糊专辑背景；左侧（或隐藏歌词时的居中单栏）为圆角大封面、歌名 + 歌手、右上角收藏红心与「…」更多按钮、细进度条、左中右「已播放 · 音质/格式 · 剩余」时间行、纯白无底 shuffle / 上一首 / 播放暂停 / 下一首 / repeat 控件，以及底部居中的「歌词 · 播放输出 · 队列」三个按钮（已移除底部音量调节轨，音量仍可在播放条右侧与播放输出面板调节）；暂停时封面轻微缩小，播放/切歌保留弹簧动画与迷你播放条封面无缝过渡。
- **Apple Music 风格动态歌词**：「正在播放」页右侧大字号歌词随时间滚动居中当前行。当前行按行时长与字数估算进度，由 30 fps `TimelineView` 驱动从左到右柔边扫光，并带白色高亮、轻微放大与柔光；已唱行、未唱行与译文分层显示，支持点按跳转、顶部渐隐（底部不遮罩）、「减弱动态效果」与设置开关。隐藏歌词后播放页切换为居中单栏布局。
- **后台播放与设置**：关闭最后一个窗口后播放器仍驻留后台继续播放，点按程序坞图标或「设置…」可重开窗口；可在设置中改为关窗即退出。设置页集中管理播放音量、关窗行为、歌词动态与翻译、缓存占用及清理，并即时保存。
- **原生 Liquid Glass**：使用 macOS 26 的 `.glassEffect(_:in:)`（含 `.tint` / `.interactive()`）构建侧栏、播放条、迷你播放键、队列浮层、正在播放页收起按钮与各种胶囊按钮。
- **Rust 核心（`opusCore`）**：音源解析、下载与缓存、播放队列状态机、歌单持久化、元数据（`lofty`）、波形（`symphonia`，缺格式时回退 `ffmpeg`）全部在 Rust 中完成，通过 C ABI + JSON 信封与 Swift 通信。
- **双音源体系**：Bilibili + LX 音乐源（参考 [pdone/lx-music-source](https://github.com/pdone/lx-music-source) 的聚合解析思路）
  - **Bilibili**：WBI 签名搜索、DASH 无损/高码率音频解析并下载为 `.m4a`、视频链接（含多 P）导入、收藏夹导入。
  - **LX 音乐源（网易云 / QQ / 酷狗 / 酷我 / 咪咕）**：实时搜索 + 本地重排（排除翻唱、伴奏、Live、钢琴版、串烧等噪声，优先原版），解析走 HYW 聚合解析接口（320k → 128k），并内置 QQ vkeys / xunhuisi、酷我 mobi / nmobi 签名、酷狗移动 `getSongInfo`、网易云外链等多路回退；解析结果按音频流嗅探格式、探测真实时长并识别 30 秒试听片段（VIP 曲目自动降级并提示）。
- **导入歌单**：链接导入（网易云 / QQ / 酷狗歌单与单曲、酷狗 `gcid_…` 分享歌单、B 站视频/收藏夹）、文本列表导入（每行一首，最多 200 行，可按 B 站或 LX 五大平台匹配）、文件导入（TXT / M3U / M3U8 / JSON，支持本地音频文件与拖放）。
- **系统集成**：媒体键与系统「正在播放」中心（`MPNowPlayingInfoCenter` / `MPRemoteCommandCenter`）、系统菜单与快捷键、空格键播放/暂停、Esc 返回。

---

## 架构

```
┌──────────────────────────────── opus.app (SwiftUI) ────────────────────────────┐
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
- **播放流程**：Swift 调用 `aura_resolve` → Rust 解析/下载/缓存并计算波形 → Swift 用 `AVPlayer` 播放本地缓存文件；队列状态由 Rust 维护并持久化，自然播放结束后自动切下一首（支持单曲循环、列表循环、随机）。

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
  src/lyrics.rs               动态歌词：网易云 YRC、QQ / 网易云 LRC 回退、匹配打分、翻译合并
  src/waveform.rs             波形峰值（RMS 动态归一化）
  src/metadata.rs             本地音频元数据与内嵌封面
  src/bin/aura-cli.rs         命令行调试工具
opusMusic/                    Swift Package（可执行目标）
  Sources/CAuraCore/          C 头文件、modulemap、libauracore.a（构建产物）
  Sources/AuraMusic/          AppModel、CoreBridge、PlayerEngine、NowPlayingCenter、Theme…
  Sources/AuraMusic/Views/    全部界面视图；SettingsView、LyricsView（行级扫光与滚动）
  Sources/AuraMusic/System/   NowPlayingCenter（媒体键 / Now Playing）
  Resources/                  Info.plist、AppIcon.icns、AppleMusicIcon.png / .svg
scripts/build.sh              一键构建 Rust → Swift → dist/opus.app
dist/opus.app                 构建产物（由 scripts/build.sh 生成）
```

---

## 构建与运行

环境要求：macOS 26+（Liquid Glass API 需 macOS 26+ SDK）、Swift 6.x 命令行工具、Rust 1.8x+；可选 `ffmpeg`（波形解析回退）。

```bash
./scripts/build.sh release     # 构建 Rust release 库 + Swift release 可执行文件并打包为 dist/opus.app
open dist/opus.app             # 启动
```

> `aura-cli` 仅作为调试工具留在 `opusCore/target/`，不会打包进 `opus.app`，应用包只包含图形界面本体和必要资源（约 12 MB）。

调试构建（包含 `AURA_DEMO` 界面冒烟脚本）：

```bash
./scripts/build.sh debug       # dist/opus.app 为 debug 版本
AURA_DATA_DIR=/tmp/opus-demo AURA_DEMO=nowplaying ./dist/opus.app/Contents/MacOS/opus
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

首次启动会自动调用 `bootstrap`（后台执行，不阻塞首屏）：从 B 站检索热门华语歌曲生成「华语流行 · 每日精选」，同时通过 LX 音乐源（网易云搜索，带请求节流与重试）生成「华语热歌 · 音乐源精选」。若任一引导歌单缺失（例如资料库从旧版迁移后），下次启动会继续补齐；两个歌单都生成成功后不再重复。

### 导入歌单（⌘I）

- **链接导入**
  - 网易云音乐歌单：`https://music.163.com/playlist?id=…`、`https://music.163.com/#/playlist?id=…`、`https://y.music.163.com/m/playlist?id=…`；也支持网易云单曲链接 `https://music.163.com/song?id=…`
  - QQ音乐歌单：`https://y.qq.com/n/ryqq/playlist/<id>`、`https://i.y.qq.com/n2/m/share/details/taoge.html?id=<id>`
  - 酷狗音乐歌单：`https://www.kugou.com/yy/special/single/<id>.html`、`https://m.kugou.com/plist/list/<id>`，以及移动端分享链接 `https://m.kugou.com/songlist/gcid_…/?src_cid=gcid_…`（含完整分享文案）
  - 上述链接均可直接粘贴完整分享文案（自动提取首个链接）与短链（`163cn.tv`、`c6.y.qq.com`、`t1.kugou.com` 等会先跟随重定向）
  - `https://www.bilibili.com/video/BV…` 或 `BV号`（视频多 P 自动拆分为多首）、`https://b23.tv/…` 短链、B 站收藏夹链接（含 `fid`）
  - 外部平台歌单最多读取前 500 首（`MAX_EXTERNAL_TRACKS`）。带有平台曲目 id 的条目直接生成对应来源的 `Track`（保留封面、专辑、时长与 `extra`），播放时由 LX 音乐源按 id 解析，无需逐首搜索；缺失 id 的条目回退到同平台 LX 搜索，再回退 Bilibili 搜索匹配。未匹配曲目会在导入结果与提示中列出。
- **文本列表**：每行一首（`歌手 歌名` 或 `歌名 - 歌手`），最多 200 行；可选择用 Bilibili 或网易云 / QQ / 酷狗 / 酷我 / 咪咕（LX 音乐源）匹配；序号前缀（`1. `、`2、`）会被自动清理。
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

**正在播放页与动态歌词**：打开任意歌曲的「正在播放」页，默认显示双栏布局：左侧为播放控制列（大封面、标题、进度、播放控件与底部功能按钮），右侧为大字号动态歌词（点底部歌词按钮、右上「…」菜单或 ⌘⇧G 可隐藏歌词，此时播放控制列居中显示为单栏）。点按任意歌词行可跳转到该句；切换歌曲时自动重新匹配。匹配时清理 B 站视频标题中的修饰词（如「Hi-Res」「4K修复」「百万豪装录音棚」「MV」等），提取《歌名》与歌手线索，再结合时长对候选结果打分。优先使用网易云音乐 `v1` 接口的 YRC 行时间；没有 YRC 时回退 QQ 音乐的整行 LRC，再回退网易云音乐的整行 LRC；无结果或出错会显示提示，不影响播放。右上「…」菜单提供收藏、显示/隐藏歌词、下一首播放、专辑信息与播放队列；底部 AirPlay 按钮打开「播放输出」面板（当前输出与静音开关）。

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
  - QQ：`POST https://u.y.qq.com/cgi-bin/musicu.fcg` 的 `DoSearchForQQMusicMobile`（`music.search.SearchCgiService`，移动端参数），旧版 `client_search_cp` 作为回退；记录 `file.media_mid` 到 `extra`。
  - 酷狗：`GET https://songsearch.kugou.com/song_search_v2`（移动端参数，同接口也用于引导歌单与文本匹配）。
  - 酷我：`GET http://search.kuwo.cn/r.s`（宽松 JSON 解析），多取一页候选后本地重排。
  - 咪咕：`POST https://app.c.nf.migu.cn/MIGUM2.0/v1.0/content/search_all.do`（以 `copyrightId` 作为曲目 id；搜索阶段时长常为 0，以解析阶段探测为准）。
  - 所有平台统一使用 `score_search_track` / `pick_best_lx` 重排：完整命中关键词、歌名精确等于查询词、歌手精确匹配加分；对「原唱 / 翻唱 / 伴奏 / KTV / DJ / 钢琴 / 吉他 / Live / 现场 / 演唱会 / 串烧 / remix / cover / beat / instrumental / 升调 / 降调」等在查询词未出现时扣分；过短（<45 s）或过长（>10 分钟）曲目降权；过滤网易云标题含换行或超长垃圾条目。
- **解析（`resolve_lx`）**：按候选顺序逐个尝试，成功后用音频魔数嗅探真实格式（`mp3` / `m4a` / `flac` 等）、用 `lofty` 探测真实时长并计算波形，结果连同音质、码率、是否试听写入 `cache/meta/`。
  1. HYW 聚合解析：`GET https://23.254.145.153/api/music/url`（平台 `wy/tx/kg/kw/mg` + 曲目 id + `key` + 名称/歌手/别名，UA `lx-music-desktop/2.6.0`），先 320k 后 128k，每次 2 次尝试。
  2. 平台回退：QQ vkeys（`https://api.vkeys.cn/music/tencent/song/link?mid=…`）与 xunhuisi `QQMusic/Song.php`（使用 `extra` media mid）；酷我 `mobi.kuwo.cn/mobi.s` 与 `nmobi.kuwo.cn/mobi.s` 签名转链（320k/128k mp3）；酷狗移动 `https://m.kugou.com/app/i/getSongInfo.php`；网易云外链 `mp3`。
  3. 候选 URL 去重，下载时附带平台 Referer（`adapters::referer_for_url`）。
- **试听识别**：解析接口标记为试听，或真实时长 ≤80 s（期望 ≥100 s），或真实时长不足期望 65% 时，视为试听片段；会跳过试听候选继续尝试其他线路，全部仅剩试听时返回首个试听片段并提示「当前音源仅提供试听片段（source）」。已缓存结果直接复用（含旁路元数据）。
- 音频缓存命中后 `resolve` 直接返回缓存（`cached=true`），不再请求网络。

### 网易云 / QQ / 酷狗音乐（歌单链接解析）

- **网易云音乐**：`/api/v6/playlist/detail` 获取歌单名、封面、创建者、`trackIds` 全量列表（`tracks` 仅内联前 10 首），再以表单 `c=[{"id":…},…]` 批量调用 `/api/v3/song/detail` 获取前 500 首的歌名、歌手、专辑、时长与封面；单曲链接走同一详情接口。
- **QQ音乐**：`c.y.qq.com/qzone/fcg-bin/fcg_ucc_getcdinfo_byids_cp.fcg?disstid=<id>` 获取 `cdlist[0]`（`dissname`、`nickname`、`logo`、`songlist[].songmid/mid/songname/singer/interval/albumname/albummid`）；`songmid` 作为 id、`media_mid` 作为 `extra`。
- **酷狗音乐**：
  - 普通歌单：分享编码 id 先用移动页 `m.kugou.com/plist/list/<id>/?json=true` 解析出数字 `specialid` 与元数据；歌曲列表走 `http://mobilecdn.kugou.com/api/v3/special/song?specialid=<id>&page=…&pagesize=100`；失败时回退桌面页面 `www.kugou.com/yy/special/single/<id>.html` 内嵌数据。
  - **`gcid_…` 分享歌单**：先抓取移动分享页 `https://m.kugou.com/songlist/<gcid>/`，解析 `window.$output` 获得歌单名、封面、创建者、简介与 `info.songs` 前 10 首；随后用带签名的网关接口 `GET https://gateway.kugou.com/pubsongs/v2/get_other_list_file_nofilt`（md5 签名，Android 客户端参数，`pagesize=100` 分页）拉取完整歌曲列表。第一页通过校验 uid、名称一致性与 hash 重合度从 `collection_3_<uid>_<idx>_0`（idx 1..5）中探测正确的全局歌单 id。接口里只有 `{fileid, shield:1}` 的屏蔽 / 不可播条目会被识别并计数扣除，不计入曲目总数与「未匹配」。
- 解析出的外部歌单曲目保留平台 id、`extra` 与封面，直接交给 LX 音乐源播放；不再逐首转搜 B 站。

---

## 已知限制

- LX 音乐源依赖第三方聚合解析与各平台公开搜索接口，可用性、音质（320k / 128k）与是否仅提供试听随平台策略和曲目 VIP 状态变化；解析失败时会尝试全部回退线路，仍失败则在播放页提示错误。
- 酷我搜索索引噪声较大，部分原版曲目可能不在前列；网易云公开搜索接口有频率限制，自动引导与批量匹配已做节流与重试，但短时间高频刷新仍可能触发限流。
- 封面、音频、波形与歌词均缓存在本地，首次播放某首歌需要等待解析与下载完成（界面有加载指示）；纯音乐或冷门翻唱可能匹配不到同步歌词，此时会显示「暂无同步歌词」提示。
- 歌词来自 QQ 音乐 / 网易云音乐的公开接口，部分歌曲提供译文；当前播放页使用整行进度扫光，进度按行时长与字数估算，不显示逐词上浮或长音强调。接口可用性随平台策略变化。
- 网易云 / QQ / 酷狗歌单链接导入最多读取前 500 首；酷我 / 咪咕目前仅支持搜索与文本列表匹配，不支持歌单链接解析。
- 外部歌单只读取公开接口，无需登录，也不下载原平台音频；平台接口字段或访问策略变化可能导致读取失败。
- 本项目仅供个人学习与音乐欣赏，请勿用于商业用途或大规模抓取。

---

## 开发提示

- **JSON 字段命名**：Rust 结构体为 snake_case；Swift `Codable` 模型为 camelCase，`CoreBridge` 编码/解码均做了自动转换。
- **波形**：每 250 ms 计算 RMS 响度，按 96 个桶求均值后归一化（`(0.08 + 0.92 * n^1.2)`），比峰值法动态范围更好看；结果写入 `cache/waveforms/`。
- **品牌 Logo**：`OpusLogo` 优先读取 Bundle 中 `AppleMusicIcon.png`，按 `.223 × size` 圆角裁切并加细描边。`AppIcon.icns` 由同一母版 PNG 经 `sips` 生成完整 iconset、`iconutil` 打包；`build.sh` 同时复制 PNG 与 SVG 到应用包。`OpusBrandMark` 仅作为资源缺失时回退。
- **动态歌词：行级扫光与滚动**：`LyricsView` 用引擎 5 Hz 的 `currentTime` 锚点插值出连续播放时间，`TimelineView(.animation(minimumInterval: 1/30))` 驱动当前行进度，暂停或关闭歌词动态效果时停表；行号用二分查找定位。当前行 `LyricLineView` 以 `LinearGradient` mask 从左到右扫光（进度按行时长与字数估算），切行时弹簧滚动居中；未唱行保持可读亮度，底部不做渐隐遮罩。`SettingsView` 的歌词预览使用同一套行级扫光逻辑与独立样例时间，并复用歌词动态/翻译开关。
- **Apple Music 播放页布局**：`NowPlayingView` 使用 `GeometryReader` 按窗口宽高计算两栏布局：歌词开启时左控制列（约 392–560 pt）与右歌词列（360–820 pt）之间随窗口宽度保留 72–150 pt 栏间距，宽屏/全屏下多余宽度作为两侧对称留白，避免歌词被拉伸或紧贴封面；两栏内容均在各自栏内居中显示（左侧标题与进度条跟封面同宽居中，歌词逐行水平居中），关闭歌词时为居中单栏（列宽最大 500、封面最大 460）。非封面区域高度按 264 pt 预留（已去掉音量轨），封面尺寸取 `min(列宽 − 32, 可用高度 − 264, 460)`，在 1040×680 最小窗口下仍保证进度条、播放控件与底部按钮全部可见。歌词模式下点击底部歌词按钮、`…` 菜单或按 ⌘⇧G 均会以弹簧动画在双栏与单栏之间切换。
- **调试脚本**：debug 构建下设置 `AURA_DEMO=<home|nowplaying|nowplaying_info|search|search_lx|search_qq|queue_np|queue|import|import_link|playlist|favorites|import_run|settings|large_playlist|lyrics_demo|window_lifecycle|window_quit>` 可由 `DebugHarness.swift` 驱动 AppModel 进入对应界面，便于截图冒烟测试（release 构建不包含）。`AURA_SEARCH_QUERY` 可指定 `search_lx` / `search_qq` 的查询词；`AURA_WINDOW_SIZE=1040x680` 可强制窗口尺寸；`AURA_IMPORT_URL=<链接>` 可指定 `import_link` 场景导入链接；`AURA_SCROLL_BOTTOM=1` 可滚动设置页到底部；`AURA_LYRICS_START`、`AURA_LYRICS_PAUSE=1` 可定位并暂停自包含歌词演示（含片尾长音样例）；`AURA_LYRICS_PLAIN=1` 去掉演示样例的词时间以验证经典 LRC 兜底，配合 `AURA_LYRICS_LONG=1` 可验证长句自动换行。
