import AppKit
import SwiftUI

/// Single window for settings, backup, operations and about, with a sidebar.
struct RosterConsoleView: View {
    @EnvironmentObject private var store: AccountStore
    @EnvironmentObject private var language: LanguageStore
    @ObservedObject private var selection = RosterConsoleSelection.shared

    var body: some View {
        HStack(spacing: 0) {
            sidebar
            Divider()
            VStack(spacing: 0) {
                banners
                tabContent
                    .rosterConsoleTypography()
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
        }
        .frame(
            minWidth: RosterSecondaryChrome.consoleMinWidth,
            idealWidth: RosterSecondaryChrome.consoleWidth,
            minHeight: RosterSecondaryChrome.consoleMinHeight,
            idealHeight: RosterSecondaryChrome.consoleHeight
        )
        .background(Color(nsColor: .windowBackgroundColor))
        .tint(TimelinePalette.quota)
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
        // SwiftUI `Window(title:)` does not refresh when LanguageStore changes.
        .background {
            SyncNamedWindowTitle(
                title: RosterWindowSurface.consoleWindowTitle(),
                windowID: RosterConsoleTab.windowID
            )
        }
        .onChange(of: language.language) { _, _ in
            RosterWindowSurface.syncConsoleWindowTitle(
                RosterWindowSurface.consoleWindowTitle()
            )
        }
    }

    private var sidebar: some View {
        List(selection: Binding<RosterConsoleTab?>(
            get: { selection.tab },
            set: { if let tab = $0 { selection.select(tab) } }
        )) {
            Section { rows(RosterConsoleTab.settingsTabs) }
            Section { rows(RosterConsoleTab.infoTabs) }
        }
        .listStyle(.sidebar)
        .frame(width: RosterSecondaryChrome.sidebarWidth)
    }

    private func rows(_ tabs: [RosterConsoleTab]) -> some View {
        ForEach(tabs) { tab in
            Label(tab.title(in: language), systemImage: tab.systemImage).tag(tab)
        }
    }

    @ViewBuilder
    private var banners: some View {
        if let toast = store.toast {
            RosterToastBanner(toast: toast) { store.toast = nil }
            Divider()
        }
        if let warning = store.statusWarnings.first {
            RosterToastBanner(
                toast: RosterToast(text: warning, kind: .failure),
                dismiss: { store.dismissStatusWarnings() }
            )
            Divider()
        }
    }

    @ViewBuilder
    private var tabContent: some View {
        switch selection.tab {
        case .settings: GeneralSettingsPane()
        case .menuBar: MenuBarSettingsPane()
        case .automation: AutomationSettingsPane()
        case .backup: BackupSettingsPane(operation: $selection.backupOperation)
        case .operations: OperationsView()
        case .about: AboutView()
        }
    }
}

/// Opens/raises the console when Commands or other surfaces post `.openRosterConsole`.
struct RosterConsoleOpenBridge: ViewModifier {
    func body(content: Content) -> some View {
        content
            .onReceive(NotificationCenter.default.publisher(for: .openRosterConsole)) { notification in
                if let raw = notification.object as? String,
                   let tab = RosterConsoleTab(rawValue: raw) {
                    RosterConsolePresenter.request(tab)
                }
            }
            .onReceive(NotificationCenter.default.publisher(for: .exportBackup)) { _ in
                RosterConsolePresenter.requestBackup(.export)
            }
            .onReceive(NotificationCenter.default.publisher(for: .importBackup)) { _ in
                RosterConsolePresenter.requestBackup(.import)
            }
    }
}

extension View {
    func rosterConsoleOpenBridge() -> some View {
        modifier(RosterConsoleOpenBridge())
    }
}

/// Transient confirmation banner. Success and failure use different glyphs and
/// semantic colours so it still reads in Light Mode (audit FLOW-2/VIS-1).
struct RosterToastBanner: View {
    let toast: RosterToast
    let dismiss: () -> Void
    @EnvironmentObject private var language: LanguageStore

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: toast.kind == .success ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                .foregroundStyle(toast.kind == .success ? Color(nsColor: .systemGreen) : Color(nsColor: .systemOrange))
            Text(toast.text)
                .font(.callout)
                .foregroundStyle(Color(nsColor: .labelColor))
                .lineLimit(2)
            Spacer(minLength: 8)
            Button(action: dismiss) {
                Image(systemName: "xmark")
                    .frame(width: 20, height: 20)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(language.text("Đóng thông báo", "Dismiss notification"))
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(Color(nsColor: .controlBackgroundColor))
        .accessibilityElement(children: .combine)
    }
}
