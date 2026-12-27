import CoreImage
import SwiftUI
import WebKit
#if os(macOS)
import AppKit
#elseif canImport(UIKit)
import UIKit
#endif

/// Account management & login modal for NetEase Cloud Music and Kugou Music.
/// Syncs public profile info, user playlists, and personalized recommendations
/// while preserving Opus's existing multi-source playback engine.
struct AccountSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    enum PlatformTab: String, CaseIterable, Identifiable {
        case netease
        case kugou

        var id: String { rawValue }

        var title: String {
            switch self {
            case .netease: return "网易云音乐"
            case .kugou: return "酷狗音乐"
            }
        }

        var badgeColor: Color {
            switch self {
            case .netease: return Color(red: 0.91, green: 0.16, blue: 0.22)
            case .kugou: return Color(red: 0.08, green: 0.50, blue: 0.96)
            }
        }

        var symbol: String {
            switch self {
            case .netease: return "cloud.fill"
            case .kugou: return "music.quarternote.3"
            }
        }
    }

    enum LoginMethod: String, CaseIterable, Identifiable {
        case qr
        case web
        case cookie

        var id: String { rawValue }

        func title(for platform: PlatformTab) -> String {
            switch self {
            case .qr: return "扫码登录"
            case .web: return "网页登录"
            case .cookie: return platform == .netease ? "Cookie 登录" : "凭据登录"
            }
        }
    }

    @AuraState private var selectedPlatform: PlatformTab = .netease
    @AuraState private var loginMethod: LoginMethod = .qr

    // QR flow state
    @AuraState private var qrStart: QrLoginStart? = nil
    @AuraState private var qrImage: PlatformImage? = nil
    @AuraState private var qrStatus: String = "idle" // idle, loading, waiting, scanned, expired, authorized, error
    @AuraState private var qrStatusMessage: String = ""
    @AuraState private var scannedNickname: String? = nil
    @AuraState private var scannedAvatarUrl: String? = nil
    @AuraState private var qrSessionId = UUID()

    // Web login state (NetEase)
    @AuraState private var webController = NetEaseWebLoginController()
    @AuraState private var webChecking = false
    @AuraState private var webError: String? = nil

    // Cookie / credential paste state
    @AuraState private var cookieInput: String = ""
    @AuraState private var isSubmittingCookie = false
    @AuraState private var cookieError: String? = nil

    private var availableMethods: [LoginMethod] {
        selectedPlatform == .netease ? [.qr, .web, .cookie] : [.qr, .cookie]
    }

    private var activeProfile: AccountProfile? {
        selectedPlatform == .netease ? model.accounts.netease : model.accounts.kugou
    }

    private var syncedPlaylistsForPlatform: [RemotePlaylistSummary] {
        let source = selectedPlatform == .netease ? "netease" : "kugou"
        return model.orderedSyncedCloudPlaylists.filter { $0.source == source }
    }

    var body: some View {
        ZStack {
            Color.auraBgTop.ignoresSafeArea()

            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 20) {
                    header
                    platformPicker
                    if let profile = activeProfile {
                        signedInCard(profile)
                    } else {
                        signedOutFlow
                    }
                    overviewFooter
                }
                .padding(24)
            }
        }
#if os(macOS)
        .frame(width: 560, height: 640)
#else
        .frame(maxWidth: .infinity, maxHeight: .infinity)
#endif
        .onChange(of: selectedPlatform) { _, next in
            if next == .kugou && loginMethod == .web {
                loginMethod = .qr
            }
            resetTransientErrors()
            if activeProfile == nil && loginMethod == .qr {
                restartQRSession()
            }
        }
        .onChange(of: loginMethod) { _, next in
            resetTransientErrors()
            if next == .qr && activeProfile == nil {
                restartQRSession()
            }
        }
        .onAppear {
            if model.accounts.netease == nil && model.accounts.kugou != nil {
                selectedPlatform = .kugou
            }
            if activeProfile == nil && loginMethod == .qr {
                restartQRSession()
            }
        }
        .task(id: qrPollTaskKey) {
            await runQRLoop()
        }
    }

    private var qrPollTaskKey: String {
        guard activeProfile == nil, loginMethod == .qr else { return "inactive" }
        return "\(selectedPlatform.rawValue)-\(qrSessionId.uuidString)"
    }

    // MARK: - Header

    private var header: some View {
        HStack(alignment: .top, spacing: 14) {
            AccountAvatarView(profile: model.accounts.primaryProfile, size: 46)
            VStack(alignment: .leading, spacing: 4) {
                Text("账号与云端同步")
                    .font(.system(size: 21, weight: .bold))
                    .foregroundStyle(Color.auraText)
                Text("登录网易云音乐或酷狗音乐以同步公开资料、个人歌单与个性化推荐。")
                    .font(.aura(12.5))
                    .foregroundStyle(Color.auraSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            Button {
                dismiss()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(Color.auraSecondary)
                    .frame(width: 28, height: 28)
                    .background(Circle().fill(Color.auraSurface))
            }
            .buttonStyle(.plain)
            .help("关闭")
        }
    }

    // MARK: - Platform Picker

    private var platformPicker: some View {
        HStack(spacing: 10) {
            ForEach(PlatformTab.allCases) { tab in
                let isSelected = selectedPlatform == tab
                let profile = tab == .netease ? model.accounts.netease : model.accounts.kugou
                Button {
                    withAnimation(.easeInOut(duration: 0.16)) {
                        selectedPlatform = tab
                    }
                } label: {
                    HStack(spacing: 10) {
                        ZStack {
                            Circle()
                                .fill(tab.badgeColor.opacity(isSelected ? 0.22 : 0.12))
                                .frame(width: 30, height: 30)
                            Image(systemName: tab.symbol)
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(tab.badgeColor)
                        }
                        VStack(alignment: .leading, spacing: 2) {
                            Text(tab.title)
                                .font(.aura(13.5, .semibold))
                                .foregroundStyle(Color.auraText)
                            Text(profile?.nickname ?? "未登录")
                                .font(.aura(11.5))
                                .foregroundStyle(profile != nil ? Color.auraAccentSoft : Color.auraTertiary)
                                .lineLimit(1)
                        }
                        Spacer(minLength: 4)
                        Circle()
                            .fill(profile != nil ? Color.green : Color.auraTertiary.opacity(0.45))
                            .frame(width: 7, height: 7)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)
                    .background(
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .fill(isSelected ? Color.auraAccent.opacity(0.11) : Color.auraSurface)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .strokeBorder(isSelected ? Color.auraAccent.opacity(0.55) : Color.auraStroke, lineWidth: isSelected ? 1.2 : 0.7)
                    )
                    .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                }
                .buttonStyle(.plain)
            }
        }
    }

    // MARK: - Signed-In Card

    private func signedInCard(_ profile: AccountProfile) -> some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(alignment: .center, spacing: 16) {
                AccountAvatarView(profile: profile, size: 64)
                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 8) {
                        Text(profile.nickname.isEmpty ? "音乐用户" : profile.nickname)
                            .font(.system(size: 19, weight: .bold))
                            .foregroundStyle(Color.auraText)
                            .lineLimit(1)
                        if !profile.vipLabel.isEmpty {
                            Text(profile.vipLabel)
                                .font(.system(size: 10.5, weight: .bold))
                                .foregroundStyle(Color.white)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2.5)
                                .background(Capsule(style: .continuous).fill(selectedPlatform.badgeColor))
                        }
                        if profile.level > 0 {
                            Text("Lv.\(profile.level)")
                                .font(.system(size: 10.5, weight: .semibold).monospacedDigit())
                                .foregroundStyle(Color.auraSecondary)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2.5)
                                .background(Capsule(style: .continuous).fill(Color.primary.opacity(0.08)))
                        }
                    }

                    Text("UID：\(profile.userId) · \(profile.platformTitle)")
                        .font(.aura(12).monospacedDigit())
                        .foregroundStyle(Color.auraSecondary)

                    if !profile.signature.isEmpty {
                        Text(profile.signature)
                            .font(.aura(12))
                            .foregroundStyle(Color.auraTertiary)
                            .lineLimit(2)
                    }
                }
                Spacer(minLength: 0)
            }

            HStack(spacing: 10) {
                Button {
                    model.refreshAccountProfile(platform: selectedPlatform.rawValue)
                } label: {
                    HStack(spacing: 6) {
                        if model.isLoadingDiscovery {
                            ProgressView().controlSize(.mini)
                        } else {
                            Image(systemName: "arrow.clockwise")
                        }
                        Text("刷新歌单与推荐")
                    }
                }
                .buttonStyle(AccentPillButtonStyle(prominent: true))
                .disabled(model.isLoadingDiscovery)

                Spacer(minLength: 8)

                Button {
                    model.logoutAccount(platform: selectedPlatform.rawValue)
                    restartQRSession()
                } label: {
                    Label("退出登录", systemImage: "rectangle.portrait.and.arrow.right")
                }
                .buttonStyle(AccentPillButtonStyle(prominent: false))
            }

            if !model.settings.hiddenRemotePlaylistKeys.isEmpty {
                Button {
                    model.restoreHiddenRemotePlaylists()
                } label: {
                    Label(
                        "恢复已隐藏的云端歌单（\(model.settings.hiddenRemotePlaylistKeys.count)）",
                        systemImage: "arrow.uturn.backward.circle"
                    )
                    .font(.aura(12.5, .medium))
                    .foregroundStyle(Color.auraAccentSoft)
                }
                .buttonStyle(.plain)
            }

            if !syncedPlaylistsForPlatform.isEmpty {
                Divider().overlay(Color.auraSeparator)
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Text("已同步歌单（\(syncedPlaylistsForPlatform.count)）")
                            .font(.aura(13, .semibold))
                            .foregroundStyle(Color.auraText)
                        Spacer()
                        Text("点击打开")
                            .font(.aura(11.5))
                            .foregroundStyle(Color.auraTertiary)
                    }
                    VStack(spacing: 6) {
                        ForEach(syncedPlaylistsForPlatform.prefix(6)) { pl in
                            Button {
                                dismiss()
                                model.navigate(to: .remotePlaylist(pl))
                            } label: {
                                HStack(spacing: 10) {
                                    RemoteCoverView(
                                        url: pl.normalizedCoverUrl,
                                        seed: pl.name,
                                        size: 38,
                                        cornerRadius: 7,
                                        placeholderSymbol: pl.isFavorites ? "star.fill" : "music.note.list"
                                    )
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(pl.name)
                                            .font(.aura(13, .medium))
                                            .foregroundStyle(Color.auraText)
                                            .lineLimit(1)
                                        Text(pl.trackCount > 0 ? "\(pl.trackCount) 首歌曲" : pl.sourceLabel)
                                            .font(.aura(11.5))
                                            .foregroundStyle(Color.auraSecondary)
                                            .lineLimit(1)
                                    }
                                    Spacer(minLength: 0)
                                    Image(systemName: "chevron.right")
                                        .font(.system(size: 11, weight: .semibold))
                                        .foregroundStyle(Color.auraTertiary)
                                }
                                .padding(.horizontal, 10)
                                .padding(.vertical, 6)
                                .background(
                                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                                        .fill(Color.primary.opacity(0.035))
                                )
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
        }
        .padding(20)
        .background(RoundedRectangle(cornerRadius: 20, style: .continuous).fill(Color.auraSurface))
        .auraHairline(cornerRadius: 20)
    }

    // MARK: - Signed-Out Login Flow

    private var signedOutFlow: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 8) {
                ForEach(availableMethods) { method in
                    let active = loginMethod == method
                    Button {
                        withAnimation(.easeInOut(duration: 0.15)) {
                            loginMethod = method
                        }
                    } label: {
                        Text(method.title(for: selectedPlatform))
                            .font(.aura(12.5, active ? .semibold : .medium))
                            .foregroundStyle(active ? Color.white : Color.auraSecondary)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 7)
                            .background(
                                Capsule(style: .continuous)
                                    .fill(active ? Color.auraAccent : Color.primary.opacity(0.06))
                            )
                    }
                    .buttonStyle(.plain)
                }
                Spacer(minLength: 0)
            }

            switch loginMethod {
            case .qr:
                qrLoginSection
            case .web:
                webLoginSection
            case .cookie:
                cookieLoginSection
            }
        }
        .padding(20)
        .background(RoundedRectangle(cornerRadius: 20, style: .continuous).fill(Color.auraSurface))
        .auraHairline(cornerRadius: 20)
    }

    // MARK: - QR Code Login

    private var qrLoginSection: some View {
        VStack(spacing: 16) {
            ZStack {
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .fill(Color.white)
                    .frame(width: 196, height: 196)
                    .shadow(color: Color.black.opacity(0.10), radius: 12, y: 4)

                if let qrImage {
                    Image(platformImage: qrImage)
                        .interpolation(.none)
                        .resizable()
                        .scaledToFit()
                        .frame(width: 174, height: 174)
                        .opacity(qrStatus == "expired" ? 0.22 : 1.0)
                } else if qrStatus == "loading" || qrStatus == "idle" {
                    VStack(spacing: 10) {
                        ProgressView()
                            .controlSize(.regular)
                        Text("正在生成二维码…")
                            .font(.aura(12))
                            .foregroundStyle(Color.black.opacity(0.55))
                    }
                } else {
                    VStack(spacing: 8) {
                        Image(systemName: "qrcode")
                            .font(.system(size: 34))
                            .foregroundStyle(Color.black.opacity(0.35))
                        Text("获取二维码失败")
                            .font(.aura(12, .medium))
                            .foregroundStyle(Color.black.opacity(0.60))
                    }
                }

                if qrStatus == "expired" {
                    VStack(spacing: 10) {
                        Text("二维码已过期")
                            .font(.aura(13, .semibold))
                            .foregroundStyle(Color.black)
                        Button {
                            restartQRSession()
                        } label: {
                            Label("刷新二维码", systemImage: "arrow.clockwise")
                        }
                        .buttonStyle(AccentPillButtonStyle(prominent: true))
                    }
                }
            }

            if qrStatus == "scanned" {
                HStack(spacing: 10) {
                    if let avatar = scannedAvatarUrl, !avatar.isEmpty {
                        RemoteCoverView(url: avatar, seed: scannedNickname ?? "U", size: 32, isCircle: true, placeholderSymbol: "person.fill")
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        Text(scannedNickname.map { "\($0) 已扫码" } ?? "已扫描二维码")
                            .font(.aura(13, .semibold))
                            .foregroundStyle(Color.auraAccentSoft)
                        Text("请在手机 App 上点击确认登录")
                            .font(.aura(12))
                            .foregroundStyle(Color.auraSecondary)
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .background(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(Color.auraAccent.opacity(0.10))
                )
            } else {
                Text(qrHelperText)
                    .font(.aura(13, .medium))
                    .foregroundStyle(qrStatus == "error" ? Color.auraAccentSoft : Color.auraSecondary)
                    .multilineTextAlignment(.center)
            }

            HStack(spacing: 10) {
                Button {
                    restartQRSession()
                } label: {
                    Label("重新生成二维码", systemImage: "arrow.clockwise")
                }
                .buttonStyle(AccentPillButtonStyle(prominent: false))
                .disabled(qrStatus == "loading")
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 6)
    }

    private var qrHelperText: String {
        if !qrStatusMessage.isEmpty && (qrStatus == "error" || qrStatus == "authorized") {
            return qrStatusMessage
        }
        return selectedPlatform == .netease
            ? "打开手机端「网易云音乐」扫描上方二维码，确认后自动同步资料与歌单。"
            : "打开手机端「酷狗音乐」扫描上方二维码，确认后自动同步资料与歌单。"
    }

    // MARK: - NetEase Official Web Login

    private var webLoginSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("在下方官方页面完成登录后，点击「读取登录状态」即可自动提取 Cookie 并绑定账号（使用独立无痕会话，不读写浏览器数据）。")
                .font(.aura(12))
                .foregroundStyle(Color.auraSecondary)
                .fixedSize(horizontal: false, vertical: true)

            NetEaseWebLoginView(controller: webController)
                .frame(height: 290)
                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .strokeBorder(Color.auraStroke, lineWidth: 0.8)
                )

            if let webError {
                Text(webError)
                    .font(.aura(12, .medium))
                    .foregroundStyle(Color.auraAccentSoft)
            }

            HStack(spacing: 10) {
                Button {
                    webController.reload()
                } label: {
                    Label("刷新页面", systemImage: "arrow.clockwise")
                }
                .buttonStyle(AccentPillButtonStyle(prominent: false))

                Spacer(minLength: 8)

                Button {
                    captureNetEaseWebCookies()
                } label: {
                    HStack(spacing: 6) {
                        if webChecking {
                            ProgressView().controlSize(.mini)
                        } else {
                            Image(systemName: "checkmark.shield.fill")
                        }
                        Text("读取登录状态")
                    }
                }
                .buttonStyle(AccentPillButtonStyle(prominent: true))
                .disabled(webChecking)
            }
        }
    }

    // MARK: - Cookie / Token Login

    private var cookieLoginSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(selectedPlatform == .netease
                ? "粘贴网易云音乐请求头中的 Cookie（必须包含 MUSIC_U=...，可同时包含 __csrf=...）。"
                : "粘贴酷狗账号凭据，支持 userid=...; token=... 或 userid:token 格式。")
                .font(.aura(12.5))
                .foregroundStyle(Color.auraSecondary)
                .fixedSize(horizontal: false, vertical: true)

            TextEditor(text: $cookieInput)
                .font(.system(size: 12.5, design: .monospaced))
                .foregroundStyle(Color.auraText)
                .scrollContentBackground(.hidden)
                .padding(10)
                .frame(height: 112)
                .background(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(Color.primary.opacity(0.04))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(Color.auraStroke, lineWidth: 0.8)
                )

            if let cookieError {
                Text(cookieError)
                    .font(.aura(12, .medium))
                    .foregroundStyle(Color.auraAccentSoft)
            }

            HStack {
                Spacer()
                Button {
                    submitCookieLogin()
                } label: {
                    HStack(spacing: 6) {
                        if isSubmittingCookie {
                            ProgressView().controlSize(.mini)
                        } else {
                            Image(systemName: "person.badge.key.fill")
                        }
                        Text("验证并登录")
                    }
                }
                .buttonStyle(AccentPillButtonStyle(prominent: true))
                .disabled(cookieInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || isSubmittingCookie)
            }
        }
    }

    // MARK: - Overview Footer

    private var overviewFooter: some View {
        HStack(spacing: 10) {
            Image(systemName: "lock.shield")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Color.auraSecondary)
            Text("账号凭据仅保存在本机应用数据目录，用于读取公开资料、歌单与推荐，不上传第三方服务器。")
                .font(.aura(11.5))
                .foregroundStyle(Color.auraTertiary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 4)
    }

    // MARK: - Actions

    private func resetTransientErrors() {
        webError = nil
        cookieError = nil
    }

    private func restartQRSession() {
        qrStart = nil
        qrImage = nil
        qrStatus = "loading"
        qrStatusMessage = ""
        scannedNickname = nil
        scannedAvatarUrl = nil
        qrSessionId = UUID()
    }

    private func runQRLoop() async {
        guard activeProfile == nil, loginMethod == .qr else { return }
        let platform = selectedPlatform.rawValue
        qrStatus = "loading"
        qrStatusMessage = ""
        scannedNickname = nil
        scannedAvatarUrl = nil

        let startResult = await model.createAccountQR(platform: platform)
        guard !Task.isCancelled else { return }
        switch startResult {
        case .failure(let err):
            qrStatus = "error"
            qrStatusMessage = err.message
            return
        case .success(let start):
            qrStart = start
            qrImage = QRCodeRenderer.render(qrUrl: start.qrUrl, base64ImageUrl: start.qrImageUrl)
            qrStatus = "waiting"
            qrStatusMessage = ""

            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 2_000_000_000)
                guard !Task.isCancelled else { return }
                let pollResult = await model.pollAccountQR(platform: platform, key: start.key)
                guard !Task.isCancelled else { return }
                switch pollResult {
                case .failure(let err):
                    qrStatusMessage = err.message
                case .success(let poll):
                    qrStatus = poll.status
                    if !poll.message.isEmpty {
                        qrStatusMessage = poll.message
                    }
                    if let nick = poll.nickname, !nick.isEmpty {
                        scannedNickname = nick
                    }
                    if let av = poll.avatarUrl, !av.isEmpty {
                        scannedAvatarUrl = av
                    }
                    if poll.status == "authorized" || poll.status == "expired" {
                        return
                    }
                }
            }
        }
    }

    private func captureNetEaseWebCookies() {
        guard !webChecking else { return }
        webChecking = true
        webError = nil
        Task {
            let rawCookie = await webController.extractNetEaseCookieString()
            guard let rawCookie, !rawCookie.isEmpty else {
                webChecking = false
                webError = "尚未检测到网易云 MUSIC_U 登录态，请先在上方网页完成登录后重试。"
                return
            }
            let result = await model.loginAccountCookie(platform: "netease", rawCookie: rawCookie)
            webChecking = false
            if case .failure(let err) = result {
                webError = err.message
            }
        }
    }

    private func submitCookieLogin() {
        let trimmed = cookieInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !isSubmittingCookie else { return }
        isSubmittingCookie = true
        cookieError = nil
        let platform = selectedPlatform.rawValue
        Task {
            let result = await model.loginAccountCookie(platform: platform, rawCookie: trimmed)
            isSubmittingCookie = false
            switch result {
            case .success:
                cookieInput = ""
            case .failure(let err):
                cookieError = err.message
            }
        }
    }
}

// MARK: - QR Code Rendering (CoreImage + Base64 PNG)

private enum QRCodeRenderer {
    static func render(qrUrl: String, base64ImageUrl: String?) -> PlatformImage? {
        if let base64ImageUrl, let img = decodeBase64DataURL(base64ImageUrl) {
            return img
        }
        guard !qrUrl.isEmpty,
              let data = qrUrl.data(using: .utf8),
              let filter = CIFilter(name: "CIQRCodeGenerator") else {
            return nil
        }
        filter.setValue(data, forKey: "inputMessage")
        filter.setValue("M", forKey: "inputCorrectionLevel")
        guard let output = filter.outputImage else { return nil }
        let scaled = output.transformed(by: CGAffineTransform(scaleX: 10, y: 10))
        let context = CIContext(options: nil)
        guard let cgImage = context.createCGImage(scaled, from: scaled.extent) else { return nil }
        return PlatformImage.from(cgImage: cgImage)
    }

    private static func decodeBase64DataURL(_ raw: String) -> PlatformImage? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let b64: String
        if let comma = trimmed.firstIndex(of: ",") {
            b64 = String(trimmed[trimmed.index(after: comma)...])
        } else {
            b64 = trimmed
        }
        guard let data = Data(base64Encoded: b64, options: .ignoreUnknownCharacters) else { return nil }
        return PlatformImage.from(data: data)
    }
}

// MARK: - Cross-Platform NetEase Official Web Login WKWebView

@MainActor
private final class NetEaseWebLoginController {
    weak var webView: WKWebView?

    func reload() {
        guard let webView else { return }
        if let url = URL(string: "https://music.163.com/") {
            webView.load(URLRequest(url: url))
        }
    }

    func extractNetEaseCookieString() async -> String? {
        guard let webView else { return nil }
        let cookies = await webView.configuration.websiteDataStore.httpCookieStore.allCookies()
        let relevant = cookies.filter { $0.domain.contains("163.com") }
        guard let musicU = relevant.first(where: { $0.name == "MUSIC_U" && !$0.value.isEmpty }) else {
            return nil
        }
        var pairs = ["MUSIC_U=\(musicU.value)"]
        if let csrf = relevant.first(where: { $0.name == "__csrf" && !$0.value.isEmpty }) {
            pairs.append("__csrf=\(csrf.value)")
        }
        return pairs.joined(separator: "; ")
    }
}

#if os(macOS)
private struct NetEaseWebLoginView: NSViewRepresentable {
    let controller: NetEaseWebLoginController

    func makeNSView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        let webView = WKWebView(frame: .zero, configuration: config)
        controller.webView = webView
        if let url = URL(string: "https://music.163.com/") {
            webView.load(URLRequest(url: url))
        }
        return webView
    }

    func updateNSView(_ nsView: WKWebView, context: Context) {
        controller.webView = nsView
    }
}
#elseif canImport(UIKit)
private struct NetEaseWebLoginView: UIViewRepresentable {
    let controller: NetEaseWebLoginController

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        let webView = WKWebView(frame: .zero, configuration: config)
        controller.webView = webView
        if let url = URL(string: "https://music.163.com/") {
            webView.load(URLRequest(url: url))
        }
        return webView
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {
        controller.webView = uiView
    }
}
#endif
