import AppKit
import SwiftUI

// MARK: - Nom de l'appli (lettre minuscule colorée en vert Android)

enum BrandStyle {
    static let appName = "mMTP"

    static func branded(_ text: String) -> AttributedString {
        var out = AttributedString(text)
        var searchStart = text.startIndex
        while let r = text.range(of: appName, range: searchStart..<text.endIndex) {
            searchStart = r.upperBound
            let before = r.lowerBound == text.startIndex ? nil : text[text.index(before: r.lowerBound)]
            let after = r.upperBound == text.endIndex ? nil : text[r.upperBound]
            if let b = before, b.isLetter || b.isNumber || "./@-_".contains(b) { continue }
            if let a = after, a.isLetter || a.isNumber || "-_".contains(a) { continue }
            let mEnd = text.index(after: r.lowerBound)
            if let ar = Range(r.lowerBound..<mEnd, in: out) {
                out[ar].foregroundColor = Theme.brand
            }
        }
        return out
    }

    static func colored(_ attr: NSAttributedString) -> NSAttributedString {
        let mutable = NSMutableAttributedString(attributedString: attr)
        let text = mutable.string
        var searchStart = text.startIndex
        while let r = text.range(of: appName, range: searchStart..<text.endIndex) {
            searchStart = r.upperBound
            let before = r.lowerBound == text.startIndex ? nil : text[text.index(before: r.lowerBound)]
            let after = r.upperBound == text.endIndex ? nil : text[r.upperBound]
            if let b = before, b.isLetter || b.isNumber || "./@-_".contains(b) { continue }
            if let a = after, a.isLetter || a.isNumber || "-_".contains(a) { continue }
            let mEnd = text.index(after: r.lowerBound)
            let nsRange = NSRange(r.lowerBound..<mEnd, in: text)
            mutable.addAttribute(.foregroundColor, value: Theme.brandNS, range: nsRange)
        }
        return mutable
    }
}

extension Text {
    init(branded text: String) {
        self.init(BrandStyle.branded(text))
    }
}

extension View {
    func socleRowName(_ full: String) -> some View {
        lineLimit(1).truncationMode(.tail).layoutPriority(1).help(full)
    }
}

// MARK: - Centrage des fenêtres (règles Socle)

extension NSWindow {
    @MainActor func centerOnPointerScreen() {
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first(where: { NSMouseInRect(mouse, $0.frame, false) })
            ?? NSScreen.main
            ?? NSScreen.screens.first
        guard let visible = screen?.visibleFrame else {
            center()
            return
        }
        let origin = NSPoint(
            x: round(visible.midX - frame.width / 2),
            y: round(visible.midY - frame.height / 2)
        )
        setFrameOrigin(origin)
    }

    @MainActor func centerOnHostAppWindow() {
        if NSApp.activationPolicy() == .regular,
           let host = NSApp.windows.first(where: { $0 !== self && $0.isVisible && $0.canBecomeMain }) {
            let f = host.frame
            setFrameOrigin(NSPoint(
                x: round(f.midX - frame.width / 2),
                y: round(f.midY - frame.height / 2)
            ))
            return
        }
        centerOnPointerScreen()
    }
}

// MARK: - Menu de la barre de menus multi-écrans (Socle socleShow)

struct SocleMenuAnchor {
    private var correction: (stale: CGRect, real: CGRect)?

    mutating func resolve(known: CGRect, click: CGPoint?, barBottom: CGFloat) -> CGRect {
        guard let click else {
            if let correction, correction.stale == known { return correction.real }
            return known
        }
        let tolerance: CGFloat = 4
        if known.insetBy(dx: -tolerance, dy: -tolerance).contains(click) {
            correction = nil
            return known
        }
        let real = CGRect(x: click.x - known.width / 2, y: barBottom, width: known.width, height: known.height)
        correction = (known, real)
        return real
    }
}

extension NSStatusItem {
    @MainActor private static var socleAnchors: [ObjectIdentifier: SocleMenuAnchor] = [:]

    @MainActor func socleAnchor() -> (rect: NSRect, screen: NSScreen?)? {
        guard let button, let w = button.window else { return nil }
        let known = w.convertToScreen(button.convert(button.bounds, to: nil))
        var click: NSPoint?
        var barBottom = known.minY
        if let type = NSApp.currentEvent?.type,
           [.leftMouseDown, .leftMouseUp, .rightMouseDown, .rightMouseUp].contains(type) {
            let point = NSEvent.mouseLocation
            if let screen = NSScreen.screens.first(where: { NSMouseInRect(point, $0.frame, false) }) {
                let bar = max(screen.frame.maxY - screen.visibleFrame.maxY, NSStatusBar.system.thickness)
                if point.y >= screen.frame.maxY - bar - 1 {
                    click = point
                    barBottom = screen.frame.maxY - bar
                }
            }
        }
        var anchor = Self.socleAnchors[ObjectIdentifier(self)] ?? SocleMenuAnchor()
        let rect = anchor.resolve(known: known, click: click, barBottom: barBottom)
        Self.socleAnchors[ObjectIdentifier(self)] = anchor
        let center = NSPoint(x: rect.midX, y: rect.midY)
        return (rect, NSScreen.screens.first(where: { NSMouseInRect(center, $0.frame, false) }) ?? w.screen)
    }

    @MainActor func socleShow(_ menu: NSMenu) {
        guard let (r, screen) = socleAnchor() else { return }
        var x = r.minX
        if let frame = screen?.frame {
            x = min(max(x, frame.minX), frame.maxX - menu.size.width - 4)
        }
        button?.highlight(true)
        menu.popUp(positioning: nil, at: NSPoint(x: x, y: r.minY - 4), in: nil)
        button?.highlight(false)
    }
}
