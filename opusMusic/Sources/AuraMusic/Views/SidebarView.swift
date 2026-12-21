import SwiftUI

struct SidebarView: View {
    @Environment(AppModel.self) private var model
    @AuraState private var isNewPlaylistPrompt = false
    @AuraState private var newPlaylistName = ""
    @AuraState private var pendingDelete: Playlist?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            brandHeader
            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 3) {
                    navRow(.home, title: "现在就听", symbol: "house.fill")
                    navRow(.search, title: "搜索", symbol: "magnifyingglass")
                    navRow(.favorites, title: "我的收藏", symbol: "heart.fill")
                    navRow(.recent, title: "最近播放", symbol: "clock.fill")

                    Rectangle()
                        .fill(Color.auraSeparator)
                        .frame(height: 1)
                        .padding(.vertical, 10)

                    HStack(spacing: 4) {
                        Text("歌单")
                            .font(.aura(11.5, .semibold))
                            .foregroundStyle(Color.auraSecondary)
                        Spacer()
                        Button {
                            model.isImportPresented = true
                        } label: {
                            Label("导入", systemImage: "square.and.arrow.down")
                        }
                        .buttonStyle(SidebarImportButtonStyle())
                        .help("导入歌单 (⌘I)")
                        Button {
                            newPlaylistName = ""
                            isNewPlaylistPrompt = true
                        } label: {
                            Image(systemName: "plus")
                        }
                        .buttonStyle(HoverCircleButtonStyle(size: 24))
                        .help("新建歌单")
                    }
                    .padding(.horizontal, 8)

                    if model.library.playlists.isEmpty {
                        Text("还没有歌单，点击 + 新建或导入一个吧")
                            .font(.aura(12))
                            .foregroundStyle(Color.auraTertiary)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 8)
                            .fixedSize(horizontal: false, vertical: true)
                    } else {
                        ForEach(model.library.playlists) { playlist in
                            playlistRow(playlist)
                        }
                    }
                }
                .padding(.horizontal, 6)
                .padding(.top, 4)
                .padding(.bottom, 12)
            }
            footer
        }
        .padding(.horizontal, 12)
        .padding(.top, 8)
        .padding(.bottom, 12)
        .frame(width: 238, alignment: .topLeading)
        .frame(maxHeight: .infinity, alignment: .topLeading)
        .auraGlass(cornerRadius: 26, tint: Color.black.opacity(0.16))
        .overlay(
            RoundedRectangle(cornerRadius: 26, style: .continuous)
                .strokeBorder(Color.white.opacity(0.08), lineWidth: 0.8)
                .allowsHitTesting(false)
        )
        .alert("新建歌单", isPresented: $isNewPlaylistPrompt) {
            TextField("歌单名称", text: $newPlaylistName)
            Button("取消", role: .cancel) {}
            Button("创建") {
                model.createPlaylist(named: newPlaylistName)
            }
        } message: {
            Text("给你的新歌单起个名字")
        }
        .alert("删除歌单", isPresented: deleteAlertBinding) {
            Button("取消", role: .cancel) { pendingDelete = nil }
            Button("删除", role: .destructive) {
                if let target = pendingDelete {
                    model.deletePlaylist(id: target.id)
                }
                pendingDelete = nil
            }
        } message: {
            Text("确定删除「\(pendingDelete?.name ?? "")」吗？此操作无法撤销。")
        }
    }

    private var deleteAlertBinding: Binding<Bool> {
        Binding(
            get: { pendingDelete != nil },
            set: { if !$0 { pendingDelete = nil } }
        )
    }

    private var brandHeader: some View {
        HStack(spacing: 10) {
            OpusLogo(size: 30)
                .shadow(color: Color(red: 0.42, green: 0.24, blue: 0.92).opacity(0.45), radius: 10, y: 4)
            Text("opus")
                .font(.aura(17, .heavy))
                .foregroundStyle(Color.auraText)
            Spacer(minLength: 0)
        }
        .padding(.top, 32)
        .padding(.bottom, 14)
        .padding(.horizontal, 8)
    }

    private func navRow(_ destination: AppModel.Destination, title: String, symbol: String) -> some View {
        let selected = model.destination == destination
        return SidebarNavRow(selected: selected) {
            withAnimation(.easeInOut(duration: 0.18)) {
                model.destination = destination
            }
        } content: {
            HStack(spacing: 10) {
                Image(systemName: symbol)
                    .font(.system(size: 13, weight: .semibold))
                    .frame(width: 20)
                    .foregroundStyle(selected ? Color.auraAccentSoft : Color.auraText.opacity(0.78))
                Text(title)
                    .font(.aura(13.5, selected ? .semibold : .medium))
                    .foregroundStyle(selected ? Color.auraText : Color.auraText.opacity(0.74))
                Spacer(minLength: 0)
            }
        }
    }

    private func playlistRow(_ playlist: Playlist) -> some View {
        let selected = model.destination == .playlist(playlist.id)
        return SidebarNavRow(selected: selected) {
            withAnimation(.easeInOut(duration: 0.18)) {
                model.destination = .playlist(playlist.id)
            }
        } content: {
            HStack(spacing: 10) {
                PlaylistArtwork(playlist: playlist, size: 26, cornerRadius: 6)
                    .shadow(color: .clear, radius: 0)
                VStack(alignment: .leading, spacing: 0) {
                    Text(playlist.name)
                        .font(.aura(13, selected ? .semibold : .medium))
                        .foregroundStyle(Color.auraText.opacity(selected ? 1 : 0.8))
                        .lineLimit(1)
                }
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
                Label("播放", systemImage: "play.fill")
            }
            Button {
                model.playPlaylist(playlist, shuffled: true)
            } label: {
                Label("随机播放", systemImage: "shuffle")
            }
            Divider()
            Button(role: .destructive) {
                pendingDelete = playlist
            } label: {
                Label("删除歌单", systemImage: "trash")
            }
        }
    }

    private var footer: some View {
        VStack(spacing: 8) {
            Rectangle()
                .fill(Color.auraSeparator)
                .frame(height: 1)

            Button {
                withAnimation(.easeInOut(duration: 0.18)) {
                    model.destination = .settings
                }
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "gearshape.fill")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(model.destination == .settings ? Color.auraAccentSoft : Color.auraSecondary)
                    Text("设置")
                        .font(.aura(12.5, .medium))
                        .foregroundStyle(model.destination == .settings ? Color.auraText : Color.auraSecondary)
                    Spacer(minLength: 0)
                    Text("⌘,")
                        .font(.system(size: 11, weight: .medium, design: .rounded))
                        .foregroundStyle(Color.auraTertiary)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .fill(Color.white.opacity(model.destination == .settings ? 0.09 : 0))
                )
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("打开设置 (⌘,)")
        }
    }
}

/// Compact capsule button for the playlist-section "导入" entry.
private struct SidebarImportButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        SidebarImportButtonBody(configuration: configuration)
    }

    private struct SidebarImportButtonBody: View {
        let configuration: ButtonStyleConfiguration
        @AuraState private var hovering = false

        var body: some View {
            configuration.label
                .labelStyle(.titleAndIcon)
                .font(.aura(11, .semibold))
                .foregroundStyle(Color.auraText.opacity(hovering ? 1 : 0.86))
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(
                    Capsule(style: .continuous)
                        .fill(Color.white.opacity(configuration.isPressed ? 0.16 : (hovering ? 0.12 : 0.07)))
                )
                .overlay(
                    Capsule(style: .continuous)
                        .strokeBorder(Color.white.opacity(0.08), lineWidth: 0.6)
                )
                .scaleEffect(configuration.isPressed ? 0.95 : 1)
                .contentShape(Capsule())
                .onHover { hovering = $0 }
                .animation(.easeOut(duration: 0.14), value: hovering)
                .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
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
                .padding(.vertical, 8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(selected ? Color.white.opacity(0.11) : Color.white.opacity(hovering ? 0.055 : 0))
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .animation(.easeOut(duration: 0.14), value: hovering)
    }
}
