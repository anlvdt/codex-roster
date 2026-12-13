import AppKit
import ApplicationServices
import CoreGraphics
import Foundation

/// Resume only the marked Roster message in the focused native paused queue.
@MainActor
enum CodexComposerPlay {
    /// Prompt at most once every few minutes when Accessibility is missing so
    /// reinstalls (new code signature) resurface the System Settings pane.
    private static var lastAccessibilityPromptAt: Date?

    @discardableResult
    static func press(threadID: String, log: (String) -> Void = { _ in }) async -> Bool {
        guard ensureAccessibility(log: log) else { return false }
        for attempt in 0..<12 {
            guard !Task.isCancelled else { return false }
            if pressPlayViaAccessibility(threadID: threadID, log: log) { return true }
            // Best-effort nudge; keep polling AX so we do not claim success early.
            if attempt == 5 { pressResumeViaReturnKey(log: log) }
            try? await Task.sleep(for: .milliseconds(500))
        }
        log("queue accepted; no verified enabled Resume — native queue remains in control")
        return false
    }

    /// Returns true when Accessibility is already granted. May show the system
    /// prompt and open Privacy settings when Resume needs it.
    @discardableResult
    static func ensureAccessibility(log: (String) -> Void = { _ in }, forcePrompt: Bool = false) -> Bool {
        if AXIsProcessTrusted() { return true }
        // String key avoids Swift 6 shared-mutable CFStringRef warnings on
        // `kAXTrustedCheckOptionPrompt`.
        let options = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
        let trusted = AXIsProcessTrustedWithOptions(options)
        if trusted { return true }
        let now = Date()
        let shouldPrompt = forcePrompt
            || lastAccessibilityPromptAt.map { now.timeIntervalSince($0) > 180 } ?? true
        if shouldPrompt {
            lastAccessibilityPromptAt = now
            log("Accessibility permission required — enable Codex Roster in System Settings › Privacy › Accessibility")
            openAccessibilitySettings()
        } else {
            log("queue accepted; Accessibility unavailable — use native Resume")
        }
        return false
    }

    static var isTrusted: Bool { AXIsProcessTrusted() }

    static func openAccessibilitySettings() {
        let candidates = [
            "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility",
            "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_Accessibility",
        ]
        for raw in candidates {
            if let url = URL(string: raw), NSWorkspace.shared.open(url) { return }
        }
    }

    private static func pressPlayViaAccessibility(threadID: String, log: (String) -> Void) -> Bool {
        guard CodexResumePolicy.readQueue(threadID: threadID) == .owned else { return false }
        // Prefer the Desktop process even when Roster is frontmost after switch.
        let app = NSWorkspace.shared.runningApplications.first(where: {
            guard let bundleID = $0.bundleIdentifier else { return false }
            return ChatGPTDesktop.resolvableBundleIDs().contains(bundleID)
        }) ?? {
            guard let front = NSWorkspace.shared.frontmostApplication,
                  let bundleID = front.bundleIdentifier,
                  ChatGPTDesktop.resolvableBundleIDs().contains(bundleID) else { return nil }
            return front
        }()
        guard let app else { return false }
        app.activate(options: [])
        let root = AXUIElementCreateApplication(app.processIdentifier)
        // Electron/OWL hides most of the tree until this is set.
        AXUIElementSetAttributeValue(
            root,
            "AXManualAccessibility" as CFString,
            kCFBooleanTrue
        )

        var windowsObj: AnyObject?
        let windows: [AXUIElement]
        if AXUIElementCopyAttributeValue(root, kAXWindowsAttribute as CFString, &windowsObj) == .success,
           let listed = windowsObj as? [AXUIElement], !listed.isEmpty {
            windows = listed
        } else {
            var focused: AnyObject?
            guard AXUIElementCopyAttributeValue(root, kAXFocusedWindowAttribute as CFString, &focused) == .success,
                  let focused else { return false }
            windows = [focused as! AXUIElement]
        }
        var nodes: [(AXUIElement, String, String, Bool)] = []
        for window in windows {
            collect(window, depth: 0, nodes: &nodes)
        }
        let text = nodes.map { $0.2 }.joined(separator: "\n")
        let hasStop = nodes.contains(where: {
            $0.1 == kAXButtonRole as String
                && ["stop", "stop response", "dừng"].contains($0.2.lowercased())
        })
        // Placeholder composer text must not count as a user draft.
        let hasDraft = nodes.contains(where: {
            [kAXTextAreaRole as String, kAXTextFieldRole as String].contains($0.1)
                && !$0.2.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                && $0.2.trimmingCharacters(in: .whitespacesAndNewlines) != "Work with Codex"
        })
        guard !hasStop else {
            log("Resume skipped: Stop control visible (turn already running)")
            return false
        }
        guard !hasDraft else {
            log("Resume skipped: composer has a user draft")
            return false
        }
        // Prefer enabled buttons; fall back to any Resume-labelled control —
        // OWL sometimes reports AXEnabled=false on a still-clickable Pause/Resume.
        let resumeNodes = nodes.filter {
            CodexResumePolicy.isResumeLabel($0.2)
                && ($0.1 == kAXButtonRole as String
                    || $0.1 == "AXLink"
                    || $0.1.isEmpty)
        }
        let buttons = resumeNodes.filter { $0.3 }
        let candidates = buttons.isEmpty ? resumeNodes : buttons
        guard let button = candidates.first,
              CodexResumePolicy.readQueue(threadID: threadID) == .owned else {
            let sample = nodes
                .filter { $0.1 == kAXButtonRole as String }
                .prefix(8)
                .map { "\($0.2)(en=\($0.3))" }
                .joined(separator: ",")
            log("Resume control not found; buttonsSample=[\(sample)] nodes=\(nodes.count)")
            return false
        }
        // Prefer evidence the paused queue is ours, but OWL often omits marker
        // text from AX labels even when queue_1.sqlite is owned — still press.
        let confirmedOwnedUI = text.contains(CodexResumePolicy.marker(threadID))
            || text.contains("Queue paused because you interrupted")
            || (text.localizedCaseInsensitiveContains("hàng đợi")
                && text.localizedCaseInsensitiveContains("tạm dừng"))
            || text.localizedCaseInsensitiveContains("Codex Roster auto-resume")
            || text.localizedCaseInsensitiveContains(CodexResumePolicy.continuation)
        if !confirmedOwnedUI {
            log("Resume UI weak AX evidence; trusting owned sqlite queue for \(threadID)")
        }

        // AXPress is a no-op on many OWL/Electron controls; click the frame.
        if clickFrameCenter(of: button.0) {
            log("native Resume clicked via CGEvent for marked thread; buttons=\(candidates.count)")
            return true
        }
        let result = AXUIElementPerformAction(button.0, kAXPressAction as CFString)
        log("native Resume AXPress fallback status=\(result.rawValue) buttons=\(candidates.count)")
        return result == .success
    }

    /// When the Resume control is missing from the AX tree, Return often
    /// submits the paused queue if Desktop still owns keyboard focus.
    @discardableResult
    private static func pressResumeViaReturnKey(log: (String) -> Void) -> Bool {
        guard let app = NSWorkspace.shared.runningApplications.first(where: {
            guard let bundleID = $0.bundleIdentifier else { return false }
            return ChatGPTDesktop.resolvableBundleIDs().contains(bundleID)
        }) else { return false }
        app.activate(options: [])
        func postKey(keyDown: Bool) {
            guard let event = CGEvent(keyboardEventSource: nil, virtualKey: 36, keyDown: keyDown) else { return }
            event.post(tap: .cghidEventTap)
        }
        postKey(keyDown: true)
        postKey(keyDown: false)
        log("native Resume attempted via Return key fallback")
        return true
    }

    private static func clickFrameCenter(of element: AXUIElement) -> Bool {
        var positionValue: AnyObject?
        var sizeValue: AnyObject?
        guard AXUIElementCopyAttributeValue(element, kAXPositionAttribute as CFString, &positionValue) == .success,
              AXUIElementCopyAttributeValue(element, kAXSizeAttribute as CFString, &sizeValue) == .success,
              let positionValue, let sizeValue else { return false }
        var position = CGPoint.zero
        var size = CGSize.zero
        guard AXValueGetValue(positionValue as! AXValue, .cgPoint, &position),
              AXValueGetValue(sizeValue as! AXValue, .cgSize, &size),
              size.width > 0, size.height > 0 else { return false }
        let point = CGPoint(x: position.x + size.width / 2, y: position.y + size.height / 2)
        func post(_ type: CGEventType) {
            guard let event = CGEvent(
                mouseEventSource: nil,
                mouseType: type,
                mouseCursorPosition: point,
                mouseButton: .left
            ) else { return }
            event.post(tap: .cghidEventTap)
        }
        post(.mouseMoved)
        post(.leftMouseDown)
        post(.leftMouseUp)
        return true
    }

    private static func collect(_ element: AXUIElement, depth: Int, nodes: inout [(AXUIElement, String, String, Bool)]) {
        guard depth < 32, nodes.count < 8000 else { return }
        let role = axString(element, kAXRoleAttribute as CFString) ?? ""
        let label = role == kAXTextAreaRole as String || role == kAXTextFieldRole as String
            ? axString(element, kAXValueAttribute as CFString) ?? ""
            : [kAXTitleAttribute, kAXDescriptionAttribute, kAXValueAttribute].compactMap { axString(element, $0 as CFString) }.first(where: { !$0.isEmpty }) ?? ""
        var enabled: AnyObject?
        _ = AXUIElementCopyAttributeValue(element, kAXEnabledAttribute as CFString, &enabled)
        nodes.append((element, role, label, (enabled as? Bool) == true))
        var value: AnyObject?
        guard AXUIElementCopyAttributeValue(element, kAXChildrenAttribute as CFString, &value) == .success,
              let children = value as? [AXUIElement] else { return }
        for child in children { collect(child, depth: depth + 1, nodes: &nodes) }
    }

    private static func axString(_ element: AXUIElement, _ attribute: CFString) -> String? {
        var value: AnyObject?
        guard AXUIElementCopyAttributeValue(element, attribute, &value) == .success else { return nil }
        return value as? String
    }
}
