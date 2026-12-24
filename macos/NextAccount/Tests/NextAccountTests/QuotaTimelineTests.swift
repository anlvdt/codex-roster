import Foundation
import Testing
@testable import CodexRoster

private let now = Date(timeIntervalSince1970: 1_800_000_000)

private func account(
    _ name: String, five: Int? = 100, fiveReset: Double = 5, week: Int? = 80, weekReset: Double = 72,
    active: Bool = false, archived: Bool = false, error: String? = nil, credits: UsageCredits? = nil
) -> SavedAccount {
    func window(_ percent: Int?, _ hours: Double) -> UsageWindow? {
        percent.map { UsageWindow(remainingPercent: $0, resetAt: RustDate(value: now.addingTimeInterval(hours * 3600))) }
    }
    return SavedAccount(
        id: UUID(), provider: "open_ai", email: "\(name)@example.invalid", name: name, customLabel: nil,
        planLabel: "Plus", environment: "macos", isActive: active, archived: archived,
        usage: AccountUsage(
            fetchedAt: RustDate(value: now), fiveHour: window(five, fiveReset), weekly: window(week, weekReset),
            credits: credits, bankedResets: nil, subscriptionActiveUntil: nil, lunaReserve: nil, primaryWindowKind: "five_hour"
        ),
        usageError: error
    )
}

private func forecast(_ minutes: Double?, confidence: String = "high", id: UUID? = nil) -> QuotaForecastOutput {
    QuotaForecastOutput(
        accountId: id, generatedAt: RustDate(value: now),
        fiveHour: QuotaWindowForecast(
            window: "five_hour", remainingPercent: 20, burnPerMinute: 1, timeToEmptyMinutes: minutes,
            ciLowMinutes: nil, ciHighMinutes: nil, confidence: confidence, sampleCount: 9
        ),
        weekly: nil
    )
}

private func segment(_ start: Double, _ end: Double, _ from: Double, _ to: Double) -> QuotaTimeline.Segment {
    .init(start: start, end: end, from: from, to: to)
}

@Test func laneStepsToFullAtTheResetAndSlopesWhenForecastToEmpty() {
    let partial = account("a", five: 50, fiveReset: 2.5)
    #expect(QuotaTimeline.lane(for: partial, now: now)
        == .segments([segment(0, 0.5, 0.5, 0.5), segment(0.5, 1, 1, 1)]))
    #expect(QuotaTimeline.lane(for: partial, now: now, emptyAt: now.addingTimeInterval(1.25 * 3600))
        == .segments([segment(0, 0.25, 0.5, 0), segment(0.5, 1, 1, 1)]))
    #expect(QuotaTimeline.lane(for: account("b"), now: now) == .segments([segment(0, 1, 1, 1)]))
}

@Test func depletedLaneStaysEmptyUntilEveryDepletedWindowHasReset() {
    #expect(QuotaTimeline.lane(for: account("a", five: 0, fiveReset: 1), now: now)
        == .segments([segment(0.2, 1, 1, 1)]))
    // Weekly returns first, then the five-hour window still has its old level until its own reset.
    #expect(QuotaTimeline.lane(for: account("b", five: 50, fiveReset: 2.5, week: 0, weekReset: 1), now: now)
        == .segments([segment(0.2, 0.5, 0.5, 0.5), segment(0.5, 1, 1, 1)]))
    // A weekly cap beyond the axis must not be drawn as quota coming back at the five-hour reset.
    let wait = now.addingTimeInterval(72 * 3600)
    #expect(QuotaTimeline.lane(for: account("c", five: 0, fiveReset: 1, week: 1), now: now)
        == .message(.weekOut(until: wait)))
    #expect(QuotaTimeline.lane(for: account("d", five: 0, fiveReset: -1), now: now) == .message(.resetPassed))
}

@Test func laneExplainsAccountsWithoutDrawableQuota() {
    #expect(QuotaTimeline.lane(for: account("a", error: "login required"), now: now) == .message(.needsLogin))
    #expect(QuotaTimeline.lane(for: account("b", five: nil, week: nil), now: now) == .message(.noData))
    let credits = UsageCredits(hasCredits: true, unlimited: true, balance: "", creditLimit: nil)
    #expect(QuotaTimeline.lane(for: account("c", five: 0, credits: credits), now: now) == .message(.onCredits))
}

@Test func emptyDateIgnoresWeakForeignAndLateForecasts() {
    let active = account("a", five: 20, fiveReset: 2, active: true)
    #expect(QuotaTimeline.emptyDate(active: active, forecast: forecast(50), now: now) == now.addingTimeInterval(3000))
    #expect(QuotaTimeline.emptyDate(active: active, forecast: forecast(50, confidence: "low"), now: now) == nil)
    #expect(QuotaTimeline.emptyDate(active: active, forecast: forecast(50, id: UUID()), now: now) == nil)
    #expect(QuotaTimeline.emptyDate(active: active, forecast: forecast(180), now: now) == nil)
    #expect(QuotaTimeline.emptyDate(active: active, forecast: forecast(nil), now: now) == nil)
}

@Test func outlookNamesTheAccountThatReturnsFirst() {
    let active = account("an", five: 0, fiveReset: 2, active: true)
    let soon = account("phuong", five: 0, fiveReset: 0.5)
    let weekOut = account("tu", five: 0, fiveReset: 0.1, week: 0)
    let signedOut = account("quan", five: 0, fiveReset: 0.2, error: "login required")
    let stored = account("kho", archived: true)
    let until = now.addingTimeInterval(1800)
    let all = [active, weekOut, signedOut, stored, soon]
    let outlook = QuotaOutlook.resolve(accounts: all, emptyAt: nil, now: now)
    #expect(outlook == .allOut(until: until, first: "phuong"))
    #expect(outlook.handover == until)
    #expect(QuotaOutlook.resolve(accounts: all + [account("duc")], emptyAt: nil, now: now) == .depleted("an"))
}

@Test func outlookOnlyPromisesATimeWhenThereIsAForecast() {
    let active = account("an", five: 23, fiveReset: 2, active: true)
    let empty = now.addingTimeInterval(3000)
    #expect(QuotaOutlook.resolve(accounts: [active], emptyAt: empty, now: now) == .lastsUntil("an", empty))
    let plain = QuotaOutlook.resolve(accounts: [active], emptyAt: nil, now: now)
    #expect(plain == .percentLeft("an", 23) && plain.handover == nil)
    #expect(QuotaOutlook.resolve(accounts: [], emptyAt: nil, now: now) == .noSession)
}

@Test func sectionsGroupByAvailabilityAndSortWaitingBySoonestReturn() {
    let active = account("an", active: true)
    let late = account("late", five: 0, fiveReset: 3), soon = account("soon", five: 0, fiveReset: 1)
    let ready = account("ready"), login = account("login", error: "login required")
    let sorted = [late, active, login, ready, soon]
    let sections = RosterTimelineSection.sections(from: sorted, includeActive: false, now: now)
    #expect(sections.map(\.kind) == [.ready, .waiting, .needsAction])
    #expect(sections[1].accounts.map(\.displayName) == ["soon", "late"])
    #expect(RosterTimelineSection.sections(from: sorted, includeActive: true, now: now).first?.kind == .active)
}

@Test func hourTicksStayClearOfTheNowLabel() {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(secondsFromGMT: 0)!
    let start = calendar.date(from: DateComponents(year: 2026, month: 12, day: 13, hour: 11, minute: 20))!
    let hours = QuotaTimeline.hourTicks(now: start, calendar: calendar).map { calendar.component(.hour, from: $0) }
    #expect(hours == [13, 14, 15, 16])
}

@Test func sharedNamesAreToldApart() {
    func person(_ email: String, _ plan: String) -> SavedAccount {
        SavedAccount(id: UUID(), provider: "open_ai", email: email, name: "An", customLabel: nil, planLabel: plan,
            environment: "macos", isActive: false, archived: false, usage: nil, usageError: nil)
    }
    let solo = account("duc")
    let byPlan = [person("a@x.invalid", "Plus"), person("a@x.invalid", "Team")]
    #expect(byPlan.map { RosterNames.resolve(byPlan + [solo])[$0.id] } == ["An, Plus", "An, Team"])
    #expect(RosterNames.resolve(byPlan + [solo])[solo.id] == "duc")
    let byEmail = [person("a@x.invalid", "Plus"), person("b@x.invalid", "Plus")]
    #expect(byEmail.map { RosterNames.resolve(byEmail)[$0.id] } == ["a", "b"])
    let mixed = [person("a@x.invalid", "Team"), person("b@x.invalid", "Team"), person("b@x.invalid", "Free")]
    #expect(mixed.map { RosterNames.resolve(mixed)[$0.id] } == ["a, Team", "b, Team", "b, Free"])
}

@Test func menuBarIconFollowsTheNextFiveHours() {
    #expect(QuotaTimeline.hourLevels(for: account("a", five: 20, fiveReset: 2), now: now) == [0.2, 0.2, 1, 1, 1])
    #expect(QuotaTimeline.hourLevels(for: account("b", five: 0, fiveReset: 0.5), now: now) == [0, 1, 1, 1, 1])
    #expect(QuotaTimeline.hourLevels(for: account("c", five: 100, week: 0), now: now) == [0, 0, 0, 0, 0])
    #expect(QuotaTimeline.hourLevels(for: account("d", five: nil, week: nil), now: now) == nil)
    #expect(QuotaTimeline.hourLevels(for: account("e", error: "login required"), now: now) == nil)
}

@Test func menuBarTitleSaysWhenQuotaReturnsInsteadOfZero() {
    func format(_ account: SavedAccount, _ style: MenuBarDisplayStyle = .dualPercent, clock: Bool = true) -> MenuBarStatusFormatter.Output {
        MenuBarStatusFormatter.format(
            snapshot: MenuBarQuotaSnapshot(codex: account, now: now), style: style,
            openAIIssue: false, resetAsClock: clock, language: .english
        )
    }
    let out = account("a", five: 0, fiveReset: 2)
    #expect(format(out).title.hasPrefix("back ") && format(out).detail.isEmpty)
    #expect(format(out, clock: false).title.hasPrefix("back in "))
    #expect(format(out, .iconOnly).title.isEmpty)
    let credits = UsageCredits(hasCredits: true, unlimited: true, balance: "", creditLimit: nil)
    #expect(format(account("b", five: 0, credits: credits)).title == "credits")
}

private func planFixture(
    _ name: String,
    plan: String?,
    active: Bool = false,
    archived: Bool = false,
    fetchedMinutesAgo: TimeInterval = 0,
    error: String? = nil,
    primaryWindowKind: String = "five_hour"
) -> SavedAccount {
    let fetched = now.addingTimeInterval(-fetchedMinutesAgo * 60)
    return SavedAccount(
        id: UUID(),
        provider: "open_ai",
        email: "\(name)@example.invalid",
        name: name,
        customLabel: nil,
        planLabel: plan,
        environment: "macos",
        isActive: active,
        archived: archived,
        usage: AccountUsage(
            fetchedAt: RustDate(value: fetched),
            fiveHour: UsageWindow(remainingPercent: 80, resetAt: RustDate(value: now.addingTimeInterval(3 * 3600))),
            weekly: primaryWindowKind == "monthly"
                ? nil
                : UsageWindow(remainingPercent: 60, resetAt: RustDate(value: now.addingTimeInterval(72 * 3600))),
            credits: nil,
            bankedResets: nil,
            subscriptionActiveUntil: nil,
            lunaReserve: nil,
            primaryWindowKind: primaryWindowKind
        ),
        usageError: error
    )
}

@Test func sectionsSplitPaidPlansAndFreeAccountsClearly() {
    let pro = planFixture("pro", plan: "Pro")
    let plus = planFixture("plus", plan: "Plus")
    let team = planFixture("team", plan: "Team")
    let biz = planFixture("biz", plan: "Business")
    let free = planFixture("free", plan: "Free", primaryWindowKind: "monthly")
    let go = planFixture("go", plan: "Go", primaryWindowKind: "monthly")
    let sections = RosterTimelineSection.sections(from: [pro, free, plus, team, go, biz], includeActive: false, now: now)
    #expect(sections.map(\.kind) == [.ready, .readyFree])
    #expect(sections[0].accounts.map(\.displayName) == ["pro", "plus", "team", "biz"])
    #expect(sections[1].accounts.map(\.displayName) == ["free", "go"])
}

@Test func planBandClassifiesTiersAndMonthlyFallback() {
    #expect(planFixture("a", plan: "Pro").planBand == .pro)
    #expect(planFixture("b", plan: "Plus").planBand == .plus)
    #expect(planFixture("c", plan: "Team").planBand == .team)
    #expect(planFixture("d", plan: "Business").planBand == .business)
    #expect(planFixture("e", plan: "Enterprise").planBand == .enterprise)
    #expect(planFixture("f", plan: "Edu").planBand == .edu)
    #expect(planFixture("g", plan: "Free").planBand == .free)
    #expect(planFixture("h", plan: "Go").planBand == .free)
    #expect(planFixture("i", plan: nil, primaryWindowKind: "monthly").planBand == .free)
    #expect(planFixture("j", plan: "Go").planBand.shortBadge(planLabel: "Go") == "GO")
    #expect(planFixture("k", plan: "Free").planBand.shortBadge(planLabel: "Free") == "FREE")
}

@Test func staleUpdateDetectionAndArchiveSuggestion() {
    let freshActive = planFixture("fresh-active", plan: "Plus", active: true, fetchedMinutesAgo: 5)
    let freshInactive = planFixture("fresh-inactive", plan: "Team", fetchedMinutesAgo: 15)
    let archivedStale = planFixture("archived-stale", plan: "Plus", archived: true, fetchedMinutesAgo: 999)
    #expect(StaleArchiveSuggestion.resolve(
        accounts: [freshActive, freshInactive, archivedStale],
        sortedReady: [freshInactive],
        now: now
    ) == nil)

    let staleActive = planFixture("stale-active", plan: "Plus", active: true, fetchedMinutesAgo: 9118)
    let staleFree = planFixture("stale-free", plan: "Free", fetchedMinutesAgo: 45, primaryWindowKind: "monthly")
    let staleError = planFixture("stale-err", plan: "Team", fetchedMinutesAgo: 12, error: "temporary error")
    let healthyPaid = planFixture("healthy-paid", plan: "Team", fetchedMinutesAgo: 2)
    let healthyFree = planFixture("healthy-free", plan: "Free", fetchedMinutesAgo: 1, primaryWindowKind: "monthly")

    let suggestion = StaleArchiveSuggestion.resolve(
        accounts: [staleActive, staleFree, staleError, healthyPaid, healthyFree, archivedStale],
        sortedReady: [healthyFree, healthyPaid, staleFree],
        now: now
    )
    #expect(suggestion?.activeStale?.displayName == "stale-active")
    #expect(suggestion?.inactiveStale.map(\.displayName) == ["stale-free", "stale-err"])
    #expect(suggestion?.nextCandidate?.displayName == "healthy-paid")
}

@Test func staleAgeCopyFormatsMinutesHoursAndDays() {
    #expect(TimelineCopy.staleAge(minutes: 0, .vietnamese) == "Vừa cập nhật")
    #expect(TimelineCopy.staleAge(minutes: 0, .english) == "Updated just now")
    #expect(TimelineCopy.staleAge(minutes: 15, .vietnamese) == "Cập nhật 15 phút trước")
    #expect(TimelineCopy.staleAge(minutes: 15, .english) == "Updated 15m ago")
    #expect(TimelineCopy.staleAge(minutes: 180, .vietnamese) == "Cập nhật 3 giờ trước")
    #expect(TimelineCopy.staleAge(minutes: 180, .english) == "Updated 3h ago")
    #expect(TimelineCopy.staleAge(minutes: 9118, .vietnamese) == "Cập nhật 6 ngày trước")
    #expect(TimelineCopy.staleAge(minutes: 9118, .english) == "Updated 6d ago")
    #expect(TimelineCopy.compactAge(minutes: 15, .vietnamese) == "15p")
    #expect(TimelineCopy.compactAge(minutes: 180, .english) == "3h")
    #expect(TimelineCopy.compactAge(minutes: 9118, .vietnamese) == "6ng")
}
