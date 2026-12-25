import SwiftUI

struct SearchView: View {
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

    private let suggestions = ["周杰伦 晴天", "林俊杰 江南", "陈奕迅 十年", "邓紫棋 光年之外", "五月天 倔强", "孙燕姿 遇见", "王菲 红豆"]

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 17) {
                    if let notice = model.searchNotice, !model.searchResults.isEmpty {
                        noticeBanner(notice)
                    }
                    if model.isSearching {
                        searchingState
                    } else if let error = model.searchError {
                        errorState(error)
                    } else if model.searchResults.isEmpty {
                        discoveryState
                    } else {
                        resultsList
                    }
                }
                .padding(.horizontal, isCompact ? 18 : 34)
                .padding(.vertical, 6)
                .padding(.bottom, isCompact ? 172 : 130)
            }
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 14) {
            if isCompact {
                VStack(alignment: .leading, spacing: 10) {
                    Text("搜索")
                        .font(.aura(30, .bold))
                        .foregroundStyle(Color.auraText)
                    ScrollView(.horizontal, showsIndicators: false) {
                        platformPicker
                    }
                }
            } else {
                HStack(alignment: .center) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("搜索")
                            .font(.aura(34, .bold))
                            .foregroundStyle(Color.auraText)
                        Text("在 Bilibili 与 LX 音乐源中寻找下一首想听的歌")
                            .font(.aura(13.5))
                            .foregroundStyle(Color.auraSecondary)
                    }
                    Spacer()
                    platformPicker
                }
            }
            searchBar
        }
        .padding(.horizontal, isCompact ? 18 : 34)
        .padding(.top, isCompact ? 16 : 34)
        .padding(.bottom, 14)
    }

    private var platformPicker: some View {
        HStack(spacing: 4) {
            ForEach(AppModel.SearchPlatform.allCases) { platform in
                let selected = model.searchPlatform == platform
                Button {
                    model.selectPlatform(platform)
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: platform.symbol)
                            .font(.system(size: 11, weight: .semibold))
                        Text(platform.title)
                            .font(.aura(12.5, selected ? .semibold : .medium))
                    }
                    .foregroundStyle(selected ? Color.white : Color.auraSecondary)
                    .padding(.horizontal, 11)
                    .padding(.vertical, 7)
                    .background {
                        if selected {
                            Capsule(style: .continuous)
                                .fill(LinearGradient.auraAccentGradient)
                        }
                    }
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(4)
        .glassEffect(.regular, in: .capsule)
        .animation(.spring(response: 0.3, dampingFraction: 0.8), value: model.searchPlatform)
    }

    private var searchBar: some View {
        HStack(spacing: 10) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(Color.auraSecondary)
            TextField(model.searchPlatform.placeholder, text: Binding(get: { model.searchQuery }, set: { model.searchQuery = $0 }))
                .textFieldStyle(.plain)
                .font(.aura(15))
                .foregroundStyle(Color.auraText)
                .onSubmit { model.submitSearch() }
            if !model.searchQuery.isEmpty {
                Button {
                    model.clearSearch()
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 15))
                        .foregroundStyle(Color.auraTertiary)
                }
                .buttonStyle(.plain)
                .help("清除")
            }
            Button {
                model.submitSearch()
            } label: {
                Text("搜索")
                    .font(.aura(13, .semibold))
                    .foregroundStyle(Color.white)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8)
                    .background(Capsule(style: .continuous).fill(LinearGradient.auraAccentGradient))
            }
            .buttonStyle(.plain)
            .disabled(model.searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            .opacity(model.searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? 0.45 : 1)
            .keyboardShortcut(.return, modifiers: [])
        }
        .padding(.horizontal, 16)
        .frame(height: 48)
        .glassEffect(.regular, in: .rect(cornerRadius: 16))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(Color.auraStroke, lineWidth: 0.6))
    }

    private func noticeBanner(_ text: String) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "info.circle.fill")
                .foregroundStyle(Color.auraWarningText)
            Text(text)
                .font(.aura(12.5))
                .foregroundStyle(Color.auraText.opacity(0.82))
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color(red: 1.0, green: 0.62, blue: 0.2).opacity(0.10)))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color(red: 1.0, green: 0.62, blue: 0.2).opacity(0.22), lineWidth: 0.6))
    }

    private var searchingState: some View {
        VStack(spacing: 14) {
            ProgressView()
                .controlSize(.regular)
                .tint(Color.auraAccentSoft)
            Text("正在搜索「\(model.submittedQuery)」…")
                .font(.aura(14, .medium))
                .foregroundStyle(Color.auraText)
            if model.searchPlatform != .bilibili {
                Text("正在从\(model.searchPlatform.fullName)曲库检索并匹配最佳版本")
                    .font(.aura(12))
                    .foregroundStyle(Color.auraSecondary)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 110)
    }

    private func errorState(_ message: String) -> some View {
        EmptyStateView(
            icon: "magnifyingglass",
            title: "没有找到相关结果",
            message: message,
            actionTitle: model.submittedQuery.isEmpty ? nil : "重试",
            action: model.submittedQuery.isEmpty ? nil : { model.runSearch(model.submittedQuery) }
        )
    }

    private var discoveryState: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("试试这些")
                .font(.aura(13, .semibold))
                .foregroundStyle(Color.auraSecondary)
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 10) {
                    ForEach(Array(suggestions.prefix(4)), id: \.self) { text in
                        SuggestionChip(text: text) { model.useSuggestion(text) }
                    }
                }
                HStack(spacing: 10) {
                    ForEach(Array(suggestions.dropFirst(4)), id: \.self) { text in
                        SuggestionChip(text: text) { model.useSuggestion(text) }
                    }
                }
            }
            if isCompact {
                VStack(spacing: 12) {
                    SourceInfoCard(
                        symbol: "play.tv.fill",
                        tint: Color.auraBlue,
                        title: "Bilibili",
                        detail: "搜索 MV、现场与 Hi-Res 投稿，自动挑选高质量音轨；支持收藏夹与视频链接导入。"
                    )
                    SourceInfoCard(
                        symbol: "sparkles",
                        tint: Color.auraPurple,
                        title: "LX 音乐源 · 五大平台",
                        detail: "聚合网易云、QQ、酷狗、酷我与咪咕曲库，按标题、歌手与时长大致匹配优质音源；VIP 曲目自动切换试听片段。"
                    )
                }
            } else {
                HStack(spacing: 14) {
                    SourceInfoCard(
                        symbol: "play.tv.fill",
                        tint: Color.auraBlue,
                        title: "Bilibili",
                        detail: "搜索 MV、现场与 Hi-Res 投稿，自动挑选高质量音轨；支持收藏夹与视频链接导入。"
                    )
                    SourceInfoCard(
                        symbol: "sparkles",
                        tint: Color.auraPurple,
                        title: "LX 音乐源 · 五大平台",
                        detail: "聚合网易云、QQ、酷狗、酷我与咪咕曲库，按标题、歌手与时长大致匹配优质音源；VIP 曲目自动切换试听片段。"
                    )
                }
            }
        }
        .padding(.top, 8)
    }

    private var resultsList: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text("「\(model.submittedQuery)」")
                    .font(.aura(16, .bold))
                    .foregroundStyle(Color.auraText)
                Text("\(model.searchResults.count) 首结果")
                    .font(.aura(12.5))
                    .foregroundStyle(Color.auraSecondary)
                Spacer(minLength: 0)
                Text(model.searchPlatform == .bilibili ? "Bilibili 视频音轨" : "\(model.searchPlatform.fullName)曲库")
                    .font(.aura(11.5, .medium))
                    .foregroundStyle(Color.auraSecondary)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4)
                    .background(Capsule(style: .continuous).fill(Color.primary.opacity(0.06)))
            }
            .padding(.bottom, 4)
            LazyVStack(alignment: .leading, spacing: 2) {
                ForEach(Array(model.searchResults.enumerated()), id: \.element.key) { index, track in
                    TrackRow(track: track, context: model.searchResults, number: index + 1, showAlbum: true)
                }
            }
        }
    }
}

private struct SuggestionChip: View {
    let text: String
    let action: () -> Void
    @AuraState private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 10, weight: .semibold))
                Text(text)
                    .font(.aura(12.5, .medium))
            }
            .foregroundStyle(hovering ? Color.auraText : Color.auraText.opacity(0.82))
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .background(Capsule(style: .continuous).fill(Color.primary.opacity(hovering ? 0.09 : 0.05)))
            .overlay(Capsule(style: .continuous).strokeBorder(Color.primary.opacity(hovering ? 0.14 : 0.08), lineWidth: 0.6))
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .animation(.easeOut(duration: 0.14), value: hovering)
    }
}

private struct SourceInfoCard: View {
    let symbol: String
    let tint: Color
    let title: String
    let detail: String

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(tint.opacity(0.22))
                    .frame(width: 36, height: 36)
                Image(systemName: symbol)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(tint)
            }
            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                    .font(.aura(13, .semibold))
                    .foregroundStyle(Color.auraText)
                Text(detail)
                    .font(.aura(12))
                    .foregroundStyle(Color.auraSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .lineSpacing(2)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Color.primary.opacity(0.035)))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(Color.auraStroke, lineWidth: 0.6))
    }
}
