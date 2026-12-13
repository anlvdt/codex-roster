import SwiftUI

/// Time-elapsed pace marker inspired by CodexBar & cc-switch: shows where
/// remaining window time sits on the 0–100% remaining quota bar.
enum QuotaPaceMarker {
    static let fiveHourDuration: TimeInterval = 5 * 3600
    static let weeklyDuration: TimeInterval = 7 * 86_400
    static let monthlyDuration: TimeInterval = 30 * 86_400

    static func remainingTimeFraction(
        resetAt: Date?,
        windowDuration: TimeInterval,
        now: Date = .now
    ) -> CGFloat? {
        guard let resetAt, windowDuration > 0 else { return nil }
        let remaining = resetAt.timeIntervalSince(now)
        guard remaining > 0 else { return nil }
        let ratio = remaining / windowDuration
        guard ratio > 0.02, ratio < 0.98 else { return nil }
        return CGFloat(min(max(ratio, 0), 1))
    }
}

/// Components for precision tactile quota gauges, dual chambers, and reset clocks.
struct PrismDualChamberGauge: View {
    let fiveHour: UsageWindow?
    let weekly: UsageWindow?
    var showLabels: Bool = true
    var compact: Bool = false
    var primaryLabel: String? = nil
    var showsWeekly: Bool = true
    @EnvironmentObject private var language: LanguageStore

    private var fivePercent: Int? {
        fiveHour?.displayRemainingPercent
    }

    private var weekPercent: Int? {
        weekly?.displayRemainingPercent
    }

    private var resolvedPrimaryLabel: String {
        if let primaryLabel, !primaryLabel.isEmpty {
            return primaryLabel
        }
        if let resetAt = fiveHour?.resetAt.value,
           resetAt.timeIntervalSinceNow > 10 * 86_400 {
            return "1M"
        }
        return "5H"
    }

    private var primaryDuration: TimeInterval {
        resolvedPrimaryLabel.uppercased() == "1M"
            ? QuotaPaceMarker.monthlyDuration
            : QuotaPaceMarker.fiveHourDuration
    }

    var body: some View {
        VStack(alignment: .leading, spacing: compact ? 5 : 10) {
            // Chamber 1: Primary Rolling Allowance (Segmented + Pace Marker)
            VStack(alignment: .leading, spacing: compact ? 2.5 : 3) {
                HStack(spacing: 4) {
                    if compact {
                        Text(resolvedPrimaryLabel)
                            .font(PrismTheme.fontChip)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: true, vertical: false)
                            .frame(minWidth: 30, alignment: .leading)
                    } else {
                        Label {
                            Text(resolvedPrimaryLabel.uppercased() == "1M"
                                ? language.text("Cửa sổ tháng", "Monthly window")
                                : language.text("Cửa sổ 5 giờ", "5-hour window"))
                                .font(PrismTheme.fontBodyCompactMedium)
                                .foregroundStyle(.secondary)
                        } icon: {
                            Image(systemName: "clock.arrow.circlepath")
                                .font(PrismTheme.fontCaptionRegular)
                                .foregroundStyle(PrismTheme.quotaTint(percent: fivePercent))
                        }
                    }

                    Spacer(minLength: 4)

                    if showLabels, let fiveHour {
                        Text(fiveHour.resetDescription(in: language.language))
                            .font(PrismTheme.fontMicro)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .minimumScaleFactor(0.85)
                    }

                    if let fivePercent {
                        Text("\(fivePercent)%")
                            .font(compact ? PrismTheme.fontCaptionBold : PrismTheme.fontMetricSub)
                            .monospacedDigit()
                            .foregroundStyle(PrismTheme.quotaTextTint(percent: fivePercent))
                            .frame(minWidth: 36, alignment: .trailing)
                    } else {
                        Text("—")
                            .font(PrismTheme.fontChip)
                            .foregroundStyle(.secondary)
                    }
                }

                ZStack(alignment: .leading) {
                    PrismSegmentedBar(percent: fivePercent ?? 0, segments: 5, height: compact ? 5 : 7)
                    if let pace = QuotaPaceMarker.remainingTimeFraction(
                        resetAt: fiveHour?.resetAt.value,
                        windowDuration: primaryDuration
                    ) {
                        paceMarkerOverlay(fraction: pace, height: compact ? 7 : 9)
                    }
                }
            }

            if showsWeekly {
                // Chamber 2: Weekly Quota Horizon
                VStack(alignment: .leading, spacing: compact ? 2.5 : 3) {
                    HStack(spacing: 4) {
                        if compact {
                            Text(language.text("Tuần", "Wk"))
                                .font(PrismTheme.fontChip)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: true, vertical: false)
                                .frame(minWidth: 30, alignment: .leading)
                        } else {
                            Label {
                                Text(language.text("Hạn mức tuần", "Weekly quota"))
                                    .font(PrismTheme.fontBodyCompactMedium)
                                    .foregroundStyle(.secondary)
                            } icon: {
                                Image(systemName: "calendar")
                                    .font(PrismTheme.fontCaptionRegular)
                                    .foregroundStyle(PrismTheme.quotaTint(percent: weekPercent))
                            }
                        }

                        Spacer(minLength: 4)

                        if showLabels, let weekly {
                            Text(weekly.resetDescription(in: language.language))
                                .font(PrismTheme.fontMicro)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .minimumScaleFactor(0.85)
                        }

                        if let weekPercent {
                            Text("\(weekPercent)%")
                                .font(compact ? PrismTheme.fontCaptionBold : PrismTheme.fontMetricSub)
                                .monospacedDigit()
                                .foregroundStyle(PrismTheme.quotaTextTint(percent: weekPercent))
                                .frame(minWidth: 36, alignment: .trailing)
                        } else {
                            Text("—")
                                .font(PrismTheme.fontChip)
                                .foregroundStyle(.secondary)
                        }
                    }

                    GeometryReader { geo in
                        let barHeight: CGFloat = compact ? 5 : 6
                        ZStack(alignment: .leading) {
                            Capsule()
                                .fill(PrismTheme.trackFill)
                                .frame(height: barHeight)

                            let width = max(0, min(geo.size.width, geo.size.width * CGFloat(weekPercent ?? 0) / 100.0))
                            Capsule()
                                .fill(PrismTheme.quotaTint(percent: weekPercent))
                                .frame(width: width, height: barHeight)

                            if let pace = QuotaPaceMarker.remainingTimeFraction(
                                resetAt: weekly?.resetAt.value,
                                windowDuration: QuotaPaceMarker.weeklyDuration
                            ) {
                                Capsule()
                                    .fill(Color.primary.opacity(0.68))
                                    .frame(width: 2, height: barHeight + 4)
                                    .padding(1)
                                    .background(Capsule().fill(PrismTheme.popoverCardBackground))
                                    .offset(x: max(0, min(geo.size.width - 4, geo.size.width * pace - 2)))
                            }
                        }
                    }
                    .frame(height: compact ? 7 : 8)
                }
            }
        }
    }

    @ViewBuilder
    private func paceMarkerOverlay(fraction: CGFloat, height: CGFloat) -> some View {
        GeometryReader { geo in
            Capsule()
                .fill(Color.primary.opacity(0.68))
                .frame(width: 2, height: height + 1)
                .padding(1)
                .background(Capsule().fill(PrismTheme.popoverCardBackground))
                .offset(x: max(0, min(geo.size.width - 4, geo.size.width * fraction - 2)), y: -1.5)
        }
        .frame(height: height + 2)
        .allowsHitTesting(false)
    }
}

/// A tactile segmented progress bar representing discrete energy cells
struct PrismSegmentedBar: View {
    let percent: Int
    var segments: Int = 5
    var height: CGFloat = 6

    var body: some View {
        HStack(spacing: 3) {
            ForEach(0..<segments, id: \.self) { index in
                let segmentMin = index * (100 / segments)
                let fillRatio = max(0.0, min(1.0, Double(percent - segmentMin) / Double(100 / segments)))
                let tint = PrismTheme.quotaTint(percent: percent)

                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        RoundedRectangle(cornerRadius: height / 2, style: .continuous)
                            .fill(PrismTheme.trackSoft)

                        if fillRatio > 0 {
                            RoundedRectangle(cornerRadius: height / 2, style: .continuous)
                                .fill(tint)
                                .frame(width: geo.size.width * CGFloat(fillRatio))
                        }
                    }
                }
                .frame(height: height)
            }
        }
    }
}

/// Reset countdown badge with clock icon and monospaced digits
struct PrismResetClockChip: View {
    let window: UsageWindow?
    var kind: QuotaResetWindowKind = .fiveHour
    @EnvironmentObject private var language: LanguageStore

    var body: some View {
        if let window {
            let tint = PrismTheme.resetProximityTint(window: window, kind: kind)
            HStack(spacing: 4) {
                Image(systemName: "hourglass")
                    .font(PrismTheme.fontChipIcon)
                    .foregroundStyle(tint)
                Text(window.relativeReset(in: language.language))
                    .font(PrismTheme.fontCaption)
                    .foregroundStyle(tint)
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(
                Capsule()
                    .fill(PrismTheme.popoverSurfaceSoft)
                    .overlay(Capsule().strokeBorder(PrismTheme.trackFill, lineWidth: 0.5))
            )
        }
    }
}

struct PrismBankedResetCountBadge: View {
    enum Style {
        case filament
        case identity
        case card
    }

    let count: Int
    var style: Style = .filament
    var helpText: String = ""

    var body: some View {
        Group {
            switch style {
            case .filament:
                HStack(spacing: 3) {
                    Image(systemName: "arrow.counterclockwise")
                        .font(PrismTheme.fontCaptionBold)
                        .foregroundStyle(PrismTheme.warning.opacity(0.9))
                    Text("\(count)")
                        .font(PrismTheme.fontMetricDense)
                        .monospacedDigit()
                        .foregroundStyle(PrismTheme.warning)
                    Text("BR")
                        .font(PrismTheme.fontMicroChip)
                        .foregroundStyle(PrismTheme.warning.opacity(0.78))
                }
                .padding(.horizontal, 5)
                .padding(.vertical, 2)
                .background(Capsule().fill(PrismTheme.chipFill(PrismTheme.warning, opacity: 0.16)))
                .overlay(Capsule().strokeBorder(PrismTheme.chipStroke(PrismTheme.warning, opacity: 0.28), lineWidth: 0.5))

            case .identity:
                HStack(spacing: 2.5) {
                    Image(systemName: "arrow.counterclockwise.circle.fill")
                        .font(PrismTheme.fontChipIcon)
                    Text(AppLanguage.text("+\(count) dự phòng", "+\(count) banked"))
                        .font(PrismTheme.fontChip)
                }
                .padding(.horizontal, 5)
                .padding(.vertical, 2)
                .background(Capsule().fill(PrismTheme.chipFill(PrismTheme.warning)))
                .foregroundStyle(PrismTheme.warning)

            case .card:
                HStack(spacing: 2) {
                    Image(systemName: "arrow.counterclockwise.circle.fill")
                        .font(PrismTheme.fontMicro)
                    Text("+\(count)")
                        .font(PrismTheme.fontChip)
                }
                .padding(.horizontal, 4)
                .padding(.vertical, 1)
                .background(Capsule().fill(PrismTheme.chipFill(PrismTheme.warning)))
                .foregroundStyle(PrismTheme.warning)
            }
        }
        .fixedSize()
        .accessibilityElement(children: .combine)
        .accessibilityLabel(helpText.isEmpty ? "\(count) banked resets" : helpText)
        .help(helpText)
    }
}
