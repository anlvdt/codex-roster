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
        ScrollView {
            VStack(alignment: .leading, spacing: RosterSecondaryChrome.sectionSpacing) {
                Label(language.text("Cài đặt", "Settings"), systemImage: "gearshape.2")
                    .font(RosterSecondaryChrome.title)

                LanguagePreferencePicker()
                    .padding(14)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(
                        RosterSecondaryChrome.cardFill,
                        in: RoundedRectangle(cornerRadius: RosterSecondaryChrome.cardRadius)
                    )

                settingsSection(
                    title: language.text("Tự động hóa", "Automation"),
                    caption: language.text(
                        "Thanh menu giữ quota và chuyển nhanh; phần này chỉ bật/tắt hành vi nền.",
                        "The menu bar owns quota and quick-switch; this panel only toggles background behavior."
                    )
                ) {
                    Toggle(
                        language.text(
                            "Tự động kiểm tra cửa sổ quota đến hạn",
                            "Automatically check due quota windows"
                        ),
                        isOn: Binding(
                            get: { store.autoStartUsageWindows },
                            set: { store.setAutoStartUsageWindows($0) }
                        )
                    )
                    .disabled(store.isWorking)
                    Text(language.text(
                        "Quét nền các cửa sổ tuần đã đến hạn — không đăng nhập tài khoản nghỉ.",
                        "Background scan of due weekly windows — does not sign into resting accounts."
                    ))
                    .font(RosterSecondaryChrome.caption)
                    .foregroundStyle(.secondary)

                    if store.isRefreshingQuotaInBackground {
                        HStack(spacing: 6) {
                            ProgressView().controlSize(.small)
                            Text(language.text("Đang cập nhật quota…", "Updating quota…"))
                        }
                        .font(RosterSecondaryChrome.caption)
                        .foregroundStyle(.secondary)
                    } else if let lastQuotaRefreshAt = store.lastQuotaRefreshAt {
                        Text(language.text(
                            "Đã cập nhật \(lastQuotaRefreshAt.formatted(date: .omitted, time: .shortened))",
                            "Updated \(lastQuotaRefreshAt.formatted(date: .omitted, time: .shortened))"
                        ))
                        .font(RosterSecondaryChrome.caption)
                        .foregroundStyle(.secondary)
                    }

                    Toggle(
                        language.text(
                            "Tự động chuyển khi hết quota",
                            "Auto-switch when quota is exhausted"
                        ),
                        isOn: Binding(
                            get: { store.autoSwitchWhenExhausted },
                            set: { store.setAutoSwitchWhenExhausted($0) }
                        )
                    )
                    .disabled(store.isBusyForActions || store.isCheckingAutoSwitch)
                    Text(language.text(
                        "Hết quota → đóng ChatGPT → đổi ~/.codex → mở lại Desktop. Chi tiết xem Vận hành.",
                        "Exhausted → quit ChatGPT → switch ~/.codex → relaunch Desktop. See Operations for details."
                    ))
                    .font(RosterSecondaryChrome.caption)
                    .foregroundStyle(.secondary)

                    Toggle(
                        language.text("Tự khôi phục phiên (Auto-resume)", "Auto-resume session"),
                        isOn: Binding(
                            get: { store.autoResumeSession },
                            set: { store.setAutoResumeSession($0) }
                        )
                    )
                    .disabled(store.isBusyForActions)
                    Text(language.text(
                        "Sau khi tự chuyển tài khoản hoặc quota phục hồi: tiếp tục cuộc hội thoại bị usage-limit / interrupt trong ~6 giờ (kể cả turn đang chạy lúc đổi account). Roster gọi `codex queue --resume`, rồi bấm Resume trên Desktop khi daemon không lấy được writer. Cần quyền Accessibility (mỗi lần rebuild app có thể phải cấp lại trong System Settings › Privacy › Accessibility). Nếu chưa cấp, bấm Resume trong Codex.",
                        "After auto-switch or quota recovery: continue usage-limit / interrupt conversations within ~6 hours (including in-flight turns aborted by the switch). Roster runs `codex queue --resume`, then presses Desktop Resume when the daemon cannot take the writer. Accessibility is required (re-grant after app rebuilds in System Settings › Privacy › Accessibility). Until then, press Resume in Codex."
                    ))
                    .font(RosterSecondaryChrome.caption)
                    .foregroundStyle(.secondary)
                }

                settingsSection(
                    title: language.text("Giao diện & khởi động", "Appearance & launch"),
                    caption: nil
                ) {
                    Toggle(
                        language.text(
                            "Mở Codex Roster khi đăng nhập macOS",
                            "Open Codex Roster at login"
                        ),
                        isOn: Binding(
                            get: { store.launchAtLoginEnabled },
                            set: { store.setLaunchAtLogin($0) }
                        )
                    )
                    .disabled(store.isWorking)
                    VStack(alignment: .leading, spacing: 6) {
                        Text(language.text(
                            "Hiển thị trên thanh menu",
                            "Menu bar display"
                        ))
                        .font(RosterSecondaryChrome.callout.weight(.medium))
                        Picker(selection: $menuBarStyle) {
                            ForEach(MenuBarDisplayStyle.allCases) { option in
                                Text(option.title(in: language.language)).tag(option)
                            }
                        } label: {
                            EmptyView()
                        }
                        .labelsHidden()
                        .pickerStyle(.segmented)
                        Text(language.text(
                            "Bấm chuột trái để mở bảng điều khiển, chuột phải để mở menu nhanh · ⌃⌥R để bật/tắt, Esc để đóng.",
                            "Left-click opens the popover, right-click opens the quick menu · ⌃⌥R to toggle, Esc to close."
                        ))
                        .font(RosterSecondaryChrome.caption)
                        .foregroundStyle(.secondary)
                    }

                    Toggle(
                        language.text(
                            "Hiện giờ reset (thay vì đếm ngược)",
                            "Show reset as clock time (instead of countdown)"
                        ),
                        isOn: $resetAsClock
                    )
                    Text(language.text(
                        "Ví dụ 03:20 hoặc mai 01:00 trên thanh menu thay vì ↺ 3H.",
                        "e.g. 03:20 or tmrw 01:00 in the menu bar instead of ↺ 3H."
                    ))
                    .font(RosterSecondaryChrome.caption)
                    .foregroundStyle(.secondary)
                }

                settingsSection(
                    title: language.text("Bảo trì", "Maintenance"),
                    caption: language.text(
                        "Sao lưu đầy đủ được mã hóa bằng Keychain máy này (tối đa 5 bản).",
                        "Full backups are encrypted with this Mac's Keychain key (keeps 5)."
                    )
                ) {
                    HStack {
                        Button(language.text("Kiểm tra ngay", "Run refresh check now")) {
                            store.runUsageWindowCheck()
                        }
                        .disabled(store.isBusyForActions || store.isCheckingAutoSwitch)
                        if store.autoSwitchWhenExhausted {
                            Button(language.text("Kiểm tra & chuyển", "Check & switch")) {
                                store.runAutoSwitchCheck()
                            }
                            .disabled(store.isBusyForActions || store.isCheckingAutoSwitch)
                        }
                        Spacer()
                    }
                    .controlSize(.small)

                    HStack {
                        Button(language.text("Khôi phục tài khoản cũ", "Recover older accounts")) {
                            store.recoverLegacySnapshots()
                        }
                        .disabled(store.isWorking)
                        Button(language.text("Khôi phục phiên sao lưu", "Restore saved sessions")) {
                            confirmingFullBackupRestore = true
                        }
                        .disabled(store.isWorking)
                        Spacer()
                    }
                    .controlSize(.small)
                }
            }
            .rosterSecondaryPadding()
            .frame(maxWidth: .infinity, alignment: .leading)
        }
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

    @ViewBuilder
    private func settingsSection<Content: View>(
        title: String,
        caption: String?,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: RosterSecondaryChrome.blockSpacing) {
            Text(title)
                .font(RosterSecondaryChrome.section)
            if let caption {
                Text(caption)
                    .font(RosterSecondaryChrome.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            content()
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RosterSecondaryChrome.cardFill,
            in: RoundedRectangle(cornerRadius: RosterSecondaryChrome.cardRadius)
        )
    }
}
