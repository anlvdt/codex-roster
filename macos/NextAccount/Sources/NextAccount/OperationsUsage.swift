import SwiftUI

/// One row of figures. Used for anything that is a handful of numbers.
struct OperationsFigureRow: View {
    let figures: [(title: String, value: String)]

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            ForEach(figures, id: \.title) { figure in
                VStack(alignment: .leading, spacing: 2) {
                    Text(figure.title).foregroundStyle(.secondary)
                    Text(figure.value).font(.system(size: 15, weight: .medium)).monospacedDigit()
                }
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityElement(children: .combine)
            }
        }
    }
}

// MARK: - Token use

struct TokenUsageSections: View {
    @EnvironmentObject private var store: AccountStore
    @EnvironmentObject private var language: LanguageStore

    private func count(_ tokens: UInt64) -> String { compactTokenCount(tokens, in: language.language) }
    private func dollars(_ value: Double) -> String { String(format: "$%.2f", value) }

    var body: some View {
        if let summary = store.tokenUsage {
            totals(summary)
            breakdown(summary)
            if !summary.byModel.isEmpty {
                Section(language.text("Theo model, từ trước đến nay", "By model, all time")) { TokenUsageRanking(entries: summary.byModel) }
            }
            if !summary.byProject.isEmpty {
                Section {
                    TokenUsageRanking(entries: summary.byProject)
                } header: {
                    Text(language.text("Theo dự án, từ trước đến nay", "By project, all time"))
                } footer: {
                    OperationsFootnote(language.text(
                        "Ước lượng từ transcript cục bộ — không phải số official rate-limit.",
                        "Estimated from local transcripts — not official rate-limit figures."
                    ))
                }
            }
        } else {
            Section(language.text("Token trên máy này", "Tokens on this Mac")) {
                LabeledContent {
                    if store.isLoadingTokenUsage {
                        ProgressView().controlSize(.small)
                    } else {
                        Button(language.text("Tải thống kê", "Load statistics")) { store.refreshTokenUsage() }
                    }
                } label: {
                    Text(store.isLoadingTokenUsage
                        ? language.text("Đang cập nhật thống kê…", "Updating statistics…")
                        : language.text("Chưa có thống kê token.", "Token statistics are not available yet."))
                }
            }
        }
    }

    private func totals(_ summary: TokenUsageSummary) -> some View {
        Section {
            OperationsFigureRow(figures: [
                (language.text("Hôm nay", "Today"), count(summary.today)),
                (language.text("7 ngày", "7 days"), count(summary.last7Days)),
                (language.text("30 ngày", "30 days"), count(summary.last30Days)),
                (language.text("12 tháng", "12 months"), count(summary.last365Days)),
            ])
            if !summary.daily.isEmpty { TokenUsageChart(days: summary.daily) }
            LabeledContent {
                Button(language.text("Cập nhật token", "Refresh tokens")) {
                    store.refreshTokenUsage()
                    store.refreshQuotaHistory()
                }
                .disabled(store.isLoadingTokenUsage)
            } label: {
                Text(language.text("Giá trị theo giá API", "Value at API prices"))
                Text(cost(summary))
            }
        } header: {
            Text(language.text("Token trên máy này", "Tokens on this Mac"))
        } footer: {
            OperationsFootnote(language.text(
                "Bao gồm token context và cache; không dùng để tính chi phí.",
                "Includes context and cached tokens; it is not a billing total."
            ))
        }
    }

    private func cost(_ summary: TokenUsageSummary) -> String {
        let parts = [
            (language.text("Hôm nay", "Today"), summary.todayCostUsd),
            (language.text("7 ngày", "7 days"), summary.last7DaysCostUsd),
            (language.text("30 ngày", "30 days"), summary.last30DaysCostUsd),
        ].compactMap { title, value in value.flatMap { $0 > 0 ? "\(title) \(dollars($0))" : nil } }
        return parts.isEmpty ? language.text("Chưa ước tính được", "No estimate yet") : parts.joined(separator: ", ")
    }

    /// These figures, and the two lists below, cover every session log on this Mac.
    private func breakdown(_ summary: TokenUsageSummary) -> some View {
        Section(language.text("Phân bổ token, từ trước đến nay", "Token breakdown, all time")) {
            OperationsFigureRow(figures: [
                ("Input", count(summary.inputTokens)),
                ("Output", count(summary.outputTokens)),
                ("Cache", count(summary.cachedInputTokens)),
                (language.text("Suy luận", "Reasoning"), count(summary.reasoningOutputTokens)),
            ])
            LabeledContent(language.text("Input lấy từ cache", "Input served from cache"), value: "\(summary.cacheHitPercent)%")
            LabeledContent(language.text("Token ghi vào cache", "Tokens written to cache"), value: count(summary.cacheWriteInputTokens))
            if let sub = summary.subagentSessions, sub > 0, let main = summary.mainSessions {
                LabeledContent(
                    language.text("Phiên", "Sessions"),
                    value: language.text("\(main) chính, \(sub) subagent", "\(main) main, \(sub) subagent")
                )
            }
            if let vibe = store.status?.vibeUsage {
                LabeledContent {
                    Text(count(vibe.totalTokens))
                } label: {
                    Text(language.text("VibeCafe, 7 ngày", "VibeCafe, 7 days"))
                    Text(vibeDetail(vibe))
                }
            }
        }
    }

    private func vibeDetail(_ vibe: VibeUsageSummary) -> String {
        let hours = String(format: "%.1f", Double(vibe.activeSeconds) / 3600)
        return language.text(
            "Khoảng \(dollars(vibe.estimatedCostUsd)), \(vibe.sessions) phiên, \(hours) giờ",
            "About \(dollars(vibe.estimatedCostUsd)), \(vibe.sessions) sessions, \(hours)h"
        )
    }
}

private struct TokenUsageRanking: View {
    @EnvironmentObject private var language: LanguageStore
    let entries: [TokenUsageBreakdown]

    var body: some View {
        let ranked = Array(entries.sorted { $0.tokens > $1.tokens }.prefix(6))
        let maximum = max(ranked.first?.tokens ?? 1, 1)
        ForEach(ranked) { entry in
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 8) {
                    Text(entry.label).lineLimit(1).truncationMode(.middle)
                    Spacer(minLength: 8)
                    if let cost = entry.estimatedCostUsd, cost > 0 {
                        Text(String(format: "$%.2f", cost)).foregroundStyle(.secondary)
                    }
                    Text(compactTokenCount(entry.tokens, in: language.language))
                        .frame(minWidth: 74, alignment: .trailing)
                }
                .monospacedDigit()
                GeometryReader { geo in
                    Capsule()
                        .fill(TimelinePalette.quotaQuiet)
                        .frame(width: max(3, geo.size.width * CGFloat(Double(entry.tokens) / Double(maximum))))
                }
                .frame(height: 3)
                .accessibilityHidden(true)
            }
            .accessibilityElement(children: .combine)
        }
    }
}

private struct TokenUsageChart: View {
    @EnvironmentObject private var language: LanguageStore
    let days: [TokenUsageDay]

    private static let plotHeight: CGFloat = 72

    var body: some View {
        let maximum = max(days.map(\.tokens).max() ?? 0, 1)
        HStack(alignment: .bottom, spacing: 8) {
            ForEach(days) { day in
                let isToday = day.id == days.last?.id
                let label = compactTokenCount(day.tokens, in: language.language)
                VStack(spacing: 4) {
                    Text(label)
                        .font(RosterSecondaryChrome.footnote)
                        .monospacedDigit()
                        .foregroundStyle(isToday ? Color.primary : Color.secondary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                    UnevenRoundedRectangle(topLeadingRadius: 3, topTrailingRadius: 3)
                        .fill(isToday ? TimelinePalette.quota : TimelinePalette.quotaQuiet)
                        .frame(width: 26, height: max(1, Self.plotHeight * CGFloat(Double(day.tokens) / Double(maximum))))
                    Text(isToday ? language.text("Nay", "Today") : String(day.date.suffix(2)))
                        .font(RosterSecondaryChrome.footnote)
                        .foregroundStyle(isToday ? Color.primary : Color.secondary)
                }
                .frame(maxWidth: .infinity)
                .help(day.date)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(language.text("\(day.date): \(label) token", "\(day.date): \(label) tokens"))
            }
        }
        .frame(height: Self.plotHeight + 40, alignment: .bottom)
    }
}

func compactTokenCount(_ tokens: UInt64, in language: AppLanguage) -> String {
    let value = Double(tokens)
    let (scaledValue, unit): (Double, String)
    if value >= 1_000_000_000 {
        scaledValue = value / 1_000_000_000
        unit = language == .vietnamese ? "tỷ" : "B"
    } else if value >= 1_000_000 {
        scaledValue = value / 1_000_000
        unit = language == .vietnamese ? "triệu" : "M"
    } else if value >= 1_000 {
        scaledValue = value / 1_000
        unit = language == .vietnamese ? "nghìn" : "K"
    } else {
        return "\(tokens)"
    }

    let scaled = scaledValue.formatted(
        .number.precision(.fractionLength(0...1)).locale(language.locale)
    )
    return "\(scaled) \(unit)"
}

/// Section footers in a grouped form are trailing-aligned unless told otherwise.
struct OperationsFootnote: View {
    let text: String
    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text)
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.leading)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}
