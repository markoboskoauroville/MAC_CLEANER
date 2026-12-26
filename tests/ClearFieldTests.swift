// ClearFieldTests.swift: every typing field has an X that empties it. The field is hosted in a window far off the screen,
// its picture is read and it gets real mouse events; nothing on the visible screen is touched.
import SwiftUI
import AppKit

final class Box: ObservableObject { @Published var text: String; init(_ t: String) { text = t } }
struct Host: View {
    @ObservedObject var box: Box
    let over: Bool
    var body: some View { ClearField("Search", text: $box.text, over: over).frame(width: 200, height: 30).background(Color.black).environment(\.colorScheme, .dark) }
}
final class KeyWindow: NSWindow { override var canBecomeKey: Bool { true }; override var isKeyWindow: Bool { true }; override func constrainFrameRect(_ r: NSRect, to s: NSScreen?) -> NSRect { r } }

@main struct ClearFieldTests {
    static var bad = 0
    static func check(_ what: String, _ ok: Bool, _ more: String = "") {
        print((ok ? "pass  " : "FAIL  ") + what + (ok || more.isEmpty ? "" : "  [" + more + "]")); if !ok { bad += 1 }
    }
    static func spin(_ s: Double = 0.3) {
        let end = Date().addingTimeInterval(s)
        while Date() < end {
            if let e = NSApp.nextEvent(matching: .any, until: Date().addingTimeInterval(0.02), inMode: .default, dequeue: true) { NSApp.sendEvent(e) }
        }
    }
    static func open(_ text: String, over: Bool) -> (Box, NSWindow, NSView) {
        let box = Box(text), v = NSHostingView(rootView: Host(box: box, over: over))
        let w = KeyWindow(contentRect: NSRect(x: -4000, y: -4000, width: 200, height: 30), styleMask: [.borderless], backing: .buffered, defer: false)
        w.isReleasedWhenClosed = false; w.contentView = v; w.orderFrontRegardless(); spin()
        return (box, w, v)
    }
    static func click(_ w: NSWindow, _ p: NSPoint) {
        for t in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            NSApp.postEvent(NSEvent.mouseEvent(with: t, location: p, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: w.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!, atStart: false)
        }
        spin()
    }
    /// bright points in the far right end of the field, where only the X can be
    static func ink(_ v: NSView) -> Int {
        let r = v.bitmapImageRepForCachingDisplay(in: v.bounds)!; v.cacheDisplay(in: v.bounds, to: r)
        let k = r.pixelsWide / 200
        var n = 0
        for x in (174 * k)..<(194 * k) { for y in (8 * k)..<(22 * k) { if let c = r.colorAt(x: x, y: y), c.redComponent > 0.3 { n += 1 } } }
        return n
    }
    static func field(_ v: NSView) -> NSTextField? { (v as? NSTextField) ?? v.subviews.lazy.compactMap { field($0) }.first }
    static let cross = NSPoint(x: 184, y: 15)

    static func main() {
        NSApplication.shared.setActivationPolicy(.prohibited); NSApp.finishLaunching()

        let (_, _, away) = open("wis", over: false)
        check("pointer away: no X", ink(away) == 0, "\(ink(away))")
        let (_, _, empty) = open("", over: true)
        // the placeholder is short and at the left, so the right end of an empty field is bare
        check("empty field: no X", ink(empty) == 0, "\(ink(empty))")
        let (box, w, v) = open("wis", over: true)
        check("text and pointer over it: the X is at the right end", ink(v) > 0)
        let (long, _, lv) = open(String(repeating: "wide words ", count: 8), over: true)
        let end = field(lv).map { $0.convert($0.bounds, to: lv).maxX } ?? 999
        check("long text ends left of the X", end <= 174 && !long.text.isEmpty, "the text field ends at \(end)")
        click(w, cross)
        check("one click empties the field", box.text.isEmpty, box.text)
        check("the cursor stays in the field", w.firstResponder is NSTextView, "\(String(describing: w.firstResponder))")
        check("emptied: the X is gone", ink(v) == 0, "\(ink(v))")
        let (kept, w2, _) = open("wis", over: false)
        click(w2, cross)
        check("no X shown: a click there deletes nothing", kept.text == "wis", kept.text)

        print(bad == 0 ? "ALL PASS" : "\(bad) FAILED")
        exit(bad == 0 ? 0 : 1)
    }
}
