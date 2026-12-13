import Foundation

enum MenuBarQuotaVerification: Equatable {
    case verified
    case cached
    case unverified
    /// Last successful numbers kept, but the poll is older than the freshness window.
    case stale(ageSeconds: Int)

    func caption(in language: AppLanguage) -> String? {
        switch self {
        case .verified:
            return nil
        case .cached:
            return language == .vietnamese ? "Cache · chưa xác minh" : "Cached · unverified"
        case .unverified:
            return language == .vietnamese ? "Chưa xác minh" : "Unverified"
        case .stale(let age):
            let minutes = max(1, age / 60)
            return language == .vietnamese
                ? "Cũ · \(minutes)p trước"
                : "Stale · \(minutes)m ago"
        }
    }

    func compactCaption(in language: AppLanguage) -> String? {
        switch self {
        case .verified:
            return nil
        case .cached:
            return "cache"
        case .unverified:
            return "?"
        case .stale:
            return language == .vietnamese ? "cũ" : "stale"
        }
    }

    var isStale: Bool {
        if case .stale = self { return true }
        return false
    }
}

/// Active Codex account telemetry formatted for the macOS menu bar item & popover.
struct MenuBarQuotaSnapshot {
    let providerName: String
    let fivePercent: Int?
    let weekPercent: Int?
    /// Short label for the primary window: 5h on Plus/Pro, 1M on Free/Go.
    let primaryLabel: String
    /// False for Free/Go plans, which have no weekly limit.
    let showsWeekly: Bool
    let fiveResetDate: Date?
    let weeklyResetDate: Date?
    let bankedCount: Int
    let planLabel: String?
    let displayName: String?
    let email: String?
    let requiresLogin: Bool
    let verification: MenuBarQuotaVerification
    let fetchedAt: Date?

    /// Treat usage older than this as stale.
    static let staleAfterSeconds: TimeInterval = 10 * 60

    init(codex account: SavedAccount?, now: Date = .now) {
        providerName = "Codex"
        fivePercent = account?.usage?.fiveHour?.displayRemainingPercent
        weekPercent = account?.usage?.weekly?.displayRemainingPercent
        primaryLabel = account?.usage?.primaryWindowLabel ?? "5h"
        showsWeekly = account?.usage?.showsWeeklyWindow ?? true
        fiveResetDate = account?.usage?.fiveHour?.resetAt.value
        weeklyResetDate = account?.usage?.weekly?.resetAt.value
        bankedCount = account?.bankedResetCount ?? 0
        planLabel = account?.planLabel
        displayName = account?.displayName
        email = account?.email
        requiresLogin = account?.requiresLogin ?? false
        fetchedAt = account?.usage?.fetchedAt?.value
        if account?.usage == nil {
            verification = .unverified
        } else if let fetchedAt,
                  now.timeIntervalSince(fetchedAt) > Self.staleAfterSeconds {
            verification = .stale(ageSeconds: Int(now.timeIntervalSince(fetchedAt)))
        } else if account?.usageError == nil {
            verification = .verified
        } else {
            verification = .cached
        }
    }
}

enum MenuBarStatusFormatter {
    struct Output: Equatable {
        var title: String
        var symbolName: String
        var tooltip: String
    }

    static func format(
        snapshot: MenuBarQuotaSnapshot,
        style: MenuBarDisplayStyle,
        openAIIssue: Bool,
        resetAsClock: Bool,
        language: AppLanguage
    ) -> Output {
        let title: String = {
            switch style {
            case .iconOnly:
                return ""
            case .primaryPercent:
                guard let five = snapshot.fivePercent else { return "—" }
                return "\(five)%"
            case .dualPercent:
                let primary = "\(snapshot.primaryLabel.lowercased()) \(snapshot.fivePercent.map { "\($0)%" } ?? "—")"
                if snapshot.showsWeekly {
                    let wkLabel = language == .vietnamese ? "tuần" : "7d"
                    let wkValue = snapshot.weekPercent.map { "\($0)%" } ?? "—"
                    return "\(primary) · \(wkLabel) \(wkValue)"
                }
                return primary
            }
        }()

        let exhausted = snapshot.fivePercent == 0 || (snapshot.showsWeekly && snapshot.weekPercent == 0)
        let symbolName: String = {
            if openAIIssue || snapshot.requiresLogin || exhausted {
                return "exclamationmark.triangle.fill"
            }
            if snapshot.fivePercent != nil {
                return "bolt.circle.fill"
            }
            return "gauge.with.dots.needle.50percent"
        }()

        var lines: [String] = []
        if let name = snapshot.displayName {
            let plan = snapshot.planLabel.map { " (\($0))" } ?? ""
            lines.append("Codex Roster — \(name)\(plan)")
        } else {
            lines.append("Codex Roster")
        }
        if let email = snapshot.email, !email.isEmpty {
            lines.append(email)
        }
        let fiveText = snapshot.fivePercent.map { "\($0)%" } ?? "—"
        let fiveReset = snapshot.fiveResetDate.map {
            " · ↺ " + ResetClockFormat.compact($0, asClock: resetAsClock, language: language)
        } ?? ""
        lines.append("\(snapshot.primaryLabel): \(fiveText)\(fiveReset)")
        if snapshot.showsWeekly {
            let wkText = snapshot.weekPercent.map { "\($0)%" } ?? "—"
            let wkReset = snapshot.weeklyResetDate.map {
                " · ↺ " + ResetClockFormat.compact($0, asClock: resetAsClock, language: language)
            } ?? ""
            lines.append((language == .vietnamese ? "Tuần: " : "Weekly: ") + "\(wkText)\(wkReset)")
        }
        if snapshot.bankedCount > 0 {
            lines.append(language == .vietnamese
                ? "Banked reset: ×\(snapshot.bankedCount)"
                : "Banked resets: ×\(snapshot.bankedCount)")
        }
        if let caption = snapshot.verification.caption(in: language) {
            lines.append(caption)
        }
        if openAIIssue {
            lines.append(language == .vietnamese ? "Cảnh báo: Sự cố OpenAI" : "Warning: OpenAI service issue")
        }

        return Output(
            title: title,
            symbolName: symbolName,
            tooltip: lines.joined(separator: "\n")
        )
    }
}

/// Monotonic cooldown for passive UI refreshes. Explicit refresh remains immediate.
struct PassiveRefreshGate {
    private var lastRequest: TimeInterval?
    let interval: TimeInterval

    init(interval: TimeInterval) {
        self.interval = interval
    }

    mutating func request(at now: TimeInterval = ProcessInfo.processInfo.systemUptime) -> Bool {
        if let lastRequest, now >= lastRequest, now - lastRequest < interval { return false }
        lastRequest = now
        return true
    }
}
