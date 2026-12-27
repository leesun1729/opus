import SwiftUI

struct SidebarView: View {
    @Environment(AppModel.self) private var model
    @Environment(AppSettings.self) private var settings
    @AuraState private var isLibraryExpanded = true
    @AuraState private var isPlaylistsExpanded = true
    @AuraState private var isNewPlaylistPrompt = false
    @AuraState private var newPlaylistName = ""
    @AuraState private var pendingDelete: Playlist?
    @AuraState private var pendingRemoteDelete: RemotePlaylistSummary?
    @AuraState private var isOrderSheetPresented = false

    private var syncedCloudPlaylists: [RemotePlaylistSummary] {
        model.orderedSyncedCloudPlaylists
    }

    var body: some View {
        ScrollView(showsIndicators: false) {
            VStack(alignment: .leading, spacing: 2) {
                // Primary Navigation
                navRow(.home, title: settings.t("主页", "Home"), symbol: "house.fill", tint: .auraAccentSoft)
                navRow(.search, title: settings.t("搜索", "Search"), symbol: "magnifyingglass", tint: .auraAccentSoft)

                // Collapsible "资料库" / "Library" Section
                sectionToggle(settings.t("资料库", "Library"), expanded: $isLibraryExpanded)
                    .padding(.top, 14)

                if isLibraryExpanded {
                    navRow(.recentlyAdded, title: settings.t("最近添加", "Recently Added"), symbol: "clock", tint: .auraAccentSoft)
                    navRow(.artists, title: settings.t("艺人", "Artists"), symbol: "music.mic", tint: .auraAccentSoft)
                    navRow(.albums, title: settings.t("专辑", "Albums"), symbol: "square.stack", tint: .auraAccentSoft)
                    navRow(.songs, title: settings.t("歌曲", "Songs"), symbol: "music.note", tint: .auraAccentSoft)
                    navRow(.favorites, title: settings.t("喜爱歌曲", "Favorites"), symbol: "star.fill", tint: .auraAccentSoft)
                    navRow(.recent, title: settings.t("最近播放", "Recently Played"), symbol: "clock.arrow.circlepath", tint: .auraAccentSoft)
                }

                // Collapsible "播放列表" / "Playlists" Section (import lives exclusively in Recently Added)
                HStack(spacing: 4) {
                    Button {
                        withAnimation(.easeInOut(duration: 0.18)) {
                            isPlaylistsExpanded.toggle()
                        }
                    } label: {
                        HStack(spacing: 5) {
                            Text(settings.t("播放列表", "Playlists"))
                                .font(.aura(12, .semibold))
                                .foregroundStyle(Color.auraSecondary)
                            Image(systemName: "chevron.down")
                                .font(.system(size: 9.5, weight: .bold))
                                .foregroundStyle(Color.auraTertiary)
                                .rotationEffect(.degrees(isPlaylistsExpanded ? 0 : -90))
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)

                    Spacer()

                    Button {
                        newPlaylistName = ""
                        isNewPlaylistPrompt = true
                    } label: {
                        Image(systemName: "plus")
                    }
                    .buttonStyle(HoverCircleButtonStyle(size: 24))
                    .help(settings.t("新建歌单", "New Playlist"))
                }
                .padding(.horizontal, 10)
                .padding(.top, 16)
                .padding(.bottom, 4)

                if isPlaylistsExpanded {
                    navRow(.allPlaylists, title: settings.t("所有播放列表", "All Playlists"), symbol: "square.grid.2x2", tint: .auraAccentSoft)

                    ForEach(model.library.playlists) { playlist in
                        playlistRow(playlist)
                    }

                    if !syncedCloudPlaylists.isEmpty {
                        HStack(spacing: 6) {
                            Text(settings.t("云端同步", "Cloud Synced"))
                                .font(.aura(11, .semibold))
                                .foregroundStyle(Color.auraTertiary)
                            Spacer()
                            if syncedCloudPlaylists.count > 1 {
                                Button {
                                    isOrderSheetPresented = true
                                } label: {
                                    Image(systemName: "arrow.up.arrow.down")
                                        .font(.system(size: 10.5, weight: .semibold))
                                }
                                .buttonStyle(HoverCircleButtonStyle(size: 22))
                                .help(settings.t("自定义排序", "Reorder Playlists"))
                            }
                        }
                        .padding(.horizontal, 10)
                        .padding(.top, 8)
                        .padding(.bottom, 2)

                        ForEach(syncedCloudPlaylists) { summary in
                            RemoteSidebarPlaylistRow(
                                summary: summary,
                                isOrderSheetPresented: $isOrderSheetPresented,
                                pendingRemoteDelete: $pendingRemoteDelete
                            )
                        }
                    }

                    if model.library.playlists.isEmpty && syncedCloudPlaylists.isEmpty {
                        Text(settings.t("点击 + 新建歌单，或前往主页头像登录同步云端歌单", "Tap + to create a playlist, or sign in from Home to sync cloud playlists"))
                            .font(.aura(11.5))
                            .foregroundStyle(Color.auraTertiary)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            .padding(.horizontal, 6)
#if os(macOS)
            .padding(.top, 36)
#else
            .padding(.top, 12)
#endif
            .padding(.bottom, 16)
        }
        .padding(.horizontal, 10)
        .padding(.top, 8)
        .padding(.bottom, 10)
        .frame(width: 242, alignment: .topLeading)
        .frame(maxHeight: .infinity, alignment: .topLeading)
        .auraGlass(cornerRadius: 24)
        .overlay(
            RoundedRectangle(cornerRadius: 24, style: .continuous)
                .strokeBorder(Color.auraStroke, lineWidth: 0.65)
                .allowsHitTesting(false)
        )
        .alert(settings.t("新建歌单", "New Playlist"), isPresented: $isNewPlaylistPrompt) {
            TextField(settings.t("歌单名称", "Playlist Name"), text: $newPlaylistName)
            Button(settings.t("取消", "Cancel"), role: .cancel) {}
            Button(settings.t("创建", "Create")) {
                model.createPlaylist(named: newPlaylistName)
            }
        } message: {
            Text(settings.t("给你的新歌单起个名字", "Enter a name for your new playlist"))
        }
        .alert(settings.t("删除歌单", "Delete Playlist"), isPresented: deleteAlertBinding) {
            Button(settings.t("取消", "Cancel"), role: .cancel) { pendingDelete = nil }
            Button(settings.t("删除", "Delete"), role: .destructive) {
                if let target = pendingDelete {
                    model.deletePlaylist(id: target.id)
                }
                pendingDelete = nil
            }
        } message: {
            Text(settings.t(
                "确定删除「\(pendingDelete?.name ?? "")」吗？此操作无法撤销。",
                "Delete \"\(pendingDelete?.name ?? "")\"? This cannot be undone."
            ))
        }
        .alert(settings.t("移除云端歌单", "Remove Cloud Playlist"), isPresented: remoteDeleteAlertBinding) {
            Button(settings.t("取消", "Cancel"), role: .cancel) { pendingRemoteDelete = nil }
            Button(settings.t("移除", "Remove"), role: .destructive) {
                if let target = pendingRemoteDelete {
                    model.removeRemotePlaylist(target)
                }
                pendingRemoteDelete = nil
            }
        } message: {
            Text(settings.t(
                "将从 Opus 中移除「\(pendingRemoteDelete?.name ?? "")」，不会删除原平台歌单。",
                "Remove \"\(pendingRemoteDelete?.name ?? "")\" from Opus? Your original platform playlist will not be deleted."
            ))
        }
        .sheet(isPresented: $isOrderSheetPresented) {
            SyncedPlaylistOrderSheet()
                .environment(model)
                .environment(settings)
        }
    }

    private var deleteAlertBinding: Binding<Bool> {
        Binding(
            get: { pendingDelete != nil },
            set: { if !$0 { pendingDelete = nil } }
        )
    }

    private var remoteDeleteAlertBinding: Binding<Bool> {
        Binding(
            get: { pendingRemoteDelete != nil },
            set: { if !$0 { pendingRemoteDelete = nil } }
        )
    }

    private func sectionToggle(_ title: String, expanded: Binding<Bool>) -> some View {
        Button {
            withAnimation(.easeInOut(duration: 0.18)) {
                expanded.wrappedValue.toggle()
            }
        } label: {
            HStack(spacing: 5) {
                Text(title)
                    .font(.aura(12, .semibold))
                    .foregroundStyle(Color.auraSecondary)
                Spacer()
                Image(systemName: "chevron.down")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(Color.auraTertiary)
                    .rotationEffect(.degrees(expanded.wrappedValue ? 0 : -90))
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func navRow(_ destination: AppModel.Destination, title: String, symbol: String, tint: Color) -> some View {
        let selected = model.destination == destination
        return SidebarNavRow(selected: selected) {
            model.navigate(to: destination, recordHistory: false)
        } content: {
            HStack(spacing: 10) {
                Image(systemName: symbol)
                    .font(.system(size: 13.5, weight: .semibold))
                    .frame(width: 20)
                    .foregroundStyle(selected ? tint : tint.opacity(0.86))
                Text(title)
                    .font(.aura(13.5, selected ? .semibold : .medium))
                    .foregroundStyle(selected ? Color.auraText : Color.auraText.opacity(0.82))
                Spacer(minLength: 0)
            }
        }
    }

    private func playlistRow(_ playlist: Playlist) -> some View {
        let selected = model.destination == .playlist(playlist.id)
        return SidebarNavRow(selected: selected) {
            model.navigate(to: .playlist(playlist.id), recordHistory: false)
        } content: {
            HStack(spacing: 9) {
                PlaylistArtwork(playlist: playlist, size: 24, cornerRadius: 5)
                    .shadow(color: .clear, radius: 0)
                Text(playlist.name)
                    .font(.aura(13, selected ? .semibold : .medium))
                    .foregroundStyle(Color.auraText.opacity(selected ? 1 : 0.84))
                    .lineLimit(1)
                Spacer(minLength: 0)
                Text("\(playlist.tracks.count)")
                    .font(.aura(11).monospacedDigit())
                    .foregroundStyle(Color.auraTertiary)
            }
        }
        .contextMenu {
            Button {
                model.playPlaylist(playlist)
            } label: {
                Label(settings.t("播放", "Play"), systemImage: "play.fill")
            }
            Button {
                model.playPlaylist(playlist, shuffled: true)
            } label: {
                Label(settings.t("随机播放", "Shuffle"), systemImage: "shuffle")
            }
            Divider()
            Button(role: .destructive) {
                pendingDelete = playlist
            } label: {
                Label(settings.t("删除歌单", "Delete Playlist"), systemImage: "trash")
            }
        }
    }

}

private struct RemoteSidebarPlaylistRow: View {
    @Environment(AppModel.self) private var model
    @Environment(AppSettings.self) private var settings
    let summary: RemotePlaylistSummary
    @Binding var isOrderSheetPresented: Bool
    @Binding var pendingRemoteDelete: RemotePlaylistSummary?
    @AuraState private var isDropTargeted = false

    private var selected: Bool {
        if case .remotePlaylist(let current) = model.destination {
            return current.routeKey == summary.routeKey
        }
        return false
    }

    var body: some View {
        let canReorder = model.orderedSyncedCloudPlaylists.count > 1
        SidebarNavRow(selected: selected) {
            model.navigate(to: .remotePlaylist(summary), recordHistory: false)
        } content: {
            HStack(spacing: 9) {
                RemoteCoverView(
                    url: summary.normalizedCoverUrl,
                    seed: summary.name,
                    size: 24,
                    cornerRadius: 5,
                    placeholderSymbol: summary.isFavorites ? "star.fill" : "music.note.list"
                )
                Text(summary.name)
                    .font(.aura(13, selected ? .semibold : .medium))
                    .foregroundStyle(Color.auraText.opacity(selected ? 1 : 0.84))
                    .lineLimit(1)
                Spacer(minLength: 0)
            }
        }
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(Color.auraAccentSoft, lineWidth: isDropTargeted ? 1.5 : 0)
                .allowsHitTesting(false)
        )
        .draggable(summary.routeKey)
        .dropDestination(for: String.self) { items, _ in
            guard let draggedKey = items.first, draggedKey != summary.routeKey else { return false }
            return withAnimation(.spring(response: 0.28, dampingFraction: 0.84)) {
                model.moveSyncedCloudPlaylist(fromKey: draggedKey, toKey: summary.routeKey)
            }
        } isTargeted: { targeted in
            isDropTargeted = targeted
        }
        .contextMenu {
            Button {
                model.navigate(to: .remotePlaylist(summary), recordHistory: false)
            } label: {
                Label(settings.t("打开歌单", "Open Playlist"), systemImage: "music.note.list")
            }
            if canReorder {
                Divider()
                if model.canMoveSyncedCloudPlaylist(summary, offset: -1) {
                    Button {
                        withAnimation(.spring(response: 0.28, dampingFraction: 0.84)) {
                            model.pinSyncedCloudPlaylistToTop(summary)
                        }
                    } label: {
                        Label(settings.t("置顶", "Move to Top"), systemImage: "arrow.up.to.line")
                    }
                    Button {
                        withAnimation(.spring(response: 0.28, dampingFraction: 0.84)) {
                            model.moveSyncedCloudPlaylist(summary, offset: -1)
                        }
                    } label: {
                        Label(settings.t("上移", "Move Up"), systemImage: "arrow.up")
                    }
                }
                if model.canMoveSyncedCloudPlaylist(summary, offset: 1) {
                    Button {
                        withAnimation(.spring(response: 0.28, dampingFraction: 0.84)) {
                            model.moveSyncedCloudPlaylist(summary, offset: 1)
                        }
                    } label: {
                        Label(settings.t("下移", "Move Down"), systemImage: "arrow.down")
                    }
                }
                Button {
                    isOrderSheetPresented = true
                } label: {
                    Label(settings.t("自定义排序…", "Reorder…"), systemImage: "arrow.up.arrow.down")
                }
                if model.hasCustomSyncedCloudPlaylistOrder {
                    Button {
                        withAnimation(.easeInOut(duration: 0.22)) {
                            model.resetSyncedCloudPlaylistOrder()
                        }
                    } label: {
                        Label(settings.t("恢复默认排序", "Reset Order"), systemImage: "arrow.uturn.backward")
                    }
                }
            }
            Divider()
            Button(role: .destructive) {
                pendingRemoteDelete = summary
            } label: {
                Label(settings.t("移除歌单", "Remove Playlist"), systemImage: "trash")
            }
        }
    }
}

private struct SidebarNavRow<Content: View>: View {
    let selected: Bool
    let action: () -> Void
    @ViewBuilder let content: () -> Content
    @AuraState private var hovering = false

    var body: some View {
        Button(action: action) {
            content()
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(selected ? Color.auraSelection : Color.primary.opacity(hovering ? 0.045 : 0))
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .animation(.easeOut(duration: 0.14), value: hovering)
    }
}
