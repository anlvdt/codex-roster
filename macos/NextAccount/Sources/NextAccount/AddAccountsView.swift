import AppKit
import SwiftUI

struct AddAccountsView: View {
    enum AddTab: String, CaseIterable, Identifiable {
        case emailPassword
        case browserSSO
        case bulk

        var id: String { rawValue }
    }

    @EnvironmentObject private var store: AccountStore
    @EnvironmentObject private var language: LanguageStore
    var onClose: () -> Void

    @State private var activeTab: AddTab = .emailPassword
    @StateObject private var runner = BulkAccountEnrollmentRunner()

    // Bulk state (kept in memory only; cleared on close)
    @State private var rawInputText = ""
    @State private var parseResult = BulkParseResult(entries: [], unmatchedPhoneLinks: [], unparsedLines: [])
    @State private var autoOpenPhoneCdk = true
    @State private var revealedPasswordIDs: Set<UUID> = []
    @State private var portsBusy = CodexLoginPort.isBusy

    // Single-account & Browser/Google/Business SSO state
    @State private var selectedMode: AddAccountMode = .enrollOnly
    @State private var selectedBrowserMode: LoginBrowserMode = ChromePrivateLoginSession.chromeExecutablePath() != nil ? .isolatedChrome : .systemDefaultBrowser
    @State private var didStartSingleLogin = false
    @State private var loginEmail = ""
    @State private var loginPassword = ""
    @State private var loginTwoFactor = ""
    @State private var loginPhoneCdk = ""
    @State private var showOptionalSecurity = false

    private var chromeAvailable: Bool {
        ChromePrivateLoginSession.chromeExecutablePath() != nil
    }

    private var singleCredentials: OpenAILoginCredentials {
        OpenAILoginCredentials(
            email: loginEmail,
            password: loginPassword,
            twoFactor: loginTwoFactor,
            phoneCdkURL: loginPhoneCdk
        )
    }

    private var isChoosingSingleMode: Bool {
        !didStartSingleLogin && store.newAccountLoginState == .idle
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                Label(language.text("Thêm tài khoản", "Add accounts"), systemImage: "person.badge.plus")
                    .font(RosterSecondaryChrome.title)
                    .foregroundStyle(.tint)
                Spacer()
                Picker("", selection: $activeTab) {
                    Text(language.text("Email & MK", "Email & PW")).tag(AddTab.emailPassword)
                    Text(language.text("Google / Business", "Google / SSO")).tag(AddTab.browserSSO)
                    Text(language.text("Thêm nhiều", "Bulk paste")).tag(AddTab.bulk)
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .frame(width: 390)
                .disabled(runner.isRunning || store.isPendingLogin)
            }

            Divider()

            switch activeTab {
            case .emailPassword:
                singleContent(isBrowserSSO: false)
            case .browserSSO:
                singleContent(isBrowserSSO: true)
            case .bulk:
                bulkContent
            }
        }
        .padding(RosterSecondaryChrome.contentPadding)
        .frame(width: 680, height: 690, alignment: .topLeading)
        .onReceive(Timer.publish(every: 2, on: .main, in: .common).autoconnect()) { _ in
            portsBusy = CodexLoginPort.isBusy
        }
        .onChange(of: store.accounts.map(\.email)) { _, _ in
            if !runner.isRunning && !rawInputText.isEmpty {
                reparse()
            }
        }
        .onDisappear {
            wipeSensitiveState()
        }
    }

    // MARK: - Bulk Smart-Paste Tab
    @ViewBuilder
    private var bulkContent: some View {
        Text(language.text(
            "Dán văn bản chứa danh sách tài khoản (hỗ trợ tiêu đề Tài khoản 1..N, link Phone CDK, email|password|2fa.live). Dữ liệu chỉ giữ trong bộ nhớ khi đăng nhập và không lưu vào roster.",
            "Paste text containing one or more accounts (supports Account 1..N sections, Phone CDK links, and email|password|2fa.live lines). Credentials remain in memory only."
        ))
        .font(RosterSecondaryChrome.callout)
        .foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)

        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(language.text("Văn bản đầu vào", "Input text"))
                    .font(RosterSecondaryChrome.section)
                Spacer()
                Button {
                    if let text = NSPasteboard.general.string(forType: .string) {
                        rawInputText = text
                        reparse()
                    }
                } label: {
                    Label(language.text("Dán từ Clipboard", "Paste from Clipboard"), systemImage: "doc.on.clipboard")
                }
                .controlSize(.small)
                .disabled(runner.isRunning)

                Button(language.text("Xóa", "Clear")) {
                    rawInputText = ""
                    reparse()
                }
                .controlSize(.small)
                .disabled(runner.isRunning || rawInputText.isEmpty)
            }

            ZStack(alignment: .topLeading) {
                TextEditor(text: $rawInputText)
                    .font(.system(size: 12, design: .monospaced))
                    .frame(height: 132)
                    .padding(4)
                    .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
                    .overlay(
                        RoundedRectangle(cornerRadius: 8)
                            .strokeBorder(Color.primary.opacity(0.14), lineWidth: 1)
                    )
                    .disabled(runner.isRunning)
                    .onChange(of: rawInputText) { _, _ in
                        reparse()
                    }

                if rawInputText.isEmpty {
                    Text(language.text(
                        "Ví dụ:\n━━━ Tài khoản 1 ━━━\n🔗 Link:\nhttps://phone.cdkfast.com/cdk/XXXXXXXX\n\n🔑 Tài khoản của bạn:\n1. user@icloud.com|password|BASE32SECRET",
                        "Example:\n━━━ Account 1 ━━━\n🔗 Link:\nhttps://phone.cdkfast.com/cdk/XXXXXXXX\n\n1. user@icloud.com|password|BASE32SECRET"
                    ))
                    .font(.system(size: 11.5, design: .monospaced))
                    .foregroundStyle(.tertiary)
                    .padding(10)
                    .allowsHitTesting(false)
                }
            }
        }

        if !runner.rows.isEmpty || !parseResult.unmatchedPhoneLinks.isEmpty {
            parseSummaryBanner
        }

        portStatusBanner

        Toggle(
            language.text(
                "Tự mở tab Phone CDK trong Chrome nếu OpenAI yêu cầu xác minh SMS/điện thoại",
                "Auto-open Phone CDK tab in Chrome when OpenAI asks for SMS/phone verification"
            ),
            isOn: $autoOpenPhoneCdk
        )
        .font(RosterSecondaryChrome.callout)
        .disabled(runner.isRunning)

        if runner.rows.isEmpty {
            VStack(alignment: .center, spacing: 8) {
                Image(systemName: "text.viewfinder")
                    .font(.system(size: 26))
                    .foregroundStyle(.secondary)
                Text(language.text(
                    "Chưa nhận diện được tài khoản nào",
                    "No accounts detected yet"
                ))
                .font(RosterSecondaryChrome.section)
                Text(language.text(
                    "Hãy dán thông tin tài khoản vào ô phía trên để tự tách Email, Mật khẩu, mã 2FA và Phone CDK.",
                    "Paste account details above to extract Email, Password, 2FA secret, and Phone CDK links."
                ))
                .font(RosterSecondaryChrome.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(RosterSecondaryChrome.cardFill, in: RoundedRectangle(cornerRadius: 10))
        } else {
            ScrollView {
                VStack(spacing: 8) {
                    ForEach(runner.rows) { row in
                        bulkRowCard(row)
                    }
                }
                .padding(.vertical, 2)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }

        bulkActionBar
    }

    private var parseSummaryBanner: some View {
        let total = runner.rows.count
        let with2FA = runner.rows.filter { $0.draft.credentials.hasTwoFactor }.count
        let withCDK = runner.rows.filter { $0.draft.credentials.hasPhoneCdk }.count
        let dupes = runner.rows.filter { $0.draft.alreadyInRoster || $0.draft.duplicateInBatch }.count

        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Image(systemName: "wand.and.stars")
                    .foregroundStyle(PrismTheme.accent)
                Text(language.text(
                    "Đã nhận diện \(total) tài khoản · \(with2FA) có 2FA · \(withCDK) có Phone CDK" + (dupes > 0 ? " · \(dupes) trùng/đã có" : ""),
                    "Detected \(total) accounts · \(with2FA) with 2FA · \(withCDK) with Phone CDK" + (dupes > 0 ? " · \(dupes) duplicate/existing" : "")
                ))
                .font(RosterSecondaryChrome.callout.weight(.semibold))
                Spacer()
            }

            if !parseResult.unmatchedPhoneLinks.isEmpty {
                Text(language.text(
                    "Có \(parseResult.unmatchedPhoneLinks.count) link Phone CDK chưa ghép được với tài khoản nào.",
                    "\(parseResult.unmatchedPhoneLinks.count) Phone CDK link(s) could not be paired with an account."
                ))
                .font(RosterSecondaryChrome.caption)
                .foregroundStyle(PrismTheme.statusWarn)
            }
        }
        .padding(10)
        .background(PrismTheme.accent.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
    }

    private var portStatusBanner: some View {
        HStack(spacing: 8) {
            Image(systemName: portsBusy ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                .foregroundStyle(portsBusy ? PrismTheme.statusWarn : PrismTheme.statusOK)
            Text(portsBusy
                ? language.text(
                    "Cổng OAuth 1455/1457 đang bận (ChatGPT Desktop đang giữ). Hãy thoát Desktop trước khi thêm hàng loạt.",
                    "OAuth ports 1455/1457 are busy (held by ChatGPT Desktop). Quit Desktop before running bulk add."
                )
                : language.text(
                    "Cổng OAuth 1455/1457 sẵn sàng — chế độ Chỉ thêm sẽ không chạm vào phiên live hiện tại.",
                    "OAuth ports 1455/1457 are free — bulk add leaves your live session untouched."
                ))
            .font(RosterSecondaryChrome.caption)
            .foregroundStyle(portsBusy ? PrismTheme.statusWarn : .secondary)
            Spacer()
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(
            (portsBusy ? PrismTheme.statusWarn : PrismTheme.statusOK).opacity(0.08),
            in: RoundedRectangle(cornerRadius: 8)
        )
    }

    @ViewBuilder
    private func bulkRowCard(_ row: BulkEnrollRow) -> some View {
        let draft = row.draft
        let isBlocked = draft.alreadyInRoster || draft.duplicateInBatch || !draft.isValid
        let isPasswordVisible = revealedPasswordIDs.contains(row.id)

        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Button {
                    runner.toggleSelection(for: row.id)
                } label: {
                    Image(systemName: draft.selected && !isBlocked ? "checkmark.square.fill" : "square")
                        .foregroundStyle(isBlocked ? Color.secondary.opacity(0.4) : (draft.selected ? PrismTheme.accent : .secondary))
                        .font(.system(size: 15))
                }
                .buttonStyle(.plain)
                .disabled(runner.isRunning || isBlocked)

                if let index = draft.index {
                    Text("#\(index)")
                        .font(PrismTheme.fontMonoBold)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 2)
                        .background(PrismTheme.popoverSurfaceMuted, in: RoundedRectangle(cornerRadius: 4))
                }

                Text(draft.email)
                    .font(RosterSecondaryChrome.section)
                    .lineLimit(1)
                    .truncationMode(.middle)

                if draft.alreadyInRoster {
                    badgePill(language.text("Đã có trong roster", "Already in roster"), tint: PrismTheme.statusWarn)
                } else if draft.duplicateInBatch {
                    badgePill(language.text("Trùng trong danh sách", "Duplicate"), tint: PrismTheme.statusWarn)
                }

                Spacer()

                rowStatusView(row)
            }

            HStack(spacing: 12) {
                // Masked/revealed password
                HStack(spacing: 4) {
                    Text(language.text("MK:", "PW:"))
                        .font(RosterSecondaryChrome.caption)
                        .foregroundStyle(.secondary)
                    Text(isPasswordVisible ? draft.password : String(repeating: "•", count: min(12, max(6, draft.password.count))))
                        .font(PrismTheme.fontMono)
                        .lineLimit(1)
                    Button {
                        if isPasswordVisible {
                            revealedPasswordIDs.remove(row.id)
                        } else {
                            revealedPasswordIDs.insert(row.id)
                        }
                    } label: {
                        Image(systemName: isPasswordVisible ? "eye.slash" : "eye")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .pointingHandCursor()
                }

                // Live 2FA TOTP code
                if draft.credentials.hasTwoFactor {
                    TimelineView(.periodic(from: .now, by: 1)) { context in
                        if let totp = TwoFactorLive.code(from: draft.twoFactor, at: context.date) {
                            HStack(spacing: 4) {
                                Text("2FA:")
                                    .font(RosterSecondaryChrome.caption)
                                    .foregroundStyle(.secondary)
                                Text(totp.value)
                                    .font(PrismTheme.fontMonoBold)
                                    .foregroundStyle(PrismTheme.accent)
                                Text("(\(totp.remaining)s)")
                                    .font(RosterSecondaryChrome.micro.monospacedDigit())
                                    .foregroundStyle(.secondary)
                                Button {
                                    NSPasteboard.general.clearContents()
                                    NSPasteboard.general.setString(totp.value, forType: .string)
                                } label: {
                                    Image(systemName: "doc.on.doc")
                                        .font(.system(size: 10.5))
                                        .foregroundStyle(.secondary)
                                }
                                .buttonStyle(.plain)
                                .pointingHandCursor()
                                .help(language.text("Sao chép mã 2FA", "Copy 2FA code"))
                            }
                        }
                    }
                }

                Spacer(minLength: 4)

                // Phone CDK link badge & quick actions
                if let url = draft.credentials.validatedPhoneCdkURL {
                    HStack(spacing: 5) {
                        Image(systemName: "phone.badge.checkmark")
                            .font(.system(size: 10.5))
                            .foregroundStyle(PrismTheme.emerald)
                        Text("CDK: \(draft.phoneCdkCode ?? "Link")")
                            .font(PrismTheme.fontMono)
                            .foregroundStyle(PrismTheme.emerald)
                        Button {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(url.absoluteString, forType: .string)
                        } label: {
                            Image(systemName: "doc.on.doc")
                                .font(.system(size: 10.5))
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                        .pointingHandCursor()
                        .help(language.text("Sao chép link Phone CDK", "Copy Phone CDK link"))

                        Button {
                            if runner.currentRowID == row.id {
                                store.openActivePhoneCdkTab()
                            } else {
                                NSWorkspace.shared.open(url)
                            }
                        } label: {
                            Image(systemName: "arrow.up.right.square")
                                .font(.system(size: 11))
                                .foregroundStyle(PrismTheme.accent)
                        }
                        .buttonStyle(.plain)
                        .pointingHandCursor()
                        .help(language.text("Mở link Phone CDK", "Open Phone CDK link"))
                    }
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(PrismTheme.emerald.opacity(0.10), in: Capsule())
                }
            }
        }
        .padding(10)
        .background(
            RosterSecondaryChrome.cardFill,
            in: RoundedRectangle(cornerRadius: 10, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(rowBorderColor(row), lineWidth: 0.9)
        )
    }

    @ViewBuilder
    private func rowStatusView(_ row: BulkEnrollRow) -> some View {
        switch row.state {
        case .pending:
            Text(language.text("Chờ thêm", "Pending"))
                .font(RosterSecondaryChrome.caption)
                .foregroundStyle(.secondary)
        case .inProgress(let phase):
            HStack(spacing: 5) {
                ProgressView().controlSize(.mini)
                Text(phase)
                    .font(RosterSecondaryChrome.caption)
                    .foregroundStyle(PrismTheme.accent)
                    .lineLimit(1)
            }
        case .added:
            Label(language.text("Đã thêm", "Added"), systemImage: "checkmark.circle.fill")
                .font(RosterSecondaryChrome.caption.weight(.semibold))
                .foregroundStyle(PrismTheme.statusOK)
        case .skipped(let reason):
            Text(reason)
                .font(RosterSecondaryChrome.caption)
                .foregroundStyle(PrismTheme.statusWarn)
                .lineLimit(1)
        case .failed(let message):
            Label(message, systemImage: "exclamationmark.triangle.fill")
                .font(RosterSecondaryChrome.caption)
                .foregroundStyle(PrismTheme.statusError)
                .lineLimit(2)
                .help(message)
        }
    }

    private func rowBorderColor(_ row: BulkEnrollRow) -> Color {
        switch row.state {
        case .inProgress: return PrismTheme.accent.opacity(0.55)
        case .added: return PrismTheme.statusOK.opacity(0.50)
        case .failed: return PrismTheme.statusError.opacity(0.50)
        case .skipped: return PrismTheme.statusWarn.opacity(0.45)
        case .pending: return Color.primary.opacity(0.10)
        }
    }

    private func badgePill(_ text: String, tint: Color) -> some View {
        Text(text)
            .font(RosterSecondaryChrome.micro.weight(.semibold))
            .foregroundStyle(tint)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(tint.opacity(0.14), in: Capsule())
    }

    @ViewBuilder
    private var bulkActionBar: some View {
        HStack {
            if runner.isRunning {
                let doneCount = runner.rows.filter { $0.state.isTerminal }.count
                Text(language.text(
                    "Đang chạy (\(doneCount)/\(runner.selectedCount))…",
                    "Running (\(doneCount)/\(runner.selectedCount))…"
                ))
                .font(RosterSecondaryChrome.callout)
                .foregroundStyle(.secondary)
                Spacer()
                Button(language.text("Bỏ qua tài khoản này", "Skip current")) {
                    runner.skipCurrent()
                }
                Button(language.text("Dừng", "Stop"), role: .destructive) {
                    runner.cancelRemaining()
                }
            } else {
                if runner.hasFinishedRun {
                    Text(language.text(
                        "Hoàn tất: đã thêm \(runner.addedCount) tài khoản.",
                        "Finished: added \(runner.addedCount) account(s)."
                    ))
                    .font(RosterSecondaryChrome.callout.weight(.medium))
                    .foregroundStyle(runner.addedCount > 0 ? PrismTheme.statusOK : .secondary)
                }
                Spacer()
                if runner.failedCount > 0 {
                    Button(language.text("Thử lại lỗi (\(runner.failedCount))", "Retry failed (\(runner.failedCount))")) {
                        runner.start(store: store, autoOpenPhoneCdk: autoOpenPhoneCdk, onlyFailed: true)
                    }
                    .disabled(portsBusy || store.isBusyForActions)
                }
                Button(language.text("Đóng", "Close")) {
                    wipeSensitiveState()
                    onClose()
                }
                Button(language.text(
                    "Thêm \(runner.selectedCount) tài khoản",
                    "Add \(runner.selectedCount) account(s)"
                )) {
                    runner.start(store: store, autoOpenPhoneCdk: autoOpenPhoneCdk)
                }
                .buttonStyle(.borderedProminent)
                .disabled(runner.selectedCount == 0 || portsBusy || store.isBusyForActions)
            }
        }
    }

    // MARK: - Single Account & Google/Business Browser Tabs
    @ViewBuilder
    private func singleContent(isBrowserSSO: Bool) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if isChoosingSingleMode {
                    if isBrowserSSO {
                        browserSSOModeChooser
                    } else {
                        emailPasswordChooser
                    }
                } else {
                    singleProgressBody
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .onAppear {
            if store.isPendingLogin || store.newAccountLoginState != .idle {
                didStartSingleLogin = true
                selectedMode = store.pendingAddAccountMode ?? .addAndSwitch
                if case .ready = store.newAccountLoginState {
                    Task {
                        try? await Task.sleep(for: .milliseconds(150))
                        store.saveDetectedNewAccount()
                    }
                }
            }
        }
        .onChange(of: store.newAccountLoginState) { _, state in
            if case .ready = state {
                Task {
                    try? await Task.sleep(for: .milliseconds(150))
                    store.saveDetectedNewAccount()
                }
            } else if case .saved = state {
                Task {
                    try? await Task.sleep(for: .milliseconds(1_200))
                    wipeSensitiveState()
                    onClose()
                }
            }
        }
    }

    @ViewBuilder
    private var modeSelectionControl: some View {
        Picker(selection: $selectedMode) {
            Text(language.text("Chỉ thêm · không đổi phiên", "Add only · don’t switch"))
                .tag(AddAccountMode.enrollOnly)
            Text(language.text("Thêm & chuyển", "Add & switch"))
                .tag(AddAccountMode.addAndSwitch)
        } label: {
            EmptyView()
        }
        .pickerStyle(.segmented)

        VStack(alignment: .leading, spacing: 5) {
            Text(selectedMode == .enrollOnly
                ? language.text("Chỉ ghi vào roster", "Roster snapshot only")
                : language.text("Đăng nhập thành phiên đang dùng", "Become the live session"))
                .font(RosterSecondaryChrome.section)
            Text(selectedMode == .enrollOnly
                ? language.text(
                    "Đăng nhập vào CODEX_HOME tạm rồi import vào roster. Phiên ~/.codex và Desktop không bị đụng tới.",
                    "Signs in via a temporary CODEX_HOME and imports into the roster. Live ~/.codex and Desktop stay untouched."
                )
                : language.text(
                    "Sao lưu phiên hiện tại, đăng nhập vào ~/.codex (có thể đóng Desktop nếu cổng bận), rồi giữ credential mới làm phiên live.",
                    "Backs up the current session, signs into ~/.codex (may quit Desktop if ports are busy), and makes it live."
                ))
                .font(RosterSecondaryChrome.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(PrismTheme.popoverCardBackground)
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(PrismTheme.popoverHairline, lineWidth: 0.7)
                )
        )

        if selectedMode == .enrollOnly, portsBusy {
            Label(language.text(
                "Cổng 1455/1457 đang bận — Chỉ thêm sẽ báo lỗi trừ khi bạn thoát Desktop trước (hoặc chọn Thêm & chuyển).",
                "Ports 1455/1457 are busy — Add only will fail unless you quit Desktop first (or choose Add & switch)."
            ), systemImage: "exclamationmark.triangle.fill")
            .font(RosterSecondaryChrome.footnote)
            .foregroundStyle(.orange)
        }
    }

    @ViewBuilder
    private var emailPasswordChooser: some View {
        Text(language.text(
            "Đăng nhập nhanh bằng Email & mật khẩu thông thường. Hỗ trợ chọn workspace Business/Team trên Chrome, hoặc dán email|mật_khẩu|2fa|phone_cdk vào ô Email.",
            "Sign in with a standard email & password. Supports picking Business/Team workspaces in Chrome, or pasting email|password|2fa|phone_cdk into Email."
        ))
        .foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)

        VStack(alignment: .leading, spacing: 10) {
            Text(language.text("Thông tin đăng nhập", "Credentials"))
                .font(RosterSecondaryChrome.section)

            TextField(language.text("Email / username (hoặc dán email|pass)", "Email / username (or paste email|pass)"), text: $loginEmail)
                .textContentType(.username)
                .disableAutocorrection(true)
                .onChange(of: loginEmail) { _, newValue in
                    if let parsed = BulkAccountParser.parseSingleLineShortcut(newValue) {
                        loginEmail = parsed.email
                        loginPassword = parsed.password
                        if !parsed.twoFactor.isEmpty {
                            loginTwoFactor = parsed.twoFactor
                            showOptionalSecurity = true
                        }
                        if !parsed.phoneCdkURL.isEmpty {
                            loginPhoneCdk = parsed.phoneCdkURL
                            showOptionalSecurity = true
                        }
                    }
                }

            SecureField(language.text("Mật khẩu", "Password"), text: $loginPassword)
                .textContentType(.password)

            DisclosureGroup(
                isExpanded: $showOptionalSecurity,
                content: {
                    VStack(alignment: .leading, spacing: 8) {
                        TextField(
                            language.text("Secret 2fa.live / Base32 (tùy chọn)", "2fa.live / Base32 secret (optional)"),
                            text: $loginTwoFactor
                        )
                        .textContentType(NSTextContentType(rawValue: "com.codexroster.totp-secret"))
                        .disableAutocorrection(true)

                        TextField(
                            language.text("Link Phone CDK (tùy chọn, vd https://phone.cdkfast.com/cdk/...)", "Phone CDK URL (optional)"),
                            text: $loginPhoneCdk
                        )
                        .disableAutocorrection(true)

                        TimelineView(.periodic(from: .now, by: 1)) { context in
                            if let totp = TwoFactorLive.code(from: loginTwoFactor, at: context.date) {
                                HStack(spacing: 10) {
                                    Text(totp.value)
                                        .font(.system(size: 18, weight: .semibold, design: .monospaced))
                                        .foregroundStyle(.tint)
                                    Text(language.text("còn \(totp.remaining)s", "\(totp.remaining)s left"))
                                        .font(RosterSecondaryChrome.footnote)
                                        .foregroundStyle(.secondary)
                                    Button(language.text("Sao chép mã", "Copy code")) {
                                        NSPasteboard.general.clearContents()
                                        NSPasteboard.general.setString(totp.value, forType: .string)
                                    }
                                    .buttonStyle(.borderless)
                                    Spacer()
                                }
                            }
                        }
                    }
                    .padding(.top, 6)
                },
                label: {
                    Text(language.text("Tùy chọn 2FA & Phone CDK (bỏ qua nếu dùng tài khoản thường)", "Optional 2FA & Phone CDK (leave collapsed for normal accounts)"))
                        .font(RosterSecondaryChrome.callout)
                        .foregroundStyle(.secondary)
                }
            )
        }
        .padding(12)
        .background(RosterSecondaryChrome.cardFill, in: RoundedRectangle(cornerRadius: RosterSecondaryChrome.cardRadius))

        modeSelectionControl

        if let twoFactorError = singleCredentials.twoFactorParseError {
            Label(twoFactorError, systemImage: "exclamationmark.triangle.fill")
                .font(RosterSecondaryChrome.footnote)
                .foregroundStyle(.orange)
        }
        if let cdkError = singleCredentials.phoneCdkParseError {
            Label(cdkError, systemImage: "exclamationmark.triangle.fill")
                .font(RosterSecondaryChrome.footnote)
                .foregroundStyle(.orange)
        }
        if !chromeAvailable {
            Label(language.text(
                "Không tìm thấy Google Chrome để tự điền. Hãy dùng tab Google / Business ở chế độ Trình duyệt mặc định.",
                "Google Chrome was not found for autofill. Use the Google / SSO tab with System default browser."
            ), systemImage: "exclamationmark.triangle.fill")
            .font(RosterSecondaryChrome.footnote)
            .foregroundStyle(.orange)
        }

        HStack {
            Spacer()
            Button(language.text("Đóng", "Close")) {
                wipeSensitiveState()
                onClose()
            }
            Button(selectedMode == .enrollOnly
                ? language.text("Thêm (giữ phiên)", "Add (keep session)")
                : language.text("Thêm & chuyển", "Add & switch")) {
                didStartSingleLogin = true
                store.startNewAccountLogin(
                    mode: selectedMode,
                    credentials: singleCredentials,
                    browserMode: .isolatedChrome
                )
            }
            .buttonStyle(.borderedProminent)
            .disabled(store.isBusyForActions || !singleCredentials.isReadyToStart || !chromeAvailable)
            .keyboardShortcut(.defaultAction)
        }
    }

    @ViewBuilder
    private var browserSSOModeChooser: some View {
        Text(language.text(
            "Đăng nhập trực tiếp trên trình duyệt không cần mật khẩu — phù hợp tài khoản Google, Apple/Microsoft/SSO và các workspace Business / Team / Enterprise.",
            "Sign in directly in your browser without a password — ideal for Google, Apple/Microsoft/SSO, and Business / Team / Enterprise workspaces."
        ))
        .foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)

        VStack(alignment: .leading, spacing: 10) {
            Text(language.text("Trình duyệt đăng nhập", "Sign-in browser"))
                .font(RosterSecondaryChrome.section)

            Picker(selection: $selectedBrowserMode) {
                Text(language.text("Chrome riêng tư sạch (khuyên dùng)", "Clean Chrome Incognito (recommended)"))
                    .tag(LoginBrowserMode.isolatedChrome)
                Text(language.text("Trình duyệt mặc định (dùng Google sẵn)", "Default browser (existing Google/SSO)"))
                    .tag(LoginBrowserMode.systemDefaultBrowser)
            } label: {
                EmptyView()
            }
            .pickerStyle(.radioGroup)

            Text(selectedBrowserMode == .isolatedChrome
                ? language.text(
                    "Mở cửa sổ Chrome Ẩn danh cô lập cookie và KHÔNG gắn debugger nên Google cho phép đăng nhập bình thường. Bạn có thể chọn workspace Business hoặc Personal ngay trên trang OpenAI.",
                    "Opens a cookie-isolated Chrome Incognito window with NO debugger attached so Google sign-in works cleanly. You can pick any Business or Personal workspace on OpenAI."
                )
                : language.text(
                    "Mở OAuth bằng trình duyệt mặc định macOS — hữu ích nếu bạn đã đăng nhập sẵn Google hoặc SSO công ty. Vẫn hỗ trợ Thêm vào cùng lúc cả workspace Personal và Business trên cùng email.",
                    "Opens OAuth in your macOS default browser — great if you're already signed into Google or corporate SSO. Supports adding both Personal and Business workspaces under one email."
                ))
            .font(RosterSecondaryChrome.callout)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
        }
        .padding(12)
        .background(RosterSecondaryChrome.cardFill, in: RoundedRectangle(cornerRadius: RosterSecondaryChrome.cardRadius))

        GroupBox {
            VStack(alignment: .leading, spacing: 5) {
                Label(
                    language.text("Hỗ trợ nhóm Business / Team & nhiều workspace", "Business / Team & multi-workspace support"),
                    systemImage: "building.2"
                )
                .font(RosterSecondaryChrome.section)
                Text(language.text(
                    "Nếu tài khoản của bạn thuộc cả Personal và Business (hoặc nhiều workspace Business), chọn đúng workspace bạn muốn thêm trong trình duyệt. Mỗi workspace được lưu thành một dòng riêng biệt trong roster.",
                    "If your account belongs to both Personal and Business workspaces, select the workspace you want during browser sign-in. Each workspace is saved as its own distinct row in the roster."
                ))
                .font(RosterSecondaryChrome.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(4)
        }

        modeSelectionControl

        if selectedBrowserMode == .isolatedChrome, !chromeAvailable {
            Label(language.text(
                "Không tìm thấy Google Chrome — hãy chuyển sang 'Trình duyệt mặc định'.",
                "Google Chrome was not found — switch to 'Default browser'."
            ), systemImage: "exclamationmark.triangle.fill")
            .font(RosterSecondaryChrome.footnote)
            .foregroundStyle(.orange)
        }

        HStack {
            Spacer()
            Button(language.text("Đóng", "Close")) {
                wipeSensitiveState()
                onClose()
            }
            Button(language.text("Mở trình duyệt đăng nhập", "Open browser to sign in")) {
                didStartSingleLogin = true
                store.startNewAccountLogin(
                    mode: selectedMode,
                    credentials: nil,
                    browserMode: selectedBrowserMode
                )
            }
            .buttonStyle(.borderedProminent)
            .disabled(store.isBusyForActions || (selectedBrowserMode == .isolatedChrome && !chromeAvailable))
            .keyboardShortcut(.defaultAction)
        }
    }

    @ViewBuilder
    private var singleProgressBody: some View {
        GroupBox {
            HStack(spacing: 12) {
                switch store.newAccountLoginState {
                case .saved:
                    Image(systemName: "checkmark.circle.fill")
                        .font(RosterSecondaryChrome.iconLarge)
                        .foregroundStyle(.green)
                case .failed:
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(RosterSecondaryChrome.iconLarge)
                        .foregroundStyle(.red)
                default:
                    ProgressView().controlSize(.small)
                }
                VStack(alignment: .leading, spacing: 3) {
                    Text(singleProgressTitle).font(RosterSecondaryChrome.section)
                    Text(singleProgressDetail)
                        .font(RosterSecondaryChrome.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(4)
        }

        if case let .saved(identity) = store.newAccountLoginState {
            Label(language.text("Đã lưu \(identity.displaySummary).", "Saved \(identity.displaySummary)."), systemImage: "checkmark.circle.fill")
                .foregroundStyle(.green)
        } else if case let .failed(message) = store.newAccountLoginState {
            Text(message)
                .font(RosterSecondaryChrome.footnote)
                .foregroundStyle(.red)
        }

        if let cdkURL = singleCredentials.validatedPhoneCdkURL, !isSingleFinished {
            HStack(spacing: 8) {
                Label("Phone CDK: \(singleCredentials.phoneCdkCode ?? cdkURL.absoluteString)", systemImage: "phone.badge.checkmark")
                    .font(RosterSecondaryChrome.footnote)
                    .foregroundStyle(PrismTheme.emerald)
                Spacer()
                Button(language.text("Mở tab Phone CDK", "Open Phone CDK tab")) {
                    store.openActivePhoneCdkTab()
                }
                .controlSize(.small)
            }
            .padding(8)
            .background(PrismTheme.emerald.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
        }

        HStack {
            if case .failed = store.newAccountLoginState {
                Button(language.text("Thử lại", "Try again")) {
                    store.resetNewAccountLogin()
                    didStartSingleLogin = false
                }
                .buttonStyle(.borderedProminent)
            }
            Spacer()
            Button(store.isPendingLogin
                ? language.text("Hủy", "Cancel")
                : language.text("Đóng", "Close")) {
                if store.isPendingLogin {
                    store.cancelPendingLogin()
                } else {
                    store.resetNewAccountLogin()
                }
                wipeSensitiveState()
                onClose()
            }
            .disabled(store.isWorking)
        }
    }

    private var isSingleFinished: Bool {
        if case .saved = store.newAccountLoginState { return true }
        return false
    }

    private var singleProgressTitle: String {
        switch store.newAccountLoginState {
        case .idle, .waiting: return language.text("Đang chờ đăng nhập", "Waiting for sign-in")
        case .ready, .saving: return language.text("Đang tự động lưu", "Saving automatically")
        case .saved: return language.text("Đã thêm tài khoản", "Account added")
        case .failed: return language.text("Chưa thể hoàn tất", "Could not finish")
        }
    }

    private var singleProgressDetail: String {
        switch store.newAccountLoginState {
        case .idle:
            return language.text("Đang mở tab Chrome riêng tư…", "Opening a Chrome private tab…")
        case .waiting:
            return store.loginBrowserPhase ?? language.text(
                "Roster đang điền thông tin trên tab Chrome riêng tư…",
                "Roster is filling the isolated Chrome private tab…"
            )
        case .ready(let identity):
            return language.text("Đã nhận diện \(identity.displaySummary).", "Detected \(identity.displaySummary).")
        case .saving:
            return language.text("Đang lưu và cập nhật quota…", "Saving and refreshing quota…")
        case .saved(let identity):
            return language.text("Đã lưu: \(identity.displaySummary)", "Saved: \(identity.displaySummary)")
        case .failed:
            return language.text("Không thể hoàn tất đăng nhập. Hãy thử lại.", "Could not complete sign-in. Try again.")
        }
    }

    private func reparse() {
        let existing = Set(store.accounts.map { $0.email.lowercased() })
        let result = BulkAccountParser.parse(rawInputText, existingEmails: existing)
        parseResult = result
        runner.syncParsedEntries(result.entries)
    }

    private func wipeSensitiveState() {
        runner.clearSensitiveData()
        rawInputText = ""
        parseResult = BulkParseResult(entries: [], unmatchedPhoneLinks: [], unparsedLines: [])
        revealedPasswordIDs.removeAll()
        loginEmail = ""
        loginPassword = ""
        loginTwoFactor = ""
        loginPhoneCdk = ""
    }
}
