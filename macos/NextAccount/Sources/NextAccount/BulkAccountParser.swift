import Foundation

struct ParsedAccountDraft: Identifiable, Equatable {
    let id: UUID
    var index: Int?
    var email: String
    var password: String
    var twoFactor: String
    var phoneCdkURL: String
    var selected: Bool
    var duplicateInBatch: Bool
    var alreadyInRoster: Bool

    init(
        id: UUID = UUID(),
        index: Int? = nil,
        email: String,
        password: String,
        twoFactor: String = "",
        phoneCdkURL: String = "",
        selected: Bool = true,
        duplicateInBatch: Bool = false,
        alreadyInRoster: Bool = false
    ) {
        self.id = id
        self.index = index
        self.email = email
        self.password = password
        self.twoFactor = twoFactor
        self.phoneCdkURL = phoneCdkURL
        self.selected = selected
        self.duplicateInBatch = duplicateInBatch
        self.alreadyInRoster = alreadyInRoster
    }

    var credentials: OpenAILoginCredentials {
        OpenAILoginCredentials(
            email: email,
            password: password,
            twoFactor: twoFactor,
            phoneCdkURL: phoneCdkURL
        )
    }

    var phoneCdkCode: String? {
        credentials.phoneCdkCode
    }

    var isValid: Bool {
        credentials.isReadyToStart
    }
}

struct BulkParseResult: Equatable {
    var entries: [ParsedAccountDraft]
    var unmatchedPhoneLinks: [String]
    var unparsedLines: [String]
}

private struct IndexedPhoneLink: Equatable {
    var index: Int?
    var url: String
}

/// Memory-only smart parser for multi-account credential drops (VN/EN headers,
/// Phone CDK links, and delimited or labeled email / password / 2fa.live rows).
enum BulkAccountParser {
    static func parse(
        _ rawText: String,
        existingEmails: Set<String> = []
    ) -> BulkParseResult {
        let normalized = rawText
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        let lines = normalized.components(separatedBy: "\n")

        var entries: [ParsedAccountDraft] = []
        var extractedLinks: [IndexedPhoneLink] = []
        var unparsedLines: [String] = []
        var consumedLineIndices = Set<Int>()

        // Pass 1: Scan section headers ("━━━ Tài khoản 1 ━━━", "Account 2") and
        // delimited lines ("1. user@domain|pass|2fa", "user|pass|2fa|https://phone.cdkfast.com/cdk/...")
        var currentSectionIndex: Int? = nil
        var pendingLinkSectionIndex: Int? = nil

        for (lineIndex, rawLine) in lines.enumerated() {
            let trimmed = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty { continue }

            if let sectionIndex = parseSectionHeaderIndex(trimmed) {
                currentSectionIndex = sectionIndex
                pendingLinkSectionIndex = nil
                consumedLineIndices.insert(lineIndex)
                continue
            }

            if let inlineDraft = parseDelimitedLine(trimmed, fallbackIndex: nil) {
                entries.append(inlineDraft)
                consumedLineIndices.insert(lineIndex)
                pendingLinkSectionIndex = nil
                continue
            }

            if isStandalonePhoneLabel(trimmed) {
                pendingLinkSectionIndex = currentSectionIndex
                consumedLineIndices.insert(lineIndex)
                continue
            }

            if !isLabeledKeyLine(trimmed),
               let url = extractPhoneCdkURL(from: trimmed, requirePhoneHint: pendingLinkSectionIndex == nil) {
                extractedLinks.append(IndexedPhoneLink(index: pendingLinkSectionIndex ?? currentSectionIndex, url: url))
                consumedLineIndices.insert(lineIndex)
                pendingLinkSectionIndex = nil
                continue
            }
        }

        // Pass 2: Parse key-value blocks (email/password/2fa/phone) from remaining lines
        // when the input uses labeled lines instead of pipe/tab-delimited rows.
        var blockLines: [(Int, String)] = []
        func flushBlock() {
            guard !blockLines.isEmpty else { return }
            defer { blockLines.removeAll(keepingCapacity: true) }
            if let blockParsed = parseLabeledBlock(blockLines) {
                if let draft = blockParsed.draft {
                    entries.append(draft)
                } else if let link = blockParsed.phoneLink {
                    extractedLinks.append(link)
                }
            }
        }

        var activeBlockSectionIndex: Int? = nil
        for (lineIndex, rawLine) in lines.enumerated() {
            let trimmed = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if let sectionIndex = parseSectionHeaderIndex(trimmed) {
                flushBlock()
                activeBlockSectionIndex = sectionIndex
                continue
            }
            if trimmed.isEmpty {
                flushBlock()
                continue
            }
            if consumedLineIndices.contains(lineIndex) {
                continue
            }
            if activeBlockSectionIndex != nil && blockLines.isEmpty {
                blockLines.append((-1, "__SECTION_INDEX__:\(activeBlockSectionIndex!)"))
            }
            blockLines.append((lineIndex, trimmed))
        }
        flushBlock()

        // Pass 3: Pair extracted Phone CDK links with entries that do not yet have one.
        var usedLinkOffsets = Set<Int>()
        // 3a. Match by explicit 1-based index first (e.g. "Tài khoản 1" <-> "1. email|...")
        for entryIdx in entries.indices where !entries[entryIdx].credentials.hasPhoneCdk {
            guard let targetIndex = entries[entryIdx].index else { continue }
            if let linkOffset = extractedLinks.indices.first(where: {
                !usedLinkOffsets.contains($0) && extractedLinks[$0].index == targetIndex
            }) {
                entries[entryIdx].phoneCdkURL = extractedLinks[linkOffset].url
                usedLinkOffsets.insert(linkOffset)
            }
        }
        // 3b. Positional fallback for unnumbered links or remaining unmatched entries
        for entryIdx in entries.indices where !entries[entryIdx].credentials.hasPhoneCdk {
            if let linkOffset = extractedLinks.indices.first(where: { !usedLinkOffsets.contains($0) }) {
                entries[entryIdx].phoneCdkURL = extractedLinks[linkOffset].url
                usedLinkOffsets.insert(linkOffset)
            }
        }

        let unmatchedPhoneLinks = extractedLinks.enumerated()
            .filter { !usedLinkOffsets.contains($0.offset) }
            .map(\.element.url)

        // Pass 4: Duplicate detection (within batch + against current roster)
        let normalizedRoster = Set(existingEmails.map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() })
        var seenInBatch = Set<String>()
        for idx in entries.indices {
            let key = entries[idx].email.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let inRoster = !key.isEmpty && normalizedRoster.contains(key)
            let inBatch = !key.isEmpty && seenInBatch.contains(key)
            if !key.isEmpty {
                seenInBatch.insert(key)
            }
            entries[idx].alreadyInRoster = inRoster
            entries[idx].duplicateInBatch = inBatch
            entries[idx].selected = entries[idx].isValid && !inRoster && !inBatch
        }

        // Collect leftover meaningful lines that produced neither an entry nor a link.
        if entries.isEmpty && unmatchedPhoneLinks.isEmpty {
            unparsedLines = lines
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty && !isBoilerplateHeader($0) }
        }

        return BulkParseResult(
            entries: entries,
            unmatchedPhoneLinks: unmatchedPhoneLinks,
            unparsedLines: unparsedLines
        )
    }

    /// Supports pasting `email|password|2fa` or `email|password|2fa|cdk_url` directly
    /// into the single-account form's Email field.
    static func parseSingleLineShortcut(_ raw: String) -> OpenAILoginCredentials? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.contains("\n"),
              let draft = parseDelimitedLine(trimmed, fallbackIndex: nil) else {
            return nil
        }
        return draft.credentials
    }

    static func isValidEmail(_ value: String) -> Bool {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              !trimmed.contains(where: \.isWhitespace) else {
            return false
        }
        let parts = trimmed.split(separator: "@", omittingEmptySubsequences: false)
        guard parts.count == 2 else { return false }
        let local = parts[0]
        let domain = parts[1]
        guard !local.isEmpty,
              !domain.isEmpty,
              domain.contains("."),
              !domain.hasPrefix("."),
              !domain.hasSuffix("."),
              !domain.contains("..") else {
            return false
        }
        return true
    }

    static func extractPhoneCdkCode(from url: URL) -> String? {
        let components = url.path.split(separator: "/").map(String.init)
        if let cdkIndex = components.firstIndex(where: { $0.caseInsensitiveCompare("cdk") == .orderedSame }),
           cdkIndex + 1 < components.count {
            return components[cdkIndex + 1]
        }
        return components.last
    }

    // MARK: - Internal helpers

    private static func parseSectionHeaderIndex(_ line: String) -> Int? {
        // Matches "━━━ Tài khoản 1 ━━━", "Account #2", "--- Acc 3 ---", "#1"
        let stripped = line.replacingOccurrences(of: "[━─═=*\\-\\[\\]():]+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let patterns = [
            #"(?i)^(?:tài\s*khoản|tai\s*khoan|account|acc)\s*#?\s*(\d+)$"#,
            #"^#\s*(\d+)$"#
        ]
        for pattern in patterns {
            if let regex = try? NSRegularExpression(pattern: pattern),
               let match = regex.firstMatch(in: stripped, range: NSRange(stripped.startIndex..., in: stripped)),
               let range = Range(match.range(at: 1), in: stripped),
               let number = Int(stripped[range]) {
                return number
            }
        }
        return nil
    }

    private static func isBoilerplateHeader(_ line: String) -> Bool {
        let lower = line.lowercased()
        return lower.contains("thông tin tài khoản")
            || lower.contains("tài khoản của bạn")
            || lower.contains("account info")
            || lower.contains("your accounts")
            || parseSectionHeaderIndex(line) != nil
    }

    private static func isStandalonePhoneLabel(_ line: String) -> Bool {
        let lower = line.lowercased()
        let cleaned = lower
            .replacingOccurrences(of: "🔗", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned == "link:" || cleaned == "link"
            || cleaned == "phone:" || cleaned == "phone cdk:"
            || cleaned == "cdk:" || cleaned == "phone link:"
            || cleaned == "sđt:" || cleaned == "sdt:"
    }

    private static func isLabeledKeyLine(_ line: String) -> Bool {
        guard let colon = line.firstIndex(of: ":") else { return false }
        let rawKey = String(line[..<colon])
            .lowercased()
            .replacingOccurrences(of: "[^a-z0-9àáạảãâầấậẩẫăằắặẳẵèéẹẻẽêềếệểễìíịỉĩòóọỏõôồốộổỗơờớợởỡùúụủũưừứựửữỳýỵỷỹđ\\s.]", with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let value = String(line[line.index(after: colon)...]).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return false }
        return ["link", "phone", "cdk", "phone cdk", "sđt", "sdt", "sms"].contains(rawKey)
    }

    private static func stripLeadingListMarker(_ line: String) -> (index: Int?, remainder: String) {
        let pattern = #"^\s*(?:\[(\d+)\]|(\d+)[.)]|[-•*])\s+(.+)$"#
        if let regex = try? NSRegularExpression(pattern: pattern),
           let match = regex.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)),
           let remRange = Range(match.range(at: 3), in: line) {
            let remainder = String(line[remRange]).trimmingCharacters(in: .whitespaces)
            var index: Int? = nil
            if let r1 = Range(match.range(at: 1), in: line), let n = Int(line[r1]) {
                index = n
            } else if let r2 = Range(match.range(at: 2), in: line), let n = Int(line[r2]) {
                index = n
            }
            return (index, remainder)
        }
        return (nil, line)
    }

    private static func parseDelimitedLine(_ line: String, fallbackIndex: Int?) -> ParsedAccountDraft? {
        let (listIndex, cleaned) = stripLeadingListMarker(line)
        let delimiters: [Character] = ["|", "\t", ";"]
        for delimiter in delimiters {
            if cleaned.contains(delimiter) {
                let parts = cleaned.split(separator: delimiter, omittingEmptySubsequences: false).map { String($0) }
                if let draft = buildDraft(fromParts: parts, index: listIndex ?? fallbackIndex) {
                    return draft
                }
            }
        }
        // Colon delimiter fallback: only when first token is a valid email and there are 2...4 tokens
        if cleaned.contains(":") && !cleaned.lowercased().hasPrefix("http://") && !cleaned.lowercased().hasPrefix("https://") {
            let parts = cleaned.split(separator: ":", omittingEmptySubsequences: false).map { String($0) }
            if (2...4).contains(parts.count), isValidEmail(parts[0]) {
                if let draft = buildDraft(fromParts: parts, index: listIndex ?? fallbackIndex) {
                    return draft
                }
            }
        }
        return nil
    }

    private static func buildDraft(fromParts rawParts: [String], index: Int?) -> ParsedAccountDraft? {
        guard rawParts.count >= 2 else { return nil }
        var parts = rawParts
        let emailCandidate = parts[0].trimmingCharacters(in: .whitespacesAndNewlines)
        guard isValidEmail(emailCandidate) else { return nil }
        parts.removeFirst()

        var phoneCdk = ""
        var twoFactor = ""

        // Scan trailing tokens from right to left while keeping at least 1 token for password.
        while parts.count >= 2 {
            let tail = parts[parts.count - 1].trimmingCharacters(in: .whitespacesAndNewlines)
            if phoneCdk.isEmpty, let url = extractPhoneCdkURL(from: tail, requirePhoneHint: false) {
                phoneCdk = url
                parts.removeLast()
                continue
            }
            if twoFactor.isEmpty, TwoFactorLive.parse(tail) != nil {
                twoFactor = tail
                parts.removeLast()
                continue
            }
            break
        }

        let password = parts.joined(separator: "|").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !password.isEmpty else { return nil }

        return ParsedAccountDraft(
            index: index,
            email: emailCandidate,
            password: password,
            twoFactor: twoFactor,
            phoneCdkURL: phoneCdk
        )
    }

    private static func extractPhoneCdkURL(from text: String, requirePhoneHint: Bool) -> String? {
        let pattern = #"https?://[^\s<>"]+"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive) else {
            return nil
        }
        let matches = regex.matches(in: text, range: NSRange(text.startIndex..., in: text))
        for match in matches {
            guard let range = Range(match.range, in: text) else { continue }
            var candidate = String(text[range])
            while let last = candidate.last, ",.;)]}".contains(last) {
                candidate.removeLast()
            }
            guard let url = URL(string: candidate),
                  let scheme = url.scheme?.lowercased(),
                  scheme == "http" || scheme == "https",
                  let host = url.host?.lowercased(),
                  !host.isEmpty else {
                continue
            }
            // Never treat 2fa.live or OpenAI login URLs as Phone CDK links.
            if TwoFactorLive.parse(candidate) != nil || TwoFactorLive.isOpenAILoginURL(candidate) {
                continue
            }
            if !requirePhoneHint
                || host.contains("cdk")
                || host.contains("phone")
                || url.path.lowercased().contains("/cdk") {
                return candidate
            }
        }
        return nil
    }

    private static func parseLabeledBlock(
        _ lines: [(Int, String)]
    ) -> (draft: ParsedAccountDraft?, phoneLink: IndexedPhoneLink?)? {
        var sectionIndex: Int? = nil
        var email = ""
        var password = ""
        var twoFactor = ""
        var phoneCdk = ""

        for (_, line) in lines {
            if line.hasPrefix("__SECTION_INDEX__:") {
                sectionIndex = Int(line.dropFirst("__SECTION_INDEX__:".count))
                continue
            }
            guard let colon = line.firstIndex(of: ":") else { continue }
            let rawKey = String(line[..<colon])
                .lowercased()
                .replacingOccurrences(of: "[^a-z0-9àáạảãâầấậẩẫăằắặẳẵèéẹẻẽêềếệểễìíịỉĩòóọỏõôồốộổỗơờớợởỡùúụủũưừứựửữỳýỵỷỹđ\\s.]", with: "", options: .regularExpression)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let value = String(line[line.index(after: colon)...]).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !value.isEmpty else { continue }

            if ["email", "mail", "user", "username", "tài khoản", "tai khoan", "tk", "acc"].contains(rawKey),
               isValidEmail(value) {
                email = value
            } else if ["password", "pass", "pw", "mk", "mật khẩu", "mat khau"].contains(rawKey) {
                password = value
            } else if ["2fa", "totp", "secret", "2fa.live", "otp", "mã 2fa", "ma 2fa", "auth"].contains(rawKey),
                      TwoFactorLive.parse(value) != nil {
                twoFactor = value
            } else if ["link", "phone", "cdk", "phone cdk", "sđt", "sdt", "sms"].contains(rawKey),
                      let url = extractPhoneCdkURL(from: value, requirePhoneHint: false) {
                phoneCdk = url
            }
        }

        if isValidEmail(email), !password.isEmpty {
            return (
                ParsedAccountDraft(
                    index: sectionIndex,
                    email: email,
                    password: password,
                    twoFactor: twoFactor,
                    phoneCdkURL: phoneCdk
                ),
                nil
            )
        }
        if !phoneCdk.isEmpty {
            return (nil, IndexedPhoneLink(index: sectionIndex, url: phoneCdk))
        }
        return nil
    }
}
