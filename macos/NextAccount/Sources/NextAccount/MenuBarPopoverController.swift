import AppKit
import Carbon.HIToolbox
import Combine
import SwiftUI

/// Registers `⌃⌥R` as a process-wide hotkey that toggles the menu bar popover.
@MainActor
final class GlobalHotKey {
    static let shared = GlobalHotKey()

    private let signature = OSType(0x4352_5354) // 'CRST'
    private var hotKeyRef: EventHotKeyRef?
    private var handlerRef: EventHandlerRef?

    func registerIfNeeded() {
        guard hotKeyRef == nil else { return }

        var eventType = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard),
            eventKind: UInt32(kEventHotKeyPressed)
        )
        InstallEventHandler(
            GetEventDispatcherTarget(),
            { _, event, _ -> OSStatus in
                guard let event else { return OSStatus(eventNotHandledErr) }
                var hotKeyID = EventHotKeyID()
                let status = GetEventParameter(
                    event,
                    UInt32(kEventParamDirectObject),
                    UInt32(typeEventHotKeyID),
                    nil,
                    MemoryLayout<EventHotKeyID>.size,
                    nil,
                    &hotKeyID
                )
                guard status == noErr, hotKeyID.signature == OSType(0x4352_5354) else {
                    return OSStatus(eventNotHandledErr)
                }
                DispatchQueue.main.async {
                    NotificationCenter.default.post(name: .toggleMenuBarPopover, object: nil)
                }
                return noErr
            },
            1,
            &eventType,
            nil,
            &handlerRef
        )

        let hotKeyID = EventHotKeyID(signature: signature, id: 1)
        RegisterEventHotKey(
            UInt32(kVK_ANSI_R),
            UInt32(controlKey | optionKey),
            hotKeyID,
            GetEventDispatcherTarget(),
            0,
            &hotKeyRef
        )
    }
}

/// Manages native AppKit `NSWindow` instances for Console, Add Accounts, Relogin, and Edit Label.
/// Using AppKit windows directly guarantees deterministic presentation from an `NSStatusItem` popover
/// in an `.accessory` app without SwiftUI `@Environment(\.openWindow)` scene issues.
@MainActor
final class RosterWindowManager: NSObject, NSWindowDelegate {
    private let store: AccountStore
    private let language: LanguageStore
    private let updater: GitHubUpdater

    private var consoleWindow: NSWindow?
    private var addAccountsWindow: NSWindow?
    private var reloginWindow: NSWindow?
    private var editAccountWindow: NSWindow?
    private var reloginQueue = ReloginPresentationQueue()
    private var activeReloginAccountID: UUID?

    init(store: AccountStore, language: LanguageStore, updater: GitHubUpdater) {
        self.store = store
        self.language = language
        self.updater = updater
        super.init()
    }

    func openConsole(tab: RosterConsoleTab) {
        RosterConsoleSelection.shared.select(tab)
        if let window = consoleWindow {
            window.title = RosterWindowSurface.consoleWindowTitle()
            presentWindow(window)
            return
        }
        let view = RosterConsoleView()
            .environmentObject(store)
            .environmentObject(language)
            .environmentObject(updater)
            .environment(\.locale, language.language.locale)
        let window = makeWindow(
            id: RosterConsoleTab.windowID,
            title: RosterWindowSurface.consoleWindowTitle(),
            size: NSSize(width: RosterSecondaryChrome.consoleWidth, height: RosterSecondaryChrome.consoleHeight),
            resizable: true,
            rootView: view
        )
        consoleWindow = window
        presentWindow(window)
    }

    func openAddAccounts() {
        if let window = addAccountsWindow {
            window.title = language.text("Thêm tài khoản", "Add accounts")
            presentWindow(window)
            return
        }
        let view = AddAccountsView(onClose: { [weak self] in
            self?.addAccountsWindow?.close()
        })
        .environmentObject(store)
        .environmentObject(language)
        .environment(\.locale, language.language.locale)

        let window = makeWindow(
            id: "add-accounts",
            title: language.text("Thêm tài khoản", "Add accounts"),
            size: NSSize(width: 680, height: 690),
            resizable: false,
            rootView: view
        )
        addAccountsWindow = window
        presentWindow(window)
    }

    func enqueueRelogin(ids: [UUID]) {
        let validIDs = Set(store.accounts.map(\.id))
        reloginQueue.enqueue(ids.filter { validIDs.contains($0) })
        presentNextReloginIfReady()
    }

    func presentNextReloginIfReady() {
        guard reloginWindow == nil || reloginWindow?.isVisible == false,
              let id = reloginQueue.takeNext(isBusy: store.isBusyForActions, validIDs: Set(store.accounts.map(\.id))),
              let account = accountForContextMenuAction(in: store.accounts, capturedID: id) else {
            return
        }
        activeReloginAccountID = id
        let view = ReloginAccountSheet(
            account: account,
            queuedCount: reloginQueue.pendingIDs.count,
            cancelQueue: { [weak self] in
                self?.reloginQueue.cancelPending()
            },
            onClose: { [weak self] in
                self?.reloginWindow?.close()
            }
        )
        .id(account.id)
        .environmentObject(store)
        .environmentObject(language)
        .environment(\.locale, language.language.locale)

        let window = makeWindow(
            id: "relogin-account",
            title: language.text("Đăng nhập lại", "Sign in again"),
            size: NSSize(width: RosterSecondaryChrome.sheetWidth, height: 340),
            resizable: false,
            rootView: view
        )
        reloginWindow = window
        presentWindow(window)
    }

    func handleReloginClosed() {
        activeReloginAccountID = nil
        reloginQueue.didDismiss()
        reloginWindow = nil
        presentNextReloginIfReady()
    }

    func openEditAccount(_ account: SavedAccount) {
        editAccountWindow?.close()
        let view = AccountEditorSheet(account: account, onClose: { [weak self] in
            self?.editAccountWindow?.close()
        })
            .environmentObject(store)
            .environmentObject(language)
            .environment(\.locale, language.language.locale)
        let window = makeWindow(
            id: "edit-account",
            title: language.text("Sửa tài khoản", "Edit account"),
            size: NSSize(width: RosterSecondaryChrome.sheetWidth, height: 260),
            resizable: false,
            rootView: view
        )
        editAccountWindow = window
        presentWindow(window)
    }

    private func makeWindow<Content: View>(
        id: String,
        title: String,
        size: NSSize,
        resizable: Bool,
        rootView: Content
    ) -> NSWindow {
        let controller = NSHostingController(rootView: rootView)
        var mask: NSWindow.StyleMask = [.titled, .closable, .miniaturizable]
        if resizable { mask.insert(.resizable) }
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: mask, backing: .buffered, defer: false)
        window.identifier = NSUserInterfaceItemIdentifier(id)
        window.title = title
        window.contentViewController = controller
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.center()
        return window
    }

    func windowWillClose(_ notification: Notification) {
        guard let closed = notification.object as? NSWindow else { return }
        if closed === reloginWindow {
            handleReloginClosed()
        } else if closed === editAccountWindow {
            editAccountWindow = nil
        } else if closed === addAccountsWindow {
            addAccountsWindow = nil
        }
    }

    private func presentWindow(_ window: NSWindow) {
        NSApplication.shared.activate(ignoringOtherApps: true)
        window.collectionBehavior.insert([.moveToActiveSpace, .fullScreenAuxiliary])
        window.makeKeyAndOrderFront(nil)
        window.orderFrontRegardless()
    }
}

/// Native macOS Menu Bar controller: `NSStatusItem` + `NSPopover` + right-click quick menu.
@MainActor
final class MenuBarPopoverController: NSObject, NSPopoverDelegate {
    private let store: AccountStore
    private let language: LanguageStore
    private let updater: GitHubUpdater
    private let windowManager: RosterWindowManager

    private var statusItem: NSStatusItem?
    private let popover = NSPopover()
    private var hostingController: NSHostingController<AnyView>?
    private var cancellables: Set<AnyCancellable> = []
    private var observers: [NSObjectProtocol] = []
    private var keyMonitor: Any?
    private var quotaFreshnessTimer: Timer?
    private var isBootstrapped = false

    @AppStorage("codex_roster_menubar_pinned_live") private var isPinnedLive = false
    @AppStorage(MenuBarRosterLayout.rosterExpandedKey) private var isRosterExpanded = false

    init(
        store: AccountStore,
        language: LanguageStore,
        updater: GitHubUpdater,
        windowManager: RosterWindowManager
    ) {
        self.store = store
        self.language = language
        self.updater = updater
        self.windowManager = windowManager
        super.init()
    }

    func start() {
        installStatusItem()
        configurePopover()
        bindStateObservers()
        bootstrapMonitoringIfNeeded()
        updateStatusItemDisplay()
    }

    private func installStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = item.button {
            button.target = self
            button.action = #selector(handleStatusButtonClick(_:))
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
            button.imagePosition = .imageLeading
            button.font = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .semibold)
        }
        statusItem = item
    }

    private func configurePopover() {
        popover.delegate = self
        popover.animates = true
        updatePopoverBehavior()

        let root = MenuBarPopoverRootView(
            openSettings: { [weak self] in
                self?.closePopover()
                self?.windowManager.openConsole(tab: .settings)
            },
            openOperations: { [weak self] in
                self?.closePopover()
                self?.windowManager.openConsole(tab: .operations)
            },
            openAddAccountFlow: { [weak self] in
                self?.closePopover()
                self?.windowManager.openAddAccounts()
            },
            openReloginFlow: { [weak self] id in
                self?.closePopover()
                self?.windowManager.enqueueRelogin(ids: [id])
            },
            openBackupFlow: { [weak self] op in
                self?.closePopover()
                self?.windowManager.openConsole(tab: op == .export ? .exportBackup : .importBackup)
            },
            openEditAccount: { [weak self] account in
                self?.closePopover()
                self?.windowManager.openEditAccount(account)
            },
            openAbout: { [weak self] in
                self?.closePopover()
                self?.windowManager.openConsole(tab: .about)
            }
        )
        .environmentObject(store)
        .environmentObject(language)
        .environmentObject(updater)
        .environment(\.locale, language.language.locale)

        let controller = NSHostingController(rootView: AnyView(root))
        hostingController = controller
        popover.contentViewController = controller
    }

    private func bindStateObservers() {
        store.$accounts
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                self?.updateStatusItemDisplay()
                self?.updatePopoverSize()
            }
            .store(in: &cancellables)

        store.$openAIStatus
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                self?.updateStatusItemDisplay()
            }
            .store(in: &cancellables)

        store.$isSwitching
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                self?.updatePopoverBehavior()
            }
            .store(in: &cancellables)

        store.$isWorking
            .receive(on: RunLoop.main)
            .sink { [weak self] busy in
                if !busy {
                    self?.windowManager.presentNextReloginIfReady()
                }
            }
            .store(in: &cancellables)

        language.$language
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                self?.updateStatusItemDisplay()
            }
            .store(in: &cancellables)

        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: UserDefaults.didChangeNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in
                self?.updateStatusItemDisplay()
                self?.updatePopoverBehavior()
                self?.updatePopoverSize()
            }
        })
        observers.append(center.addObserver(forName: .toggleMenuBarPopover, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in
                self?.togglePopover()
            }
        })
        observers.append(center.addObserver(forName: .showDashboard, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in
                self?.showPopover()
            }
        })
        observers.append(center.addObserver(forName: .showAddAccount, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in
                self?.closePopover()
                self?.windowManager.openAddAccounts()
            }
        })
        observers.append(center.addObserver(forName: .showReloginAccount, object: nil, queue: .main) { [weak self] note in
            let id = (note.object as? String).flatMap(UUID.init(uuidString:))
                ?? note.object as? UUID
            let ids = note.object as? [UUID] ?? id.map { [$0] } ?? []
            Task { @MainActor in
                self?.closePopover()
                self?.windowManager.enqueueRelogin(ids: ids)
            }
        })
        observers.append(center.addObserver(forName: .editAccount, object: nil, queue: .main) { [weak self] note in
            let id = (note.object as? String).flatMap(UUID.init(uuidString:))
                ?? note.object as? UUID
            Task { @MainActor in
                guard let self, let id, let account = self.store.accounts.first(where: { $0.id == id }) else { return }
                self.closePopover()
                self.windowManager.openEditAccount(account)
            }
        })

        quotaFreshnessTimer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.updateStatusItemDisplay()
            }
        }
    }

    private func bootstrapMonitoringIfNeeded() {
        guard !isBootstrapped else { return }
        isBootstrapped = true
        store.startCoreMonitoring()
        store.refreshTokenUsage(silently: true)
        store.refreshPublicDataPassively()
        store.ensureAutomaticFullBackup()
        updater.startAutomaticChecks(currentVersion: AppInfo.shortVersion)
        GlobalHotKey.shared.registerIfNeeded()
    }

    func updateStatusItemDisplay() {
        guard let button = statusItem?.button else { return }
        let active = store.accounts.first { $0.isActive && !$0.archived }
        let snapshot = MenuBarQuotaSnapshot(codex: active)
        let formatted = MenuBarStatusFormatter.format(
            snapshot: snapshot,
            style: RosterDisplayPreferences.menuBarStyle,
            openAIIssue: store.openAIStatus?.isOperational == false,
            resetAsClock: RosterDisplayPreferences.resetAsClock,
            language: language.language
        )

        if let image = NSImage(systemSymbolName: formatted.symbolName, accessibilityDescription: "Codex Roster") {
            image.isTemplate = true
            button.image = image
        }
        button.title = formatted.title.isEmpty ? "" : " " + formatted.title
        button.toolTip = formatted.tooltip
    }

    @objc private func handleStatusButtonClick(_ sender: NSStatusBarButton) {
        guard let event = NSApp.currentEvent else {
            togglePopover()
            return
        }
        if event.type == .rightMouseUp || event.modifierFlags.contains(.control) {
            showContextMenu(from: sender)
        } else {
            togglePopover()
        }
    }

    func togglePopover() {
        if popover.isShown {
            closePopover()
        } else {
            showPopover()
        }
    }

    func showPopover() {
        guard let button = statusItem?.button else { return }
        updatePopoverBehavior()
        updatePopoverSize()
        NSApplication.shared.activate(ignoringOtherApps: true)
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        installEscapeMonitor()
        store.refreshAccountsInBackground()
        store.refreshPublicDataPassively()
    }

    func closePopover() {
        removeEscapeMonitor()
        if popover.isShown {
            popover.performClose(nil)
        }
    }

    private func updatePopoverBehavior() {
        popover.behavior = (isPinnedLive || store.isSwitching) ? .applicationDefined : .transient
    }

    private func updatePopoverSize() {
        let width = MenuBarRosterLayout.popoverWidth(expanded: isRosterExpanded)
        let count = store.accounts.filter { !$0.archived }.count
        let sectionCounts = MenuBarRosterLayout.planSectionAccountCounts(from: store.accounts.filter { !$0.archived })
        let hasCaption = store.sessionResumeCaption != nil || !NextAction.resolve(in: store).isAllClear
        let height = MenuBarRosterLayout.deckHeight(
            sectionCounts: count > 0 ? sectionCounts : [],
            expanded: isRosterExpanded,
            hasNextActionCaption: hasCaption
        )
        popover.contentSize = NSSize(width: width, height: height)
    }

    private func installEscapeMonitor() {
        guard keyMonitor == nil else { return }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard event.keyCode == 53, let self, self.popover.isShown else { return event }
            Task { @MainActor in self.closePopover() }
            return nil
        }
    }

    private func removeEscapeMonitor() {
        if let monitor = keyMonitor {
            NSEvent.removeMonitor(monitor)
            keyMonitor = nil
        }
    }

    func popoverDidClose(_ notification: Notification) {
        removeEscapeMonitor()
    }

    private func showContextMenu(from button: NSStatusBarButton) {
        let menu = NSMenu()
        menu.addItem(withTitle: language.text("Mở Codex Roster", "Open Codex Roster"), action: #selector(menuOpenPopover), keyEquivalent: "")
        menu.addItem(withTitle: language.text("Thêm tài khoản…", "Add accounts…"), action: #selector(menuAddAccounts), keyEquivalent: "")
        menu.addItem(withTitle: language.text("Làm mới tất cả quota", "Refresh all quotas"), action: #selector(menuRefreshAll), keyEquivalent: "")
        menu.addItem(.separator())
        menu.addItem(withTitle: language.text("Bảng điều khiển", "Roster Console"), action: #selector(menuOpenOperations), keyEquivalent: "")
        menu.addItem(withTitle: language.text("Cài đặt…", "Settings…"), action: #selector(menuOpenSettings), keyEquivalent: ",")
        menu.addItem(withTitle: language.text("Giới thiệu", "About"), action: #selector(menuOpenAbout), keyEquivalent: "")
        menu.addItem(.separator())
        menu.addItem(withTitle: language.text("Thoát Codex Roster", "Quit Codex Roster"), action: #selector(menuQuit), keyEquivalent: "q")
        for item in menu.items where item.action != nil {
            item.target = self
        }
        statusItem?.menu = menu
        button.performClick(nil)
        statusItem?.menu = nil
    }

    @objc private func menuOpenPopover() { showPopover() }
    @objc private func menuAddAccounts() { closePopover(); windowManager.openAddAccounts() }
    @objc private func menuRefreshAll() { store.refreshUsage(scope: .allSaved) }
    @objc private func menuOpenOperations() { closePopover(); windowManager.openConsole(tab: .operations) }
    @objc private func menuOpenSettings() { closePopover(); windowManager.openConsole(tab: .settings) }
    @objc private func menuOpenAbout() { closePopover(); windowManager.openConsole(tab: .about) }
    @objc private func menuQuit() { NSApp.terminate(nil) }
}

private struct MenuBarPopoverRootView: View {
    @EnvironmentObject private var store: AccountStore
    @EnvironmentObject private var language: LanguageStore
    @State private var rosterFilter: RosterListFilter = .all

    let openSettings: () -> Void
    let openOperations: () -> Void
    let openAddAccountFlow: () -> Void
    let openReloginFlow: (UUID) -> Void
    let openBackupFlow: (BackupOperation) -> Void
    let openEditAccount: (SavedAccount) -> Void
    let openAbout: () -> Void

    var body: some View {
        PrismQuickSwitchDeck(
            rosterFilter: $rosterFilter,
            openSettings: openSettings,
            openOperations: openOperations,
            openAddAccountFlow: openAddAccountFlow,
            openReloginFlow: openReloginFlow,
            openBackupFlow: openBackupFlow,
            openEditAccount: openEditAccount,
            openAbout: openAbout
        )
        .alert("Codex Roster", isPresented: Binding(
            get: { store.errorMessage != nil },
            set: { if !$0 { store.errorMessage = nil } }
        )) {
            Button(language.text("Sao chép chi tiết", "Copy details")) {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(store.errorMessage ?? "", forType: .string)
                store.errorMessage = nil
            }
            Button(language.text("Đồng ý", "OK"), role: .cancel) { store.errorMessage = nil }
        } message: {
            Text(store.errorMessage ?? "")
        }
    }
}
