import Foundation
import Testing
@testable import CodexRoster

@Test func waitWhenNaturalFiveHourResetsWithinTwoHours() {
    let now = Date(timeIntervalSince1970: 1_700_000_000)
    let five = UsageWindow(
        remainingPercent: 0,
        resetAt: RustDate(value: now.addingTimeInterval(45 * 60))
    )
    let banked = BankedResetSummary(
        availableCount: 1,
        credits: [
            BankedResetCredit(
                id: "c1",
                resetType: "five_hour",
                status: "available",
                grantedAt: RustDate(value: now.addingTimeInterval(-86_400)),
                expiresAt: RustDate(value: now.addingTimeInterval(7 * 86_400)),
                title: nil,
                description: nil
            ),
        ]
    )
    let advice = RedeemResetAdvice.evaluate(
        fiveHour: five,
        weekly: UsageWindow(remainingPercent: 40, resetAt: RustDate(value: now.addingTimeInterval(86_400))),
        banked: banked,
        now: now
    )
    guard case .waitForNatural(let resetAt, let kind) = advice else {
        Issue.record("expected waitForNatural, got \(advice)")
        return
    }
    #expect(kind == .fiveHour)
    #expect(resetAt == five.resetAt.value)
}

@Test func redeemWhenNaturalResetIsFar() {
    let now = Date(timeIntervalSince1970: 1_700_000_000)
    let five = UsageWindow(
        remainingPercent: 0,
        resetAt: RustDate(value: now.addingTimeInterval(5 * 3600))
    )
    let banked = BankedResetSummary(availableCount: 2, credits: nil)
    let advice = RedeemResetAdvice.evaluate(
        fiveHour: five,
        weekly: nil,
        banked: banked,
        now: now
    )
    #expect(advice == .redeemNow)
}

@Test func redeemBeforeBankedExpiresSoonerThanNatural() {
    let now = Date(timeIntervalSince1970: 1_700_000_000)
    let five = UsageWindow(
        remainingPercent: 0,
        resetAt: RustDate(value: now.addingTimeInterval(3 * 3600))
    )
    let expiry = now.addingTimeInterval(90 * 60)
    let banked = BankedResetSummary(
        availableCount: 1,
        credits: [
            BankedResetCredit(
                id: "c1",
                resetType: "five_hour",
                status: "available",
                grantedAt: RustDate(value: now.addingTimeInterval(-3600)),
                expiresAt: RustDate(value: expiry),
                title: nil,
                description: nil
            ),
        ]
    )
    let advice = RedeemResetAdvice.evaluate(
        fiveHour: five,
        weekly: nil,
        banked: banked,
        now: now
    )
    guard case .redeemBeforeExpiry(let expiresAt, let natural) = advice else {
        Issue.record("expected redeemBeforeExpiry, got \(advice)")
        return
    }
    #expect(expiresAt == expiry)
    #expect(natural == five.resetAt.value)
}
