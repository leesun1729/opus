import SwiftUI

struct SearchView: View {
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

    private let suggestions = ["周杰伦 晴天", "林俊杰 江南", "陈奕迅 十年", "邓紫棋 光年之外", "五月天 倔强", "孙燕姿 遇见", "王菲 红豆"]

    var body: some View {
#if os(iOS)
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
            .padding(.vertical, 8)
            .padding(.bottom, 28)
        }
        .scrollDismissesKeyboard(.interactively)
        .background(AmbientBackground(accent: .auraBlue))
        .navigationTitle(settings.t("搜索", "Search"))
        .navigationBarTitleDisplayMode(.large)
        .searchable(
            text: Binding(get: { model.searchQuery }, set: { model.searchQuery = $0 }),
            placement: .navigationBarDrawer(displayMode: .always),
            prompt: settings.t("搜索歌曲、歌手、专辑…", "Search songs, artists, albums…")
        )
        .onSubmit(of: .search) { model.submitSearch() }
        .onChange(of: model.searchQuery) { _, val in
            if val.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                && (!model.searchResults.isEmpty || model.searchError != nil)
            {
                model.clearSearch()
            }
        }
#else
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
            .scrollDismissesKeyboard(.interactively)
        }
#endif
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                Text(settings.t("搜索", "Search"))
                    .font(.aura(isCompact ? 30 : 34, .bold))
                    .foregroundStyle(Color.auraText)
                if !isCompact {
                    Text(settings.t("搜索歌曲、歌手或专辑，自动匹配高音质与逐字歌词版本", "Search songs, artists, or albums with automatic high-resolution audio & synced lyrics"))
                        .font(.aura(13.5))
                        .foregroundStyle(Color.auraSecondary)
                }
            }
            searchBar
        }
        .padding(.horizontal, isCompact ? 18 : 34)
        .padding(.top, isCompact ? 16 : 34)
        .padding(.bottom, 14)
    }

    private var searchBar: some View {
        HStack(spacing: 10) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(Color.auraSecondary)
            TextField(
                settings.t("搜索歌曲、歌手、专辑…", "Search songs, artists, albums…"),
                text: Binding(get: { model.searchQuery }, set: { model.searchQuery = $0 })
            )
            .textFieldStyle(.plain)
            .font(.aura(15))
            .foregroundStyle(Color.auraText)
            .submitLabel(.search)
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
                .help(settings.t("清除", "Clear"))
            }
            Button {
                model.submitSearch()
            } label: {
                Text(settings.t("搜索", "Search"))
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
            Text(settings.t("正在搜索「\(model.submittedQuery)」…", "Searching \"\(model.submittedQuery)\"…"))
                .font(.aura(14, .medium))
                .foregroundStyle(Color.auraText)
            Text(settings.t("正在聚合检索并优先匹配无损音质与逐字歌词版本", "Matching highest quality audio & synced lyrics"))
                .font(.aura(12))
                .foregroundStyle(Color.auraSecondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 110)
    }

    private func errorState(_ message: String) -> some View {
        EmptyStateView(
            icon: "magnifyingglass",
            title: settings.t("没有找到相关结果", "No Results Found"),
            message: message,
            actionTitle: model.submittedQuery.isEmpty ? nil : settings.t("重试", "Retry"),
            action: model.submittedQuery.isEmpty ? nil : { model.runSearch(model.submittedQuery) }
        )
    }

    private var discoveryState: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text(settings.t("热门搜索", "Trending Searches"))
                .font(.aura(13, .semibold))
                .foregroundStyle(Color.auraSecondary)
#if os(iOS)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 118), spacing: 10)], alignment: .leading, spacing: 10) {
                ForEach(suggestions, id: \.self) { text in
                    SuggestionChip(text: text) { model.useSuggestion(text) }
                }
            }
#else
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
#endif
        }
        .padding(.top, 8)
    }

    private var resultsList: some View {
        let results = model.searchResults
        return VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text("「\(model.submittedQuery)」")
                    .font(.aura(16, .bold))
                    .foregroundStyle(Color.auraText)
                Text(settings.t("\(results.count) 首结果", "\(results.count) results"))
                    .font(.aura(12.5))
                    .foregroundStyle(Color.auraSecondary)
                Spacer(minLength: 0)
            }
            .padding(.bottom, 4)
            LazyVStack(alignment: .leading, spacing: 2) {
                ForEach(Array(results.enumerated()), id: \.offset) { _, track in
                    TrackRow(track: track, context: results, showAlbum: true)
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
