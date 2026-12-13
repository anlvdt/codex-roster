import AppKit
import SwiftUI
import UniformTypeIdentifiers

enum BackupOperation: Identifiable {
    case export
    case `import`

    var id: String {
        switch self {
        case .export: "export"
        case .import: "import"
        }
    }
}

/// Password-protected export/import, shown in the Backup settings pane.
struct BackupTransferSection: View {
    @EnvironmentObject private var store: AccountStore
    @EnvironmentObject private var language: LanguageStore
    @Binding var operation: BackupOperation
    @State private var password = ""
    @State private var confirmation = ""
    @State private var selectedURL: URL?

    private var isExport: Bool { operation == .export }

    var body: some View {
        Section {
            Picker(language.text("Thao tác", "Action"), selection: $operation) {
                Text(language.text("Xuất ra file", "Export to file")).tag(BackupOperation.export)
                Text(language.text("Nhập từ file", "Import from file")).tag(BackupOperation.import)
            }
            .pickerStyle(.segmented)
            .labelsHidden()

            if !isExport {
                LabeledContent(language.text("File sao lưu", "Backup file")) {
                    HStack(spacing: 8) {
                        if let selectedURL {
                            Text(selectedURL.lastPathComponent)
                                .lineLimit(1)
                                .truncationMode(.middle)
                                .help(selectedURL.lastPathComponent)
                        }
                        Button(language.text("Chọn…", "Choose…")) {
                            if let url = chooseImportFile() { selectedURL = url }
                        }
                    }
                }
            }
            SecureField(
                language.text("Mật khẩu", "Password"), text: $password,
                prompt: Text(language.text("Nhập mật khẩu", "Enter password"))
            )
            if isExport {
                SecureField(
                    language.text("Nhập lại mật khẩu", "Confirm password"), text: $confirmation,
                    prompt: Text(language.text("Nhập lại lần nữa", "Enter it again"))
                )
            }
            LabeledContent {
                Button(isExport
                    ? language.text("Xuất bản sao lưu…", "Export backup…")
                    : language.text("Nhập bản sao lưu", "Import backup")) { performTransfer() }
                    .buttonStyle(.borderedProminent)
                    .disabled(!canTransfer || store.isWorking)
            } label: {
                if isExport, !confirmation.isEmpty, password != confirmation {
                    Text(language.text("Hai mật khẩu chưa khớp.", "The passwords don't match."))
                        .foregroundStyle(TimelinePalette.low)
                } else if let message = store.backupStatusMessage {
                    Text(message).foregroundStyle(.secondary)
                }
            }
        } header: {
            Text(language.text("File sao lưu", "Backup file"))
        } footer: {
            Text(isExport
                ? language.text(
                    "File chứa phiên đăng nhập Codex. Mật khẩu không được lưu lại, nên hãy ghi nhớ.",
                    "The file contains Codex sign-ins. The password is never stored, so keep it safe."
                )
                : language.text(
                    "Phiên trong file có thể cũ hơn phiên đang dùng. Hãy lưu tài khoản hiện tại trước, và kiểm tra từng tài khoản vừa nhập rồi mới chuyển sang; nếu không có thể phải đăng nhập lại.",
                    "Sign-ins in the file may be older than the live one. Save the current account first, and check imported accounts before switching to them, or you may have to sign in again."
                ))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .onChange(of: operation) { _, _ in
            password = ""
            confirmation = ""
        }
    }

    private var canTransfer: Bool {
        !password.isEmpty && (!isExport || password == confirmation) && (isExport || selectedURL != nil)
    }

    private func performTransfer() {
        if isExport {
            guard let destination = chooseExportDestination() else { return }
            store.exportBackup(to: destination, password: password)
        } else if let selectedURL {
            store.importBackup(from: selectedURL, password: password)
        }
    }

    private func chooseExportDestination() -> URL? {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [UTType(filenameExtension: "codexroster")!]
        panel.nameFieldStringValue = "Codex Roster Backup.codexroster"
        return panel.runModal() == .OK ? panel.url : nil
    }

    private func chooseImportFile() -> URL? {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [UTType(filenameExtension: "codexroster")!]
        panel.allowsMultipleSelection = false
        return panel.runModal() == .OK ? panel.url : nil
    }
}
