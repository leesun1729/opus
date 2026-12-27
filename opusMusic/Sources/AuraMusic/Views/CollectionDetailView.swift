import SwiftUI

struct CollectionDetailView<HeaderArt: View>: View {
    @Environment(AppModel.self) private var model
    @Environment(AppSettings.self) private var settings
#if os(iOS)
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
#endif

    private var isCompact: Bool {
#if os(iOS)
        horizontalSizeClass == .compact
#else
        false
#endif
    }

    let eyebrow: String
    let title: String
    let meta: String
    let note: String?
    let tracks: [Track]
    let playlistId: String?
    let importMissed: [String]
    let isEditable: Bool
    let emptyTitle: String
    let emptyMessage: String
    let backdropCoverURL: String?
    let backdropTrack: Track?
    let presetBackdrop: CoverBackdropColor?
    let backdropPreset: ActiveDetailBackdrop.Preset?
    let fullBleedArt: (() -> AnyView)?
    let onPlay: () -> Void
    let onShuffle: () -> Void
    let onRename: ((String) -> Void)?
    let onDelete: (() -> Void)?
    let headerArt: () -> HeaderArt

    @AuraState private var isRenamePresented = false
    @AuraState private var renameText = ""
    @AuraState private var isDeletePresented = false
    @AuraState private var isMissedExpanded = false
    @AuraState private var scrollOffset: CGFloat = 0
    @AuraState private var extractedBackdrop: CoverBackdropColor? = nil
    @AuraState private var containerWidth: CGFloat = 402

    init(
        eyebrow: String,
        title: String,
        meta: String,
        note: String? = nil,
        tracks: [Track],
        playlistId: String? = nil,
        importMissed: [String] = [],
        isEditable: Bool = false,
        emptyTitle: String = "这里还没有歌曲",
        emptyMessage: String = "在搜索结果中右键歌曲，选择「添加到歌单」即可添加。",
        backdropCoverURL: String? = nil,
        backdropTrack: Track? = nil,
        presetBackdrop: CoverBackdropColor? = nil,
        backdropPreset: ActiveDetailBackdrop.Preset? = nil,
        fullBleedArt: (() -> AnyView)? = nil,
        onPlay: @escaping () -> Void,
        onShuffle: @escaping () -> Void,
        onRename: ((String) -> Void)? = nil,
        onDelete: (() -> Void)? = nil,
        @ViewBuilder headerArt: @escaping () -> HeaderArt
    ) {
        self.eyebrow = eyebrow
        self.title = title
        self.meta = meta
        self.note = note
        self.tracks = tracks
        self.playlistId = playlistId
        self.importMissed = importMissed
        self.isEditable = isEditable
        self.emptyTitle = emptyTitle
        self.emptyMessage = emptyMessage
        self.backdropCoverURL = backdropCoverURL
        self.backdropTrack = backdropTrack
        self.presetBackdrop = presetBackdrop
        self.backdropPreset = backdropPreset
        self.fullBleedArt = fullBleedArt
        self.onPlay = onPlay
        self.onShuffle = onShuffle
        self.onRename = onRename
        self.onDelete = onDelete
        self.headerArt = headerArt
    }

    private var totalDurationMs: Int {
        tracks.reduce(0) { $0 + max(0, $1.durationMs) }
    }

    private var normalizedBackdropURL: String {
        let u = (backdropCoverURL ?? backdropTrack?.normalizedCoverUrl ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if u.hasPrefix("//") { return "https:" + u }
        if u.hasPrefix("http://") { return "https://" + u.dropFirst(7) }
        return u
    }

    private var backdropTaskID: String {
        if let presetBackdrop {
            return "preset|\(presetBackdrop.red),\(presetBackdrop.green),\(presetBackdrop.blue)"
        }
        let norm = normalizedBackdropURL
        if !norm.isEmpty { return "url|\(norm)" }
        if let backdropTrack { return "track|\(backdropTrack.key)" }
        return "seed|\(title)"
    }

    private var resolvedBackdrop: CoverBackdropColor {
        if let presetBackdrop { return presetBackdrop }
        if let extractedBackdrop { return extractedBackdrop }
        let norm = normalizedBackdropURL
        if !norm.isEmpty, let cached = ArtworkStore.shared.cachedDominantColor(forURL: norm) {
            return cached
        }
        if let backdropTrack, let cached = ArtworkStore.shared.cachedDominantColor(for: backdropTrack) {
            return cached
        }
        return CoverBackdropColor.fallback(seed: title)
    }

    var body: some View {
        let backdrop = resolvedBackdrop
        let palette = CoverPagePalette(backdrop: backdrop)
        let activeBackdrop = ActiveDetailBackdrop(
            color: backdrop,
            preset: backdropPreset ?? .cover(url: normalizedBackdropURL, seed: title)
        )
        let heroHeight: CGFloat = isCompact ? 420 : 420

        ScrollView(showsIndicators: false) {
            VStack(alignment: .leading, spacing: 20) {
                DetailBackHeaderBar()
                heroHeader(palette: palette)
                actionBar(palette: palette)
                if !importMissed.isEmpty {
                    DisclosureGroup(isExpanded: $isMissedExpanded) {
                        if isMissedExpanded {
                            LazyVStack(alignment: .leading, spacing: 4) {
                                ForEach(Array(importMissed.enumerated()), id: \.offset) { _, item in
                                    Text(item)
                                        .font(.aura(12))
                                        .foregroundStyle(palette.secondaryText)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                }
                            }
                            .padding(.top, 8)
                        }
                    } label: {
                        Text("未匹配 / 未导入明细（\(importMissed.count) 项）")
                            .font(.aura(12.5, .medium))
                            .foregroundStyle(palette.secondaryText)
                    }
                    .padding(12)
                    .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(palette.controlFill))
                }
                if tracks.isEmpty {
                    EmptyStateView(icon: "music.note.list", title: emptyTitle, message: emptyMessage)
                } else {
                    trackList
                    Text("\(tracks.count) 首歌曲 · \(Fmt.totalDuration(totalDurationMs))")
                        .font(.aura(12))
                        .foregroundStyle(palette.secondaryText)
                        .padding(.top, 10)
                }
            }
            .padding(.horizontal, isCompact ? 18 : 34)
#if os(iOS)
            .padding(.top, isCompact ? 0 : 12)
            .padding(.bottom, 28)
#else
            .padding(.top, 36)
            .padding(.bottom, 130)
#endif
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width in
            if width > 0 { containerWidth = width }
        }
        .onScrollGeometryChange(for: CGFloat.self) { geo in
            -(geo.contentOffset.y + geo.contentInsets.top)
        } action: { _, y in
            scrollOffset = y
        }
#if os(iOS)
        .background {
            if isCompact {
                ImmersiveFullBleedBackdrop(
                    scrollOffset: scrollOffset,
                    heroHeight: 466,
                    pageBackground: palette.background,
                    useSquareWidthAspect: true,
                    fadeStart: 0.66
                ) {
                    if let fullBleedArt {
                        fullBleedArt()
                    } else if !normalizedBackdropURL.isEmpty {
                        SoftenedCoverHeroImage(
                            url: normalizedBackdropURL,
                            seed: title,
                            isWide: false
                        )
                    } else {
                        ArtworkPalette.gradient(for: title)
                    }
                }
                .ignoresSafeArea()
            } else {
                AmbientCoverBackdropLayer(
                    backdrop: activeBackdrop,
                    heroHeight: heroHeight,
                    scrollOffset: scrollOffset
                )
                .ignoresSafeArea()
            }
        }
        .ignoresSafeArea(edges: isCompact ? .top : [])
        .scrollEdgeEffectHidden(isCompact, for: .top)
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(.hidden, for: .navigationBar)
        .toolbarColorScheme(palette.colorScheme, for: .navigationBar)
        .toolbarColorScheme(palette.colorScheme, for: .tabBar)
        .toolbar {
            if isEditable && (onRename != nil || onDelete != nil) {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        if onRename != nil {
                            Button {
                                renameText = title
                                isRenamePresented = true
                            } label: {
                                Label(settings.t("重命名歌单", "Rename Playlist"), systemImage: "pencil")
                            }
                        }
                        if onDelete != nil {
                            Button(role: .destructive) {
                                isDeletePresented = true
                            } label: {
                                Label(settings.t("删除歌单", "Delete Playlist"), systemImage: "trash")
                            }
                        }
                    } label: {
                        Image(systemName: "ellipsis")
                    }
                }
            }
        }
#else
        .preference(key: ActiveDetailBackdropKey.self, value: activeBackdrop)
#endif
        .environment(\.coverPagePalette, palette)
        .environment(\.colorScheme, palette.colorScheme)
        .task(id: backdropTaskID) {
            guard presetBackdrop == nil else {
                extractedBackdrop = nil
                return
            }
            let norm = normalizedBackdropURL
            if !norm.isEmpty {
                if let cached = ArtworkStore.shared.cachedDominantColor(forURL: norm) {
                    extractedBackdrop = cached
                    return
                }
                if let color = await ArtworkStore.shared.dominantColor(forURL: norm), !Task.isCancelled {
                    withAnimation(.easeOut(duration: 0.28)) {
                        extractedBackdrop = color
                    }
                }
                return
            }
            if let backdropTrack {
                if let cached = ArtworkStore.shared.cachedDominantColor(for: backdropTrack) {
                    extractedBackdrop = cached
                    return
                }
                if let color = await ArtworkStore.shared.dominantColor(for: backdropTrack), !Task.isCancelled {
                    withAnimation(.easeOut(duration: 0.28)) {
                        extractedBackdrop = color
                    }
                }
            }
        }
        .alert("重命名歌单", isPresented: $isRenamePresented) {
            TextField("歌单名称", text: $renameText)
            Button("取消", role: .cancel) {}
            Button("保存") {
                let trimmed = renameText.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty { onRename?(trimmed) }
            }
        } message: {
            Text("输入新的歌单名称")
        }
        .alert("删除歌单", isPresented: $isDeletePresented) {
            Button("取消", role: .cancel) {}
            Button("删除", role: .destructive) { onDelete?() }
        } message: {
            Text("确定要删除「\(title)」吗？此操作无法撤销。")
        }
    }

    @ViewBuilder
    private func heroHeader(palette: CoverPagePalette) -> some View {
        if isCompact {
            VStack(alignment: .center, spacing: 6) {
                Color.clear
                    .frame(height: max(250, containerWidth * 0.80))
                Text(eyebrow.uppercased())
                    .font(.system(size: 11, weight: .bold))
                    .tracking(1.4)
                    .foregroundStyle(palette.secondaryText)
                Text(title)
                    .font(.system(size: 26, weight: .heavy))
                    .foregroundStyle(palette.primaryText)
                    .multilineTextAlignment(.center)
                    .lineLimit(2)
                    .minimumScaleFactor(0.7)
                if let note, !note.isEmpty {
                    Text(note)
                        .font(.aura(12.5))
                        .foregroundStyle(palette.secondaryText)
                        .multilineTextAlignment(.center)
                        .lineSpacing(2)
                }
                Text(meta)
                    .font(.aura(12.5, .medium))
                    .foregroundStyle(palette.secondaryText)
            }
            .frame(maxWidth: .infinity)
        } else {
            HStack(alignment: .bottom, spacing: 26) {
                headerArt()
                VStack(alignment: .leading, spacing: 8) {
                    Text(eyebrow.uppercased())
                        .font(.system(size: 11, weight: .bold))
                        .tracking(1.4)
                        .foregroundStyle(palette.secondaryText)
                    Text(title)
                        .font(.system(size: 34, weight: .heavy))
                        .foregroundStyle(palette.primaryText)
                        .lineLimit(2)
                        .minimumScaleFactor(0.6)
                        .fixedSize(horizontal: false, vertical: true)
                    if let note, !note.isEmpty {
                        Text(note)
                            .font(.aura(13))
                            .foregroundStyle(palette.secondaryText)
                            .lineSpacing(2)
                    }
                    Text(meta)
                        .font(.aura(13, .medium))
                        .foregroundStyle(palette.secondaryText)
                }
                .padding(.bottom, 6)
                Spacer(minLength: 0)
            }
            .padding(.top, 8)
        }
    }

    private func actionBar(palette: CoverPagePalette) -> some View {
        HStack(spacing: 12) {
            Button(action: onPlay) {
                Label(settings.t("播放", "Play"), systemImage: "play.fill")
                    .frame(maxWidth: isCompact ? .infinity : nil)
            }
            .buttonStyle(AccentPillButtonStyle(prominent: true))
            .disabled(tracks.isEmpty)
            .opacity(tracks.isEmpty ? 0.45 : 1)

            Button(action: onShuffle) {
                Label(settings.t("随机播放", "Shuffle"), systemImage: "shuffle")
                    .frame(maxWidth: isCompact ? .infinity : nil)
            }
            .buttonStyle(AccentPillButtonStyle(prominent: false))
            .disabled(tracks.isEmpty)
            .opacity(tracks.isEmpty ? 0.45 : 1)

            if !isCompact {
                Spacer(minLength: 0)
            }

            if isEditable, onRename != nil {
                Button {
                    renameText = title
                    isRenamePresented = true
                } label: {
                    Image(systemName: "pencil")
                }
                .buttonStyle(HoverCircleButtonStyle(size: 34))
                .help(settings.t("重命名歌单", "Rename Playlist"))
            }
            if isEditable, onDelete != nil {
                Button {
                    isDeletePresented = true
                } label: {
                    Image(systemName: "trash")
                }
                .buttonStyle(HoverCircleButtonStyle(size: 34))
                .help(settings.t("删除歌单", "Delete Playlist"))
            }
        }
    }

    private var trackList: some View {
        // Only materialize rows near the viewport. Imported playlists can hold
        // thousands of tracks; an eager VStack builds every row (and artwork
        // view) before the first frame can be shown.
        LazyVStack(alignment: .leading, spacing: 2) {
            if isEditable, let playlistId {
                ForEach(Array(tracks.enumerated()), id: \.offset) { _, track in
                    PlaylistTrackRow(
                        track: track,
                        context: tracks,
                        playlistId: playlistId
                    )
                }
            } else {
                ForEach(Array(tracks.enumerated()), id: \.offset) { _, track in
                    TrackRow(
                        track: track,
                        context: tracks,
                        showAlbum: true
                    )
                }
            }
        }
    }
}

/// Keeps drag-target state local to the row so hovering over one track only
/// invalidates that row, not the whole (potentially huge) playlist body.
private struct PlaylistTrackRow: View {
    @Environment(AppModel.self) private var model
    let track: Track
    let context: [Track]
    let playlistId: String
    @AuraState private var isDropTarget = false

    var body: some View {
        TrackRow(
            track: track,
            context: context,
            showAlbum: true,
            isInPlaylistId: playlistId
        )
        .draggable(track.key)
        .dropDestination(for: String.self) { items, _ in
            guard let fromKey = items.first, fromKey != track.key else { return false }
            withAnimation(.easeInOut(duration: 0.2)) {
                model.moveTrackInPlaylist(playlistId: playlistId, fromKey: fromKey, toKey: track.key)
            }
            return true
        } isTargeted: { isDropTarget = $0 }
        .overlay {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(isDropTarget ? Color.auraAccent.opacity(0.85) : Color.clear, lineWidth: 1.5)
                .allowsHitTesting(false)
        }
    }
}
