import SwiftUI

/// A switch with one line on what it changes.
private struct SettingToggle: View {
    let title: String
    let detail: String
    let isOn: Bool
    let set: @MainActor @Sendable (Bool) -> Void

    var body: some View {
        // Wrapped in a closure: Swift 6.3 crashes converting the stored function itself.
        Toggle(isOn: Binding(get: { isOn }, set: { set($0) })) {
            Text(title)
            Text(detail)
        }
        .toggleStyle(.switch)
    }
}

struct GeneralSettingsPane: View {
    @EnvironmentObject private var store: AccountStore
    @EnvironmentObject private var language: LanguageStore

    var body: some View {
        Form {
            Section {
                Picker(selection: $language.preference) {
                    ForEach(LanguagePreference.allCases) { option in
                        Text(option.pickerLabel(in: language.language)).tag(option)
                    }
                } label: {
                    Text(language.text("Ngôn ngữ", "Language"))
                }
            }
            Section {
                SettingToggle(
                    title: language.text("Mở khi đăng nhập", "Open at login"),
                    detail: language.text(
                        "Codex Roster chạy sẵn trên thanh menu khi bạn vào macOS.",
                        "Codex Roster is in the menu bar as soon as you sign in to macOS."
                    ),
                    isOn: store.launchAtLoginEnabled,
                    set: { store.setLaunchAtLogin($0) }
                )
                .disabled(store.isWorking)
            }
            Section(language.text("Phím tắt", "Shortcuts")) {
                LabeledContent(language.text("Mở hoặc đóng Codex Roster", "Show or hide Codex Roster"), value: "⌃⌥R")
                LabeledContent(language.text("Chuyển sang tài khoản trong danh sách", "Switch to a listed account"), value: "1–9")
                LabeledContent(language.text("Tìm tài khoản", "Search accounts"), value: "⌘F")
                LabeledContent(language.text("Giữ cửa sổ luôn mở", "Keep the window open"), value: "⌘P")
            }
        }
        .formStyle(.grouped)
    }
}

struct MenuBarSettingsPane: View {
    @EnvironmentObject private var store: AccountStore
    @EnvironmentObject private var language: LanguageStore
    @AppStorage(RosterDisplayPreferences.resetAsClockKey) private var resetAsClock = false
    @AppStorage(RosterDisplayPreferences.menuBarStyleKey) private var menuBarStyle = MenuBarDisplayStyle.dualPercent

    private func preview(_ style: MenuBarDisplayStyle) -> MenuBarStatusFormatter.Output {
        let active = store.accounts.first { $0.isActive && !$0.archived }
        let emptyAt = QuotaTimeline.emptyDate(active: active, forecast: store.quotaForecast, now: .now)
        return MenuBarStatusFormatter.format(
            snapshot: MenuBarQuotaSnapshot(codex: active, emptyAt: emptyAt),
            style: style,
            openAIIssue: store.openAIStatus?.isOperational == false,
            resetAsClock: resetAsClock,
            language: language.language
        )
    }

    var body: some View {
        Form {
            Section {
                ForEach(MenuBarDisplayStyle.allCases) { style in
                    styleRow(style)
                }
            } header: {
                Text(language.text("Hiển thị cạnh đồng hồ", "Shown next to the clock"))
            } footer: {
                Text(language.text(
                    "Năm cột là quota còn lại trong năm giờ tới. Cột bật cao là lúc quota reset.",
                    "The five bars are the quota left over the next five hours. A bar jumps up when quota resets."
                ))
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            Section {
                Picker(selection: $resetAsClock) {
                    Text(language.text("Theo giờ, như 13:20", "As a time, like 1:20 PM")).tag(true)
                    Text(language.text("Đếm ngược, như 2h", "As a countdown, like 2h")).tag(false)
                } label: {
                    Text(language.text("Khi hết quota, báo lúc có lại", "When quota is out, show its return"))
                }
            }
        }
        .formStyle(.grouped)
    }

    private func styleRow(_ style: MenuBarDisplayStyle) -> some View {
        let isSelected = menuBarStyle == style
        return Button {
            menuBarStyle = style
        } label: {
            HStack(spacing: 8) {
                Image(systemName: isSelected ? "largecircle.fill.circle" : "circle")
                    .foregroundStyle(isSelected ? TimelinePalette.quota : Color.secondary)
                Text(style.title(in: language.language))
                Spacer(minLength: 12)
                MenuBarStatusPreview(output: preview(style))
                    .padding(.horizontal, 8)
                    .frame(height: 24)
                    .background(RoundedRectangle(cornerRadius: 5).fill(Color(nsColor: .quaternarySystemFill)))
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

struct AutomationSettingsPane: View {
    @EnvironmentObject private var store: AccountStore
    @EnvironmentObject private var language: LanguageStore
    @State private var canPressResume = CodexComposerPlay.isTrusted

    var body: some View {
        Form {
            Section(language.text("Khi hết quota", "When quota runs out")) {
                SettingToggle(
                    title: language.text("Tự chuyển tài khoản", "Switch accounts automatically"),
                    detail: language.text(
                        "Chuyển sang tài khoản còn quota rồi mở lại ChatGPT.",
                        "Moves to an account with quota, then reopens ChatGPT."
                    ),
                    isOn: store.autoSwitchWhenExhausted,
                    set: { store.setAutoSwitchWhenExhausted($0) }
                )
                .disabled(store.isBusyForActions || store.isCheckingAutoSwitch)
                SettingToggle(
                    title: language.text("Tự tiếp tục phiên", "Resume sessions automatically"),
                    detail: language.text(
                        "Chạy tiếp các cuộc trò chuyện bị dừng trong khoảng 6 giờ gần nhất.",
                        "Continues conversations stopped within about the last 6 hours."
                    ),
                    isOn: store.autoResumeSession,
                    set: { store.setAutoResumeSession($0) }
                )
                .disabled(store.isBusyForActions)
                if store.autoResumeSession { accessibilityRow }
            }
            Section(language.text("Kiểm tra quota", "Quota checks")) {
                SettingToggle(
                    title: language.text("Kiểm tra khi quota đến giờ reset", "Check when quota is due to reset"),
                    detail: language.text(
                        "Chạy nền và không đăng nhập vào tài khoản đang nghỉ.",
                        "Runs in the background and never signs in to resting accounts."
                    ),
                    isOn: store.autoStartUsageWindows,
                    set: { store.setAutoStartUsageWindows($0) }
                )
                .disabled(store.isWorking)
                LabeledContent {
                    Button(language.text("Kiểm tra ngay", "Check now")) { store.runUsageWindowCheck() }
                        .disabled(store.isBusyForActions || store.isCheckingAutoSwitch)
                } label: {
                    Text(language.text("Lần cập nhật gần nhất", "Last update"))
                    Text(lastUpdate)
                }
                if store.autoSwitchWhenExhausted {
                    LabeledContent {
                        Button(language.text("Kiểm tra và chuyển", "Check and switch")) { store.runAutoSwitchCheck() }
                            .disabled(store.isBusyForActions || store.isCheckingAutoSwitch)
                    } label: {
                        Text(language.text("Tự chuyển", "Automatic switching"))
                        Text(language.text(
                            "Kiểm tra ngay và chuyển nếu tài khoản đang dùng đã hết quota.",
                            "Checks now and switches if the account in use is out of quota."
                        ))
                    }
                }
            }
        }
        .formStyle(.grouped)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            canPressResume = CodexComposerPlay.isTrusted
        }
    }

    private var lastUpdate: String {
        if store.isRefreshingQuotaInBackground { return language.text("Đang cập nhật…", "Updating…") }
        guard let date = store.lastQuotaRefreshAt else { return language.text("Chưa có", "None yet") }
        return ResetClockFormat.compact(date, asClock: true, language: language.language)
    }

    private var accessibilityRow: some View {
        LabeledContent {
            if canPressResume {
                Label(language.text("Đã cấp", "Allowed"), systemImage: "checkmark")
                    .foregroundStyle(.secondary)
            } else {
                Button(language.text("Mở Cài đặt hệ thống", "Open System Settings")) {
                    CodexComposerPlay.openAccessibilitySettings()
                }
            }
        } label: {
            Text(language.text("Quyền Trợ năng", "Accessibility access"))
            Text(canPressResume
                ? language.text("Codex Roster có thể bấm Resume giúp bạn.", "Codex Roster can press Resume for you.")
                : language.text(
                    "Cần quyền này để bấm Resume. Nếu vừa cập nhật app, hãy tắt rồi bật lại quyền.",
                    "Needed to press Resume. If you just updated the app, turn the access off and on again."
                ))
        }
    }
}

struct BackupSettingsPane: View {
    @EnvironmentObject private var store: AccountStore
    @EnvironmentObject private var language: LanguageStore
    @Binding var operation: BackupOperation
    @State private var confirmingRestore = false

    var body: some View {
        Form {
            BackupTransferSection(operation: $operation)
            Section {
                LabeledContent {
                    Button(language.text("Khôi phục…", "Restore…")) { confirmingRestore = true }
                } label: {
                    Text(language.text("Bản sao tự động gần nhất", "Latest automatic backup"))
                    Text(language.text(
                        "Thay danh sách hiện tại. Máy này giữ tối đa 5 bản, mã hóa bằng Keychain.",
                        "Replaces the current list. This Mac keeps up to 5, encrypted with Keychain."
                    ))
                }
                LabeledContent {
                    Button(language.text("Tìm lại", "Recover")) { store.recoverLegacySnapshots() }
                } label: {
                    Text(language.text("Tài khoản từ phiên bản cũ", "Accounts from older versions"))
                    Text(language.text(
                        "Thêm lại tài khoản mà bản Codex Roster trước đã lưu.",
                        "Adds back accounts saved by earlier versions of Codex Roster."
                    ))
                }
            } header: {
                Text(language.text("Trên máy này", "On this Mac"))
            }
            .disabled(store.isWorking)
        }
        .formStyle(.grouped)
        .confirmationDialog(
            language.text("Khôi phục bản sao tự động gần nhất?", "Restore the latest automatic backup?"),
            isPresented: $confirmingRestore,
            titleVisibility: .visible
        ) {
            Button(language.text("Khôi phục", "Restore"), role: .destructive) { store.restoreLatestFullBackup() }
            Button(language.text("Hủy", "Cancel"), role: .cancel) {}
        } message: {
            Text(language.text(
                "Danh sách hiện tại sẽ được thay bằng bản sao tự động gần nhất trên máy này. Hãy lưu lại tài khoản hiện tại trước; không nên kích hoạt ngay các hàng vừa khôi phục khi chưa kiểm tra.",
                "The current list will be replaced by this Mac's latest automatic backup. Save current first; do not activate restored rows blindly."
            ))
        }
    }
}
