import SwiftUI

/// Displayed account slice for the menu-bar popover switchboard.
struct MenuBarDisplayedRoster {
    let accounts: [SavedAccount]
    let sectionCounts: [Int]

    init(accounts: [SavedAccount], filter: RosterListFilter, searchQuery: String = "") {
        let base = accounts.filter { filter.matches($0) }
        let trimmed = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if trimmed.isEmpty {
            self.accounts = base
        } else {
            self.accounts = base.filter { account in
                account.displayName.lowercased().contains(trimmed)
                    || account.email.lowercased().contains(trimmed)
                    || (account.planLabel?.lowercased().contains(trimmed) ?? false)
                    || (account.workspaceName?.lowercased().contains(trimmed) ?? false)
                    || (account.customLabel?.lowercased().contains(trimmed) ?? false)
            }
        }
        sectionCounts = MenuBarRosterLayout.planSectionAccountCounts(from: self.accounts)
    }
}

/// There is exactly one update action per menu state. Busy states are status-only.
enum RosterUpdateMenuAction: Equatable {
    case check
    case install
    case none

    static func resolve(_ state: GitHubUpdater.State) -> Self {
        switch state {
        case .available: .install
        case .checking, .downloading, .installing: .none
        default: .check
        }
    }
}

/// Native macOS Menu Bar Popover Deck for Codex Roster.
/// Adaptive Light/Dark surface: compact 1-column (480pt) or expanded 2-column (780pt).
struct PrismQuickSwitchDeck: View {
    @Binding var rosterFilter: RosterListFilter
    @EnvironmentObject private var store: AccountStore
    @EnvironmentObject private var language: LanguageStore
    @EnvironmentObject private var updater: GitHubUpdater
    @Environment(\.openURL) private var openURL
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @AppStorage("codex_roster_menubar_pinned_live") private var isPinnedLive = false
    @AppStorage(MenuBarRosterLayout.rosterExpandedKey) private var isRosterExpanded = false
    @State private var pendingUpdateInstall: GitHubUpdater.Update?
    @State private var justSwitchedID: UUID? = nil
    @State private var isSearchVisible = false
    @State private var searchQuery = ""
    @FocusState private var isSearchFocused: Bool

    var openSettings: () -> Void = {}
    var openOperations: () -> Void = {}
    var openAddAccountFlow: () -> Void = {}
    /// Must receive the clicked row's account ID — never pick "first requiresLogin".
    var openReloginFlow: (UUID) -> Void = { _ in }
    var openBackupFlow: (BackupOperation) -> Void = { _ in }
    var openEditAccount: (SavedAccount) -> Void = { _ in }
    var openAbout: () -> Void = {}

    private var quotaRunway: QuotaRunway? {
        guard let forecast = store.quotaForecast?.fiveHour,
              forecast.confidence != "low",
              let timeToEmpty = forecast.timeToEmptyMinutes,
              let resetAt = activeAccount?.usage?.fiveHour?.resetAt.value
        else { return nil }
        let minutesUntilReset = resetAt.timeIntervalSinceNow / 60
        guard minutesUntilReset > 0 else { return nil }
        return QuotaRunway(
            minutesToEmpty: timeToEmpty,
            minutesUntilReset: minutesUntilReset,
            confidence: forecast.confidence
        )
    }

    private var quotaForecastLine: String? {
        guard let forecast = store.quotaForecast else { return nil }
        let vietnamese = language.language == .vietnamese
        let five = forecast.fiveHour.flatMap {
            $0.confidence == "low" ? nil : $0.summary(vietnamese: vietnamese)
        }
        let week = forecast.weekly.flatMap {
            $0.confidence == "low" ? nil : $0.summary(vietnamese: vietnamese)
        }
        return five ?? week
    }

    private var activeAccount: SavedAccount? {
        store.accounts.first { $0.isActive && !$0.archived }
    }

    private var activeSearchQuery: String {
        isSearchVisible ? searchQuery : ""
    }

    private var filteredAccounts: [SavedAccount] {
        let matching = MenuBarDisplayedRoster(
            accounts: store.accounts,
            filter: rosterFilter,
            searchQuery: activeSearchQuery
        ).accounts
        return store.sortedAccounts(matching)
    }

    private var rosterSectionCounts: [Int] {
        MenuBarDisplayedRoster(
            accounts: store.accounts,
            filter: rosterFilter,
            searchQuery: activeSearchQuery
        ).sectionCounts
    }

    private var rosterColumnCount: Int {
        MenuBarRosterLayout.columnCount(expanded: isRosterExpanded)
    }

    private var rosterGridHeight: CGFloat {
        MenuBarRosterLayout.rosterGridHeight(
            sectionCounts: rosterSectionCounts,
            expanded: isRosterExpanded
        )
    }

    private var rosterNeedsScroll: Bool {
        MenuBarRosterLayout.needsRosterScroll(
            sectionCounts: rosterSectionCounts,
            expanded: isRosterExpanded
        )
    }

    private var orderedRosterAccounts: [SavedAccount] {
        let grouped = Dictionary(grouping: filteredAccounts, by: \.planGroupKey)
        return ["pro", "plus", "business", "team", "enterprise", "edu", "other", "free"].flatMap {
            store.sortedAccounts(grouped[$0] ?? [])
        }
    }

    private var switchableShortcutMap: [UUID: Int] {
        var map: [UUID: Int] = [:]
        var nextShortcut = 1
        for account in orderedRosterAccounts {
            let canSwitch = account.isUsableForSwitch || account.restingHasBankedReset
            if !account.archived && !account.isActive && canSwitch && !account.requiresLogin && !account.usageErrorBlocksActivation {
                if nextShortcut <= 9 {
                    map[account.id] = nextShortcut
                    nextShortcut += 1
                }
            }
        }
        return map
    }

    private var readyCandidates: [SavedAccount] {
        store.sortedAccounts(store.accounts.filter { $0.triage == .ready })
    }

    private var nextActionCaption: String? {
        if let resume = store.sessionResumeCaption {
            return resume
        }
        return NextAction.resolve(in: store).compactCaption(language: language)
    }

    private var hasNextActionCaption: Bool { nextActionCaption != nil }

    private var deckWidth: CGFloat {
        MenuBarRosterLayout.popoverWidth(expanded: isRosterExpanded)
    }

    private var deckHeight: CGFloat {
        let searchExtra: CGFloat = isSearchVisible ? 34 : 0
        return MenuBarRosterLayout.deckHeight(
            sectionCounts: rosterSectionCounts,
            expanded: isRosterExpanded,
            hasNextActionCaption: hasNextActionCaption,
            hasQuotaRunway: quotaRunway != nil
        ) + searchExtra
    }

    private func toggleSearch() {
        let show = !isSearchVisible
        let update = {
            isSearchVisible = show
            if !show {
                searchQuery = ""
                isSearchFocused = false
            }
        }
        if reduceMotion {
            update()
        } else {
            withAnimation(PrismTheme.snapSpring, update)
        }
        if show {
            DispatchQueue.main.async {
                isSearchFocused = true
            }
        }
    }

    var body: some View {
        VStack(spacing: MenuBarRosterLayout.deckSectionSpacing) {
            activeAccountCard
            automationAndTelemetryStrip

            if let caption = nextActionCaption {
                nextActionCaptionRow(caption)
                    .layoutPriority(1)
            }

            lowerSwitchboardDeck
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)

            footerBar
                .layoutPriority(1)
        }
        .padding(.horizontal, MenuBarRosterLayout.deckHorizontalInset)
        .padding(.top, MenuBarRosterLayout.deckTopInset)
        .padding(.bottom, MenuBarRosterLayout.deckBottomInset)
        .frame(width: deckWidth, height: deckHeight, alignment: .top)
        .animation(reduceMotion ? nil : PrismTheme.snapSpring, value: isRosterExpanded)
        .animation(reduceMotion ? nil : PrismTheme.snapSpring, value: isSearchVisible)
        .animation(reduceMotion ? nil : PrismTheme.snapSpring, value: filteredAccounts.count)
        .animation(reduceMotion ? nil : PrismTheme.snapSpring, value: hasNextActionCaption)
        .confirmationDialog(
            language.text("Cài bản cập nhật?", "Install update?"),
            isPresented: Binding(
                get: { pendingUpdateInstall != nil },
                set: { if !$0 { pendingUpdateInstall = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button(language.text("Cài và mở lại", "Install and relaunch"), role: .destructive) {
                pendingUpdateInstall = nil
                updater.installAvailableUpdate()
            }
            Button(language.text("Hủy", "Cancel"), role: .cancel) { pendingUpdateInstall = nil }
        } message: {
            Text(language.text(
                "Codex Roster \(pendingUpdateInstall?.version ?? "") sẽ được tải và thay thế bản đang chạy.",
                "Codex Roster \(pendingUpdateInstall?.version ?? "") will be downloaded and replace the running app."
            ))
        }
        .onAppear {
            store.refreshResetOutlook(silently: true)
            store.refreshResetTimeline(silently: true)
            store.refreshResetJuice(silently: true)
        }
    }

    // MARK: - 1. Active Account Header & Quota Card
    private var activeAccountCard: some View {
        let activePercent = activeAccount?.usage?.fiveHour?.displayRemainingPercent
        return VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .center, spacing: 9) {
                Text(String((activeAccount?.displayName ?? "C").prefix(1)).uppercased())
                    .font(.system(size: 13.5, weight: .bold, design: .rounded))
                    .foregroundStyle(PrismTheme.quotaTextTint(percent: activePercent))
                    .frame(width: 32, height: 32)
                    .background(Circle().fill(PrismTheme.quotaTint(percent: activePercent).opacity(0.16)))

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 5) {
                        Text(activeAccount?.displayName ?? language.text("Chưa chọn phiên", "No session"))
                            .font(.system(size: 14.5, weight: .semibold))
                            .foregroundStyle(PrismTheme.popoverTextPrimary)
                            .lineLimit(1)
                            .layoutPriority(1)
                        if hasIdentityChips {
                            identityChipsRow
                        }
                    }

                    HStack(spacing: 4) {
                        Text(activeAccount?.email ?? "—")
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        if let email = activeAccount?.email, !email.isEmpty {
                            CopyEmailButton(email: email, iconSize: 10.5)
                        }
                    }
                }

                Spacer(minLength: 4)
                headerActionsRow
            }

            PrismDualChamberGauge(
                fiveHour: activeAccount?.usage?.fiveHour,
                weekly: activeAccount?.usage?.weekly,
                showLabels: true,
                compact: true,
                primaryLabel: activeAccount?.usage?.primaryWindowLabel,
                showsWeekly: activeAccount?.usage?.showsWeeklyWindow ?? true
            )
            .frame(maxWidth: .infinity, alignment: .leading)

            HStack(spacing: 8) {
                QuotaFreshnessLabel(fetchedAt: activeAccount?.usage?.fetchedAt?.value)
                Spacer(minLength: 4)
                if let line = quotaForecastLine {
                    Text(line)
                        .font(PrismTheme.fontCaption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                } else if let outlook = store.resetOutlook {
                    resetOutlookBadge(outlook)
                }
            }

            if let runway = quotaRunway {
                QuotaRunwayBar(runway: runway)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(PrismTheme.popoverCardBackground)
                .shadow(color: PrismTheme.popoverCardShadow, radius: 4, y: 1.5)
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(PrismTheme.popoverHairline, lineWidth: 0.7)
                )
        )
    }

    private var hasIdentityChips: Bool {
        let hasPlan = !(activeAccount?.planLabel ?? "").isEmpty
        let hasWorkspace = activeAccount?.displayWorkspaceBadge != nil
        let hasBanked = (activeAccount?.bankedResetCount ?? 0) > 0
        let hasLuna = activeAccount?.hasLunaReserve == true
        return hasPlan || hasWorkspace || hasBanked || hasLuna
    }

    private var identityChipsRow: some View {
        HStack(spacing: 5) {
            if let plan = activeAccount?.planLabel, !plan.isEmpty {
                Text(plan.uppercased())
                    .font(PrismTheme.fontChip)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 2)
                    .background(Capsule().fill(PrismTheme.chipFill(PrismTheme.accent, opacity: 0.16)))
                    .foregroundStyle(PrismTheme.accent)
                    .fixedSize()
            }

            if let workspace = activeAccount?.displayWorkspaceBadge {
                HStack(spacing: 2.5) {
                    Image(systemName: "building.2")
                        .font(PrismTheme.fontChipIcon)
                    Text(workspace)
                        .font(PrismTheme.fontChip)
                        .lineLimit(1)
                }
                .padding(.horizontal, 5)
                .padding(.vertical, 2)
                .background(Capsule().fill(PrismTheme.chipFill(PrismTheme.statusOK, opacity: 0.15)))
                .foregroundStyle(PrismTheme.statusOK)
                .fixedSize()
            }

            if let banked = activeAccount?.bankedResetCount, banked > 0 {
                PrismBankedResetCountBadge(
                    count: banked,
                    style: .identity,
                    helpText: language.text(
                        "\(banked) lượt reset dự phòng (banked reset) có sẵn trong Codex",
                        "\(banked) banked rate-limit resets available in Codex"
                    )
                )
            }

            if let active = activeAccount, active.hasLunaReserve {
                let isLunaActive = store.isLunaReserveActive(for: active)
                HStack(spacing: 2.5) {
                    Image(systemName: isLunaActive ? "moon.stars.fill" : "moon.fill")
                        .font(PrismTheme.fontChipIcon)
                    Text(isLunaActive
                        ? language.text("Luna bật", "Luna on")
                        : "Luna")
                        .font(PrismTheme.fontChip)
                }
                .padding(.horizontal, 5)
                .padding(.vertical, 2)
                .background(Capsule().fill(PrismTheme.chipFill(PrismTheme.autoSwitch)))
                .foregroundStyle(PrismTheme.autoSwitch)
                .fixedSize()
            }
        }
        .fixedSize(horizontal: true, vertical: false)
    }

    private var headerActionsRow: some View {
        HStack(spacing: 5) {
            if let active = activeAccount, active.hasLunaReserve && !store.isLunaReserveActive(for: active) {
                toolbarIconButton(
                    systemName: "moon.stars.fill",
                    active: false,
                    help: language.text("Bật Luna Reserve (gpt-5.6-luna)", "Enable Luna Reserve (gpt-5.6-luna)")
                ) {
                    store.enableLunaReserve(active)
                }
            }

            toolbarIconButton(
                systemName: "plus",
                active: false,
                help: language.text("Thêm tài khoản (⌘⇧N)", "Add accounts (⌘⇧N)"),
                tint: PrismTheme.accent
            ) {
                openAddAccountFlow()
            }
            .keyboardShortcut("n", modifiers: [.command, .shift])

            toolbarIconButton(
                systemName: "arrow.clockwise",
                active: false,
                help: language.text(
                    "Làm mới tất cả quota tài khoản (chỉ access token)",
                    "Refresh all account quotas (access token only)"
                ),
                busy: store.isBusyForActions,
                disabled: store.isBusyForActions || store.accounts.isEmpty
            ) {
                store.refreshUsage(scope: .allSaved)
                store.refreshTokenUsage(silently: true)
                store.refreshQuotaHistory(silently: true)
                store.refreshResetOutlook(silently: true)
                store.refreshResetTimeline(silently: true)
                store.refreshResetJuice(silently: true)
                store.refreshOpenAIStatus(silently: true)
            }

            moreActionsMenu
        }
        .fixedSize()
    }

    private var moreActionsMenu: some View {
        Menu {
            Button {
                openAddAccountFlow()
            } label: {
                Label(
                    language.text("Thêm tài khoản…", "Add accounts…"),
                    systemImage: "person.badge.plus"
                )
            }
            Button {
                store.refreshUsage(scope: .allSaved)
            } label: {
                Label(
                    language.text("Làm mới tất cả quota", "Refresh all quotas"),
                    systemImage: "arrow.clockwise"
                )
            }
            .disabled(store.isBusyForActions || store.accounts.isEmpty)
            Button {
                store.resyncChatGPTDesktop()
            } label: {
                Label(
                    language.text("Mở lại ChatGPT Desktop để đồng bộ phiên", "Relaunch ChatGPT Desktop to resync"),
                    systemImage: "macwindow.on.rectangle"
                )
            }
            .disabled(store.isWorking || store.isBusyForActions)
            Divider()
            Button { openSettings() } label: {
                Label(language.text("Cài đặt…", "Settings…"), systemImage: "gearshape")
            }
            Button { openOperations() } label: {
                Label(language.text("Vận hành…", "Operations…"), systemImage: "wrench.and.screwdriver")
            }
            Button { openBackupFlow(.export) } label: {
                Label(language.text("Xuất sao lưu…", "Export backup…"), systemImage: "square.and.arrow.up")
            }
            Button { openBackupFlow(.import) } label: {
                Label(language.text("Nhập sao lưu…", "Import backup…"), systemImage: "square.and.arrow.down")
            }
            Divider()
            updateMenuItems
            Button { openAbout() } label: {
                Label(language.text("Giới thiệu", "About"), systemImage: "info.circle")
            }
            Divider()
            Button(role: .destructive) { NSApplication.shared.terminate(nil) } label: {
                Label(language.text("Thoát", "Quit"), systemImage: "power")
            }
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(PrismTheme.popoverTextPrimary)
                .frame(width: 26, height: 26)
                .contentShape(Circle())
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .frame(width: 26, height: 26)
        .background(Circle().fill(PrismTheme.popoverSurfaceSoft))
        .overlay(alignment: .topTrailing) {
            if case .available = updater.state {
                Circle()
                    .fill(PrismTheme.statusInfo)
                    .frame(width: 6, height: 6)
                    .offset(x: 1, y: -1)
                    .accessibilityHidden(true)
            }
        }
        .pointingHandCursor()
        .help(language.text("Thao tác khác", "More actions"))
        .accessibilityLabel(language.text("Thao tác khác", "More actions"))
    }

    // MARK: - 2. Automation & Telemetry Strip
    private var automationAndTelemetryStrip: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 12) {
                automationTogglePill(
                    icon: "bolt.shield.fill",
                    title: language.text("Tự chuyển", "Auto-switch"),
                    isOn: store.autoSwitchWhenExhausted,
                    activeColor: PrismTheme.autoSwitch,
                    help: language.text(
                        "Hết quota → đổi tài khoản usable và mở lại Desktop",
                        "When quota runs out → switch to a usable account and relaunch Desktop"
                    ),
                    disabled: store.isBusyForActions || store.isCheckingAutoSwitch
                ) { store.setAutoSwitchWhenExhausted($0) }
                .fixedSize()

                automationTogglePill(
                    icon: "arrow.uturn.backward.circle.fill",
                    title: language.text("Tự tiếp tục", "Auto-resume"),
                    isOn: store.autoResumeSession,
                    activeColor: PrismTheme.accent,
                    help: language.text(
                        "Sau đổi tài khoản hoặc quota phục hồi: chỉ tiếp tục thread có lỗi usage-limit đã xác nhận trong ~6 giờ.",
                        "After account switch or quota recovery: continue confirmed usage-limit threads within ~6 hours."
                    ),
                    disabled: store.isBusyForActions
                ) { store.setAutoResumeSession($0) }
                .fixedSize()

                Spacer(minLength: 4)

                openAIStatusBadge
                    .fixedSize()
            }

            Rectangle()
                .fill(PrismTheme.popoverHairline)
                .frame(height: 0.5)

            HStack(spacing: 8) {
                Text(autoSwitchStatusCaption)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)

                Spacer(minLength: 4)

                HStack(spacing: 8) {
                    if let summary = store.tokenUsage {
                        HStack(spacing: 3) {
                            Text(language.text("Nay", "Today"))
                                .foregroundStyle(.secondary)
                            Text(formatTokenMetric(summary.today, in: language.language))
                                .fontWeight(.medium)
                                .foregroundStyle(PrismTheme.popoverTextPrimary)
                        }
                        .font(.system(size: 11).monospacedDigit())

                        Text("·")
                            .font(.system(size: 11))
                            .foregroundStyle(.tertiary)

                        HStack(spacing: 3) {
                            Text("7d")
                                .foregroundStyle(.secondary)
                            Text(formatTokenMetric(summary.last7Days, in: language.language))
                                .fontWeight(.medium)
                                .foregroundStyle(PrismTheme.popoverTextPrimary)
                        }
                        .font(.system(size: 11).monospacedDigit())
                    }
                    Button {
                        openOperations()
                    } label: {
                        HStack(spacing: 2) {
                            Text(language.text("Chi tiết", "Details"))
                            Image(systemName: "chevron.right")
                                .font(.system(size: 9, weight: .semibold))
                        }
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(PrismTheme.accent)
                    }
                    .buttonStyle(TactilePillButtonStyle())
                    .pointingHandCursor()
                }
                .fixedSize()
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(PrismTheme.popoverCardBackground)
                .shadow(color: PrismTheme.popoverCardShadow, radius: 3, y: 1)
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(PrismTheme.popoverHairline, lineWidth: 0.7)
                )
        )
    }

    private func automationTogglePill(
        icon: String,
        title: String,
        isOn: Bool,
        activeColor: Color,
        help: String,
        disabled: Bool,
        onChange: @escaping (Bool) -> Void
    ) -> some View {
        HStack(spacing: 5) {
            Image(systemName: icon)
                .font(PrismTheme.fontCaptionBold)
                .foregroundStyle(isOn ? activeColor : .secondary)
            Text(title)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(isOn ? PrismTheme.popoverTextPrimary : .secondary)
                .lineLimit(1)
            Toggle("", isOn: Binding(
                get: { isOn },
                set: { onChange($0) }
            ))
            .toggleStyle(PrismGreenSwitchToggleStyle(offColor: Color.primary.opacity(0.18)))
            .labelsHidden()
            .disabled(disabled)
            .opacity(disabled ? 0.45 : 1)
        }
        .help(help)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(title)
        .accessibilityValue(isOn ? language.text("Bật", "On") : language.text("Tắt", "Off"))
    }

    private var autoSwitchStatusCaption: String {
        if !store.autoSwitchWhenExhausted {
            return store.autoResumeSession
                ? language.text("Chỉ tiếp tục sau khi đổi tay", "Resume only after manual switch")
                : language.text("Đang tắt, chỉ chuyển thủ công", "Off, manual switching only")
        }
        if store.isCheckingAutoSwitch {
            return language.text("Đang kiểm tra…", "Checking…")
        }
        switch store.autoSwitchState {
        case .some(.allAccountsExhausted):
            return language.text("Tạm dừng, mọi tài khoản hết quota", "Paused, every account is out")
        case .some(.bankedResetAvailable(let account, let count, _)):
            return language.text("Banked ×\(count) · \(account)", "Banked ×\(count) · \(account)")
        case .some(.switched(let name)):
            return language.text("Đã chuyển → \(name)", "Switched → \(name)")
        case .some(.switchingAccount), .some(.closingDesktop), .some(.relaunchingDesktop):
            return language.text("Đang chuyển…", "Switching…")
        case .some(.waitingForProcesses):
            return language.text("Hãy tự đóng ChatGPT để chuyển", "Quit ChatGPT to finish switching")
        case .some(.generationInProgress):
            return language.text("Chờ Codex trả lời xong…", "Waiting for Codex to finish…")
        case .some(.waitingForLogin):
            return language.text("Tạm dừng khi đăng nhập", "Paused while signing in")
        case .some(.desktopRelaunchFailed):
            return language.text("Không mở lại được Desktop", "Desktop did not relaunch")
        case .some(.checkFailed):
            return language.text("Kiểm tra quota thất bại", "Quota check failed")
        case .none:
            if let next = readyCandidates.first {
                return language.text("Sẵn sàng → \(next.displayName)", "Ready → \(next.displayName)")
            }
            return language.text("Đang theo dõi quota", "Watching quota")
        }
    }

    private var openAIStatusBadge: some View {
        let isOperational = store.openAIStatus?.isOperational
        let tint = isOperational.map { $0 ? PrismTheme.statusOK : PrismTheme.statusError } ?? PrismTheme.popoverTextSecondary
        return HStack(spacing: 4) {
            Circle()
                .fill(tint)
                .frame(width: 6, height: 6)
            Text(isOperational.map {
                $0 ? language.text("OpenAI ổn", "OpenAI OK") : language.text("Sự cố OpenAI", "OpenAI issue")
            } ?? language.text("OpenAI —", "OpenAI —"))
                .font(PrismTheme.fontCaptionBold)
                .foregroundStyle(tint)
                .lineLimit(1)
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 3)
        .background(
            Capsule()
                .fill(PrismTheme.popoverSurfaceSoft)
                .overlay(Capsule().strokeBorder(PrismTheme.popoverHairline, lineWidth: 0.6))
        )
        .accessibilityElement(children: .combine)
    }

    private func resetOutlookBadge(_ outlook: ResetOutlook) -> some View {
        Button {
            PrismTheme.triggerHaptic()
            if let url = trustedResetSourceURL(outlook.sourceUrl) {
                openURL(url)
            } else {
                openURL(URL(string: "https://codex-resets.com")!)
            }
        } label: {
            HStack(spacing: 4) {
                Circle()
                    .fill(PrismTheme.accent)
                    .frame(width: 5, height: 5)
                Text(ResetOutlookPresentation.headline(outlook, language: language.language))
                    .font(PrismTheme.fontChip)
                    .foregroundStyle(PrismTheme.popoverTextSecondary)
                    .lineLimit(1)
            }
            .padding(.horizontal, 7)
            .padding(.vertical, 2.5)
            .background(
                Capsule()
                    .fill(PrismTheme.popoverSurfaceSoft)
                    .overlay(Capsule().strokeBorder(PrismTheme.popoverHairline, lineWidth: 0.5))
            )
        }
        .buttonStyle(TactilePillButtonStyle())
        .pointingHandCursor()
        .help(language.text(
            "Dữ liệu từ Codex Resets (codex-resets.com) — nhấp để xem chi tiết",
            "Data from Codex Resets (codex-resets.com) — click to view"
        ))
    }

    // MARK: - 3. Next Action Caption
    private func nextActionCaptionRow(_ caption: String) -> some View {
        HStack(spacing: 6) {
            Image(systemName: "arrow.turn.down.right")
                .font(PrismTheme.fontCaptionBold)
                .foregroundStyle(PrismTheme.accent)
            Text(caption)
                .font(PrismTheme.fontCaption)
                .foregroundStyle(Color(nsColor: .labelColor).opacity(0.86))
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .frame(minHeight: MenuBarRosterLayout.nextActionCaptionHeight, alignment: .center)
        .accessibilityLabel(language.text("Việc nên làm tiếp theo", "Next action"))
        .accessibilityValue(caption)
    }

    // MARK: - 4. Roster Switchboard
    private var lowerSwitchboardDeck: some View {
        VStack(alignment: .leading, spacing: MenuBarRosterLayout.switchboardContentSpacing) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    Text(language.text("Danh bạ", "Roster"))
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(PrismTheme.popoverTextPrimary)

                    Text("\(filteredAccounts.count)/\(store.accounts.count)")
                        .font(PrismTheme.fontMono)
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1.5)
                        .background(Capsule().fill(PrismTheme.popoverSurfaceSoft))

                    Spacer(minLength: 4)

                    HStack(spacing: 5) {
                        toolbarIconButton(
                            systemName: "magnifyingglass",
                            active: isSearchVisible,
                            help: language.text("Tìm kiếm tài khoản (⌘F)", "Search accounts (⌘F)")
                        ) {
                            toggleSearch()
                        }
                        .keyboardShortcut("f", modifiers: [.command])

                        sortPickerMenu

                        toolbarIconButton(
                            systemName: isRosterExpanded
                                ? "arrow.down.right.and.arrow.up.left"
                                : "arrow.up.left.and.arrow.down.right",
                            active: isRosterExpanded,
                            help: language.text(
                                "Mở rộng 2 cột / thu gọn 1 cột",
                                "Expand 2 columns / collapse 1 column"
                            )
                        ) {
                            if reduceMotion {
                                isRosterExpanded.toggle()
                            } else {
                                withAnimation(PrismTheme.snapSpring) {
                                    isRosterExpanded.toggle()
                                }
                            }
                        }

                        toolbarIconButton(
                            systemName: isPinnedLive ? "pin.fill" : "pin",
                            active: isPinnedLive,
                            help: language.text(
                                "Ghim mở liên tục (⌘P)",
                                "Pin open continuously (⌘P)"
                            )
                        ) {
                            isPinnedLive.toggle()
                        }
                        .keyboardShortcut("p", modifiers: [.command])
                    }
                    .fixedSize()
                }
                .frame(height: 26)

                HStack(spacing: 2) {
                    filterTab(label: language.text("Tất cả", "All"), filter: .all)
                    filterTab(label: language.text("Sẵn sàng", "Ready"), filter: .triage(.ready))
                    if store.accounts.contains(where: { $0.hasDeferredAccessTokenRefresh }) {
                        filterTab(label: language.text("Chưa xác minh", "Unverified"), filter: .deferredUnverified)
                    }
                    if store.accounts.contains(where: { $0.triage == .needsAction }) {
                        filterTab(label: language.text("Cần xử lý", "Needs action"), filter: .triage(.needsAction))
                    }
                    let archivedCount = store.accounts.filter(\.archived).count
                    if archivedCount > 0 {
                        filterTab(
                            label: language.text("Đã cất \(archivedCount)", "Archived \(archivedCount)"),
                            filter: .archived
                        )
                    }
                }
                .padding(2.5)
                .frame(maxWidth: .infinity)
                .frame(height: 26)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(PrismTheme.popoverSegmentTrack)
                )

                if isSearchVisible {
                    searchBarRow
                        .transition(reduceMotion ? .identity : .opacity.combined(with: .move(edge: .top)))
                }
            }
            .frame(height: isSearchVisible ? MenuBarRosterLayout.switchboardHeaderHeight + 34 : MenuBarRosterLayout.switchboardHeaderHeight)

            if filteredAccounts.isEmpty && !store.hasLoadedAccounts {
                HStack(spacing: 8) {
                    if store.didFailInitialLoad {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(PrismTheme.statusWarn)
                        Text(language.text("Không tải được danh sách tài khoản.", "Could not load saved accounts."))
                            .font(PrismTheme.fontCaption)
                            .foregroundStyle(PrismTheme.labelSecondary)
                        Spacer(minLength: 8)
                        Button(language.text("Thử lại", "Retry")) { store.refresh() }
                            .controlSize(.small)
                    } else {
                        ProgressView().controlSize(.small)
                        Text(language.text("Đang tải danh sách tài khoản…", "Loading saved accounts…"))
                            .font(PrismTheme.fontCaption)
                            .foregroundStyle(PrismTheme.labelSecondary)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, 12)
                .frame(height: rosterGridHeight, alignment: .top)
                .accessibilityElement(children: .combine)
            } else if filteredAccounts.isEmpty {
                let isSearching = isSearchVisible && !searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                RosterEmptyState(
                    title: store.accounts.isEmpty
                        ? language.text("Chưa có tài khoản", "No saved accounts")
                        : (isSearching
                            ? language.text("Không tìm thấy tài khoản", "No search matches")
                            : language.text("Không có tài khoản phù hợp", "No matching accounts")),
                    detail: store.accounts.isEmpty
                        ? language.text("Thêm 1 hoặc nhiều tài khoản cùng lúc để theo dõi quota và chuyển phiên.", "Add one or multiple accounts at once to track quota and switch sessions.")
                        : (isSearching
                            ? language.text("Thử từ khóa khác hoặc xóa bộ lọc tìm kiếm hiện tại.", "Try another query or clear the current search filter.")
                            : language.text("Không có tài khoản trong trạng thái này. Xem lại tất cả tài khoản.", "No accounts in this state. View all saved accounts.")),
                    actionTitle: store.accounts.isEmpty
                        ? language.text("Thêm tài khoản", "Add accounts")
                        : (isSearching
                            ? language.text("Xóa tìm kiếm", "Clear search")
                            : language.text("Xem tất cả", "Show all"))
                ) {
                    if store.accounts.isEmpty {
                        openAddAccountFlow()
                    } else if isSearching {
                        searchQuery = ""
                    } else {
                        rosterFilter = .all
                    }
                }
                .frame(height: rosterGridHeight, alignment: .top)
            } else {
                ScrollView {
                    let accounts = orderedRosterAccounts
                    let ranges = MenuBarRosterLayout.columnRanges(accountCount: accounts.count, columns: rosterColumnCount)
                    let showHeaders = rosterSectionCounts.count > 1
                    let shortcuts = switchableShortcutMap

                    HStack(alignment: .top, spacing: MenuBarRosterLayout.columnSpacing) {
                        ForEach(ranges.indices, id: \.self) { column in
                            let range = ranges[column]
                            VStack(alignment: .leading, spacing: MenuBarRosterLayout.rowSpacing) {
                                ForEach(Array(accounts[range])) { account in
                                    let index = accounts.firstIndex(where: { $0.id == account.id }) ?? range.lowerBound
                                    let startsGroup = index == range.lowerBound || accounts[index - 1].planGroupKey != account.planGroupKey
                                    if showHeaders && startsGroup {
                                        let continued = index > 0 && accounts[index - 1].planGroupKey == account.planGroupKey
                                        let count = accounts.filter { $0.planGroupKey == account.planGroupKey }.count
                                        planGroupHeader(key: account.planGroupKey, count: count, continued: continued)
                                            .padding(.top, index == range.lowerBound ? 0 : MenuBarRosterLayout.sectionHeaderTopGap)
                                    }
                                    MenuBarCompactAccountCard(
                                        account: account,
                                        shortcutIndex: shortcuts[account.id],
                                        enableNumericShortcutBinding: !isSearchVisible,
                                        justSwitchedID: $justSwitchedID,
                                        openEditAccount: openEditAccount,
                                        openReloginFlow: openReloginFlow
                                    )
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .topLeading)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .top)
                    .padding(.vertical, MenuBarRosterLayout.gridVerticalPadding / 2)
                    .padding(.bottom, rosterNeedsScroll ? 10 : 0)
                }
                .scrollDisabled(!rosterNeedsScroll)
                .frame(maxWidth: .infinity)
                .frame(
                    minHeight: MenuBarRosterLayout.rowHeight + MenuBarRosterLayout.gridVerticalPadding,
                    idealHeight: rosterGridHeight,
                    maxHeight: rosterGridHeight
                )
                .mask {
                    if rosterNeedsScroll {
                        VStack(spacing: 0) {
                            Rectangle().fill(.black)
                            LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom)
                                .frame(height: 16)
                        }
                    } else {
                        Rectangle().fill(.black)
                    }
                }
            }
        }
        .padding(.horizontal, MenuBarRosterLayout.switchboardHorizontalInset)
        .padding(.top, MenuBarRosterLayout.switchboardTopInset)
        .padding(.bottom, MenuBarRosterLayout.switchboardBottomInset)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    private var searchBarRow: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.secondary)
            TextField(
                language.text("Lọc theo tên, email, gói hoặc workspace…", "Filter by name, email, plan, or workspace…"),
                text: $searchQuery
            )
            .textFieldStyle(.plain)
            .font(.system(size: 11.5))
            .focused($isSearchFocused)
            .onExitCommand {
                toggleSearch()
            }

            if !searchQuery.isEmpty {
                Button {
                    searchQuery = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .pointingHandCursor()
                .accessibilityLabel(language.text("Xóa tìm kiếm", "Clear search"))
            }

            Button {
                toggleSearch()
            } label: {
                Text(language.text("Đóng", "Done"))
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .pointingHandCursor()
        }
        .padding(.horizontal, 10)
        .frame(height: 28)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(PrismTheme.popoverCardBackground)
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(isSearchFocused ? PrismTheme.accent.opacity(0.45) : PrismTheme.popoverHairline, lineWidth: 0.8)
                )
        )
    }

    private func planGroupHeader(key: String, count: Int, continued: Bool) -> some View {
        HStack(spacing: 6) {
            Circle()
                .fill(planGroupTint(key))
                .frame(width: 6, height: 6)
            Text(planGroupTitle(key).uppercased() + (continued ? language.text(" · TIẾP", " · CONT.") : ""))
                .font(.system(size: 10, weight: .semibold, design: .rounded))
                .tracking(0.4)
                .foregroundStyle(Color(nsColor: .labelColor).opacity(0.68))
            Spacer(minLength: 4)
            Text("\(count)")
                .font(.system(size: 10, weight: .semibold).monospacedDigit())
                .foregroundStyle(Color(nsColor: .labelColor).opacity(0.45))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .frame(height: MenuBarRosterLayout.sectionHeaderHeight)
    }

    private func planGroupTint(_ key: String) -> Color {
        switch key {
        case "pro": return PrismTheme.violet
        case "plus": return PrismTheme.accent
        case "business", "enterprise": return PrismTheme.cyan
        case "team": return PrismTheme.autoSwitch
        case "edu": return PrismTheme.statusOK
        default: return .secondary
        }
    }

    private var sortPickerMenu: some View {
        Menu {
            ForEach(AccountSortMode.allCases) { mode in
                Button {
                    store.setAccountSortMode(mode)
                } label: {
                    if store.accountSortMode == mode {
                        Label(mode.title(in: language.language), systemImage: "checkmark")
                    } else {
                        Text(mode.title(in: language.language))
                    }
                }
            }
        } label: {
            Image(systemName: "arrow.up.arrow.down")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(PrismTheme.popoverTextPrimary)
                .frame(width: 26, height: 26)
                .contentShape(Circle())
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .frame(width: 26, height: 26)
        .background(Circle().fill(PrismTheme.popoverSurfaceSoft))
        .pointingHandCursor()
        .help(language.text(
            "Sắp xếp: \(store.accountSortMode.title(in: language.language))",
            "Sort: \(store.accountSortMode.title(in: language.language))"
        ))
        .accessibilityLabel(language.text("Sắp xếp danh bạ", "Sort roster"))
    }

    // MARK: - 5. Footer
    private var footerBar: some View {
        VStack(spacing: 5) {
            Rectangle()
                .fill(PrismTheme.popoverHairline)
                .frame(height: 0.5)
            HStack(spacing: 8) {
                if store.isSwitching {
                    HStack(spacing: 5) {
                        ProgressView().controlSize(.mini)
                        Text(store.switchPhaseMessage ?? language.text("Đang chuyển tài khoản…", "Switching account…"))
                            .font(PrismTheme.fontCaption)
                            .foregroundStyle(PrismTheme.accent)
                            .lineLimit(1)
                    }
                } else if let toast = store.toast {
                    HStack(spacing: 5) {
                        Image(systemName: toast.kind == .success ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                            .foregroundStyle(toast.kind == .success ? PrismTheme.statusOK : PrismTheme.statusWarn)
                            .font(PrismTheme.fontCaption)
                        Text(toast.text)
                            .font(PrismTheme.fontCaption)
                            .foregroundStyle(PrismTheme.popoverTextPrimary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                } else {
                    Button {
                        PrismTheme.triggerHaptic()
                        openURL(URL(string: "https://github.com/anlvdt/codex-roster")!)
                    } label: {
                        HStack(spacing: 4) {
                            Text("Codex Roster")
                                .font(.system(size: 10.5, weight: .medium))
                            Text(AppInfo.versionLabel.replacingOccurrences(of: "Codex Roster ", with: ""))
                                .font(PrismTheme.fontMono)
                                .foregroundStyle(.tertiary)
                        }
                        .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .pointingHandCursor()
                }

                Spacer(minLength: 4)

                Button {
                    PrismTheme.triggerHaptic()
                    openSettings()
                } label: {
                    HStack(spacing: 3) {
                        Image(systemName: "gearshape")
                            .font(.system(size: 10, weight: .medium))
                        Text(language.text("Cài đặt", "Settings"))
                            .font(.system(size: 10.5, weight: .medium))
                    }
                    .foregroundStyle(.secondary)
                }
                .buttonStyle(TactilePillButtonStyle())
                .pointingHandCursor()
                .keyboardShortcut(",", modifiers: [.command])
            }
            .frame(height: 16)
        }
    }

    @ViewBuilder
    private var updateMenuItems: some View {
        let state = updater.state
        switch state {
        case .checking:
            Label(language.text("Đang kiểm tra cập nhật…", "Checking for updates…"), systemImage: "arrow.triangle.2.circlepath")
        case .downloading:
            Label(language.text("Đang tải bản cập nhật…", "Downloading update…"), systemImage: "arrow.down.circle")
        case .installing:
            Label(language.text("Đang cài bản cập nhật…", "Installing update…"), systemImage: "gearshape.2")
        case .upToDate:
            Label(language.text("Đang dùng bản mới nhất", "You're up to date"), systemImage: "checkmark.circle")
        case .failed(let message):
            Text(language.text("Cập nhật thất bại: \(message)", "Update failed: \(message)"))
                .foregroundStyle(PrismTheme.statusError)
                .help(message)
        default:
            EmptyView()
        }
        if RosterUpdateMenuAction.resolve(state) == .install, case .available(let update) = state {
            Button { pendingUpdateInstall = update } label: {
                Label(language.text("Cài bản \(update.version)", "Install \(update.version)"), systemImage: "arrow.down.app")
            }
            .disabled(updater.state.isBusy)
        } else if RosterUpdateMenuAction.resolve(state) == .check {
            Button { updater.checkForUpdates(currentVersion: AppInfo.shortVersion) } label: {
                Label(language.text("Kiểm tra cập nhật", "Check for updates"), systemImage: "arrow.down.app")
            }
            .disabled(updater.state.isBusy)
        }
    }

    private func planGroupTitle(_ key: String) -> String {
        switch key {
        case "pro": return "Pro"
        case "plus": return "Plus"
        case "business": return "Business"
        case "team": return "Team"
        case "enterprise": return "Enterprise"
        case "edu": return "Edu / K12"
        case "free": return "Free / Go"
        default: return language.text("Khác", "Other")
        }
    }

    private func toolbarIconButton(
        systemName: String,
        active: Bool,
        help: String,
        busy: Bool = false,
        disabled: Bool = false,
        tint: Color? = nil,
        action: @escaping () -> Void
    ) -> some View {
        Button {
            PrismTheme.triggerHaptic()
            action()
        } label: {
            Group {
                if busy {
                    ProgressView()
                        .controlSize(.mini)
                } else {
                    Image(systemName: systemName)
                        .font(.system(size: 11, weight: .semibold))
                }
            }
            .frame(width: 26, height: 26)
            .background(
                Circle()
                    .fill(
                        active
                            ? PrismTheme.accent
                            : (tint.map { $0.opacity(0.14) } ?? PrismTheme.popoverSurfaceSoft)
                    )
            )
            .contentShape(Circle())
            .foregroundStyle(
                active
                    ? PrismTheme.textOnAccent
                    : (tint ?? PrismTheme.popoverTextPrimary)
            )
        }
        .buttonStyle(TactilePillButtonStyle())
        .pointingHandCursor()
        .help(help)
        .disabled(disabled || busy)
        .accessibilityLabel(help)
        .accessibilityAddTraits(active ? .isSelected : [])
    }

    private func filterTab(label: String, filter: RosterListFilter) -> some View {
        let isSelected = rosterFilter == filter
        return Button {
            PrismTheme.triggerHaptic()
            if reduceMotion {
                rosterFilter = filter
            } else {
                withAnimation(PrismTheme.snapSpring) {
                    rosterFilter = filter
                }
            }
        } label: {
            Text(label)
                .font(isSelected ? PrismTheme.fontBodyCompactBold : PrismTheme.fontBodyCompactMedium)
                .lineLimit(1)
                .minimumScaleFactor(0.88)
                .frame(maxWidth: .infinity)
                .frame(height: 21)
                .background {
                    if isSelected {
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(PrismTheme.popoverSegmentActive)
                            .shadow(color: PrismTheme.popoverSegmentShadow, radius: 1.5, y: 0.5)
                    }
                }
                .foregroundStyle(isSelected ? PrismTheme.popoverTextPrimary : PrismTheme.popoverTextSecondary)
                .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        }
        .buttonStyle(.plain)
        .pointingHandCursor()
        .accessibilityLabel(label)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

/// Dedicated card so context menus capture this card's account ID reliably.
private struct MenuBarCompactAccountCard: View {
    @EnvironmentObject private var store: AccountStore
    @EnvironmentObject private var language: LanguageStore
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    let account: SavedAccount
    let shortcutIndex: Int?
    let enableNumericShortcutBinding: Bool
    @Binding var justSwitchedID: UUID?
    let openEditAccount: (SavedAccount) -> Void
    let openReloginFlow: (UUID) -> Void
    @State private var showsDetails = false
    @State private var isHovered = false

    var body: some View {
        let targetID = account.id
        let quota = account.usage?.fiveHour?.displayRemainingPercent
        let week = account.usage?.weekly?.displayRemainingPercent
        let isJustSwitched = justSwitchedID == account.id

        return VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .center, spacing: 8) {
                Text(String(account.displayName.prefix(1)).uppercased())
                    .font(.system(size: 12, weight: .bold, design: .rounded))
                    .foregroundStyle(PrismTheme.quotaTextTint(percent: quota))
                    .frame(width: 28, height: 28)
                    .background(Circle().fill(PrismTheme.quotaTint(percent: quota).opacity(0.16)))

                VStack(alignment: .leading, spacing: 1.5) {
                    HStack(spacing: 5) {
                        Text(account.displayName)
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(PrismTheme.popoverTextPrimary)
                            .lineLimit(1)
                            .layoutPriority(1)
                        if let plan = account.planLabel, !plan.isEmpty {
                            compactPlanChip(plan)
                        }
                        if let workspace = account.displayWorkspaceBadge {
                            HStack(spacing: 2) {
                                Image(systemName: "building.2")
                                    .font(.system(size: 8.5, weight: .semibold))
                                Text(workspace)
                                    .font(.system(size: 9.5, weight: .semibold))
                                    .lineLimit(1)
                            }
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1.5)
                            .background(Capsule().fill(PrismTheme.chipFill(PrismTheme.statusOK, opacity: 0.14)))
                            .foregroundStyle(PrismTheme.statusOK)
                        }
                        if account.bankedResetCount > 0 {
                            PrismBankedResetCountBadge(
                                count: account.bankedResetCount,
                                style: .card,
                                helpText: language.text(
                                    "\(account.displayName): \(account.bankedResetCount) lượt reset dự phòng",
                                    "\(account.displayName): \(account.bankedResetCount) banked resets"
                                )
                            )
                        }
                    }
                    Text(account.email)
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                Button { showsDetails.toggle() } label: {
                    Image(systemName: "info.circle")
                        .font(.system(size: 12.5))
                        .foregroundStyle(PrismTheme.popoverTextSecondary.opacity(isHovered ? 0.9 : 0.45))
                        .frame(width: 22, height: 22)
                        .background(Circle().fill(isHovered ? PrismTheme.popoverSurfaceSoft : Color.clear))
                        .contentShape(Circle())
                }
                .buttonStyle(TactilePillButtonStyle())
                .pointingHandCursor()
                .help(language.text("Chi tiết tài khoản", "Account details"))
                .accessibilityLabel(language.text("Chi tiết \(account.displayName)", "Details for \(account.displayName)"))
                .popover(isPresented: $showsDetails) { accountDetails }

                Group {
                    if account.archived {
                        Label(language.text("Đã cất", "Archived"), systemImage: "archivebox")
                            .font(PrismTheme.fontCaptionBold)
                            .foregroundStyle(.secondary)
                    } else if account.isActive {
                        HStack(spacing: 3) {
                            Image(systemName: "checkmark.circle.fill")
                                .font(.system(size: 10))
                            Text(language.text("Đang dùng", "Active"))
                                .font(PrismTheme.fontCaptionBold)
                        }
                        .foregroundStyle(PrismTheme.statusOK)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 4.5)
                        .background(Capsule().fill(PrismTheme.statusOK.opacity(0.14)))
                    } else if account.requiresLogin {
                        Button {
                            guard accountForContextMenuAction(in: store.accounts, capturedID: targetID) != nil else { return }
                            openReloginFlow(targetID)
                        } label: {
                            Text("Login")
                                .font(PrismTheme.fontCaptionBold)
                                .foregroundStyle(PrismTheme.statusWarn)
                                .padding(.horizontal, 9)
                                .padding(.vertical, 4.5)
                                .background(Capsule().fill(PrismTheme.statusWarn.opacity(0.16)))
                        }
                        .buttonStyle(TactilePillButtonStyle())
                        .pointingHandCursor()
                    } else if canOfferSwitch {
                        if let shortcutIndex, enableNumericShortcutBinding {
                            switchButton(targetID: targetID, shortcutIndex: shortcutIndex)
                                .help(manualSwitchHelp)
                                .keyboardShortcut(KeyEquivalent(Character("\(shortcutIndex)")), modifiers: [])
                        } else {
                            switchButton(targetID: targetID, shortcutIndex: shortcutIndex)
                                .help(manualSwitchHelp)
                        }
                    }
                }
                .fixedSize()
            }

            HStack(spacing: 12) {
                quotaLabel(account.usage?.primaryWindowLabel ?? "5h", percent: quota)
                if account.usage?.showsWeeklyWindow ?? true {
                    quotaLabel(language.text("Tuần", "7d"), percent: week)
                }
            }
            .padding(.leading, 36)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .frame(height: MenuBarRosterLayout.rowHeight, alignment: .center)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(
                    isJustSwitched
                        ? PrismTheme.chipFill(PrismTheme.accent, opacity: 0.14)
                        : (account.isActive
                            ? PrismTheme.popoverCardActiveBackground
                            : (isHovered ? PrismTheme.popoverCardHoverBackground : PrismTheme.popoverCardBackground))
                )
                .shadow(color: PrismTheme.popoverCardShadow, radius: isHovered ? 4 : 2.5, y: 1)
                .overlay {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(
                            account.isActive
                                ? PrismTheme.statusOK.opacity(0.45)
                                : (isHovered ? PrismTheme.popoverBorderSoft : PrismTheme.popoverHairline),
                            lineWidth: account.isActive ? 1.0 : 0.6
                        )
                }
        )
        .onHover { hovering in
            if reduceMotion {
                isHovered = hovering
            } else {
                withAnimation(.easeOut(duration: 0.14)) {
                    isHovered = hovering
                }
            }
        }
        .contextMenu {
            if canOfferSwitch && !account.requiresLogin {
                Button {
                    guard let target = accountForContextMenuAction(in: store.accounts, capturedID: targetID) else { return }
                    store.activate(target, force: true)
                } label: {
                    Label(language.text("Kích hoạt", "Activate"), systemImage: "bolt.fill")
                }
            }
            Button {
                PrismTheme.triggerHaptic()
                guard let target = accountForContextMenuAction(in: store.accounts, capturedID: targetID) else { return }
                copyAccountEmail(target.email)
            } label: {
                Label(language.text("Sao chép email", "Copy email"), systemImage: "doc.on.doc")
            }
            Button {
                guard let target = accountForContextMenuAction(in: store.accounts, capturedID: targetID) else { return }
                openEditAccount(target)
            } label: {
                Label(language.text("Sửa nhãn", "Edit label"), systemImage: "pencil")
            }
            if account.hasLunaReserve && !store.isLunaReserveActive(for: account) {
                Button {
                    PrismTheme.triggerHaptic()
                    guard let target = accountForContextMenuAction(in: store.accounts, capturedID: targetID) else { return }
                    store.enableLunaReserve(target)
                } label: {
                    Label(language.text("Bật Luna Reserve", "Enable Luna Reserve"), systemImage: "moon.stars.fill")
                }
            }
            if account.requiresLogin {
                Button {
                    guard accountForContextMenuAction(in: store.accounts, capturedID: targetID) != nil else { return }
                    openReloginFlow(targetID)
                } label: {
                    Label(language.text("Đăng nhập lại", "Sign in again"), systemImage: "arrow.clockwise")
                }
            }
            Divider()
            Button {
                guard let target = accountForContextMenuAction(in: store.accounts, capturedID: targetID),
                      !target.isActive else { return }
                if target.archived {
                    store.restore(target)
                } else {
                    store.archive(target)
                }
            } label: {
                Label(account.archived
                    ? language.text("Khôi phục", "Restore")
                    : language.text("Cất tài khoản", "Archive account"),
                    systemImage: account.archived ? "arrow.uturn.backward" : "archivebox")
            }
            .disabled(account.isActive || store.isBusyForActions || store.isWorking)
            Button(role: .destructive) {
                guard let target = accountForContextMenuAction(in: store.accounts, capturedID: targetID) else { return }
                store.requestDelete(target)
            } label: {
                Label(language.text("Xóa", "Delete"), systemImage: "trash")
            }
            .disabled(account.isActive || store.isBusyForActions || store.isWorking)
        }
        .id(targetID)
        .confirmationDialog(
            language.text("Xóa tài khoản?", "Delete account?"),
            isPresented: Binding(
                get: { store.pendingDeleteAccount?.id == targetID },
                set: { if !$0 { store.pendingDeleteAccount = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button(language.text("Xóa vĩnh viễn", "Delete permanently"), role: .destructive) {
                store.confirmPendingDelete()
            }
            Button(language.text("Hủy", "Cancel"), role: .cancel) { store.pendingDeleteAccount = nil }
        } message: {
            Text(language.text(
                "Tài khoản \(store.pendingDeleteAccount?.email ?? "") sẽ bị xóa cùng snapshot đã lưu. Không thể hoàn tác.",
                "The account \(store.pendingDeleteAccount?.email ?? "") and its saved snapshot will be removed. This cannot be undone."
            ))
        }
    }

    private var canOfferSwitch: Bool {
        !account.archived && !account.usageErrorBlocksActivation
    }

    private func compactPlanChip(_ plan: String) -> some View {
        let lower = plan.lowercased()
        let tint: Color
        if lower.contains("pro") {
            tint = PrismTheme.violet
        } else if lower.contains("business") || lower.contains("enterprise") {
            tint = PrismTheme.cyan
        } else if lower.contains("team") {
            tint = PrismTheme.autoSwitch
        } else if lower.contains("plus") {
            tint = PrismTheme.accent
        } else {
            tint = .secondary
        }
        return Text(plan.uppercased())
            .font(.system(size: 8.5, weight: .bold, design: .rounded))
            .foregroundStyle(tint)
            .padding(.horizontal, 4.5)
            .padding(.vertical, 1.5)
            .background(Capsule().fill(tint == .secondary ? PrismTheme.popoverSurfaceSoft : tint.opacity(0.14)))
            .fixedSize()
    }

    private func quotaLabel(_ title: String, percent: Int?) -> some View {
        RosterQuotaMeter(
            title: title,
            remaining: percent,
            remainingLabel: language.text("Quota còn lại", "Remaining quota"),
            inline: true
        )
    }

    private var accountDetails: some View {
        let quota = account.usage?.fiveHour?.displayRemainingPercent
        return VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                Text(String(account.displayName.prefix(1)).uppercased())
                    .font(.system(size: 13.5, weight: .bold, design: .rounded))
                    .foregroundStyle(PrismTheme.quotaTextTint(percent: quota))
                    .frame(width: 32, height: 32)
                    .background(Circle().fill(PrismTheme.quotaTint(percent: quota).opacity(0.16)))

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 5) {
                        Text(account.displayName)
                            .font(.system(size: 14, weight: .semibold))
                            .lineLimit(1)
                        if let plan = account.planLabel, !plan.isEmpty {
                            compactPlanChip(plan)
                        }
                        if let workspace = account.displayWorkspaceBadge {
                            Text(workspace)
                                .font(.system(size: 9.5, weight: .semibold))
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1.5)
                                .background(Capsule().fill(PrismTheme.chipFill(PrismTheme.statusOK, opacity: 0.14)))
                                .foregroundStyle(PrismTheme.statusOK)
                                .lineLimit(1)
                        }
                    }
                    HStack(spacing: 4) {
                        Text(account.email)
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                        CopyEmailButton(email: account.email, iconSize: 10.5)
                    }
                }
            }

            if let status = rowStatus {
                HStack(spacing: 6) {
                    Circle()
                        .fill(status.tint)
                        .frame(width: 6, height: 6)
                    Text(status.text)
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(status.tint)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(status.tint.opacity(0.10)))
            }

            PrismDualChamberGauge(
                fiveHour: account.usage?.fiveHour,
                weekly: account.usage?.weekly,
                primaryLabel: account.usage?.primaryWindowLabel,
                showsWeekly: account.usage?.showsWeeklyWindow ?? true
            )

            if account.monthlyQuotaRemainingPercent != nil || account.creditsBalanceDisplay != nil
                || account.bankedResetCount > 0 || account.hasLunaReserve || account.showsFreePlanChip {
                Rectangle()
                    .fill(PrismTheme.popoverHairline)
                    .frame(height: 0.5)

                VStack(alignment: .leading, spacing: 6) {
                    if let month = account.monthlyQuotaRemainingPercent {
                        detailKeyValueRow(language.text("Hạn mức tháng", "Monthly quota"), "\(month)%")
                    }
                    if let balance = account.creditsBalanceDisplay {
                        detailKeyValueRow(language.text("Tín dụng", "Credits"), balance)
                    }
                    if account.bankedResetCount > 0 {
                        detailKeyValueRow(language.text("Reset dự phòng", "Banked resets"), "×\(account.bankedResetCount)")
                    }
                    if account.hasLunaReserve {
                        detailKeyValueRow("Luna Reserve", language.text("Có sẵn", "Available"))
                    }
                    if account.showsFreePlanChip {
                        Text(language.text("Free / Go · không tự chuyển tới tài khoản này", "Free / Go · excluded from auto-switch"))
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }
                }
            }

            Rectangle()
                .fill(PrismTheme.popoverHairline)
                .frame(height: 0.5)

            HStack(spacing: 8) {
                Button {
                    showsDetails = false
                    openEditAccount(account)
                } label: {
                    Label(language.text("Sửa nhãn", "Edit label"), systemImage: "pencil")
                }
                .controlSize(.small)

                Spacer()

                if account.requiresLogin {
                    Button {
                        showsDetails = false
                        openReloginFlow(account.id)
                    } label: {
                        Text(language.text("Đăng nhập lại", "Sign in again"))
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                } else if canOfferSwitch && !account.isActive {
                    Button {
                        showsDetails = false
                        store.activate(account, force: true)
                    } label: {
                        Text(language.text("Chuyển sang phiên này", "Switch to account"))
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                }
            }
        }
        .font(.system(size: 12))
        .padding(16)
        .frame(width: 340)
    }

    private func detailKeyValueRow(_ key: String, _ value: String) -> some View {
        HStack {
            Text(key)
                .foregroundStyle(.secondary)
            Spacer()
            Text(value)
                .fontWeight(.medium)
                .monospacedDigit()
        }
        .font(.system(size: 11.5))
    }

    private func switchButton(targetID: UUID, shortcutIndex: Int?) -> some View {
        let isTopNext = shortcutIndex == 1
        let pillFill: Color = isHovered
            ? PrismTheme.accent
            : (isTopNext ? PrismTheme.accent.opacity(0.11) : PrismTheme.popoverSurfaceSoft)
        let pillText: Color = isHovered
            ? PrismTheme.textOnAccent
            : (isTopNext ? PrismTheme.accent : PrismTheme.popoverTextPrimary)
        let pillStroke: Color = isHovered
            ? PrismTheme.accent
            : (isTopNext ? PrismTheme.accent.opacity(0.28) : PrismTheme.popoverHairline)
        let badgeFill: Color = isHovered
            ? Color.white.opacity(0.24)
            : (isTopNext ? PrismTheme.accent.opacity(0.14) : Color.primary.opacity(0.08))
        let badgeText: Color = isHovered
            ? Color.white
            : (isTopNext ? PrismTheme.accent : PrismTheme.popoverTextSecondary)

        return Button {
            PrismTheme.triggerHaptic()
            if reduceMotion {
                justSwitchedID = targetID
            } else {
                withAnimation(PrismTheme.pressFeedback) {
                    justSwitchedID = targetID
                }
            }
            guard let target = accountForContextMenuAction(in: store.accounts, capturedID: targetID) else { return }
            store.activate(target, force: true)
        } label: {
            HStack(spacing: 4) {
                if let shortcutIndex {
                    Text("\(shortcutIndex)")
                        .font(.system(size: 9, weight: .bold, design: .monospaced))
                        .foregroundStyle(badgeText)
                        .padding(.horizontal, 4)
                        .padding(.vertical, 1)
                        .background(Capsule().fill(badgeFill))
                }
                Text(language.text("Đổi", "Switch"))
                    .font(PrismTheme.fontCaptionBold)
            }
            .foregroundStyle(pillText)
            .padding(.horizontal, shortcutIndex == nil ? 10 : 8)
            .padding(.vertical, 4.5)
            .background(
                Capsule()
                    .fill(pillFill)
                    .overlay(Capsule().strokeBorder(pillStroke, lineWidth: 0.7))
            )
        }
        .accessibilityLabel(language.text(
            "Đổi sang \(accountForContextMenuAction(in: store.accounts, capturedID: targetID)?.displayName ?? "")",
            "Switch to \(accountForContextMenuAction(in: store.accounts, capturedID: targetID)?.displayName ?? "")"
        ))
        .buttonStyle(TactilePillButtonStyle())
        .pointingHandCursor()
        .disabled(store.isBusyForActions || store.isWorking)
        .opacity(store.isBusyForActions ? 0.6 : 1.0)
        .fixedSize()
    }

    private var manualSwitchHelp: String {
        if account.hasDeferredAccessTokenRefresh {
            return language.text(
                "Quota chưa xác minh nhưng phiên vẫn chuyển được thủ công. Chỉ Login khi thật sự cần đăng nhập lại.",
                "Quota is unverified, but you can still switch this session manually. Use Login only when sign-in is required."
            )
        }
        if !account.isUsableForSwitch {
            return language.text(
                "Chuyển thủ công — không cần quota usable (khác Ready/tự chuyển).",
                "Manual switch — usable quota not required (unlike Ready / auto-switch)."
            )
        }
        return language.text("Chuyển sang tài khoản này", "Switch to this account")
    }

    private var rowStatus: (text: String, tint: Color)? {
        if account.archived {
            return (language.text("Đã cất · không tự chuyển", "Archived · excluded from auto-switch"), PrismTheme.popoverTextSecondary)
        }
        if account.isActive { return nil }
        if account.requiresLogin {
            return (language.text("Cần đăng nhập", "Needs Login"), PrismTheme.statusWarn)
        }
        if account.requiresLocalRecovery {
            return (language.text("Cần phục hồi", "Needs recovery"), PrismTheme.statusError)
        }
        if account.hasTransientUsageError {
            return (language.text("Quota tạm thời lỗi", "Quota unavailable"), PrismTheme.statusWarn)
        }
        if !account.isUsableForSwitch {
            if account.restingHasBankedReset {
                let count = account.bankedResetCount
                return (language.text("Banked ×\(count)", "Banked ×\(count)"), PrismTheme.warning)
            }
            return exhaustedStatus
        }
        if account.hasDeferredAccessTokenRefresh {
            return (
                language.text("Chưa xác minh · vẫn Đổi", "Unverified · still switchable"),
                PrismTheme.popoverTextSecondary
            )
        }
        return nil
    }

    private var exhaustedStatus: (text: String, tint: Color) {
        if let weekly = account.usage?.weekly, weekly.isDepleted {
            return (
                language.text(
                    "Hết tuần · \(weekly.relativeReset(in: language.language))",
                    "Wk out · \(weekly.relativeReset(in: language.language))"
                ),
                PrismTheme.resetProximityTint(window: weekly, kind: .weekly)
            )
        }
        guard let window = account.quotaWindowsForSwitch.min(by: { $0.resetAt.value < $1.resetAt.value }) else {
            return (language.text("Hết quota", "Out of quota"), PrismTheme.popoverTextSecondary)
        }
        let kind: QuotaResetWindowKind = {
            if let weekly = account.usage?.weekly,
               weekly.resetAt.value == window.resetAt.value {
                return .weekly
            }
            return .fiveHour
        }()
        return (
            language.text(
                "Hết · \(window.relativeReset(in: language.language))",
                "Out · \(window.relativeReset(in: language.language))"
            ),
            PrismTheme.resetProximityTint(window: window, kind: kind)
        )
    }
}

/// Data-age chip for quota surfaces. Warns once the reading is older than 10 minutes.
struct QuotaFreshnessLabel: View {
    let fetchedAt: Date?
    @EnvironmentObject private var language: LanguageStore

    private static let staleAfter: TimeInterval = 10 * 60

    var body: some View {
        let text: String
        let stale: Bool
        if let fetchedAt {
            let age = max(0, Date().timeIntervalSince(fetchedAt))
            stale = age > Self.staleAfter
            let minutes = Int(age / 60)
            if minutes < 1 {
                text = language.text("vừa cập nhật", "updated just now")
            } else {
                text = language.text("cập nhật \(minutes)p trước", "updated \(minutes)m ago")
            }
        } else {
            stale = false
            text = language.text("chưa có dữ liệu quota", "no quota data yet")
        }
        return HStack(spacing: 4) {
            Image(systemName: stale ? "exclamationmark.triangle.fill" : "clock")
                .font(.system(size: 9, weight: .semibold))
            Text(text)
                .font(PrismTheme.fontCaption)
        }
        .foregroundStyle(stale ? PrismTheme.statusWarn : PrismTheme.labelSecondary)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(text)
    }
}

/// Forecast against the reset deadline for one window.
struct QuotaRunway {
    let minutesToEmpty: Double
    let minutesUntilReset: Double
    let confidence: String

    /// True when the window is projected to drain before it resets.
    var runsOutBeforeReset: Bool { minutesToEmpty < minutesUntilReset }

    /// Marker position on the bar: how much of the runway is consumed.
    var fraction: Double {
        guard minutesUntilReset > 0 else { return 1 }
        return min(1, max(0, minutesToEmpty / minutesUntilReset))
    }
}

/// Thin runway bar: green when the window outlives its reset, orange when it runs out early.
struct QuotaRunwayBar: View {
    let runway: QuotaRunway
    @EnvironmentObject private var language: LanguageStore

    var body: some View {
        let confident = runway.confidence != "low"
        let tint: Color = !confident
            ? PrismTheme.labelSecondary
            : (runway.runsOutBeforeReset ? PrismTheme.statusWarn : PrismTheme.statusOK)
        let caption = !confident
            ? language.text("chưa đủ mẫu để dự báo", "not enough samples to forecast")
            : (runway.runsOutBeforeReset
                ? language.text("dự báo cạn trước khi reset", "forecast: empties before reset")
                : language.text("dự báo đủ tới lúc reset", "forecast: lasts until reset"))

        return VStack(alignment: .leading, spacing: 3) {
            GeometryReader { geometry in
                ZStack(alignment: .leading) {
                    Capsule().fill(PrismTheme.trackFill)
                    Capsule()
                        .fill(tint.opacity(0.85))
                        .frame(width: max(4, geometry.size.width * runway.fraction))
                }
            }
            .frame(height: 4)
            Text(caption)
                .font(PrismTheme.fontCaption)
                .foregroundStyle(tint)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(caption)
    }
}
