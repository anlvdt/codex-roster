import Foundation
import Testing
@testable import CodexRoster

private func menuBarTestAccount(
    email: String = "user@example.invalid",
    name: String? = "User",
    customLabel: String? = nil,
    plan: String? = "Plus",
    workspaceName: String? = nil,
    active: Bool = false,
    archived: Bool = false,
    fivePercent: Int? = 84,
    fiveResetOffset: TimeInterval? = 3600,
    weeklyPercent: Int? = 62,
    weeklyResetOffset: TimeInterval? = 3 * 86_400,
    fetchedOffset: TimeInterval = -30,
    usageError: String? = nil,
    primaryWindowKind: String? = nil
) -> SavedAccount {
    let now = Date()
    let five = fivePercent.map {
        UsageWindow(remainingPercent: $0, resetAt: RustDate(value: now.addingTimeInterval(fiveResetOffset ?? 3600)))
    }
    let weekly = weeklyPercent.map {
        UsageWindow(remainingPercent: $0, resetAt: RustDate(value: now.addingTimeInterval(weeklyResetOffset ?? 86_400)))
    }
    let usage = (five != nil || weekly != nil)
        ? AccountUsage(
            fetchedAt: RustDate(value: now.addingTimeInterval(fetchedOffset)),
            fiveHour: five,
            weekly: weekly,
            credits: nil,
            bankedResets: nil,
            subscriptionActiveUntil: nil,
            lunaReserve: nil,
            primaryWindowKind: primaryWindowKind
        )
        : nil
    return SavedAccount(
        id: UUID(),
        provider: "open_ai",
        email: email,
        name: name,
        customLabel: customLabel,
        planLabel: plan,
        environment: "macos",
        isActive: active,
        archived: archived,
        usage: usage,
        usageError: usageError,
        workspaceName: workspaceName
    )
}

@Test func menuBarFormatterRendersStylesFreeMonthlyAndIncidentSymbols() {
    let now = Date()
    let account = menuBarTestAccount(active: true, fivePercent: 84, weeklyPercent: 62)
    let snapshot = MenuBarQuotaSnapshot(codex: account, now: now)

    let dualEN = MenuBarStatusFormatter.format(
        snapshot: snapshot,
        style: .dualPercent,
        openAIIssue: false,
        resetAsClock: false,
        language: .english
    )
    #expect(dualEN.title == "84%" && dualEN.detail == "wk 62%")
    if case .hours(let levels) = dualEN.icon { #expect(levels.count == 5 && abs(levels[0] - 0.84) < 0.001) } else { Issue.record("Expected hour bars") }
    #expect(dualEN.tooltip.contains("user@example.invalid"))

    let primaryOnly = MenuBarStatusFormatter.format(
        snapshot: snapshot,
        style: .primaryPercent,
        openAIIssue: false,
        resetAsClock: false,
        language: .english
    )
    #expect(primaryOnly.title == "84%" && primaryOnly.detail.isEmpty)

    let iconOnly = MenuBarStatusFormatter.format(
        snapshot: snapshot,
        style: .iconOnly,
        openAIIssue: false,
        resetAsClock: false,
        language: .english
    )
    #expect(iconOnly.title.isEmpty && iconOnly.detail.isEmpty)

    let freeAccount = menuBarTestAccount(
        plan: "Free",
        active: true,
        fivePercent: 80,
        fiveResetOffset: 20 * 86_400,
        weeklyPercent: nil,
        primaryWindowKind: "monthly"
    )
    let freeSnapshot = MenuBarQuotaSnapshot(codex: freeAccount, now: now)
    let freeFormatted = MenuBarStatusFormatter.format(
        snapshot: freeSnapshot,
        style: .dualPercent,
        openAIIssue: true,
        resetAsClock: false,
        language: .english
    )
    #expect(freeFormatted.title == "80%" && freeFormatted.detail.isEmpty)
    #expect(freeFormatted.icon == .warning)
}

@Test func menuBarSnapshotHandlesNilAndStaleAccounts() {
    let empty = MenuBarQuotaSnapshot(codex: nil)
    #expect(empty.providerName == "Codex")
    #expect(empty.fivePercent == nil && empty.weekPercent == nil)
    #expect(empty.verification == .unverified)

    let stale = menuBarTestAccount(fetchedOffset: -(15 * 60))
    let snapshot = MenuBarQuotaSnapshot(codex: stale)
    if case .stale = snapshot.verification {
        // expected
    } else {
        Issue.record("Expected stale verification for 15m old snapshot")
    }
}

@Test func passiveRefreshCoalescesRapidCallsButEventuallyRefreshes() {
    var gate = PassiveRefreshGate(interval: 60)
    let first = gate.request(at: 100)
    let duplicate = gate.request(at: 100)
    let recent = gate.request(at: 159.999)
    let expired = gate.request(at: 160)
    let rollback = gate.request(at: 20)
    #expect(first && !duplicate && !recent && expired && rollback)
}

@Test func paceMarkerClampsBoundariesAndComputesFraction() {
    let now = Date(timeIntervalSince1970: 1_000_000)
    #expect(QuotaPaceMarker.remainingTimeFraction(resetAt: now.addingTimeInterval(-10), windowDuration: 18_000, now: now) == nil)
    #expect(QuotaPaceMarker.remainingTimeFraction(resetAt: now.addingTimeInterval(100), windowDuration: 18_000, now: now) == nil) // < 0.02
    #expect(QuotaPaceMarker.remainingTimeFraction(resetAt: now.addingTimeInterval(17_900), windowDuration: 18_000, now: now) == nil) // > 0.98
    let mid = QuotaPaceMarker.remainingTimeFraction(resetAt: now.addingTimeInterval(9_000), windowDuration: 18_000, now: now)
    #expect(mid != nil && abs(mid! - 0.5) < 0.001)
}

@MainActor @Test func accountSortSupportsSoonestResetAndPlanFirst() {
    let soon = menuBarTestAccount(email: "soon@example.invalid", name: "Soon", plan: "Plus", fivePercent: 20, fiveResetOffset: 600, weeklyPercent: 40)
    let later = menuBarTestAccount(email: "later@example.invalid", name: "Later", plan: "Pro", fivePercent: 90, fiveResetOffset: 7200, weeklyPercent: 90)
    let noReset = menuBarTestAccount(email: "none@example.invalid", name: "None", plan: "Plus", fivePercent: nil, weeklyPercent: nil)

    let byReset = AccountStore.sortAccounts([later, noReset, soon], mode: .soonestReset)
    #expect(byReset.map(\.email) == ["soon@example.invalid", "later@example.invalid", "none@example.invalid"])

    let byPlan = AccountStore.sortAccounts([soon, later], mode: .planThenQuota)
    #expect(byPlan.map(\.email) == ["later@example.invalid", "soon@example.invalid"])
}

@Test func menuBarListHeightFollowsContentUpToItsLimit() {
    #expect(MenuBarRosterLayout.popoverWidth(expanded: false) < MenuBarRosterLayout.popoverWidth(expanded: true))
    // Two sections, three rows, one of them open.
    #expect(MenuBarRosterLayout.listHeight(sectionCounts: [1, 2], expanded: false, availableHeight: 900) == 152)
    #expect(MenuBarRosterLayout.listHeight(sectionCounts: [1, 2], hasOpenRow: true, expanded: false, availableHeight: 900) == 198)
    #expect(MenuBarRosterLayout.listHeight(sectionCounts: [100], expanded: false, availableHeight: 900) == MenuBarRosterLayout.collapsedListHeight)
    #expect(MenuBarRosterLayout.listHeight(sectionCounts: [100], expanded: true, availableHeight: 900) == 900)
    #expect(MenuBarRosterLayout.listHeight(sectionCounts: [100], expanded: false, availableHeight: 200) == 200)
}

@Test func menuBarDisplayedRosterSearchMatchesNameEmailPlanAndWorkspace() {
    let plus = menuBarTestAccount(email: "alice@example.invalid", name: "Alice", plan: "Plus")
    let biz = menuBarTestAccount(
        email: "alice@corp.example.invalid",
        name: "Alice Corp",
        customLabel: "Design Squad",
        plan: "Business",
        workspaceName: "Acme Org"
    )
    let free = menuBarTestAccount(email: "bob@example.invalid", name: "Bob", plan: "Free")
    let accounts = [plus, biz, free]

    #expect(MenuBarDisplayedRoster(accounts: accounts, filter: .all, searchQuery: "  ").accounts.count == 3)
    #expect(MenuBarDisplayedRoster(accounts: accounts, filter: .all, searchQuery: "acme").accounts.map(\.email) == ["alice@corp.example.invalid"])
    #expect(MenuBarDisplayedRoster(accounts: accounts, filter: .all, searchQuery: "business").accounts.map(\.email) == ["alice@corp.example.invalid"])
    #expect(MenuBarDisplayedRoster(accounts: accounts, filter: .all, searchQuery: "design").accounts.map(\.email) == ["alice@corp.example.invalid"])
    #expect(MenuBarDisplayedRoster(accounts: accounts, filter: .all, searchQuery: "bob@").accounts.map(\.email) == ["bob@example.invalid"])
}
