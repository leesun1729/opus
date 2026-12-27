import SwiftUI

struct HomeView: View {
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

    private var horizontalPadding: CGFloat { isCompact ? 18 : 32 }

    private var dailyPreviewTracks: [Track] {
        if !model.discovery.dailySongs.isEmpty { return model.discovery.dailySongs }
        if !model.discovery.recommendedSongs.isEmpty { return model.discovery.recommendedSongs }
        return model.library.playlists.first?.tracks ?? []
    }

    private var radarPreviewTracks: [Track] {
        if !model.discovery.radarSongs.isEmpty { return model.discovery.radarSongs }
        return Array(dailyPreviewTracks.reversed())
    }

    private var recommendedShelfTracks: [Track] {
        if !model.discovery.recommendedSongs.isEmpty { return model.discovery.recommendedSongs }
        if !model.discovery.dailySongs.isEmpty { return model.discovery.dailySongs }
        return model.allLibraryTracks
    }

    @AuraState private var isOrderSheetPresented = false

    private var syncedCloudPlaylists: [RemotePlaylistSummary] {
        model.orderedSyncedCloudPlaylists
    }

    var body: some View {
        ScrollView(showsIndicators: false) {
            LazyVStack(alignment: .leading, spacing: 28) {
#if os(macOS)
                header
#endif
                if model.isBootstrapping && model.library.playlists.isEmpty && model.discovery.recommendedSongs.isEmpty {
                    loadingSkeleton
                } else {
                    heroCarouselSection
                    if !recommendedShelfTracks.isEmpty {
                        recommendedSongsShelf
                    }
                    if !model.discovery.recommendedPlaylists.isEmpty {
                        recommendedPlaylistsSection
                    }
                    if !syncedCloudPlaylists.isEmpty {
                        cloudAccountPlaylistsSection
                    }
                    if !model.recent.isEmpty {
                        recentSection
                    }
                    if !model.library.playlists.isEmpty {
                        localPlaylistsSection
                    }
                    footerNote
                }
            }
#if os(iOS)
            .padding(.top, 8)
            .padding(.bottom, 28)
#else
            .padding(.top, isCompact ? 14 : 34)
            .padding(.bottom, isCompact ? 176 : 124)
#endif
        }
#if os(iOS)
        .background(AmbientBackground())
        .navigationTitle(settings.t("主页", "Home"))
        .navigationBarTitleDisplayMode(.large)
        .refreshable {
            await model.refreshDiscoveryAsync(showFeedback: false)
        }
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                if model.isLoadingDiscovery {
                    ProgressView()
                        .controlSize(.small)
                        .tint(Color.auraAccentSoft)
                } else {
                    Button {
                        model.refreshDiscovery(showFeedback: true)
                    } label: {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 14, weight: .semibold))
                    }
                }
                Button {
                    model.isSettingsSheetPresented = true
                } label: {
                    AccountAvatarView(profile: model.accounts.primaryProfile, size: 32)
                }
                .buttonStyle(.plain)
            }
        }
#endif
        .sheet(isPresented: $isOrderSheetPresented) {
            SyncedPlaylistOrderSheet()
                .environment(model)
                .environment(settings)
        }
    }

    // MARK: - Top Header (Unified Account + Settings Avatar Trigger)

    private var header: some View {
        HStack(alignment: .center, spacing: 12) {
            Text(settings.t("主页", "Home"))
                .font(.system(size: isCompact ? 32 : 34, weight: .bold))
                .foregroundStyle(Color.auraText)
            Spacer()
            if model.isLoadingDiscovery {
                ProgressView()
                    .controlSize(.small)
                    .tint(Color.auraAccentSoft)
            } else {
                Button {
                    model.refreshDiscovery(showFeedback: true)
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 13.5, weight: .semibold))
                }
                .buttonStyle(HoverCircleButtonStyle(size: 32))
                .help(settings.t("刷新推荐与云端歌单", "Refresh Recommendations & Cloud Playlists"))
            }
            // Merged Account Login + Settings entry (only on Home).
            Button {
                model.navigate(to: .settings)
            } label: {
                AccountAvatarView(profile: model.accounts.primaryProfile, size: 36)
            }
            .buttonStyle(.plain)
            .help(settings.t("账号与设置", "Account & Settings"))
        }
        .padding(.horizontal, horizontalPadding)
        .padding(.top, 4)
    }

    // MARK: - Editorial Portrait Hero Carousel

    private var heroCarouselSection: some View {
        let cardW: CGFloat = isCompact ? 236 : 226
        let cardH: CGFloat = isCompact ? 306 : 296
        let dailyArtists = artistSummaryText(from: dailyPreviewTracks)
        let radarArtists = artistSummaryText(from: radarPreviewTracks)
        let spotlightArtist = model.derivedArtists.first
        let featuredTrack = model.favorites.first ?? recommendedShelfTracks.first

        return ScrollView(.horizontal, showsIndicators: false) {
            LazyHStack(spacing: 16) {
                // 1. 每日推荐 / Daily Mix
                EditorialHeroCard(
                    eyebrow: model.accounts.loggedInCount > 0 ? settings.t("为你定制", "Made for You") : settings.t("精选推荐", "Top Picks"),
                    title: "",
                    subtitle: dailyArtists.isEmpty ? settings.t("根据你的收听偏好精选每日好歌", "Fresh daily picks tailored to your listening") : dailyArtists,
                    centerHeadline: settings.t("每日推荐", "Daily Mix"),
                    width: cardW,
                    height: cardH
                ) {
                    model.navigate(to: .dailyMix)
                } background: {
                    DailyMixHeroBackground()
                }

                // 2. 相似歌曲 / Similar Songs
                EditorialHeroCard(
                    eyebrow: settings.t("从你喜欢的歌听起", "Inspired by Favorites"),
                    title: settings.t("相似歌曲", "Similar Songs"),
                    subtitle: featuredTrack.map { settings.t("包含 \($0.title) 及更多精选", "Featuring \($0.title) and more") },
                    width: cardW,
                    height: cardH
                ) {
                    if !recommendedShelfTracks.isEmpty {
                        model.playContext(recommendedShelfTracks, startingAt: 0)
                    } else {
                        model.navigate(to: .dailyMix)
                    }
                } background: {
                    if let featuredTrack {
                        ArtworkView(track: featuredTrack, size: max(cardW, cardH), cornerRadius: 0)
                    } else {
                        RoamingHeroBackground()
                    }
                }

                // 3. 艺人精选 / Artist Spotlight
                if let artist = spotlightArtist {
                    EditorialHeroCard(
                        eyebrow: settings.t("艺人精选", "Artist Spotlight"),
                        title: settings.t("\(artist.name) 与热门曲目", "\(artist.name) Essentials"),
                        subtitle: settings.t("\(artist.tracks.count) 首曲目", "\(artist.tracks.count) tracks"),
                        width: cardW,
                        height: cardH
                    ) {
                        model.navigate(to: .artist(artist.name))
                    } background: {
                        ArtistSpotlightHeroBackground(tracks: Array(artist.tracks.prefix(3)))
                    }
                }

                // 4. 漫游 / Discovery Station
                EditorialHeroCard(
                    eyebrow: settings.t("探索更多音乐", "Explore More"),
                    title: settings.t("漫游", "Discovery"),
                    subtitle: settings.t("随心发现精选好歌", "Endless mix tailored to your taste"),
                    width: cardW,
                    height: cardH
                ) {
                    if !radarPreviewTracks.isEmpty {
                        model.shufflePlay(radarPreviewTracks)
                    } else if !dailyPreviewTracks.isEmpty {
                        model.shufflePlay(dailyPreviewTracks)
                    }
                } background: {
                    RoamingHeroBackground()
                }

                // 5. 私人雷达 / Personal Radar
                EditorialHeroCard(
                    eyebrow: nil,
                    title: settings.t("私人雷达", "Personal Radar"),
                    subtitle: radarArtists.isEmpty ? settings.t("发现你可能喜爱的新歌与宝藏", "Discover new tracks and hidden gems") : radarArtists,
                    width: cardW,
                    height: cardH
                ) {
                    model.navigate(to: .radarMix)
                } background: {
                    RadarHeroBackground()
                }
            }
            .padding(.horizontal, horizontalPadding)
            .padding(.vertical, 6)
            .scrollTargetLayout()
        }
        .scrollTargetBehavior(.viewAligned)
        .padding(.vertical, -6)
    }

    // MARK: - 3-Row Multi-Column Track Shelf

    private var recommendedSongsShelf: some View {
        let tracks = Array(recommendedShelfTracks.prefix(18))
        let columns: [[Track]] = stride(from: 0, to: tracks.count, by: 3).map { idx in
            Array(tracks[idx..<min(idx + 3, tracks.count)])
        }
        let colWidth: CGFloat = isCompact ? 316 : 324

        return VStack(alignment: .leading, spacing: 12) {
            sectionHeading(
                settings.t("根据你喜爱的歌曲推荐", "Recommended for You"),
                trailingActionTitle: settings.t("全部播放", "Play All")
            ) {
                model.playContext(tracks, startingAt: 0)
            }
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 18) {
                    ForEach(Array(columns.enumerated()), id: \.offset) { _, group in
                        VStack(spacing: 0) {
                            ForEach(Array(group.enumerated()), id: \.element.key) { rowIndex, track in
                                CompactShelfTrackRow(track: track, context: tracks)
                                if rowIndex + 1 < group.count {
                                    Rectangle()
                                        .fill(Color.auraSeparator)
                                        .frame(height: 0.6)
                                        .padding(.leading, 68)
                                }
                            }
                        }
                        .frame(width: colWidth, alignment: .topLeading)
                    }
                }
                .padding(.horizontal, horizontalPadding)
                .scrollTargetLayout()
            }
            .scrollTargetBehavior(.viewAligned)
        }
    }

    // MARK: - Recommended Playlists

    private var recommendedPlaylistsSection: some View {
        let items = Array(model.discovery.recommendedPlaylists.prefix(16))
        return VStack(alignment: .leading, spacing: 14) {
            sectionHeading(settings.t("推荐歌单", "Featured Playlists"))
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 18) {
                    ForEach(items) { summary in
                        RemotePlaylistCard(summary: summary, cardSize: isCompact ? 154 : 168)
                    }
                }
                .padding(.horizontal, horizontalPadding)
                .padding(.vertical, 4)
            }
        }
    }

    // MARK: - Synced Cloud Account Playlists

    private var cloudAccountPlaylistsSection: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .firstTextBaseline, spacing: 14) {
                Text(settings.t("账号同步歌单", "Cloud Synced Playlists"))
                    .font(.system(size: 21, weight: .bold))
                    .foregroundStyle(Color.auraText)
                Spacer()
                if syncedCloudPlaylists.count > 1 {
                    Button {
                        isOrderSheetPresented = true
                    } label: {
                        Label(settings.t("排序", "Reorder"), systemImage: "arrow.up.arrow.down")
                            .font(.aura(12.5, .semibold))
                            .foregroundStyle(Color.auraAccentSoft)
                    }
                    .buttonStyle(.plain)
                }
                Button {
                    model.navigate(to: .settings)
                } label: {
                    HStack(spacing: 3) {
                        Text(settings.t("账号与设置", "Account & Settings"))
                            .font(.aura(13, .semibold))
                        Image(systemName: "chevron.right")
                            .font(.system(size: 11, weight: .bold))
                    }
                    .foregroundStyle(Color.auraAccentSoft)
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, horizontalPadding)
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 18) {
                    ForEach(syncedCloudPlaylists) { summary in
                        RemotePlaylistCard(summary: summary, cardSize: isCompact ? 154 : 168)
                    }
                }
                .padding(.horizontal, horizontalPadding)
                .padding(.vertical, 4)
            }
        }
    }

    // MARK: - Recently Played

    private var recentSection: some View {
        VStack(alignment: .leading, spacing: 14) {
            sectionHeading(
                settings.t("最近播放", "Recently Played"),
                trailingActionTitle: settings.t("查看全部", "See All")
            ) {
                model.navigate(to: .recent)
            }
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 18) {
                    ForEach(Array(model.recent.prefix(16))) { track in
                        TrackCard(track: track, context: model.recent, cardSize: isCompact ? 148 : 158)
                    }
                }
                .padding(.horizontal, horizontalPadding)
                .padding(.vertical, 4)
            }
        }
    }

    // MARK: - Local & Imported Playlists

    private var localPlaylistsSection: some View {
        VStack(alignment: .leading, spacing: 14) {
            sectionHeading(
                settings.t("你的资料库歌单", "Your Library Playlists"),
                trailingActionTitle: settings.t("查看全部", "See All")
            ) {
                model.navigate(to: .allPlaylists)
            }
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 18) {
                    ForEach(model.library.playlists) { playlist in
                        PlaylistCard(playlist: playlist, cardSize: isCompact ? 154 : 168)
                    }
                }
                .padding(.horizontal, horizontalPadding)
                .padding(.vertical, 4)
            }
        }
    }

    // MARK: - Helpers

    private func sectionHeading(
        _ title: String,
        trailingActionTitle: String? = nil,
        action: (() -> Void)? = nil
    ) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title)
                .font(.system(size: 21, weight: .bold))
                .foregroundStyle(Color.auraText)
            Spacer()
            if let trailingActionTitle, let action {
                Button(action: action) {
                    HStack(spacing: 3) {
                        Text(trailingActionTitle)
                            .font(.aura(13, .semibold))
                        Image(systemName: "chevron.right")
                            .font(.system(size: 11, weight: .bold))
                    }
                    .foregroundStyle(Color.auraAccentSoft)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, horizontalPadding)
    }

    private func artistSummaryText(from tracks: [Track]) -> String {
        var seen = Set<String>()
        var names: [String] = []
        for track in tracks {
            let primary = track.artist
                .components(separatedBy: CharacterSet(charactersIn: "/、,&"))
                .first?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if !primary.isEmpty, seen.insert(primary.lowercased()).inserted {
                names.append(primary)
                if names.count == 5 { break }
            }
        }
        guard !names.isEmpty else { return "" }
        return settings.isEnglish
            ? names.joined(separator: ", ") + " and more"
            : names.joined(separator: "、") + " 以及更多"
    }

    private var loadingSkeleton: some View {
        VStack(alignment: .leading, spacing: 20) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 16) {
                    ForEach(0..<4, id: \.self) { _ in
                        RoundedRectangle(cornerRadius: 18, style: .continuous)
                            .fill(Color.auraSurface)
                            .frame(width: 226, height: 296)
                    }
                }
                .padding(.horizontal, horizontalPadding)
            }
            HStack(spacing: 10) {
                ProgressView()
                    .controlSize(.small)
                    .tint(Color.auraAccentSoft)
                Text(settings.t("正在同步推荐与曲库…", "Syncing recommendations & library…"))
                    .font(.aura(13, .medium))
                    .foregroundStyle(Color.auraSecondary)
            }
            .padding(.horizontal, horizontalPadding)
        }
    }

    private var footerNote: some View {
        HStack(spacing: 8) {
            Image(systemName: "music.note.house")
                .font(.system(size: 11.5))
            Text(settings.t(
                "点击右上角头像可管理同步账号与偏好设置",
                "Tap the top-right avatar for accounts and preferences."
            ))
            .font(.aura(11.5))
        }
        .foregroundStyle(Color.auraTertiary)
        .padding(.horizontal, horizontalPadding)
        .padding(.top, 4)
    }
}
