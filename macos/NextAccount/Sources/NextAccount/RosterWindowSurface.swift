import AppKit
import SwiftUI

/// Presentation helpers for secondary console and utility windows.
@MainActor
enum RosterWindowSurface {
    static func elevateNamedWindow(id: String) {
        for window in NSApplication.shared.windows where window.identifier?.rawValue == id {
            if id == RosterConsoleTab.windowID {
                window.title = consoleWindowTitle()
            }
            window.level = .normal
            window.collectionBehavior.insert([.moveToActiveSpace, .fullScreenAuxiliary])
            window.makeKeyAndOrderFront(nil)
            window.orderFrontRegardless()
        }
    }

    /// SwiftUI `Window(title:)` freezes the first-evaluated string; keep AppKit in sync.
    static func consoleWindowTitle() -> String {
        AppLanguage.text("Cài đặt Codex Roster", "Codex Roster Settings")
    }

    static func syncConsoleWindowTitle(_ title: String? = nil) {
        let resolved = title ?? consoleWindowTitle()
        for window in NSApplication.shared.windows where window.identifier?.rawValue == RosterConsoleTab.windowID {
            window.title = resolved
        }
    }

    static func elevatePresentedWindow(_ window: NSWindow?) {
        guard let window else { return }
        window.collectionBehavior.insert([.moveToActiveSpace, .fullScreenAuxiliary])
        window.makeKeyAndOrderFront(nil)
        window.orderFrontRegardless()
    }
}

/// Attach to sheet/window content so its window activates cleanly.
struct ElevatePresentedWindow: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView {
        let view = NSView(frame: .zero)
        DispatchQueue.main.async {
            RosterWindowSurface.elevatePresentedWindow(view.window)
        }
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        DispatchQueue.main.async {
            RosterWindowSurface.elevatePresentedWindow(nsView.window)
        }
    }
}

/// Keeps a named window chrome title in sync when UI language changes.
struct SyncNamedWindowTitle: NSViewRepresentable {
    let title: String
    let windowID: String

    func makeNSView(context: Context) -> NSView {
        let view = NSView(frame: .zero)
        DispatchQueue.main.async { apply(from: view) }
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        DispatchQueue.main.async { apply(from: nsView) }
    }

    private func apply(from view: NSView) {
        if let window = view.window {
            window.title = title
        }
        for window in NSApplication.shared.windows where window.identifier?.rawValue == windowID {
            window.title = title
        }
    }
}
