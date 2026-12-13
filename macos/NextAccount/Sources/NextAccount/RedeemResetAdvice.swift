import Foundation

/// Pure policy: when a resting account holds banked resets, should the user
/// redeem now or wait for the natural 5H/weekly window?
///
/// Banked resets are scarce. Burning one when the window resets in ~1h wastes
/// inventory that would cover a later dry stretch.
enum RedeemResetAdvice: Equatable {
    /// Natural reset is far enough (or unknown) — redeeming is reasonable.
    case redeemNow
    /// Natural reset arrives soon; keep the banked credit for later.
    case waitForNatural(resetAt: Date, windowKind: WindowKind)
    /// Banked credit expires before (or around) the natural reset — spend it.
    case redeemBeforeExpiry(expiresAt: Date, naturalResetAt: Date?)

    enum WindowKind: String, Equatable {
        case fiveHour
        case weekly
    }

    /// Prefer waiting when the natural window recovers within this horizon.
    static let preferWaitWithin: TimeInterval = 2 * 60 * 60
    /// Stronger copy when recovery is this close.
    static let strongWaitWithin: TimeInterval = 60 * 60

    static func evaluate(
        fiveHour: UsageWindow?,
        weekly: UsageWindow?,
        banked: BankedResetSummary?,
        now: Date = .now,
        preferWaitWithin: TimeInterval = preferWaitWithin
    ) -> RedeemResetAdvice {
        let available = (banked?.credits ?? []).filter {
            $0.status.compare("available", options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame
        }
        let bankedCount = banked?.totalAvailableCount ?? 0
        guard bankedCount > 0 else { return .redeemNow }

        let natural = soonestDepletedReset(fiveHour: fiveHour, weekly: weekly, now: now)
        let soonestExpiry = available
            .compactMap(\.expiresAt?.value)
            .filter { $0 > now }
            .min()

        if let expiry = soonestExpiry {
            // Expiring banked beats a later natural reset.
            if let natural, expiry <= natural.resetAt {
                return .redeemBeforeExpiry(expiresAt: expiry, naturalResetAt: natural.resetAt)
            }
            if natural == nil, expiry.timeIntervalSince(now) <= preferWaitWithin {
                return .redeemBeforeExpiry(expiresAt: expiry, naturalResetAt: nil)
            }
        }

        if let natural {
            let until = natural.resetAt.timeIntervalSince(now)
            if until > 0, until <= preferWaitWithin {
                return .waitForNatural(resetAt: natural.resetAt, windowKind: natural.kind)
            }
        }
        return .redeemNow
    }

    private static func soonestDepletedReset(
        fiveHour: UsageWindow?,
        weekly: UsageWindow?,
        now: Date
    ) -> (resetAt: Date, kind: WindowKind)? {
        var candidates: [(Date, WindowKind)] = []
        if let fiveHour, fiveHour.isDepleted, fiveHour.resetAt.value > now {
            candidates.append((fiveHour.resetAt.value, .fiveHour))
        }
        if let weekly, weekly.isDepleted, weekly.resetAt.value > now {
            candidates.append((weekly.resetAt.value, .weekly))
        }
        // If both windows are present and weekly is depleted, 5H is irrelevant
        // for usability — still surface the soonest clock the user will see.
        return candidates.min(by: { $0.0 < $1.0 }).map { ($0.0, $0.1) }
    }
}

extension RedeemResetAdvice {
    func headline(language: AppLanguage, accountName: String, bankedCount: Int) -> String {
        switch self {
        case .redeemNow:
            return language == .vietnamese
                ? "Dùng banked reset của \(accountName)"
                : "Redeem \(accountName)'s banked reset"
        case .waitForNatural(let resetAt, _):
            let until = Self.shortRelative(resetAt, language: language)
            return language == .vietnamese
                ? "Nên chờ reset tự nhiên (\(until)) thay vì dùng banked"
                : "Prefer waiting for natural reset (\(until)) over banked"
        case .redeemBeforeExpiry(let expiresAt, _):
            let until = Self.shortRelative(expiresAt, language: language)
            return language == .vietnamese
                ? "Nên dùng banked trước khi hết hạn (\(until))"
                : "Redeem banked before it expires (\(until))"
        }
    }

    func detail(language: AppLanguage, accountName: String, bankedCount: Int) -> String {
        let countLabel = language == .vietnamese
            ? "\(bankedCount) banked reset"
            : "\(bankedCount) banked reset\(bankedCount == 1 ? "" : "s")"
        switch self {
        case .redeemNow:
            return language == .vietnamese
                ? "Không còn tài khoản nào còn quota. \(accountName) giữ \(countLabel) — chuyển sang rồi redeem trong Codex."
                : "No account has quota left. \(accountName) holds \(countLabel) — switch there, then redeem inside Codex."
        case .waitForNatural(let resetAt, let kind):
            let window = kind == .fiveHour
                ? (language == .vietnamese ? "5 giờ" : "5-hour")
                : (language == .vietnamese ? "tuần" : "weekly")
            let when = Self.clock(resetAt, language: language)
            return language == .vietnamese
                ? "\(accountName) còn \(countLabel), nhưng cửa sổ \(window) đặt lại lúc \(when). Chờ sẽ giữ banked cho lúc thật sự cần."
                : "\(accountName) still has \(countLabel), but the \(window) window resets at \(when). Waiting keeps banked for a later dry stretch."
        case .redeemBeforeExpiry(let expiresAt, let natural):
            let expiry = Self.clock(expiresAt, language: language)
            if let natural {
                let naturalClock = Self.clock(natural, language: language)
                return language == .vietnamese
                    ? "\(countLabel) hết hạn lúc \(expiry), sớm hơn reset tự nhiên (\(naturalClock)). Nên redeem để không mất lượt."
                    : "\(countLabel) expire at \(expiry), sooner than the natural reset (\(naturalClock)). Redeem so the credit is not lost."
            }
            return language == .vietnamese
                ? "\(countLabel) hết hạn lúc \(expiry). Nên redeem sớm."
                : "\(countLabel) expire at \(expiry). Redeem soon."
        }
    }

    private static func shortRelative(_ date: Date, language: AppLanguage) -> String {
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .abbreviated
        formatter.locale = language.locale
        return formatter.localizedString(for: date, relativeTo: Date())
    }

    private static func clock(_ date: Date, language: AppLanguage) -> String {
        let formatter = DateFormatter()
        formatter.locale = language.locale
        formatter.dateFormat = "HH:mm"
        return formatter.string(from: date)
    }
}
