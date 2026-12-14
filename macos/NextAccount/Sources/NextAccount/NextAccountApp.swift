import AppKit
import Darwin
import SwiftUI

private final class SingleInstanceGuard {
    private let descriptor: Int32

    init?() {
        let lockURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("com.codexroster.app-\(getuid()).lock")
        let descriptor = open(lockURL.path, O_CREAT | O_RDWR, S_IRUSR | S_IWUSR)
        guard descriptor >= 0 else { return nil }
        guard flock(descriptor, LOCK_EX | LOCK_NB) == 0 else {
            close(descriptor)
            return nil
        }
        self.descriptor = descriptor
    }

    deinit {
        flock(descriptor, LOCK_UN)
        close(descriptor)
    }
}

extension Notification.Name {
    static let requestShowDashboard = Notification.Name("codexRoster.requestShowDashboard")
    static let showDashboard = Notification.Name("codexRoster.showDashboard")
    static let showAddAccount = Notification.Name("codexRoster.showAddAccount")
    static let showReloginAccount = Notification.Name("codexRoster.showReloginAccount")
    static let exportBackup = Notification.Name("codexRoster.exportBackup")
    static let importBackup = Notification.Name("codexRoster.importBackup")
    static let toggleMenuBarPopover = Notification.Name("codexRoster.toggleMenuBarPopover")
    static let editAccount = Notification.Name("codexRoster.editAccount")
}

enum RosterSheetArbitration {
    static func canPresentAuxiliary(isBusy: Bool, auxiliaryActive: Bool, reloginActive: Bool) -> Bool {
        !isBusy && !auxiliaryActive && !reloginActive
    }
}

/// Keep the current presentation until its dismissal completes. Notifications
/// may append IDs, but must never replace the login already on screen.
struct ReloginPresentationQueue {
    private(set) var activeID: UUID?
    private(set) var pendingIDs: [UUID] = []

    mutating func enqueue(_ ids: [UUID]) {
        for id in ids where id != activeID && !pendingIDs.contains(id) {
            pendingIDs.append(id)
        }
    }

    mutating func takeNext(isBusy: Bool = false, validIDs: Set<UUID>) -> UUID? {
        guard !isBusy, activeID == nil else { return nil }
        while !pendingIDs.isEmpty {
            let id = pendingIDs.removeFirst()
            guard validIDs.contains(id) else { continue }
            activeID = id
            return id
        }
        return nil
    }

    mutating func didDismiss() { activeID = nil }
    mutating func cancelPending() { pendingIDs.removeAll() }
}

@MainActor
private final class AppDelegate: NSObject, NSApplicationDelegate {
    private var showDashboardObserver: NSObjectProtocol?
    private var menuBarController: MenuBarPopoverController?
    private var windowManager: RosterWindowManager?
    private var pendingDependencies: (AccountStore, LanguageStore, GitHubUpdater)?

    func configure(store: AccountStore, language: LanguageStore, updater: GitHubUpdater) {
        if menuBarController != nil { return }
        pendingDependencies = (store, language, updater)
        if NSApp.isRunning || isLaunched {
            setupControllerIfNeeded()
        }
    }

    private var isLaunched = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        isLaunched = true
        setupControllerIfNeeded()
        showDashboardObserver = DistributedNotificationCenter.default().addObserver(
            forName: .requestShowDashboard,
            object: nil,
            queue: .main
        ) { _ in
            NotificationCenter.default.post(name: .showDashboard, object: nil)
        }
        // Signal a pending self-update helper that this launch is healthy so it
        // can discard `.Codex Roster.previous.app` instead of rolling back.
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
            GitHubUpdater.markUpdateHealthy()
        }
    }

    private func setupControllerIfNeeded() {
        guard menuBarController == nil,
              let (store, language, updater) = pendingDependencies else { return }
        let manager = RosterWindowManager(store: store, language: language, updater: updater)
        RosterConsolePresenter.onOpenConsole = { [weak manager] tab in
            manager?.openConsole(tab: tab)
        }
        let controller = MenuBarPopoverController(
            store: store,
            language: language,
            updater: updater,
            windowManager: manager
        )
        windowManager = manager
        menuBarController = controller
        controller.start()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        NotificationCenter.default.post(name: .showDashboard, object: nil)
        return true
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        // Returning from Privacy › Accessibility after a re-sign should finish
        // any owned queues that were waiting on the Resume press. Call the store
        // directly: no SwiftUI scene is guaranteed to be alive in this menu-bar
        // app. Opening the popover also activates it, so stay silent until
        // access is granted instead of reopening System Settings every time.
        guard CodexComposerPlay.isTrusted else { return }
        pendingDependencies?.0.retryPendingResumePressesIfPossible()
    }

    // The distributed observer lives for the whole process: AppDelegate is
    // owned by the app for its lifetime, so there is nothing to tear down and a
    // nonisolated deinit cannot touch main-actor state.
}

private struct PointingHandCursor: ViewModifier {
    @State private var isHovering = false

    func body(content: Content) -> some View {
        content
            .onHover { hovering in
                // Only pop the cursor we pushed, so a stale exit event can't
                // unbalance the shared cursor stack.
                if hovering, !isHovering {
                    NSCursor.pointingHand.push()
                    isHovering = true
                } else if !hovering, isHovering {
                    NSCursor.pop()
                    isHovering = false
                }
            }
            .onDisappear {
                if isHovering {
                    NSCursor.pop()
                    isHovering = false
                }
            }
    }
}

private struct MenuBarHoverFeedback: ViewModifier {
    let cornerRadius: CGFloat
    @State private var isHovering = false

    func body(content: Content) -> some View {
        content
            .contentShape(RoundedRectangle(cornerRadius: cornerRadius))
            .background(
                isHovering ? Color.primary.opacity(0.10) : .clear,
                in: RoundedRectangle(cornerRadius: cornerRadius)
            )
            .onHover { isHovering = $0 }
    }
}

extension View {
    func pointingHandCursor() -> some View {
        modifier(PointingHandCursor())
    }

    func menuBarInteractive(cornerRadius: CGFloat = 8) -> some View {
        modifier(MenuBarHoverFeedback(cornerRadius: cornerRadius))
            .pointingHandCursor()
    }
}

@main
struct CodexRosterApp: App {
    private static let instanceGuard = SingleInstanceGuard()
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var store: AccountStore
    @StateObject private var language: LanguageStore
    @StateObject private var updater: GitHubUpdater

    init() {
        let store = AccountStore()
        let language = LanguageStore()
        let updater = GitHubUpdater()
        _store = StateObject(wrappedValue: store)
        _language = StateObject(wrappedValue: language)
        _updater = StateObject(wrappedValue: updater)
        guard Self.instanceGuard != nil else {
            DistributedNotificationCenter.default().postNotificationName(
                .requestShowDashboard,
                object: nil,
                userInfo: nil,
                deliverImmediately: true
            )
            NSRunningApplication.runningApplications(withBundleIdentifier: "com.codexroster.app")
                .first { $0.processIdentifier != getpid() }?
                .activate(options: [])
            DispatchQueue.main.async {
                NSApplication.shared.terminate(nil)
            }
            return
        }
        NSApplication.shared.setActivationPolicy(.accessory)
        appDelegate.configure(store: store, language: language, updater: updater)
    }

    var body: some Scene {
        Settings {
            RosterConsoleView()
                .environmentObject(store)
                .environmentObject(language)
                .environmentObject(updater)
                .environment(\.locale, language.language.locale)
        }
        .commands {
            CommandGroup(replacing: .appSettings) {
                Button(language.text("Cài đặt…", "Settings…")) {
                    RosterConsolePresenter.request(.settings)
                }
                .keyboardShortcut(",", modifiers: .command)
            }
            CommandGroup(replacing: .appInfo) {
                Button(language.text("Giới thiệu Codex Roster", "About Codex Roster")) {
                    RosterConsolePresenter.request(.about)
                }
            }
            CommandGroup(replacing: .newItem) {
                Button(language.text("Thêm tài khoản…", "Add accounts…")) {
                    NotificationCenter.default.post(name: .showAddAccount, object: nil)
                }
                .keyboardShortcut("n", modifiers: [.command, .shift])
            }
            CommandGroup(after: .newItem) {
                Button(language.text("Xuất bản sao lưu…", "Export backup…")) {
                    RosterConsolePresenter.requestBackup(.export)
                }
                Button(language.text("Nhập bản sao lưu…", "Import backup…")) {
                    RosterConsolePresenter.requestBackup(.import)
                }
            }
            CommandGroup(after: .toolbar) {
                Button(language.text("Làm mới", "Refresh")) { store.refresh() }
                    .keyboardShortcut("r", modifiers: .command)
                Button(language.text("Cập nhật quota đang dùng", "Refresh active quota")) {
                    store.refreshUsage(scope: .activeOnly)
                }
                .keyboardShortcut("u", modifiers: [.command, .shift])
                Button(language.text("Cập nhật quota tất cả", "Refresh all quotas")) {
                    store.refreshUsage(scope: .allSaved)
                }
                .keyboardShortcut("u", modifiers: [.command, .shift, .option])
            }
        }
    }
}

/// The single most useful thing the user can do right now. Derived from
/// `AccountTriage` buckets so Ops/notch never recommend contradictory actions.
/// Shared by Ops `NextActionBanner` and the notch next-action caption.
enum NextAction {
    case addAccount
    case switchTo(SavedAccount)
    case redeemBankedReset(SavedAccount, advice: RedeemResetAdvice)
    /// Banked is available, but a natural window resets soon — advise waiting.
    case preferWaitOverBankedReset(SavedAccount, advice: RedeemResetAdvice)
    case waitForReset(SavedAccount)
    case signIn([SavedAccount])
    case recover(SavedAccount)
    case retryQuota([SavedAccount])
    /// The active window is forecast to empty before it resets, and a ready
    /// account can take over (audit F wave 2).
    case switchBeforeDry(SavedAccount)
    case allClear(SavedAccount?)

    /// Ops drops the banner entirely when nothing needs the user.
    var isAllClear: Bool {
        if case .allClear = self { return true }
        return false
    }

    var isBankedResetAdvice: Bool {
        switch self {
        case .redeemBankedReset, .preferWaitOverBankedReset: true
        default: false
        }
    }

    /// Priority order: being blocked *right now* outranks housekeeping on other
    /// accounts, so an exhausted live session is resolved before sign-ins.
    @MainActor
    static func resolve(in store: AccountStore) -> NextAction {
        let accounts = store.accounts
        guard !accounts.isEmpty else { return .addAccount }
        let ready = store.sortedAccounts(accounts.filter { $0.triage == .ready })
        let signIn = accounts.filter { $0.triage == .needsAction && $0.requiresLogin }
        let recovery = accounts.filter { $0.triage == .needsAction && $0.requiresLocalRecovery }
        let transient = accounts.filter { $0.triage == .needsAction && $0.hasTransientUsageError }
        let resting = accounts.filter { $0.triage == .resting }
        let active = accounts.first(where: \.isActive)

        let needsReplacement = active == nil || active?.isExhaustedForSwitch == true
        if needsReplacement {
            if let candidate = ready.first { return .switchTo(candidate) }
            if let banked = store.sortedAccounts(resting.filter(\.restingHasBankedReset)).first {
                let advice = RedeemResetAdvice.evaluate(
                    fiveHour: banked.usage?.fiveHour,
                    weekly: banked.usage?.weekly,
                    banked: banked.usage?.bankedResets
                )
                if case .waitForNatural = advice {
                    return .preferWaitOverBankedReset(banked, advice: advice)
                }
                return .redeemBankedReset(banked, advice: advice)
            }
            if !signIn.isEmpty { return .signIn(signIn) }
            if let soonest = soonestReset(among: resting) { return .waitForReset(soonest) }
        }
        if !signIn.isEmpty { return .signIn(signIn) }
        if let account = recovery.first { return .recover(account) }
        if !transient.isEmpty { return .retryQuota(transient) }
        // Proactive hint: act before the user hits a wall. Only fires when the
        // forecast has a real estimate and a ready account exists.
        if let active,
           let candidate = ready.first,
           let forecast = store.quotaForecast?.fiveHour,
           // A low-confidence estimate (few samples, erratic burn) must not
           // trigger a suggestion; the runway bar treats it the same way.
           forecast.confidence != "low",
           let timeToEmpty = forecast.timeToEmptyMinutes,
           let resetAt = active.usage?.fiveHour?.resetAt.value
        {
            let minutesUntilReset = resetAt.timeIntervalSinceNow / 60
            if minutesUntilReset > 0, timeToEmpty < minutesUntilReset {
                return .switchBeforeDry(candidate)
            }
        }
        return .allClear(active)
    }

    @MainActor
    private static func soonestReset(among accounts: [SavedAccount]) -> SavedAccount? {
        accounts
            .compactMap { account -> (SavedAccount, Date)? in
                guard let reset = account.quotaWindowsForSwitch.map(\.resetAt.value).min() else { return nil }
                return (account, reset)
            }
            .min { $0.1 < $1.1 }?
            .0
    }

    @MainActor
    func headline(language: LanguageStore) -> String {
        switch self {
        case .addAccount:
            language.text("Thêm tài khoản đầu tiên", "Add your first account")
        case .switchTo(let account):
            language.text("Chuyển sang \(account.displayName)", "Switch to \(account.displayName)")
        case .redeemBankedReset(let account, let advice):
            advice.headline(
                language: language.language,
                accountName: account.displayName,
                bankedCount: account.bankedResetCount
            )
        case .preferWaitOverBankedReset(let account, let advice):
            advice.headline(
                language: language.language,
                accountName: account.displayName,
                bankedCount: account.bankedResetCount
            )
        case .waitForReset:
            language.text("Tất cả tài khoản đang nghỉ", "Every account is resting")
        case .signIn(let accounts):
            accounts.count == 1
                ? language.text("Đăng nhập lại \(accounts[0].displayName)", "Sign in to \(accounts[0].displayName)")
                : language.text("Đăng nhập lại \(accounts.count) tài khoản", "Sign in to \(accounts.count) accounts")
        case .recover(let account):
            language.text("Khôi phục \(account.displayName)", "Recover \(account.displayName)")
        case .retryQuota(let accounts):
            language.text("Thử lại quota cho \(accounts.count) tài khoản", "Retry quota for \(accounts.count) accounts")
        case .switchBeforeDry(let account):
            language.text("Sắp cạn trước khi reset — chuyển sang \(account.displayName)", "Runs dry before reset — switch to \(account.displayName)")
        case .allClear(let active):
            active.map { language.text("Đang dùng \($0.displayName)", "Running on \($0.displayName)") }
                ?? language.text("Mọi thứ ổn", "Everything is ready")
        }
    }

    @MainActor
    func detail(language: LanguageStore) -> String {
        switch self {
        case .addAccount:
            language.text(
                "Roster chưa có tài khoản nào để chuyển đổi.",
                "Roster has no accounts to switch between yet."
            )
        case .switchTo(let account):
            language.text(
                "Phiên hiện tại không dùng được; \(account.displayName) còn \(Self.quotaSummary(account, language: language)).",
                "The current session is unusable; \(account.displayName) has \(Self.quotaSummary(account, language: language))."
            )
        case .redeemBankedReset(let account, let advice),
             .preferWaitOverBankedReset(let account, let advice):
            advice.detail(
                language: language.language,
                accountName: account.displayName,
                bankedCount: account.bankedResetCount
            )
        case .waitForReset(let account):
            language.text(
                "Cửa sổ sớm nhất là \(account.displayName), \(Self.resetSummary(account, language: language)).",
                "The earliest window belongs to \(account.displayName), \(Self.resetSummary(account, language: language))."
            )
        case .signIn(let accounts):
            language.text(
                "Phiên đã hết hạn: \(accounts.prefix(3).map(\.displayName).joined(separator: ", ")).",
                "Expired sessions: \(accounts.prefix(3).map(\.displayName).joined(separator: ", "))."
            )
        case .recover(let account):
            language.text(
                "Snapshot của \(account.email) không đọc được trên máy này.",
                "The snapshot for \(account.email) cannot be read on this Mac."
            )
        case .retryQuota:
            language.text(
                "Không lấy được quota — thường là mạng chập chờn, thử lại là đủ.",
                "Quota could not be fetched — usually a flaky network; a retry is enough."
            )
        case .switchBeforeDry(let account):
            language.text(
                "Dự báo cửa sổ 5 giờ hiện tại cạn trước khi reset. \(account.displayName) còn \(Self.quotaSummary(account, language: language)).",
                "The current 5-hour window is forecast to empty before it resets. \(account.displayName) has \(Self.quotaSummary(account, language: language))."
            )
        case .allClear(let active):
            if let active {
                language.text(
                    "Còn \(Self.quotaSummary(active, language: language)). Không có việc gì cần bạn xử lý.",
                    "\(Self.quotaSummary(active, language: language)) left. Nothing needs your attention."
                )
            } else {
                language.text(
                    "Không có tài khoản nào cần xử lý.",
                    "No account needs attention."
                )
            }
        }
    }

    /// Compact 1–2 line caption for the menu bar popover (skips all-clear noise).
    @MainActor
    func compactCaption(language: LanguageStore) -> String? {
        guard !isAllClear else { return nil }
        let head = headline(language: language)
        switch self {
        case .waitForReset(let account):
            return "\(head) · \(Self.resetSummary(account, language: language))"
        case .switchTo(let account):
            return "\(head) · \(Self.quotaSummary(account, language: language))"
        case .redeemBankedReset(let account, _), .preferWaitOverBankedReset(let account, _):
            let count = account.bankedResetCount
            return "\(head) · ×\(count)"
        case .switchBeforeDry(let account):
            return "\(head) · \(Self.quotaSummary(account, language: language))"
        default:
            return head
        }
    }

    @MainActor
    private static func quotaSummary(_ account: SavedAccount, language: LanguageStore) -> String {
        let parts = [
            account.usage?.fiveHour.map { language.text("5 giờ \($0.displayRemainingPercent)%", "5-hour \($0.displayRemainingPercent)%") },
            account.usage?.weekly.map { language.text("tuần \($0.displayRemainingPercent)%", "weekly \($0.displayRemainingPercent)%") },
        ].compactMap { $0 }
        if parts.isEmpty {
            return language.text("quota chưa xác minh", "unverified quota")
        }
        return parts.joined(separator: " · ")
    }

    @MainActor
    private static func resetSummary(_ account: SavedAccount, language: LanguageStore) -> String {
        guard let window = account.quotaWindowsForSwitch.min(by: { $0.resetAt.value < $1.resetAt.value }) else {
            return language.text("chưa rõ thời điểm đặt lại", "with no known reset time")
        }
        return window.resetDescription(in: language.language).lowercased()
    }
}

struct NextActionBanner: View {
    @EnvironmentObject private var store: AccountStore
    @EnvironmentObject private var language: LanguageStore
    @Binding var selection: UUID?
    let action: NextAction
    let reloginAll: ([SavedAccount]) -> Void

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            Image(systemName: icon(for: action))
                .font(RosterSecondaryChrome.iconLarge)
                .foregroundStyle(tint(for: action))
                .frame(width: 22)

            VStack(alignment: .leading, spacing: 3) {
                Text(action.headline(language: language))
                    .font(RosterSecondaryChrome.section)
                    .lineLimit(2)
                Text(action.detail(language: language))
                    .font(RosterSecondaryChrome.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer(minLength: 8)

            button(for: action)
                .controlSize(.small)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(language.text("Việc nên làm tiếp theo", "Next action"))
    }

    private func icon(for action: NextAction) -> String {
        switch action {
        case .addAccount: "person.badge.plus"
        case .switchTo: "arrow.left.arrow.right.circle.fill"
        case .redeemBankedReset: "arrow.counterclockwise.circle.fill"
        case .preferWaitOverBankedReset: "hourglass.circle.fill"
        case .waitForReset: "hourglass"
        case .signIn: "person.crop.circle.badge.exclamationmark"
        case .recover: "externaldrive.badge.exclamationmark"
        case .retryQuota: "wifi.exclamationmark"
        case .switchBeforeDry: "clock.badge.exclamationmark"
        case .allClear: "checkmark.seal.fill"
        }
    }

    private func tint(for action: NextAction) -> Color {
        switch action {
        case .addAccount: .accentColor
        case .switchTo, .redeemBankedReset: .accentColor
        case .preferWaitOverBankedReset, .waitForReset: .orange
        case .signIn: .orange
        case .recover: .red
        case .retryQuota: .orange
        case .switchBeforeDry: .orange
        case .allClear: .green
        }
    }

    @ViewBuilder
    private func button(for action: NextAction) -> some View {
        switch action {
        case .addAccount:
            Button(language.text("Thêm tài khoản", "Add account")) {
                NotificationCenter.default.post(name: .showAddAccount, object: nil)
            }
            .buttonStyle(.borderedProminent)
            .disabled(store.isWorking)
        case .switchTo(let account), .redeemBankedReset(let account, _), .switchBeforeDry(let account):
            Button(language.text("Chuyển", "Switch")) {
                store.activate(account, force: true)
            }
            .buttonStyle(.borderedProminent)
            .disabled(store.isBusyForActions)
        case .preferWaitOverBankedReset(let account, _):
            HStack(spacing: 8) {
                Button(language.text("Chờ", "Wait")) { selection = account.id }
                Button(language.text("Vẫn dùng banked", "Redeem anyway")) {
                    store.activate(account, force: true)
                }
                .buttonStyle(.bordered)
                .disabled(store.isBusyForActions)
            }
        case .waitForReset(let account):
            Button(language.text("Xem chi tiết", "View details")) { selection = account.id }
        case .signIn(let accounts):
            Button(accounts.count == 1
                ? language.text("Đăng nhập", "Sign in")
                : language.text("Đăng nhập tất cả", "Sign in to all")) {
                reloginAll(accounts)
            }
            .buttonStyle(.borderedProminent)
            .tint(.orange)
            .disabled(store.isBusyForActions)
        case .recover(let account):
            Button(language.text("Xem chi tiết", "View details")) { selection = account.id }
        case .retryQuota(let accounts):
            Button(language.text("Thử lại", "Retry")) {
                store.refreshUsage(for: accounts)
            }
            .disabled(store.isBusyForActions)
        case .allClear(let active):
            if let active {
                Button(language.text("Xem chi tiết", "View details")) { selection = active.id }
            } else {
                EmptyView()
            }
        }
    }

}

struct ReloginAccountSheet: View {
    @EnvironmentObject private var store: AccountStore
    @EnvironmentObject private var language: LanguageStore
    @Environment(\.dismiss) private var dismiss
    let account: SavedAccount
    let queuedCount: Int
    let cancelQueue: () -> Void
    var onClose: (() -> Void)? = nil
    @State private var didStart = false
    @State private var isCompleting = false
    @State private var localError: String?

    private func closeWindow() {
        if let onClose { onClose() } else { dismiss() }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Label(language.text("Đăng nhập lại", "Sign in again"), systemImage: "arrow.triangle.2.circlepath")
                .font(RosterSecondaryChrome.title)
                .foregroundStyle(.orange)

            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(language.text(
                    "Đăng nhập \(account.email) trong cửa sổ vừa mở. Roster sẽ tự xác minh và cập nhật phiên này.",
                    "Sign in as \(account.email) in the window that just opened. Roster will verify and update this session automatically."
                ))
                .font(RosterSecondaryChrome.body)
                .foregroundStyle(.secondary)
                Button {
                    copyAccountEmail(account.email)
                } label: {
                    Label(language.text("Sao chép email", "Copy email"), systemImage: "doc.on.doc")
                }
                .buttonStyle(.borderless)
            }

            GroupBox {
                HStack(spacing: 12) {
                    ProgressView()
                        .controlSize(.small)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(isCompleting
                            ? language.text("Đang tự động cập nhật", "Updating automatically")
                            : language.text("Đang chờ đúng tài khoản", "Waiting for the correct account"))
                            .font(RosterSecondaryChrome.section)
                        Text(isCompleting
                            ? language.text("Đang lưu phiên và kiểm tra lại quota…", "Saving the session and checking quota…")
                            : language.text("Không cần tải lại hay bấm Lưu — Roster tự hoàn tất khi nhận diện \(account.email).", "No reload or Save click needed — Roster finishes when it detects \(account.email)."))
                            .font(RosterSecondaryChrome.callout)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(4)
            }

            if queuedCount > 0 {
                Label(language.text(
                    "Sau tài khoản này, Roster tự mở lần lượt \(queuedCount) tài khoản còn lại.",
                    "After this account, Roster will automatically open the remaining \(queuedCount) accounts in sequence."
                ), systemImage: "list.number")
                .font(RosterSecondaryChrome.footnote.weight(.medium))
                .foregroundStyle(.tint)
            }

            if let localError {
                Label(localError, systemImage: "exclamationmark.triangle.fill")
                    .font(RosterSecondaryChrome.footnote)
                    .foregroundStyle(.orange)
            }

            Label(language.text(
                "Phiên Codex đang dùng được sao lưu trước khi mở đăng nhập mới. Hủy sẽ khôi phục phiên trước. Phải đăng nhập đúng \(account.email).",
                "The current Codex session is backed up before the new sign-in. Cancel restores it. You must sign in as \(account.email)."
            ), systemImage: "lock.shield")
            .font(RosterSecondaryChrome.footnote)
            .foregroundStyle(.secondary)

            HStack {
                if localError != nil {
                    Button(language.text("Thử lại", "Try again")) {
                        localError = nil
                        isCompleting = false
                        didStart = store.startRelogin(for: account)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.orange)
                }
                Spacer()
                Button(store.isPendingLogin
                    ? language.text("Hủy", "Cancel")
                    : language.text("Đóng", "Close")) {
                    if store.isPendingLogin {
                        cancelQueue()
                        store.cancelPendingLogin()
                    } else {
                        cancelQueue()
                    }
                    closeWindow()
                }
                .disabled(isCompleting || store.isWorking)
            }
        }
        .padding(24)
        .frame(width: RosterSecondaryChrome.sheetWidth)
        .interactiveDismissDisabled(store.isPendingLogin || isCompleting)
        .onAppear {
            guard !didStart else { return }
            didStart = store.startRelogin(for: account)
        }
        .onChange(of: store.isBusyForActions) { _, busy in
            guard !busy, !didStart else { return }
            didStart = store.startRelogin(for: account)
        }
        .onChange(of: store.newAccountLoginState) { _, state in
            switch state {
            case .ready where !isCompleting:
                isCompleting = true
                Task {
                    do {
                        // Let the login launcher release its action lock before
                        // verification starts on a resumed session.
                        try? await Task.sleep(for: .milliseconds(150))
                        localError = nil
                        try await store.completeRelogin(for: account)
                        closeWindow()
                    } catch {
                        isCompleting = false
                        localError = error.localizedDescription
                    }
                }
            case .failed(let message):
                isCompleting = false
                localError = message
            default:
                break
            }
        }
        .background {
            Color.clear
        }
    }
}

struct AccountEditorSheet: View {
    @EnvironmentObject private var store: AccountStore
    @EnvironmentObject private var language: LanguageStore
    @Environment(\.dismiss) private var dismiss
    let account: SavedAccount
    var onClose: (() -> Void)? = nil
    @State private var label: String

    init(account: SavedAccount, onClose: (() -> Void)? = nil) {
        self.account = account
        self.onClose = onClose
        _label = State(initialValue: account.customLabel ?? "")
    }

    private func closeWindow() {
        if let onClose { onClose() } else { dismiss() }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Label(language.text("Sửa tài khoản", "Edit account"), systemImage: "pencil.circle.fill")
                .font(RosterSecondaryChrome.title)
                .foregroundStyle(.tint)
            Text(account.email)
                .font(RosterSecondaryChrome.body)
                .foregroundStyle(.secondary)

            Form {
                TextField(language.text("Tên hiển thị", "Display name"), text: $label, prompt: Text(account.name ?? account.email))
            }
            .formStyle(.grouped)

            Text(language.text(
                "Đặt tên để dễ nhận biết tài khoản.",
                "Choose a name that makes the account easy to recognize."
            ))
            .font(RosterSecondaryChrome.caption)
            .foregroundStyle(.secondary)

            HStack {
                Button(language.text("Hủy", "Cancel")) { closeWindow() }
                Spacer()
                Button(language.text("Lưu thay đổi", "Save changes")) {
                    store.updateAccount(account, label: label)
                    closeWindow()
                }
                .buttonStyle(.borderedProminent)
                .disabled(store.isWorking)
            }
        }
        .padding(24)
        .frame(width: RosterSecondaryChrome.sheetWidth)
        .background {
            Color.clear
        }
    }
}

struct MenuBarView: View {
    @Binding var rosterFilter: RosterListFilter
    @EnvironmentObject private var store: AccountStore
    @EnvironmentObject private var language: LanguageStore
    @EnvironmentObject private var updater: GitHubUpdater

    var body: some View {
        PrismQuickSwitchDeck(
            rosterFilter: $rosterFilter,
            openSettings: { RosterConsolePresenter.request(.settings) },
            openOperations: { RosterConsolePresenter.request(.operations) },
            openAddAccountFlow: { NotificationCenter.default.post(name: .showAddAccount, object: nil) },
            openReloginFlow: openReloginFlow,
            openBackupFlow: { RosterConsolePresenter.requestBackup($0) },
            openEditAccount: { NotificationCenter.default.post(name: .editAccount, object: $0.id.uuidString) },
            openAbout: { RosterConsolePresenter.request(.about) }
        )
        .onAppear {
            refreshMenuBar()
        }
    }

    private func openReloginFlow(_ accountID: UUID) {
        guard let id = accountIDForReloginNotification(in: store.accounts, capturedID: accountID) else { return }
        NotificationCenter.default.post(name: .showReloginAccount, object: id.uuidString)
    }

    private func refreshMenuBar() {
        store.refreshAccountsInBackground()
        store.refreshOpenAIStatus(silently: true)
        store.refreshResetOutlook(silently: true)
    }
}

enum AppInfo {
    static var displayName: String {
        guard let name = (Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty else {
            return "Codex Roster"
        }
        return name
    }

    static var shortVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.0.0"
    }

    static var versionLabel: String {
        "\(displayName) v\(shortVersion)"
    }
}

func copyAccountEmail(_ email: String) {
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(email, forType: .string)
}

func copyAccountEmails(_ emails: [String]) {
    guard !emails.isEmpty else { return }
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(emails.joined(separator: "\n"), forType: .string)
}

/// Resolve a roster action target by the row's captured account ID.
/// Never use list index, the currently selected account, or "first requiresLogin"
/// — those are classic SwiftUI LazyVStack/LazyVGrid wrong-row Login/delete bugs.
func accountForContextMenuAction(in accounts: [SavedAccount], capturedID: UUID) -> SavedAccount? {
    accounts.first { $0.id == capturedID }
}

/// Account ID to post with `.showReloginAccount`. Always the clicked row when present.
/// Callers without a captured ID must no-op or open add-account — never pick
/// "first requiresLogin" (wrong-row Login bug).
func accountIDForReloginNotification(
    in accounts: [SavedAccount],
    capturedID: UUID?,
    isArchived: (SavedAccount) -> Bool = { $0.archived }
) -> UUID? {
    _ = isArchived
    guard let capturedID else { return nil }
    return accountForContextMenuAction(in: accounts, capturedID: capturedID)?.id
}

struct CopyEmailButton: View {
    let email: String
    var iconSize: CGFloat = 12
    @EnvironmentObject private var language: LanguageStore
    @State private var justCopied = false
    @State private var isHovered = false

    var body: some View {
        Button {
            PrismTheme.triggerHaptic()
            copyAccountEmail(email)
            withAnimation(.easeInOut(duration: 0.15)) {
                justCopied = true
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
                withAnimation(.easeInOut(duration: 0.2)) {
                    justCopied = false
                }
            }
        } label: {
            Image(systemName: justCopied ? "checkmark" : "doc.on.doc")
                .font(.system(size: iconSize, weight: .semibold))
                .foregroundStyle(justCopied ? PrismTheme.emerald : (isHovered ? .primary : .secondary.opacity(0.8)))
                .frame(width: max(22, iconSize + 10), height: max(22, iconSize + 10))
                .background(
                    RoundedRectangle(cornerRadius: 4.5, style: .continuous)
                        .fill(isHovered ? Color.primary.opacity(0.08) : Color.clear)
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .pointingHandCursor()
        .onHover { isHovered = $0 }
        .help(justCopied ? language.text("Đã sao chép!", "Copied!") : language.text("Sao chép email", "Copy email"))
        .accessibilityLabel(language.text("Sao chép email", "Copy email"))
    }
}

func formatTokenMetric(_ tokens: UInt64, in language: AppLanguage) -> String {
    let value = Double(tokens)
    if value >= 1_000_000_000 {
        let scaled = value / 1_000_000_000
        let formatted = language == .vietnamese
            ? String(format: "%.1f", scaled).replacingOccurrences(of: ".", with: ",")
            : String(format: "%.1f", scaled)
        return language == .vietnamese ? "\(formatted) tỷ" : "\(formatted)B"
    } else if value >= 1_000_000 {
        let scaled = value / 1_000_000
        let formatted = language == .vietnamese
            ? String(format: "%.1f", scaled).replacingOccurrences(of: ".", with: ",")
            : String(format: "%.1f", scaled)
        return language == .vietnamese ? "\(formatted) tr" : "\(formatted)M"
    } else if value >= 1_000 {
        let scaled = value / 1_000
        let formatted = language == .vietnamese
            ? String(format: "%.1f", scaled).replacingOccurrences(of: ".", with: ",")
            : String(format: "%.1f", scaled)
        return language == .vietnamese ? "\(formatted) nghìn" : "\(formatted)K"
    } else {
        return "\(tokens)"
    }
}

func formatUsdCost(_ amount: Double, in language: AppLanguage) -> String {
    let formatted = language == .vietnamese
        ? String(format: "%.2f", amount).replacingOccurrences(of: ".", with: ",")
        : String(format: "%.2f", amount)
    return "($\(formatted))"
}

func formatFullTokenNumber(_ tokens: UInt64, in language: AppLanguage) -> String {
    let formatter = NumberFormatter()
    formatter.locale = language.locale
    formatter.numberStyle = .decimal
    return formatter.string(from: NSNumber(value: tokens)) ?? "\(tokens)"
}
