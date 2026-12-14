import SwiftUI

/// What needs doing, what the app did by itself, and usage that the popover has no room for.
/// Account rows live in the popover; quota checks and switches live in the Automation pane.
struct OperationsView: View {
    @EnvironmentObject private var store: AccountStore
    @EnvironmentObject private var language: LanguageStore
    @State private var selection: UUID?

    var body: some View {
        Form {
            Section {
                NextActionBanner(
                    selection: $selection,
                    action: NextAction.resolve(in: store),
                    reloginAll: { accounts in
                        NotificationCenter.default.post(name: .showReloginAccount, object: accounts.map(\.id))
                    }
                )
            }
            accountSection
            activitySection
            OpenAIStatusSection()
            ResetOutlookSection()
            if let history = store.quotaHistory, !history.samples.isEmpty {
                Section { QuotaHistorySparkline(samples: history.samples, height: 56) }
            }
            TokenUsageSections()
        }
        .formStyle(.grouped)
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

    private var accountSection: some View {
        let accounts = store.accounts.filter { !$0.archived }
        let signIn = accounts.filter { $0.triage == .needsAction && $0.requiresLogin }.count
        let banked = accounts.filter(\.restingHasBankedReset).count
        let unverified = accounts.filter(\.hasDeferredAccessTokenRefresh).count
        var figures = [
            (title: language.text("Sẵn sàng chuyển", "Ready to switch"), value: "\(accounts.filter { $0.triage == .ready }.count)"),
            (title: language.text("Đang nghỉ", "Resting"), value: "\(accounts.filter { $0.triage == .resting }.count)"),
        ]
        if signIn > 0 { figures.append((language.text("Cần đăng nhập", "Need sign-in"), "\(signIn)")) }
        if banked > 0 { figures.append((language.text("Có reset dự phòng", "Banked reset"), "\(banked)")) }
        if unverified > 0 { figures.append((language.text("Chưa xác minh", "Unverified"), "\(unverified)")) }
        return Section(language.text("Tài khoản", "Accounts")) { OperationsFigureRow(figures: figures) }
    }

    /// What the app did by itself. Left out while there is nothing to report.
    @ViewBuilder
    private var activitySection: some View {
        let events = activityEvents
        let sessions = store.status?.activity.flatMap { $0.hasSignal ? $0 : nil }
        if !events.isEmpty || sessions != nil {
            Section(language.text("Hoạt động gần đây", "Recent activity")) {
                ForEach(events, id: \.title) { event in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(event.title)
                        Text(event.detail)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                if let sessions { CodexActivityRows(activity: sessions) }
            }
        }
    }

    private var activityEvents: [(title: String, detail: String)] {
        [
            (language.text("Tự tiếp tục phiên", "Resuming sessions"), store.sessionResumeCaption),
            (language.text("Chuyển tài khoản", "Switching accounts"), store.switchPhaseMessage),
            (language.text("Tự chuyển tài khoản", "Automatic switching"), store.autoSwitchState.map(autoSwitchDetail)),
            (language.text("Sao lưu", "Backup"), store.backupStatusMessage),
        ].compactMap { title, detail in detail.map { (title, $0) } }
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
