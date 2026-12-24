import Foundation

/// Quota of one account projected onto the shared "now → +5h" axis of the popover.
enum QuotaTimeline {
    static let horizon: TimeInterval = 5 * 3600

    /// Remaining quota between two axis positions. Every value is 0...1.
    struct Segment: Equatable {
        let start: Double
        let end: Double
        let from: Double
        let to: Double
    }

    /// Shown instead of a lane when the next five hours hold nothing to draw.
    enum Message: Equatable {
        case needsLogin
        case needsRecovery
        case quotaError
        case noData
        case onCredits
        case resetPassed
        case weekOut(until: Date)
        case out(until: Date)
    }

    enum Lane: Equatable {
        case segments([Segment])
        case message(Message)
    }

    static func position(of date: Date, now: Date) -> Double {
        min(1, max(0, date.timeIntervalSince(now) / horizon))
    }

    /// When every depleted window has reset. Nil when nothing is depleted or the
    /// reset time already passed, i.e. the cached reading is out of date.
    static func recoveryDate(of account: SavedAccount, now: Date) -> Date? {
        guard let latest = account.quotaWindowsForSwitch.filter(\.isDepleted).map(\.resetAt.value).max(),
              latest > now else { return nil }
        return latest
    }

    /// Forecast moment the active window empties, only when that happens before
    /// its reset and the estimate is worth showing.
    static func emptyDate(active: SavedAccount?, forecast: QuotaForecastOutput?, now: Date) -> Date? {
        guard let active, let window = active.usage?.fiveHour, !window.isDepleted,
              let forecast, forecast.accountId == nil || forecast.accountId == active.id,
              let five = forecast.fiveHour, five.confidence != "low",
              let minutes = five.timeToEmptyMinutes else { return nil }
        let empty = (forecast.generatedAt?.value ?? now).addingTimeInterval(minutes * 60)
        return empty > now && empty < window.resetAt.value ? empty : nil
    }

    static func lane(for account: SavedAccount, now: Date, emptyAt: Date? = nil) -> Lane {
        if account.requiresLogin { return .message(.needsLogin) }
        if account.requiresLocalRecovery { return .message(.needsRecovery) }
        if account.hasTransientUsageError { return .message(.quotaError) }
        guard let primary = account.primaryQuotaWindow else { return .message(.noData) }

        let end = now.addingTimeInterval(horizon)
        let level = Double(min(100, max(0, primary.remainingPercent))) / 100
        let reset = primary.resetAt.value

        if account.quotaWindowsForSwitch.contains(where: \.isDepleted) {
            if account.hasUsableCredits { return .message(.onCredits) }
            guard let recovery = recoveryDate(of: account, now: now) else { return .message(.resetPassed) }
            guard recovery < end else {
                return .message(account.usage?.weekly?.isDepleted == true
                    ? .weekOut(until: recovery) : .out(until: recovery))
            }
            let start = position(of: recovery, now: now)
            // Only the weekly window was out: the five-hour one keeps its level until its own reset.
            if reset > recovery, reset < end {
                let step = position(of: reset, now: now)
                return .segments([
                    Segment(start: start, end: step, from: level, to: level),
                    Segment(start: step, end: 1, from: 1, to: 1),
                ])
            }
            let after = reset <= recovery ? 1 : level
            return .segments([Segment(start: start, end: 1, from: after, to: after)])
        }

        var segments: [Segment] = []
        let step = reset > now && reset < end ? position(of: reset, now: now) : 1
        if let emptyAt {
            // Past the edge of the axis the lane is cut off part-way down the slope.
            let length = emptyAt.timeIntervalSince(now) / horizon
            let stop = min(1, length)
            segments.append(Segment(start: 0, end: stop, from: level, to: level * (1 - stop / length)))
        } else {
            segments.append(Segment(start: 0, end: step, from: level, to: level))
        }
        if step < 1 { segments.append(Segment(start: step, end: 1, from: 1, to: 1)) }
        return .segments(segments)
    }

    /// Remaining quota at the start of each of the next five hours. Nil when the
    /// reading cannot be trusted or there is nothing to draw.
    static func hourLevels(for account: SavedAccount, now: Date, emptyAt: Date? = nil) -> [Double]? {
        switch lane(for: account, now: now, emptyAt: emptyAt) {
        case .message(.weekOut), .message(.out), .message(.onCredits):
            return Array(repeating: 0, count: 5)
        case .message:
            return nil
        case .segments(let segments):
            return (0..<5).map { hour in
                let position = Double(hour) / 5
                guard let segment = segments.last(where: { $0.start <= position && position < $0.end }) else { return 0 }
                let progress = (position - segment.start) / (segment.end - segment.start)
                return segment.from + (segment.to - segment.from) * progress
            }
        }
    }

    /// Whole hours worth labelling, leaving room for the "Now" label.
    static func hourTicks(now: Date, calendar: Calendar = .current) -> [Date] {
        guard let first = calendar.nextDate(
            after: now, matching: DateComponents(minute: 0, second: 0), matchingPolicy: .nextTime
        ) else { return [] }
        return (0..<5)
            .map { first.addingTimeInterval(Double($0) * 3600) }
            .filter { (0.2...0.96).contains($0.timeIntervalSince(now) / horizon) }
    }
}

/// Names for a roster where several accounts may belong to the same person.
enum RosterNames {
    /// Shared names get the shortest addition that tells the whole group apart.
    static func resolve(_ accounts: [SavedAccount]) -> [UUID: String] {
        var names: [UUID: String] = [:]
        for (name, group) in Dictionary(grouping: accounts, by: \.displayName) {
            func withPlan(_ text: String, _ account: SavedAccount) -> String {
                [text, account.planLabel ?? ""].filter { !$0.isEmpty }.joined(separator: ", ")
            }
            func mailbox(_ account: SavedAccount) -> String { String(account.email.prefix { $0 != "@" }) }
            let options: [(SavedAccount) -> String] = [
                { _ in name },
                { withPlan(name, $0) },
                { mailbox($0) },
                { withPlan(mailbox($0), $0) },
                { $0.email },
            ]
            let label = options.first { option in Set(group.map(option)).count == group.count } ?? { withPlan($0.email, $0) }
            for account in group { names[account.id] = label(account) }
        }
        return names
    }
}

/// The single question the popover answers first: how long can I keep working?
enum QuotaOutlook: Equatable {
    case noSession
    case needsLogin(String)
    case needsRecovery(String)
    case lastsUntil(String, Date)
    case percentLeft(String, Int)
    case onCredits(String)
    case noData(String)
    /// The active account is out, another one is ready.
    case depleted(String)
    /// Nobody has quota; the named account returns first.
    case allOut(until: Date?, first: String?)

    static func resolve(
        accounts: [SavedAccount], names: [UUID: String] = [:], emptyAt: Date?, now: Date
    ) -> QuotaOutlook {
        let live = accounts.filter { !$0.archived }
        guard let active = live.first(where: \.isActive) else { return .noSession }
        let name = names[active.id] ?? active.displayName
        if active.requiresLogin { return .needsLogin(name) }
        if active.requiresLocalRecovery { return .needsRecovery(name) }
        guard let primary = active.primaryQuotaWindow else { return .noData(name) }
        if active.isExhaustedForSwitch {
            if live.contains(where: { $0.triage == .ready }) { return .depleted(name) }
            let next = live
                .filter { !$0.usageErrorBlocksActivation }
                .compactMap { account in
                    QuotaTimeline.recoveryDate(of: account, now: now).map { (names[account.id] ?? account.displayName, $0) }
                }
                .min { $0.1 < $1.1 }
            return .allOut(until: next?.1, first: next?.0)
        }
        if active.quotaWindowsForSwitch.contains(where: \.isDepleted) { return .onCredits(name) }
        if let emptyAt { return .lastsUntil(name, emptyAt) }
        return .percentLeft(name, primary.displayRemainingPercent)
    }

    /// Moment marked across every lane, so it is obvious who still has quota then.
    var handover: Date? {
        switch self {
        case .lastsUntil(_, let date): date
        case .allOut(let until, _): until
        default: nil
        }
    }
}

/// Popover list sections, ordered by what the user needs to know.
struct RosterTimelineSection: Identifiable, Equatable {
    enum Kind: Equatable { case active, ready, readyFree, waiting, needsAction, archived }

    let kind: Kind
    let accounts: [SavedAccount]
    var id: Kind { kind }

    func hasLanes(now: Date) -> Bool {
        accounts.contains {
            if case .segments = QuotaTimeline.lane(for: $0, now: now) { true } else { false }
        }
    }

    static func == (left: Self, right: Self) -> Bool {
        left.kind == right.kind && left.accounts.map(\.id) == right.accounts.map(\.id)
    }

    /// `sorted` keeps the user's chosen order, except waiting accounts: those
    /// always read soonest-back first. Ready accounts are split into paid tiers
    /// (Plus/Pro/Team) and Free/Go so the distinction is obvious at a glance.
    /// The active account has its own lane on top, so it only joins the list
    /// while searching.
    static func sections(from sorted: [SavedAccount], includeActive: Bool, now: Date) -> [Self] {
        let resting = sorted.filter { !$0.isActive || $0.archived }
        let ready = resting.filter { $0.triage == .ready }
        let waiting = resting.filter { $0.triage == .resting }.enumerated().sorted { left, right in
            let l = QuotaTimeline.recoveryDate(of: left.element, now: now) ?? .distantFuture
            let r = QuotaTimeline.recoveryDate(of: right.element, now: now) ?? .distantFuture
            return l == r ? left.offset < right.offset : l < r
        }.map(\.element)
        return [
            Self(kind: .active, accounts: includeActive ? sorted.filter { $0.isActive && !$0.archived } : []),
            Self(kind: .ready, accounts: ready.filter { !$0.planBand.isFree }),
            Self(kind: .readyFree, accounts: ready.filter { $0.planBand.isFree }),
            Self(kind: .waiting, accounts: waiting),
            Self(kind: .needsAction, accounts: resting.filter { $0.triage == .needsAction }),
            Self(kind: .archived, accounts: resting.filter { $0.triage == .archived }),
        ].filter { !$0.accounts.isEmpty }
    }
}

/// Identifies accounts reporting a red stale update and picks the next healthy
/// switch target so the popover can offer a one-click archive/switch suggestion.
struct StaleArchiveSuggestion: Equatable {
    let activeStale: SavedAccount?
    let inactiveStale: [SavedAccount]
    let nextCandidate: SavedAccount?

    var allStaleAccounts: [SavedAccount] { (activeStale.map { [$0] } ?? []) + inactiveStale }
    var allStaleIDs: Set<UUID> { Set(allStaleAccounts.map(\.id)) }

    static func == (left: Self, right: Self) -> Bool {
        left.activeStale?.id == right.activeStale?.id
            && left.inactiveStale.map(\.id) == right.inactiveStale.map(\.id)
            && left.nextCandidate?.id == right.nextCandidate?.id
    }

    static func resolve(
        accounts: [SavedAccount],
        sortedReady: [SavedAccount],
        now: Date
    ) -> Self? {
        let live = accounts.filter { !$0.archived }
        let activeStale = live.first { $0.isActive && $0.hasRedStaleUpdate(now: now) }
        let inactiveStale = live.filter { !$0.isActive && $0.hasRedStaleUpdate(now: now) }
        guard activeStale != nil || !inactiveStale.isEmpty else { return nil }
        let eligible = sortedReady.filter {
            !$0.isActive && !$0.archived && !$0.hasRedStaleUpdate(now: now)
        }
        let nextCandidate = eligible.first { !$0.planBand.isFree } ?? eligible.first
        return Self(
            activeStale: activeStale,
            inactiveStale: inactiveStale,
            nextCandidate: nextCandidate
        )
    }
}
