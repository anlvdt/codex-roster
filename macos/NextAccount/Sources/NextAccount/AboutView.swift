import SwiftUI

/// Version and updates first, then what people actually look up: where their
/// data lives, why macOS asks for Keychain access, and the licenses.
struct AboutView: View {
    @EnvironmentObject private var language: LanguageStore
    @EnvironmentObject private var updater: GitHubUpdater
    @State private var pendingInstall: GitHubUpdater.Update?

    private let authorURL = URL(string: "https://github.com/anlvdt")!
    private let foundationURL = URL(string: "https://github.com/Pimpmuckl/codex-account-switcher")!
    private let codexBarURL = URL(string: "https://github.com/steipete/CodexBar")!
    private let cockpitToolsURL = URL(string: "https://github.com/jlcodes99/cockpit-tools")!
    private let codexProfilesURL = URL(string: "https://github.com/Ducksss/codex-profiles")!
    private let codexSwitchboardURL = URL(string: "https://github.com/vyctorbrzezowski/codex-switchboard")!
    private let ccSwitchURL = URL(string: "https://github.com/farion1231/cc-switch")!
    private let vibeUsageURL = URL(string: "https://github.com/vibe-cafe/vibe-usage")!
    private let tokentabURL = URL(string: "https://github.com/damejan80/tokentab")!
    private let codeburnURL = URL(string: "https://github.com/getagentseal/codeburn")!
    private let agentMonitorURL = URL(string: "https://github.com/donvito/agent-monitor")!
    private let codexResetsURL = URL(string: "https://codex-resets.com/")!
    private let openAIBrandURL = URL(string: "https://openai.com/brand/")!
    private let codexPricingURL = URL(string: "https://learn.chatgpt.com/docs/pricing")!
    private let guideURL = URL(string: "https://github.com/anlvdt/codex-roster#readme")!
    private let issuesURL = URL(string: "https://github.com/anlvdt/codex-roster/issues")!

    var body: some View {
        Form {
            Section { identity }
            privacySection
            helpSection
            legalSection
        }
        .formStyle(.grouped)
        .confirmationDialog(
            language.text("Cài bản cập nhật?", "Install the update?"),
            isPresented: Binding(get: { pendingInstall != nil }, set: { if !$0 { pendingInstall = nil } }),
            titleVisibility: .visible
        ) {
            Button(language.text("Cài và mở lại", "Install and relaunch")) {
                pendingInstall = nil
                updater.installAvailableUpdate()
            }
            Button(language.text("Hủy", "Cancel"), role: .cancel) { pendingInstall = nil }
        } message: {
            Text(language.text(
                "Codex Roster \(pendingInstall?.version ?? "") sẽ được tải và thay thế bản đang chạy.",
                "Codex Roster \(pendingInstall?.version ?? "") will be downloaded and replace the running app."
            ))
        }
    }

    // MARK: - Version

    private var identity: some View {
        HStack(spacing: 14) {
            Image(nsImage: NSApplication.shared.applicationIconImage)
                .resizable()
                .interpolation(.high)
                .frame(width: 56, height: 56)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text("Codex Roster").font(.system(size: 17, weight: .semibold))
                Text(language.text("Phiên bản \(AppInfo.shortVersion)", "Version \(AppInfo.shortVersion)"))
                    .textSelection(.enabled)
                if let updateStatus {
                    Text(updateStatus)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 12)
            updateButton
        }
        .padding(.vertical, 4)
    }

    private var updateStatus: String? {
        switch updater.state {
        case .idle: nil
        case .checking: language.text("Đang kiểm tra cập nhật…", "Checking for updates…")
        case .upToDate: language.text("Đang dùng bản mới nhất", "You're up to date")
        case .available(let update): language.text("Đã có bản \(update.version)", "Version \(update.version) is available")
        case .downloading: language.text("Đang tải bản cập nhật…", "Downloading update…")
        case .installing: language.text("Đang cài bản cập nhật…", "Installing update…")
        case .failed(let message): language.text("Cập nhật thất bại: \(message)", "Update failed: \(message)")
        }
    }

    @ViewBuilder
    private var updateButton: some View {
        if updater.state.isBusy {
            ProgressView().controlSize(.small)
        } else if case .available(let update) = updater.state {
            Button(language.text("Cài bản \(update.version)", "Install \(update.version)")) { pendingInstall = update }
                .buttonStyle(.borderedProminent)
        } else {
            Button(language.text("Kiểm tra cập nhật", "Check for updates")) {
                updater.checkForUpdates(currentVersion: AppInfo.shortVersion)
            }
        }
    }

    // MARK: - Privacy

    private var privacySection: some View {
        Section(language.text("Quyền riêng tư", "Privacy")) {
            Text(language.text(
                "Snapshot tài khoản và backup được lưu cục bộ trên máy này.",
                "Account snapshots and backups are stored locally on this Mac."
            ))
            Text(language.text(
                "Email, mật khẩu, 2fa.live và link Phone CDK nhập lúc thêm tài khoản chỉ nằm trong bộ nhớ để điền tab Chrome riêng tư — không lưu vào roster hay snapshot.",
                "Email, password, 2fa.live, and Phone CDK links entered while adding accounts stay in memory for an isolated Chrome private tab — they are not saved to the roster or snapshot."
            ))
            DisclosureGroup(language.text("Vì sao macOS hỏi quyền Keychain", "Why macOS asks for Keychain access")) {
                VStack(alignment: .leading, spacing: 8) {
                    Text(language.text(
                        "macOS có thể hỏi quyền truy cập mục Keychain \"com.codexroster.app\". Đây là khóa mã hóa cục bộ cho snapshot và bản sao lưu tự động trên máy này — không phải mật khẩu OpenAI.",
                        "macOS may ask for access to Keychain item \"com.codexroster.app\". That is only this Mac's local encryption key for snapshots and automatic backups — not your OpenAI password."
                    ))
                    Text(language.text(
                        "Chọn Allow hoặc Always Allow nếu tên mục là com.codexroster.app. Deny sẽ khiến phiên đã lưu không đọc được.",
                        "Choose Allow or Always Allow when the item is com.codexroster.app. Deny leaves saved sessions unreadable."
                    ))
                    Text(language.text(
                        "Khi tự build hoặc chạy cargo test, hộp thoại có thể hiện tên kiểu codex_roster-<hash>; đó vẫn là helper của Codex Roster.",
                        "When you build locally or run cargo test, the dialog may show a name like codex_roster-<hash>; that is still the Codex Roster helper."
                    ))
                }
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, 4)
            }
        }
    }

    // MARK: - Help

    private var helpSection: some View {
        Section(language.text("Trợ giúp", "Help")) {
            linkRow(language.text("Hướng dẫn và tính năng", "Guide and features"), label: "GitHub", url: guideURL)
            linkRow(language.text("Báo lỗi hoặc góp ý", "Report a problem or suggest something"), label: "GitHub Issues", url: issuesURL)
            linkRow(language.text("Quota theo gói ChatGPT", "Quota by ChatGPT plan"), label: "OpenAI", url: codexPricingURL)
            linkRow(language.text("Phát triển bởi LE AN.", "Developed by LE AN."), label: "@anlvdt", url: authorURL)
        }
    }

    private func linkRow(_ title: String, label: String, url: URL) -> some View {
        LabeledContent(title) { Link(label, destination: url) }
    }

    // MARK: - Licenses

    private var legalSection: some View {
        Section {
            DisclosureGroup(language.text("Nguồn tham khảo & giấy phép", "References & licenses")) {
                VStack(alignment: .leading, spacing: 12) {
                    Text(language.text(
                        "Đã đối chiếu lại nguồn ngày 13/12/2026 với CREDITS.md. Nền tảng gốc và từng nguồn tham khảo được ghi rõ vai trò, giấy phép và ranh giới sử dụng bên dưới.",
                        "Sources re-audited on December 13, 2026 against CREDITS.md. The original foundation and every reference are listed below with their role, license, and usage boundary."
                    ))
                        .foregroundStyle(.secondary)
                    ReferenceLink(
                        title: "Pimpmuckl / codex-account-switcher",
                        detail: language.text("Nền tảng CLI gốc của Jonathan Liebig; Codex Roster là bản phát triển lại cho macOS.", "Original CLI foundation by Jonathan Liebig; Codex Roster is a macOS product rework."),
                        badge: "MIT · foundation",
                        url: foundationURL
                    )
                    ReferenceLink(
                        title: "steipete / CodexBar",
                        detail: language.text("Tham khảo UX thanh menu, trạng thái quota, pace thời gian, reset và schema usage; triển khai độc lập.", "Reference for menu-bar UX, quota/reset states, time pace markers, and usage schemas; independently implemented."),
                        badge: "MIT · UI/UX reference",
                        url: codexBarURL
                    )
                    ReferenceLink(
                        title: "farion1231 / cc-switch",
                        detail: language.text("Tham khảo cơ chế ghi credential an toàn (rollback guard) và thanh tiến độ thời gian quota; triển khai độc lập.", "Reference for crash-safe credential writes (rollback guards) and quota time-progress markers; independently reimplemented."),
                        badge: "MIT · safety / UI reference",
                        url: ccSwitchURL
                    )
                    ReferenceLink(
                        title: "jlcodes99 / cockpit-tools",
                        detail: language.text("Chỉ tham khảo sản phẩm/UI ở mức khái niệm; không sao chép mã nguồn hay tài sản trực quan.", "High-level product/UI reference only; no source code or visual assets copied."),
                        badge: "CC BY-NC-SA 4.0 · reference",
                        url: cockpitToolsURL
                    )
                    ReferenceLink(
                        title: "Ducksss / codex-profiles",
                        detail: language.text("Tham khảo ranh giới profile, workspace và dữ liệu cục bộ; không nhập mã nguồn.", "Reference for profile, workspace, and local-state boundaries; no source imported."),
                        badge: "MIT · boundary reference",
                        url: codexProfilesURL
                    )
                    ReferenceLink(
                        title: "vyctorbrzezowski / codex-switchboard",
                        detail: language.text("Tham khảo nguyên tắc chuyển phiên local-first và an toàn shared-auth; triển khai độc lập.", "Reference for local-first switching and shared-auth safety; independently implemented."),
                        badge: "MIT · safety reference",
                        url: codexSwitchboardURL
                    )
                    ReferenceLink(
                        title: "damejan80 / tokentab",
                        detail: language.text("Tham khảo tổng hợp session log và báo cáo token cục bộ; triển khai độc lập.", "Reference for local session-log aggregation and token reports; independently reimplemented."),
                        badge: "MIT · token accounting research",
                        url: tokentabURL
                    )
                    ReferenceLink(
                        title: "getagentseal / codeburn",
                        detail: language.text("Tham khảo cache accounting, subagent sidechain và fallback token tích lũy; triển khai độc lập.", "Reference for cache accounting, subagent sidechains, and cumulative-token fallback; independently reimplemented."),
                        badge: "MIT · token accounting research",
                        url: codeburnURL
                    )
                    ReferenceLink(
                        title: "donvito / agent-monitor",
                        detail: language.text("Tham khảo cây subagent (thread_source / parent_thread_id) và ước lượng USD theo model; triển khai độc lập.", "Reference for subagent hierarchy (thread_source / parent_thread_id) and per-model USD estimates; independently reimplemented."),
                        badge: "MIT · subagent / pricing research",
                        url: agentMonitorURL
                    )
                    ReferenceLink(
                        title: "VibeCafe / @vibe-cafe/vibe-usage",
                        detail: language.text("Nguồn collector và API usage tùy chọn cho thống kê VibeCafe 7 ngày; Codex Roster tích hợp theo endpoint/format công khai và không nhập mã nguồn upstream.", "Optional collector and usage API source for VibeCafe 7-day statistics; Codex Roster integrates against the public endpoint/format without importing upstream source code."),
                        badge: "MIT · usage integration",
                        url: vibeUsageURL
                    )
                    ReferenceLink(
                        title: "codex-resets.com",
                        detail: language.text("API công khai cho trạng thái / lịch sử reset Codex (source of truth cho cam kết & sự kiện); Data from Codex Resets. Không gửi credential hay quota tài khoản.", "Public API for Codex reset status/history (source of truth for commitment & events); Data from Codex Resets. Never sends credentials or account quota."),
                        badge: "Public API · attribution required",
                        url: codexResetsURL
                    )
                    Text(language.text(
                        "Ngoại trừ nền tảng MIT được ghi rõ, Codex Roster không đưa mã nguồn, tài sản, credential hay state của các dự án tham khảo vào ứng dụng. Chi tiết đầy đủ: CREDITS.md.",
                        "Except for the credited MIT foundation, Codex Roster does not incorporate source code, assets, credentials, or state from the reference projects. Full detail: CREDITS.md."
                    ))
                        .foregroundStyle(.secondary)
                }
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, 4)
            }
            linkRow(language.text("Nhãn hiệu OpenAI", "OpenAI trademarks"), label: language.text("Xem hướng dẫn thương hiệu OpenAI", "View OpenAI brand guidelines"), url: openAIBrandURL)
        } header: {
            Text(language.text("Độc lập & nhãn hiệu", "Independence & trademarks"))
        } footer: {
            VStack(alignment: .leading, spacing: 6) {
                Text(language.text(
                    "Codex Roster là ứng dụng macOS độc lập quản lý tài khoản và quota cho Codex; không liên kết hay được OpenAI bảo trợ.",
                    "Codex Roster is an independent macOS app for managing Codex accounts and quota; it is not affiliated with or endorsed by OpenAI."
                ))
                Text(language.text(
                    "“Codex”, “ChatGPT”, “OpenAI” và các nhãn hiệu liên quan thuộc về OpenAI; các tên này chỉ được dùng để mô tả khả năng tương thích của ứng dụng.",
                    "“Codex”, “ChatGPT”, “OpenAI”, and related marks belong to OpenAI; these names are used only to describe app compatibility."
                ))
            }
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.leading)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

private struct ReferenceLink: View {
    let title: String
    let detail: String
    let badge: String
    let url: URL

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .firstTextBaseline) {
                Link(title, destination: url)
                Spacer(minLength: 12)
                Text(badge).foregroundStyle(.secondary)
            }
            Text(detail)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}
