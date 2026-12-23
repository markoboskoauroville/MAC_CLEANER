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
        b.attributedTitle = NSAttributedString(string: words, attributes: [.font: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .regular),
                                                                          .foregroundColor: last?.level == .bad ? NSColor.systemRed : NSColor.labelColor])
        b.setAccessibilityLabel(APP_NAME + ": " + (last?.lines.joined(separator: ", ") ?? "reading"))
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
