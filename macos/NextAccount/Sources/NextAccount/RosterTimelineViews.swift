import SwiftUI

/// Popover palette: one ink, one quota blue. Red only marks a weekly cap running out.
enum TimelinePalette {
    private static func color(_ light: UInt32, _ dark: UInt32) -> Color {
        func rgb(_ hex: UInt32) -> NSColor {
            NSColor(
                srgbRed: CGFloat(hex >> 16 & 0xFF) / 255, green: CGFloat(hex >> 8 & 0xFF) / 255,
                blue: CGFloat(hex & 0xFF) / 255, alpha: 1
            )
        }
        return PrismTheme.adaptiveColor(light: rgb(light), dark: rgb(dark))
    }

    static let background = color(0xECEEF3, 0x232837)
    static let ink = color(0x1B2233, 0xEEF0F6)
    static let secondary = color(0x566078, 0xA5AEC4)
    static let line = color(0xD0D5E0, 0x3B4257)
    static let hover = color(0xDFE3EC, 0x31384B)
    /// Active account and primary action.
    static let quota = color(0x3450C8, 0x8FA3FF)
    /// Every other account, so the active lane stays the loudest thing on screen.
    static let quotaQuiet = color(0x7388D8, 0x6678C6)
    static let onQuota = color(0xFFFFFF, 0x161B29)
    static let low = color(0xBF3527, 0xFF8F80)

    // Semantic quota health palette (adaptive for Light & Dark mode).
    static let quotaHealthy = color(0x178E5C, 0x34D399)
    static let quotaHealthyQuiet = color(0x4AB383, 0x2EA67A)
    static let quotaMedium = color(0xD17E08, 0xFBBF24)
    static let quotaMediumQuiet = color(0xE0A243, 0xC99824)
    static let quotaCritical = color(0xCF3B2E, 0xF87171)
    static let quotaCriticalQuiet = color(0xDF6F63, 0xCC5C5C)
    static let quotaStale = color(0xB46662, 0xA96C6A)

    static let quotaHealthyText = color(0x0D6B44, 0x5EEAB5)
    static let quotaMediumText = color(0x9A5600, 0xFCD34D)
    static let quotaCriticalText = color(0xB5281C, 0xFCA5A5)
    static let quotaStaleText = color(0x9B352D, 0xF5A49B)

    // Track & overlay tokens for intuitive lane reading.
    static let trackFill = color(0xDFE3EC, 0x2F364A)
    static let trackStroke = color(0xC6CDD9, 0x454E68)
    static let gridLine = color(0xC4CBD9, 0x3D455C)
    static let pillBackdrop = color(0xFFFFFF, 0x1A1F2C)

    // Plan tier badge colors.
    static let planPro = color(0x6D3FC7, 0xB794F6)
    static let planPlus = color(0x2B56C9, 0x8AA8FF)
    static let planTeam = color(0x0B7B7E, 0x4FD1C5)
    static let planBusiness = color(0x0369A1, 0x5BC8F7)
    static let planEdu = color(0x167D52, 0x5CD6A0)
    static let planFree = color(0x5E677D, 0x9AA3B8)

    static func quotaFill(remainingPercent: Int, isProminent: Bool, isStale: Bool) -> Color {
        if isStale { return quotaStale }
        if remainingPercent >= 50 { return isProminent ? quotaHealthy : quotaHealthyQuiet }
        if remainingPercent >= 20 { return isProminent ? quotaMedium : quotaMediumQuiet }
        return isProminent ? quotaCritical : quotaCriticalQuiet
    }

    static func quotaText(remainingPercent: Int, isStale: Bool) -> Color {
        if isStale { return quotaStaleText }
        if remainingPercent >= 50 { return quotaHealthyText }
        if remainingPercent >= 20 { return quotaMediumText }
        return quotaCriticalText
    }

    static func planTint(for band: AccountPlanBand) -> Color {
        switch band {
        case .pro: planPro
        case .plus: planPlus
        case .team: planTeam
        case .business, .enterprise: planBusiness
        case .edu: planEdu
        case .free, .other: planFree
        }
    }
}

enum TimelineCopy {
    static func clock(_ date: Date, _ language: AppLanguage) -> String {
        ResetClockFormat.compact(date, asClock: true, language: language)
    }

    static func tick(_ date: Date, _ language: AppLanguage) -> String {
        if language == .vietnamese {
            return String(format: "%02d:00", Calendar.current.component(.hour, from: date))
        }
        return date.formatted(
            Date.FormatStyle(date: .omitted, time: .omitted)
                .hour(.defaultDigits(amPM: .abbreviated)).locale(language.locale)
        )
    }

    static func message(_ message: QuotaTimeline.Message, _ language: AppLanguage) -> String {
        func text(_ vi: String, _ en: String) -> String { language == .vietnamese ? vi : en }
        switch message {
        case .needsLogin: return text("Cần đăng nhập lại", "Sign in again")
        case .needsRecovery: return text("Cần phục hồi dữ liệu", "Needs recovery")
        case .quotaError: return text("Chưa đọc được quota", "Couldn't read quota")
        case .noData: return text("Chưa có dữ liệu quota", "No quota data yet")
        case .onCredits: return text("Đang dùng tín dụng", "Running on credits")
        case .resetPassed: return text("Đã qua giờ reset, hãy làm mới", "Reset time passed, refresh")
        case .weekOut(let date):
            return text("Hết quota tuần, có lại \(clock(date, language))", "Week used up, back \(clock(date, language))")
        case .out(let date):
            return text("Hết quota, có lại \(clock(date, language))", "Used up, back \(clock(date, language))")
        }
    }

    /// "Còn 64%, reset 12:55"
    static func quotaState(_ account: SavedAccount, lane: QuotaTimeline.Lane, now: Date, _ language: AppLanguage) -> String {
        if case .message(let value) = lane { return message(value, language) }
        if let back = QuotaTimeline.recoveryDate(of: account, now: now) {
            return language == .vietnamese ? "Có lại \(clock(back, language))" : "Back \(clock(back, language))"
        }
        guard let window = account.primaryQuotaWindow else { return message(.noData, language) }
        let left = language == .vietnamese
            ? "Còn \(window.displayRemainingPercent)%" : "\(window.displayRemainingPercent)% left"
        guard window.remainingPercent < 100, window.resetAt.value > now else { return left }
        return "\(left), reset \(clock(window.resetAt.value, language))"
    }

    static func staleAge(minutes: Int, _ language: AppLanguage) -> String {
        if minutes < 1 {
            return language == .vietnamese ? "Vừa cập nhật" : "Updated just now"
        }
        if minutes < 60 {
            return language == .vietnamese ? "Cập nhật \(minutes) phút trước" : "Updated \(minutes)m ago"
        }
        if minutes < 48 * 60 {
            let hours = minutes / 60
            return language == .vietnamese ? "Cập nhật \(hours) giờ trước" : "Updated \(hours)h ago"
        }
        let days = minutes / (24 * 60)
        return language == .vietnamese ? "Cập nhật \(days) ngày trước" : "Updated \(days)d ago"
    }

    static func compactAge(minutes: Int, _ language: AppLanguage) -> String {
        if minutes < 60 {
            return language == .vietnamese ? "\(minutes)p" : "\(minutes)m"
        }
        if minutes < 48 * 60 {
            let hours = minutes / 60
            return language == .vietnamese ? "\(hours)g" : "\(hours)h"
        }
        let days = minutes / (24 * 60)
        return language == .vietnamese ? "\(days)ng" : "\(days)d"
    }
}

/// Columns shared by the axis, the active lane and every row.
struct TimelineColumns<Name: View, Lane: View, Week: View>: View {
    @ViewBuilder let name: Name
    @ViewBuilder let lane: Lane
    @ViewBuilder let week: Week

    var body: some View {
        HStack(spacing: 10) {
            name.frame(width: 164, alignment: .leading)
            lane.frame(maxWidth: .infinity, alignment: .leading)
            week.frame(width: 52, alignment: .trailing)
        }
    }
}

struct PlanTierBadgeView: View {
    let band: AccountPlanBand
    let planLabel: String?

    var body: some View {
        if let label = band.shortBadge(planLabel: planLabel) {
            let tint = TimelinePalette.planTint(for: band)
            Text(label)
                .font(.system(size: 8.5, weight: .bold, design: .rounded))
                .foregroundStyle(tint)
                .padding(.horizontal, 5)
                .padding(.vertical, 1.5)
                .background(
                    Capsule()
                        .fill(tint.opacity(band.isFree ? 0.12 : 0.16))
                )
                .overlay(
                    Capsule()
                        .strokeBorder(tint.opacity(0.28), lineWidth: 0.5)
                )
                .fixedSize()
        }
    }
}

struct TimelineAxis: View {
    let now: Date
    let language: AppLanguage

    var body: some View {
        GeometryReader { geometry in
            Text(language == .vietnamese ? "Bây giờ" : "Now")
                .fontWeight(.medium)
                .foregroundStyle(TimelinePalette.ink)
                .fixedSize()
                .frame(maxHeight: .infinity)
            ForEach(QuotaTimeline.hourTicks(now: now), id: \.self) { tick in
                Text(TimelineCopy.tick(tick, language))
                    .fixedSize()
                    .position(
                        x: geometry.size.width * QuotaTimeline.position(of: tick, now: now),
                        y: geometry.size.height / 2
                    )
            }
        }
        .font(.system(size: 11).monospacedDigit())
        .foregroundStyle(TimelinePalette.secondary)
        .frame(height: 16)
        .accessibilityHidden(true)
    }
}

/// Carries the handover line across gaps between lanes (section titles).
struct HandoverLine: View {
    let handover: Date?
    let now: Date

    var body: some View {
        if let handover {
            TimelineColumns {
                Color.clear
            } lane: {
                GeometryReader { geometry in
                    let x = (geometry.size.width * QuotaTimeline.position(of: handover, now: now)).rounded()
                    Rectangle()
                        .fill(TimelinePalette.ink)
                        .frame(width: 1)
                        .offset(x: min(x, geometry.size.width - 1))
                }
            } week: {
                Color.clear
            }
            .padding(.horizontal, 16)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }
}

struct QuotaLaneView: View {
    let lane: QuotaTimeline.Lane
    let now: Date
    let handover: Date?
    let height: CGFloat
    /// Full row height, so handover marks of stacked rows join into one line.
    let rowHeight: CGFloat
    let remainingPercent: Int?
    let isProminent: Bool
    var isStale: Bool = false
    var recoveryDate: Date? = nil
    let language: AppLanguage

    private func messageSymbol(_ message: QuotaTimeline.Message) -> (String, Color) {
        switch message {
        case .needsLogin, .needsRecovery, .quotaError:
            ("exclamationmark.triangle.fill", TimelinePalette.low)
        case .onCredits:
            ("sparkles", TimelinePalette.quotaMediumText)
        case .resetPassed, .weekOut, .out:
            ("clock", TimelinePalette.secondary)
        case .noData:
            ("questionmark.circle", TimelinePalette.secondary)
        }
    }

    var body: some View {
        switch lane {
        case .message(let message):
            let (symbol, tint) = messageSymbol(message)
            HStack(spacing: 5) {
                Image(systemName: symbol)
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(tint)
                Text(TimelineCopy.message(message, language))
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(tint == TimelinePalette.low ? tint : TimelinePalette.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 8)
            .frame(height: max(20, height))
            .background(
                RoundedRectangle(cornerRadius: isProminent ? 6 : 4, style: .continuous)
                    .fill(tint == TimelinePalette.low ? TimelinePalette.low.opacity(0.09) : TimelinePalette.trackFill.opacity(0.65))
            )
            .overlay(
                RoundedRectangle(cornerRadius: isProminent ? 6 : 4, style: .continuous)
                    .strokeBorder(tint == TimelinePalette.low ? TimelinePalette.low.opacity(0.28) : TimelinePalette.trackStroke.opacity(0.55), lineWidth: 0.5)
            )
            .frame(height: rowHeight)
        case .segments(let segments):
            let corner: CGFloat = isProminent ? 6 : 4
            let effectivePercent = remainingPercent ?? 0
            let fillTint = TimelinePalette.quotaFill(
                remainingPercent: effectivePercent, isProminent: isProminent, isStale: isStale
            )
            let isDepletedNow = effectivePercent <= 1
                && recoveryDate.map { $0 > now && $0 < now.addingTimeInterval(QuotaTimeline.horizon) } == true
            ZStack(alignment: .leading) {
                Canvas { context, size in
                    let top = (size.height - height) / 2
                    let bottom = top + height
                    let trackRect = CGRect(x: 0, y: top, width: size.width, height: height)
                    let trackPath = Path(roundedRect: trackRect, cornerRadius: corner)
                    context.fill(trackPath, with: .color(TimelinePalette.trackFill))

                    context.drawLayer { layer in
                        layer.clip(to: trackPath)
                        for tick in QuotaTimeline.hourTicks(now: now) {
                            let tx = (size.width * QuotaTimeline.position(of: tick, now: now)).rounded()
                            layer.fill(
                                Path(CGRect(x: tx, y: top, width: 0.75, height: height)),
                                with: .color(TimelinePalette.gridLine.opacity(0.55))
                            )
                        }

                        var area = Path()
                        var topEdge = Path()
                        var jumpXs: [CGFloat] = []
                        for (idx, segment) in segments.enumerated() {
                            let x0 = size.width * segment.start
                            let x1 = size.width * segment.end
                            let y0 = bottom - height * segment.from
                            let y1 = bottom - height * segment.to
                            area.move(to: CGPoint(x: x0, y: bottom))
                            area.addLine(to: CGPoint(x: x0, y: y0))
                            area.addLine(to: CGPoint(x: x1, y: y1))
                            area.addLine(to: CGPoint(x: x1, y: bottom))
                            area.closeSubpath()

                            topEdge.move(to: CGPoint(x: x0, y: y0))
                            topEdge.addLine(to: CGPoint(x: x1, y: y1))

                            if idx > 0 || segment.start > 0.01 {
                                jumpXs.append(x0)
                            }
                        }

                        let gradient = Gradient(colors: [
                            fillTint.opacity(isProminent ? 0.96 : 0.88),
                            fillTint.opacity(isProminent ? 0.72 : 0.62),
                        ])
                        layer.fill(
                            area,
                            with: .linearGradient(
                                gradient,
                                startPoint: CGPoint(x: 0, y: top),
                                endPoint: CGPoint(x: 0, y: bottom)
                            )
                        )
                        layer.stroke(topEdge, with: .color(fillTint), lineWidth: 1.5)

                        for jx in jumpXs {
                            layer.fill(
                                Path(CGRect(x: jx.rounded(), y: top, width: 1, height: height)),
                                with: .color(TimelinePalette.pillBackdrop.opacity(0.85))
                            )
                        }
                    }

                    context.stroke(
                        trackPath,
                        with: .color(isStale ? TimelinePalette.low.opacity(0.60) : TimelinePalette.trackStroke.opacity(0.85)),
                        lineWidth: isStale ? 0.9 : 0.6
                    )

                    if let handover {
                        let x = (size.width * QuotaTimeline.position(of: handover, now: now)).rounded()
                        context.fill(
                            Path(CGRect(x: min(x, size.width - 1), y: 0, width: 1, height: size.height)),
                            with: .color(TimelinePalette.ink)
                        )
                    }
                }
                .accessibilityHidden(true)

                if isDepletedNow, let recovery = recoveryDate {
                    Text("↺ \(TimelineCopy.clock(recovery, language))")
                        .font(.system(size: isProminent ? 10.5 : 9.5, weight: .semibold).monospacedDigit())
                        .foregroundStyle(TimelinePalette.ink)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1.5)
                        .background(Capsule().fill(TimelinePalette.pillBackdrop.opacity(0.88)))
                        .padding(.leading, 5)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                } else if let remainingPercent {
                    HStack(spacing: 3) {
                        if isStale {
                            Circle()
                                .fill(TimelinePalette.low)
                                .frame(width: 4.5, height: 4.5)
                        }
                        Text("\(remainingPercent)%")
                            .font(.system(size: isProminent ? 11.5 : 10, weight: .semibold).monospacedDigit())
                            .foregroundStyle(TimelinePalette.quotaText(remainingPercent: remainingPercent, isStale: isStale))
                    }
                    .padding(.horizontal, isProminent ? 6 : 5)
                    .padding(.vertical, isProminent ? 2 : 1)
                    .background(Capsule().fill(TimelinePalette.pillBackdrop.opacity(0.90)))
                    .overlay(Capsule().strokeBorder(TimelinePalette.trackStroke.opacity(0.55), lineWidth: 0.4))
                    .padding(.leading, isProminent ? 6 : 4)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                }
            }
            .frame(height: rowHeight)
        }
    }
}

struct WeeklyRemainingLabel: View {
    let account: SavedAccount
    var isStale: Bool = false

    var body: some View {
        if let weekly = account.usage?.weekly {
            let percent = weekly.displayRemainingPercent
            let clamped = max(0, min(100, percent))
            let barWidth: CGFloat = 48
            VStack(alignment: .trailing, spacing: 2.5) {
                Text("\(percent)%")
                    .font(.system(size: 11.5, weight: percent < 20 ? .semibold : .medium).monospacedDigit())
                    .foregroundStyle(TimelinePalette.quotaText(remainingPercent: percent, isStale: isStale))
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(TimelinePalette.trackFill)
                        .frame(width: barWidth, height: 4)
                    if clamped > 0 {
                        Capsule()
                            .fill(TimelinePalette.quotaFill(remainingPercent: percent, isProminent: true, isStale: isStale))
                            .frame(width: max(3, barWidth * CGFloat(clamped) / 100), height: 4)
                    }
                }
            }
            .frame(width: 52, alignment: .trailing)
        } else if account.planBand.isFree {
            Text("1M")
                .font(.system(size: 10.5, weight: .medium).monospacedDigit())
                .foregroundStyle(TimelinePalette.secondary.opacity(0.65))
                .frame(width: 52, alignment: .trailing)
        } else {
            // Keeps the column: an empty view would let the lane run into it.
            Color.clear.frame(height: 1)
        }
    }
}

struct TimelineIconButton: View {
    let systemName: String
    let help: String
    var isOn = false
    var busy = false
    let action: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button {
            PrismTheme.triggerHaptic()
            action()
        } label: {
            Group {
                if busy {
                    ProgressView().controlSize(.mini)
                } else {
                    Image(systemName: systemName).font(.system(size: 13, weight: .medium))
                }
            }
            .foregroundStyle(isOn ? TimelinePalette.quota : TimelinePalette.secondary)
            .frame(width: 26, height: 26)
            .background(RoundedRectangle(cornerRadius: 6).fill(isHovered ? TimelinePalette.hover : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(TactilePillButtonStyle())
        .onHover { isHovered = $0 }
        .help(help)
        .accessibilityLabel(help)
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}
