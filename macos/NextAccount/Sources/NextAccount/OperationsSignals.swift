import SwiftUI

// MARK: - OpenAI service

struct OpenAIStatusSection: View {
    @EnvironmentObject private var store: AccountStore
    @EnvironmentObject private var language: LanguageStore

    private let sourceURL = URL(string: "https://status.openai.com/")!

    var body: some View {
        Section {
            LabeledContent {
                Button(store.openAIStatus == nil ? language.text("Tải lại", "Retry") : language.text("Cập nhật", "Refresh")) {
                    store.refreshOpenAIStatus()
                }
                .disabled(store.isLoadingOpenAIStatus)
            } label: {
                if let status = store.openAIStatus {
                    Label {
                        Text(localizedOpenAIStatus(status.description, language: language.language))
                    } icon: {
                        Image(systemName: status.isOperational ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                            .foregroundStyle(status.isOperational ? Color(nsColor: .systemGreen) : Color(nsColor: .systemOrange))
                    }
                } else if store.isLoadingOpenAIStatus {
                    Text(language.text("Đang kiểm tra dịch vụ…", "Checking service status…"))
                } else {
                    Text(language.text("Chưa nhận được trạng thái dịch vụ.", "Service status is unavailable."))
                }
            }
            // Working parts need no row of their own; the line above already says so.
            ForEach((store.openAIStatus?.codexComponents ?? []).filter { !$0.isOperational }) { component in
                LabeledContent(component.name, value: language.text("Đang có sự cố", "Having problems"))
            }
        } header: {
            HStack {
                Text(language.text("Dịch vụ OpenAI", "OpenAI service"))
                Spacer()
                Link("status.openai.com", destination: sourceURL)
            }
        }
    }
}

private func localizedOpenAIStatus(_ description: String, language: AppLanguage) -> String {
    guard language == .vietnamese else {
        return description
    }
    switch description {
    case "All Systems Operational":
        return "Mọi hệ thống đang hoạt động"
    case "Degraded Performance":
        return "Hiệu năng bị giảm"
    case "Partial System Outage":
        return "Gián đoạn một phần"
    case "Major Service Outage":
        return "Gián đoạn nghiêm trọng"
    case "Minor Service Outage":
        return "Gián đoạn nhỏ"
    case "Under Maintenance":
        return "Đang bảo trì"
    default:
        return description
    }
}

// MARK: - Reset outlook

struct ResetOutlookSection: View {
    @EnvironmentObject private var store: AccountStore
    @EnvironmentObject private var language: LanguageStore
    @State private var showingSignalDetails = false

    private let sourceURL = URL(string: "https://codex-resets.com/")!

    var body: some View {
        Section {
            if let outlook = store.resetOutlook {
                rows(outlook)
            } else {
                LabeledContent {
                    Button(language.text("Tải lại", "Retry")) { store.refreshResetOutlook() }
                        .disabled(store.isLoadingResetOutlook)
                } label: {
                    Text(store.isLoadingResetOutlook
                        ? language.text("Đang tải tín hiệu reset…", "Loading reset outlook…")
                        : language.text("Chưa có tín hiệu reset.", "Reset outlook is unavailable."))
                }
            }
        } header: {
            HStack {
                Text(language.text("Reset do OpenAI công bố", "Resets announced by OpenAI"))
                Spacer()
                Link("codex-resets.com", destination: trustedResetSourceURL(store.resetOutlook?.sourceUrl) ?? sourceURL)
            }
        } footer: {
            // The source asks to be credited wherever its data is shown (CREDITS.md).
            OperationsFootnote(language.text(
                "Dữ liệu từ Codex Resets (codex-resets.com). Quota tài khoản là xác nhận cuối cùng.",
                "Data from Codex Resets (codex-resets.com). Account quota is the final confirmation."
            ))
        }
    }

    private func headlineHasDate(_ outlook: ResetOutlook) -> Bool {
        guard outlook.signalKind?.hasPrefix("scheduled") == true,
              let date = ResetOutlookPresentation.parseDate(outlook.nextResetAt) else { return false }
        return date > Date()
    }

    @ViewBuilder
    private func rows(_ outlook: ResetOutlook) -> some View {
        LabeledContent {
            Button(language.text("Chi tiết", "Details")) { showingSignalDetails.toggle() }
                .popover(isPresented: $showingSignalDetails, arrowEdge: .bottom) {
                    signalDetails(outlook, isConfirmedReset: outlook.lastResetIsConfirmed == true)
                }
            Button(language.text("Cập nhật", "Refresh")) { store.refreshResetOutlook() }
                .disabled(store.isLoadingResetOutlook)
        } label: {
            Text(ResetOutlookPresentation.headline(outlook, language: language.language))
        }
        // The headline already carries the date while a scheduled reset is ahead.
        if let next = outlook.nextResetAt, !headlineHasDate(outlook) {
            LabeledContent(
                language.text("Reset dự kiến", "Expected reset"),
                value: formattedVietnamResetDate(next, language: language.language)
            )
        }
        LabeledContent(
            language.text("Reset gần nhất", "Latest reset"),
            value: formattedResetDate(outlook.lastResetAt, language: language.language)
        )
        if !outlook.windowLabel.isEmpty {
            LabeledContent(
                language.text("Giờ thường reset", "Usual reset hours"),
                value: formatResetWindow(outlook, language: language.language)
            )
        }
    }

    @ViewBuilder
    private func signalDetails(_ outlook: ResetOutlook, isConfirmedReset: Bool) -> some View {
        VStack(alignment: .leading, spacing: 11) {
            VStack(alignment: .leading, spacing: 2) {
                Text(isConfirmedReset
                    ? language.text("Lần reset gần nhất", "Last reset")
                    : language.text("Tín hiệu gần nhất", "Latest signal"))
                    .font(RosterSecondaryChrome.caption)
                    .foregroundStyle(.secondary)
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(formattedResetDate(outlook.lastResetAt, language: language.language))
                        .font(RosterSecondaryChrome.section)
                    TimelineView(.periodic(from: .now, by: 60)) { context in
                        Text(formattedRelativeResetDate(
                            outlook.lastResetAt,
                            relativeTo: context.date,
                            language: language.language
                        ))
                        .font(RosterSecondaryChrome.caption)
                        .foregroundStyle(.secondary)
                    }
                }
            }

            if let summary = outlook.signalSummary, !summary.isEmpty {
                VStack(alignment: .leading, spacing: 2) {
                    Text(language.text("Tóm tắt tín hiệu", "Signal summary"))
                        .font(RosterSecondaryChrome.caption)
                        .foregroundStyle(.secondary)
                    Text(localizedSignalSummary(summary))
                        .font(RosterSecondaryChrome.caption)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                }
            }

            if let timeline = store.resetTimeline, !timeline.isEmpty {
                VStack(alignment: .leading, spacing: 2) {
                    Text(language.text("Lịch sử reset", "Reset history"))
                        .font(RosterSecondaryChrome.caption)
                        .foregroundStyle(.secondary)
                    ForEach(timeline.prefix(3)) { event in
                        HStack(alignment: .top, spacing: 6) {
                            Text(event.date)
                                .font(RosterSecondaryChrome.micro.monospacedDigit())
                                .foregroundStyle(.secondary)
                            Text(event.summary)
                                .font(RosterSecondaryChrome.micro)
                                .lineLimit(3)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
            }

            if let juice = store.resetJuice, !juice.efforts.isEmpty {
                VStack(alignment: .leading, spacing: 3) {
                    Text(language.text("Mức effort còn lại", "Remaining effort levels"))
                        .font(RosterSecondaryChrome.caption)
                        .foregroundStyle(.secondary)
                    HStack(spacing: 12) {
                        ForEach(juice.efforts.prefix(4)) { effort in
                            HStack(spacing: 4) {
                                Text(effort.effort.capitalized)
                                    .font(RosterSecondaryChrome.micro)
                                    .foregroundStyle(.secondary)
                                Text("\(effort.current)")
                                    .font(RosterSecondaryChrome.micro.monospacedDigit().weight(.medium))
                                    .foregroundStyle(effort.delta > 0 ? .green : effort.delta < 0 ? .red : .secondary)
                            }
                        }
                    }
                }
            }
        }
        .padding(14)
        .frame(width: 340, alignment: .leading)
    }

    /// The upstream feed answers "did a reset happen" with a bare token, which
    /// used to reach the card as an unlabelled "Yes".
    private func localizedSignalSummary(_ summary: String) -> String {
        switch summary.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "yes", "true":
            return language.text("Nguồn báo đã có reset.", "The source reports a reset.")
        case "no", "false":
            return language.text("Nguồn báo chưa có reset.", "The source reports no reset yet.")
        default:
            return summary
        }
    }
}

private func formattedResetDate(_ value: String, language: AppLanguage) -> String {
    let formatter = ISO8601DateFormatter()
    formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    guard let date = formatter.date(from: value) ?? ISO8601DateFormatter().date(from: value) else { return value }
    return date.formatted(
        .dateTime
            .day()
            .month(.abbreviated)
            .hour()
            .minute()
            .locale(language.locale)
    )
}

private func formatResetWindow(_ outlook: ResetOutlook, language: AppLanguage) -> String {
    // API returns a UTC time window (e.g., 11 PM - 2 AM UTC). Vietnamese mode
    // keeps the historical Asia/Ho_Chi_Minh conversion; English follows the
    // user's own timezone so the hours are locally meaningful.
    guard let startHour = outlook.windowStartHour, let endHour = outlook.windowEndHour else {
        return outlook.windowLabel
    }
    let timeZone = language == .vietnamese
        ? (TimeZone(identifier: "Asia/Ho_Chi_Minh") ?? .current)
        : .current
    let offsetMinutes = timeZone.secondsFromGMT() / 60
    return "\(formatClockTime(startHour * 60 + offsetMinutes, language: language)) - \(formatClockTime(endHour * 60 + offsetMinutes, language: language))"
}

private func formatClockTime(_ totalMinutes: Int, language: AppLanguage) -> String {
    let minutes = ((totalMinutes % 1_440) + 1_440) % 1_440
    let hour = minutes / 60
    let minute = minutes % 60
    if language == .vietnamese {
        return String(format: "%d:%02d", hour, minute)
    }
    let hour12 = hour % 12 == 0 ? 12 : hour % 12
    return String(format: "%d:%02d %@", hour12, minute, hour < 12 ? "AM" : "PM")
}

private func formattedRelativeResetDate(
    _ value: String,
    relativeTo referenceDate: Date,
    language: AppLanguage
) -> String {
    let isoFormatter = ISO8601DateFormatter()
    isoFormatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    guard let date = isoFormatter.date(from: value) ?? ISO8601DateFormatter().date(from: value) else {
        return value
    }
    let relativeFormatter = RelativeDateTimeFormatter()
    relativeFormatter.locale = language.locale
    relativeFormatter.unitsStyle = .full
    return relativeFormatter.localizedString(for: date, relativeTo: referenceDate)
}

private func formattedVietnamResetDate(_ value: String, language: AppLanguage) -> String {
    let isoFormatter = ISO8601DateFormatter()
    isoFormatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    guard let date = isoFormatter.date(from: value) ?? ISO8601DateFormatter().date(from: value) else {
        return value
    }

    // Same convention as formatResetWindow: Vietnamese reads Asia/Ho_Chi_Minh,
    // English reads the user's own timezone.
    let displayTimeZone = language == .vietnamese
        ? (TimeZone(identifier: "Asia/Ho_Chi_Minh") ?? .current)
        : .current
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = displayTimeZone
    let components = calendar.dateComponents([.hour, .weekday], from: date)

    let posixLocale = Locale(identifier: "en_US_POSIX")
    let timeFormatter = DateFormatter()
    timeFormatter.locale = posixLocale
    timeFormatter.timeZone = displayTimeZone
    let dateFormatter = DateFormatter()
    dateFormatter.locale = posixLocale
    dateFormatter.timeZone = displayTimeZone
    let symbolFormatter = DateFormatter()
    symbolFormatter.locale = language.locale
    symbolFormatter.timeZone = displayTimeZone

    if language == .vietnamese {
        timeFormatter.dateFormat = "HH:mm"
        dateFormatter.dateFormat = "dd/MM"
        let hour = components.hour ?? 0
        let period = switch hour {
        case 0..<12: "sáng"
        case 12..<18: "chiều"
        default: "tối"
        }
        let weekday = symbolFormatter.weekdaySymbols[(components.weekday ?? 1) - 1]
        let weekdayPrefix = weekday.prefix(1).lowercased()
        let formattedWeekday = weekdayPrefix + weekday.dropFirst()
        return "khoảng \(timeFormatter.string(from: date)) \(period) \(formattedWeekday) \(dateFormatter.string(from: date)) giờ Việt Nam"
    }

    timeFormatter.dateFormat = "h:mm a"
    dateFormatter.dateFormat = "MM/dd"
    let weekday = symbolFormatter.weekdaySymbols[(components.weekday ?? 1) - 1]
    return "around \(timeFormatter.string(from: date)) \(weekday), \(dateFormatter.string(from: date))"
}
