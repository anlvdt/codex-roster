import SwiftUI

/// Displayed account slice for the menu-bar popover switchboard.
struct MenuBarDisplayedRoster {
    let accounts: [SavedAccount]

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

/// Menu-bar popover: how long the active account lasts, then everyone else on the same clock.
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
    @State private var openRowID: UUID?
    @State private var isSearchVisible = false
    @State private var searchQuery = ""
    @State private var dismissedStaleIDs: Set<UUID> = []
    @FocusState private var isSearchFocused: Bool

    var openSettings: () -> Void = {}
    var openOperations: () -> Void = {}
    var openAddAccountFlow: () -> Void = {}
    /// Must receive the clicked row's account ID — never pick "first requiresLogin".
    var openReloginFlow: (UUID) -> Void = { _ in }
    var openBackupFlow: (BackupOperation) -> Void = { _ in }
    var openEditAccount: (SavedAccount) -> Void = { _ in }
    var openAbout: () -> Void = {}

    private var activeAccount: SavedAccount? {
        store.accounts.first { $0.isActive && !$0.archived }
    }

    private var isSearching: Bool {
        isSearchVisible && !searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var archivedCount: Int { store.accounts.filter(\.archived).count }

    private var names: [UUID: String] { RosterNames.resolve(store.accounts.filter { !$0.archived }) }

    private func name(_ account: SavedAccount) -> String { names[account.id] ?? account.displayName }

    private func sections(now: Date) -> [RosterTimelineSection] {
        let matching = MenuBarDisplayedRoster(
            accounts: store.accounts, filter: rosterFilter, searchQuery: isSearchVisible ? searchQuery : ""
        ).accounts
        return RosterTimelineSection.sections(
            from: store.sortedAccounts(matching), includeActive: isSearching, now: now
        )
    }

    /// Suggestion only: auto-switch re-checks live quota and ranks on its own.
    private func suggestedAccount(now: Date) -> SavedAccount? {
        let ready = store.sortedAccounts(store.accounts.filter { $0.triage == .ready && !$0.isActive })
        return ready.first { !$0.planBand.isFree && !$0.hasRedStaleUpdate(now: now) }
            ?? ready.first { !$0.planBand.isFree }
            ?? ready.first { !$0.hasRedStaleUpdate(now: now) }
            ?? ready.first
    }

    private func shortcuts(_ sections: [RosterTimelineSection]) -> [UUID: Int] {
        let switchable = sections.flatMap(\.accounts).filter {
            !$0.archived && !$0.isActive && ($0.isUsableForSwitch || $0.restingHasBankedReset)
                && !$0.requiresLogin && !$0.usageErrorBlocksActivation
        }
        return Dictionary(uniqueKeysWithValues: switchable.prefix(9).enumerated().map { ($1.id, $0 + 1) })
    }

    private func animate(_ change: () -> Void) {
        if reduceMotion { change() } else { withAnimation(.easeOut(duration: 0.16), change) }
    }

    private func toggleSearch() {
        isSearchVisible.toggle()
        if isSearchVisible {
            DispatchQueue.main.async { isSearchFocused = true }
        } else {
            searchQuery = ""
            isSearchFocused = false
        }
    }

    var body: some View {
        // Lanes are drawn against the clock, so they have to move with it.
        TimelineView(.periodic(from: .now, by: 30)) { timeline in
            content(now: timeline.date)
        }
        .frame(width: MenuBarRosterLayout.popoverWidth(expanded: isRosterExpanded))
        .fixedSize(horizontal: false, vertical: true)
        .background(TimelinePalette.background)
        .tint(TimelinePalette.quota)
        .background(hiddenShortcuts)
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

    private func content(now: Date) -> some View {
        let emptyAt = QuotaTimeline.emptyDate(active: activeAccount, forecast: store.quotaForecast, now: now)
        let outlook = QuotaOutlook.resolve(accounts: store.accounts, names: names, emptyAt: emptyAt, now: now)
        let sections = sections(now: now)
        let sortedReady = store.sortedAccounts(store.accounts.filter { $0.triage == .ready && !$0.isActive })
        let staleSuggestion = StaleArchiveSuggestion.resolve(
            accounts: store.accounts, sortedReady: sortedReady, now: now
        )
        let visibleStaleSuggestion = staleSuggestion.flatMap { suggestion in
            suggestion.allStaleIDs.isSubset(of: dismissedStaleIDs) ? nil : suggestion
        }
        return VStack(alignment: .leading, spacing: 0) {
            header(outlook, now: now)
                .padding(.horizontal, 16)
            if let visibleStaleSuggestion {
                staleArchiveBanner(visibleStaleSuggestion, now: now)
                    .padding(.horizontal, 16)
                    .padding(.top, 8)
            }
            if let notice {
                noticeRow(notice)
                    .padding(.horizontal, 16)
                    .padding(.top, 8)
            }
            if activeAccount != nil {
                VStack(spacing: 2) {
                    axisRow(now: now)
                    activeRow(
                        now: now,
                        emptyAt: emptyAt,
                        handover: outlook.handover,
                        nextCandidate: staleSuggestion?.nextCandidate ?? suggestedAccount(now: now)
                    )
                }
                .padding(.top, 12)
            }
            if isSearchVisible { searchField.padding(.horizontal, 16).padding(.top, 8) }
            list(sections, now: now, handover: outlook.handover)
            footer
                .padding(.top, 8)
        }
        .padding(.top, 12)
        .padding(.bottom, 8)
    }

    // MARK: - Headline

    private func header(_ outlook: QuotaOutlook, now: Date) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .top, spacing: 4) {
                Text(headline(outlook))
                    .font(.system(size: 20, weight: .semibold))
                    .tracking(-0.2)
                    .foregroundStyle(TimelinePalette.ink)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityAddTraits(.isHeader)
                TimelineIconButton(
                    systemName: "arrow.clockwise",
                    help: language.text("Làm mới tất cả quota", "Refresh all quotas"),
                    busy: store.isBusyForActions,
                    action: refreshEverything
                )
                .disabled(store.isBusyForActions || store.accounts.isEmpty)
                TimelineIconButton(
                    systemName: "plus",
                    help: language.text("Thêm tài khoản (⌘⇧N)", "Add accounts (⌘⇧N)"),
                    action: openAddAccountFlow
                )
                .keyboardShortcut("n", modifiers: [.command, .shift])
                moreActionsMenu
            }
            HStack(spacing: 10) {
                statusLine(outlook, now: now)
                    .frame(maxWidth: .infinity, alignment: .leading)
                headerAction(outlook, now: now)
            }
            .frame(minHeight: 28)
        }
    }

    private func headline(_ outlook: QuotaOutlook) -> String {
        switch outlook {
        case .noSession:
            return store.accounts.isEmpty
                ? language.text("Thêm tài khoản đầu tiên", "Add your first account")
                : language.text("Chưa chọn tài khoản nào", "No account in use")
        case .needsLogin(let name):
            return language.text("\(name) cần đăng nhập lại", "\(name) needs to sign in again")
        case .needsRecovery(let name):
            return language.text("\(name) cần phục hồi dữ liệu", "\(name) needs recovery")
        case .lastsUntil(let name, let date):
            let time = TimelineCopy.clock(date.roundedToFiveMinutes, language.language)
            return language.text("\(name) dùng được đến khoảng \(time)", "\(name) lasts until about \(time)")
        case .percentLeft(let name, let percent):
            return language.text("\(name) còn \(percent)% quota", "\(name) has \(percent)% left")
        case .onCredits(let name):
            return language.text("\(name) đang dùng tín dụng", "\(name) is running on credits")
        case .noData(let name):
            return language.text("\(name) chưa có dữ liệu quota", "No quota data for \(name) yet")
        case .depleted(let name):
            return language.text("\(name) đã hết quota", "\(name) is out of quota")
        case .allOut(let until?, _):
            let time = TimelineCopy.clock(until, language.language)
            return language.text("Hết quota đến \(time)", "Out of quota until \(time)")
        case .allOut:
            return language.text("Mọi tài khoản đã hết quota", "Every account is out of quota")
        }
    }

    @ViewBuilder
    private func statusLine(_ outlook: QuotaOutlook, now: Date) -> some View {
        Group {
            if store.isSwitching {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.mini)
                    Text(store.switchPhaseMessage ?? language.text("Đang chuyển tài khoản…", "Switching account…"))
                }
            } else if let toast = store.toast {
                Label(
                    toast.text,
                    systemImage: toast.kind == .success ? "checkmark" : "exclamationmark.triangle.fill"
                )
                .foregroundStyle(toast.kind == .success ? TimelinePalette.ink : TimelinePalette.low)
            } else {
                Text(autoSwitchProgress ?? followUp(outlook, now: now))
            }
        }
        .font(.system(size: 13))
        .foregroundStyle(TimelinePalette.secondary)
        .lineLimit(2)
        .fixedSize(horizontal: false, vertical: true)
    }

    private func followUp(_ outlook: QuotaOutlook, now: Date) -> String {
        if case .allOut(_, let first) = outlook {
            return first.map { language.text("\($0) có lại sớm nhất.", "\($0) comes back first.") }
                ?? language.text("Làm mới để kiểm tra lại.", "Refresh to check again.")
        }
        guard !store.accounts.isEmpty else {
            return language.text("Theo dõi quota và chuyển phiên từ thanh menu.", "Track quota and switch sessions from the menu bar.")
        }
        guard let next = suggestedAccount(now: now).map(name) else {
            return language.text("Chưa có tài khoản nào khác sẵn sàng.", "No other account is ready.")
        }
        return store.autoSwitchWhenExhausted
            ? language.text("Tự chuyển khi hết. Gợi ý tiếp theo: \(next).", "Switches when it runs out. Suggested next: \(next).")
            : language.text("Gợi ý tiếp theo: \(next).", "Suggested next: \(next).")
    }

    /// Auto-switch states that need a word right now; steady states stay silent.
    private var autoSwitchProgress: String? {
        guard store.autoSwitchWhenExhausted else { return nil }
        switch store.autoSwitchState {
        case .some(.bankedResetAvailable(let account, let count, _)):
            return language.text("\(account) còn \(count) lượt reset dự phòng.", "\(account) has \(count) banked resets.")
        case .some(.switched(let name)):
            return language.text("Đã chuyển sang \(name).", "Switched to \(name).")
        case .some(.switchingAccount), .some(.closingDesktop), .some(.relaunchingDesktop):
            return language.text("Đang chuyển…", "Switching…")
        case .some(.waitingForProcesses):
            return language.text("Hãy thoát ChatGPT để chuyển tài khoản.", "Quit ChatGPT to finish switching.")
        case .some(.generationInProgress):
            return language.text("Chờ phiên đang chạy xong…", "Waiting for the running session…")
        case .some(.waitingForLogin):
            return language.text("Tạm dừng tự chuyển khi đang đăng nhập.", "Auto-switch is paused while signing in.")
        case .some(.desktopRelaunchFailed), .some(.checkFailed):
            return language.text("Tự chuyển bị lỗi. Làm mới để thử lại.", "Auto-switch failed. Refresh to retry.")
        case .some(.allAccountsExhausted), .none:
            return nil
        }
    }

    @ViewBuilder
    private func headerAction(_ outlook: QuotaOutlook, now: Date) -> some View {
        switch outlook {
        case .needsLogin:
            if let id = activeAccount?.id {
                primaryButton(language.text("Đăng nhập lại", "Sign in again")) { openReloginFlow(id) }
            }
        case .noSession where store.accounts.isEmpty:
            primaryButton(language.text("Thêm tài khoản", "Add accounts"), action: openAddAccountFlow)
        default:
            if let target = suggestedAccount(now: now) {
                primaryButton(language.text("Chuyển ngay", "Switch now")) { activate(target.id) }
                    .help(language.text("Chuyển sang \(name(target))", "Switch to \(name(target))"))
                    .accessibilityLabel(language.text("Chuyển ngay sang \(name(target))", "Switch now to \(name(target))"))
                    .disabled(store.isBusyForActions || store.isWorking)
            }
        }
    }

    private func primaryButton(_ title: String, action: @escaping () -> Void) -> some View {
        Button {
            PrismTheme.triggerHaptic()
            action()
        } label: {
            Text(title)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(TimelinePalette.onQuota)
                .padding(.horizontal, 12)
                .frame(height: 28)
                .background(RoundedRectangle(cornerRadius: 6).fill(TimelinePalette.quota))
        }
        .buttonStyle(TactilePillButtonStyle())
        .fixedSize()
    }

    private func activate(_ id: UUID) {
        guard let target = accountForContextMenuAction(in: store.accounts, capturedID: id) else { return }
        openRowID = nil
        store.activate(target, force: true)
    }

    private func refreshEverything() {
        store.refreshUsage(scope: .allSaved)
        store.refreshTokenUsage(silently: true)
        store.refreshQuotaHistory(silently: true)
        store.refreshResetOutlook(silently: true)
        store.refreshResetTimeline(silently: true)
        store.refreshResetJuice(silently: true)
        store.refreshOpenAIStatus(silently: true)
    }

    // MARK: - Notice

    /// Only what the headline and the sections do not already say.
    private var notice: String? {
        if store.openAIStatus?.isOperational == false {
            return language.text("OpenAI đang có sự cố.", "OpenAI is having an incident.")
        }
        if let resume = store.sessionResumeCaption { return resume }
        switch NextAction.resolve(in: store) {
        case let action where action.isBankedResetAdvice: return action.compactCaption(language: language)
        default: return nil
        }
    }

    private func noticeRow(_ text: String) -> some View {
        Label(text, systemImage: "info.circle")
            .font(.system(size: 12))
            .foregroundStyle(TimelinePalette.ink)
            .lineLimit(2)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func staleArchiveBanner(_ suggestion: StaleArchiveSuggestion, now: Date) -> some View {
        let title: String
        let detail: String
        let actionTitle: String?
        let action: (() -> Void)?

        if let active = suggestion.activeStale {
            let age = active.usageAgeMinutes(now: now).map { TimelineCopy.staleAge(minutes: $0, language.language) }
                ?? language.text("Lỗi cập nhật", "Update error")
            title = "\(name(active)) · \(age)"
            if let next = suggestion.nextCandidate {
                let extraCount = suggestion.inactiveStale.count
                if extraCount > 0 {
                    detail = language.text(
                        "Gợi ý cất tài khoản này và chuyển sang \(name(next)) (còn \(extraCount) tk khác cũng cũ).",
                        "Suggest archiving this account and switching to \(name(next)) (\(extraCount) more stale)."
                    )
                } else {
                    detail = language.text(
                        "Gợi ý cất tài khoản này và chuyển sang \(name(next)).",
                        "Suggest archiving this account and switching to \(name(next))."
                    )
                }
                actionTitle = language.text("Cất & chuyển", "Archive & switch")
                action = { store.archiveAndSwitch(active, to: next) }
            } else {
                detail = language.text(
                    "Không cập nhật được quota. Hãy thêm hoặc chọn tài khoản khác trước khi cất.",
                    "Quota hasn't updated. Switch to another account before archiving."
                )
                actionTitle = language.text("Làm mới", "Refresh")
                action = { refreshEverything() }
            }
        } else if suggestion.inactiveStale.count == 1, let first = suggestion.inactiveStale.first {
            let age = first.usageAgeMinutes(now: now).map { TimelineCopy.compactAge(minutes: $0, language.language) } ?? "—"
            title = language.text("\(name(first)) báo cập nhật cũ", "\(name(first)) has a stale update")
            detail = language.text(
                "Cập nhật cách đây \(age). Gợi ý cất tài khoản này.",
                "Last updated \(age) ago. Suggest archiving it."
            )
            actionTitle = language.text("Cất", "Archive")
            action = { store.archive(first) }
        } else {
            let count = suggestion.inactiveStale.count
            title = language.text(
                "\(count) tài khoản báo cập nhật đỏ quá hạn",
                "\(count) accounts have red stale updates"
            )
            detail = language.text(
                "Gợi ý cất để giữ danh sách gọn và tránh chuyển nhầm.",
                "Suggest archiving them to keep the roster clean."
            )
            actionTitle = language.text("Cất tất cả (\(count))", "Archive all (\(count))")
            action = { store.setArchived(suggestion.inactiveStale, archived: true) }
        }

        return HStack(alignment: .center, spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(TimelinePalette.low)
            VStack(alignment: .leading, spacing: 1.5) {
                Text(title)
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(TimelinePalette.low)
                    .lineLimit(1)
                Text(detail)
                    .font(.system(size: 11))
                    .foregroundStyle(TimelinePalette.ink.opacity(0.85))
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if let actionTitle, let action {
                Button {
                    PrismTheme.triggerHaptic()
                    action()
                } label: {
                    Text(actionTitle)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(TimelinePalette.onQuota)
                        .padding(.horizontal, 9)
                        .frame(height: 24)
                        .background(RoundedRectangle(cornerRadius: 5, style: .continuous).fill(TimelinePalette.low))
                }
                .buttonStyle(TactilePillButtonStyle())
                .disabled(store.isBusyForActions || store.isWorking)
                .fixedSize()
            }
            Button {
                dismissedStaleIDs.formUnion(suggestion.allStaleIDs)
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(TimelinePalette.secondary)
                    .frame(width: 20, height: 20)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(language.text("Ẩn gợi ý", "Dismiss suggestion"))
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(TimelinePalette.low.opacity(0.10))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(TimelinePalette.low.opacity(0.30), lineWidth: 0.75)
        )
    }

    // MARK: - Lanes

    private func axisRow(now: Date) -> some View {
        TimelineColumns {
            freshness(now: now)
        } lane: {
            TimelineAxis(now: now, language: language.language)
        } week: {
            Text(language.text("Tuần", "Week"))
        }
        .font(.system(size: 11))
        .foregroundStyle(TimelinePalette.secondary)
        .padding(.horizontal, 16)
    }

    private func freshness(now: Date) -> some View {
        let fetched = activeAccount?.usage?.fetchedAt?.value
        let minutes = fetched.map { Int(max(0, now.timeIntervalSince($0)) / 60) }
        let text = minutes.map { TimelineCopy.staleAge(minutes: $0, language.language) }
        return Text(text ?? "")
            .foregroundStyle((minutes ?? 0) > SavedAccount.activeStaleUpdateMinutes ? TimelinePalette.low : TimelinePalette.secondary)
            .lineLimit(1)
            .minimumScaleFactor(0.85)
    }

    @ViewBuilder
    private func activeRow(now: Date, emptyAt: Date?, handover: Date?, nextCandidate: SavedAccount?) -> some View {
        if let account = activeAccount {
            RosterTimelineRow(
                account: account, name: name(account), now: now, emptyAt: emptyAt, handover: handover, isProminent: true,
                shortcutIndex: nil, isOpen: openRowID == account.id,
                nextCandidateForArchive: nextCandidate,
                toggle: { toggleRow(account.id) },
                openEditAccount: openEditAccount, openReloginFlow: openReloginFlow
            )
        }
    }

    private func toggleRow(_ id: UUID) {
        animate { openRowID = openRowID == id ? nil : id }
    }

    @ViewBuilder
    private func list(_ sections: [RosterTimelineSection], now: Date, handover: Date?) -> some View {
        if store.accounts.isEmpty, store.hasLoadedAccounts {
            // The headline already invites the first account.
            Color.clear.frame(height: 8)
        } else if sections.isEmpty {
            emptyList
                .padding(.horizontal, 16)
                .padding(.vertical, 16)
        } else {
            let shortcuts = shortcuts(sections)
            let names = names
            let rowIsOpen = sections.contains { $0.accounts.contains { $0.id == openRowID } }
            let height = MenuBarRosterLayout.listHeight(
                sectionCounts: sections.map(\.accounts.count), hasOpenRow: rowIsOpen, expanded: isRosterExpanded
            )
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(sections) { section in
                        sectionHeader(for: section)
                            .padding(.bottom, 3)
                            .frame(height: MenuBarRosterLayout.sectionHeaderHeight, alignment: .bottomLeading)
                            .padding(.horizontal, 16)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .overlay {
                                // Stop the line after the last section that still draws lanes.
                                if section.hasLanes(now: now) { HandoverLine(handover: handover, now: now) }
                            }
                            .accessibilityAddTraits(.isHeader)
                        ForEach(section.accounts) { account in
                            RosterTimelineRow(
                                account: account, name: names[account.id] ?? account.displayName, now: now, emptyAt: nil, handover: handover, isProminent: false,
                                shortcutIndex: isSearchVisible ? nil : shortcuts[account.id],
                                isOpen: openRowID == account.id,
                                nextCandidateForArchive: nil,
                                toggle: { toggleRow(account.id) },
                                openEditAccount: openEditAccount, openReloginFlow: openReloginFlow
                            )
                        }
                    }
                }
                // Always-visible scroll bars must not narrow the lanes away from the axis.
                .frame(width: MenuBarRosterLayout.popoverWidth(expanded: isRosterExpanded))
            }
            .frame(height: height)
        }
    }

    private func sectionHeader(for section: RosterTimelineSection) -> some View {
        let count = section.accounts.count
        let summary: String = {
            switch section.kind {
            case .ready:
                let order: [(AccountPlanBand, String)] = [
                    (.pro, "Pro"), (.plus, "Plus"), (.team, "Team"),
                    (.business, "Biz"), (.enterprise, "Ent"), (.edu, "Edu"), (.other, language.text("Khác", "Other")),
                ]
                let counts = Dictionary(grouping: section.accounts, by: \.planBand).mapValues(\.count)
                let parts = order.compactMap { band, label in
                    counts[band].map { "\($0) \(label)" }
                }
                return parts.isEmpty ? "\(count)" : parts.joined(separator: " · ")
            case .readyFree:
                return language.text("\(count) · Không tự chuyển", "\(count) · No auto-switch")
            case .active:
                return ""
            case .waiting, .needsAction, .archived:
                return "\(count)"
            }
        }()
        return HStack(spacing: 8) {
            Text(title(of: section.kind))
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(section.kind == .ready ? TimelinePalette.ink : TimelinePalette.secondary)
            Spacer(minLength: 0)
            if !summary.isEmpty {
                Text(summary)
                    .font(.system(size: 10.5).monospacedDigit())
                    .foregroundStyle(TimelinePalette.secondary)
            }
        }
    }

    private func title(of kind: RosterTimelineSection.Kind) -> String {
        switch kind {
        case .active: language.text("Đang dùng", "In use")
        case .ready: language.text("Plus / Pro / Team", "Plus / Pro / Team")
        case .readyFree: language.text("Free", "Free")
        case .waiting: language.text("Chờ reset", "Waiting for reset")
        case .needsAction: language.text("Cần xử lý", "Needs attention")
        case .archived: language.text("Đã cất", "Archived")
        }
    }

    @ViewBuilder
    private var emptyList: some View {
        if !store.hasLoadedAccounts {
            HStack(spacing: 8) {
                if store.didFailInitialLoad {
                    Text(language.text("Không tải được danh sách tài khoản.", "Couldn't load saved accounts."))
                    Spacer(minLength: 8)
                    Button(language.text("Thử lại", "Retry")) { store.refresh() }.controlSize(.small)
                } else {
                    ProgressView().controlSize(.small)
                    Text(language.text("Đang tải danh sách tài khoản…", "Loading saved accounts…"))
                }
            }
            .font(.system(size: 12))
            .foregroundStyle(TimelinePalette.secondary)
        } else if isSearching {
            RosterEmptyState(
                title: language.text("Không tìm thấy tài khoản", "No search matches"),
                detail: language.text("Thử tên, email, gói hoặc workspace khác.", "Try another name, email, plan, or workspace."),
                actionTitle: language.text("Xóa tìm kiếm", "Clear search")
            ) { searchQuery = "" }
        } else if rosterFilter != .all {
            RosterEmptyState(
                title: language.text("Không có tài khoản phù hợp", "No matching accounts"),
                detail: language.text("Không có tài khoản nào khác trong mục này.", "There are no other accounts in this view."),
                actionTitle: language.text("Xem tất cả", "Show all")
            ) { rosterFilter = .all }
        } else {
            RosterEmptyState(
                title: language.text("Chưa có tài khoản nào khác", "No other accounts"),
                detail: language.text("Thêm tài khoản để có chỗ chuyển sang khi hết quota.", "Add one so there is somewhere to switch when quota runs out."),
                actionTitle: language.text("Thêm tài khoản", "Add accounts"),
                action: openAddAccountFlow
            )
        }
    }

    private var searchField: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass").foregroundStyle(TimelinePalette.secondary)
            TextField(
                language.text("Tên, email, gói hoặc workspace", "Name, email, plan, or workspace"),
                text: $searchQuery
            )
            .textFieldStyle(.plain)
            .focused($isSearchFocused)
            .onExitCommand(perform: toggleSearch)
            if !searchQuery.isEmpty {
                Button { searchQuery = "" } label: { Image(systemName: "xmark.circle.fill") }
                    .buttonStyle(.plain)
                    .foregroundStyle(TimelinePalette.secondary)
                    .accessibilityLabel(language.text("Xóa tìm kiếm", "Clear search"))
            }
        }
        .font(.system(size: 12))
        .padding(.horizontal, 10)
        .frame(height: 28)
        .background(RoundedRectangle(cornerRadius: 6).fill(TimelinePalette.hover))
        .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(isSearchFocused ? TimelinePalette.quota : .clear))
    }

    // MARK: - Footer

    private var footer: some View {
        VStack(spacing: 8) {
            Rectangle().fill(TimelinePalette.line).frame(height: 1)
            HStack(spacing: 14) {
                automationToggle(
                    language.text("Tự chuyển", "Auto-switch"), isOn: store.autoSwitchWhenExhausted,
                    help: language.text(
                        "Hết quota thì chuyển sang tài khoản còn dùng được và mở lại ChatGPT Desktop",
                        "When quota runs out, switch to a usable account and relaunch ChatGPT Desktop"
                    ),
                    set: { store.setAutoSwitchWhenExhausted($0) }
                )
                .disabled(store.isBusyForActions || store.isCheckingAutoSwitch)
                automationToggle(
                    language.text("Tự tiếp tục", "Auto-resume"), isOn: store.autoResumeSession,
                    help: language.text(
                        "Sau khi chuyển tài khoản hoặc có lại quota: tiếp tục các phiên bị dừng vì hết quota trong khoảng 6 giờ",
                        "After switching or quota recovery: continue sessions stopped by the usage limit within about 6 hours"
                    ),
                    set: { store.setAutoResumeSession($0) }
                )
                .disabled(store.isBusyForActions)
                Spacer(minLength: 0)
                TimelineIconButton(
                    systemName: "magnifyingglass",
                    help: language.text("Tìm tài khoản (⌘F)", "Search accounts (⌘F)"),
                    isOn: isSearchVisible, action: toggleSearch
                )
                .keyboardShortcut("f", modifiers: .command)
                if rosterFilter != .all {
                    footerLink(language.text("Xem tất cả", "Show all")) { rosterFilter = .all }
                } else if archivedCount > 0 {
                    footerLink(language.text("\(archivedCount) đã cất", "\(archivedCount) archived")) { rosterFilter = .archived }
                }
            }
            .padding(.horizontal, 16)
        }
        .font(.system(size: 12))
        .foregroundStyle(TimelinePalette.secondary)
    }

    private func footerLink(_ title: String, action: @escaping () -> Void) -> some View {
        Button {
            openRowID = nil
            action()
        } label: {
            Text(title).frame(height: 26).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .pointingHandCursor()
    }

    private func automationToggle(
        _ title: String, isOn: Bool, help: String, set: @escaping @MainActor @Sendable (Bool) -> Void
    ) -> some View {
        HStack(spacing: 6) {
            // Wrapped in a closure: Swift 6.3 crashes converting the stored function itself.
            Toggle("", isOn: Binding(get: { isOn }, set: { set($0) }))
                .toggleStyle(PrismGreenSwitchToggleStyle(onColor: TimelinePalette.quota))
                .labelsHidden()
                .accessibilityLabel(title)
            Text(title).fixedSize().accessibilityHidden(true)
        }
        .help(help)
    }

    /// Menu items do not register their shortcuts until the menu has been opened.
    private var hiddenShortcuts: some View {
        Group {
            Button("") { isPinnedLive.toggle() }.keyboardShortcut("p", modifiers: .command)
            Button("") { openSettings() }.keyboardShortcut(",", modifiers: .command)
        }
        .opacity(0)
        .accessibilityHidden(true)
    }

    // MARK: - More actions

    private var moreActionsMenu: some View {
        Menu {
            if let active = activeAccount, active.hasLunaReserve, !store.isLunaReserveActive(for: active) {
                Button(language.text("Bật Luna Reserve", "Enable Luna Reserve")) { store.enableLunaReserve(active) }
            }
            if let summary = store.tokenUsage {
                let today = formatTokenMetric(summary.today, in: language.language)
                let week = formatTokenMetric(summary.last7Days, in: language.language)
                Button(language.text("Token: \(today) hôm nay, \(week) trong 7 ngày", "Tokens: \(today) today, \(week) in 7 days"), action: openOperations)
            }
            if let outlook = store.resetOutlook {
                Button(ResetOutlookPresentation.headline(outlook, language: language.language)) {
                    openURL(trustedResetSourceURL(outlook.sourceUrl) ?? URL(string: "https://codex-resets.com")!)
                }
            }
            Divider()
            Picker(language.text("Hiển thị", "Show"), selection: filterSelection) {
                Text(language.text("Tất cả", "All")).tag(0)
                Text(language.text("Dùng được ngay", "Ready now")).tag(1)
                Text(language.text("Chưa xác minh quota", "Unverified quota")).tag(2)
                Text(language.text("Cần xử lý", "Needs attention")).tag(3)
                Text(language.text("Đã cất", "Archived")).tag(4)
            }
            .pickerStyle(.menu)
            Picker(language.text("Sắp xếp", "Sort by"), selection: Binding(
                get: { store.accountSortMode }, set: { store.setAccountSortMode($0) }
            )) {
                ForEach(AccountSortMode.allCases) { Text($0.title(in: language.language)).tag($0) }
            }
            .pickerStyle(.menu)
            Toggle(language.text("Mở rộng cửa sổ", "Larger window"), isOn: $isRosterExpanded)
            Toggle(language.text("Ghim cửa sổ (⌘P)", "Keep open (⌘P)"), isOn: $isPinnedLive)
            Divider()
            Button(language.text("Mở lại ChatGPT Desktop để đồng bộ phiên", "Relaunch ChatGPT Desktop to resync")) {
                store.resyncChatGPTDesktop()
            }
            .disabled(store.isWorking || store.isBusyForActions)
            Button(language.text("Xuất sao lưu…", "Export backup…")) { openBackupFlow(.export) }
            Button(language.text("Nhập sao lưu…", "Import backup…")) { openBackupFlow(.import) }
            Divider()
            Button(language.text("Cài đặt…", "Settings…"), action: openSettings)
            Button(language.text("Vận hành…", "Operations…"), action: openOperations)
            updateMenuItems
            Button(language.text("Giới thiệu", "About"), action: openAbout)
            Divider()
            Button(language.text("Thoát Codex Roster", "Quit Codex Roster")) { NSApplication.shared.terminate(nil) }
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(TimelinePalette.secondary)
                .frame(width: 26, height: 26)
                .contentShape(Rectangle())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .frame(width: 26, height: 26)
        .overlay(alignment: .topTrailing) {
            if case .available = updater.state {
                Circle().fill(TimelinePalette.quota).frame(width: 6, height: 6).accessibilityHidden(true)
            }
        }
        .help(language.text("Thao tác khác", "More actions"))
        .accessibilityLabel(language.text("Thao tác khác", "More actions"))
    }

    private var filterSelection: Binding<Int> {
        let filters: [RosterListFilter] = [.all, .triage(.ready), .deferredUnverified, .triage(.needsAction), .archived]
        return Binding(
            get: { filters.firstIndex(of: rosterFilter) ?? 0 },
            set: { openRowID = nil; rosterFilter = filters[$0] }
        )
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
}

private extension Date {
    /// Forecasts are estimates; a to-the-minute time would overstate them.
    var roundedToFiveMinutes: Date {
        Date(timeIntervalSinceReferenceDate: (timeIntervalSinceReferenceDate / 300).rounded() * 300)
    }
}

/// One account on the shared axis. Captures its own account ID for every action.
private struct RosterTimelineRow: View {
    @EnvironmentObject private var store: AccountStore
    @EnvironmentObject private var language: LanguageStore

    let account: SavedAccount
    let name: String
    let now: Date
    let emptyAt: Date?
    let handover: Date?
    /// The active account: taller lane, stronger color, state spelled out.
    let isProminent: Bool
    let shortcutIndex: Int?
    let isOpen: Bool
    let nextCandidateForArchive: SavedAccount?
    let toggle: () -> Void
    let openEditAccount: (SavedAccount) -> Void
    let openReloginFlow: (UUID) -> Void
    @State private var showsDetails = false
    @State private var isHovered = false

    var body: some View {
        let targetID = account.id
        let lane = QuotaTimeline.lane(for: account, now: now, emptyAt: emptyAt)
        let state = TimelineCopy.quotaState(account, lane: lane, now: now, language.language)
        let isStale = account.hasRedStaleUpdate(now: now)
        let rowHeight: CGFloat = isProminent ? 56 : MenuBarRosterLayout.rowHeight

        return VStack(spacing: 0) {
            Button(action: toggle) {
                TimelineColumns {
                    if isProminent {
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 5) {
                                Text(name)
                                    .font(.system(size: 13, weight: .semibold))
                                    .lineLimit(1)
                                PlanTierBadgeView(band: account.planBand, planLabel: account.planLabel)
                            }
                            Text(state)
                                .font(.system(size: 11.5).monospacedDigit())
                                .foregroundStyle(isStale ? TimelinePalette.low : TimelinePalette.secondary)
                                .minimumScaleFactor(0.85)
                        }
                    } else {
                        HStack(alignment: .center, spacing: 5) {
                            Text(shortcutIndex.map(String.init) ?? "")
                                .font(.system(size: 11).monospacedDigit())
                                .foregroundStyle(TimelinePalette.secondary)
                                .frame(width: 11, alignment: .leading)
                            Text(name)
                                .font(.system(size: 12.5, weight: .medium))
                                .lineLimit(1)
                                .truncationMode(.tail)
                            if isStale, let age = account.usageAgeMinutes(now: now) {
                                Text(TimelineCopy.compactAge(minutes: age, language.language))
                                    .font(.system(size: 9, weight: .semibold).monospacedDigit())
                                    .foregroundStyle(TimelinePalette.low)
                                    .padding(.horizontal, 4)
                                    .padding(.vertical, 1)
                                    .background(Capsule().fill(TimelinePalette.low.opacity(0.12)))
                                    .fixedSize()
                            }
                            Spacer(minLength: 2)
                            PlanTierBadgeView(band: account.planBand, planLabel: account.planLabel)
                        }
                    }
                } lane: {
                    QuotaLaneView(
                        lane: lane, now: now, handover: handover, height: isProminent ? 38 : 18, rowHeight: rowHeight,
                        remainingPercent: account.primaryQuotaWindow?.displayRemainingPercent,
                        isProminent: isProminent,
                        isStale: isStale,
                        recoveryDate: QuotaTimeline.recoveryDate(of: account, now: now),
                        language: language.language
                    )
                } week: {
                    WeeklyRemainingLabel(account: account, isStale: isStale)
                }
                .lineLimit(1)
                .foregroundStyle(TimelinePalette.ink)
                .padding(.horizontal, 16)
                .frame(height: rowHeight)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("\(account.email)\n\(state)")
            .accessibilityLabel(accessibilityText(state))
            .accessibilityHint(language.text("Mở thao tác cho tài khoản", "Shows account actions"))

            if isOpen { openActions(state: state) }
        }
        .background(isOpen || isHovered ? TimelinePalette.hover : .clear)
        .background { shortcutButton(targetID: targetID) }
        .onHover { isHovered = $0 }
        .popover(isPresented: $showsDetails) { accountDetails }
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

    private func accessibilityText(_ state: String) -> String {
        let week = account.usage?.weekly.map {
            language.text(", tuần còn \($0.displayRemainingPercent)%", ", week \($0.displayRemainingPercent)% left")
        }
        return "\(name), \(state)\(week ?? "")"
    }

    @ViewBuilder
    private func shortcutButton(targetID: UUID) -> some View {
        if let shortcutIndex {
            Button("") { activate(targetID) }
                .keyboardShortcut(KeyEquivalent(Character("\(shortcutIndex)")), modifiers: [])
                .disabled(store.isBusyForActions || store.isWorking)
                .opacity(0)
                .accessibilityHidden(true)
        }
    }

    private func activate(_ id: UUID) {
        PrismTheme.triggerHaptic()
        guard let target = accountForContextMenuAction(in: store.accounts, capturedID: id) else { return }
        store.activate(target, force: true)
    }

    private func openActions(state: String) -> some View {
        // The active row and sign-in rows already spell their state out above.
        let facts = [isProminent || account.requiresLogin ? nil : state, account.planLabel, account.displayWorkspaceBadge,
                     account.bankedResetCount > 0
                         ? language.text("\(account.bankedResetCount) reset dự phòng", "\(account.bankedResetCount) banked resets") : nil]
            .compactMap { $0 }.filter { !$0.isEmpty }
        return HStack(spacing: 14) {
            VStack(alignment: .leading, spacing: 1) {
                Text(account.email).truncationMode(.middle)
                Text(facts.joined(separator: ", "))
            }
            .lineLimit(1)
            .foregroundStyle(TimelinePalette.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
            if account.hasRedStaleUpdate(now: now) {
                if account.isActive, let next = nextCandidateForArchive {
                    action(language.text("Cất & chuyển", "Archive & switch"), tint: TimelinePalette.low) {
                        store.archiveAndSwitch(account, to: next)
                    }
                    .disabled(store.isBusyForActions || store.isWorking)
                } else if !account.isActive && !account.archived {
                    action(language.text("Cất", "Archive"), tint: TimelinePalette.low) {
                        store.archive(account)
                    }
                    .disabled(store.isBusyForActions || store.isWorking)
                }
            }
            if account.requiresLogin {
                action(language.text("Đăng nhập lại", "Sign in again")) { openReloginFlow(account.id) }
            } else if canOfferSwitch && !account.isActive {
                action(language.text("Chuyển sang", "Switch")) { activate(account.id) }
                    .help(manualSwitchHelp)
                    .disabled(store.isBusyForActions || store.isWorking)
            }
            action(language.text("Chi tiết", "Details")) { showsDetails = true }
        }
        .font(.system(size: 12))
        .padding(.leading, isProminent ? 16 : 34)
        .padding(.trailing, 16)
        .padding(.bottom, 6)
        .frame(height: MenuBarRosterLayout.rowDetailHeight)
    }

    private func action(_ title: String, tint: Color = TimelinePalette.quota, perform: @escaping () -> Void) -> some View {
        Button(action: perform) {
            Text(title)
                .fontWeight(.medium)
                .foregroundStyle(tint)
                .frame(height: 26)
                .contentShape(Rectangle())
        }
        .buttonStyle(TactilePillButtonStyle())
        .pointingHandCursor()
        .fixedSize()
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

    private var manualSwitchHelp: String {
        if account.hasDeferredAccessTokenRefresh {
            return language.text(
                "Quota chưa xác minh nhưng phiên vẫn chuyển được.",
                "Quota is unverified, but you can still switch to this session."
            )
        }
        if !account.isUsableForSwitch {
            return language.text(
                "Vẫn chuyển được dù tài khoản này đang hết quota.",
                "You can still switch even though this account is out of quota."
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
