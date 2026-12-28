// Mac Cleaner (Mantra): Marko's own cleaner for the Mac. Marko, 12.12.2026: "clone one app I have on this computer, which is
// called CleanMyMac, and make my own Swift version." Same kinds of functions, own name, own look, own code.
// Everything removed goes to the Trash first; only Empty Trash and the Shredder delete for good, after a question.
import SwiftUI
import AppKit

let VERSION = 10
let APP_NAME = "Mac Cleaner (Mantra)"

enum Page: String, CaseIterable, Identifiable {
    case smart = "Smart Scan", junk = "System Junk", mail = "Mail Attachments", trash = "Trash Bins", privacy = "Privacy"
    case optimize = "Optimization", maintain = "Maintenance"
    case uninstall = "Uninstaller", updates = "Updater", ext = "Extensions"
    case lens = "Space Lens", large = "Large & Old Files", shred = "Shredder"
    var id: String { rawValue }
    var icon: String {
        switch self {
        case .smart: return "sparkles"; case .junk: return "internaldrive"; case .mail: return "envelope"; case .trash: return "trash"; case .privacy: return "hand.raised"
        case .optimize: return "slider.horizontal.3"; case .maintain: return "wrench.and.screwdriver"
        case .uninstall: return "app.badge.checkmark"; case .updates: return "arrow.triangle.2.circlepath"; case .ext: return "puzzlepiece.extension"
        case .lens: return "circle.grid.cross"; case .large: return "doc.badge.clock"; case .shred: return "scissors"
        }
    }
    static let sections: [(String, [Page])] = [("", [.smart]), ("Cleanup", [.junk, .mail, .trash, .privacy]), ("Speed", [.optimize, .maintain]),
                                               ("Applications", [.uninstall, .updates, .ext]), ("Files", [.lens, .large, .shred])]
}

final class Model: ObservableObject {
    /// every way to another page forgets the ticks: nothing ticked here can be removed from there
    @Published var page: Page = .smart { didSet { if page != oldValue { picked = []; message = "" } } }
    /// what is going on; empty when nothing is
    @Published private(set) var busy = ""
    @Published private(set) var canCancel = false
    @Published private(set) var working = false          // something is being removed or repaired: one at a time
    @Published var half: Set<Page> = []                  // stopped before the end: the list is not complete
    @Published var focus = ""                            // the group a page opens at
    let jobs = Jobs()
    @Published var groups: [Page: [Group]] = [:]
    @Published var large: [Item] = []
    @Published var apps: [Item] = []
    private var updates: [Update] = []
    @Published var picked: Set<URL> = []
    @Published var health = Sys.Health()
    @Published var programs: [Sys.Program] = []
    @Published var byMemory = false { didSet { programs = Sys.programs(procs, byMemory: byMemory) } }
    private var procs: [Sys.Proc] = []
    private var asking = false
    @Published var message = ""
    struct Done: Identifiable { let id = UUID(), at = Date(); let what: String, done: Int, bytes: Int64, failed: [String], notes: [String]
        var line: String {
            let time: String = at.formatted(date: .omitted, time: .standard)
            let size: String = bytes > 0 ? ", " + MacCleanerBytes(bytes) : ""
            return "\(time)  \(what): \(done) done\(size)"
        }
    }
    @Published var log: [Done] = []          // what was done since the app opened, newest first
    @Published var access = true             // Full Disk Access
    @Published var lensPath: URL = Disk.home
    @Published var lens: [Item] = []
    @Published var shredList: [URL] = []

    private func state() {
        busy = jobs.running.last?.what ?? ""
        canCancel = jobs.running.contains { $0.mayCancel }
        working = jobs.running.contains { !$0.mayCancel }
    }
    /// a removal or a repair: not to be stopped half way, and never two at once
    func bg(_ what: String, _ work: @escaping () -> Void) {
        let j = jobs.start(what, pages: ["work"], mayCancel: false); state()
        DispatchQueue.global(qos: .userInitiated).async { work(); DispatchQueue.main.async { self.jobs.end(j); self.state() } }
    }
    /// A scan. `work` gets its Stop and a door for its answers: `put(page) { ... }` runs on the main thread, and only while this
    /// is still the newest scan of that page.
    private func look(_ what: String, _ pages: [Page], _ work: @escaping (Stop, @escaping (Page, @escaping () -> Void) -> Void) -> Void) {
        let j = jobs.start(what, pages: Set(pages.map { $0.rawValue })); state()
        half.subtract(pages)
        let put: (Page, @escaping () -> Void) -> Void = { p, change in
            DispatchQueue.main.async { if self.jobs.mayWrite(j, p.rawValue) { change() } }
        }
        DispatchQueue.global(qos: .userInitiated).async {
            work(j.stop, put)
            DispatchQueue.main.async { self.jobs.end(j); self.state() }
        }
    }
    func cancel() {
        let pages = jobs.cancel().compactMap { Page(rawValue: $0) }
        half.formUnion(pages); state()
    }
    /// ticks are dropped only against a finished list, never against one that is still filling
    private func lookGroups(_ what: String, _ p: Page, _ work: @escaping (Stop, @escaping Disk.Arrive) -> [Group]) {
        look(what, [p]) { stop, put in
            let g = work(stop) { part in put(p) { self.groups[p] = part } }
            put(p) { self.groups[p] = g; if self.page == p { self.prune() } }
        }
    }
    func scan(_ p: Page) {
        switch p {
        case .junk: lookGroups("Looking for junk…", p) { Disk.junk(stop: $0, arrive: $1) }
        case .mail: lookGroups("Looking at Mail downloads…", p) { stop, _ in Disk.mail(stop: stop) }
        case .trash: lookGroups("Looking into the Trash…", p) { Disk.trash(stop: $0, arrive: $1) }
        case .privacy: lookGroups("Looking at lists, caches and history…", p) { Disk.privacy(stop: $0, arrive: $1) }
        case .ext: lookGroups("Listing extensions…", p) { Disk.extensions(stop: $0, arrive: $1) }
        case .updates:
            look("Asking GitHub and Homebrew…", [p]) { stop, put in
                let r = Updates.look(stop: stop) { part in put(p) { self.groups[p] = part } }
                put(p) { self.groups[p] = r.groups; self.updates = r.updates; if self.page == p { self.prune() } }
            }
        case .large:
            look("Looking for large files…", [p]) { stop, put in
                let l = Disk.large(stop: stop) { part in put(p) { self.large = part } }
                put(p) { self.large = l; if self.page == p { self.prune() } }
            }
        case .uninstall:
            look("Measuring applications…", [p]) { stop, put in
                let a = Disk.apps(stop: stop) { part in put(p) { self.apps = part } }
                put(p) { self.apps = a }
                let g = Disk.orphans(stop: stop)
                put(p) { self.groups[p] = g; if self.page == p { self.prune() } }
            }
        case .lens:
            let u = lensPath
            look("Measuring \(u.lastPathComponent)…", [p]) { stop, put in
                let l = Disk.children(u, stop: stop) { part in put(p) { self.lens = part } }
                put(p) { self.lens = l }
            }
        case .optimize: refreshProcs()
        case .smart:
            look("Smart Scan…", [.junk, .mail, .trash, .smart]) { stop, put in
                let d = DispatchGroup(), q = DispatchQueue.global(qos: .userInitiated)
                q.async(group: d) { let h = Sys.health(), a = Disk.fullAccess; put(.smart) { self.health = h; self.access = a } }
                q.async(group: d) { let g = Disk.mail(stop: stop); put(.mail) { self.groups[.mail] = g } }
                q.async(group: d) { let g = Disk.trash(stop: stop) { part in put(.trash) { self.groups[.trash] = part } }; put(.trash) { self.groups[.trash] = g } }
                let g = Disk.junk(stop: stop) { part in put(.junk) { self.groups[.junk] = part } }
                put(.junk) { self.groups[.junk] = g }
                d.wait()
                put(.smart) { self.prune() }
            }
        default: break
        }
    }
    func needsScan(_ p: Page) -> Bool {
        if jobs.running.contains(where: { $0.pages.contains(p.rawValue) }) { return false }
        switch p {
        case .junk, .mail, .trash, .privacy, .updates, .ext: return groups[p] == nil
        case .large: return large.isEmpty
        case .uninstall: return apps.isEmpty
        case .lens: return lens.isEmpty
        case .optimize: return true
        default: return false
        }
    }
    func go(_ p: Page, at group: String = "") {
        page = p; picked = []; message = ""; focus = group
        if needsScan(p) { scan(p) }
    }
    /// Space Lens: the old rows go at once, so nothing shown belongs to another folder
    func openLens(_ u: URL) { lensPath = u; lens = []; scan(.lens) }
    func refreshProcs() {
        if asking { return }
        asking = true
        DispatchQueue.global().async {
            let p = Sys.processes(), h = Sys.health()
            DispatchQueue.main.async { self.asking = false; self.procs = p; self.programs = Sys.programs(p, byMemory: self.byMemory); self.health = h }
        }
    }
    var smartGroups: [Group] { [Page.junk, .mail, .trash].flatMap { groups[$0] ?? [] } }
    func page(of group: Group) -> Page { [Page.junk, .mail, .trash].first { (groups[$0] ?? []).contains { $0.id == group.id } } ?? .junk }
    /// the things on this page that can carry a tick
    var onPage: [Item] { page == .large ? large : (groups[page] ?? []).flatMap { $0.items } }
    func prune() { picked = Disk.still(picked, in: onPage) }
    func denied(_ p: Page) -> Bool { (groups[p] ?? []).contains { $0.denied } }
    func openAccess() { NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles")!) }
    func total(_ p: Page) -> Int64 { (groups[p] ?? []).reduce(0) { $0 + $1.total } }

    func ask(_ title: String, _ text: String, _ button: String) -> Bool {
        let a = NSAlert(); a.messageText = title; a.informativeText = text; a.alertStyle = .warning
        a.addButton(withTitle: button); a.addButton(withTitle: "Cancel")
        return a.runModal() == .alertFirstButtonReturn
    }
    func report(_ what: String, _ r: Disk.Result) {
        log.insert(Done(what: what, done: r.done, bytes: r.bytes, failed: r.failed, notes: r.notes), at: 0)
        message = "\(what): \(r.done) done" + (r.bytes > 0 ? ", " + bytes(r.bytes) : "") + (r.failed.isEmpty ? "." : ", \(r.failed.count) not. Every reason is in the list of what was done.")
    }
    func trashPicked(then p: Page) {
        guard !working else { return }
        prune()
        let u = Array(picked); guard !u.isEmpty else { return }
        let held = onPage.filter { picked.contains($0.url) && !$0.hold.isEmpty }
        let warn = held.isEmpty ? "" : "\n\nLook again at these:\n" + held.prefix(12).map { "\($0.name): \($0.hold)" }.joined(separator: "\n") + (held.count > 12 ? "\nand \(held.count - 12) more" : "")
        guard ask("Move \(u.count) item\(u.count == 1 ? "" : "s") to the Trash?", "They can be put back from the Trash until it is emptied." + warn, "Move to Trash") else { return }
        bg("Moving to the Trash…") { let r = Disk.toTrash(u); DispatchQueue.main.async { self.picked.subtract(u); self.report("Moved to the Trash", r); self.scan(p) } }
    }
    /// Privacy: a browser that is open quits first, or nothing of this happens
    func clearPicked() {
        guard !working else { return }
        prune()
        let items = onPage.filter { picked.contains($0.url) }; guard !items.isEmpty else { return }
        func go() {
            let look = items.filter { $0.hold.contains("look first") || $0.title.hasPrefix("History") }
            let warn = look.isEmpty ? "" : "\n\nLook again at these:\n" + look.prefix(12).map { $0.name }.joined(separator: "\n") + (look.count > 12 ? "\nand \(look.count - 12) more" : "")
            let q = Disk.quickLook, text = Disk.clearText(quickLook: items.contains { $0.url == q }, others: items.contains { $0.url != q })
            guard ask("Clear \(items.count) item\(items.count == 1 ? "" : "s")?", text + " Cookies, passwords and bookmarks stay." + warn, "Clear") else { return }
            bg("Clearing…") { let r = Disk.clear(items); DispatchQueue.main.async { self.picked.subtract(items.map { $0.url }); self.report("Privacy", r); self.scan(.privacy) } }
        }
        var open: [Disk.Browser] = []
        bg("Looking which browsers are open…") {
            open = Disk.openBrowsers(items)
            DispatchQueue.main.async { self.quitBrowsers(open, then: go) }
        }
    }
    private func quitBrowsers(_ list: [Disk.Browser], then go: @escaping () -> Void) {
        if list.isEmpty { go(); return }
        let names = list.map { $0.name }.joined(separator: ", ")
        guard ask("\(names) \(list.count == 1 ? "is" : "are") open", "A browser has to be closed before its cache or history can go. All its windows close. Finish what you are writing in it first.", "Quit \(list.count == 1 ? "it" : "them")") else { return }
        func apps() -> [NSRunningApplication] { NSWorkspace.shared.runningApplications.filter { a in !a.isTerminated && list.contains { $0.bundle == a.bundleIdentifier } } }
        apps().forEach { $0.terminate() }
        let j = jobs.start("Waiting for \(names) to quit…", pages: ["quit"], mayCancel: false); state()
        func wait(_ k: Int) {
            if apps().isEmpty { jobs.end(j); state(); go() }
            else if k == 0 { jobs.end(j); state(); report("Privacy", Disk.Result(failed: [names + " did not quit; nothing was cleared"])) }
            else { DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { wait(k - 1) } }
        }
        wait(40)
    }
    func updatePicked() {
        guard !working else { return }
        prune()
        let u = updates.filter { picked.contains($0.url) }; guard !u.isEmpty else { return }
        let old = u.contains { if case .mantra = $0.source { return true }; return false } ? "\n\nThe old version of a Mantra app goes to the Trash." : ""
        guard ask("Update \(u.count) app\(u.count == 1 ? "" : "s")?", u.prefix(20).map { "\($0.name): \($0.have) → \($0.new)" }.joined(separator: "\n") + (u.count > 20 ? "\nand \(u.count - 20) more" : "") + old, "Update") else { return }
        bg("Updating \(u.count == 1 ? u[0].name : "\(u.count) apps")…") { let r = Updates.run(u); DispatchQueue.main.async { self.picked = []; self.report("Updated", r); self.scan(.updates) } }
    }
    /// one row of Space Lens
    func trashFromLens(_ i: Item) {
        guard !working, Disk.lensMayTrash(i.url), ask("Move \(i.name) to the Trash?", "\(i.url.path.replacingOccurrences(of: Disk.home.path, with: "~"))\n\(bytes(i.size))\n\nIt can be put back from the Trash until it is emptied.", "Move to Trash") else { return }
        bg("Moving to the Trash…") {
            let r = Disk.toTrash([i.url])
            DispatchQueue.main.async {
                self.report("Moved to the Trash", r)
                if self.lensPath == i.url.deletingLastPathComponent() || self.lens.contains(where: { $0.url == i.url }) { self.scan(.lens) }
            }
        }
    }
    func emptyTrash() {
        guard !working else { return }
        let items = (groups[.trash] ?? []).flatMap { $0.items.map { $0.url } }; guard !items.isEmpty else { return }
        guard ask("Empty the Trash?", "\(items.count) items, \(bytes(total(.trash))). They are deleted for good and cannot be put back.", "Empty Trash") else { return }
        bg("Emptying the Trash…") { let r = Disk.emptyTrash(items); DispatchQueue.main.async { self.report("Deleted from the Trash", r); self.scan(.trash) } }
    }
    func uninstall(_ app: Item) {
        guard !working else { return }
        var twin: URL?, left: [Item] = []
        bg("Looking for what \(app.name) left…") {
            twin = Disk.twin(of: app.url)
            if twin == nil { left = Disk.leftovers(of: app.url) }
            DispatchQueue.main.async { self.uninstall(app, twin: twin, left: left) }
        }
    }
    private func uninstall(_ app: Item, twin: URL?, left: [Item]) {
        let id = Bundle(url: app.url)?.bundleIdentifier
        func open() -> [NSRunningApplication] {
            NSWorkspace.shared.runningApplications.filter { !$0.isTerminated && ((id != nil && $0.bundleIdentifier == id) || $0.bundleURL?.standardizedFileURL.path == app.url.standardizedFileURL.path) }
        }
        let list = ([app.url] + left.map { $0.url }).map { $0.path.replacingOccurrences(of: Disk.home.path, with: "~") }.joined(separator: "\n")
        let running = open()
        if !running.isEmpty {
            guard ask("\(app.name) is open", "It has to quit before it can be uninstalled. It may ask you to save your work.", "Quit it") else { return }
            running.forEach { $0.terminate() }
        }
        func go() {
            guard ask("Uninstall \(app.name)?", "These go to the Trash:\n\n" + list + (twin == nil ? "" : "\n\nAnother copy is at \(twin!.path), so its settings in the Library stay."), "Uninstall") else { return }
            bg("Uninstalling…") {
                let r = Disk.uninstall(app.url, leftovers: left)
                DispatchQueue.main.async { self.report("Uninstalled \(app.name)", r); self.scan(.uninstall) }
            }
        }
        if running.isEmpty { go(); return }
        let j = jobs.start("Waiting for \(app.name) to quit…", pages: ["quit"], mayCancel: false); state()
        func over() { jobs.end(j); state() }
        func wait(_ k: Int) {
            if open().isEmpty { over(); go() }
            else if k == 0 { over(); report("Uninstall \(app.name)", Disk.Result(failed: [app.name + " is still open; nothing was removed"])) }
            else { DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { wait(k - 1) } }
        }
        wait(40)
    }
    func shred() {
        let u = shredList; guard !working, !u.isEmpty else { return }
        let warn = u.compactMap { f in Disk.shredWarning(f).map { f.lastPathComponent + " " + $0 } }
        guard ask("Shred \(u.count) file\(u.count == 1 ? "" : "s")?", "They are overwritten once and deleted. They do not go to the Trash and cannot be put back." + (warn.isEmpty ? "" : "\n\n" + warn.joined(separator: "\n")), "Shred") else { return }
        bg("Shredding…") { let r = Disk.shred(u); DispatchQueue.main.async { self.shredList.removeAll { u.contains($0) }; self.report("Shredded", r) } }
    }
    func quit(_ p: Sys.Proc) {
        guard p.mayQuit, ask("Quit \(p.name)?", "Unsaved work in it may be lost.", "Quit"), Sys.same(p) else { return }
        if let a = NSRunningApplication(processIdentifier: p.id) { a.terminate() } else { kill(p.id, SIGTERM) }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { self.refreshProcs() }
    }
    func quit(_ g: Sys.Program) {
        if !g.isApp { if let p = g.procs.first { quit(p) }; return }
        let apps = NSWorkspace.shared.runningApplications.filter { $0.bundleURL?.path == g.id && $0.processIdentifier != getpid() }
        if apps.isEmpty { if let p = g.procs.first(where: { $0.mayQuit }) { quit(p) }; return }
        guard g.mayQuit, ask("Quit \(g.name)?", "It quits with all its helpers. It may ask you to save your work.", "Quit") else { return }
        apps.forEach { $0.terminate() }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { self.refreshProcs() }
    }
    func maintain(_ title: String, _ cmd: String, admin: Bool, question: String?) {
        guard !working else { return }
        if let question, !ask(title + "?", question, "Run") { return }
        bg(title + "…") {
            let r = admin ? Sys.run("/usr/bin/osascript", ["-e", "do shell script \"\(cmd)\" with administrator privileges"]) : Sys.run("/bin/zsh", ["-c", cmd])
            let out = r.out.trimmingCharacters(in: .whitespacesAndNewlines)
            DispatchQueue.main.async {
                self.report(title, Disk.Result(done: r.status == 0 ? 1 : 0, failed: r.status == 0 ? [] : [out.isEmpty ? "stopped with number \(r.status)" : out], notes: r.status == 0 && !out.isEmpty ? [String(out.prefix(2000))] : []))
            }
        }
    }
}

/// `bytes` is also the name of a number in Done
func MacCleanerBytes(_ n: Int64) -> String { bytes(n) }

/// the tokens of the Mantra Production design guide (COPPER, kit/mantra.css); no other colour in this app
struct C {
    static func hex(_ v: UInt32) -> Color { Color(red: Double(v >> 16 & 255) / 255, green: Double(v >> 8 & 255) / 255, blue: Double(v & 255) / 255) }
    static let bg = hex(0x171411), side = hex(0x1e1a16), card = hex(0x1e1a16), raised = hex(0x28221c), line = hex(0x3b3229)
    static let ink = hex(0xf3ecdf), dim = hex(0xa5998a), faint = hex(0x7d7266)
    static let acc = hex(0xe9853b), acc2 = hex(0xffb56b), deep = hex(0xb65a1f), er = hex(0xff6f5b), on = hex(0x33D17A)
}

/// round buttons: one filled with copper per page, the others quiet
struct Pill: ButtonStyle {
    var main = false, small = false, color = C.acc
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration c: Configuration) -> some View {
        c.label.font(.system(size: small ? 11 : 13, weight: main ? .semibold : .regular)).lineLimit(1).fixedSize()
            .foregroundStyle(main ? C.bg : C.ink)
            .padding(.horizontal, small ? 10 : 15).padding(.vertical, small ? 4 : 7)
            .background(main ? color : Color.clear, in: Capsule())
            .overlay(Capsule().strokeBorder(main ? color : C.line, lineWidth: 1))
            .contentShape(Capsule()).opacity(enabled ? (c.isPressed ? 0.7 : 1) : 0.4)
    }
}
/// a choice is words, the chosen one copper and underlined
struct Words<T: Hashable>: View {
    let options: [(String, T)]
    @Binding var choice: T
    var body: some View {
        HStack(spacing: 14) {
            ForEach(options, id: \.1) { o in
                let here = o.1 == choice
                Button { choice = o.1 } label: { Text(o.0).font(.system(size: 12)).underline(here).foregroundStyle(here ? C.acc2 : C.dim).contentShape(Rectangle()) }
                    .buttonStyle(.plain).accessibilityAddTraits(here ? .isSelected : [])
            }
        }
    }
}
struct Caps: View {
    let text: String
    init(_ t: String) { text = t }
    var body: some View { Text(text.uppercased()).font(.system(size: 10, weight: .semibold, design: .monospaced)).tracking(1.8).foregroundStyle(C.dim) }
}
/// the round tick: a real check box for VoiceOver and for the Macro Recorder. On is green, off is white.
struct Tick: View {
    let name: String
    @Binding var on: Bool
    var body: some View {
        Button { on.toggle() } label: {
            Image(systemName: on ? "checkmark.circle.fill" : "circle").font(.system(size: 15)).foregroundStyle(on ? C.on : C.ink).frame(width: 22, height: 22).contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityRepresentation { Toggle("Tick " + name, isOn: $on).toggleStyle(.checkbox) }
    }
}
/// the honeycomb of the guide, barely there
struct Honeycomb: View {
    var body: some View {
        Canvas { c, size in
            let w: CGFloat = 84, h: CGFloat = 150
            var p = Path()
            var y: CGFloat = 0
            while y < size.height {
                var x: CGFloat = 0
                while x < size.width {
                    p.addLines([CGPoint(x: x + 42, y: y + 99), CGPoint(x: x, y: y + 75), CGPoint(x: x, y: y + 24), CGPoint(x: x + 42, y: y), CGPoint(x: x + 84, y: y + 24), CGPoint(x: x + 84, y: y + 75), CGPoint(x: x + 42, y: y + 99), CGPoint(x: x + 42, y: y + 150)])
                    x += w
                }
                y += h
            }
            c.stroke(p, with: .color(C.acc.opacity(0.06)), lineWidth: 1)
        }.allowsHitTesting(false).accessibilityHidden(true)
    }
}
extension View {
    func card() -> some View {
        background(C.card, in: RoundedRectangle(cornerRadius: 18)).overlay(RoundedRectangle(cornerRadius: 18).strokeBorder(C.line, lineWidth: 1).allowsHitTesting(false))
            .background(RoundedRectangle(cornerRadius: 18).fill(C.bg).shadow(color: C.acc.opacity(0.10), radius: 16, y: 8))
    }
}

struct Root: View {
    @StateObject var m = Model()
    @Environment(\.openWindow) private var openWindow
    @State private var update = ""   // the updater's short line, beside the version
    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Text("MAC CLEANER").font(.system(size: 12, weight: .semibold)).tracking(3).foregroundStyle(C.acc2); Button { Updater.checkAtStart(delay: 0, manual: true) } label: { Text("v\(VERSION)").font(.system(size: 11)).foregroundStyle(C.dim).contentShape(Rectangle()) }
                    .buttonStyle(.plain).help("Check for an update")
                if !update.isEmpty { Text(update).font(.system(size: 11)).foregroundStyle(C.dim) }
                if let t = Disk.testHome { Text("TEST HOME " + t).font(.system(size: 11, weight: .semibold)).foregroundStyle(C.er) }
                if !m.busy.isEmpty { ProgressView().controlSize(.small); Text(m.busy).font(.system(size: 12)).foregroundStyle(C.dim) }
                if m.canCancel { Button("Cancel") { m.cancel() }.buttonStyle(Pill(small: true)).keyboardShortcut(.cancelAction) }
                Spacer()
                GearButton { MonitorSwitch(); Button("Check for an update") { Updater.checkAtStart(delay: 0, manual: true) } }
                QuitX()
            }.padding(.horizontal, 12).padding(.vertical, 7)
            HStack(spacing: 0) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 2) {
                        ForEach(Page.sections, id: \.0) { s in
                            if !s.0.isEmpty { Caps(s.0).padding(.leading, 10).padding(.top, 12).padding(.bottom, 2) }
                            ForEach(s.1) { p in
                                Button { m.go(p) } label: {
                                    HStack(spacing: 9) { Image(systemName: p.icon).fontWeight(.light).frame(width: 20); Text(p.rawValue).underline(m.page == p); Spacer() }
                                        .font(.system(size: 13)).foregroundStyle(m.page == p ? C.acc2 : C.dim).padding(.horizontal, 10).padding(.vertical, 7).contentShape(Rectangle())
                                }.buttonStyle(.plain).accessibilityAddTraits(m.page == p ? .isSelected : [])
                            }
                        }
                    }.padding(8)
                }.frame(width: 210).background(C.side)
                VStack(alignment: .leading, spacing: 0) {
                    detail.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    if !m.message.isEmpty || !m.log.isEmpty {
                        HStack { Text(m.message).font(.system(size: 12)).foregroundStyle(C.dim); Spacer(); if !m.log.isEmpty { DoneButton(m: m) } }
                            .padding(10).frame(maxWidth: .infinity, alignment: .leading).background(C.side)
                    }
                }
            }
        }
        .background { ZStack { C.bg; Honeycomb() } }.foregroundStyle(C.ink).tint(C.acc).preferredColorScheme(.dark).frame(minWidth: 980, minHeight: 640)
        .onAppear { Updater.onStatus = { update = $0 } }
        .onAppear {
            MenuMonitor.openWindow = { openWindow(id: "main") }
            DispatchQueue.global().async { let h = Sys.health(), a = Disk.fullAccess; DispatchQueue.main.async { m.health = h; m.access = a } }
        }
    }
    @ViewBuilder var detail: some View {
        switch m.page {
        case .smart: Smart(m: m)
        case .junk: Groups(m: m, page: .junk, action: "Move to Trash") { m.trashPicked(then: .junk) }
        case .mail: Groups(m: m, page: .mail, action: "Move to Trash") { m.trashPicked(then: .mail) }
        case .trash: Groups(m: m, page: .trash, action: "Empty Trash", pick: false) { m.emptyTrash() }
        case .privacy: Groups(m: m, page: .privacy, action: "Clear") { m.clearPicked() }
        case .updates: Groups(m: m, page: .updates, action: "Update") { m.updatePicked() }
        case .ext: Groups(m: m, page: .ext, action: "Move to Trash") { m.trashPicked(then: .ext) }
        case .optimize: Optimize(m: m)
        case .maintain: Maintain(m: m)
        case .uninstall: Apps(m: m)
        case .lens: Lens(m: m)
        case .large: Large(m: m)
        case .shred: Shred(m: m)
        }
    }
}

struct Head: View {
    let title: String, sub: String
    var body: some View { VStack(alignment: .leading, spacing: 4) { Text(title).font(.system(size: 34, weight: .thin)).tracking(-0.8); Text(sub).font(.system(size: 13)).foregroundStyle(C.dim) }.padding(.bottom, 12) }
}

/// everything done since the app opened, with every failure in full
struct DoneButton: View {
    @ObservedObject var m: Model
    @State private var shown = false
    var body: some View {
        Button("What was done (\(m.log.count))") { shown.toggle() }.buttonStyle(Pill(small: true))
            .popover(isPresented: $shown, arrowEdge: .top) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        ForEach(m.log) { d in
                            VStack(alignment: .leading, spacing: 3) {
                                Text(d.line).font(.system(size: 12, weight: .semibold))
                                ForEach(d.failed, id: \.self) { (f: String) in Text("Not done: " + f).font(.system(size: 12)).foregroundStyle(C.er) }
                                ForEach(d.notes, id: \.self) { (n: String) in Text(n).font(.system(size: 12)).foregroundStyle(Color.secondary) }
                            }.frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }.textSelection(.enabled).padding(14)
                }.frame(width: 520, height: 320)
            }
    }
}

struct AccessLine: View {
    @ObservedObject var m: Model
    let text: String
    var body: some View {
        HStack { Image(systemName: "lock.shield"); Text(text).font(.system(size: 12)); Spacer(); Button("Open Full Disk Access") { m.openAccess() }.buttonStyle(Pill(small: true)) }
            .foregroundStyle(C.acc2).padding(10).background(C.raised, in: RoundedRectangle(cornerRadius: 10))
    }
}

struct Row: View {
    @ObservedObject var m: Model
    let item: Item, pick: Bool
    var max: Int64 = 0, sized = true
    var body: some View {
        HStack(spacing: 10) {
            if pick {
                Tick(name: item.name, on: Binding(get: { m.picked.contains(item.url) }, set: { if $0 { m.picked.insert(item.url) } else { m.picked.remove(item.url) } }))
            }
            Image(nsImage: NSWorkspace.shared.icon(forFile: item.url.path)).resizable().frame(width: 18, height: 18)
            VStack(alignment: .leading, spacing: 1) {
                Text(item.name).font(.system(size: 13)).lineLimit(1)
                Text(item.note.isEmpty ? item.url.deletingLastPathComponent().path.replacingOccurrences(of: Disk.home.path, with: "~") : item.note).font(.system(size: 11)).foregroundStyle(C.dim).lineLimit(1)
            }
            if !item.hold.isEmpty { Text(item.hold).font(.system(size: 11)).foregroundStyle(C.acc2).lineLimit(1) }
            Spacer()
            if max > 0 { GeometryReader { g in RoundedRectangle(cornerRadius: 2).fill(C.acc.opacity(0.6)).frame(width: Swift.max(2, g.size.width * CGFloat(item.size) / CGFloat(max))) }.frame(width: 140, height: 6) }
            if sized { Text(bytes(item.size)).font(.system(size: 12).monospacedDigit()).foregroundStyle(C.dim).frame(width: 80, alignment: .trailing) }
            Button { NSWorkspace.shared.activateFileViewerSelecting([item.url]) } label: { Image(systemName: "magnifyingglass").fontWeight(.light) }
                .buttonStyle(.plain).foregroundStyle(C.dim).help("Show in Finder").accessibilityLabel("Show \(item.name) in Finder")
        }.padding(.vertical, 4)
    }
}

struct HalfLine: View {
    @ObservedObject var m: Model
    let page: Page
    var body: some View {
        if m.half.contains(page) { Text("Stopped before the end: this list is not complete.").font(.system(size: 12)).foregroundStyle(C.acc2).padding(.bottom, 8) }
    }
}

struct GroupCard: View {
    @ObservedObject var m: Model
    let g: Group, pick: Bool
    var counted = false      // apps are counted, files are weighed
    var sum: String { if counted { return "\(g.items.count)" }; return g.denied && g.total == 0 ? "needs Full Disk Access" : bytes(g.total) }
    var body: some View {
        LazyVStack(alignment: .leading, spacing: 2) {
            HStack { Text(g.title).font(.system(size: 16, weight: .medium)); Spacer(); Text(sum).font(.system(size: 13).monospacedDigit()).foregroundStyle(C.acc2) }
            Text(g.hint).font(.system(size: 11)).foregroundStyle(C.dim).padding(.bottom, 4)
            if g.denied { AccessLine(m: m, text: "macOS does not let this app look in here.") }
            else if g.items.isEmpty { Text("Nothing here.").font(.system(size: 12)).foregroundStyle(C.dim) }
            ForEach(g.items) { i in Row(m: m, item: i, pick: pick && !i.locked, sized: !counted) }
            if g.id == "store", !g.items.isEmpty { Button("Open the App Store") { NSWorkspace.shared.open(URL(string: "macappstore://showUpdatesPage")!) }.buttonStyle(Pill(small: true)).padding(.top, 6) }
        }.padding(16).card()
    }
}

struct Groups: View {
    @ObservedObject var m: Model
    let page: Page, action: String
    var pick = true
    let run: () -> Void
    func sub(_ gs: [Group]) -> String {
        if gs.isEmpty { return "Not looked yet." }
        if page == .updates {
            let i = gs.filter { $0.id != "store" }.flatMap { $0.items }, now = i.filter { !$0.locked }.count
            return i.isEmpty ? "No newer version found." : "\(i.count) with a newer version, \(now) can be updated now. An open app is left alone."
        }
        let n = m.total(page)
        if n == 0 && m.denied(page) { return "Cannot be read yet." }
        guard pick else { return bytes(n) + " found." }
        if page == .ext { return bytes(n) + " found. Tick what may go." }
        let v = Disk.verdict(gs)
        return "\(bytes(v.can)) can go, \(bytes(v.safe)) of it safe: that is what Tick all takes."
    }
    var body: some View {
        let gs = m.groups[page] ?? []
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top) {
                Head(title: page.rawValue, sub: sub(gs))
                Spacer()
                Button("Scan again") { m.scan(page) }.buttonStyle(Pill())
                if pick { Button("Tick all") { m.picked = Disk.tickAll(gs) }.buttonStyle(Pill()).help(page == .updates ? "Leaves out what is open or cannot be updated from here" : "Leaves out what is in use, models, and what is not a known cache") }
                Button(action + (pick && !m.picked.isEmpty ? " (\(m.picked.count))" : ""), action: run).buttonStyle(Pill(main: true)).disabled(m.working || (pick ? m.picked.isEmpty : m.total(page) == 0))
            }
            HalfLine(m: m, page: page)
            ScrollViewReader { r in
                ScrollView { LazyVStack(alignment: .leading, spacing: 16) { ForEach(gs) { g in GroupCard(m: m, g: g, pick: pick, counted: page == .updates).id(g.id) } }.padding(.bottom, 24) }
                    .onAppear { if !m.focus.isEmpty { let f = m.focus; m.focus = ""; DispatchQueue.main.async { r.scrollTo(f, anchor: .top) } } }
            }
        }.padding(22).id(page)
    }
}

struct Smart: View {
    @ObservedObject var m: Model
    func found(_ p: Page) -> String {
        guard let g = m.groups[p] else { return "not looked yet" }
        let n = Disk.verdict(g).safe
        return n == 0 && m.denied(p) ? "needs access" : bytes(n)
    }
    func tile(_ t: String, _ v: String, _ s: String) -> some View {
        VStack(alignment: .leading, spacing: 4) { Caps(t); Text(v).font(.system(size: 26, weight: .thin)).lineLimit(1).minimumScaleFactor(0.7); Text(s).font(.system(size: 11)).foregroundStyle(C.dim) }
            .frame(maxWidth: .infinity, alignment: .leading).frame(maxHeight: .infinity, alignment: .top).padding(16).card()
    }
    var body: some View {
        let h = m.health, v = Disk.verdict(m.smartGroups)
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .top) {
                Head(title: "Smart Scan", sub: "One look at the whole Mac: what can go, and how it is doing.")
                Spacer()
                Button("Scan") { m.scan(.smart) }.buttonStyle(Pill(main: true))
            }
            HalfLine(m: m, page: .junk)
            if let top = v.biggest {
                HStack(alignment: .firstTextBaseline, spacing: 16) {
                    Text("\(bytes(v.can)) can go, \(bytes(v.safe)) of it safe.").font(.system(size: 22, weight: .light)).foregroundStyle(C.acc2)
                    Button("Review \(top.title)") { m.go(m.page(of: top), at: top.id) }.buttonStyle(Pill())
                }
            }
            if !m.access { AccessLine(m: m, text: "Without Full Disk Access the Trash, Mail and some folders cannot be read, so the numbers are too small.") }
            HStack(spacing: 14) {
                tile("Disk", bytes(h.diskFree) + " free", "of " + bytes(h.diskTotal))
                tile("Memory", "\(h.memFreePct)% free", memory(h.memTotal) + " installed, swap used " + memory(h.swapUsed))
                tile("Load", h.load, "programs waiting for the processor (under \(ProcessInfo.processInfo.activeProcessorCount) is calm)")
                tile("Awake for", h.uptime, "a restart clears memory and swap")
            }.fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 14) {
                ForEach([Page.junk, .mail, .trash]) { p in
                    Button { m.go(p) } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            HStack { Image(systemName: p.icon); Text(p.rawValue).font(.system(size: 13, weight: .medium)); Spacer() }
                            Text(found(p)).font(.system(size: 26, weight: .thin)).foregroundStyle(m.groups[p] == nil ? C.dim : C.acc2)
                            Text(m.groups[p] == nil ? "open and look" : "safe to go; open to see all").font(.system(size: 11)).foregroundStyle(C.dim)
                        }.frame(maxWidth: .infinity, alignment: .leading).padding(16).card().contentShape(Rectangle())
                    }.buttonStyle(.plain)
                }
            }
            Text("Nothing is removed by the scan. Each page lists what it found; you tick and decide.").font(.system(size: 12)).foregroundStyle(C.dim)
            Spacer()
        }.padding(22)
    }
}

struct Optimize: View {
    @ObservedObject var m: Model
    @State private var open: Set<String> = []
    let timer = Timer.publish(every: 4, on: .main, in: .common).autoconnect()
    func numbers(_ cpu: Double, _ mem: Int64) -> some View {
        HStack {
            Text(String(format: "%.0f %%", cpu)).foregroundStyle(cpu > 80 ? C.acc2 : C.dim).frame(width: 90, alignment: .trailing)
            Text(bytes(mem)).foregroundStyle(C.dim).frame(width: 90, alignment: .trailing)
        }.font(.system(size: 12).monospacedDigit())
    }
    func line(_ g: Sys.Program) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 1) {
                Text(g.name).font(.system(size: 13)).lineLimit(1)
                Text(g.isApp ? g.id : (g.procs.count == 1 ? g.procs[0].path : "several programs of this name")).font(.system(size: 10)).foregroundStyle(C.dim).lineLimit(1).truncationMode(.middle)
            }
            if g.procs.count > 1 {
                Button(open.contains(g.id) ? "hide" : "\(g.procs.count) processes") { if open.remove(g.id) == nil { open.insert(g.id) } }
                    .buttonStyle(.plain).font(.system(size: 11)).foregroundStyle(C.acc2).fixedSize().accessibilityLabel("Processes of " + g.name)
            }
            Spacer()
            numbers(g.cpu, g.mem)
            ZStack { if g.mayQuit { Button("Quit") { m.quit(g) }.buttonStyle(Pill(small: true)).accessibilityLabel("Quit " + g.name) } else if g.procs.count == 1 || g.isApp { Text("system").font(.system(size: 11)).foregroundStyle(C.dim) } }.frame(width: 64)
        }.padding(.vertical, 5)
    }
    func child(_ p: Sys.Proc, loose: Bool) -> some View {
        HStack {
            Text("\(p.name)  \(String(p.id))").font(.system(size: 11)).foregroundStyle(C.dim).lineLimit(1).padding(.leading, 22)
            Spacer()
            numbers(p.cpu, p.mem)
            ZStack { if loose && p.mayQuit { Button("Quit") { m.quit(p) }.buttonStyle(Pill(small: true)) } }.frame(width: 64)
        }.padding(.vertical, 2)
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Head(title: "Optimization", sub: "What is using the processor and the memory right now, each application with its helpers. Load \(m.health.load), memory \(m.health.memFreePct)% free.")
            HStack(spacing: 14) { Caps("Sort by"); Words(options: [("processor", false), ("memory", true)], choice: $m.byMemory) }.padding(.bottom, 8)
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(m.programs.prefix(80)) { g in
                        line(g)
                        if open.contains(g.id) { ForEach(g.procs) { p in child(p, loose: !g.isApp) } }
                        Divider().overlay(C.line)
                    }
                }
            }
            Text("Memory of helpers is added up; what they share counts more than once. Programs that start by themselves are under Extensions; Clean Start (Mantra) switches them on and off.").font(.system(size: 11)).foregroundStyle(C.dim).padding(.top, 8)
        }.padding(22).onReceive(timer) { _ in if m.page == .optimize { m.refreshProcs() } }
    }
}

struct Maintain: View {
    @ObservedObject var m: Model
    let tasks: [(String, String, String, Bool)] = [
        ("Flush the DNS cache", "Forgets remembered site addresses; helps when a site will not open.", "dscacheutil -flushcache; killall -HUP mDNSResponder", true),
        ("Free up memory", "Asks macOS to give back memory it holds for files (purge).", "purge", true),
        ("Rebuild the Spotlight index", "Search is rebuilt from nothing; it takes a while and uses the processor.", "mdutil -E /", true),
        ("Rebuild Launch Services", "Repairs 'Open With' lists and wrong app icons.", "", false),
        ("Restart the Dock and Finder", "Clears a stuck Dock, desktop or menu bar.", "killall Dock; killall Finder", false),
        ("Thin Time Machine local snapshots", "Gives back space held by local snapshots.", "tmutil thinlocalsnapshots / 20000000000 4", true)
    ]
    static let questions = [
        "Rebuild the Spotlight index": "Search finds little until the index is built again. That can take hours and keeps the processor busy.",
        "Restart the Dock and Finder": "Finder windows close, and a copy that Finder is making stops."
    ]
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Head(title: "Maintenance", sub: "Standard repairs macOS has built in. Those marked with a lock ask for your Mac password.")
            ForEach(tasks, id: \.0) { t in
                HStack {
                    VStack(alignment: .leading, spacing: 2) { HStack(spacing: 6) { Text(t.0).font(.system(size: 14, weight: .medium)); if t.3 { Image(systemName: "lock").font(.system(size: 10)).foregroundStyle(C.dim) } }; Text(t.1).font(.system(size: 12)).foregroundStyle(C.dim) }
                    Spacer()
                    Button("Run") {
                        let cmd = t.2.isEmpty ? Sys.launchServicesCommand(help: Sys.run(Sys.lsregister, ["-h"]).out) : t.2
                        m.maintain(t.0, cmd, admin: t.3, question: Maintain.questions[t.0])
                    }.buttonStyle(Pill()).disabled(m.working).accessibilityLabel("Run: " + t.0)
                }.padding(14).card().padding(.bottom, 12)
            }
            Spacer()
        }.padding(22)
    }
}

struct Apps: View {
    @ObservedObject var m: Model
    @State private var q = ""
    @State private var left = false
    var body: some View {
        let list = m.apps.filter { q.isEmpty || $0.name.localizedCaseInsensitiveContains(q) }
        let gs = m.groups[.uninstall] ?? []
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top) {
                Head(title: "Uninstaller", sub: left ? "What apps left in the Library that are not on this Mac any more." : "\(m.apps.count) applications, \(bytes(m.apps.reduce(0) { $0 + $1.size })). Uninstall also takes what the app left in the Library.")
                Spacer()
                Button("Scan again") { m.scan(.uninstall) }.buttonStyle(Pill())
                if left { Button("Move to Trash" + (m.picked.isEmpty ? "" : " (\(m.picked.count))")) { m.trashPicked(then: .uninstall) }.buttonStyle(Pill(main: true)).disabled(m.working || m.picked.isEmpty) }
            }
            HStack(spacing: 20) {
                Words(options: [("applications", false), ("leftovers", true)], choice: $left)
                Spacer()
                if !left {
                    ClearField("Search", text: $q).frame(width: 200)
                        .background(C.side, in: Capsule()).overlay(Capsule().strokeBorder(C.line, lineWidth: 1).allowsHitTesting(false))
                }
            }.padding(.bottom, 10)
            HalfLine(m: m, page: .uninstall)
            if left {
                if gs.isEmpty { Text("Still looking.").font(.system(size: 13)).foregroundStyle(C.dim) }
                ScrollView { VStack(spacing: 0) { ForEach(gs) { g in GroupCard(m: m, g: g, pick: true) } }.padding(.bottom, 24) }
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(list) { a in
                            HStack { Row(m: m, item: a, pick: false, max: m.apps.first?.size ?? 0); Button("Uninstall") { m.uninstall(a) }.buttonStyle(Pill(small: true)).disabled(m.working).accessibilityLabel("Uninstall " + a.name) }
                            Divider().overlay(C.line)
                        }
                    }
                }
            }
        }.padding(22).onChange(of: left) { m.picked = [] }
    }
}

/// how much of the whole disk this folder takes, its largest things as parts of the ring
struct DiskRing: View {
    let items: [Item], disk: Int64
    static func shade(_ i: Int) -> Color { i < 6 ? C.acc2.opacity(1 - Double(i) * 0.14) : C.deep.opacity(0.45) }
    var parts: [Int64] {
        let top = items.prefix(6).map { $0.size }
        return top + [items.dropFirst(6).reduce(0) { $0 + $1.size }]
    }
    var body: some View {
        let sum = items.reduce(Int64(0)) { $0 + $1.size }
        let whole = Swift.max(disk, sum, 1)
        Canvas { c, size in
            let r = Swift.min(size.width, size.height) / 2 - 8, mid = CGPoint(x: size.width / 2, y: size.height / 2)
            var ring = Path(); ring.addArc(center: mid, radius: r, startAngle: .degrees(0), endAngle: .degrees(360), clockwise: false)
            c.stroke(ring, with: .color(C.raised), lineWidth: 14)
            var from = -90.0
            for (i, n) in parts.enumerated() where n > 0 {
                let to = from + 360 * Double(n) / Double(whole)
                var p = Path(); p.addArc(center: mid, radius: r, startAngle: .degrees(from), endAngle: .degrees(Swift.max(from + 0.4, to - 0.8)), clockwise: false)
                c.stroke(p, with: .color(DiskRing.shade(i)), lineWidth: 14)
                from = to
            }
        }.overlay {
            VStack(spacing: 2) {
                Text(bytes(sum)).font(.system(size: 20, weight: .thin))
                Text(String(format: "%.1f %% of the disk", 100 * Double(sum) / Double(whole))).font(.system(size: 11)).foregroundStyle(C.dim)
            }
        }.frame(width: 170, height: 170).accessibilityElement(children: .combine)
    }
}

struct Lens: View {
    @ObservedObject var m: Model
    @State private var chosen: URL?
    @FocusState private var focused: Bool
    static func folder(_ u: URL) -> Bool {
        var st = stat(); return lstat(u.path, &st) == 0 && st.st_mode & S_IFMT == S_IFDIR
    }
    /// every folder on the way, the first is the disk
    var way: [URL] {
        var out: [URL] = [], u = m.lensPath.standardizedFileURL
        while u.path != "/" { out.insert(u, at: 0); u = u.deletingLastPathComponent() }
        return [URL(fileURLWithPath: "/")] + out
    }
    func open(_ u: URL) { if Lens.folder(u) { chosen = nil; m.openLens(u); focused = true } }
    func move(_ by: Int, _ r: ScrollViewProxy) {
        let l = m.lens.prefix(200).map { $0.url }; guard !l.isEmpty else { return }
        let at = chosen.flatMap { l.firstIndex(of: $0) }
        let to = at.map { Swift.min(l.count - 1, Swift.max(0, $0 + by)) } ?? 0
        chosen = l[to]; r.scrollTo(l[to])
    }
    func row(_ n: Int, _ i: Item) -> some View {
        HStack {
            Circle().fill(DiskRing.shade(n)).frame(width: 8, height: 8).accessibilityHidden(true)
            Row(m: m, item: i, pick: false, max: m.lens.first?.size ?? 0)
            ZStack { if Lens.folder(i.url) { Button("Open") { open(i.url) }.buttonStyle(Pill(small: true)).accessibilityLabel("Open " + i.name) } }.frame(width: 56)
            ZStack { if Disk.lensMayTrash(i.url) { Button("Move to Trash") { m.trashFromLens(i) }.buttonStyle(Pill(small: true)).disabled(m.working).accessibilityLabel("Move \(i.name) to Trash") } }.frame(width: 104)
        }.padding(.horizontal, 8).background(chosen == i.url ? C.raised : Color.clear, in: RoundedRectangle(cornerRadius: 10)).contentShape(Rectangle())
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 0) {
                    Head(title: "Space Lens", sub: "Where the space went. Double click a folder, or choose it with the arrows and press Return.")
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            ForEach(way, id: \.self) { u in
                                let here = u.path == m.lensPath.standardizedFileURL.path
                                if u.path != "/" { Text("›").foregroundStyle(C.dim) }
                                Button { open(u) } label: { Text(u.path == "/" ? "Disk" : u.lastPathComponent).underline(here).foregroundStyle(here ? C.acc2 : C.dim).contentShape(Rectangle()) }.buttonStyle(.plain)
                            }
                        }.font(.system(size: 13))
                    }
                    HStack { Button("Home") { open(Disk.home) }; Button("Scan again") { m.scan(.lens) } }.buttonStyle(Pill(small: true)).padding(.top, 12)
                }
                Spacer()
                DiskRing(items: m.lens, disk: m.health.diskTotal)
            }.padding(.bottom, 8)
            HalfLine(m: m, page: .lens)
            ScrollViewReader { r in
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(Array(m.lens.prefix(200).enumerated()), id: \.element.id) { n, i in
                            row(n, i).id(i.url)
                                .onTapGesture(count: 2) { open(i.url) }
                                .simultaneousGesture(TapGesture().onEnded { chosen = i.url; focused = true })
                            Divider().overlay(C.line)
                        }
                    }
                }
                .focusable().focused($focused).focusEffectDisabled()
                .onKeyPress(.downArrow) { move(1, r); return .handled }
                .onKeyPress(.upArrow) { move(-1, r); return .handled }
                .onKeyPress(.return) { if let c = chosen { open(c) }; return .handled }
                .onAppear { focused = true }
            }
        }.padding(22)
    }
}

struct Large: View {
    @ObservedObject var m: Model
    @State private var min: Int64 = 100_000_000
    @State private var months = 0
    @State private var oldest = false
    var body: some View {
        let list = Disk.show(m.large, min: min, months: months, oldestFirst: oldest)
        let sum: Int64 = list.reduce(0) { $0 + $1.size }
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top) {
                Head(title: "Large & Old Files", sub: "\(list.count) shown, \(bytes(sum)). Your home folder without the Library; a photo library or a project counts as one thing.")
                Spacer(); Button("Scan again") { m.scan(.large) }.buttonStyle(Pill())
                Button("Move to Trash" + (m.picked.isEmpty ? "" : " (\(m.picked.count))")) { m.trashPicked(then: .large) }.buttonStyle(Pill(main: true)).disabled(m.working || m.picked.isEmpty)
            }
            HStack(spacing: 26) {
                Words(options: [("over 100 MB", Int64(100_000_000)), ("500 MB", Int64(500_000_000)), ("1 GB", Int64(1_000_000_000))], choice: $min)
                Words(options: [("opened any time", 0), ("not for 6 months", 6), ("not for 1 year", 12)], choice: $months)
                Words(options: [("largest first", false), ("longest unopened first", true)], choice: $oldest)
            }.padding(.bottom, 10)
            HalfLine(m: m, page: .large)
            ScrollView { LazyVStack(spacing: 0) { ForEach(list) { i in Row(m: m, item: i, pick: !i.locked, max: m.large.first?.size ?? 0); Divider().overlay(C.line) } } }
        }.padding(22)
        // a tick never stays on a row the filter has hidden
        .onChange(of: min) { keep() }.onChange(of: months) { keep() }
    }
    private func keep() { m.picked = Disk.still(m.picked, in: Disk.show(m.large, min: min, months: months, oldestFirst: oldest)) }
}

struct Shred: View {
    @ObservedObject var m: Model
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Head(title: "Shredder", sub: "Deletes files for good without the Trash. Each file is overwritten once first; on this Mac's SSD that lowers, but cannot guarantee away, the chance of recovery.")
            HStack {
                Button("Choose files…") {
                    let p = NSOpenPanel(); p.allowsMultipleSelection = true; p.canChooseDirectories = false; p.canChooseFiles = true; p.resolvesAliases = false
                    if p.runModal() == .OK { m.shredList += p.urls.filter { !m.shredList.contains($0) } }
                }.buttonStyle(Pill())
                Button("Clear the list") { m.shredList = [] }.buttonStyle(Pill()).disabled(m.shredList.isEmpty)
                Spacer()
                Button("Shred \(m.shredList.count) file\(m.shredList.count == 1 ? "" : "s")") { m.shred() }.buttonStyle(Pill(main: true, color: C.er)).disabled(m.working || m.shredList.isEmpty)
            }
            ScrollView { VStack(alignment: .leading, spacing: 4) { ForEach(m.shredList, id: \.self) { u in Text(u.path).font(.system(size: 12)).foregroundStyle(C.dim) } } }
            Spacer()
        }.padding(22)
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ n: Notification) { Updater.checkAtStart(); MenuMonitor.shared.set(UserDefaults.standard.bool(forKey: MenuMonitor.key)) }
    func applicationShouldTerminateAfterLastWindowClosed(_ s: NSApplication) -> Bool { false }
}

@main struct MacCleaner: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var d
    init() {   // tests/bar_colour_test.py: answers and leaves before the app starts
        let a = CommandLine.arguments
        if a.contains("--print-bar-colour") { print(MenuMonitor.drawnColour(bad: a.contains("bad"))); exit(0) }
    }
    var body: some Scene { Window(APP_NAME, id: "main") { Root() }.defaultSize(width: 1180, height: 760) }
}
