import SwiftUI

/// Automation and recovery are settings, not status, so they answer to the
/// standard Settings shortcut instead of trailing the Overview scroll.
struct AutomationSettingsView: View {
    @EnvironmentObject private var store: AccountStore
    @EnvironmentObject private var language: LanguageStore
    @State private var confirmingFullBackupRestore = false
    @AppStorage(RosterDisplayPreferences.resetAsClockKey) private var resetAsClock = false
    @AppStorage(RosterDisplayPreferences.menuBarStyleKey) private var menuBarStyle = MenuBarDisplayStyle.dualPercent

    var body: some View {
        Form {
            Section {
                Picker(language.text("Ngôn ngữ", "Language"), selection: $language.preference) {
                    ForEach(LanguagePreference.allCases) { option in
                        Text(option.pickerLabel(in: language.language)).tag(option)
                    }
                }
            } footer: {
                footnote(language.text(
                    "Theo hệ thống: dùng ngôn ngữ ưu tiên trong Cài đặt Hệ thống → Ngôn ngữ & Vùng.",
                    "System: follows Preferred Languages in System Settings → Language & Region."
                ))
            }

            Section {
                Toggle(isOn: Binding(
                    get: { store.autoSwitchWhenExhausted },
                    set: { store.setAutoSwitchWhenExhausted($0) }
                )) {
                    Text(language.text("Tự động chuyển khi hết quota", "Auto-switch when quota is exhausted"))
                    Text(language.text(
                        "Đóng ChatGPT, đổi ~/.codex sang tài khoản còn quota rồi mở lại Desktop.",
                        "Quits ChatGPT, points ~/.codex at an account with quota, then relaunches Desktop."
                    ))
                }
                .disabled(store.isBusyForActions || store.isCheckingAutoSwitch)

                Toggle(isOn: Binding(
                    get: { store.autoResumeSession },
                    set: { store.setAutoResumeSession($0) }
                )) {
                    Text(language.text("Tự tiếp tục hội thoại", "Auto-resume conversations"))
                    Text(language.text(
                        "Chỉ tiếp tục hội thoại dừng vì hết quota trong ~6 giờ qua. Bỏ qua phiên đang chạy, đã xong hoặc bạn tự dừng.",
                        "Continues only conversations stopped by a usage limit in the last ~6 hours. Skips running, finished and manually stopped ones."
                    ))
                }
                .disabled(store.isBusyForActions)

                Toggle(isOn: Binding(
                    get: { store.autoStartUsageWindows },
                    set: { store.setAutoStartUsageWindows($0) }
                )) {
                    Text(language.text("Tự kiểm tra cửa sổ quota đến hạn", "Check due quota windows automatically"))
                    Text(quotaRefreshStatus)
                }
                .disabled(store.isWorking)
            } header: {
                Text(language.text("Tự động hóa", "Automation"))
            } footer: {
                footnote(language.text(
                    "Mở lại Roster bình thường không tự gửi tin. Nếu hàng đợi Codex đang tạm dừng, Roster chỉ tự nhấn Resume khi xác định đúng thread và có quyền Trợ năng (Accessibility).",
                    "An ordinary Roster relaunch never sends messages. For a paused Codex queue, Roster presses Resume only for a verified thread with Accessibility access."
                ))
            }

            Section {
                Toggle(
                    language.text("Mở Codex Roster khi đăng nhập macOS", "Open Codex Roster at login"),
                    isOn: Binding(
                        get: { store.launchAtLoginEnabled },
                        set: { store.setLaunchAtLogin($0) }
                    )
                )
                .disabled(store.isWorking)

                Picker(language.text("Hiển thị trên thanh menu", "Menu bar display"), selection: $menuBarStyle) {
                    ForEach(MenuBarDisplayStyle.allCases) { option in
                        Text(option.title(in: language.language)).tag(option)
                    }
                }

                Toggle(isOn: $resetAsClock) {
                    Text(language.text("Hiện giờ reset thay vì đếm ngược", "Show reset as clock time"))
                    Text(language.text(
                        "Ví dụ 03:20 hoặc mai 01:00 thay vì ↺ 3H.",
                        "e.g. 03:20 or tmrw 01:00 instead of ↺ 3H."
                    ))
                }
            } header: {
                Text(language.text("Giao diện & khởi động", "Appearance & launch"))
            } footer: {
                footnote(language.text(
                    "Bấm trái biểu tượng để mở bảng nhanh, bấm phải để mở menu. ⌃⌥R bật/tắt bảng nhanh, Esc để đóng.",
                    "Left-click the icon for the popover, right-click for the quick menu. ⌃⌥R toggles the popover, Esc closes it."
                ))
            }

            Section {
                LabeledContent(language.text("Kiểm tra quota ngay", "Check quota now")) {
                    HStack(spacing: 8) {
                        if store.autoSwitchWhenExhausted {
                            Button(language.text("Kiểm tra & chuyển", "Check & switch")) {
                                store.runAutoSwitchCheck()
                            }
                        }
                        Button(language.text("Kiểm tra", "Check")) {
                            store.runUsageWindowCheck()
                        }
                    }
                    .disabled(store.isBusyForActions || store.isCheckingAutoSwitch)
                }

                LabeledContent(language.text("Khôi phục", "Recovery")) {
                    HStack(spacing: 8) {
                        Button(language.text("Tài khoản cũ", "Older accounts")) {
                            store.recoverLegacySnapshots()
                        }
                        Button(language.text("Phiên đã sao lưu…", "Saved sessions…")) {
                            confirmingFullBackupRestore = true
                        }
                    }
                    .disabled(store.isWorking)
                }
            } header: {
                Text(language.text("Bảo trì", "Maintenance"))
            } footer: {
                footnote(language.text(
                    "Bản sao lưu đầy đủ được mã hóa bằng khóa Keychain của máy này; giữ 5 bản gần nhất.",
                    "Full backups are encrypted with this Mac's Keychain key; the latest 5 are kept."
                ))
            }
        }
        .formStyle(.grouped)
        .controlSize(.regular)
        .rosterSecondaryContent()
        .confirmationDialog(
            language.text("Khôi phục phiên sao lưu?", "Restore saved sessions?"),
            isPresented: $confirmingFullBackupRestore,
            titleVisibility: .visible
        ) {
            Button(language.text("Khôi phục", "Restore"), role: .destructive) {
                store.restoreLatestFullBackup()
            }
            Button(language.text("Hủy", "Cancel"), role: .cancel) {}
        } message: {
            Text(language.text(
                "Danh sách hiện tại sẽ được thay bằng bản sao tự động gần nhất trên máy này. Hãy lưu lại tài khoản hiện tại trước; không nên kích hoạt ngay các hàng vừa khôi phục khi chưa kiểm tra.",
                "The current list will be replaced by this Mac's latest automatic backup. Save current first; do not activate restored rows blindly."
            ))
        }
    }

    private var quotaRefreshStatus: String {
        if store.isRefreshingQuotaInBackground {
            return language.text("Đang cập nhật quota…", "Updating quota…")
        }
        if let last = store.lastQuotaRefreshAt {
            return language.text(
                "Quét nền, không đăng nhập tài khoản nghỉ. Cập nhật lúc \(last.formatted(date: .omitted, time: .shortened)).",
                "Background scan, never signs into resting accounts. Updated \(last.formatted(date: .omitted, time: .shortened))."
            )
        }
        return language.text(
            "Quét nền, không đăng nhập tài khoản nghỉ.",
            "Background scan, never signs into resting accounts."
        )
    }

    private func footnote(_ text: String) -> some View {
        Text(text)
            .font(RosterSecondaryChrome.caption)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }
}
