import AppKit
import SwiftUI

/// Menu bar glyph: the popover's timeline in miniature, one bar per coming hour.
enum MenuBarStatusIcon: Equatable {
    /// Remaining quota (0...1) at the start of each of the next five hours.
    case hours([Double])
    /// No trustworthy reading: empty tracks only.
    case unknown
    case warning

    static let size = NSSize(width: 16, height: 13)

    @MainActor
    func image(description: String = "Codex Roster") -> NSImage {
        if self == .warning,
           let symbol = NSImage(systemSymbolName: "exclamationmark.triangle.fill", accessibilityDescription: description) {
            symbol.isTemplate = true
            return symbol
        }
        var levels: [Double] = []
        if case .hours(let values) = self { levels = values }
        let image = NSImage(size: Self.size, flipped: false) { _ in
            for index in 0..<5 {
                let track = NSRect(x: CGFloat(index) * 3.5, y: 0, width: 2, height: Self.size.height)
                NSColor.black.withAlphaComponent(0.3).setFill()
                NSBezierPath(roundedRect: track, xRadius: 0.75, yRadius: 0.75).fill()
                let level = index < levels.count ? levels[index] : 0
                guard level > 0 else { continue }
                var bar = track
                // Half-point steps stay sharp; anything left must remain visible.
                bar.size.height = max(2, (track.height * min(1, level) * 2).rounded() / 2)
                NSColor.black.setFill()
                NSBezierPath(roundedRect: bar, xRadius: 0.75, yRadius: 0.75).fill()
            }
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = description
        return image
    }
}

extension MenuBarStatusFormatter.Output {
    /// Monospaced digits, so the item does not shift its neighbours on every refresh.
    var attributedTitle: NSAttributedString {
        let size = NSFont.menuBarFont(ofSize: 0).pointSize
        let text = NSMutableAttributedString()
        if !title.isEmpty {
            text.append(NSAttributedString(string: " " + title, attributes: [
                .font: NSFont.monospacedDigitSystemFont(ofSize: size, weight: .medium),
            ]))
        }
        if !detail.isEmpty {
            text.append(NSAttributedString(string: "  " + detail, attributes: [
                .font: NSFont.monospacedDigitSystemFont(ofSize: size - 2, weight: .regular),
            ]))
        }
        return text
    }
}

/// The same item drawn inside Settings, so a choice can be judged before making it.
struct MenuBarStatusPreview: View {
    let output: MenuBarStatusFormatter.Output

    var body: some View {
        HStack(spacing: 4) {
            Image(nsImage: output.icon.image())
            if !output.title.isEmpty {
                Text(output.title).font(.system(size: 13, weight: .medium).monospacedDigit())
            }
            if !output.detail.isEmpty {
                Text(output.detail).font(.system(size: 11).monospacedDigit())
            }
        }
        .fixedSize()
        .accessibilityHidden(true)
    }
}
