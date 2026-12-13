import AppKit
import SwiftUI

/// Single console window: a native sidebar for Settings / Operations / Backup / About.
struct RosterConsoleView: View {
    @EnvironmentObject private var store: AccountStore
    @EnvironmentObject private var language: LanguageStore
    @ObservedObject private var selection = RosterConsoleSelection.shared

    var body: some View {
        HStack(spacing: 0) {
            consoleSidebar
                .frame(width: RosterSecondaryChrome.sidebarWidth)
            Divider()
            tabContent
                .rosterConsoleTypography()
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .overlay(alignment: .bottom) { consoleNotices }
        }
        .frame(
            minWidth: RosterSecondaryChrome.consoleWidth,
            idealWidth: RosterSecondaryChrome.consoleWidth,
            minHeight: RosterSecondaryChrome.consoleHeight,
            idealHeight: RosterSecondaryChrome.consoleHeight
        )
        .background(.background)
        .background { tabShortcuts }
        .animation(RosterSecondaryChrome.disclosureSpring, value: store.toast?.id)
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
                title: language.text("Bảng điều khiển", "Roster Console"),
                windowID: RosterConsoleTab.windowID
            )
        }
        .onChange(of: language.language) { _, _ in
            RosterWindowSurface.syncConsoleWindowTitle(
                language.text("Bảng điều khiển", "Roster Console")
            )
        }
    }

    /// Native source list, grouped the way System Settings groups its panes:
    /// everyday panes first, the two backup directions together, About last.
    private var consoleSidebar: some View {
        List(selection: Binding(
            get: { selection.tab },
            set: { selection.select($0) }
        )) {
            Section(language.text("Chung", "General")) {
                sidebarRow(.settings)
                sidebarRow(.operations)
            }
            Section(language.text("Sao lưu", "Backup")) {
                sidebarRow(.exportBackup)
                sidebarRow(.importBackup)
            }
            Section {
                sidebarRow(.about)
            }
        }
        .listStyle(.sidebar)
        .accessibilityLabel(language.text("Bảng điều khiển", "Roster Console"))
    }

    private func sidebarRow(_ tab: RosterConsoleTab) -> some View {
        Label(tab.title(in: language), systemImage: tab.systemImage)
            .help(tab.shortcutHelp(in: language))
            .tag(tab)
    }

    /// ⌘1…⌘5 follow the sidebar order. Zero-size buttons keep the shortcuts live
    /// without adding anything visible or to the accessibility tree.
    private var tabShortcuts: some View {
        ZStack {
            ForEach(RosterConsoleTab.sidebarOrder.indices, id: \.self) { index in
                Button("") { selection.select(RosterConsoleTab.sidebarOrder[index]) }
                    .keyboardShortcut(KeyEquivalent(Character("\(index + 1)")), modifiers: .command)
            }
        }
        .frame(width: 0, height: 0)
        .opacity(0)
        .accessibilityHidden(true)
    }

    /// Toasts float over the pane instead of pushing the whole page down.
    @ViewBuilder
    private var consoleNotices: some View {
        VStack(spacing: 6) {
            if let warning = store.statusWarnings.first {
                RosterToastBanner(
                    toast: RosterToast(text: warning, kind: .failure),
                    dismiss: { store.dismissStatusWarnings() }
                )
            }
            if let toast = store.toast {
                RosterToastBanner(toast: toast) { store.toast = nil }
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .frame(maxWidth: 520)
        .padding(.horizontal, RosterSecondaryChrome.contentPadding)
        .padding(.bottom, 16)
    }

    @ViewBuilder
    private var tabContent: some View {
        switch selection.tab {
        case .settings:
            AutomationSettingsView()
                .environmentObject(store)
                .environmentObject(language)
        case .operations:
            OperationsView()
                .environmentObject(store)
                .environmentObject(language)
        case .about:
            AboutView()
                .environmentObject(language)
        case .exportBackup:
            BackupTransferPane(operation: .export)
                .environmentObject(store)
                .environmentObject(language)
        case .importBackup:
            BackupTransferPane(operation: .import)
                .environmentObject(store)
                .environmentObject(language)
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
                RosterConsolePresenter.request(.exportBackup)
            }
            .onReceive(NotificationCenter.default.publisher(for: .importBackup)) { _ in
                RosterConsolePresenter.request(.importBackup)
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
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 20, height: 20)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(language.text("Đóng thông báo", "Dismiss notification"))
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(Color(nsColor: .separatorColor), lineWidth: 0.5)
        )
        .shadow(color: .black.opacity(0.12), radius: 10, y: 3)
        .accessibilityElement(children: .combine)
    }
}
