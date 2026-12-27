import SwiftUI

// MARK: - Shared Back Bar for Pushed Apple Music Detail Views

struct DetailBackHeaderBar: View {
    @Environment(AppModel.self) private var model
    @Environment(AppSettings.self) private var settings
    @Environment(\.coverPagePalette) private var coverPalette
    var title: String = ""

    var body: some View {
#if os(macOS)
        if model.canNavigateBack {
            HStack(spacing: 10) {
                Button {
                    model.navigateBack()
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "chevron.left")
                            .font(.system(size: 13.5, weight: .bold))
                        Text(settings.t("返回", "Back"))
                            .font(.aura(13.5, .semibold))
                    }
                    .foregroundStyle(coverPalette?.primaryText ?? Color.auraAccentSoft)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .frame(minHeight: 36)
                    .background {
                        if let palette = coverPalette {
                            Capsule(style: .continuous)
                                .fill(palette.controlFill.opacity(0.88))
                                .overlay(
                                    Capsule(style: .continuous)
                                        .strokeBorder(palette.separator, lineWidth: 0.65)
                                )
                        }
                    }
                    .contentShape(Capsule())
                    .modifier(OptionalBackGlass(enabled: coverPalette == nil))
                }
                .buttonStyle(.plain)
                .contentShape(Capsule())

                if !title.isEmpty {
                    Text(title)
                        .font(.aura(14, .semibold))
                        .foregroundStyle(coverPalette?.secondaryText ?? Color.auraSecondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .padding(.bottom, 6)
        }
#endif
    }
}

private struct OptionalBackGlass: ViewModifier {
    let enabled: Bool

    @ViewBuilder
    func body(content: Content) -> some View {
        if enabled {
            content
                .auraGlassCapsule(interactive: true)
                .overlay(
                    Capsule(style: .continuous)
                        .strokeBorder(Color.auraStroke, lineWidth: 0.65)
                        .allowsHitTesting(false)
                )
        } else {
            content
        }
    }
}

// MARK: - Recently Added (Apple Music Library Landing Grid)

struct RecentlyAddedView: View {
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

    private var syncedCloudPlaylists: [RemotePlaylistSummary] {
        model.orderedSyncedCloudPlaylists
    }

    var body: some View {
        let columns = isCompact
            ? [GridItem(.flexible(), spacing: 14, alignment: .top), GridItem(.flexible(), spacing: 14, alignment: .top)]
            : [GridItem(.adaptive(minimum: 162, maximum: 192), spacing: 20, alignment: .top)]

        ScrollView(showsIndicators: false) {
            VStack(alignment: .leading, spacing: 24) {
#if os(macOS)
                HStack {
                    Text(settings.t("最近添加", "Recently Added"))
                        .font(.system(size: isCompact ? 30 : 34, weight: .bold))
                        .foregroundStyle(Color.auraText)
                    Spacer()
                    Button {
                        model.isImportPresented = true
                    } label: {
                        Label(settings.t("导入歌单", "Import Playlist"), systemImage: "square.and.arrow.down")
                    }
                    .buttonStyle(AccentPillButtonStyle(prominent: false))
                }
                .padding(.top, 8)
#endif

                if model.library.playlists.isEmpty && syncedCloudPlaylists.isEmpty && model.derivedAlbums.isEmpty {
                    EmptyStateView(
                        icon: "clock",
                        title: "资料库暂无内容",
                        message: settings.t("导入歌单、喜爱歌曲，或登录账号同步个人歌单。", "Import playlists, favorite songs, or sign in to sync your cloud playlists."),
                        actionTitle: "登录账号",
                        action: { model.isAccountSheetPresented = true }
                    )
                } else {
                    if !model.library.playlists.isEmpty || !syncedCloudPlaylists.isEmpty {
                        VStack(alignment: .leading, spacing: 14) {
                            Text("歌单")
                                .font(.system(size: 20, weight: .bold))
                                .foregroundStyle(Color.auraText)
                            LazyVGrid(columns: columns, alignment: .leading, spacing: 22) {
                                ForEach(model.library.playlists) { playlist in
                                    PlaylistCard(playlist: playlist, cardSize: isCompact ? 160 : 170)
                                }
                                ForEach(syncedCloudPlaylists) { summary in
                                    RemotePlaylistCard(summary: summary, cardSize: isCompact ? 160 : 170)
                                }
                            }
                        }
                    }

                    if !model.derivedAlbums.isEmpty {
                        VStack(alignment: .leading, spacing: 14) {
                            Text("专辑")
                                .font(.system(size: 20, weight: .bold))
                                .foregroundStyle(Color.auraText)
                            LazyVGrid(columns: columns, alignment: .leading, spacing: 22) {
                                ForEach(Array(model.derivedAlbums.prefix(24))) { album in
                                    AlbumGridCard(album: album, cardSize: isCompact ? 160 : 170)
                                }
                            }
                        }
                    }
                }
            }
            .padding(.horizontal, isCompact ? 18 : 32)
#if os(iOS)
            .padding(.top, 4)
            .padding(.bottom, 28)
#else
            .padding(.top, isCompact ? 14 : 24)
            .padding(.bottom, isCompact ? 176 : 124)
#endif
        }
#if os(iOS)
        .background(AmbientBackground())
        .navigationTitle(settings.t("最近添加", "Recently Added"))
        .navigationBarTitleDisplayMode(.large)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    model.isImportPresented = true
                } label: {
                    Label(settings.t("导入歌单", "Import"), systemImage: "square.and.arrow.down")
                }
            }
        }
#endif
    }
}

// MARK: - Artists Grid & Apple Music–Style Artist Detail Page

struct ArtistsView: View {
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

    var body: some View {
        let artists = model.derivedArtists
        let columns = isCompact
            ? [GridItem(.flexible(), spacing: 16), GridItem(.flexible(), spacing: 16)]
            : [GridItem(.adaptive(minimum: 148, maximum: 176), spacing: 22)]

        ScrollView(showsIndicators: false) {
            VStack(alignment: .leading, spacing: 22) {
#if os(macOS)
                Text(settings.t("艺人", "Artists"))
                    .font(.system(size: isCompact ? 30 : 34, weight: .bold))
                    .foregroundStyle(Color.auraText)
                    .padding(.top, 8)
#endif

                if artists.isEmpty {
                    EmptyStateView(
                        icon: "music.mic",
                        title: "还没有艺人",
                        message: "播放或导入音乐后，这里会按艺人自动归类。"
                    )
                } else {
                    LazyVGrid(columns: columns, spacing: 24) {
                        ForEach(artists) { artist in
                            Button {
                                model.navigate(to: .artist(artist.name))
                            } label: {
                                VStack(spacing: 10) {
                                    RemoteCoverView(
                                        url: artist.coverUrl,
                                        seed: artist.name,
                                        size: isCompact ? 132 : 144,
                                        isCircle: true,
                                        shadow: true,
                                        placeholderSymbol: "music.mic"
                                    )
                                    Text(artist.name)
                                        .font(.aura(14, .semibold))
                                        .foregroundStyle(Color.auraText)
                                        .lineLimit(1)
                                    Text("\(artist.tracks.count) 首歌曲")
                                        .font(.aura(12))
                                        .foregroundStyle(Color.auraSecondary)
                                }
                                .frame(maxWidth: .infinity)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
            .padding(.horizontal, isCompact ? 18 : 32)
#if os(iOS)
            .padding(.top, 4)
            .padding(.bottom, 28)
#else
            .padding(.top, isCompact ? 14 : 24)
            .padding(.bottom, isCompact ? 176 : 124)
#endif
        }
#if os(iOS)
        .background(AmbientBackground())
        .navigationTitle(settings.t("艺人", "Artists"))
        .navigationBarTitleDisplayMode(.large)
#endif
    }
}

/// Full-bleed Apple Music–inspired Artist detail page with sharp progressive
/// portrait hero, extracted dark artist theme, cutout play circle, and albums shelf.
struct ArtistDetailView: View {
    @Environment(AppModel.self) private var model
    let artistName: String
#if os(iOS)
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
#endif
    @AuraState private var scrollOffset: CGFloat = 0
    @AuraState private var extractedTheme: CoverBackdropColor? = nil
    @AuraState private var containerWidth: CGFloat = 402

    private var isCompact: Bool {
#if os(iOS)
        horizontalSizeClass == .compact
#else
        false
#endif
    }

    private var artistSummary: ArtistSummary {
        if let found = model.derivedArtists.first(where: { $0.name.caseInsensitiveCompare(artistName) == .orderedSame }) {
            return found
        }
        let matching = model.allLibraryTracks.filter {
            $0.artist.localizedCaseInsensitiveContains(artistName)
        }
        return ArtistSummary(
            name: artistName,
            coverUrl: matching.first?.normalizedCoverUrl ?? "",
            tracks: matching,
            albums: []
        )
    }

    private var normalizedCoverURL: String {
        let u = artistSummary.coverUrl.trimmingCharacters(in: .whitespacesAndNewlines)
        if u.hasPrefix("//") { return "https:" + u }
        if u.hasPrefix("http://") { return "https://" + u.dropFirst(7) }
        return u
    }

    private var resolvedTheme: CoverBackdropColor {
        if let extractedTheme { return extractedTheme }
        let url = normalizedCoverURL
        if !url.isEmpty, let cached = ArtworkStore.shared.cachedArtistTheme(forURL: url) {
            return cached
        }
        return CoverBackdropColor.fallback(seed: artistName)
    }

    var body: some View {
        let info = artistSummary
        let theme = resolvedTheme
        let palette = CoverPagePalette(backdrop: theme, forceDark: true)
        let heroHeight: CGFloat = 420
        let upward = max(0, -scrollOffset)
        let shadeFactor = max(0.62, 1.0 - Double(upward) / 900.0)
        let activeBackdrop = ActiveDetailBackdrop(
            color: theme,
            preset: .cover(url: normalizedCoverURL, seed: info.name),
            dimFactor: shadeFactor
        )

        ScrollView(showsIndicators: false) {
            VStack(alignment: .leading, spacing: 22) {
                DetailBackHeaderBar()
                    .padding(.horizontal, isCompact ? 18 : 32)

                if isCompact {
                    VStack(spacing: 14) {
                        Color.clear
                            .frame(height: max(235, containerWidth * 0.75))

                        VStack(spacing: 4) {
                            Text(info.name)
                                .font(.system(size: 32, weight: .bold))
                                .foregroundStyle(Color.white)
                                .multilineTextAlignment(.center)
                                .lineLimit(2)
                                .minimumScaleFactor(0.68)
                            Text("艺人 · \(info.tracks.count) 首歌曲")
                                .font(.aura(13, .medium))
                                .foregroundStyle(palette.secondaryText)
                        }

                        HStack(spacing: 22) {
                            Button {
                                if !info.tracks.isEmpty {
                                    model.shufflePlay(info.tracks)
                                }
                            } label: {
                                Image(systemName: "shuffle")
                                    .font(.system(size: 18, weight: .semibold))
                                    .foregroundStyle(Color.white)
                                    .frame(width: 48, height: 48)
                                    .background(Circle().fill(Color.white.opacity(0.14)))
                            }
                            .buttonStyle(.plain)
                            .disabled(info.tracks.isEmpty)

                            Button {
                                if !info.tracks.isEmpty {
                                    model.playContext(info.tracks, startingAt: 0)
                                }
                            } label: {
                                Circle()
                                    .fill(Color.white)
                                    .overlay {
                                        Image(systemName: "play.fill")
                                            .font(.system(size: 30, weight: .bold))
                                            .offset(x: 2)
                                            .blendMode(.destinationOut)
                                    }
                                    .compositingGroup()
                                    .frame(width: 68, height: 68)
                                    .contentShape(Circle())
                            }
                            .buttonStyle(.plain)
                            .disabled(info.tracks.isEmpty)

                            Button {
                                model.searchQuery = info.name
                                model.submitSearch()
                                model.navigate(to: .search)
                            } label: {
                                Image(systemName: "magnifyingglass")
                                    .font(.system(size: 18, weight: .semibold))
                                    .foregroundStyle(Color.white)
                                    .frame(width: 48, height: 48)
                                    .background(Circle().fill(Color.white.opacity(0.14)))
                            }
                            .buttonStyle(.plain)
                            .help("搜索更多歌曲")
                        }
                        .padding(.top, 2)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.horizontal, 20)
                } else {
                    HStack(alignment: .bottom, spacing: 24) {
                        RemoteCoverView(
                            url: info.coverUrl,
                            seed: info.name,
                            size: 164,
                            isCircle: true,
                            shadow: true,
                            placeholderSymbol: "music.mic"
                        )
                        .overlay(Circle().strokeBorder(Color.white.opacity(0.32), lineWidth: 1.5))

                            VStack(alignment: .leading, spacing: 10) {
                                Text("ARTIST")
                                    .font(.system(size: 11, weight: .bold))
                                    .tracking(1.6)
                                    .foregroundStyle(palette.secondaryText)
                                Text(info.name)
                                    .font(.system(size: 40, weight: .heavy))
                                    .foregroundStyle(Color.white)
                                    .lineLimit(1)
                                    .minimumScaleFactor(0.65)
                                Text("\(info.tracks.count) 首歌曲 · \(info.albums.count) 张专辑")
                                    .font(.aura(13.5, .medium))
                                    .foregroundStyle(palette.secondaryText)

                                HStack(spacing: 12) {
                                    Button {
                                        if !info.tracks.isEmpty {
                                            model.playContext(info.tracks, startingAt: 0)
                                        }
                                    } label: {
                                        Label("播放", systemImage: "play.fill")
                                    }
                                    .buttonStyle(AccentPillButtonStyle(prominent: true))
                                    .disabled(info.tracks.isEmpty)

                                    Button {
                                        if !info.tracks.isEmpty {
                                            model.shufflePlay(info.tracks)
                                        }
                                    } label: {
                                        Label("随机播放", systemImage: "shuffle")
                                    }
                                    .buttonStyle(AccentPillButtonStyle(prominent: false))
                                    .disabled(info.tracks.isEmpty)

                                    Button {
                                        model.searchQuery = info.name
                                        model.submitSearch()
                                        model.navigate(to: .search)
                                    } label: {
                                        Label("搜索更多", systemImage: "magnifyingglass")
                                    }
                                    .buttonStyle(AccentPillButtonStyle(prominent: false))
                                }
                                .padding(.top, 4)
                            }
                            Spacer(minLength: 0)
                    }
                    .padding(.top, 10)
                    .padding(.horizontal, 32)
                }

                // Top Songs
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        Text("歌曲排行")
                            .font(.system(size: 21, weight: .bold))
                            .foregroundStyle(Color.white)
                        Spacer()
                        Button("搜索更多") {
                            model.searchQuery = info.name
                            model.submitSearch()
                            model.navigate(to: .search)
                        }
                        .font(.aura(13, .semibold))
                        .foregroundStyle(palette.secondaryText)
                        .buttonStyle(.plain)
                    }

                    if info.tracks.isEmpty {
                        EmptyStateView(
                            icon: "music.note",
                            title: "资料库暂无该艺人曲目",
                            message: "点击右上角搜索更多曲目并即时播放。",
                            actionTitle: "搜索 \(info.name)",
                            action: {
                                model.searchQuery = info.name
                                model.submitSearch()
                                model.navigate(to: .search)
                            }
                        )
                    } else {
                        LazyVStack(spacing: 2) {
                            ForEach(Array(info.tracks.enumerated()), id: \.offset) { _, track in
                                TrackRow(track: track, context: info.tracks)
                            }
                        }
                    }
                }
                .padding(.horizontal, isCompact ? 18 : 32)

                // Albums shelf
                if !info.albums.isEmpty {
                    VStack(alignment: .leading, spacing: 14) {
                        Text("专辑")
                            .font(.system(size: 21, weight: .bold))
                            .foregroundStyle(Color.white)
                            .padding(.horizontal, isCompact ? 18 : 32)
                        ScrollView(.horizontal, showsIndicators: false) {
                            LazyHStack(spacing: 18) {
                                ForEach(info.albums) { album in
                                    AlbumGridCard(album: album, cardSize: 162)
                                }
                            }
                            .padding(.horizontal, isCompact ? 18 : 32)
                        }
                    }
                }
            }
#if os(iOS)
            .padding(.top, isCompact ? 12 : 12)
            .padding(.bottom, 28)
#else
            .padding(.top, 36)
            .padding(.bottom, 124)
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
                    pageBackground: theme.dimmed(by: shadeFactor),
                    useSquareWidthAspect: true,
                    fadeStart: 0.66
                ) {
                    SoftenedCoverHeroImage(
                        url: normalizedCoverURL,
                        seed: info.name,
                        isWide: false
                    )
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
        .toolbarColorScheme(.dark, for: .navigationBar)
        .toolbarColorScheme(.dark, for: .tabBar)
#else
        .preference(key: ActiveDetailBackdropKey.self, value: activeBackdrop)
#endif
        .environment(\.coverPagePalette, palette)
        .environment(\.colorScheme, .dark)
        .task(id: normalizedCoverURL) {
            let url = normalizedCoverURL
            guard !url.isEmpty else {
                extractedTheme = nil
                return
            }
            if let cached = ArtworkStore.shared.cachedArtistTheme(forURL: url) {
                extractedTheme = cached
                return
            }
            if let color = await ArtworkStore.shared.artistTheme(forURL: url), !Task.isCancelled {
                withAnimation(.easeOut(duration: 0.28)) {
                    extractedTheme = color
                }
            }
        }
    }
}

// MARK: - Albums Grid & Album Detail

struct AlbumGridCard: View {
    @Environment(AppModel.self) private var model
    let album: AlbumSummary
    var cardSize: CGFloat = 166

    var body: some View {
        Button {
            model.navigate(to: .album(album.name, album.artist))
        } label: {
            VStack(alignment: .leading, spacing: 7) {
                RemoteCoverView(
                    url: album.coverUrl,
                    seed: album.name,
                    size: cardSize,
                    cornerRadius: 12,
                    shadow: true
                )
                Text(album.name)
                    .font(.aura(13.5, .semibold))
                    .foregroundStyle(Color.auraText)
                    .lineLimit(1)
                Text(album.artist)
                    .font(.aura(12))
                    .foregroundStyle(Color.auraSecondary)
                    .lineLimit(1)
            }
            .frame(width: cardSize, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

struct AlbumsView: View {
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

    var body: some View {
        let albums = model.derivedAlbums
        let columns = isCompact
            ? [GridItem(.flexible(), spacing: 14, alignment: .top), GridItem(.flexible(), spacing: 14, alignment: .top)]
            : [GridItem(.adaptive(minimum: 162, maximum: 192), spacing: 20, alignment: .top)]

        ScrollView(showsIndicators: false) {
            VStack(alignment: .leading, spacing: 22) {
#if os(macOS)
                Text(settings.t("专辑", "Albums"))
                    .font(.system(size: isCompact ? 30 : 34, weight: .bold))
                    .foregroundStyle(Color.auraText)
                    .padding(.top, 8)
#endif

                if albums.isEmpty {
                    EmptyStateView(
                        icon: "square.stack",
                        title: "还没有专辑",
                        message: "播放或导入带专辑信息的歌曲后，这里会自动按专辑整理。"
                    )
                } else {
                    LazyVGrid(columns: columns, alignment: .leading, spacing: 22) {
                        ForEach(albums) { album in
                            AlbumGridCard(album: album, cardSize: isCompact ? 160 : 170)
                        }
                    }
                }
            }
            .padding(.horizontal, isCompact ? 18 : 32)
#if os(iOS)
            .padding(.top, 4)
            .padding(.bottom, 28)
#else
            .padding(.top, isCompact ? 14 : 24)
            .padding(.bottom, isCompact ? 176 : 124)
#endif
        }
#if os(iOS)
        .background(AmbientBackground())
        .navigationTitle(settings.t("专辑", "Albums"))
        .navigationBarTitleDisplayMode(.large)
#endif
    }
}

struct AlbumDetailView: View {
    @Environment(AppModel.self) private var model
    let albumName: String
    let artistName: String

    private var albumTracks: [Track] {
        if let found = model.derivedAlbums.first(where: {
            $0.name.caseInsensitiveCompare(albumName) == .orderedSame
                && (artistName.isEmpty || $0.artist.caseInsensitiveCompare(artistName) == .orderedSame)
        }) {
            return found.tracks
        }
        return model.allLibraryTracks.filter { $0.album.caseInsensitiveCompare(albumName) == .orderedSame }
    }

    var body: some View {
        let tracks = albumTracks
        let total = tracks.reduce(0) { $0 + max(0, $1.durationMs) }
        VStack(spacing: 0) {
            CollectionDetailView(
                eyebrow: artistName.isEmpty ? "专辑" : artistName,
                title: albumName,
                meta: "\(tracks.count) 首歌曲 · \(Fmt.totalDuration(total))",
                tracks: tracks,
                emptyTitle: "专辑暂无曲目",
                emptyMessage: "尝试在搜索页搜索该专辑获取更多歌曲。",
                backdropCoverURL: tracks.first?.normalizedCoverUrl,
                backdropTrack: tracks.first,
                onPlay: { model.playContext(tracks, startingAt: 0) },
                onShuffle: { model.shufflePlay(tracks) }
            ) {
                RemoteCoverView(
                    url: tracks.first?.normalizedCoverUrl ?? "",
                    seed: albumName,
                    size: 212,
                    cornerRadius: 16,
                    shadow: true
                )
            }
        }
    }
}

// MARK: - All Songs & All Playlists

struct AllSongsView: View {
    @Environment(AppModel.self) private var model
    @Environment(AppSettings.self) private var settings
    @AuraState private var filterText = ""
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

    private var filteredTracks: [Track] {
        let all = model.allLibraryTracks
        let q = filterText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return all }
        return all.filter {
            $0.title.localizedCaseInsensitiveContains(q)
                || $0.artist.localizedCaseInsensitiveContains(q)
                || $0.album.localizedCaseInsensitiveContains(q)
        }
    }

    var body: some View {
        let tracks = filteredTracks
        ScrollView(showsIndicators: false) {
            VStack(alignment: .leading, spacing: 18) {
#if os(macOS)
                HStack(alignment: .center, spacing: 12) {
                    Text(settings.t("歌曲", "Songs"))
                        .font(.system(size: isCompact ? 30 : 34, weight: .bold))
                        .foregroundStyle(Color.auraText)
                    Spacer()
                    if !tracks.isEmpty {
                        Button {
                            model.playContext(tracks, startingAt: 0)
                        } label: {
                            Label(settings.t("播放", "Play"), systemImage: "play.fill")
                        }
                        .buttonStyle(AccentPillButtonStyle(prominent: true))
                        Button {
                            model.shufflePlay(tracks)
                        } label: {
                            Label(settings.t("随机播放", "Shuffle"), systemImage: "shuffle")
                        }
                        .buttonStyle(AccentPillButtonStyle(prominent: false))
                    }
                }
                .padding(.top, 8)

                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 13))
                        .foregroundStyle(Color.auraTertiary)
                    TextField(settings.t("在资料库歌曲中筛选…", "Filter library songs…"), text: $filterText)
                        .textFieldStyle(.plain)
                        .font(.aura(14))
                    if !filterText.isEmpty {
                        Button { filterText = "" } label: {
                            Image(systemName: "xmark.circle.fill")
                                .foregroundStyle(Color.auraTertiary)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 9)
                .background(
                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .fill(Color.auraInputBg)
                )
#else
                if !tracks.isEmpty {
                    HStack(spacing: 12) {
                        Button {
                            model.playContext(tracks, startingAt: 0)
                        } label: {
                            Label(settings.t("播放", "Play"), systemImage: "play.fill")
                        }
                        .buttonStyle(AccentPillButtonStyle(prominent: true))
                        Button {
                            model.shufflePlay(tracks)
                        } label: {
                            Label(settings.t("随机播放", "Shuffle"), systemImage: "shuffle")
                        }
                        .buttonStyle(AccentPillButtonStyle(prominent: false))
                        Spacer()
                    }
                }
#endif

                if tracks.isEmpty {
                    EmptyStateView(
                        icon: "music.note",
                        title: filterText.isEmpty ? settings.t("资料库还没有歌曲", "No Songs Yet") : settings.t("没有匹配的歌曲", "No Matching Songs"),
                        message: filterText.isEmpty ? settings.t("搜索、喜爱歌曲或导入歌单即可充实你的歌曲列表。", "Search, favorite songs, or import playlists to build your library.") : settings.t("试试换一个关键词筛选。", "Try a different filter keyword.")
                    )
                } else {
                    LazyVStack(spacing: 2) {
                        ForEach(Array(tracks.enumerated()), id: \.offset) { _, track in
                            TrackRow(track: track, context: tracks)
                        }
                    }
                }
            }
            .padding(.horizontal, isCompact ? 18 : 32)
#if os(iOS)
            .padding(.top, 4)
            .padding(.bottom, 28)
#else
            .padding(.top, isCompact ? 14 : 24)
            .padding(.bottom, isCompact ? 176 : 124)
#endif
        }
#if os(iOS)
        .background(AmbientBackground())
        .navigationTitle(settings.t("歌曲", "Songs"))
        .navigationBarTitleDisplayMode(.large)
        .searchable(text: $filterText, prompt: settings.t("在资料库歌曲中筛选…", "Filter library songs…"))
#endif
    }
}

struct AllPlaylistsView: View {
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

    @AuraState private var isOrderSheetPresented = false

    var body: some View {
        let columns = isCompact
            ? [GridItem(.flexible(), spacing: 14, alignment: .top), GridItem(.flexible(), spacing: 14, alignment: .top)]
            : [GridItem(.adaptive(minimum: 162, maximum: 192), spacing: 20, alignment: .top)]
        let cloud = model.orderedSyncedCloudPlaylists

        ScrollView(showsIndicators: false) {
            VStack(alignment: .leading, spacing: 26) {
#if os(macOS)
                HStack {
                    Text("所有播放列表")
                        .font(.system(size: isCompact ? 28 : 34, weight: .bold))
                        .foregroundStyle(Color.auraText)
                    Spacer()
                    Button {
                        model.isImportPresented = true
                    } label: {
                        Label("导入歌单", systemImage: "square.and.arrow.down")
                    }
                    .buttonStyle(AccentPillButtonStyle(prominent: false))
                }
                .padding(.top, 8)
#endif

                if !model.library.playlists.isEmpty {
                    VStack(alignment: .leading, spacing: 14) {
                        Text("本地与导入歌单")
                            .font(.system(size: 19, weight: .bold))
                            .foregroundStyle(Color.auraText)
                        LazyVGrid(columns: columns, alignment: .leading, spacing: 22) {
                            ForEach(model.library.playlists) { playlist in
                                PlaylistCard(playlist: playlist, cardSize: isCompact ? 160 : 170)
                            }
                        }
                    }
                }

                if !cloud.isEmpty {
                    VStack(alignment: .leading, spacing: 14) {
                        HStack(alignment: .firstTextBaseline) {
                            Text("云端同步歌单")
                                .font(.system(size: 19, weight: .bold))
                                .foregroundStyle(Color.auraText)
                            Spacer()
                            if cloud.count > 1 {
                                Button {
                                    isOrderSheetPresented = true
                                } label: {
                                    Label(settings.t("排序", "Reorder"), systemImage: "arrow.up.arrow.down")
                                        .font(.aura(12.5, .semibold))
                                        .foregroundStyle(Color.auraAccentSoft)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        LazyVGrid(columns: columns, alignment: .leading, spacing: 22) {
                            ForEach(cloud) { summary in
                                RemotePlaylistCard(summary: summary, cardSize: isCompact ? 160 : 170)
                            }
                        }
                    }
                }

                if model.library.playlists.isEmpty && cloud.isEmpty {
                    EmptyStateView(
                        icon: "music.note.list",
                        title: "还没有播放列表",
                        message: "导入歌单链接或登录网易云/酷狗账号同步歌单。",
                        actionTitle: "登录账号",
                        action: { model.isAccountSheetPresented = true }
                    )
                }
            }
            .padding(.horizontal, isCompact ? 18 : 32)
#if os(iOS)
            .padding(.top, 4)
            .padding(.bottom, 28)
#else
            .padding(.top, isCompact ? 14 : 24)
            .padding(.bottom, isCompact ? 176 : 124)
#endif
        }
#if os(iOS)
        .background(AmbientBackground())
        .navigationTitle("所有播放列表")
        .navigationBarTitleDisplayMode(.large)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    model.isImportPresented = true
                } label: {
                    Label("导入歌单", systemImage: "square.and.arrow.down")
                }
            }
        }
#endif
        .sheet(isPresented: $isOrderSheetPresented) {
            SyncedPlaylistOrderSheet()
                .environment(model)
                .environment(settings)
        }
    }
}

struct SyncedPlaylistOrderSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(AppSettings.self) private var settings
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let playlists = model.orderedSyncedCloudPlaylists
#if os(iOS)
        NavigationStack {
            orderList(playlists)
                .environment(\.editMode, .constant(.active))
                .navigationTitle(settings.t("自定义歌单排序", "Reorder Cloud Playlists"))
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .topBarLeading) {
                        Button(settings.t("恢复默认", "Reset")) {
                            withAnimation(.easeInOut(duration: 0.22)) {
                                model.resetSyncedCloudPlaylistOrder()
                            }
                        }
                        .disabled(!model.hasCustomSyncedCloudPlaylistOrder)
                    }
                    ToolbarItem(placement: .topBarTrailing) {
                        Button(settings.t("完成", "Done")) {
                            dismiss()
                        }
                        .fontWeight(.semibold)
                    }
                }
        }
#else
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Text(settings.t("自定义歌单排序", "Reorder Cloud Playlists"))
                    .font(.system(size: 18, weight: .bold))
                    .foregroundStyle(Color.auraText)
                Spacer()
                if model.hasCustomSyncedCloudPlaylistOrder {
                    Button(settings.t("恢复默认", "Reset")) {
                        withAnimation(.easeInOut(duration: 0.22)) {
                            model.resetSyncedCloudPlaylistOrder()
                        }
                    }
                    .buttonStyle(AccentPillButtonStyle(prominent: false))
                }
                Button(settings.t("完成", "Done")) {
                    dismiss()
                }
                .buttonStyle(AccentPillButtonStyle(prominent: true))
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 16)

            HStack {
                Text(settings.t("拖动歌单或点击右侧箭头调整顺序", "Drag playlists or use the arrows to reorder"))
                    .font(.aura(12))
                    .foregroundStyle(Color.auraSecondary)
                Spacer()
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 10)

            Divider()

            orderList(playlists)
                .listStyle(.inset)
        }
        .frame(minWidth: 440, idealWidth: 480, minHeight: 420, idealHeight: 520)
        .background(Color.auraBgTop)
#endif
    }

    @ViewBuilder
    private func orderList(_ playlists: [RemotePlaylistSummary]) -> some View {
        List {
            ForEach(playlists) { summary in
                HStack(spacing: 12) {
                    RemoteCoverView(
                        url: summary.normalizedCoverUrl,
                        seed: summary.name,
                        size: 40,
                        cornerRadius: 8,
                        placeholderSymbol: summary.isFavorites ? "star.fill" : "music.note.list"
                    )
                    VStack(alignment: .leading, spacing: 2) {
                        Text(summary.name)
                            .font(.aura(14, .semibold))
                            .foregroundStyle(Color.auraText)
                            .lineLimit(1)
                        Text(summary.trackCount > 0 ? "\(summary.trackCount) 首" : (summary.creator.isEmpty ? settings.t("云端歌单", "Cloud Playlist") : summary.creator))
                            .font(.aura(12))
                            .foregroundStyle(Color.auraSecondary)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 8)
#if os(macOS)
                    HStack(spacing: 2) {
                        Button {
                            withAnimation(.spring(response: 0.28, dampingFraction: 0.84)) {
                                model.pinSyncedCloudPlaylistToTop(summary)
                            }
                        } label: {
                            Image(systemName: "arrow.up.to.line")
                                .font(.system(size: 11.5, weight: .semibold))
                        }
                        .buttonStyle(HoverCircleButtonStyle(size: 26))
                        .disabled(!model.canMoveSyncedCloudPlaylist(summary, offset: -1))
                        .help(settings.t("置顶", "Move to Top"))

                        Button {
                            withAnimation(.spring(response: 0.28, dampingFraction: 0.84)) {
                                model.moveSyncedCloudPlaylist(summary, offset: -1)
                            }
                        } label: {
                            Image(systemName: "chevron.up")
                                .font(.system(size: 11.5, weight: .semibold))
                        }
                        .buttonStyle(HoverCircleButtonStyle(size: 26))
                        .disabled(!model.canMoveSyncedCloudPlaylist(summary, offset: -1))
                        .help(settings.t("上移", "Move Up"))

                        Button {
                            withAnimation(.spring(response: 0.28, dampingFraction: 0.84)) {
                                model.moveSyncedCloudPlaylist(summary, offset: 1)
                            }
                        } label: {
                            Image(systemName: "chevron.down")
                                .font(.system(size: 11.5, weight: .semibold))
                        }
                        .buttonStyle(HoverCircleButtonStyle(size: 26))
                        .disabled(!model.canMoveSyncedCloudPlaylist(summary, offset: 1))
                        .help(settings.t("下移", "Move Down"))
                    }
#endif
                }
                .padding(.vertical, 4)
            }
            .onMove { offsets, destination in
                model.moveSyncedCloudPlaylists(from: offsets, to: destination)
            }
        }
    }
}

// MARK: - Daily Mix, Radar Mix & Remote Cloud Playlist Details

struct DailyMixView: View {
    @Environment(AppModel.self) private var model
    @Environment(AppSettings.self) private var settings

    private var tracks: [Track] {
        if !model.discovery.dailySongs.isEmpty { return model.discovery.dailySongs }
        return model.discovery.recommendedSongs
    }

    var body: some View {
        let songs = tracks
        let total = songs.reduce(0) { $0 + max(0, $1.durationMs) }
        CollectionDetailView(
            eyebrow: model.accounts.loggedInCount > 0 ? settings.t("OPUS 个性定制", "MADE FOR YOU") : settings.t("OPUS 精选推荐", "OPUS PICKS"),
            title: settings.t("每日推荐", "Daily Mix"),
            meta: settings.t("\(songs.count) 首歌曲 · \(Fmt.totalDuration(total))", "\(songs.count) songs · \(Fmt.totalDuration(total))"),
            note: model.accounts.loggedInCount > 0
                ? settings.t("根据你的听歌偏好精选推荐", "Tailored daily picks for your listening taste")
                : settings.t("登录账号即可获取专属每日推荐歌单", "Sign in to unlock personalized daily mixes"),
            tracks: songs,
            emptyTitle: settings.t("暂无每日推荐", "No Daily Picks Yet"),
            emptyMessage: settings.t("请检查网络连接或点击刷新重试。", "Check your connection and refresh."),
            presetBackdrop: .dailyMix,
            backdropPreset: .dailyMix,
            fullBleedArt: { AnyView(DailyMixHeroBackground()) },
            onPlay: { model.playContext(songs, startingAt: 0) },
            onShuffle: { model.shufflePlay(songs) }
        ) {
            ZStack {
                DailyMixHeroBackground()
                Text(settings.t("每日推荐", "Daily Mix"))
                    .font(.system(size: 26, weight: .heavy))
                    .foregroundStyle(Color.white)
                    .shadow(color: .black.opacity(0.22), radius: 8, y: 2)
            }
            .frame(width: 184, height: 184)
            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            .shadow(color: Color.auraAccent.opacity(0.32), radius: 16, y: 8)
        }
    }
}

struct RadarMixView: View {
    @Environment(AppModel.self) private var model
    @Environment(AppSettings.self) private var settings

    private var tracks: [Track] {
        if !model.discovery.radarSongs.isEmpty { return model.discovery.radarSongs }
        return Array(model.discovery.recommendedSongs.reversed())
    }

    var body: some View {
        let songs = tracks
        let total = songs.reduce(0) { $0 + max(0, $1.durationMs) }
        CollectionDetailView(
            eyebrow: settings.t("OPUS 私人电台", "PERSONAL STATION"),
            title: settings.t("私人雷达", "Personal Radar"),
            meta: settings.t("\(songs.count) 首歌曲 · \(Fmt.totalDuration(total))", "\(songs.count) songs · \(Fmt.totalDuration(total))"),
            note: settings.t("探索你可能喜欢的新歌与宝藏曲目", "Explore new releases and hidden gems"),
            tracks: songs,
            emptyTitle: settings.t("暂无雷达推荐", "No Radar Picks Yet"),
            emptyMessage: settings.t("登录网易云音乐账号后可获取专属私人漫游推荐。", "Sign in with NetEase to unlock your personal radio."),
            presetBackdrop: .radarMix,
            backdropPreset: .radarMix,
            fullBleedArt: { AnyView(RadarHeroBackground()) },
            onPlay: { model.playContext(songs, startingAt: 0) },
            onShuffle: { model.shufflePlay(songs) }
        ) {
            ZStack {
                RadarHeroBackground()
                Text(settings.t("私人雷达", "Radar"))
                    .font(.system(size: 26, weight: .heavy))
                    .foregroundStyle(Color.white)
                    .shadow(color: .black.opacity(0.22), radius: 8, y: 2)
            }
            .frame(width: 184, height: 184)
            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            .shadow(color: Color.auraAccent.opacity(0.32), radius: 16, y: 8)
        }
    }
}

struct RemotePlaylistDetailView: View {
    @Environment(AppModel.self) private var model
    let summary: RemotePlaylistSummary
#if os(iOS)
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
#endif
    @AuraState private var scrollOffset: CGFloat = 0
    @AuraState private var extractedBackdrop: CoverBackdropColor? = nil
    @AuraState private var isDeletePresented = false
    @AuraState private var containerWidth: CGFloat = 402

    private var isCompact: Bool {
#if os(iOS)
        horizontalSizeClass == .compact
#else
        false
#endif
    }

    private func normalizedCoverURL(for item: RemotePlaylistSummary) -> String {
        let u = item.normalizedCoverUrl.trimmingCharacters(in: .whitespacesAndNewlines)
        if u.hasPrefix("//") { return "https:" + u }
        if u.hasPrefix("http://") { return "https://" + u.dropFirst(7) }
        return u
    }

    var body: some View {
        let key = summary.routeKey
        let detail = model.remotePlaylistCache[key]
        let isLoading = model.loadingRemotePlaylistKeys.contains(key)
        let errorMsg = model.remotePlaylistErrors[key]
        let tracks = detail?.tracks ?? []
        let resolvedSummary = detail?.playlist ?? summary
        let total = tracks.reduce(0) { $0 + max(0, $1.durationMs) }
        let coverURL = normalizedCoverURL(for: resolvedSummary)
        let backdrop = extractedBackdrop
            ?? ArtworkStore.shared.cachedDominantColor(forURL: coverURL)
            ?? CoverBackdropColor.fallback(seed: resolvedSummary.name)
        let palette = CoverPagePalette(backdrop: backdrop)
        let activeBackdrop = ActiveDetailBackdrop(
            color: backdrop,
            preset: .cover(url: coverURL, seed: resolvedSummary.name)
        )
        let heroHeight: CGFloat = 420

        ScrollView(showsIndicators: false) {
            VStack(alignment: .leading, spacing: 20) {
                DetailBackHeaderBar()

                // Crisp un-enlarged cover art over full-screen atmospheric backdrop
                Group {
                    if isCompact {
                        VStack(spacing: 10) {
                            Color.clear
                                .frame(height: max(250, containerWidth * 0.80))
                            headerText(
                                resolvedSummary,
                                trackCount: tracks.isEmpty ? resolvedSummary.trackCount : tracks.count,
                                totalDuration: total,
                                centered: true,
                                palette: palette
                            )
                        }
                        .frame(maxWidth: .infinity)
                    } else {
                        HStack(alignment: .bottom, spacing: 26) {
                            RemoteCoverView(
                                url: resolvedSummary.normalizedCoverUrl,
                                seed: resolvedSummary.name,
                                size: 208,
                                cornerRadius: 16,
                                shadow: true
                            )
                            headerText(
                                resolvedSummary,
                                trackCount: tracks.isEmpty ? resolvedSummary.trackCount : tracks.count,
                                totalDuration: total,
                                centered: false,
                                palette: palette
                            )
                            Spacer(minLength: 0)
                        }
                    }
                }

                // Primary Apple Music action bar
                HStack(spacing: 12) {
                    Button {
                        if !tracks.isEmpty { model.playContext(tracks, startingAt: 0) }
                    } label: {
                        Label("播放", systemImage: "play.fill")
                            .frame(maxWidth: isCompact ? .infinity : nil)
                    }
                    .buttonStyle(AccentPillButtonStyle(prominent: true))
                    .disabled(tracks.isEmpty)

                    Button {
                        if !tracks.isEmpty { model.shufflePlay(tracks) }
                    } label: {
                        Label("随机播放", systemImage: "shuffle")
                            .frame(maxWidth: isCompact ? .infinity : nil)
                    }
                    .buttonStyle(AccentPillButtonStyle(prominent: false))
                    .disabled(tracks.isEmpty)

                    if !tracks.isEmpty && !isCompact {
                        Button {
                            model.saveRemotePlaylistToLibrary(resolvedSummary, tracks: tracks)
                        } label: {
                            Label("加入资料库", systemImage: "plus")
                        }
                        .buttonStyle(AccentPillButtonStyle(prominent: false))
                    }

                    if !isCompact {
                        Spacer()
                    }

                    if !tracks.isEmpty && isCompact {
                        Button {
                            model.saveRemotePlaylistToLibrary(resolvedSummary, tracks: tracks)
                        } label: {
                            Image(systemName: "plus")
                        }
                        .buttonStyle(HoverCircleButtonStyle(size: 36))
                        .help("加入资料库")
                    }

                    Button {
                        model.loadRemotePlaylistIfNeeded(summary, force: true)
                    } label: {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 13.5, weight: .semibold))
                    }
                    .buttonStyle(HoverCircleButtonStyle(size: 36))
                    .help("重新加载歌单")

                    if !isCompact && (summary.isUserOwned || model.isSyncedCloudPlaylist(summary)) {
                        Button {
                            isDeletePresented = true
                        } label: {
                            Image(systemName: "trash")
                                .font(.system(size: 13.5, weight: .semibold))
                        }
                        .buttonStyle(HoverCircleButtonStyle(size: 36))
                        .help("移除云端歌单")
                    }
                }

                Rectangle()
                    .fill(palette.separator)
                    .frame(height: 0.6)

                if isLoading && tracks.isEmpty {
                    HStack(spacing: 12) {
                        ProgressView()
                            .controlSize(.small)
                            .tint(palette.primaryText)
                        Text("正在加载歌单曲目…")
                            .font(.aura(13.5))
                            .foregroundStyle(palette.secondaryText)
                    }
                    .frame(maxWidth: .infinity, alignment: .center)
                    .padding(.vertical, 48)
                } else if let errorMsg, tracks.isEmpty {
                    EmptyStateView(
                        icon: "exclamationmark.triangle",
                        title: "歌单加载失败",
                        message: errorMsg,
                        actionTitle: "重试",
                        action: { model.loadRemotePlaylistIfNeeded(summary, force: true) }
                    )
                } else if tracks.isEmpty {
                    EmptyStateView(
                        icon: "music.note.list",
                        title: "歌单里还没有歌曲",
                        message: "该云端歌单当前为空或仅限登录后访问。"
                    )
                } else {
                    LazyVStack(spacing: 2) {
                        ForEach(Array(tracks.enumerated()), id: \.offset) { _, track in
                            TrackRow(track: track, context: tracks)
                        }
                    }
                    Text("\(tracks.count) 首歌曲 · \(Fmt.totalDuration(total))")
                        .font(.aura(12))
                        .foregroundStyle(palette.secondaryText)
                        .padding(.top, 8)
                }
            }
            .padding(.horizontal, isCompact ? 18 : 32)
#if os(iOS)
            .padding(.top, isCompact ? 0 : 12)
            .padding(.bottom, 28)
#else
            .padding(.top, 36)
            .padding(.bottom, 124)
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
                    SoftenedCoverHeroImage(
                        url: coverURL,
                        seed: resolvedSummary.name,
                        isWide: false
                    )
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
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    if !tracks.isEmpty {
                        Button {
                            model.saveRemotePlaylistToLibrary(resolvedSummary, tracks: tracks)
                        } label: {
                            Label("加入资料库", systemImage: "plus")
                        }
                    }
                    Button {
                        model.loadRemotePlaylistIfNeeded(summary, force: true)
                    } label: {
                        Label("重新加载歌单", systemImage: "arrow.clockwise")
                    }
                    if summary.isUserOwned || model.isSyncedCloudPlaylist(summary) {
                        Divider()
                        Button(role: .destructive) {
                            isDeletePresented = true
                        } label: {
                            Label("移除歌单", systemImage: "trash")
                        }
                    }
                } label: {
                    Image(systemName: "ellipsis")
                }
            }
        }
#else
        .preference(key: ActiveDetailBackdropKey.self, value: activeBackdrop)
#endif
        .environment(\.coverPagePalette, palette)
        .environment(\.colorScheme, palette.colorScheme)
        .alert("移除云端歌单", isPresented: $isDeletePresented) {
            Button("取消", role: .cancel) {}
            Button("移除", role: .destructive) {
                model.removeRemotePlaylist(resolvedSummary)
            }
        } message: {
            Text("将从 Opus 中移除「\(resolvedSummary.name)」，不会删除原平台歌单。")
        }
        .task(id: coverURL) {
            guard !coverURL.isEmpty else {
                extractedBackdrop = nil
                return
            }
            if let cached = ArtworkStore.shared.cachedDominantColor(forURL: coverURL) {
                extractedBackdrop = cached
                return
            }
            if let color = await ArtworkStore.shared.dominantColor(forURL: coverURL), !Task.isCancelled {
                withAnimation(.easeOut(duration: 0.28)) {
                    extractedBackdrop = color
                }
            }
        }
        .onAppear {
            model.loadRemotePlaylistIfNeeded(summary)
        }
    }

    private func headerText(
        _ item: RemotePlaylistSummary,
        trackCount: Int,
        totalDuration: Int,
        centered: Bool,
        palette: CoverPagePalette
    ) -> some View {
        VStack(alignment: centered ? .center : .leading, spacing: 6) {
            Text("播放列表")
                .font(.system(size: 12, weight: .bold))
                .foregroundStyle(palette.secondaryText)
            Text(item.name)
                .font(.system(size: isCompact ? 26 : 32, weight: .bold))
                .foregroundStyle(palette.primaryText)
                .multilineTextAlignment(centered ? .center : .leading)
                .lineLimit(2)
            if !item.creator.isEmpty {
                Text(item.creator)
                    .font(.aura(14, .medium))
                    .foregroundStyle(palette.secondaryText)
            }
            if !item.description.isEmpty {
                Text(item.description)
                    .font(.aura(12.5))
                    .foregroundStyle(palette.secondaryText)
                    .multilineTextAlignment(centered ? .center : .leading)
                    .lineLimit(2)
            }
            Text(totalDuration > 0 ? "\(trackCount) 首歌曲 · \(Fmt.totalDuration(totalDuration))" : "\(trackCount) 首歌曲")
                .font(.aura(12, .medium))
                .foregroundStyle(palette.secondaryText)
                .padding(.top, 2)
        }
    }
}
