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
}

/// Columns shared by the axis, the active lane and every row.
struct TimelineColumns<Name: View, Lane: View, Week: View>: View {
    @ViewBuilder let name: Name
    @ViewBuilder let lane: Lane
    @ViewBuilder let week: Week

    var body: some View {
        HStack(spacing: 12) {
            name.frame(width: 142, alignment: .leading)
            lane.frame(maxWidth: .infinity, alignment: .leading)
            week.frame(width: 42, alignment: .trailing)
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
    let tint: Color
    let language: AppLanguage

    var body: some View {
        switch lane {
        case .message(let message):
            Text(TimelineCopy.message(message, language))
                .font(.system(size: 12))
                .foregroundStyle(TimelinePalette.secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.85)
                .frame(height: rowHeight)
        case .segments(let segments):
            Canvas { context, size in
                let top = (size.height - height) / 2
                let bottom = top + height
                context.fill(
                    Path(CGRect(x: 0, y: bottom - 1, width: size.width, height: 1)),
                    with: .color(TimelinePalette.line)
                )
                var area = Path()
                for segment in segments {
                    area.move(to: CGPoint(x: size.width * segment.start, y: bottom))
                    area.addLine(to: CGPoint(x: size.width * segment.start, y: bottom - height * segment.from))
                    area.addLine(to: CGPoint(x: size.width * segment.end, y: bottom - height * segment.to))
                    area.addLine(to: CGPoint(x: size.width * segment.end, y: bottom))
                    area.closeSubpath()
                }
                context.fill(area, with: .color(tint))
                if let handover {
                    let x = (size.width * QuotaTimeline.position(of: handover, now: now)).rounded()
                    context.fill(
                        Path(CGRect(x: min(x, size.width - 1), y: 0, width: 1, height: size.height)),
                        with: .color(TimelinePalette.ink)
                    )
                }
            }
            .frame(height: rowHeight)
            .accessibilityHidden(true)
        }
    }
}

struct WeeklyRemainingLabel: View {
    let account: SavedAccount

    var body: some View {
        if let weekly = account.usage?.weekly {
            let percent = weekly.displayRemainingPercent
            Text("\(percent)%")
                .font(.system(size: 12, weight: percent < 20 ? .medium : .regular).monospacedDigit())
                .foregroundStyle(percent < 20 ? TimelinePalette.low : TimelinePalette.secondary)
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
