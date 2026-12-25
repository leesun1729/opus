import SwiftUI

struct HomeView: View {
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

    private var greeting: String {
        let hour = Calendar.current.component(.hour, from: Date())
        switch hour {
        case 5..<12: return "早上好"
        case 12..<18: return "下午好"
        case 18..<23: return "晚上好"
        default: return "夜深了"
        }
    }

    var body: some View {
        ScrollView(showsIndicators: false) {
            VStack(alignment: .leading, spacing: 30) {
                header
                if model.isBootstrapping {
                    loadingState
                } else if model.library.playlists.isEmpty {
                    EmptyStateView(
                        icon: "music.note.list",
                        title: "还没有歌单",
                        message: "导入你喜欢的歌单，或在搜索页找到歌曲后添加到歌单。",
                        actionTitle: "导入歌单",
                        action: { model.isImportPresented = true }
                    )
                } else {
                    if let featured = model.library.playlists.first {
                        FeaturedHero(playlist: featured)
                    }
                    if !model.recent.isEmpty {
                        recentSection
                    }
                    playlistsSection
                    footerNote
                }
            }
            .padding(.horizontal, isCompact ? 18 : 34)
            .padding(.top, isCompact ? 16 : 26)
            .padding(.bottom, isCompact ? 172 : 130)
        }
    }

    private var header: some View {
        HStack(alignment: .center) {
            VStack(alignment: .leading, spacing: 4) {
                Text("现在就听")
                    .font(.aura(34, .bold))
                    .foregroundStyle(Color.auraText)
                Text("\(greeting)，今天想听点什么？")
                    .font(.aura(14))
                    .foregroundStyle(Color.auraSecondary)
            }
            Spacer()
            Button {
                model.isImportPresented = true
            } label: {
                Label("导入歌单", systemImage: "plus")
            }
            .buttonStyle(AccentPillButtonStyle(prominent: false))
        }
        .padding(.top, 12)
    }

    private var loadingState: some View {
        VStack(alignment: .leading, spacing: 18) {
            RoundedRectangle(cornerRadius: 28, style: .continuous)
                .fill(Color.primary.opacity(0.06))
                .frame(height: 264)
                .overlay {
                    VStack(spacing: 12) {
                        ProgressView()
                            .controlSize(.small)
                            .tint(Color.auraAccentSoft)
                        Text("正在为你准备今日歌单…")
                            .font(.aura(13, .medium))
                            .foregroundStyle(Color.auraSecondary)
                    }
                }
        }
    }

    private var recentSection: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .firstTextBaseline) {
                Text("最近播放")
                    .font(.aura(20, .bold))
                    .foregroundStyle(Color.auraText)
                Spacer()
            }
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 20) {
                    ForEach(model.recent) { track in
                        TrackCard(track: track, context: model.recent)
                    }
                }
                .padding(.vertical, 4)
                .padding(.horizontal, 2)
            }
            .padding(.horizontal, -2)
        }
    }

    private var playlistsSection: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .firstTextBaseline) {
                Text("你的歌单")
                    .font(.aura(20, .bold))
                    .foregroundStyle(Color.auraText)
                Text("\(model.library.playlists.count)")
                    .font(.aura(13, .semibold).monospacedDigit())
                    .foregroundStyle(Color.auraTertiary)
                Spacer()
                Button {
                    model.isImportPresented = true
                } label: {
                    Label("导入", systemImage: "square.and.arrow.down")
                }
                .buttonStyle(AccentPillButtonStyle(prominent: false))
            }
            let columns = isCompact
                ? [GridItem(.flexible(), spacing: 14, alignment: .top), GridItem(.flexible(), spacing: 14, alignment: .top)]
                : [GridItem(.adaptive(minimum: 172, maximum: 200), spacing: 22, alignment: .top)]
            LazyVGrid(columns: columns, alignment: .leading, spacing: 26) {
                ForEach(model.library.playlists) { playlist in
                    PlaylistCard(playlist: playlist)
                }
            }
        }
    }

    private var footerNote: some View {
        HStack(spacing: 8) {
            Image(systemName: "info.circle")
                .font(.system(size: 11))
            Text("音源来自 Bilibili 与 LX 音乐源公开内容，仅供个人学习与欣赏使用")
                .font(.aura(11.5))
        }
        .foregroundStyle(Color.auraTertiary)
        .padding(.top, 6)
    }
}
