import SwiftUI

/// Deep-dive operations panel — diagnostics and actions that the menu bar popover does not show.
/// Intentionally omits the full roster grid and auto-switch toggles (those live in the menu bar popover).
struct OperationsView: View {
    @EnvironmentObject private var store: AccountStore
    @EnvironmentObject private var language: LanguageStore
    @State private var selection: UUID?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: RosterSecondaryChrome.sectionSpacing) {
                header

                nextActionSection

                attentionSummary

                opsStatusSection

                OpenAIStatusCard()

                GlobalResetOutlookCard()

                TokenUsageOverview()
                    .padding(14)
                    .background(RosterSecondaryChrome.cardFill, in: RoundedRectangle(cornerRadius: RosterSecondaryChrome.cardRadius))
            }
            .rosterSecondaryPadding()
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .rosterSecondaryContent()
        .sheet(isPresented: Binding(
            get: { selection != nil },
            set: { if !$0 { selection = nil } }
        )) {
            if let id = selection,
               let account = accountForContextMenuAction(in: store.accounts, capturedID: id) {
                OperationsAccountDetail(account: account)
                    .environmentObject(language)
            } else {
                Text(language.text("Tài khoản không còn trong danh bạ.", "This account is no longer in the roster."))
                    .padding(24)
            }
        }
        .onAppear {
            store.refreshTokenUsage(silently: true)
            store.refreshPublicDataPassively()
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 4) {
            Label(language.text("Vận hành", "Operations"), systemImage: "wrench.and.screwdriver")
                .font(RosterSecondaryChrome.title)
            Text(language.text(
                "Thông tin sâu hơn menu bar: việc nên làm, trạng thái vận hành, dịch vụ, radar reset và token cục bộ.",
                "Deeper than the menu bar popover: recommended actions, ops status, service health, reset radar, and local token use."
            ))
            .font(RosterSecondaryChrome.caption)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var nextActionSection: some View {
        let action = NextAction.resolve(in: store)
        return Group {
            if !action.isAllClear {
                NextActionBanner(
                    selection: $selection,
                    action: action,
                    reloginAll: { accounts in
                        NotificationCenter.default.post(name: .showReloginAccount, object: accounts.map(\.id))
                    }
                )
            } else {
                HStack(spacing: 10) {
                    Image(systemName: "checkmark.seal.fill")
                        .font(RosterSecondaryChrome.iconLarge)
                        .foregroundStyle(PrismTheme.statusOK)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(language.text("Không có việc khẩn", "Nothing urgent"))
                            .font(RosterSecondaryChrome.section)
                        Text(language.text(
                            "Quota và phiên đang ổn. Dùng biểu tượng trên thanh menu để chuyển tài khoản nhanh khi cần.",
                            "Quota and session look fine. Use the menu bar item for quick switches when needed."
                        ))
                        .font(RosterSecondaryChrome.caption)
                        .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                }
                .padding(14)
                .background(PrismTheme.statusOK.opacity(0.10), in: RoundedRectangle(cornerRadius: RosterSecondaryChrome.cardRadius))
            }
        }
    }

    private var attentionSummary: some View {
        let ready = store.accounts.filter { $0.triage == .ready }.count
        let needsLogin = store.accounts.filter { $0.triage == .needsAction && $0.requiresLogin }.count
        let resting = store.accounts.filter { $0.triage == .resting }.count
        let banked = store.accounts.filter(\.restingHasBankedReset).count
        let deferred = store.accounts.filter(\.hasDeferredAccessTokenRefresh).count

        return VStack(alignment: .leading, spacing: RosterSecondaryChrome.blockSpacing) {
            Text(language.text("Tóm tắt danh bạ", "Roster snapshot"))
                .font(RosterSecondaryChrome.section)
            HStack(spacing: 8) {
                opsChip(language.text("Sẵn sàng \(ready)", "Ready \(ready)"), tint: PrismTheme.statusOK)
                opsChip(language.text("Đăng nhập \(needsLogin)", "Login \(needsLogin)"), tint: needsLogin > 0 ? PrismTheme.statusWarn : PrismTheme.labelSecondary)
                opsChip(language.text("Nghỉ \(resting)", "Resting \(resting)"), tint: PrismTheme.titanium)
                if banked > 0 {
                    opsChip(language.text("Dự phòng \(banked)", "Banked \(banked)"), tint: PrismTheme.warning)
                }
                if deferred > 0 {
                    opsChip(language.text("Chưa xác minh \(deferred)", "Unverified \(deferred)"), tint: PrismTheme.textSecondary)
                }
            }
            Text(language.text(
                "Chi tiết từng tài khoản và thanh quota nằm trong bảng điều khiển trên thanh menu — đây chỉ là số liệu tổng.",
                "Per-account details and quota bars live in the menu bar popover — this is a count-only snapshot."
            ))
            .font(RosterSecondaryChrome.footnote)
            .foregroundStyle(.secondary)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RosterSecondaryChrome.cardFill, in: RoundedRectangle(cornerRadius: RosterSecondaryChrome.cardRadius))
    }

    private var opsStatusSection: some View {
        VStack(alignment: .leading, spacing: RosterSecondaryChrome.blockSpacing) {
            Text(language.text("Trạng thái vận hành", "Ops status"))
                .font(RosterSecondaryChrome.section)

            if let resume = store.sessionResumeCaption {
                opsStatusRow(
                    icon: "arrow.uturn.backward.circle",
                    title: language.text("Tự tiếp tục", "Auto-resume"),
                    detail: resume
                )
            }
            if let phase = store.switchPhaseMessage {
                opsStatusRow(
                    icon: "arrow.left.arrow.right.circle",
                    title: language.text("Chuyển phiên", "Account switch"),
                    detail: phase
                )
            }
            if let auto = store.autoSwitchState {
                opsStatusRow(
                    icon: "bolt.horizontal.circle",
                    title: language.text("Tự chuyển", "Auto-switch"),
                    detail: autoSwitchDetail(auto)
                )
            }
            if let backup = store.backupStatusMessage {
                opsStatusRow(
                    icon: "externaldrive.badge.timemachine",
                    title: language.text("Sao lưu", "Backup"),
                    detail: backup
                )
            }
            if let last = store.lastQuotaRefreshAt {
                opsStatusRow(
                    icon: "clock.arrow.circlepath",
                    title: language.text("Quota gần nhất", "Last quota refresh"),
                    detail: last.formatted(date: .abbreviated, time: .shortened)
                )
            }
            if store.sessionResumeCaption == nil,
               store.switchPhaseMessage == nil,
               store.autoSwitchState == nil,
               store.backupStatusMessage == nil,
               store.lastQuotaRefreshAt == nil {
                Text(language.text(
                    "Chưa có sự kiện vận hành gần đây.",
                    "No recent operations events."
                ))
                .font(RosterSecondaryChrome.caption)
                .foregroundStyle(.secondary)
            }

            HStack(spacing: 8) {
                Button {
                    store.runUsageWindowCheck()
                } label: {
                    HStack(spacing: 5) {
                        if store.isWorking || store.isBusyForActions {
                            ProgressView().controlSize(.mini)
                        }
                        Text(language.text("Kiểm tra ngay", "Run refresh check"))
                    }
                }
                .controlSize(.small)
                .disabled(store.isBusyForActions || store.isCheckingAutoSwitch)

                if store.autoSwitchWhenExhausted {
                    Button {
                        store.runAutoSwitchCheck()
                    } label: {
                        HStack(spacing: 5) {
                            if store.isCheckingAutoSwitch {
                                ProgressView().controlSize(.mini)
                            }
                            Text(language.text("Kiểm tra & chuyển", "Check & switch"))
                        }
                    }
                    .controlSize(.small)
                    .disabled(store.isBusyForActions || store.isCheckingAutoSwitch)
                }
                Spacer()
            }
            .padding(.top, 4)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RosterSecondaryChrome.cardFill, in: RoundedRectangle(cornerRadius: RosterSecondaryChrome.cardRadius))
    }

    private func opsChip(_ text: String, tint: Color) -> some View {
        Text(text)
            .font(RosterSecondaryChrome.footnote.weight(.semibold))
            .foregroundStyle(tint)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(tint.opacity(0.12), in: Capsule())
    }

    private func opsStatusRow(icon: String, title: String, detail: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: icon)
                .font(RosterSecondaryChrome.body)
                .foregroundStyle(PrismTheme.accent)
                .frame(width: 18)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(RosterSecondaryChrome.caption.weight(.semibold))
                Text(detail)
                    .font(RosterSecondaryChrome.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
    }

    private func autoSwitchDetail(_ state: AutoSwitchState) -> String {
        switch state {
        case .waitingForLogin:
            language.text("Tạm dừng khi đang đăng nhập", "Paused while signing in")
        case .allAccountsExhausted:
            language.text("Tất cả tài khoản hết quota — đang chờ phục hồi", "All accounts exhausted — waiting for recovery")
        case .bankedResetAvailable(let account, let count, let isActive):
            bankedResetDetail(account: account, count: count, isActive: isActive)
        case .closingDesktop:
            language.text("Đang đóng ChatGPT/Codex…", "Closing ChatGPT/Codex…")
        case .switchingAccount:
            language.text("Đang chuyển phiên ~/.codex…", "Switching ~/.codex session…")
        case .relaunchingDesktop:
            language.text("Đang mở lại ChatGPT…", "Relaunching ChatGPT…")
        case .desktopRelaunchFailed:
            language.text("Đã chuyển phiên nhưng mở lại ChatGPT thất bại", "Session switched but ChatGPT relaunch failed")
        case .waitingForProcesses:
            language.text("Cần đóng ChatGPT thủ công rồi thử lại", "Quit ChatGPT manually, then retry")
        case .switched(let name):
            language.text("Đã chuyển sang \(name)", "Switched to \(name)")
        case .checkFailed:
            language.text("Lần kiểm tra gần nhất thất bại", "Last check failed")
        case .generationInProgress:
            language.text("Chờ Codex hết tạo phản hồi", "Waiting for Codex generation to finish")
        }
    }

    private func bankedResetDetail(account: String, count: Int, isActive: Bool) -> String {
        let matched = store.accounts.first {
            $0.displayName == account || $0.email == account
        }
        let advice = RedeemResetAdvice.evaluate(
            fiveHour: matched?.usage?.fiveHour,
            weekly: matched?.usage?.weekly,
            banked: matched?.usage?.bankedResets
        )
        let base: String
        if isActive {
            base = language.text(
                "\(account) còn \(count) banked reset (đang active)",
                "\(account) has \(count) banked reset (currently active)"
            )
        } else {
            base = language.text(
                "\(account) còn \(count) banked reset chưa redeem",
                "\(account) has \(count) unredeemed banked reset"
            )
        }
        switch advice {
        case .waitForNatural:
            return base + " · " + language.text(
                "nên chờ reset tự nhiên nếu còn ≤2 giờ",
                "prefer waiting if natural reset is ≤2h away"
            )
        case .redeemBeforeExpiry:
            return base + " · " + language.text(
                "nên redeem trước khi hết hạn",
                "redeem before expiry"
            )
        case .redeemNow:
            return base
        }
    }
}

private struct OperationsAccountDetail: View {
    @EnvironmentObject private var language: LanguageStore
    @Environment(\.dismiss) private var dismiss
    let account: SavedAccount

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(account.displayName).font(RosterSecondaryChrome.title)
            HStack {
                Text(account.email).textSelection(.enabled)
                CopyEmailButton(email: account.email)
            }
            if let plan = account.planLabel { Text(plan).foregroundStyle(.secondary) }
            if let workspace = account.displayWorkspaceBadge {
                Label(workspace, systemImage: "building.2")
                    .font(RosterSecondaryChrome.callout)
                    .foregroundStyle(.secondary)
            }
            if account.archived {
                Label(language.text("Đã cất", "Archived"), systemImage: "archivebox")
            }
            Text(account.usageStatus(in: language.language))
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
            PrismDualChamberGauge(fiveHour: account.usage?.fiveHour, weekly: account.usage?.weekly)
            HStack {
                Spacer()
                Button(language.text("Đóng", "Close")) { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }
        }
        .padding(24)
        .frame(width: RosterSecondaryChrome.sheetWidth)
    }
}
