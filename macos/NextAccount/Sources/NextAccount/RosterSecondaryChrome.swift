import SwiftUI

/// Shared sizing and type scale for the secondary console (Settings / Operations / About / Backup).
/// Keep every tab on the same ladder so Operations metrics do not out-shout Settings copy.
enum RosterSecondaryChrome {
    /// Sidebar + a pane as wide as the old single-column console (~700pt).
    static let consoleWidth: CGFloat = 900
    static let consoleHeight: CGFloat = 760
    static let sidebarWidth: CGFloat = 196
    /// Legacy aliases kept so older call sites / previews still compile.
    static let windowWidth: CGFloat = consoleWidth
    static let settingsHeight: CGFloat = consoleHeight
    static let operationsWidth: CGFloat = consoleWidth
    static let operationsHeight: CGFloat = consoleHeight
    static let aboutWidth: CGFloat = consoleWidth
    static let aboutHeight: CGFloat = consoleHeight
    static let sheetWidth: CGFloat = 540

    static let contentPadding: CGFloat = 22
    static let sectionSpacing: CGFloat = 16
    static let blockSpacing: CGFloat = 8

    /// Page title (tab headers).
    static let title = Font.system(size: 15, weight: .semibold)
    /// Card / section heading.
    static let section = Font.system(size: 12.5, weight: .semibold)
    /// Primary readable copy and control labels.
    static let body = Font.system(size: 12.5, weight: .regular)
    /// Supporting paragraph under a section.
    static let callout = Font.system(size: 12, weight: .regular)
    /// Secondary helper text.
    static let caption = Font.system(size: 11.5, weight: .regular)
    /// Dense footnotes / chips.
    static let footnote = Font.system(size: 11, weight: .regular)
    /// Micro labels (~10pt).
    static let micro = Font.system(size: 10, weight: .regular)
    /// Banner / status SF Symbol — stay near body, not display size.
    static let iconLarge = Font.system(size: 15, weight: .semibold)
    /// Compact metric figure (cost, reset countdown).
    static let metric = Font.system(size: 14, weight: .semibold, design: .rounded)
    /// Emphasized metric figure (token totals) — still close to section size.
    static let metricLarge = Font.system(size: 15, weight: .bold, design: .rounded)

    static let cardFill = AnyShapeStyle(.ultraThinMaterial)
    static let cardRadius: CGFloat = 12

    /// Critically damped spring for secondary chrome expand/collapse.
    static let disclosureSpring = Animation.spring(response: 0.28, dampingFraction: 1.0)
}

extension View {
    /// Fill the console content area (no fixed outer frame — the hub owns sizing).
    func rosterSecondaryContent() -> some View {
        frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    func rosterSecondaryPadding() -> some View {
        padding(RosterSecondaryChrome.contentPadding)
    }

    /// Default body font + small controls for every console tab.
    func rosterConsoleTypography() -> some View {
        font(RosterSecondaryChrome.body)
            .controlSize(.small)
    }
}

/// Shared language preference control for Settings / About.
struct LanguagePreferencePicker: View {
    @EnvironmentObject private var language: LanguageStore

    var body: some View {
        VStack(alignment: .leading, spacing: RosterSecondaryChrome.blockSpacing) {
            Text(language.text("Ngôn ngữ", "Language"))
                .font(RosterSecondaryChrome.section)
            Picker(selection: $language.preference) {
                ForEach(LanguagePreference.allCases) { option in
                    Text(option.pickerLabel(in: language.language)).tag(option)
                }
            } label: {
                EmptyView()
            }
            .labelsHidden()
            .pickerStyle(.segmented)
            Text(language.text(
                "Theo hệ thống: dùng ngôn ngữ ưu tiên trong Cài đặt Hệ thống → Ngôn ngữ & Vùng.",
                "System: follows Preferred Languages in System Settings → Language & Region."
            ))
            .font(RosterSecondaryChrome.caption)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// Tabs inside the single secondary console window.
enum RosterConsoleTab: String, CaseIterable, Identifiable {
    case settings
    case operations
    case about
    case exportBackup
    case importBackup

    var id: String { rawValue }

    static let windowID = "roster-console"

    @MainActor
    func title(in language: LanguageStore) -> String {
        switch self {
        case .settings:
            language.text("Cài đặt", "Settings")
        case .operations:
            language.text("Vận hành", "Operations")
        case .about:
            language.text("Giới thiệu", "About")
        case .exportBackup:
            language.text("Xuất sao lưu", "Export")
        case .importBackup:
            language.text("Nhập sao lưu", "Import")
        }
    }

    /// Order shown in the console sidebar; ⌘1…⌘5 follow it.
    static let sidebarOrder: [RosterConsoleTab] = [.settings, .operations, .exportBackup, .importBackup, .about]

    @MainActor
    func shortcutHelp(in language: LanguageStore) -> String {
        let index = (Self.sidebarOrder.firstIndex(of: self) ?? 0) + 1
        return "\(title(in: language)) (⌘\(index))"
    }

    var systemImage: String {
        switch self {
        case .settings: "gearshape"
        case .operations: "wrench.and.screwdriver"
        case .about: "info.circle"
        case .exportBackup: "square.and.arrow.up"
        case .importBackup: "square.and.arrow.down"
        }
    }
}

/// Live tab selection shared across entry points and the console window.
@MainActor
final class RosterConsoleSelection: ObservableObject {
    static let shared = RosterConsoleSelection()

    @Published var tab: RosterConsoleTab = .settings

    func select(_ tab: RosterConsoleTab) {
        self.tab = tab
    }
}

extension Notification.Name {
    /// Open (or raise) the roster console and select a tab. `object` is `RosterConsoleTab.rawValue`.
    static let openRosterConsole = Notification.Name("codexRoster.openRosterConsole")
    /// Confirmed quota window reset — soft pulse on the notch energy indicator.
    static let codexRosterQuotaResetPulse = Notification.Name("codexRoster.quotaResetPulse")
}

/// Present the single secondary hub and select a tab.
@MainActor
enum RosterConsolePresenter {
    static var onOpenConsole: ((RosterConsoleTab) -> Void)?

    static func open(_ tab: RosterConsoleTab, using _: OpenWindowAction? = nil) {
        RosterConsoleSelection.shared.select(tab)
        if let onOpenConsole {
            onOpenConsole(tab)
        } else {
            NotificationCenter.default.post(name: .openRosterConsole, object: tab.rawValue)
        }
    }

    /// For Commands / menu actions that lack `OpenWindowAction`.
    static func request(_ tab: RosterConsoleTab) {
        RosterConsoleSelection.shared.select(tab)
        if let onOpenConsole {
            onOpenConsole(tab)
        } else {
            NotificationCenter.default.post(name: .openRosterConsole, object: tab.rawValue)
        }
    }
}
