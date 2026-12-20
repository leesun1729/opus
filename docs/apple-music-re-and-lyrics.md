# Apple Music 播放内核与动态歌词：二进制逆向笔记

> 分析对象：macOS 自带 Music.app **1.7.2**，主二进制 `Music`（72,112,480 字节，universal，本次检查 arm64e slice）。  
> 方法：只读静态分析（`otool -L`、`nm`、Objective-C metadata、`strings`、`lldb` 离线反汇编）＋与 AuraMusic 当前源码逐项对照。没有附加进程、修改系统应用或取得 Apple 源码。  
> 结论标记：**【证据】** 是二进制或源码直接可见的事实；**【推断】** 是由字段、调用关系得到的解释；**【未知】** 是这轮没有可靠恢复的部分。文中 `0x…` 为静态镜像虚地址，只在上述版本有效。

## 1. 先给结论

- **播放内核不是“一个 AVPlayer 加一个进度条”。** Apple 把 UI 状态、播放编排、媒体条目适配和输出分层。应用主二进制通过 `ITMPCPlaybackEngine` 桥接 `MPCPlaybackEngine`，后者关联队列、播放状态迁移和事件流；底层仍链接并驱动 `AVPlayer` / `AVPlayerItem` 输出。
- **歌词不是按行重画整段文字。** Apple 的时间同步歌词在私有 `LyricsX` 层里使用 `CALayer` 家族和层次化的时间数据：`TextContainer → Line → Word → Syllable → Glyph`，并带逐词/逐音节起止时间、原文/译文/音译、状态和独立图层。
- **Apple 的逐帧路径也做了筛选。** 一个 display-link 回调先取得当前需要更新的歌词行视图集合，再只检查这些目标；进度没变就跳过，且对小于 0.5 秒的回退直接忽略。填充渐变通过改 `fillLayer` 与 `gradientLayer` 的 frame 推进，不是每帧给整句文字重新排版。
- **AuraMusic 的初版是行为近似，交付版已落到原生图层与真实词段时间。** 本笔记用来记录对 Apple 二进制的静态分析；第 4 节保留改造前的基线与交付后的变化。交付版仍不等于 Apple 私有实现：目前没有证据可确认 Apple 的动画时长、曲线、羽化像素、各处颜色和全部歌词形态，不能把自行校准的参数称为原版常数。

## 2. 播放内核：从界面控制到音频输出

### 2.1 一条有证据的分层关系

```text
MusicPlayerController / 播放页 ViewModel
    │  展示与交互：歌词、封面、进度拖动、播放模式、音量、路由、队列按钮
    ▼
ITMPCPlaybackEngine（Music 主二进制内的桥接/委托对象）
    │  持有 MPCPlaybackEngine、playerPath、输出上下文；接收引擎回调
    ▼
MPCPlaybackEngine（MediaPlaybackCore，主二进制以弱链接导入）
    │  播放激活、队列、播放行为、事件流、会话/授权/租约
    ▼
ITMPAVItem / ITAVPlayerItem / ITMPAVPlayerItem（媒体条目适配）
    │  asset → player item；响度、音量修正、空间音频/格式/元数据
    ▼
AVPlayer / AVPlayerItem / AVPlayerLayer  ──►  音频、视频、AirPlay 等输出
```

这张图表达的是**职责与依赖**，不是调用栈，也不表示每次播放都线性经过每个框。尤其不能把同一层内部未反编译的线程、队列、解码器细节补画进去。

### 2.2 应用层总控：`MusicPlayerController`

**【证据】** Objective-C metadata 中 `_TtC5Music21MusicPlayerController` 的字段包括：

```text
viewModel, artwork, audioQuality, autoMix, bottomPlayerAccessories,
contextMenu, emojiReactionPicker, favorite, header, playheadScrubber,
route, shuffleAndRepeat, volume, lyrics, dataSource,
buttonDelegate, trackMetadata, playerObserver, buttonDelegateObserver,
timeControlAccessoryObserver, playerView, playingStateDebouncer,
$__lazy_storage_$_viewProvider, queueFooterButton
```

嵌套模型还能看到 `AutoMix`、`BottomPlayerAccessories`、`Header`、`TrackMetadata`、`Artwork`、`ContextMenu`、`ShuffleAndRepeat`、`EmojiReactionPicker`、`AudioQuality`、`Favorite`、`Lyrics`、`LyricsOptions`、`Volume`、`Route`。

**【推断】** 这是播放页的组合式 UI 控制器：进度拖动、路由、音质、队列底栏、收藏和歌词各自有模型/观察者，`playingStateDebouncer` 还暗示播放 UI 状态有去抖。它不是一个负责解码或排队的底层音频引擎。字段名是可验证的；这些嵌套模型的具体行为和更新频率没有还原。

### 2.3 Apple 的编排层：`ITMPCPlaybackEngine` 与 `MPCPlaybackEngine`

**【证据】** 主二进制有 Objective-C 类 `ITMPCPlaybackEngine`，实例变量包括 `_playbackEngine`、`_playerPath`、`_relativeVolume`、`_avOutputContextID`、`_lastSetVolumeTime`、`_engineSharePlayDelegate`。它声明的部分方法包括：

```objc
- (instancetype)initWithEventStreamConsumers:…;
- loadMPCEngine;   - unloadMPCEngine;
- playbackEngineOnlyForSwiftMedia;
- setAudioOutputContext:…;  - setAudioDeviceUID:…;
- setAirplayLocalPlaybackEnabled:…;   - setAirplayLocalPlaybackVolume:…;
- triggerRestore;
// 以及 MPCPlaybackEngine 的委托回调：
- engine:prepareForActivationWithCompletion:;
- engine:requiresAuthorizationToPlayItem:reason:authorizationHandler:;
- engine:didFailToPlayItem:withError:;
- engine:didFailToActivateWithError:resolution:;
- engine:didPauseForLeaseEndWithError:;
- engine:didEndSharedListeningSessionWithError:;
- engine:didReceiveSharedListeningEvent:;
- requestedPropertySetForEngine:;
```

`nm -arch arm64e -u` 同时显示主程序引用了 `MPCPlaybackEngine`、`MPCPlaybackEngineEventStream`、`MPCPlaybackAccountManager`、`MPCPlaybackIntent`、`MPCPlayerPath` 等类，以及一大批播放引擎事件常量，例如 `…ItemBegin/End/Update/Pause`、`…PlaybackBehaviorChanged`、`…QueueAdd`、`…RemoteControlCommandBegin/End`、`…SessionBegin`。

**【推断】** 这组证据把 `ITMPCPlaybackEngine` 指向“把 Apple 播放服务接到系统播放引擎的适配/委托层”；`MPCPlaybackEngine` 才是队列、播放状态迁移、账号/授权、事件流的协调核心。它处理的不是单纯 `play/pause`，而是“准备激活—获得授权—成为当前 item—失败/降级—租约结束暂停—”这一组带原因的会话。

**【边界】** 本轮没有对 `MediaPlaybackCore` 私有框架本体做完整反编译，也没有动态观察线程和内部状态机。因此这里能确认的是导入关系、应用侧桥接方法和职责，而不是 MPC 内部算法、解码器选择、缓冲策略或所有场景的唯一调用路径。

### 2.4 媒体条目适配：`ITMPAVItem` / `ITAVPlayerItem`

**【证据】** `ITMPAVItem` 可见到以下选择器（摘录，不是全部实现）：

```text
_applyLoudnessInfo, _bookmarkTime, _modelPlaybackPosition,
_startTime, _stopTime, _radioStation, _contentItemUserInfo,
_didBecomeActivePlayerItem, _didResignActivePlayerItem,
_updateContentItemIncludingPlaybackState:,
_updateAudioFormatInfoForContentItem:, _emitAudioFormatChangeEvent,
_createStoreRequestContext, _storeUbiquitousIdentifier
```

另一适配类 `ITAVPlayerItem` 的方法含 `initWithAsset:`、`loadAVPlayerItem`、`avPlayerItem`、`startObservingPlayerItem`、`audioFormatInfo`，以及 `setSpatialPlaybackMode:`、`setSoundCheckVolumeNormalization:`、`setVolumeAdjustment:`、`setStreamedLosslessLimits:`、`setSupplementalMetadata:subtitle:`。

**【推断】** 商店媒体不是凭空直接交给输出的：先变成引擎认识的播放条目，再映射成 AVFoundation item；响度信息、Sound Check、音量修正、空间音频、流媒体无损上限、字幕/补充元数据在这一带汇合。`_didBecomeActive…` / `_didResignActive…` 表明条目有激活生命周期，不只是 URL 容器。

**【证据】** 链接和字符串还能确认 `AVPlayer`、`AVPlayerItem`、`AVPlayerLayer`，以及 `replaceCurrentItemWithPlayerItem:`、`seekToTime:toleranceBefore:toleranceAfter:`、`setRate:` 等 AVFoundation 接口存在。

### 2.5 对 AuraMusic 架构的意义

AuraMusic 当前 `PlayerEngine.swift` 是 `@MainActor @Observable` 的薄传输层：自建 `AVPlayer`、5 Hz `addPeriodicTimeObserver`、`load/play/pause/seek/stop`，另有 UI 更新、时钟订阅者、播放结束回调；队列推进在更高层。对本地/公开音源的轻量播放器，这没问题，也不应为了“像 Apple”而调用私有框架。

值得借鉴的是职责边界，而非替换成私有 API：

1. **把“条目是谁”与“如何输出”分开。** 现在 `itemKey`、`loadState`、`isPlaying`、`currentTime`、`duration` 都是同一对象表面；条目越多、异步加载越长，越需要明确的 item 身份与 supersede/token，避免旧 item 的迟到回调污染新曲。
2. **把队列/播放模式做成可解释状态机。** Apple 的 `engine:prepareForActivation…`、授权、`didPauseForLeaseEnd` 等强调播放会因外部条件暂停或失败。AuraMusic 不一定需要 Apple 的租约/授权概念，但值得把“用户暂停、缓冲等待、曲目结束自动接续、外部输出变化、失败”分开记录，而不是仅靠一个布尔值 `isPlaying`。
3. **以事件/原因描述变化。** 对 UI、Now Playing、歌词、统计的关心点不同，事件流比让所有消费者轮询一个不断变化的大模型更稳；本项目已用播放时钟观察者和仅行号变化通知迈了一步。
4. **公开系统能力对应：** 系统媒体控制/Now Playing 属 MediaPlayer/MediaRemote 生态；输出路由是由 AVFoundation/系统路由管理。自建播放器使用公开接口即可，不需要冒充 `MPNowPlayingInfoCenter` 可达 MPC 内部。

## 3. 歌词实现：时间数据树与 CALayer 渲染器

### 3.1 模块与对象总览

**【证据】** 主二进制的 Objective-C 类型名是 `LyricsX.SyncedLyricsLineLayer`、`LyricsX.SyncedLyricsLineView`、`LyricsX.SyncedLyricsViewController`、`LyricsX.LayerPropertyAnimator`、`LyricsX.LineProgressGradientLayer` 等；Bundle 内出现 `LyricsAnimationStatus`、同步歌词调试字符串（到行/滚动/instrumental 过渡等）。可见歌词是一个独立 AppKit/Core Animation 子系统，不是播放器里几个 SwiftUI `Text`。

主要组成：

| 对象 | 直接可见字段或方法 | 含义 |
|---|---|---|
| `SyncedLyricsViewController` | `displayLinkFired`、`handleTap:`、`scrollViewWillBeginScrolling`、`scrollViewDidEndScrolling`、`loadView/viewDidLayout`；内部 `FlippedView` | 宿主控制器/滚动协调，触发帧更新，处理点击和用户滚动状态 |
| `SyncedLyricsLineView` | `isHighlighted/setHighlighted:`、`primaryAction`、`mouseEntered:/mouseExited:`、`layout`、`sizeThatFits:`、无障碍子元素 | 每行宿主视图；有悬停、高亮、布局和无障碍语义 |
| `SyncedLyricsLineLayer` | `contentLayer/containerLayer/backgroundLayer/blurFilter/brightnessFilter/blurRadius/isHighlighted/isLineFocused/isScrolling/isSelected/…` | 整行视觉合成与状态；模糊/亮度存在图层滤镜路径 |
| `LineProgressGradientLayer`（嵌套 `NoAnimationGradientLayer`） | `actionForKey:` 覆盖 | 专用进度渐变层；隐式动画类别被定制 |
| `LayerPropertyAnimator` | `animationCurve`、`animations`、`layerAnimationMap`、`layers`、`totalAnimations`、`completionCount`、`completionHandlers`、`delay`、`extraKeyPaths`、`state` | 通用图层属性动画驱动器的结构证据，**不是某条曲线的数值证据** |

`ImmersiveLyricsViewController` 也存在（有 `artwork`、`centricArtwork`、`lyrics`、`viewModel`），说明还有沉浸式展示入口；不能由名字直接推断它的所有模态行为。

### 3.2 数据模型：真正细的时间粒度

**【证据】** 从嵌套类的实例变量可还原出下列层级（只列相关字段）：

```text
SyncedLyricsLineLayer
├─ TextContainer: text, transliterationText, lines, frame, layers
│  └─ Line: text, characterRange, words, isTransliteration,
│           startTime, endTime, animationKind, direction, frame, layer,
│           ignoreProgress, lastProgressedToSyllable, maxSublayerHeight
│     └─ Word: correspondingLyricWord, text, range, syllables, index, run,
│              animationStatus, frame, originalFrame, layer,
│              xOffset, widthOffset, crossfadeAnimationParameters,
│              overlayLayer, deglowAnimator
│        └─ Syllable: correspondingLyricSyllable, text, glyphs, range,
│                   run, textPosition, animationStatus, startTime, endTime,
│                   frame, originalFrame, layer, xOffset
│           └─ Glyph: glyphIndex, textPosition, run, text, frame,
│                    originalFrame, layer, xOffset
└─ SBS_TextContentLayer.TextLayer: text, words, transliteratedText,
   transliteratedWords, translatedText, language, translationLanguage,
   transliterationLanguage, progress, isSelected, isScrolling, alignment,
   direction, capabilities, renderedDirection, kind, pendingTranslationUpdate,
   translationLabel, textKitManager, textContainer, textLayoutDiffMetadata,
   lineBreakAdjustmentCountMap, frame, layers …
   └─ Word.WordLayer, Syllable.SyllableLayer / SyllableContainerLayer,
      Glyph.GlyphLayer …
```

这些是类字段名，不能自动等同于全部计算属性或运行时每个文档都填满；但关系足够明确：

- **行不是最小同步单位。** `Line` 有起止；`Word`、`Syllable` 也有动画状态和几何；`Syllable` 直接带 `startTime/endTime`。因此可按真实时间逐音/逐词揭示，而不是用整行百分比猜。
- **多语言内容在模型内。** 译文、音译、语言及各自词/字符内容由 `TextLayer` 管，而非把整句翻译当额外字符串贴在下面。`kind`、`capabilities`、`pendingTranslationUpdate` 暗示不同内容有差异/待更新状态，具体枚举未恢复。
- **背景内容有独立路径。** `correspondingLyricSyllable`、`correspondingLyricWord`、`overlayLayer`、`backgroundTextLayer`、`backgroundPosition/backgroundDirection`、`deglowAnimator`、`crossfadeAnimationParameters` 都出现在证据里。**推断**是可叠加的层次（例如和声/已唱部分叠层、淡入淡出/去光），不是单一进度遮罩；具体哪个字段对应主唱、和声、二重唱或某一种效果，需要继续恢复初始化代码，不能凭字段名定论。
- **宽高与位置是缓存状态。** `originalFrame/frame/xOffset/widthOffset`、`lastSizedWidth`、`lineBreakAdjustmentCountMap`、`maxSublayerHeight`、`textLayoutDiffMetadata` 说明布局结果被记住/增量调整，提示包括宽度变化后的换行修正，但不足以还原完整排版算法。

### 3.3 一个帧里发生什么：可见集合、进度门控、应用更新

**【证据】** 下面的名字中只有类/方法名来自 metadata；`sub_……` 是地址，不是 Apple 符号。

```text
0x1010e2f34  帧回调主体，nm 给出大小 0x4f4
0x10106956c  取得行视图集合；内部 0x1010640cc 懒取 manager
0x1010b9b90  Swift Dictionary 的通用查找（返回 Double），不是计时器/插值 API
0x101079e3c  对目标应用新进度，参数含 w0=1；体量约 0x524，未完整还原
0x1010e04c8, 0x1010ee460, 0x1010abae0, 0x1010dec80  尾部滚动/布局相关调用；语义未完全命名
```

把 `tick-update.txt`、`tick-array-getter.txt`、`timing-calc.txt`、`tick-apply-progress.txt`、`tick-tail.txt` 按数据流连起来，可得到如下**重建伪代码**（不是 Apple 原始源码）：

```swift
// sub_1010E2F34 的重建骨架；省略 Swift 引用计数、桥接与错误分支
func frameTick() {
    guard let manager = weakDelegate else { return }
    let targets = manager.visibleTargets() // 0x10106956c
    // visibleTargets 内部用 CGRectIntersectsRect 与一个 rect 判定相交
    for view in targets {
        guard let target = view as? ExpectedLineViewClass, let layer = target.someLayer else { continue }
        lock(target.lock)
        let t = layer.currentProgress()       // blraa 间接调用，取 v8
        let offset = layer.timeOffsetForLookup ?? 0  // 0x1010b9b90 查表，取 v9
        unlock(target.lock)
        let next = t - offset
        let old = layer.renderedProgress           // v0
        if next == old { continue }
        if next < old {
            let delta = old - next
            if delta < 0.5 { continue }             // 小数回退被此路径忽略
        }
        layer.renderedProgress = next
        applyProgress(layer, animatedOrDirectionFlag: 1, value: next) // 0x101079e3c
    }
    // 之后另有挂起任务的检查/滚动及布局调用；不是上面的进度循环
}
```

其中小数回退的判据在 `0x1010e311c–0x1010e3194`：先 `fcmp d8, d0`（新值对旧值），旧减新到 `d1`，再用 `fccmp d1, d10, #0, mi`，而 `d10` 由 `fmov d10, #0.5` 设置；比较结果为 `mi` 时跳走不应用。等值在更早的 `b.eq` 跳走。**结论只限这条进度更新路径：小于半秒的回退不写回；大回退可以写回，前进/等值另有分支。不能扩大为“Apple 播放器忽略所有小于半秒的 seek”。**

`0x1010b9b90` 的汇编按 hash seed、位图/linked bucket 读取，是 Dictionary 下标实现；因此上式的 `t - offset` 是帧内的计算，不是“系统提供会自动插值的计时器”。`t` 经 `blraa` 间接取得这一层含义明确，d8 的来源/所属 Swift 类型未可靠恢复。

**【推断】** 筛选可见行能减少屏幕外歌词的逐帧工作；进度相等跳过则把显示刷新与有效变化分开。无符号 Swift 访问、桥接、弱引用和几何都在，说明不是简单循环改 alpha。**未知**的是 display link 实际频率、系统是否随刷新率/pro motion 调整、哪些状态还由独立动画器驱动、以及尾部滚动函数的所有触发条件。

### 3.4 填充前沿：两个 layer 的 frame 算术

**【证据】** `Line.LineLayer` 持有 `backgroundColorLayer`、`gradientLayer`；另有 `fillLayer` 参与 `0x1010f72c0` 的布局。该函数的 frame 计算已从 `gradient-layout.txt` 核对。令 `W/H = bounds` 宽高，`f = featherWidth`，`p = outerVerticalPadding`，方向判别字节为 `dir`：

```swift
let fillX: Double
let gradientX: Double
let gradientWidth: Double
if dir == 1 {
    fillX = f
    gradientX = 0
    gradientWidth = f
} else {
    gradientWidth = f
    gradientX = max(0, W - f)
    fillX = gradientX
}
fillLayer.frame = CGRect(x: fillX, y: 0, width: max(0, W - f), height: H)
gradientLayer.frame = CGRect(x: gradientX, y: -p, width: gradientWidth, height: H + 2 * p)
```

`0x1010f74b4` 一侧可以看到：创建/配置 `CAGradientLayer` 的颜色数组；用 `CGColorCreateCopyWithAlpha(color, 0.0)` 为原色生成 alpha 为 0 的副本作为梯度另一端；把纯色设到 `fillLayer.backgroundColor`。具体颜色数组顺序、呼吸/亮光叠加如何编排未定。

**【推断】** 这是一个“实心填充＋一条带透明端的窄渐变带”的实现：进度移动的是交界与填充宽度，羽化带承担亮字到暗字的软过渡；方向只改变羽化在尾部还是首部。竖直 padding 保证滤镜/发光不被 layer 边界裁切。它解释了为什么不必每帧把整句 GIF 化或重排字形。**不能从这段公式推出固定的羽化像素/百分比、动画时长或 easing，也不能直接把 `dir/gradientKind` 映射到某种歌词类型。**

### 3.5 逐词/逐音节与状态动画仍有哪些证据边界

**【证据】** `Word.WordLayer` 有 `textLayer`、`backgroundTextLayer`、`progress`、`isSelected`、`currentAnimators`；`Word` 有 `overlayLayer`、`deglowAnimator`、`crossfadeAnimationParameters`；`Syllable` 有 `animationStatus`、`currentAnimators`；各层可见 `LayerPropertyAnimator` 及其 `animationCurve/delay/completionHandlers`。`SyncedLyricsViewController` 有滚动开始/结束、行点击入口。

**【推断】** 系统可以按 word/syllable 的实际起止安排独立动画，含叠层交叉淡化与收光，且可能由统一属性动画器批量推进多个图层属性。这是基于元数据的推断，尚不是已验证的 Apple 动画实现。AuraMusic 初版没有这一层；交付版已按 AMLL 的连续时间姿态与自身校准加入逐词层推进和长音强调，但不把它标为 Apple 的交叉淡化、收光或其统一属性动画器。

**【未知】** 各 `animationKind` 枚举值及对应视觉、`crossfadeAnimationParameters` 数值、spring/cubic 参数、延迟、模糊半径、亮暗色值、背景和声的具体布局/出现时机、拖动后的恢复时机、Reduce Motion 分支等，本轮均未可靠恢复。仅凭 selector/metadata 写具体数值就是编造。

## 4. 对照 AuraMusic：初版基线、交付后的改进与剩余差距

项目：`AuraMusic/Sources/AuraMusic/LyricsRuntime.swift`、`Views/LyricsView.swift`、`PlayerEngine.swift`；歌词数据在 `AuraCore`。

| 维度 | Apple Music（本二进制可见） | AuraMusic 原生改造前的初版基线 | 差距 |
|---|---|---|---|
| 时钟 | 控制器由 `displayLinkFired` 触达帧回调，存在 layer 动画器 | `AVPlayer` 5 Hz periodic tick；运行库以 `anchorTime/anchorDate` 在帧内插值 | 优化目标一致，不是同一套时钟或帧率 |
| 刷新范围 | tick 拿到相交过滤后的视图集；隐藏行不进入该路径 | `LyricsRuntime` 仅行号变时通知；唯一当前行含 `TimelineView(.animation(minimumInterval: 1/30))`，非当前行静态 | 都避免全列表每帧重算；Apple 是可见区，AuraMusic 是单行 |
| 行定位/回退 | 目标进度相等跳过；小于 0.5 秒的后退在此路径忽略 | 行号二分（+60 ms 容差）；进度 clamp `0…1`；seek 推 tick 重锚定 | 没有实现 Apple 的逐目标单调门控；AuraMusic 的 seek 需要立即生效 |
| 内容模型 | TextContainer/Line/Word/Syllable/Glyph、真实分层时间、译文/音译及 kind/capabilities | `LyricLine { timeMs, endMs?, text, translation? }`；Rust `parse_lrc` 消费普通 LRC 行时间 | **最根本的差距：数据模型只有行级** |
| 填充算法 | 纯色 `fillLayer` + 窄 `gradientLayer` frame 推进；透明色以同色 alpha 0 构造 | 当前行两个 `Text`；上层用 SwiftUI `LinearGradient` mask，亮区到 `progress - 0.07`，clear 到 progress | 都是蒙版软前沿，但常数和渲染载体不同；0.07 是项目自有调参，不是 Apple 二进制提取值 |
| 扫光时间 | 细粒度起止存在，具体调度深于本轮已还原 | `sung = min(gap, max(1.6, max(1, text.count) * 0.36 + 0.7))`，线性从行首到估算末尾 | 字多不一定唱得久；间隙、延迟、重复字、长音、背景和声均可能偏 |
| 焦点动画 | `isLineFocused/isHighlighted/isScrolling/isSelected`、模糊/亮度滤镜、LayerPropertyAnimator | 当前/过去/未来明暗、阴影、非当前 blur 0.35、当前 scale 1.03；行切换 spring 0.45/0.85，滚动 spring 0.55/0.88 | 有焦点层次与过渡；具体时长/曲线/模糊均为本项目视觉调参，不能标称 Apple 原参数 |
| 译文/音译 | 独立语言、translation/transliteration 字段、词级内容 | 逐句 `translation`，随设置与焦点调透明度；无音译、无词级译文 | 文本和样式不等价 |
| 和声/间奏等 | 可见 `corresponding…`、background/overlay/deglow、instrumental 调试文案等线索 | 仅歌曲主歌词行；空行/间奏通常只是时间推进 | 未复刻高级形态 |
| 无障碍/交互 | 独立无障碍元素/子元素、primaryAction、悬停进出、滚动开始结束控件 | 每句是 Button，seek 到该行；`accessibilityHint("跳到这一句")`；ScrollViewReader 居中；Reduce Motion 停扫光，可设置关闭 | 基本交互有；用户拖动后暂缓自动跟随、VoiceOver 焦点/播报节奏未达到同层验证 |

上表描述的是**原生改造之前的基线**，不代表本次最终交付。具体交付与验证如下。

### 4.1 本次交付后的状态

- **时间数据**：Rust 从可用歌曲的 YRC 解析绝对毫秒词段，经 `LyricWord` 传到 Swift；普通 LRC 不伪造词时间，使用可见的估时兜底。
- **刷新与分层**：播放页只给活动行装一个原生 `CADisplayLink`，暂停、失窗或离开页面即停表；Core Text 预渲染，Core Animation 分离底层字形、纯白高光、裁剪填色与羽化渐变，只更新图层状态和几何。已移除播放页活动行的逐帧 SwiftUI `TimelineView` 文字重绘。
- **逐词与长音**：有词时间时每个词段有独立进度和图层；连续时间长音采用上浮、缩放和辉光强调，具体强度与缓动是本项目参考 AMLL 设计后的校准，不是从 Apple 配置结构恢复的数值。
- **经典 LRC 与预览**：普通 LRC 的整句（包括自动换行）栅格化为一个原生文字块，由同一横向渐变 mask 扫光；它没有逐词姿态，且估时可能偏离真实唱法。设置页复用同一组件，使用独立的样例时间，仅该预览使用条件 `TimelineView`，不占播放页热路径。
- **验收口径**：已以实际窗口的静止帧、连续帧与像素剖面核对亮段、渐变尾、底色、译文、长音姿态和换行；CPU/RSS 为软件测量，不覆盖 GPU 成本、所有硬件上的帧稳定性或真 Apple 客户端逐帧像素一致性。

一句话评价：**交付版借鉴 Apple Music 的可见分层机制与 AMLL 的动效设计，完成了真实词级数据、原生图层扫光及经典 LRC 的优化兜底；它是证据约束下的独立实现，不是 Apple 私有组件的反编译重建，也不宣称逐音节、和声、音译等未完成形态已获得原版效果。**


## 5. 如果继续做，优先级应由数据而不是 spring 参数决定

1. **先把歌词数据契约升到独立文档。** 至少让 line 拥有 tokens（text、start、end、角色/声道/背景）、translation/transliteration 与 capabilities；解析器用可选字段，旧 LRC 保底。此处是给后续增强的路线：逆向时只核对了普通 LRC 请求，后来已接入的网易 `v1` 真实 YRC 词段与功能开关见 README 和当前源码；仍不应由估时器伪造词级时间。
2. **再改渲染算法。** 对有时间数据的 token 按其真实 start/end 推进；保留单活动行/可见行策略。逐字宽度须从 TextKit/CoreText 实测，不能按 Unicode `count` 乘常数。若跨词时保留同一行，只更新小范围 token/layer；仅此才接近 Apple 的题面。
3. **把时钟一致性做成运行库能力。** 播放秒数、外部 seek、曲目切换、暂停/缓冲、播放速率变化用不同事件明确表达；对纯显示指针才做单调/回退阈值，并在 seek 时显式重置。否则很容易复现 Apple 的小回退过滤，却让用户拖回歌词时卡住。
4. **最后才是曲线与材质对齐。** 在获得样本或进一步还原 `LayerPropertyAnimator`/`Line.LineLayer` 配置前，把现有动画参数标注为 Aura 自有调参；用 Instruments/Signposts 测帧时与 SwiftUI view update，别把“CPU 百分比较低”当成 GPU/合成成本也已证明。

## 6. 证据索引与复现入口

原始输出全部在项目 `build/re/`，与 Apple 系统和应用数据分开；只用于静态研究。

| 文件 | 内容 |
|---|---|
| [`music-arm64e-nm.txt`](../build/re/music-arm64e-nm.txt) | arm64e 符号表原始输出（6.4 MB 级） |
| [`music-lyrics-symbols.txt`](../build/re/music-lyrics-symbols.txt) / [`lyricsx-demangled.txt`](../build/re/lyricsx-demangled.txt) | 歌词符号筛选；混合 Objective-C 与 Swift demangle 结果，后者并不含私有 Swift 方法体恢复 |
| [`music-objc-meta.txt`](../build/re/music-objc-meta.txt) | Objective-C runtime 类/方法/ivar 输出；类名和字段名可局部复核，不把正则相邻行当同一声明 |
| [`tick-update.txt`](../build/re/disasm/tick-update.txt) / [`tick-array-getter.txt`](../build/re/disasm/tick-array-getter.txt) | 帧主体与可见集合获取 |
| [`timing-calc.txt`](../build/re/disasm/timing-calc.txt) / [`tick-apply-progress.txt`](../build/re/disasm/tick-apply-progress.txt) | Dictionary 查找片段；应用进度的大函数，本轮只到调用关系，未完整语义还原 |
| [`tick-tail.txt`](../build/re/disasm/tick-tail.txt) / [`tick-helper.txt`](../build/re/disasm/tick-helper.txt) | 尾部待决任务控制流/辅助检查 |
| [`gradient-layout.txt`](../build/re/disasm/gradient-layout.txt) | 填充与渐变 layer frame；`0x1010f74b4` 的颜色构造 |
| [`lineview-highlight.txt`](../build/re/disasm/lineview-highlight.txt)、[`line-layer-layout.txt`](../build/re/disasm/line-layer-layout.txt) 等 | 行视图/图层布局辅助；不是动画参数表 |

版本和工具：`CFBundleShortVersionString = 1.7.2`，`CFBundleVersion = 1.7.2`。主二进制 SHA-256：`9480ef601f529c5b61821c171d3b608e5051b9651ed7838d097cb17b8ea4425d`。

```sh
# 仅查看，不启动/注入 Music
MUSIC=/System/Applications/Music.app/Contents/MacOS/Music
otool -L "$MUSIC"
nm -arch arm64e -u "$MUSIC" | rg "MPC|AVPlayer|MPNowPlaying"
nm -arch arm64e -n "$MUSIC" | rg "LyricsX" | xcrun swift-demangle --compact
lldb -b -o "target create --arch arm64e $MUSIC" \
  -o "disassemble -a 0x1010e2f34 -c 380" -o quit
# 固定样本；若系统升级应重新定位符号/地址，不能硬套偏移。
```

## 7. 本轮改动状态

本轮只新增这份研究笔记，没有修改 AuraMusic/AuraCore 的实现，也没有把尚未证实的动画常数写入产品代码。功能层面沿用已构建的 v0.3.0：行级动态填充、当前行隔离渲染、译文开关、Reduce Motion 与后台播放等均是现有实现。以上“下一步”是建议路线，不表述为已完成。

> 后续记录（2026-12-20 晚）：AMLL 风格逐词图层实现曾短暂落地，但按用户要求已恢复为上一版行级扫光实现（`LyricsView.swift` 的 `TimelineView` 行级估时进度；`LyricsRuntime`、`SyncedLyricRenderer`、`LyricLayerView`、`LyricMotion` 已移除）。本笔记中的逆向分析与建议保留作研究参考。
