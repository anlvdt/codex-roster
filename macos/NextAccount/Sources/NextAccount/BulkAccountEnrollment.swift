import Foundation
import SwiftUI

enum BulkEnrollRowState: Equatable {
    case pending
    case inProgress(phase: String)
    case added(email: String)
    case skipped(reason: String)
    case failed(message: String)

    var isTerminal: Bool {
        switch self {
        case .added, .skipped, .failed: return true
        case .pending, .inProgress: return false
        }
    }
}

struct BulkEnrollRow: Identifiable, Equatable {
    var draft: ParsedAccountDraft
    var state: BulkEnrollRowState = .pending

    var id: UUID { draft.id }
}

enum EnrollSingleOutcome: Equatable {
    case added(AccountIdentity)
    case duplicate(AccountIdentity)
}

extension AccountStore {
    /// Exposes `CodexLoginLauncher.openPhoneCdkTabIfAvailable()` for active logins.
    func openActivePhoneCdkTab() {
        CodexLoginLauncher.openPhoneCdkTabIfAvailable()
    }

    /// Wait briefly for `codex login` callback ports 1455/1457 to drain between
    /// consecutive isolated enrollments.
    func waitForLoginPortsFree(timeoutSeconds: Double = 4.0) async -> Bool {
        let deadline = Date().addingTimeInterval(timeoutSeconds)
        while CodexLoginPort.isBusy {
            if Task.isCancelled { return false }
            if Date() >= deadline { return false }
            try? await Task.sleep(for: .milliseconds(250))
        }
        return true
    }

    /// Enrolls one account under an isolated temporary `CODEX_HOME` and imports
    /// its `auth.json` into the roster without touching live `~/.codex` or
    /// quitting ChatGPT Desktop.
    func enrollSingleAccountInIsolatedHome(
        credentials: OpenAILoginCredentials,
        autoOpenPhoneCdk: Bool,
        onPhase: @escaping (String?) -> Void
    ) async throws -> EnrollSingleOutcome {
        guard !isBusyForActions else {
            throw CLIError(AppLanguage.text(
                "Roster đang bận tác vụ khác. Hãy chờ xong rồi thử lại.",
                "Roster is busy with another action. Wait for it to finish and retry."
            ))
        }
        if CodexLoginPort.isBusy {
            throw CLIError(AppLanguage.text(
                "Cổng đăng nhập Codex (1455/1457) đang bị ChatGPT Desktop hoặc tiến trình khác giữ. Hãy thoát Desktop trước khi thêm hàng loạt (không đổi phiên).",
                "Codex login ports (1455/1457) are held by ChatGPT Desktop or another process. Quit Desktop first before bulk enroll (keep session)."
            ))
        }

        let isWorkingNow = isWorking
        isWorking = true
        defer { isWorking = isWorkingNow }

        let home = try Self.makeEnrollOnlyCodexHome()
        defer {
            CodexLoginLauncher.stop()
            Diagnostics.removeIfPresent(home, operation: "remove bulk enroll-only Codex home")
        }

        try CodexLoginLauncher.start(
            codexHome: home,
            credentials: credentials,
            autoOpenPhoneCdk: autoOpenPhoneCdk,
            onPhase: onPhase
        )

        let authURL = home.appendingPathComponent("auth.json")
        var lastSize = -1
        var watchdog = CodexLoginWatchdog(startedAt: .now)
        var detectedIdentity: AccountIdentity?

        while !Task.isCancelled {
            try await Task.sleep(for: .seconds(1))
            if Task.isCancelled { throw CancellationError() }
            if let failure = watchdog.failure(exitStatus: CodexLoginLauncher.exitStatus) {
                throw CLIError(failure)
            }
            guard let data = try? Data(contentsOf: authURL), !data.isEmpty else {
                continue
            }
            if data.count != lastSize {
                lastSize = data.count
                continue
            }
            if let identity = Self.identityFromAuthJSON(data) {
                detectedIdentity = identity
                break
            }
        }

        guard let expectedIdentity = detectedIdentity else {
            throw CancellationError()
        }

        CodexLoginLauncher.stop()

        try await load()
        if existingRosterAccount(matching: expectedIdentity) != nil {
            return .duplicate(expectedIdentity)
        }

        let imported: ImportJsonOutput = try await cli.decode(
            ImportJsonOutput.self,
            arguments: ["import-json", authURL.path]
        )
        guard let account = imported.accounts.first else {
            throw CLIError(AppLanguage.text(
                "Import thành công nhưng không trả về tài khoản.",
                "Import succeeded but returned no account."
            ))
        }
        let identity = AccountIdentity(email: account.email, subject: account.subject)
        do {
            _ = try await cli.data(arguments: ["usage", account.id.uuidString, "--json"])
        } catch {
            if !Self.isDeferredAccessTokenUsageError(error.localizedDescription) {
                try? await load()
                throw CLIError(AppLanguage.text(
                    "OpenAI chưa chấp nhận credential mới (\(account.email)). Tài khoản đã được giữ lại nhưng chưa được đánh dấu đăng nhập thành công.",
                    "OpenAI did not accept the new credential (\(account.email)). The account was preserved but sign-in was not marked successful."
                ))
            }
        }

        try await load()
        lastQuotaRefreshAt = .now
        showToast(AppLanguage.text(
            "Đã thêm \(account.email) vào roster.",
            "Added \(account.email) to the roster."
        ))
        return .added(identity)
    }
}

@MainActor
final class BulkAccountEnrollmentRunner: ObservableObject {
    @Published var rows: [BulkEnrollRow] = []
    @Published private(set) var isRunning = false
    @Published private(set) var currentRowID: UUID?

    private var batchTask: Task<Void, Never>?
    private var currentRowTask: Task<EnrollSingleOutcome, Error>?
    private var skipRequested = false

    var selectedCount: Int {
        rows.filter { $0.draft.selected && $0.draft.isValid && !$0.draft.alreadyInRoster && !$0.draft.duplicateInBatch }.count
    }

    var addedCount: Int {
        rows.filter { if case .added = $0.state { return true }; return false }.count
    }

    var failedCount: Int {
        rows.filter { if case .failed = $0.state { return true }; return false }.count
    }

    var hasFinishedRun: Bool {
        !isRunning && rows.contains { $0.state.isTerminal }
    }

    func syncParsedEntries(_ parsed: [ParsedAccountDraft]) {
        guard !isRunning else { return }
        rows = parsed.map { BulkEnrollRow(draft: $0, state: .pending) }
    }

    func toggleSelection(for id: UUID) {
        guard !isRunning, let index = rows.firstIndex(where: { $0.id == id }) else { return }
        rows[index].draft.selected.toggle()
    }

    func start(store: AccountStore, autoOpenPhoneCdk: Bool, onlyFailed: Bool = false) {
        guard !isRunning else { return }
        let targetIDs: [UUID] = rows.compactMap { row in
            guard row.draft.selected,
                  row.draft.isValid,
                  !row.draft.alreadyInRoster,
                  !row.draft.duplicateInBatch else {
                return nil
            }
            if onlyFailed {
                if case .failed = row.state { return row.id }
                return nil
            }
            if case .added = row.state { return nil }
            return row.id
        }
        guard !targetIDs.isEmpty else { return }

        for id in targetIDs {
            setState(.pending, for: id)
        }

        isRunning = true
        batchTask = Task { [weak self] in
            guard let self else { return }
            defer {
                self.isRunning = false
                self.currentRowID = nil
                self.currentRowTask = nil
                self.skipRequested = false
            }

            for (stepOffset, rowID) in targetIDs.enumerated() {
                if Task.isCancelled { break }
                guard let currentRow = self.rows.first(where: { $0.id == rowID }) else { continue }
                if stepOffset > 0 {
                    self.setState(.inProgress(phase: AppLanguage.text(
                        "Đang chờ cổng OAuth giải phóng…",
                        "Waiting for OAuth ports to free…"
                    )), for: rowID)
                    _ = await store.waitForLoginPortsFree(timeoutSeconds: 4.0)
                    if Task.isCancelled { break }
                }

                self.currentRowID = rowID
                self.skipRequested = false
                self.setState(.inProgress(phase: AppLanguage.text(
                    "Đang khởi tạo tab Chrome riêng tư…",
                    "Starting isolated Chrome private tab…"
                )), for: rowID)

                let credentials = currentRow.draft.credentials
                let task = Task<EnrollSingleOutcome, Error> { @MainActor [weak self] in
                    try await store.enrollSingleAccountInIsolatedHome(
                        credentials: credentials,
                        autoOpenPhoneCdk: autoOpenPhoneCdk
                    ) { phase in
                        guard let self, self.currentRowID == rowID else { return }
                        if let phase, !phase.isEmpty {
                            self.setState(.inProgress(phase: phase), for: rowID)
                        }
                    }
                }
                self.currentRowTask = task

                do {
                    let outcome = try await task.value
                    switch outcome {
                    case .added(let identity):
                        self.setState(.added(email: identity.email), for: rowID)
                    case .duplicate(let identity):
                        self.setState(.skipped(reason: AppLanguage.text(
                            "Đã có trong danh bạ (\(identity.email))",
                            "Already in roster (\(identity.email))"
                        )), for: rowID)
                    }
                } catch is CancellationError {
                    if self.skipRequested {
                        self.setState(.skipped(reason: AppLanguage.text("Đã bỏ qua", "Skipped")), for: rowID)
                        self.skipRequested = false
                        continue
                    } else {
                        self.setState(.skipped(reason: AppLanguage.text("Đã dừng", "Stopped")), for: rowID)
                        break
                    }
                } catch {
                    self.setState(.failed(message: error.localizedDescription), for: rowID)
                }
                self.currentRowTask = nil
            }
        }
    }

    func skipCurrent() {
        guard isRunning, currentRowID != nil else { return }
        skipRequested = true
        currentRowTask?.cancel()
    }

    func cancelRemaining() {
        guard isRunning else { return }
        skipRequested = false
        currentRowTask?.cancel()
        batchTask?.cancel()
        for idx in rows.indices {
            if case .pending = rows[idx].state, rows[idx].draft.selected {
                rows[idx].state = .skipped(reason: AppLanguage.text("Đã dừng", "Stopped"))
            }
        }
    }

    func clearSensitiveData() {
        cancelRemaining()
        rows.removeAll()
    }

    private func setState(_ state: BulkEnrollRowState, for id: UUID) {
        guard let idx = rows.firstIndex(where: { $0.id == id }) else { return }
        rows[idx].state = state
    }
}
