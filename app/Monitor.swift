// Monitor.swift: the menu-bar monitor (Fable's review, item 27): disk free, memory free, load. A click opens the window.
// OFF until he switches it on in the gear: a menu-bar icon exists only where Marko asks for it (MANTRA_MANIFEST
// modules/no-menu-bar-icons.md, 14.12.2026). The same rule: words only, no padding, no pipes. The card under the mouse is
// the shared HoverCard.swift, copied unchanged. The numbers and the words come from Sys.Pulse (Scan.swift), which is tested.
import SwiftUI
import AppKit

final class MenuMonitor: NSObject {
    static let shared = MenuMonitor(), key = "menuMonitor"
    /// opens the one window, also after it was closed; set by the window itself
    static var openWindow: (() -> Void)?
    private var item: NSStatusItem?, timer: Timer?, last: Sys.Pulse?, reading = false

    func set(_ on: Bool) {
        if on == (item != nil) { return }
        guard on else {
            timer?.invalidate(); timer = nil
            if let i = item { NSStatusBar.system.removeStatusItem(i) }
            item = nil; return
        }
        let i = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item = i; i.button?.target = self; i.button?.action = #selector(clicked)
        show(); read()
        HoverCard.attach(to: i) { [weak self] in self?.card() ?? HoverCard.Content(name: APP_NAME, what: "", state: "") }
        let t = Timer(timeInterval: 5, repeats: true) { [weak self] _ in self?.read() }
        t.tolerance = 1; RunLoop.main.add(t, forMode: .common); timer = t
    }
    /// off the main thread, and never two at once: a slow disk must not hold the menu bar
    private func read() {
        guard !reading else { return }
        reading = true
        DispatchQueue.global(qos: .utility).async {
            let p = Sys.pulse()
            DispatchQueue.main.async { self.reading = false; self.last = p; self.show() }
        }
    }
    private func show() {
        guard let b = item?.button else { return }
        let words = last?.words ?? "…"
        b.attributedTitle = MenuMonitor.title(words, bad: last?.level == .bad)
        b.setAccessibilityLabel(APP_NAME + ": " + (last?.lines.joined(separator: ", ") ?? "reading"))
    }
    /// his default colour for his apps in the menu bar (26.12.2026); the mark has no on state, so it is never gray
    static let orange = NSColor(srgbRed: 0xe9 / 255, green: 0x85 / 255, blue: 0x3b / 255, alpha: 1)
    /// the words as the status item gets them
    static func title(_ words: String, bad: Bool) -> NSAttributedString {
        NSAttributedString(string: words, attributes: [.font: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .regular),
                                                       .foregroundColor: bad ? NSColor.systemRed : orange])
    }
    /// the colour really drawn: the words painted into a bitmap, its most solid pixel read (tests/bar_colour_test.py)
    static func drawnColour(bad: Bool) -> String {
        let t = title("224 GB 57% 48", bad: bad)
        let w = Int(t.size().width.rounded(.up)) * 4, h = Int(t.size().height.rounded(.up)) * 4
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: w, pixelsHigh: h, bitsPerSample: 8,
                                         samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                         bytesPerRow: 0, bitsPerPixel: 0)?.retagging(with: .sRGB),
              let ctx = NSGraphicsContext(bitmapImageRep: rep) else { return "no bitmap" }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = ctx
        ctx.cgContext.scaleBy(x: 4, y: 4)
        t.draw(at: .zero)
        NSGraphicsContext.restoreGraphicsState()
        var best: NSColor?
        for x in 0..<w { for y in 0..<h {
            if let c = rep.colorAt(x: x, y: y), c.alphaComponent > (best?.alphaComponent ?? 0.5) { best = c }
        } }
        guard let c = best else { return "nothing drawn" }
        return String(format: "#%02x%02x%02x", Int((c.redComponent * 255).rounded()), Int((c.greenComponent * 255).rounded()), Int((c.blueComponent * 255).rounded()))
    }
    private func card() -> HoverCard.Content {
        let what = "Free disk, free memory and load. Click: open"
        guard let p = last else { return HoverCard.Content(name: APP_NAME, what: what, state: "READING", stateColor: .systemGray) }
        let color: NSColor = p.level == .good ? .systemGreen : p.level == .busy ? .systemOrange : .systemRed
        return HoverCard.Content(name: APP_NAME, what: what, state: p.state, stateColor: color, lines: p.lines)
    }
    @objc private func clicked() {
        NSApp.activate(ignoringOtherApps: true)
        if let w = NSApp.windows.first(where: { $0.canBecomeMain && $0.isMiniaturized }) { w.deminiaturize(nil) }
        MenuMonitor.openWindow?()
    }
}

/// the switch in the gear
struct MonitorSwitch: View {
    @AppStorage(MenuMonitor.key) private var on = false
    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 4) { Tick(name: "Monitor in the menu bar", on: $on); Text("Monitor in the menu bar").font(.system(size: 13)) }
            Text("Free disk, free memory, load. It stays when the window is closed, and goes with the X.").font(.system(size: 11)).foregroundStyle(C.dim)
                .fixedSize(horizontal: false, vertical: true).frame(width: 240, alignment: .leading)
        }.onChange(of: on) { _, v in MenuMonitor.shared.set(v) }
    }
}
