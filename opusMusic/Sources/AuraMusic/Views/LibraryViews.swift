import SwiftUI

// MARK: - Shared Back Bar for Pushed Apple Music Detail Views

struct DetailBackHeaderBar: View {
    @Environment(AppModel.self) private var model
    @Environment(AppSettings.self) private var settings
    var title: String = ""

    var body: some View {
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
                    .foregroundStyle(Color.auraAccentSoft)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .frame(minHeight: 36)
                    .contentShape(Capsule())
                    .auraGlassCapsule(interactive: true)
                    .overlay(
                        Capsule(style: .continuous)
                            .strokeBorder(Color.auraStroke, lineWidth: 0.65)
                            .allowsHitTesting(false)
                    )
                }
                .buttonStyle(.plain)
                .contentShape(Capsule())

                if !title.isEmpty {
                    Text(title)
                        .font(.aura(14, .semibold))
                        .foregroundStyle(Color.auraSecondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .padding(.bottom, 6)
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
        model.discovery.neteasePlaylists + model.discovery.kugouPlaylists
    }

    var body: some View {
        let columns = isCompact
            ? [GridItem(.flexible(), spacing: 14, alignment: .top), GridItem(.flexible(), spacing: 14, alignment: .top)]
            : [GridItem(.adaptive(minimum: 162, maximum: 192), spacing: 20, alignment: .top)]

        ScrollView(showsIndicators: false) {
            VStack(alignment: .leading, spacing: 24) {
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
            .padding(.top, isCompact ? 14 : 24)
            .padding(.bottom, isCompact ? 176 : 124)
        }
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
                Text(settings.t("艺人", "Artists"))
                    .font(.system(size: isCompact ? 30 : 34, weight: .bold))
                    .foregroundStyle(Color.auraText)
                    .padding(.top, 8)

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
            .padding(.top, isCompact ? 14 : 24)
            .padding(.bottom, isCompact ? 176 : 124)
        }
    }
}

/// Full-bleed Apple Music–inspired Artist detail page with tinted header banner,
/// prominent circular Play button, Top Songs list, and Albums shelf.
struct ArtistDetailView: View {
    @Environment(AppModel.self) private var model
    let artistName: String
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

    var body: some View {
        let info = artistSummary
        let bannerHeight: CGFloat = isCompact ? 340 : 300
        ScrollView(showsIndicators: false) {
            VStack(alignment: .leading, spacing: 22) {
                // Unified Back button matching Daily Mix, Personal Radar & Playlists (100% consistent color & hitbox)
                DetailBackHeaderBar()
                    .padding(.horizontal, isCompact ? 18 : 32)

                // Full-bleed Apple Music Artist Hero Banner
                ZStack {
                    FillRemoteArtworkView(
                        url: info.coverUrl,
                        seed: info.name,
                        maxPixel: 256
                    )
                    .frame(maxWidth: .infinity)
                    .frame(height: bannerHeight)
                    .blur(radius: isCompact ? 8 : 24)
                    .scaleEffect(isCompact ? 1.04 : 1.12)
                    .clipped()
                    .drawingGroup()

                    LinearGradient(
                        stops: [
                            .init(color: Color.black.opacity(0.22), location: 0.0),
                            .init(color: Color.black.opacity(0.14), location: 0.34),
                            .init(color: Color.black.opacity(0.46), location: 0.68),
                            .init(color: Color.black.opacity(0.82), location: 1.0),
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                    .frame(height: bannerHeight)

                    // Bottom artist identity & Apple Music actions
                    VStack {
                        Spacer(minLength: 0)
                        if isCompact {
                            VStack(spacing: 12) {
                                RemoteCoverView(
                                    url: info.coverUrl,
                                    seed: info.name,
                                    size: 112,
                                    isCircle: true,
                                    shadow: true,
                                    placeholderSymbol: "music.mic"
                                )
                                .overlay(Circle().strokeBorder(Color.white.opacity(0.36), lineWidth: 1.5))

                                VStack(spacing: 4) {
                                    Text(info.name)
                                        .font(.system(size: 30, weight: .heavy))
                                        .foregroundStyle(Color.white)
                                        .lineLimit(1)
                                        .minimumScaleFactor(0.7)
                                    Text("艺人 · \(info.tracks.count) 首歌曲")
                                        .font(.aura(13, .medium))
                                        .foregroundStyle(Color.white.opacity(0.76))
                                }

                                HStack(spacing: 16) {
                                    Button {
                                        if !info.tracks.isEmpty {
                                            model.shufflePlay(info.tracks)
                                        }
                                    } label: {
                                        Image(systemName: "shuffle")
                                            .font(.system(size: 16, weight: .semibold))
                                            .foregroundStyle(Color.white)
                                            .frame(width: 44, height: 44)
                                            .background(Circle().fill(Color.white.opacity(0.22)))
                                    }
                                    .buttonStyle(.plain)
                                    .disabled(info.tracks.isEmpty)

                                    Button {
                                        if !info.tracks.isEmpty {
                                            model.playContext(info.tracks, startingAt: 0)
                                        }
                                    } label: {
                                        Image(systemName: "play.fill")
                                            .font(.system(size: 20, weight: .bold))
                                            .foregroundStyle(Color.white)
                                            .frame(width: 56, height: 56)
                                            .background(Circle().fill(Color.auraAccent))
                                            .shadow(color: Color.auraAccent.opacity(0.45), radius: 14, y: 5)
                                    }
                                    .buttonStyle(.plain)
                                    .disabled(info.tracks.isEmpty)

                                    Button {
                                        model.searchQuery = info.name
                                        model.submitSearch()
                                        model.navigate(to: .search)
                                    } label: {
                                        Image(systemName: "magnifyingglass")
                                            .font(.system(size: 16, weight: .semibold))
                                            .foregroundStyle(Color.white)
                                            .frame(width: 44, height: 44)
                                            .background(Circle().fill(Color.white.opacity(0.22)))
                                    }
                                    .buttonStyle(.plain)
                                    .help("搜索更多歌曲")
                                }
                            }
                            .padding(.horizontal, 20)
                            .padding(.bottom, 22)
                        } else {
                            HStack(alignment: .bottom, spacing: 24) {
                                RemoteCoverView(
                                    url: info.coverUrl,
                                    seed: info.name,
                                    size: 144,
                                    isCircle: true,
                                    shadow: true,
                                    placeholderSymbol: "music.mic"
                                )
                                .overlay(Circle().strokeBorder(Color.white.opacity(0.38), lineWidth: 2))

                                VStack(alignment: .leading, spacing: 10) {
                                    Text("ARTIST")
                                        .font(.system(size: 11, weight: .bold))
                                        .tracking(1.6)
                                        .foregroundStyle(Color.white.opacity(0.74))
                                    Text(info.name)
                                        .font(.system(size: 40, weight: .heavy))
                                        .foregroundStyle(Color.white)
                                        .lineLimit(1)
                                        .minimumScaleFactor(0.65)
                                    Text("\(info.tracks.count) 首歌曲 · \(info.albums.count) 张专辑")
                                        .font(.aura(13.5, .medium))
                                        .foregroundStyle(Color.white.opacity(0.78))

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
                                        .buttonStyle(AccentPillButtonStyle(prominent: false, onDarkSurface: true))
                                        .disabled(info.tracks.isEmpty)

                                        Button {
                                            model.searchQuery = info.name
                                            model.submitSearch()
                                            model.navigate(to: .search)
                                        } label: {
                                            Label("搜索更多", systemImage: "magnifyingglass")
                                        }
                                        .buttonStyle(AccentPillButtonStyle(prominent: false, onDarkSurface: true))
                                    }
                                    .padding(.top, 4)
                                }
                                Spacer(minLength: 0)
                            }
                            .padding(.horizontal, 28)
                            .padding(.bottom, 26)
                        }
                    }
                    .frame(height: bannerHeight)
                }
                .frame(maxWidth: .infinity)
                .frame(height: bannerHeight)
                .clipShape(RoundedRectangle(cornerRadius: isCompact ? 0 : 24, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: isCompact ? 0 : 24, style: .continuous)
                        .strokeBorder(Color.white.opacity(isCompact ? 0 : 0.14), lineWidth: 0.7)
                )
                .shadow(color: Color.black.opacity(isCompact ? 0 : 0.18), radius: 20, y: 10)
                .padding(.horizontal, isCompact ? 0 : 32)

                // Top Songs
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        Text("歌曲排行")
                            .font(.system(size: 21, weight: .bold))
                            .foregroundStyle(Color.auraText)
                        Spacer()
                        Button("搜索更多") {
                            model.searchQuery = info.name
                            model.submitSearch()
                            model.navigate(to: .search)
                        }
                        .font(.aura(13, .semibold))
                        .foregroundStyle(Color.auraAccentSoft)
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
                            ForEach(info.tracks.indices, id: \.self) { index in
                                TrackRow(track: info.tracks[index], context: info.tracks)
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
                            .foregroundStyle(Color.auraText)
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
            .padding(.top, isCompact ? 14 : 42)
            .padding(.bottom, isCompact ? 176 : 124)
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
                Text(settings.t("专辑", "Albums"))
                    .font(.system(size: isCompact ? 30 : 34, weight: .bold))
                    .foregroundStyle(Color.auraText)
                    .padding(.top, 8)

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
            .padding(.top, isCompact ? 14 : 24)
            .padding(.bottom, isCompact ? 176 : 124)
        }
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
                onPlay: { model.playContext(tracks, startingAt: 0) },
                onShuffle: { model.shufflePlay(tracks) }
            ) {
                RemoteCoverView(
                    url: tracks.first?.normalizedCoverUrl ?? "",
                    seed: albumName,
                    size: 184,
                    cornerRadius: 14,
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

                if tracks.isEmpty {
                    EmptyStateView(
                        icon: "music.note",
                        title: filterText.isEmpty ? settings.t("资料库还没有歌曲", "No Songs Yet") : settings.t("没有匹配的歌曲", "No Matching Songs"),
                        message: filterText.isEmpty ? settings.t("搜索、喜爱歌曲或导入歌单即可充实你的歌曲列表。", "Search, favorite songs, or import playlists to build your library.") : settings.t("试试换一个关键词筛选。", "Try a different filter keyword.")
                    )
                } else {
                    LazyVStack(spacing: 2) {
                        ForEach(tracks.indices, id: \.self) { index in
                            TrackRow(track: tracks[index], context: tracks)
                        }
                    }
                }
            }
            .padding(.horizontal, isCompact ? 18 : 32)
            .padding(.top, isCompact ? 14 : 24)
            .padding(.bottom, isCompact ? 176 : 124)
        }
    }
}

struct AllPlaylistsView: View {
    @Environment(AppModel.self) private var model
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
        let columns = isCompact
            ? [GridItem(.flexible(), spacing: 14, alignment: .top), GridItem(.flexible(), spacing: 14, alignment: .top)]
            : [GridItem(.adaptive(minimum: 162, maximum: 192), spacing: 20, alignment: .top)]
        let cloud = model.discovery.neteasePlaylists + model.discovery.kugouPlaylists

        ScrollView(showsIndicators: false) {
            VStack(alignment: .leading, spacing: 26) {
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
                        Text("云端同步歌单")
                            .font(.system(size: 19, weight: .bold))
                            .foregroundStyle(Color.auraText)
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
            .padding(.top, isCompact ? 14 : 24)
            .padding(.bottom, isCompact ? 176 : 124)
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

    private var isCompact: Bool {
#if os(iOS)
        horizontalSizeClass == .compact
#else
        false
#endif
    }

    var body: some View {
        let key = summary.routeKey
        let detail = model.remotePlaylistCache[key]
        let isLoading = model.loadingRemotePlaylistKeys.contains(key)
        let errorMsg = model.remotePlaylistErrors[key]
        let tracks = detail?.tracks ?? []
        let resolvedSummary = detail?.playlist ?? summary
        let total = tracks.reduce(0) { $0 + max(0, $1.durationMs) }

        ScrollView(showsIndicators: false) {
            VStack(alignment: .leading, spacing: 22) {
                DetailBackHeaderBar()

                // Apple Music editorial split header
                Group {
                    if isCompact {
                        VStack(spacing: 14) {
                            RemoteCoverView(
                                url: resolvedSummary.normalizedCoverUrl,
                                seed: resolvedSummary.name,
                                size: 204,
                                cornerRadius: 16,
                                shadow: true
                            )
                            headerText(resolvedSummary, trackCount: tracks.isEmpty ? resolvedSummary.trackCount : tracks.count, totalDuration: total, centered: true)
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
                            headerText(resolvedSummary, trackCount: tracks.isEmpty ? resolvedSummary.trackCount : tracks.count, totalDuration: total, centered: false)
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
                    }
                    .buttonStyle(AccentPillButtonStyle(prominent: true))
                    .disabled(tracks.isEmpty)

                    Button {
                        if !tracks.isEmpty { model.shufflePlay(tracks) }
                    } label: {
                        Label("随机播放", systemImage: "shuffle")
                    }
                    .buttonStyle(AccentPillButtonStyle(prominent: false))
                    .disabled(tracks.isEmpty)

                    if !tracks.isEmpty {
                        Button {
                            model.saveRemotePlaylistToLibrary(resolvedSummary, tracks: tracks)
                        } label: {
                            Label("加入资料库", systemImage: "plus")
                        }
                        .buttonStyle(AccentPillButtonStyle(prominent: false))
                    }

                    Spacer()

                    Button {
                        model.loadRemotePlaylistIfNeeded(summary, force: true)
                    } label: {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 13.5, weight: .semibold))
                    }
                    .buttonStyle(HoverCircleButtonStyle(size: 32))
                    .help("重新加载歌单")
                }

                Rectangle()
                    .fill(Color.auraSeparator)
                    .frame(height: 0.7)

                if isLoading && tracks.isEmpty {
                    HStack(spacing: 12) {
                        ProgressView()
                            .controlSize(.small)
                            .tint(Color.auraAccentSoft)
                        Text("正在加载歌单曲目…")
                            .font(.aura(13.5))
                            .foregroundStyle(Color.auraSecondary)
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
                        ForEach(tracks.indices, id: \.self) { index in
                            TrackRow(track: tracks[index], context: tracks)
                        }
                    }
                    Text("\(tracks.count) 首歌曲 · \(Fmt.totalDuration(total))")
                        .font(.aura(12))
                        .foregroundStyle(Color.auraTertiary)
                        .padding(.top, 8)
                }
            }
            .padding(.horizontal, isCompact ? 18 : 32)
            .padding(.top, isCompact ? 14 : 42)
            .padding(.bottom, isCompact ? 176 : 124)
        }
        .onAppear {
            model.loadRemotePlaylistIfNeeded(summary)
        }
    }

    private func headerText(_ item: RemotePlaylistSummary, trackCount: Int, totalDuration: Int, centered: Bool) -> some View {
        VStack(alignment: centered ? .center : .leading, spacing: 6) {
            Text("播放列表")
                .font(.system(size: 12, weight: .bold))
                .foregroundStyle(Color.auraAccentSoft)
            Text(item.name)
                .font(.system(size: isCompact ? 24 : 32, weight: .bold))
                .foregroundStyle(Color.auraText)
                .multilineTextAlignment(centered ? .center : .leading)
                .lineLimit(2)
            if !item.creator.isEmpty {
                Text(item.creator)
                    .font(.aura(14, .medium))
                    .foregroundStyle(Color.auraSecondary)
            }
            if !item.description.isEmpty {
                Text(item.description)
                    .font(.aura(12.5))
                    .foregroundStyle(Color.auraTertiary)
                    .multilineTextAlignment(centered ? .center : .leading)
                    .lineLimit(2)
            }
            Text(totalDuration > 0 ? "\(trackCount) 首歌曲 · \(Fmt.totalDuration(totalDuration))" : "\(trackCount) 首歌曲")
                .font(.aura(12, .medium))
                .foregroundStyle(Color.auraTertiary)
                .padding(.top, 2)
        }
    }
}
