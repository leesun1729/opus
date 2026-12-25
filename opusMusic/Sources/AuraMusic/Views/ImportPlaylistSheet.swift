#if os(macOS)
import AppKit
#endif
import SwiftUI
import UniformTypeIdentifiers

struct ImportPlaylistSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    enum ImportMode: String, CaseIterable, Identifiable {
        case link
        case text
        case file

        var id: String { rawValue }
        var title: String {
            switch self {
            case .link: return "链接导入"
            case .text: return "文本列表"
            case .file: return "歌单文件"
            }
        }
        var symbol: String {
            switch self {
            case .link: return "link"
            case .text: return "text.alignleft"
            case .file: return "doc.text"
            }
        }
    }

    @AuraState private var mode: ImportMode = .link
    @AuraState private var linkText = ""
    @AuraState private var textPayload = ""
    @AuraState private var textSource = "bilibili"
    @AuraState private var name = ""
    @AuraState private var pickedFileURL: URL? = nil
    @AuraState private var isDropTarget = false
    @AuraState private var isImporting = false
    @AuraState private var errorMessage: String? = nil
#if os(iOS)
    @AuraState private var showsFileImporter = false
#endif

    private let maxTextLines = 2000

    private var canImport: Bool {
        guard !isImporting else { return false }
        switch mode {
        case .link:
            return !linkText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        case .text:
            return !lineCount(textPayload).isEmpty
        case .file:
            return pickedFileURL != nil
        }
    }

    private func lineCount(_ text: String) -> [String] {
        text.components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && !$0.hasPrefix("#") }
    }

    var body: some View {
        ZStack {
            LinearGradient(
                colors: [Color.auraBgTop, Color.auraBgBottom],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            .ignoresSafeArea()

            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 20) {
                    header
                    tabBar
                    contentArea
                    nameField
                    if let errorMessage {
                        errorBanner(errorMessage)
                    }
                    footer
                }
                .padding(24)
            }
        }
#if os(macOS)
        .frame(width: 600)
#else
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .fileImporter(
            isPresented: $showsFileImporter,
            allowedContentTypes: Self.importContentTypes,
            allowsMultipleSelection: false
        ) { result in
            handleImportedFile(result)
        }
#endif
        .interactiveDismissDisabled(isImporting)
    }

    private var header: some View {
        HStack(spacing: 14) {
            ZStack {
                RoundedRectangle(cornerRadius: 13, style: .continuous)
                    .fill(LinearGradient.auraAccentGradient)
                    .frame(width: 46, height: 46)
                    .shadow(color: Color.auraAccent.opacity(0.4), radius: 12, y: 5)
                Image(systemName: "square.and.arrow.down")
                    .font(.system(size: 19, weight: .bold))
                    .foregroundStyle(Color.white)
            }
            VStack(alignment: .leading, spacing: 3) {
                Text("导入歌单")
                    .font(.aura(20, .bold))
                    .foregroundStyle(Color.auraText)
                Text("支持网易云、QQ、酷狗音乐歌单与 Bilibili 视频/收藏夹链接，文本可按 B 站或 LX 音乐源匹配，也可导入 M3U / JSON 歌单文件")
                    .font(.aura(12.5))
                    .foregroundStyle(Color.auraSecondary)
                    .lineLimit(2)
            }
            Spacer(minLength: 0)
            Button {
                dismiss()
            } label: {
                Image(systemName: "xmark")
            }
            .buttonStyle(HoverCircleButtonStyle(size: 30))
            .disabled(isImporting)
            .keyboardShortcut(.cancelAction)
            .help("关闭")
        }
    }

    private var tabBar: some View {
        HStack(spacing: 4) {
            ForEach(ImportMode.allCases) { item in
                let selected = mode == item
                Button {
                    withAnimation(.easeInOut(duration: 0.18)) {
                        mode = item
                        errorMessage = nil
                    }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: item.symbol)
                            .font(.system(size: 11.5, weight: .semibold))
                        Text(item.title)
                            .font(.aura(13, selected ? .semibold : .medium))
                    }
                    .foregroundStyle(selected ? Color.white : Color.auraSecondary)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8)
                    .frame(maxWidth: .infinity)
                    .background {
                        if selected {
                            Capsule(style: .continuous)
                                .fill(LinearGradient.auraAccentGradient)
                        }
                    }
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .disabled(isImporting)
            }
        }
        .padding(5)
        .background(Capsule(style: .continuous).fill(Color.primary.opacity(0.05)))
        .overlay(Capsule(style: .continuous).strokeBorder(Color.auraStroke, lineWidth: 0.6))
    }

    @ViewBuilder
    private var contentArea: some View {
        VStack(alignment: .leading, spacing: 12) {
            switch mode {
            case .link:
                linkInput
            case .text:
                textInput
            case .file:
                fileInput
            }
        }
        .frame(minHeight: 236, alignment: .topLeading)
    }

    private var linkInput: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                Image(systemName: "link")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Color.auraSecondary)
                TextField("粘贴链接，例如 https://music.163.com/playlist?id=… 或 https://y.qq.com/n/ryqq/playlist/…", text: $linkText)
                    .textFieldStyle(.plain)
                    .font(.aura(13.5))
                    .foregroundStyle(Color.auraText)
                    .disabled(isImporting)
                    .onSubmit { startImport() }
                if !linkText.isEmpty {
                    Button {
                        linkText = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(Color.auraTertiary)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 14)
            .frame(height: 44)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.auraInputBg))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color.auraStroke, lineWidth: 0.7))

            VStack(alignment: .leading, spacing: 7) {
                LinkHelpRow(icon: "play.rectangle.fill", text: "Bilibili 视频链接或 BV 号：导入该视频（多 P 自动拆分为多首）")
                LinkHelpRow(icon: "star.fill", text: "Bilibili 收藏夹链接（包含 fid）：导入整个收藏夹")
                LinkHelpRow(icon: "music.note.list", text: "网易云 / QQ / 酷狗音乐歌单与单曲链接：读取歌单并通过 LX 音乐源直接解析播放")
                LinkHelpRow(icon: "link.badge.plus", text: "酷狗歌单分享链接（songlist/gcid_…）自动解析完整歌单；文本列表可按 B 站 / 网易云 / QQ / 酷狗 / 酷我 / 咪咕匹配")
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.primary.opacity(0.035)))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color.auraStroke, lineWidth: 0.6))
        }
    }

    private var textInput: some View {
        VStack(alignment: .leading, spacing: 10) {
            ZStack(alignment: .topLeading) {
                if textPayload.isEmpty {
                    Text("每行一首歌曲，例如：\n周杰伦 晴天\n林俊杰 江南\n陈奕迅 十年")
                        .font(.aura(13.5))
                        .foregroundStyle(Color.auraTertiary)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 12)
                        .allowsHitTesting(false)
                }
                TextEditor(text: $textPayload)
                    .font(.aura(13.5))
                    .foregroundStyle(Color.auraText)
                    .scrollContentBackground(.hidden)
                    .background(Color.clear)
                    .padding(6)
                    .disabled(isImporting)
            }
            .frame(height: 164)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.auraInputBg))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color.auraStroke, lineWidth: 0.7))

            HStack(spacing: 12) {
                Text("匹配平台")
                    .font(.aura(12.5, .medium))
                    .foregroundStyle(Color.auraSecondary)
                Picker("匹配平台", selection: $textSource) {
                    Text("B站").tag("bilibili")
                    Text("网易云").tag("netease")
                    Text("QQ").tag("qq")
                    Text("酷狗").tag("kugou")
                    Text("酷我").tag("kuwo")
                    Text("咪咕").tag("migu")
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(maxWidth: 360)
                .disabled(isImporting)
                Spacer(minLength: 0)
                Text("已填写 \(lineCount(textPayload).count) / \(maxTextLines) 行")
                    .font(.aura(11.5).monospacedDigit())
                    .foregroundStyle(lineCount(textPayload).count > maxTextLines ? Color.auraErrorText : Color.auraTertiary)
            }
        }
    }

    private var fileInput: some View {
        VStack(alignment: .leading, spacing: 10) {
            ZStack {
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(isDropTarget ? Color.auraAccent.opacity(0.12) : Color.primary.opacity(0.04))
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .strokeBorder(style: StrokeStyle(lineWidth: 1.4, dash: [7, 6]))
                    .foregroundStyle(isDropTarget ? Color.auraAccent.opacity(0.9) : Color.auraTertiary)
                if let url = pickedFileURL {
                    VStack(spacing: 10) {
                        Image(systemName: fileIcon(for: url))
                            .font(.system(size: 32, weight: .medium))
                            .foregroundStyle(Color.auraAccentSoft)
                        Text(url.lastPathComponent)
                            .font(.aura(14, .semibold))
                            .foregroundStyle(Color.auraText)
                            .lineLimit(1)
                        Text(fileSizeLabel(for: url))
                            .font(.aura(12))
                            .foregroundStyle(Color.auraSecondary)
                        Button("重新选择") {
                            pickFile()
                        }
                        .buttonStyle(AccentPillButtonStyle(prominent: false))
                        .disabled(isImporting)
                    }
                    .padding(18)
                } else {
                    VStack(spacing: 9) {
                        Image(systemName: "arrow.down.doc.fill")
                            .font(.system(size: 30, weight: .medium))
                            .foregroundStyle(LinearGradient.auraAccentGradient)
                        Text("拖拽歌单文件到这里")
                            .font(.aura(14, .semibold))
                            .foregroundStyle(Color.auraText)
                        Text("支持 .m3u / .m3u8 / .json / .txt，最大 8 MB")
                            .font(.aura(12))
                            .foregroundStyle(Color.auraSecondary)
                        Button("选择文件…") {
                            pickFile()
                        }
                        .buttonStyle(AccentPillButtonStyle(prominent: false))
                        .disabled(isImporting)
                        .padding(.top, 4)
                    }
                    .padding(18)
                }
            }
            .frame(height: 196)
            .dropDestination(for: URL.self) { urls, _ in
                guard let url = urls.first else { return false }
                pickedFileURL = url
                errorMessage = nil
                return true
            } isTargeted: { isTargeted in
                isDropTarget = isTargeted
            }
            .animation(.easeOut(duration: 0.15), value: isDropTarget)

            Text("M3U / TXT 中可直接写入本地音频路径（如 /Users/…/song.mp3）与在线歌曲名；JSON 支持 {\"name\",\"tracks\"} 结构。")
                .font(.aura(11.5))
                .foregroundStyle(Color.auraTertiary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var nameField: some View {
        HStack(spacing: 10) {
            Text("歌单名称")
                .font(.aura(12.5, .medium))
                .foregroundStyle(Color.auraSecondary)
                .frame(width: 60, alignment: .leading)
            TextField("可选，留空则自动生成", text: $name)
                .textFieldStyle(.plain)
                .font(.aura(13))
                .foregroundStyle(Color.auraText)
                .disabled(isImporting)
                .padding(.horizontal, 12)
                .frame(height: 36)
                .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.auraInputBg))
                .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color.auraStroke, lineWidth: 0.6))
        }
    }

    private func errorBanner(_ message: String) -> some View {
        HStack(alignment: .top, spacing: 9) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(Color.auraErrorText)
            Text(message)
                .font(.aura(12.5))
                .foregroundStyle(Color.auraErrorBannerText)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.red.opacity(0.12)))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color.red.opacity(0.28), lineWidth: 0.6))
    }

    private var footer: some View {
        HStack(spacing: 12) {
            if isImporting {
                ProgressView()
                    .controlSize(.small)
                    .tint(Color.auraAccentSoft)
                Text(mode == .link ? "正在解析链接并匹配曲目…" : "正在匹配曲目，请稍候…")
                    .font(.aura(12.5))
                    .foregroundStyle(Color.auraSecondary)
            } else {
                Text("导入时会在后台自动匹配最佳音源，支持直接粘贴带链接的分享文案")
                    .font(.aura(11.5))
                    .foregroundStyle(Color.auraTertiary)
            }
            Spacer(minLength: 0)
            Button("取消") {
                dismiss()
            }
            .buttonStyle(AccentPillButtonStyle(prominent: false))
            .disabled(isImporting)
            Button {
                startImport()
            } label: {
                HStack(spacing: 6) {
                    if isImporting {
                        ProgressView()
                            .controlSize(.mini)
                            .tint(Color.white)
                    } else {
                        Image(systemName: "arrow.down.circle.fill")
                    }
                    Text(isImporting ? "正在导入…" : "开始导入")
                }
            }
            .buttonStyle(AccentPillButtonStyle(prominent: true))
            .disabled(!canImport)
            .opacity(canImport ? 1 : 0.45)
            .keyboardShortcut(.defaultAction)
        }
    }

    private func startImport() {
        guard canImport else { return }
        errorMessage = nil
        let payload: String
        let source: String?
        let requestName: String?
        switch mode {
        case .link:
            payload = linkText.trimmingCharacters(in: .whitespacesAndNewlines)
            source = nil
            requestName = name
        case .text:
            payload = textPayload
            source = textSource
            requestName = name
        case .file:
            guard let url = pickedFileURL else { return }
            payload = url.path
            source = nil
            requestName = name
        }
        isImporting = true
        Task {
            let result = await model.performImport(mode: mode.rawValue, payload: payload, source: source, name: requestName)
            isImporting = false
            switch result {
            case .success:
                dismiss()
            case .failure(let error):
                errorMessage = error.message
            }
        }
    }

    private static var importContentTypes: [UTType] {
        var types: [UTType] = [.json, .plainText]
        for ext in ["m3u", "m3u8", "txt"] {
            if let type = UTType(filenameExtension: ext) {
                types.append(type)
            }
        }
        return types
    }

    private func pickFile() {
#if os(macOS)
        let panel = NSOpenPanel()
        panel.allowedContentTypes = Self.importContentTypes
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.prompt = "选择"
        panel.message = "选择要导入的歌单文件"
        if panel.runModal() == .OK, let url = panel.url {
            pickedFileURL = url
            errorMessage = nil
        }
#else
        showsFileImporter = true
#endif
    }

#if os(iOS)
    private func handleImportedFile(_ result: Result<[URL], Error>) {
        switch result {
        case .success(let urls):
            guard let url = urls.first else { return }
            let accessed = url.startAccessingSecurityScopedResource()
            defer { if accessed { url.stopAccessingSecurityScopedResource() } }
            let destDir = FileManager.default.temporaryDirectory.appendingPathComponent("opus-import", isDirectory: true)
            try? FileManager.default.createDirectory(at: destDir, withIntermediateDirectories: true)
            let dest = destDir.appendingPathComponent("\(UUID().uuidString)-\(url.lastPathComponent)")
            do {
                try FileManager.default.copyItem(at: url, to: dest)
                pickedFileURL = dest
                errorMessage = nil
            } catch {
                errorMessage = "读取文件失败：\(error.localizedDescription)"
            }
        case .failure(let error):
            errorMessage = "选择文件失败：\(error.localizedDescription)"
        }
    }
#endif

    private func fileIcon(for url: URL) -> String {
        switch url.pathExtension.lowercased() {
        case "json": return "curlybraces.square.fill"
        case "m3u", "m3u8": return "list.bullet.rectangle.fill"
        case "txt": return "doc.plaintext.fill"
        default: return "doc.fill"
        }
    }

    private func fileSizeLabel(for url: URL) -> String {
        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        return Fmt.bytes(Int64(size))
    }
}

private struct LinkHelpRow: View {
    let icon: String
    let text: String

    var body: some View {
        HStack(alignment: .top, spacing: 9) {
            Image(systemName: icon)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(Color.auraAccentSoft)
                .frame(width: 16)
            Text(text)
                .font(.aura(12.5))
                .foregroundStyle(Color.auraText.opacity(0.82))
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}