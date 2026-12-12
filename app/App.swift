// Mac Cleaner (Mantra): Marko's own cleaner for the Mac. Marko, 12.12.2026: "clone one app I have on this computer, which is
// called CleanMyMac, and make my own Swift version." Same kinds of functions, own name, own look, own code.
// Everything removed goes to the Trash first; only Empty Trash and the Shredder delete for good, after a question.
import SwiftUI
import AppKit

let VERSION = 1
let APP_NAME = "Mac Cleaner (Mantra)"

enum Page: String, CaseIterable, Identifiable {
    case smart = "Smart Scan", junk = "System Junk", mail = "Mail Attachments", trash = "Trash Bins"
    case optimize = "Optimization", maintain = "Maintenance"
    case uninstall = "Uninstaller", ext = "Extensions"
    case lens = "Space Lens", large = "Large & Old Files", shred = "Shredder"
    var id: String { rawValue }
    var icon: String {
        switch self {
        case .smart: return "sparkles"; case .junk: return "internaldrive"; case .mail: return "envelope"; case .trash: return "trash"
        case .optimize: return "slider.horizontal.3"; case .maintain: return "wrench.and.screwdriver"
        case .uninstall: return "app.badge.checkmark"; case .ext: return "puzzlepiece.extension"
        case .lens: return "circle.grid.cross"; case .large: return "doc.badge.clock"; case .shred: return "scissors"
        }
    }
    static let sections: [(String, [Page])] = [("", [.smart]), ("Cleanup", [.junk, .mail, .trash]), ("Speed", [.optimize, .maintain]),
                                               ("Applications", [.uninstall, .ext]), ("Files", [.lens, .large, .shred])]
}

final class Model: ObservableObject {
    @Published var page: Page = .smart
    @Published var busy = ""
    @Published var groups: [Page: [Group]] = [:]
    @Published var large: [Item] = []
    @Published var apps: [Item] = []
    @Published var picked: Set<URL> = []
    @Published var health = Sys.Health()
    @Published var procs: [Sys.Proc] = []
    @Published var message = ""
    @Published var lensPath: URL = Disk.home
    @Published var lens: [Item] = []
    @Published var shredList: [URL] = []

    func bg(_ what: String, _ work: @escaping () -> Void) {
        busy = what
        DispatchQueue.global(qos: .userInitiated).async { work(); DispatchQueue.main.async { self.busy = "" } }
    }
    func scan(_ p: Page) {
        switch p {
        case .junk: bg("Looking for junk…") { let g = Disk.junk(); DispatchQueue.main.async { self.groups[.junk] = g } }
        case .mail: bg("Looking at Mail downloads…") { let g = Disk.mail(); DispatchQueue.main.async { self.groups[.mail] = g } }
        case .trash: bg("Looking into the Trash…") { let g = Disk.trash(); DispatchQueue.main.async { self.groups[.trash] = g } }
        case .ext: bg("Listing extensions…") { let g = Disk.extensions(); DispatchQueue.main.async { self.groups[.ext] = g } }
        case .large: bg("Looking for large files…") { let l = Disk.large(); DispatchQueue.main.async { self.large = l } }
        case .uninstall: bg("Measuring applications…") { let a = Disk.apps(); DispatchQueue.main.async { self.apps = a } }
        case .lens: let u = lensPath; bg("Measuring \(u.lastPathComponent)…") { let l = Disk.children(u); DispatchQueue.main.async { self.lens = l } }
        case .optimize: refreshProcs()
        case .smart:
            bg("Smart Scan…") {
                let j = Disk.junk(), m = Disk.mail(), t = Disk.trash(), h = Sys.health()
                DispatchQueue.main.async { self.groups[.junk] = j; self.groups[.mail] = m; self.groups[.trash] = t; self.health = h }
            }
        default: break
        }
    }
    func refreshProcs() { DispatchQueue.global().async { let p = Sys.processes(), h = Sys.health(); DispatchQueue.main.async { self.procs = p; self.health = h } } }
    func total(_ p: Page) -> Int64 { (groups[p] ?? []).reduce(0) { $0 + $1.total } }

    func ask(_ title: String, _ text: String, _ button: String) -> Bool {
        let a = NSAlert(); a.messageText = title; a.informativeText = text; a.alertStyle = .warning
        a.addButton(withTitle: button); a.addButton(withTitle: "Cancel")
        return a.runModal() == .alertFirstButtonReturn
    }
    func report(_ what: String, _ r: (done: Int, failed: [String])) {
        message = "\(what): \(r.done) done" + (r.failed.isEmpty ? "." : ", \(r.failed.count) not: " + r.failed.prefix(3).joined(separator: "; "))
    }
    func trashPicked(then p: Page) {
        let u = Array(picked); guard !u.isEmpty else { return }
        guard ask("Move \(u.count) item\(u.count == 1 ? "" : "s") to the Trash?", "They can be put back from the Trash until it is emptied.", "Move to Trash") else { return }
        bg("Moving to the Trash…") { let r = Disk.toTrash(u); DispatchQueue.main.async { self.picked = []; self.report("Moved to the Trash", r); self.scan(p) } }
    }
    func emptyTrash() {
        let items = (groups[.trash] ?? []).flatMap { $0.items.map { $0.url } }; guard !items.isEmpty else { return }
        guard ask("Empty the Trash?", "\(items.count) items, \(bytes(total(.trash))). They are deleted for good and cannot be put back.", "Empty Trash") else { return }
        bg("Emptying the Trash…") { let r = Disk.destroy(items, overwrite: false); DispatchQueue.main.async { self.report("Deleted", r); self.scan(.trash) } }
    }
    func uninstall(_ app: Item) {
        let left = Disk.leftovers(of: app.url)
        let list = ([app.url] + left.map { $0.url }).map { $0.path.replacingOccurrences(of: Disk.home.path, with: "~") }.joined(separator: "\n")
        guard ask("Uninstall \(app.name)?", "These go to the Trash:\n\n" + list, "Uninstall") else { return }
        bg("Uninstalling…") {
            var r = Disk.toTrash(left.map { $0.url })
            do { try FileManager.default.trashItem(at: app.url, resultingItemURL: nil); r.done += 1 } catch { r.failed.append(app.name + ": " + error.localizedDescription) }
            DispatchQueue.main.async { self.report("Uninstalled", r); self.scan(.uninstall) }
        }
    }
    func shred() {
        let u = shredList; guard !u.isEmpty else { return }
        guard ask("Shred \(u.count) file\(u.count == 1 ? "" : "s")?", "They are overwritten once and deleted. They do not go to the Trash and cannot be put back.", "Shred") else { return }
        bg("Shredding…") { let r = Disk.destroy(u, overwrite: true); DispatchQueue.main.async { self.shredList = []; self.report("Shredded", r) } }
    }
    func maintain(_ title: String, _ cmd: String, admin: Bool) {
        bg(title + "…") {
            let out = admin ? Sys.sh("osascript -e 'do shell script \"\(cmd)\" with administrator privileges' 2>&1") : Sys.sh(cmd + " 2>&1")
            DispatchQueue.main.async { self.message = title + ": " + (out.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "done." : String(out.prefix(160))) }
        }
    }
}

struct C {
    static let bg = Color(red: 0.06, green: 0.07, blue: 0.085), side = Color(red: 0.085, green: 0.095, blue: 0.115), card = Color(red: 0.11, green: 0.12, blue: 0.145)
    static let acc = Color(red: 0.25, green: 0.78, blue: 0.62), dim = Color.white.opacity(0.55), faint = Color.white.opacity(0.3)
}

struct Root: View {
    @StateObject var m = Model()
    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Text("Mac Cleaner").font(.system(size: 13, weight: .medium)); Text("v\(VERSION)").font(.system(size: 11)).foregroundStyle(C.dim)
                if !m.busy.isEmpty { ProgressView().controlSize(.small); Text(m.busy).font(.system(size: 12)).foregroundStyle(C.dim) }
                Spacer()
                GearButton { Button("Check for an update") { Updater.checkAtStart(delay: 0, manual: true) } }
                QuitX()
            }.padding(.horizontal, 12).padding(.vertical, 7)
            HStack(spacing: 0) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 2) {
                        ForEach(Page.sections, id: \.0) { s in
                            if !s.0.isEmpty { Text(s.0).font(.system(size: 11, weight: .semibold)).foregroundStyle(C.faint).padding(.leading, 10).padding(.top, 12).padding(.bottom, 2) }
                            ForEach(s.1) { p in
                                Button { m.page = p; m.picked = []; m.message = ""; if needsScan(p) { m.scan(p) } } label: {
                                    HStack(spacing: 9) { Image(systemName: p.icon).frame(width: 20); Text(p.rawValue); Spacer() }
                                        .font(.system(size: 13)).padding(.horizontal, 10).padding(.vertical, 7)
                                        .background(m.page == p ? C.acc.opacity(0.22) : .clear, in: RoundedRectangle(cornerRadius: 7)).contentShape(Rectangle())
                                }.buttonStyle(.plain)
                            }
                        }
                    }.padding(8)
                }.frame(width: 210).background(C.side)
                VStack(alignment: .leading, spacing: 0) {
                    detail.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    if !m.message.isEmpty { Text(m.message).font(.system(size: 12)).foregroundStyle(C.dim).padding(10).frame(maxWidth: .infinity, alignment: .leading).background(C.side) }
                }
            }
        }
        .background(C.bg).foregroundStyle(.white).preferredColorScheme(.dark).frame(minWidth: 980, minHeight: 640)
        .onAppear { m.health = Sys.health() }
    }
    func needsScan(_ p: Page) -> Bool {
        switch p {
        case .junk, .mail, .trash, .ext: return m.groups[p] == nil
        case .large: return m.large.isEmpty; case .uninstall: return m.apps.isEmpty; case .lens: return m.lens.isEmpty; case .optimize: return true
        default: return false
        }
    }
    @ViewBuilder var detail: some View {
        switch m.page {
        case .smart: Smart(m: m)
        case .junk: Groups(m: m, page: .junk, action: "Move to Trash") { m.trashPicked(then: .junk) }
        case .mail: Groups(m: m, page: .mail, action: "Move to Trash") { m.trashPicked(then: .mail) }
        case .trash: Groups(m: m, page: .trash, action: "Empty Trash", pick: false) { m.emptyTrash() }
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
    var body: some View { VStack(alignment: .leading, spacing: 4) { Text(title).font(.system(size: 22, weight: .semibold)); Text(sub).font(.system(size: 13)).foregroundStyle(C.dim) }.padding(.bottom, 12) }
}

struct Row: View {
    @ObservedObject var m: Model
    let item: Item, pick: Bool
    var max: Int64 = 0
    var body: some View {
        HStack(spacing: 10) {
            if pick {
                Image(systemName: m.picked.contains(item.url) ? "checkmark.circle.fill" : "circle").foregroundStyle(m.picked.contains(item.url) ? C.acc : C.faint)
                    .onTapGesture { if m.picked.contains(item.url) { m.picked.remove(item.url) } else { m.picked.insert(item.url) } }
            }
            Image(nsImage: NSWorkspace.shared.icon(forFile: item.url.path)).resizable().frame(width: 18, height: 18)
            VStack(alignment: .leading, spacing: 1) {
                Text(item.name).font(.system(size: 13)).lineLimit(1)
                Text(item.note.isEmpty ? item.url.deletingLastPathComponent().path.replacingOccurrences(of: Disk.home.path, with: "~") : item.note).font(.system(size: 11)).foregroundStyle(C.faint).lineLimit(1)
            }
            Spacer()
            if max > 0 { GeometryReader { g in RoundedRectangle(cornerRadius: 2).fill(C.acc.opacity(0.5)).frame(width: Swift.max(2, g.size.width * CGFloat(item.size) / CGFloat(max))) }.frame(width: 140, height: 6) }
            Text(bytes(item.size)).font(.system(size: 12).monospacedDigit()).foregroundStyle(C.dim).frame(width: 80, alignment: .trailing)
            Button { NSWorkspace.shared.activateFileViewerSelecting([item.url]) } label: { Image(systemName: "magnifyingglass") }.buttonStyle(.plain).foregroundStyle(C.faint).help("Show in Finder")
        }.padding(.vertical, 4)
    }
}

struct Groups: View {
    @ObservedObject var m: Model
    let page: Page, action: String
    var pick = true
    let run: () -> Void
    var body: some View {
        let gs = m.groups[page] ?? []
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top) {
                Head(title: page.rawValue, sub: gs.isEmpty ? "Not looked yet." : "\(bytes(m.total(page))) found" + (pick ? ". Tick what may go." : "."))
                Spacer()
                Button("Scan again") { m.scan(page) }
                if pick { Button("Tick all") { for g in gs where g.id != "agentsAll" && g.id != "audio" { for i in g.items { m.picked.insert(i.url) } } } }
                Button(action + (pick && !m.picked.isEmpty ? " (\(m.picked.count))" : ""), action: run).buttonStyle(.borderedProminent).tint(C.acc).disabled(pick ? m.picked.isEmpty : m.total(page) == 0)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(gs) { g in
                        VStack(alignment: .leading, spacing: 2) {
                            HStack { Text(g.title).font(.system(size: 14, weight: .semibold)); Spacer(); Text(bytes(g.total)).font(.system(size: 13).monospacedDigit()).foregroundStyle(C.acc) }
                            Text(g.hint).font(.system(size: 11)).foregroundStyle(C.faint)
                            if g.items.isEmpty { Text("Nothing here.").font(.system(size: 12)).foregroundStyle(C.faint).padding(.top, 4) }
                            ForEach(g.items.prefix(60)) { i in Row(m: m, item: i, pick: pick && g.id != "agentsAll" && g.id != "audio") }
                            if g.items.count > 60 { Text("and \(g.items.count - 60) smaller ones").font(.system(size: 11)).foregroundStyle(C.faint) }
                        }.padding(12).background(C.card, in: RoundedRectangle(cornerRadius: 10))
                    }
                }
            }
        }.padding(18)
    }
}

struct Smart: View {
    @ObservedObject var m: Model
    func tile(_ t: String, _ v: String, _ s: String) -> some View {
        VStack(alignment: .leading, spacing: 4) { Text(t).font(.system(size: 12)).foregroundStyle(C.dim); Text(v).font(.system(size: 22, weight: .semibold)); Text(s).font(.system(size: 11)).foregroundStyle(C.faint) }
            .frame(maxWidth: .infinity, alignment: .leading).padding(14).background(C.card, in: RoundedRectangle(cornerRadius: 10))
    }
    var body: some View {
        let h = m.health
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top) {
                Head(title: "Smart Scan", sub: "One look at the whole Mac: what can go, and how it is doing.")
                Spacer()
                Button("Scan") { m.scan(.smart) }.buttonStyle(.borderedProminent).tint(C.acc).controlSize(.large)
            }
            HStack(spacing: 12) {
                tile("Disk", bytes(h.diskFree) + " free", "of " + bytes(h.diskTotal))
                tile("Memory", "\(h.memFreePct)% free", bytes(h.memTotal) + " installed, swap used " + (h.swapUsed.isEmpty ? "0M" : h.swapUsed))
                tile("Load", h.load, "programs waiting for the processor (under \(ProcessInfo.processInfo.activeProcessorCount) is calm)")
                tile("Awake for", h.uptime, "a restart clears memory and swap")
            }
            HStack(spacing: 12) {
                ForEach([Page.junk, .mail, .trash]) { p in
                    Button { m.page = p } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            HStack { Image(systemName: p.icon); Text(p.rawValue).font(.system(size: 13, weight: .medium)); Spacer() }
                            Text(m.groups[p] == nil ? "press Scan" : bytes(m.total(p))).font(.system(size: 22, weight: .semibold)).foregroundStyle(m.groups[p] == nil ? C.faint : C.acc)
                            Text("Review").font(.system(size: 11)).foregroundStyle(C.faint)
                        }.frame(maxWidth: .infinity, alignment: .leading).padding(14).background(C.card, in: RoundedRectangle(cornerRadius: 10)).contentShape(Rectangle())
                    }.buttonStyle(.plain)
                }
            }
            Text("Nothing is removed by the scan. Each page lists what it found; you tick and decide.").font(.system(size: 12)).foregroundStyle(C.faint)
            Spacer()
        }.padding(18)
    }
}

struct Optimize: View {
    @ObservedObject var m: Model
    let timer = Timer.publish(every: 4, on: .main, in: .common).autoconnect()
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Head(title: "Optimization", sub: "What is using the processor and the memory right now. Load \(m.health.load), memory \(m.health.memFreePct)% free.")
            HStack { Text("Program").frame(maxWidth: .infinity, alignment: .leading); Text("Processor").frame(width: 90, alignment: .trailing); Text("Memory").frame(width: 90, alignment: .trailing); Text("").frame(width: 60) }
                .font(.system(size: 11, weight: .semibold)).foregroundStyle(C.faint).padding(.bottom, 4)
            ScrollView {
                VStack(spacing: 0) {
                    ForEach(m.procs) { p in
                        HStack {
                            VStack(alignment: .leading, spacing: 1) { Text(p.name).font(.system(size: 13)).lineLimit(1); Text(p.path).font(.system(size: 10)).foregroundStyle(C.faint).lineLimit(1).truncationMode(.middle) }.frame(maxWidth: .infinity, alignment: .leading)
                            Text(String(format: "%.0f %%", p.cpu)).font(.system(size: 12).monospacedDigit()).foregroundStyle(p.cpu > 80 ? .orange : C.dim).frame(width: 90, alignment: .trailing)
                            Text(bytes(p.mem)).font(.system(size: 12).monospacedDigit()).foregroundStyle(C.dim).frame(width: 90, alignment: .trailing)
                            Button("Quit") {
                                if m.ask("Quit \(p.name)?", "Unsaved work in it may be lost.", "Quit") {
                                    if let a = NSRunningApplication(processIdentifier: p.id) { a.terminate() } else { kill(p.id, SIGTERM) }
                                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { m.refreshProcs() }
                                }
                            }.controlSize(.small).frame(width: 60)
                        }.padding(.vertical, 4)
                        Divider().opacity(0.3)
                    }
                }
            }
            Text("Programs that start by themselves are listed under Extensions; Clean Start (Mantra) switches them on and off.").font(.system(size: 11)).foregroundStyle(C.faint).padding(.top, 8)
        }.padding(18).onReceive(timer) { _ in if m.page == .optimize { m.refreshProcs() } }
    }
}

struct Maintain: View {
    @ObservedObject var m: Model
    let tasks: [(String, String, String, Bool)] = [
        ("Flush the DNS cache", "Forgets remembered site addresses; helps when a site will not open.", "dscacheutil -flushcache; killall -HUP mDNSResponder", true),
        ("Free up memory", "Asks macOS to give back memory it holds for files (purge).", "purge", true),
        ("Rebuild the Spotlight index", "Search is rebuilt from nothing; it takes a while and uses the processor.", "mdutil -E /", true),
        ("Rebuild Launch Services", "Repairs 'Open With' lists and wrong app icons.", "/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -kill -r -domain local -domain user", false),
        ("Restart the Dock and Finder", "Clears a stuck Dock, desktop or menu bar.", "killall Dock; killall Finder", false),
        ("Thin Time Machine local snapshots", "Gives back space held by local snapshots.", "tmutil thinlocalsnapshots / 20000000000 4", true)
    ]
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Head(title: "Maintenance", sub: "Standard repairs macOS has built in. Those marked with a lock ask for your Mac password.")
            ForEach(tasks, id: \.0) { t in
                HStack {
                    VStack(alignment: .leading, spacing: 2) { HStack(spacing: 6) { Text(t.0).font(.system(size: 14, weight: .medium)); if t.3 { Image(systemName: "lock").font(.system(size: 10)).foregroundStyle(C.faint) } }; Text(t.1).font(.system(size: 12)).foregroundStyle(C.dim) }
                    Spacer()
                    Button("Run") { m.maintain(t.0, t.2, admin: t.3) }.disabled(!m.busy.isEmpty)
                }.padding(12).background(C.card, in: RoundedRectangle(cornerRadius: 10)).padding(.bottom, 8)
            }
            Spacer()
        }.padding(18)
    }
}

struct Apps: View {
    @ObservedObject var m: Model
    @State var q = ""
    var body: some View {
        let list = m.apps.filter { q.isEmpty || $0.name.localizedCaseInsensitiveContains(q) }
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top) {
                Head(title: "Uninstaller", sub: "\(m.apps.count) applications, \(bytes(m.apps.reduce(0) { $0 + $1.size })). Uninstall also takes what the app left in the Library.")
                Spacer(); TextField("Search", text: $q).textFieldStyle(.roundedBorder).frame(width: 180)
            }
            ScrollView {
                VStack(spacing: 0) {
                    ForEach(list) { a in
                        HStack { Row(m: m, item: a, pick: false, max: m.apps.first?.size ?? 0); Button("Uninstall") { m.uninstall(a) }.controlSize(.small) }
                        Divider().opacity(0.3)
                    }
                }
            }
        }.padding(18)
    }
}

struct Lens: View {
    @ObservedObject var m: Model
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Head(title: "Space Lens", sub: "Where the space went. Double click a folder to look inside.")
            HStack {
                Button { m.lensPath = m.lensPath.deletingLastPathComponent(); m.scan(.lens) } label: { Image(systemName: "chevron.left") }.disabled(m.lensPath.path == "/")
                Text(m.lensPath.path).font(.system(size: 12)).foregroundStyle(C.dim).lineLimit(1).truncationMode(.head)
                Spacer(); Text(bytes(m.lens.reduce(0) { $0 + $1.size })).font(.system(size: 13).monospacedDigit()).foregroundStyle(C.acc)
                Button("Home") { m.lensPath = Disk.home; m.scan(.lens) }
            }.padding(.bottom, 8)
            ScrollView {
                VStack(spacing: 0) {
                    ForEach(m.lens.prefix(200)) { i in
                        Row(m: m, item: i, pick: false, max: m.lens.first?.size ?? 0).contentShape(Rectangle())
                            .onTapGesture(count: 2) { var d: ObjCBool = false; if FileManager.default.fileExists(atPath: i.url.path, isDirectory: &d), d.boolValue { m.lensPath = i.url; m.scan(.lens) } }
                        Divider().opacity(0.3)
                    }
                }
            }
        }.padding(18)
    }
}

struct Large: View {
    @ObservedObject var m: Model
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top) {
                Head(title: "Large & Old Files", sub: "Files over 100 MB in your home folder (not the Library, not inside applications), largest first.")
                Spacer(); Button("Scan again") { m.scan(.large) }
                Button("Move to Trash" + (m.picked.isEmpty ? "" : " (\(m.picked.count))")) { m.trashPicked(then: .large) }.buttonStyle(.borderedProminent).tint(C.acc).disabled(m.picked.isEmpty)
            }
            ScrollView { VStack(spacing: 0) { ForEach(m.large) { i in Row(m: m, item: i, pick: true, max: m.large.first?.size ?? 0); Divider().opacity(0.3) } } }
        }.padding(18)
    }
}

struct Shred: View {
    @ObservedObject var m: Model
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Head(title: "Shredder", sub: "Deletes files for good without the Trash. Each file is overwritten once first; on this Mac's SSD that lowers, but cannot guarantee away, the chance of recovery.")
            HStack {
                Button("Choose files…") {
                    let p = NSOpenPanel(); p.allowsMultipleSelection = true; p.canChooseDirectories = false; p.canChooseFiles = true
                    if p.runModal() == .OK { m.shredList += p.urls.filter { !m.shredList.contains($0) } }
                }
                Button("Clear the list") { m.shredList = [] }.disabled(m.shredList.isEmpty)
                Spacer()
                Button("Shred \(m.shredList.count) file\(m.shredList.count == 1 ? "" : "s")") { m.shred() }.buttonStyle(.borderedProminent).tint(.red).disabled(m.shredList.isEmpty)
            }
            ScrollView { VStack(alignment: .leading, spacing: 4) { ForEach(m.shredList, id: \.self) { u in Text(u.path).font(.system(size: 12)).foregroundStyle(C.dim) } } }
            Spacer()
        }.padding(18)
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ n: Notification) { Updater.checkAtStart() }
    func applicationShouldTerminateAfterLastWindowClosed(_ s: NSApplication) -> Bool { false }
}

@main struct MacCleaner: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var d
    var body: some Scene { WindowGroup(APP_NAME) { Root() }.defaultSize(width: 1180, height: 760) }
}
