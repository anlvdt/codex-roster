import SwiftUI

/// Shows each independent allowance as remaining quota; unknown is never full.
struct RosterQuotaMeter: View {
    let title: String
    let remaining: Int?
    let remainingLabel: String
    var inline: Bool = false

    private var tint: Color { PrismTheme.quotaTint(percent: remaining) }
    private var textTint: Color { PrismTheme.quotaTextTint(percent: remaining) }

    var body: some View {
        Group {
            if inline {
                HStack(spacing: 6) {
                    Text(title)
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .frame(width: title.count > 2 ? 28 : 20, alignment: .leading)
                    GeometryReader { geometry in
                        ZStack(alignment: .leading) {
                            Capsule().fill(PrismTheme.trackFill)
                            if let remaining {
                                Capsule().fill(tint)
                                    .frame(width: max(remaining > 0 ? 3 : 0, geometry.size.width * Double(min(100, max(0, remaining))) / 100))
                            }
                        }
                    }
                    .frame(height: 5)
                    .accessibilityHidden(true)
                    Text(remaining.map { "\($0)%" } ?? "—")
                        .font(.system(size: 11, weight: .semibold).monospacedDigit())
                        .foregroundStyle(textTint)
                        .frame(width: 34, alignment: .trailing)
                }
            } else {
                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 6) {
                        Text(title)
                            .foregroundStyle(.secondary)
                        Spacer(minLength: 0)
                        Text(remaining.map { "\($0)%" } ?? "—")
                            .foregroundStyle(textTint)
                            .monospacedDigit()
                    }
                    .font(.system(size: 12, weight: .semibold))
                    GeometryReader { geometry in
                        ZStack(alignment: .leading) {
                            Capsule().fill(PrismTheme.trackFill)
                            if let remaining {
                                Capsule().fill(tint)
                                    .frame(width: geometry.size.width * Double(min(100, max(0, remaining))) / 100)
                            }
                        }
                    }
                    .frame(height: 5)
                    .accessibilityHidden(true)
                }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title + " · " + remainingLabel)
        .accessibilityValue(remaining.map { "\($0)%" } ?? "—")
        .help(title + " · " + remainingLabel)
    }
}
