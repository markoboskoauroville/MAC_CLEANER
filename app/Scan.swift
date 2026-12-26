// Scan.swift: what Mac Cleaner looks at and what it may remove. Everything it removes goes to the Trash first (it can be
// put back), except Empty Trash and the Shredder, which ask and then delete for good. Nothing outside the user's home
// folder is ever removed (the Quick Look pictures are emptied by macOS's own tool), and nothing is removed without a tick and a click.
import Foundation
import AppKit

struct Item: Identifiable, Hashable {
    var id: URL { url }      // the same row stays the same row while a list is still filling
    let url: URL
    var size: Int64
    var note = ""
    var hold = ""            // why Tick all leaves it out ("in use"); he can still tick it himself
    var locked = false       // shown only: this app never removes it, so there is no tick
    var opened: Date? = nil
    var title = ""           // a name for people, when the file's own name says little
    var also: [URL] = []     // files that belong to it and go with it
    var name: String { title.isEmpty ? url.lastPathComponent : title }
}

struct Group: Identifiable {
    let id: String
    let title: String
    let hint: String
    var items: [Item] = []
    var denied = false       // macOS does not let us read it: "needs Full Disk Access", never "Zero KB"
    var total: Int64 { items.reduce(0) { $0 + $1.size } }
    var can: Int64 { items.reduce(0) { $0 + ($1.locked ? 0 : $1.size) } }                          // what may be ticked
    var safe: Int64 { items.reduce(0) { $0 + ($1.locked || !$1.hold.isEmpty ? 0 : $1.size) } }     // what Tick all takes
}

/// the Cancel of one scan
final class Stop {
    private let lock = NSLock()
    private var stopped = false
    var on: Bool { lock.lock(); defer { lock.unlock() }; return stopped }
    func stop() { lock.lock(); stopped = true; lock.unlock() }
}

/// Every scan has a number. The answer for a page is taken only from the newest scan of that page; older ones are stopped and
/// ignored. Used on the main thread only.
final class Jobs {
    struct Job { let number: Int; let what: String; let pages: Set<String>; let mayCancel: Bool; let stop = Stop() }
    private(set) var running: [Job] = []
    private var newest: [String: Int] = [:]
    private var count = 0
    func start(_ what: String, pages: Set<String>, mayCancel: Bool = true) -> Job {
        count += 1
        let j = Job(number: count, what: what, pages: pages, mayCancel: mayCancel)
        for p in pages { newest[p] = count }
        // a scan nobody waits for any more
        for old in running where old.mayCancel && !old.pages.contains(where: { newest[$0] == old.number }) { end(old); old.stop.stop() }
        running.append(j); return j
    }
    func mayWrite(_ j: Job, _ page: String) -> Bool { newest[page] == j.number && !j.stop.on }
    func end(_ j: Job) { running.removeAll { $0.number == j.number } }
    /// stops what can be stopped and tells which pages are left half full
    func cancel() -> Set<String> {
        var half: Set<String> = []
        for j in running where j.mayCancel { half.formUnion(j.pages.filter { newest[$0] == j.number }); j.stop.stop(); end(j) }
        return half
    }
}

enum Disk {
    static let fm = FileManager.default
    /// MAC_CLEANER_HOME puts a made-up home folder in place of the real one (tests). Then only that folder is looked at, and
    /// what is "trashed" goes to its own .Trash.
    static let testHome: String? = getenv("MAC_CLEANER_HOME").map { String(cString: $0) }.flatMap { $0.isEmpty ? nil : $0 }
    static let home = testHome.map { URL(fileURLWithPath: real($0), isDirectory: true) } ?? fm.homeDirectoryForCurrentUser

    static func real(_ p: String) -> String {
        guard let c = realpath(p, nil) else { return p }
        defer { free(c) }
        return String(cString: c)
    }
    /// macOS (or the folder's own rights) does not let us list it; a folder that is simply not there is not "denied"
    static func denied(_ u: URL) -> Bool {
        if let d = opendir(u.path) { closedir(d); return false }
        return errno == EPERM || errno == EACCES
    }
    static var fullAccess: Bool { testHome != nil || !denied(lib("Application Support/com.apple.TCC")) }

    /// files already counted: one with several hard links counts once
    final class Seen {
        private struct FileID: Hashable { let dev: dev_t; let ino: UInt64 }
        private var ids = Set<FileID>()
        private let lock = NSLock()
        func first(_ st: stat) -> Bool {
            if st.st_nlink < 2 { return true }
            lock.lock(); defer { lock.unlock() }
            return ids.insert(FileID(dev: st.st_dev, ino: st.st_ino)).inserted
        }
    }
    /// the size on disk of a file or of everything under a folder, as `du` counts it: blocks really used, a file with several
    /// hard links once, symbolic links never followed
    static func size(_ u: URL) -> Int64 { walk(u.path, Seen(), nil) }

    private static func walk(_ p: String, _ seen: Seen, _ stop: Stop?) -> Int64 {
        guard let path = strdup(p) else { return 0 }
        defer { free(path) }
        var argv: [UnsafeMutablePointer<CChar>?] = [path, nil]
        guard let t = fts_open(&argv, FTS_PHYSICAL | FTS_NOCHDIR, nil) else { return 0 }
        defer { fts_close(t) }
        var n: Int64 = 0, k = 0
        while let e = fts_read(t) {
            k += 1; if k % 256 == 0, stop?.on == true { return n }
            let info = Int32(e.pointee.fts_info)
            guard info != FTS_DP, info != FTS_DNR, info != FTS_NS, info != FTS_ERR, let st = e.pointee.fts_statp?.pointee else { continue }
            if info != FTS_D && !seen.first(st) { continue }
            n += Int64(st.st_blocks) * 512
        }
        return n
    }
    /// one folder without what is in its folders, and those folders
    private static func step(_ p: String, _ seen: Seen) -> (Int64, [String]) {
        var st = stat(); guard lstat(p, &st) == 0 else { return (0, []) }
        guard st.st_mode & S_IFMT == S_IFDIR else { return (Int64(st.st_blocks) * 512, []) }
        var n = Int64(st.st_blocks) * 512, subs: [String] = []
        for name in (try? fm.contentsOfDirectory(atPath: p)) ?? [] {
            let q = p + "/" + name
            var s = stat(); guard lstat(q, &s) == 0 else { continue }
            if s.st_mode & S_IFMT == S_IFDIR { subs.append(q) } else if seen.first(s) { n += Int64(s.st_blocks) * 512 }
        }
        return (n, subs)
    }
    /// Measures many things at once. The top levels are split between the workers, so one huge folder does not hold up the rest.
    /// `each` hears every finished one (on any thread). After a stop the unfinished ones are nil: never a half number.
    static func measure(_ roots: [URL], stop: Stop? = nil, each: ((Int, Int64) -> Void)? = nil) -> [Int64?] {
        struct Work { let root: Int, path: String, depth: Int }
        var out = [Int64?](repeating: nil, count: roots.count)
        if roots.isEmpty { return out }
        var sum = [Int64](repeating: 0, count: roots.count), open = [Int](repeating: 1, count: roots.count)
        let seen = roots.map { _ in Seen() }
        var todo: [Work] = roots.enumerated().reversed().map { Work(root: $0.offset, path: $0.element.path, depth: 0) }
        var left = roots.count
        let c = NSCondition()
        DispatchQueue.concurrentPerform(iterations: min(8, max(2, ProcessInfo.processInfo.activeProcessorCount))) { _ in
            while true {
                c.lock()
                while todo.isEmpty && left > 0 && stop?.on != true { c.wait() }
                if left == 0 || stop?.on == true { c.broadcast(); c.unlock(); return }
                let w = todo.removeLast()
                c.unlock()
                var n: Int64 = 0, subs: [String] = []
                if w.depth < 3 { (n, subs) = step(w.path, seen[w.root]) } else { n = walk(w.path, seen[w.root], stop) }
                c.lock()
                if stop?.on == true { c.broadcast(); c.unlock(); return }
                sum[w.root] += n; open[w.root] += subs.count - 1
                todo += subs.map { Work(root: w.root, path: $0, depth: w.depth + 1) }
                let done = open[w.root] == 0, total = sum[w.root]
                if done { out[w.root] = total; left -= 1 }
                c.broadcast(); c.unlock()
                if done { each?(w.root, total) }
            }
        }
        return out
    }

    static func list(_ u: URL, hidden: Bool = true) -> [URL] {
        (try? fm.contentsOfDirectory(at: u, includingPropertiesForKeys: nil, options: hidden ? [] : [.skipsHiddenFiles])) ?? []
    }
    typealias Arrive = ([Group]) -> Void
    struct Cand { let url: URL; var note = "", hold = "", locked = false, title = "", also: [URL] = [] }
    /// a group before it is measured
    struct Draft { let id: String, title: String, hint: String; var min: Int64 = 0; var cands: [Cand]; var denied = false; var always = true }

    /// measures all groups together and hands over what is ready about three times a second
    static func fill(_ drafts: [Draft], stop: Stop? = nil, arrive: Arrive? = nil) -> [Group] {
        var at: [(group: Int, cand: Cand)] = []
        for (g, d) in drafts.enumerated() { for c in d.cands { at.append((g, c)) } }
        let extra = at.map { $0.cand.also.reduce(Int64(0)) { $0 + size($1) } }      // small files: measured at once
        func build(_ sizes: [Int64?]) -> [Group] {
            var items = [[Item]](repeating: [], count: drafts.count)
            for (i, n) in sizes.enumerated() {
                guard let n, n + extra[i] >= drafts[at[i].group].min else { continue }
                let c = at[i].cand
                items[at[i].group].append(Item(url: c.url, size: n + extra[i], note: c.note, hold: c.hold, locked: c.locked, title: c.title, also: c.also))
            }
            var out: [Group] = []
            for (g, d) in drafts.enumerated() where d.always || d.denied || !items[g].isEmpty {
                out.append(Group(id: d.id, title: d.title, hint: d.hint, items: items[g].sorted { $0.size > $1.size }, denied: d.denied))
            }
            return out
        }
        let lock = NSLock()
        var ready = [Int64?](repeating: nil, count: at.count), last = Date()
        let sizes = measure(at.map { $0.cand.url }, stop: stop) { i, n in
            guard let arrive else { return }
            lock.lock(); defer { lock.unlock() }
            ready[i] = n
            if Date().timeIntervalSince(last) > 0.3 { last = Date(); arrive(build(ready)) }
        }
        return build(sizes)
    }

    /// the things directly inside a folder, each with its size, largest first
    static func children(_ u: URL, min: Int64 = 0, hidden: Bool = true, stop: Stop? = nil, arrive: (([Item]) -> Void)? = nil) -> [Item] {
        let d = Draft(id: "", title: "", hint: "", min: min, cands: list(u, hidden: hidden).map { Cand(url: $0) })
        let hand: Arrive? = arrive.map { a in { g in a(g[0].items) } }
        return fill([d], stop: stop, arrive: hand)[0].items
    }

    /// Space Lens offers the Trash only for what lies in the home folder, and never for the folders macOS itself needs there
    static func lensMayTrash(_ u: URL) -> Bool {
        guard inHome(u) else { return false }
        let up = real(u.deletingLastPathComponent().path), h = real(home.path)
        // his work, and the hidden folders where programs keep settings and keys, are opened and looked into, not thrown away whole
        if up == h { return !u.lastPathComponent.hasPrefix(".") && !["Developer", "Library", "Desktop", "Documents", "Downloads", "Movies", "Music", "Pictures", "Public", "Applications", ".Trash"].contains(u.lastPathComponent) }
        return up != h + "/Library" && up != h + "/.Trash"
    }

    static func lib(_ p: String) -> URL { home.appendingPathComponent("Library/" + p) }

    // MARK: what is running
    struct Running {
        var ids: [String] = []        // bundle identifiers of open apps
        var names: [String] = []      // names of open apps and of processes
        static func now() -> Running {
            let a = NSWorkspace.shared.runningApplications
            let procs = Sys.sh("ps -Axo comm=").split(separator: "\n").map { String($0.split(separator: "/").last ?? "") }
            return Running(ids: a.compactMap { $0.bundleIdentifier }, names: a.compactMap { $0.localizedName } + Array(Set(procs)))
        }
        /// Is this cache or log folder of something open? Wrongly "yes" only costs a tick, so it is generous: the bundle
        /// identifier, its maker (Google for com.google.Chrome), or a program of that name (claude for claude-cli-nodejs).
        func uses(_ folder: String) -> Bool {
            let f = folder.lowercased()
            func starts(_ w: String) -> Bool {
                guard f.hasPrefix(w) else { return false }
                return f.count == w.count || !(f[f.index(f.startIndex, offsetBy: w.count)].isLetter)
            }
            for id in ids.map({ $0.lowercased() }) {
                if starts(id) || id.hasPrefix(f + ".") { return true }
                for part in id.split(separator: ".").dropFirst().map(String.init) where part.count >= 5 && !["apple", "github", "helper", "desktop"].contains(part) {
                    if f == part || (!f.contains(".") && f.hasPrefix(part)) { return true }
                }
            }
            let last = f.split(separator: ".").last.map(String.init) ?? f
            return names.map { $0.lowercased() }.contains { $0.count >= 4 && ($0 == last || starts($0)) }
        }
    }
    static func cands(_ urls: [URL], _ run: Running) -> [Cand] {
        urls.map { Cand(url: $0, hold: run.uses($0.lastPathComponent) ? "in use" : "") }
    }

    static let modelWords = ["huggingface", "torch", "whisper", "ollama", "lm-studio", "gpt4all", "speechbrain", "ecapa", "clip", "u2net"]
    static let rebuilt = ["fontconfig", "pip", "uv", "mesa_shader_cache", "pre-commit", "yarn", "go-build", "node", "node-gyp", "typescript", "matplotlib", "bazel", "deno"]
    /// ~/.cache is not one thing: every folder in it on its own line. Models and what we do not know stay out of Tick all.
    static func dotCache(_ run: Running) -> [Cand] {
        cands(list(home.appendingPathComponent(".cache")), run).map { c in
            var c = c; let n = c.url.lastPathComponent.lowercased()
            if modelWords.contains(where: { n.contains($0) }) { c.hold = "models: downloading again takes long" }
            else if !rebuilt.contains(n) { c.hold = "not a known cache: look inside first" }
            return c
        }
    }

    /// what Tick all takes: never something held back or shown only
    static func tickAll(_ groups: [Group]) -> Set<URL> {
        Set(groups.flatMap { $0.items }.filter { $0.hold.isEmpty && !$0.locked }.map { $0.url })
    }
    /// the one line of Smart Scan: all that may go, what Tick all would take of it, and the group worth opening first
    static func verdict(_ groups: [Group]) -> (can: Int64, safe: Int64, biggest: Group?) {
        let can = groups.reduce(Int64(0)) { $0 + $1.can }, safe = groups.reduce(Int64(0)) { $0 + $1.safe }
        let top = groups.max { ($0.safe, $0.can) < ($1.safe, $1.can) }
        return (can, safe, top.flatMap { $0.can > 0 ? $0 : nil })
    }
    /// ticks that still stand after a new scan: only things that are on the page and may be ticked
    static func still(_ picked: Set<URL>, in items: [Item]) -> Set<URL> {
        picked.intersection(items.filter { !$0.locked }.map { $0.url })
    }

    // MARK: System Junk
    /// caches of package managers have their own group, not "User caches"
    static let packages: [(path: String, tool: String)] = [
        ("Library/Caches/pip", "pip"), ("Library/Caches/go-build", "go"), ("Library/Caches/Yarn", "yarn"), ("Library/Caches/pnpm", "pnpm"), ("Library/pnpm/store", "pnpm"),
        ("Library/Caches/CocoaPods", "pod"), (".cargo/registry", "cargo"), (".cargo/git", "cargo")]

    static func junk(_ run: Running = .now(), stop: Stop? = nil, arrive: Arrive? = nil, now: Date = Date()) -> [Group] {
        func at(_ p: String) -> URL { home.appendingPathComponent(p) }
        func present(_ u: URL) -> Bool { fm.fileExists(atPath: u.path) }
        func date(_ u: URL, _ k: URLResourceKey) -> Date {
            let v = try? u.resourceValues(forKeys: [k])
            return (k == .creationDateKey ? v?.creationDate : v?.contentModificationDate) ?? now
        }
        let mb: Int64 = 1_000_000
        var d: [Draft] = []
        let own = Set(["Homebrew"] + packages.filter { $0.path.hasPrefix("Library/Caches/") }.map { String($0.path.dropFirst(15)) })
        d.append(Draft(id: "caches", title: "User caches", hint: "Files that apps keep to start faster. They are made again when needed.", min: mb,
                       cands: cands(list(lib("Caches")).filter { !own.contains($0.lastPathComponent) }, run)))
        d.append(Draft(id: "logs", title: "User logs", hint: "Diaries of apps and crash reports.", min: 100_000, cands: cands(list(lib("Logs")), run)))
        let dev = ["Library/Developer/Xcode/DerivedData", "Library/Developer/Xcode/iOS DeviceSupport", "Library/Developer/CoreSimulator/Caches",
                   ".gradle/caches", ".npm/_cacache", "Library/Caches/Homebrew"].map(at).filter(present)
        d.append(Draft(id: "dev", title: "Developer junk", hint: "Build leftovers of Xcode, Gradle, npm and Homebrew. They are made again at the next build.", min: mb,
                       cands: dev.map { Cand(url: $0) } + dotCache(run)))
        let names = Set(run.names.map { $0.lowercased() })
        let pack = packages.filter { present(at($0.path)) }.map { Cand(url: at($0.path), note: "downloads of " + $0.tool, hold: names.contains($0.tool) ? "in use" : "") }
        d.append(Draft(id: "packages", title: "Package downloads", hint: "What pip, cargo, go, yarn, pnpm and CocoaPods keep. It is downloaded again when a project needs it.", min: mb, cands: pack, always: false))
        let downloads = list(at("Downloads"), hidden: false)
        func ext(_ u: URL) -> String { u.pathExtension.lowercased() }
        let old = now.addingTimeInterval(-30 * 86400)
        d.append(Draft(id: "installers", title: "Old installers", hint: "Disk images, packages and archives in Downloads older than 30 days.", min: mb,
                       cands: downloads.filter { ["dmg", "pkg", "zip", "iso"].contains(ext($0)) && date($0, .contentModificationDateKey) < old }.map { Cand(url: $0) }))
        let day = now.addingTimeInterval(-86400)
        d.append(Draft(id: "broken", title: "Broken downloads", hint: "Downloads that never finished.",
                       cands: downloads.filter { ["crdownload", "part", "download"].contains(ext($0)) }.map { Cand(url: $0, hold: date($0, .contentModificationDateKey) > day ? "may still be downloading" : "") }, always: false))
        let season = now.addingTimeInterval(-90 * 86400)
        d.append(Draft(id: "shots", title: "Old screenshots", hint: "Screenshots on the Desktop older than 90 days.",
                       cands: list(at("Desktop"), hidden: false).filter { isScreenshot($0) && date($0, .creationDateKey) < season }.map { Cand(url: $0, hold: "your pictures: look first") }, always: false))
        let archives = list(at("Library/Developer/Xcode/Archives"), hidden: false).flatMap { ext($0) == "xcarchive" ? [$0] : list($0, hidden: false) }
        d.append(Draft(id: "archives", title: "Xcode archives", hint: "Apps as they were sent out. Needed to read their crash reports.", cands: archives.map { Cand(url: $0, hold: "needed for crash reports") }, always: false))
        d.append(Draft(id: "simulators", title: "Old simulators", hint: "Simulated devices whose system is not installed any more.", cands: oldSimulators().map { Cand(url: $0.url, note: $0.name, hold: "look first") }, always: false))
        let backups = lib("Application Support/MobileSync/Backup")
        d.append(Draft(id: "backups", title: "iPhone and iPad backups", hint: "Shown only: they are removed in the Finder, on the page of the device.", cands: list(backups, hidden: false).map { Cand(url: $0, note: "shown only", locked: true) }, denied: denied(backups), always: false))
        let docker = lib("Containers/com.docker.docker/Data")
        d.append(Draft(id: "docker", title: "Docker", hint: "Shown only: images and containers are cleaned inside Docker.", min: mb, cands: present(docker) ? [Cand(url: docker, note: "shown only", locked: true)] : [], always: false))
        return fill(d, stop: stop, arrive: arrive)
    }
    /// macOS marks its own screenshots; the name is the second sign (a copy can lose the mark)
    static func isScreenshot(_ u: URL) -> Bool {
        if getxattr(u.path, "com.apple.metadata:kMDItemIsScreenCapture", nil, 0, 0, 0) > 0 { return true }
        let n = u.lastPathComponent
        return ["png", "jpg", "jpeg", "heic", "mov"].contains(u.pathExtension.lowercased()) && (n.hasPrefix("Screenshot 20") || n.hasPrefix("Screen Shot 20") || n.hasPrefix("Screen Recording 20"))
    }
    /// simulators that Xcode itself calls unavailable; Xcode there but without an answer: none
    static func oldSimulators() -> [(url: URL, name: String)] {
        let dir = lib("Developer/CoreSimulator/Devices")
        guard testHome == nil, fm.fileExists(atPath: dir.path) else { return [] }
        if NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.dt.Xcode") == nil {      // no Xcode at all: none can start
            return list(dir).filter { UUID(uuidString: $0.lastPathComponent) != nil }.map { u in
                (u, (NSDictionary(contentsOf: u.appendingPathComponent("device.plist"))?["name"] as? String ?? "simulator") + ", Xcode is not installed")
            }
        }
        let r = Sys.run("/usr/bin/xcrun", ["simctl", "list", "devices", "unavailable", "-j"])
        return simulators(json: r.out).map { (dir.appendingPathComponent($0.id), $0.name) }.filter { fm.fileExists(atPath: $0.0.path) }
    }
    static func simulators(json: String) -> [(id: String, name: String)] {
        guard let i = json.firstIndex(of: "{"), let o = try? JSONSerialization.jsonObject(with: Data(json[i...].utf8)) as? [String: Any],
              let all = o["devices"] as? [String: [[String: Any]]] else { return [] }
        return all.values.flatMap { $0 }.compactMap { v in
            guard v["isAvailable"] as? Bool == false, let id = v["udid"] as? String, UUID(uuidString: id) != nil else { return nil }
            return (id, v["name"] as? String ?? id)
        }
    }

    // MARK: Mail Attachments
    static func mail(stop: Stop? = nil) -> [Group] {
        var c: [Cand] = [], no = false
        for p in ["Containers/com.apple.mail/Data/Library/Mail Downloads", "Mail Downloads"] {
            no = no || denied(lib(p)); c += list(lib(p)).map { Cand(url: $0) }
        }
        return fill([Draft(id: "mail", title: "Mail downloads", hint: "Copies of attachments you opened in Mail. The originals stay in your mailbox.", min: 1, cands: c, denied: no)], stop: stop)
    }

    // MARK: Trash Bins
    static func trashFolders() -> [URL] {
        var t = [home.appendingPathComponent(".Trash")]
        if testHome != nil { return t }
        let uid = getuid()
        if let vols = fm.mountedVolumeURLs(includingResourceValuesForKeys: nil, options: [.skipHiddenVolumes]) {
            for v in vols where v.path != "/" { t.append(v.appendingPathComponent(".Trashes/\(uid)")) }
        }
        return t
    }
    static func trash(stop: Stop? = nil, arrive: Arrive? = nil) -> [Group] {
        let main = home.appendingPathComponent(".Trash").path
        return fill(trashFolders().map { t in
            Draft(id: t.path, title: t.path.hasPrefix("/Volumes/") ? "Trash on " + t.pathComponents[2] : "Trash", hint: "Emptying deletes these for good.",
                  cands: list(t).map { Cand(url: $0) }, denied: denied(t), always: t.path == main)
        }, stop: stop, arrive: arrive)
    }

    // MARK: Privacy
    struct Browser {
        enum Kind { case chromium, firefox, safari }
        let id: String, name: String, bundle: String, data: String, cache: String
        var kind = Kind.chromium
        /// open as an app, or as a program without a window
        func open(_ run: Running) -> Bool { run.ids.contains { $0.lowercased() == bundle.lowercased() } || run.names.contains(name) }
    }
    static let browsers = [
        Browser(id: "safari", name: "Safari", bundle: "com.apple.Safari", data: "Safari", cache: "Caches/com.apple.Safari", kind: .safari),
        Browser(id: "chrome", name: "Google Chrome", bundle: "com.google.Chrome", data: "Application Support/Google/Chrome", cache: "Caches/Google/Chrome"),
        Browser(id: "firefox", name: "Firefox", bundle: "org.mozilla.firefox", data: "Application Support/Firefox/Profiles", cache: "Caches/Firefox/Profiles", kind: .firefox),
        Browser(id: "brave", name: "Brave Browser", bundle: "com.brave.Browser", data: "Application Support/BraveSoftware/Brave-Browser", cache: "Caches/BraveSoftware/Brave-Browser"),
        Browser(id: "edge", name: "Microsoft Edge", bundle: "com.microsoft.edgemac", data: "Application Support/Microsoft Edge", cache: "Caches/Microsoft Edge"),
        Browser(id: "vivaldi", name: "Vivaldi", bundle: "com.vivaldi.Vivaldi", data: "Application Support/Vivaldi", cache: "Caches/Vivaldi"),
        Browser(id: "arc", name: "Arc", bundle: "company.thebrowser.Browser", data: "Application Support/Arc/User Data", cache: "Caches/Arc/User Data"),
        Browser(id: "opera", name: "Opera", bundle: "com.operasoftware.Opera", data: "Application Support/com.operasoftware.Opera", cache: "Caches/com.operasoftware.Opera"),
        Browser(id: "chromium", name: "Chromium", bundle: "org.chromium.Chromium", data: "Application Support/Chromium", cache: "Caches/Chromium")]
    /// the browser a file belongs to
    static func browser(of u: URL) -> Browser? {
        browsers.first { b in [b.data, b.cache].contains { u.path == lib($0).path || u.path.hasPrefix(lib($0).path + "/") } }
    }
    static func openBrowsers(_ items: [Item], _ run: Running = .now()) -> [Browser] {
        let ids = Set(items.compactMap { browser(of: $0.url)?.id })
        return browsers.filter { ids.contains($0.id) && $0.open(run) }
    }
    /// history files of the Chromium family: one row takes the file and its helpers. Open tabs (Sessions) are not among them.
    static let historyHelpers = ["History-journal", "Visited Links", "Top Sites", "Top Sites-journal", "Shortcuts", "Shortcuts-journal"]

    /// Cookies, passwords, form data, bookmarks: this page never removes a file of such a name, nor a folder that holds one.
    static let sacred = ["cookies", "login data", "web data", "logins", "key3.db", "key4.db", "signons", "formhistory", "bookmarks", "places.sqlite"]
    static func isSacred(_ name: String) -> Bool { let n = name.lowercased(); return sacred.contains { n.hasPrefix($0) } }
    static func holdsSacred(_ u: URL) -> Bool {
        if isSacred(u.lastPathComponent) { return true }
        guard let path = strdup(u.path) else { return true }
        defer { free(path) }
        var argv: [UnsafeMutablePointer<CChar>?] = [path, nil]
        guard let t = fts_open(&argv, FTS_PHYSICAL | FTS_NOCHDIR, nil) else { return true }
        defer { fts_close(t) }
        while let e = fts_read(t) {
            let info = Int32(e.pointee.fts_info)
            if info == FTS_DNR || info == FTS_ERR { return true }       // what cannot be looked into is not removed
            if info != FTS_DP, isSacred(URL(fileURLWithPath: String(cString: e.pointee.fts_path)).lastPathComponent) { return true }
        }
        return false
    }

    static let recentLists: [(file: String, title: String)] = [
        ("RecentDocuments", "Recent documents"), ("RecentApplications", "Recent applications"), ("RecentServers", "Recent servers"),
        ("RecentHosts", "Recent computers"), ("ApplicationRecentDocuments", "Open Recent menus of the apps")]
    static var recentFolder: URL { lib("Application Support/com.apple.sharedfilelist") }
    /// macOS keeps the Quick Look pictures outside the home folder; only its own tool empties them
    static var quickLook: URL? {
        if testHome != nil { return nil }
        var b = [CChar](repeating: 0, count: Int(PATH_MAX))
        guard confstr(_CS_DARWIN_USER_CACHE_DIR, &b, b.count) > 0 else { return nil }
        let dir = URL(fileURLWithPath: String(cString: b), isDirectory: true)
        return ["com.apple.quicklook.ThumbnailsAgent/com.apple.QuickLook.thumbnailcache", "com.apple.QuickLook.thumbnailcache"]
            .map { dir.appendingPathComponent($0) }.first { fm.fileExists(atPath: $0.path) }
    }

    static func privacy(_ run: Running = .now(), stop: Stop? = nil, arrive: Arrive? = nil) -> [Group] {
        func present(_ u: URL) -> Bool { fm.fileExists(atPath: u.path) }
        func folders(_ u: URL) -> [URL] { list(u, hidden: false).filter { var d: ObjCBool = false; return fm.fileExists(atPath: $0.path, isDirectory: &d) && d.boolValue } }
        var d: [Draft] = []
        let files = list(recentFolder)
        let recent = recentLists.flatMap { r in
            files.filter { $0.deletingPathExtension().lastPathComponent == "com.apple.LSSharedFileList." + r.file || $0.lastPathComponent == "com.apple.LSSharedFileList." + r.file }
                .map { Cand(url: $0, note: r.file == "ApplicationRecentDocuments" ? "one list for each app" : "a list in the Apple menu or the Finder", hold: "your list: look first", title: r.title) }
        }
        d.append(Draft(id: "recent", title: "Recent items", hint: "Lists of what you opened last. Only the lists go, never the documents. Finder favourites are not touched.", cands: recent, denied: denied(recentFolder)))
        if let q = quickLook {
            d.append(Draft(id: "quicklook", title: "Quick Look pictures", hint: "Small pictures of files you looked at, also of files that are gone. macOS empties them itself, not through the Trash, and makes them again when needed.",
                           cands: [Cand(url: q, note: "emptied by macOS, cannot be put back", title: "Thumbnail cache")]))
        }
        for b in browsers {
            let data = lib(b.data), cache = lib(b.cache), busy = b.open(run) ? "open: it has to quit first" : ""
            var c: [Cand] = [], hint = "Cookies, passwords and bookmarks are never touched."
            let no = denied(data) || denied(cache)
            func held(_ s: String) -> String { busy.isEmpty ? s : busy }
            switch b.kind {
            case .chromium:
                let names = profileNames(data)
                func who(_ dir: String) -> String { names[dir].map { "\($0) (\(dir))" } ?? dir }
                c += folders(cache).map { Cand(url: $0, note: "made again while you browse", hold: busy, title: "Cache, " + who($0.lastPathComponent)) }
                for p in [data] + folders(data) where present(p.appendingPathComponent("History")) {
                    c.append(Cand(url: p.appendingPathComponent("History"), note: "pages visited, list of downloads, addresses suggested while typing", hold: held("your history: look first"),
                                  title: "History, " + (p == data ? b.name : who(p.lastPathComponent)), also: historyHelpers.map { p.appendingPathComponent($0) }.filter(present)))
                }
                hint += " With sync on, history can come back from the account."
            case .firefox:
                c += folders(cache).map { Cand(url: $0, note: "made again while you browse", hold: busy, title: "Cache, " + $0.lastPathComponent) }
                c += folders(data).map { $0.appendingPathComponent("places.sqlite") }.filter(present).map {
                    Cand(url: $0, note: "shown only: Firefox keeps the bookmarks in the same file. Clear the history inside Firefox.", locked: true, title: "History and bookmarks, " + $0.deletingLastPathComponent().lastPathComponent)
                }
            case .safari:
                if present(cache), !denied(cache) { c.append(Cand(url: cache, note: "made again while you browse", hold: busy, title: "Cache")) }
                let h = data.appendingPathComponent("History.db")
                if present(h) {
                    c.append(Cand(url: h, note: "pages visited", hold: held("your history: look first"), title: "History", also: ["History.db-wal", "History.db-shm", "History.db-lock"].map { data.appendingPathComponent($0) }.filter(present)))
                }
                hint += " With iCloud on, history can come back from the account."
            }
            d.append(Draft(id: b.id, title: b.name, hint: hint, min: 1, cands: c, denied: no, always: false))
        }
        return fill(d, stop: stop, arrive: arrive)
    }
    /// the names people gave to their profiles
    static func profileNames(_ data: URL) -> [String: String] {
        guard let f = try? Data(contentsOf: data.appendingPathComponent("Local State")), let o = try? JSONSerialization.jsonObject(with: f) as? [String: Any],
              let all = (o["profile"] as? [String: Any])?["info_cache"] as? [String: [String: Any]] else { return [:] }
        return all.compactMapValues { $0["name"] as? String }
    }
    /// macOS empties the pictures a moment after its tool has answered: wait until the size has fallen and stands still, at most `tries` looks
    static func settled(_ before: Int64, tries: Int = 40, pause: Double = 0.25, _ look: () -> Int64) -> Int64 {
        var last = look()
        for _ in 0..<tries {
            Thread.sleep(forTimeInterval: pause)
            let n = look()
            if n == last && n < before { return n }
            last = n
        }
        return last
    }
    /// what the question before Clear says about getting things back
    static func clearText(quickLook ql: Bool, others: Bool) -> String {
        (others ? "They go to the Trash and can be put back until it is emptied." : "") + (ql ? (others ? " " : "") + "The Quick Look pictures are emptied by macOS and cannot be put back." : "")
    }
    /// The Privacy page's way out. Looks again at the moment of removal: an open browser keeps its files, and nothing that is or
    /// holds cookies, passwords or bookmarks goes.
    static func clear(_ items: [Item], _ run: Running = .now()) -> Result {
        var r = Result(), lists = false
        for i in items {
            if i.locked { r.failed.append(i.name + " (shown only)"); continue }
            if let q = quickLook, i.url == q {
                let before = size(q), a = Sys.run("/usr/bin/qlmanage", ["-r", "cache"]), after = a.status == 0 ? settled(before) { size(q) } : before
                if a.status == 0 { r.done += 1; r.bytes += Swift.max(0, before - after); r.notes.append("Quick Look pictures: \(bytes(before)) before, \(bytes(after)) after") }
                else { r.failed.append(i.name + ": " + a.out.trimmingCharacters(in: .whitespacesAndNewlines)) }
                continue
            }
            let b = browser(of: i.url), list = i.url.deletingLastPathComponent().path == recentFolder.path && i.url.lastPathComponent.contains("Recent")
            guard b != nil || list else { r.failed.append(i.name + " (not a thing of this page)"); continue }
            if let b, b.open(run) { r.failed.append("\(i.name): \(b.name) is open"); continue }
            if ([i.url] + i.also).contains(where: { holdsSacred($0) }) { r.failed.append(i.name + ": holds cookies, passwords or bookmarks, left alone"); continue }
            // the helpers first: when one of them fails the main file, and with it the row, is still there
            let t = toTrash(i.also + [i.url])
            r.bytes += t.bytes; r.failed += t.failed; r.notes += t.notes
            if t.failed.isEmpty { r.done += 1; lists = lists || list }
        }
        // the lists also live in the memory of their keeper; macOS starts it again by itself
        if lists && testHome == nil { _ = Sys.run("/usr/bin/killall", ["sharedfilelistd"]) }
        return r
    }

    // MARK: Large & Old Files
    static let bundles = ["photoslibrary", "fcpbundle", "dvr", "dra", "imovielibrary", "tvlibrary", "musiclibrary", "logicx", "band"]
    static func large(min: Int64 = 100_000_000, limit: Int = 5000, stop: Stop? = nil, arrive: (([Item]) -> Void)? = nil) -> [Item] {
        var out: [Item] = [], last = Date()
        let lock = NSLock()
        func keep(_ i: Item) {
            lock.lock(); defer { lock.unlock() }
            out.append(i)
            if let arrive, Date().timeIntervalSince(last) > 0.3 { last = Date(); arrive(out.sorted { $0.size > $1.size }) }
        }
        let keys: [URLResourceKey] = [.isRegularFileKey, .isDirectoryKey, .contentAccessDateKey, .isPackageKey, .fileSizeKey]
        let skip = ["Library", ".Trash", "Applications"]
        guard let top = try? fm.contentsOfDirectory(at: home, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) else { return [] }
        let df = DateFormatter(); df.dateStyle = .medium
        func add(_ f: URL, _ v: URLResourceValues, package: Bool) {
            if package && denied(f) { keep(Item(url: f, size: 0, note: "needs Full Disk Access to be measured", locked: true)); return }
            if !package && Int64(v.fileSize ?? 0) < min { return }      // a file never takes much more than its length
            let s = walk(f.path, Seen(), stop); guard s >= min, stop?.on != true else { return }
            keep(Item(url: f, size: s, note: (package ? "one library or project, " : "") + (v.contentAccessDate.map { "opened " + df.string(from: $0) } ?? "never opened"), opened: v.contentAccessDate))
        }
        /// true: a package, taken as one thing and not entered
        func take(_ f: URL) -> Bool {
            guard let v = try? f.resourceValues(forKeys: Set(keys)) else { return false }
            if v.isDirectory == true, v.isPackage == true || bundles.contains(f.pathExtension.lowercased()) { add(f, v, package: true); return true }
            if v.isRegularFile == true { add(f, v, package: false) }
            return false
        }
        // the folders two levels down are shared between the workers: his Developer folder alone is most of the work
        var parts: [URL] = []
        for t in top where !skip.contains(t.lastPathComponent) && !take(t) {
            var st = stat(); guard lstat(t.path, &st) == 0, st.st_mode & S_IFMT == S_IFDIR else { continue }     // a link is not followed
            for f in list(t, hidden: false) where !take(f) { parts.append(f) }
        }
        DispatchQueue.concurrentPerform(iterations: parts.count) { i in
            if stop?.on == true { return }
            var st = stat(); guard lstat(parts[i].path, &st) == 0, st.st_mode & S_IFMT == S_IFDIR else { return }
            guard let e = fm.enumerator(at: parts[i], includingPropertiesForKeys: keys, options: [.skipsHiddenFiles, .skipsPackageDescendants], errorHandler: { _, _ in true }) else { return }
            for case let f as URL in e {
                if stop?.on == true { return }
                if take(f) { e.skipDescendants() }
            }
        }
        return Array(out.sorted { $0.size > $1.size }.prefix(limit))
    }
    /// the list as he wants to see it; months 0 = opened whenever
    static func show(_ items: [Item], min: Int64, months: Int, oldestFirst: Bool, now: Date = Date()) -> [Item] {
        let edge = Calendar.current.date(byAdding: .month, value: -months, to: now) ?? now
        let l = items.filter { $0.locked ? months == 0 : $0.size >= min && (months == 0 || ($0.opened ?? .distantPast) < edge) }
        return oldestFirst ? l.sorted { ($0.opened ?? .distantPast) < ($1.opened ?? .distantPast) } : l.sorted { $0.size > $1.size }
    }

    // MARK: Uninstaller
    static var appFolders: [URL] {
        (testHome == nil ? [URL(fileURLWithPath: "/Applications")] : []) + [home.appendingPathComponent("Applications")]
    }
    /// Apple's own apps and this app are not offered
    static func mayUninstall(_ id: String?) -> Bool {
        guard let id = id?.lowercased() else { return true }
        return !id.hasPrefix("com.apple.") && id != (Bundle.main.bundleIdentifier ?? "community.auroville.maccleaner").lowercased() && id != "community.auroville.maccleaner"
    }
    static func apps(stop: Stop? = nil, arrive: (([Item]) -> Void)? = nil) -> [Item] {
        var c: [Cand] = []
        for a in appFolders.flatMap({ list($0, hidden: false) }) where a.pathExtension == "app" {
            let b = Bundle(url: a); guard mayUninstall(b?.bundleIdentifier) else { continue }
            let v = (b?.infoDictionary?["CFBundleShortVersionString"] as? String) ?? ""
            c.append(Cand(url: a, note: v.isEmpty ? "" : "version " + v))
        }
        let hand: Arrive? = arrive.map { a in { g in a(g[0].items) } }
        return fill([Draft(id: "apps", title: "", hint: "", cands: c)], stop: stop, arrive: hand)[0].items
    }
    /// the identifiers of every installed app, also one folder deeper (/Applications/Utilities)
    static func installed() -> Set<String> {
        var ids = Set<String>()
        for u in appFolders.flatMap({ list($0, hidden: false) }) {
            for a in u.pathExtension == "app" ? [u] : list(u, hidden: false).filter({ $0.pathExtension == "app" }) {
                if let id = Bundle(url: a)?.bundleIdentifier { ids.insert(id.lowercased()) }
            }
        }
        return ids
    }
    static let keeps = ["Application Support", "Caches", "Preferences", "Preferences/ByHost", "Saved Application State", "Containers", "Group Containers",
                        "HTTPStorages", "WebKit", "Logs", "Application Scripts", "Cookies"]
    /// the identifier a Library name carries: "group.org.x.app" and "AB12CD34EF.org.x.app" belong to org.x.app
    static func identifier(_ name: String) -> String {
        var n = name.lowercased()
        if let dot = name.firstIndex(of: "."), name.distance(from: name.startIndex, to: dot) == 10, name[..<dot].allSatisfy({ $0.isNumber || ($0.isUppercase && $0.isASCII) }) { n = String(n.dropFirst(11)) }
        for p in ["group.", "groups."] where n.hasPrefix(p) { n = String(n.dropFirst(p.count)) }
        for e in [".plist", ".savedstate", ".binarycookies"] where n.hasSuffix(e) { n = String(n.dropLast(e.count)) }
        return n
    }
    static func belongs(_ name: String, to id: String) -> Bool { name == id || name.hasPrefix(id + ".") }
    /// What an app leaves in the Library: found by its bundle identifier, never by a loose name. A name that fits another
    /// installed app better (org.x.app.beta) stays with that one.
    static func leftovers(of app: URL) -> [Item] {
        guard let id = Bundle(url: app)?.bundleIdentifier?.lowercased(), id.count > 5, id.contains(".") else { return [] }
        let others = installed().filter { $0 != id && $0.hasPrefix(id + ".") }
        func mine(_ n: String) -> Bool { belongs(n, to: id) && !others.contains { belongs(n, to: $0) } }
        var urls = keeps.flatMap { list(lib($0)) }.filter { mine(identifier($0.lastPathComponent)) }
        urls += list(lib("LaunchAgents")).filter { u in
            guard u.pathExtension == "plist" else { return false }
            let label = (NSDictionary(contentsOf: u)?["Label"] as? String)?.lowercased() ?? ""
            return mine(label) || mine(identifier(u.lastPathComponent))
        }
        return fill([Draft(id: "left", title: "", hint: "", cands: urls.map { Cand(url: $0) })])[0].items
    }
    /// Library folders and settings that carry an app identifier nobody on this Mac has any more
    static func orphans(_ run: Running = .now(), stop: Stop? = nil, arrive: Arrive? = nil) -> [Group] {
        let ids = installed().union(run.ids.map { $0.lowercased() })
        func maker(_ s: String) -> String { s.split(separator: ".").prefix(2).joined(separator: ".") }
        let makers = Set(ids.map(maker))
        var known: [String: Bool] = [:]
        func lives(_ n: String) -> Bool {
            if let k = known[n] { return k }
            var yes = ids.contains { belongs(n, to: $0) || $0.hasPrefix(n + ".") }
            if !yes && testHome == nil {       // an app anywhere else that macOS knows of
                var parts = n.split(separator: ".")
                while !yes && parts.count >= 3 {
                    if let u = NSWorkspace.shared.urlForApplication(withBundleIdentifier: parts.joined(separator: ".")), !u.path.contains("/.Trash") { yes = true }
                    parts.removeLast()
                }
            }
            known[n] = yes; return yes
        }
        var c: [Cand] = []
        for u in keeps.flatMap({ list(lib($0), hidden: false) }) {
            if stop?.on == true { break }
            let n = identifier(u.lastPathComponent)
            guard n.range(of: #"^[a-z]{2,12}(\.[a-z0-9_-]+){2,}$"#, options: .regularExpression) != nil, !n.hasPrefix("com.apple."), !lives(n) else { continue }
            // a group container is shared by the apps of one maker: while one of them is here it is in use (djay's own library)
            if makers.contains(maker(n)) && u.deletingLastPathComponent().lastPathComponent == "Group Containers" { continue }
            c.append(Cand(url: u, hold: makers.contains(maker(n)) ? "same maker as an installed app" : ""))
        }
        return fill([Draft(id: "orphans", title: "Leftovers", hint: "No app with this identifier was found on this Mac. A plug-in or a small tool may still use it: look before you tick.", cands: c)], stop: stop, arrive: arrive)
    }
    /// another copy of the same app: then what it keeps in the Library stays
    static func twin(of app: URL) -> URL? {
        guard let id = Bundle(url: app)?.bundleIdentifier else { return nil }
        return appFolders.flatMap { (try? fm.contentsOfDirectory(at: $0, includingPropertiesForKeys: nil)) ?? [] }
            .first { $0.pathExtension == "app" && $0.standardizedFileURL.path != app.standardizedFileURL.path && Bundle(url: $0)?.bundleIdentifier == id }
    }
    /// the app first; its leftovers only when the app itself went
    static func uninstall(_ app: URL, leftovers left: [Item]) -> Result {
        guard mayUninstall(Bundle(url: app)?.bundleIdentifier), app.pathExtension == "app",
              appFolders.contains(where: { real($0.path) == real(app.deletingLastPathComponent().path) }) else {
            return Result(failed: [app.lastPathComponent + " (not an app this program may remove)"])
        }
        let n = size(app)
        do { try trashOne(app) } catch {
            var why = error.localizedDescription
            // an installer left the app owned by root: the Finder asks for the password there, and so does this program
            if foreign(app) {
                if let no = makeMine(app) { why = no }
                else { do { try trashOne(app); why = "" } catch { why = error.localizedDescription + " Allow Mac Cleaner in System Settings, Privacy & Security, App Management, then try again." } }
            }
            if !why.isEmpty {
                return Result(failed: [app.lastPathComponent + ": " + why], notes: left.isEmpty ? [] : ["Its settings and files in the Library were left alone."])
            }
        }
        var r = toTrash(left.map { $0.url }); r.done += 1; r.bytes += n
        return r
    }

    /// a real folder that belongs to another user (root, as a rule): moving it needs an administrator
    static func foreign(_ u: URL) -> Bool {
        if let f = foreignTest { return f(u) }
        var st = stat()
        return lstat(u.path, &st) == 0 && (st.st_mode & S_IFMT) == S_IFDIR && st.st_uid != getuid()
    }
    /// tests put their own administrator here
    static var administrator: ((URL) -> String?)? = nil
    static var foreignTest: ((URL) -> Bool)? = nil
    /// The macOS password window, once: the app becomes yours, then it can go to the Trash like any other. nil when it worked.
    static func makeMine(_ app: URL) -> String? {
        if let a = administrator { return a(app) }
        guard testHome == nil else { return "it belongs to another user" }
        let path = app.path.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
        let name = app.deletingPathExtension().lastPathComponent.replacingOccurrences(of: "\\", with: "").replacingOccurrences(of: "\"", with: "")
        let src = "do shell script \"/usr/sbin/chown -RPh \(getuid()) \" & quoted form of \"\(path)\" with prompt \"\(name) was installed by an administrator. Mac Cleaner needs your password to move it to the Trash.\" with administrator privileges"
        var err: NSDictionary?
        NSAppleScript(source: src)?.executeAndReturnError(&err)
        guard let e = err else { return foreign(app) ? "it still belongs to another user" : nil }
        if (e[NSAppleScript.errorNumber] as? Int) == -128 { return "it was installed by an administrator and the password was not given, left alone" }
        return (e[NSAppleScript.errorMessage] as? String) ?? "the administrator step failed"
    }

    // MARK: Extensions
    static func extensions(stop: Stop? = nil, arrive: Arrive? = nil) -> [Group] {
        func group(_ id: String, _ title: String, _ hint: String, _ paths: [String]) -> Draft {
            var c: [Cand] = []
            for p in paths where !(p.hasPrefix("/") && testHome != nil) {
                for u in list(p.hasPrefix("/") ? URL(fileURLWithPath: p) : lib(p), hidden: false) {
                    let fixed = p.hasPrefix("/") || id == "audio"
                    c.append(Cand(url: u, note: fixed ? "shown only, " + u.deletingLastPathComponent().path.replacingOccurrences(of: home.path, with: "~") : "", locked: fixed))
                }
            }
            return Draft(id: id, title: title, hint: hint, cands: c)
        }
        return fill([
            group("agents", "Launch agents (yours)", "Small programs that start by themselves when you log in.", ["LaunchAgents"]),
            group("agentsAll", "Launch agents and daemons (all users)", "Shown only: removing these needs an administrator, do it with Clean Start.", ["/Library/LaunchAgents", "/Library/LaunchDaemons"]),
            group("panes", "Preference panes", "Extra pages in System Settings.", ["PreferencePanes", "/Library/PreferencePanes"]),
            group("ql", "Quick Look and Spotlight plug-ins", "Previews and search helpers added by apps.", ["QuickLook", "/Library/QuickLook", "Spotlight", "/Library/Spotlight"]),
            group("audio", "Audio plug-ins", "Shown only: your instruments and effects.", ["Audio/Plug-Ins/Components", "/Library/Audio/Plug-Ins/Components", "/Library/Audio/Plug-Ins/VST3"]),
            group("internet", "Internet plug-ins and services", "Browser plug-ins and Services menu items.", ["Internet Plug-Ins", "/Library/Internet Plug-Ins", "Services"])
        ], stop: stop, arrive: arrive)
    }

    // MARK: removing
    struct Result {
        var done = 0
        var failed: [String] = []
        var notes: [String] = []
        var bytes: Int64 = 0
    }
    /// inside the home folder for real: also when a folder on the way is a link to somewhere else
    static func inHome(_ u: URL) -> Bool {
        let p = u.standardizedFileURL, up = real(p.deletingLastPathComponent().path), h = real(home.path)
        return p.lastPathComponent != ".." && p.path != home.path && (up == h || up.hasPrefix(h + "/"))
    }
    static func trashOne(_ u: URL) throws {
        guard testHome != nil else { try fm.trashItem(at: u, resultingItemURL: nil); return }
        let bin = home.appendingPathComponent(".Trash"); try fm.createDirectory(at: bin, withIntermediateDirectories: true)
        var to = bin.appendingPathComponent(u.lastPathComponent), k = 2
        while fm.fileExists(atPath: to.path) { to = bin.appendingPathComponent("\(k) " + u.lastPathComponent); k += 1 }
        try fm.moveItem(at: u, to: to)
    }
    @discardableResult static func toTrash(_ urls: [URL]) -> Result {
        var r = Result()
        for u in urls {
            guard inHome(u) else { r.failed.append(u.lastPathComponent + " (outside your home folder)"); continue }
            let n = size(u)
            let agent = u.pathExtension == "plist" && u.deletingLastPathComponent().path == lib("LaunchAgents").path
            // a launch agent keeps running until logout unless it is unloaded while its file is still there
            if agent, Sys.run("/bin/launchctl", ["bootout", "gui/\(getuid())", u.path]).status == 0 { r.notes.append(u.lastPathComponent + ": stopped") }
            do { try trashOne(u); r.done += 1; r.bytes += n } catch { r.failed.append(u.lastPathComponent + ": " + error.localizedDescription) }
        }
        return r
    }
    /// Empty Trash: only things that lie directly in a Trash folder
    static func emptyTrash(_ urls: [URL]) -> Result {
        var r = Result(); let bins = Set(trashFolders().map { real($0.path) })
        for u in urls {
            guard bins.contains(real(u.deletingLastPathComponent().path)) else { r.failed.append(u.lastPathComponent + " (not in the Trash)"); continue }
            let n = size(u)
            do { try fm.removeItem(at: u); r.done += 1; r.bytes += n } catch { r.failed.append(u.lastPathComponent + ": " + error.localizedDescription) }
        }
        return r
    }
    /// what he must know about a file before it is shredded; nil = an ordinary file
    static func shredWarning(_ u: URL) -> String? {
        var st = stat(); guard lstat(u.path, &st) == 0 else { return "is not there any more" }
        switch st.st_mode & S_IFMT {
        case S_IFLNK: return "is a link: only the link is deleted, the file it points to stays"
        case S_IFREG: return st.st_nlink > 1 ? "has \(st.st_nlink - 1) more name\(st.st_nlink == 2 ? "" : "s") on this disk: only this name is deleted, not overwritten, the content stays under the other" : nil
        default: return "is a folder or package: it is left alone"
        }
    }
    /// The Shredder overwrites a file once and deletes it. On the SSD of an Apple-silicon Mac that is not a guarantee the old
    /// blocks are gone, and the app says so. A link never leads it to another file; a file it could not overwrite stays.
    static func shred(_ urls: [URL]) -> Result {
        var r = Result()
        for u in urls {
            let name = u.lastPathComponent
            var st = stat(); guard lstat(u.path, &st) == 0 else { r.failed.append(name + ": is not there any more"); continue }
            let kind = st.st_mode & S_IFMT
            guard kind == S_IFREG || kind == S_IFLNK else { r.failed.append(name + ": is a folder or package, left alone"); continue }
            let n = size(u), warning = shredWarning(u)
            if warning == nil {
                let fd = open(u.path, O_WRONLY | O_NOFOLLOW)
                guard fd >= 0 else { r.failed.append(name + ": could not be overwritten (" + String(cString: strerror(errno)) + "), left alone"); continue }
                let ok = overwrite(fd, Int(st.st_size)); close(fd)
                guard ok else { r.failed.append(name + ": overwriting stopped half way, not deleted"); continue }
            }
            guard unlink(u.path) == 0 else { r.failed.append(name + ": " + String(cString: strerror(errno))); continue }
            r.done += 1; r.bytes += n
            if let warning { r.notes.append(name + " " + warning) }
        }
        return r
    }
    private static func overwrite(_ fd: Int32, _ length: Int) -> Bool {
        let block = [UInt8](repeating: 0, count: 1 << 20); var left = length
        while left > 0 {
            let k = write(fd, block, Swift.min(left, block.count))
            if k <= 0 { return false }
            left -= k
        }
        return fsync(fd) == 0
    }
}

enum Sys {
    /// Both outputs in one pipe that is read to its end: nothing can fill up and hang. errors: false leaves the error text out (for JSON).
    static func run(_ exe: String, _ args: [String], errors: Bool = true, env: [String: String] = [:]) -> (out: String, status: Int32) {
        let p = Process(); p.executableURL = URL(fileURLWithPath: exe); p.arguments = args
        let o = Pipe(); p.standardOutput = o; p.standardError = errors ? o : FileHandle.nullDevice; p.standardInput = FileHandle.nullDevice
        p.environment = ProcessInfo.processInfo.environment.merging(["PATH": "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin", "GH_PROMPT_DISABLED": "1"]) { $1 }.merging(env) { $1 }
        do { try p.run() } catch { return (error.localizedDescription, -1) }
        let d = o.fileHandleForReading.readDataToEndOfFile(); p.waitUntilExit()
        return (String(decoding: d, as: UTF8.self), p.terminationStatus)
    }
    static func sh(_ cmd: String) -> String { run("/bin/zsh", ["-c", cmd]).out }

    struct Proc: Identifiable {
        let id: Int32; let uid: UInt32; let cpu: Double; let mem: Int64; let name: String; let path: String
        /// only his own programs: nothing of root or another user, nothing of macOS, not this app
        var mayQuit: Bool {
            guard uid == getuid(), uid != 0, id > 1, id != getpid() else { return false }
            if path.hasPrefix("/usr/local/") { return true }
            return !["/System/", "/usr/", "/bin/", "/sbin/", "/Library/Apple/"].contains { path.hasPrefix($0) }
        }
    }
    static func parse(_ ps: String) -> [Proc] {
        ps.split(separator: "\n").compactMap { l in
            let f = l.split(separator: " ", maxSplits: 4, omittingEmptySubsequences: true)
            guard f.count == 5, let pid = Int32(f[0]), let u = UInt32(f[1]), let c = Double(f[2]), let r = Int64(f[3]) else { return nil }
            let path = String(f[4])
            return Proc(id: pid, uid: u, cpu: c, mem: r * 1024, name: URL(fileURLWithPath: path).lastPathComponent, path: path)
        }
    }
    static func processes() -> [Proc] { parse(sh("ps -Axo pid=,uid=,pcpu=,rss=,comm=")) }

    /// an application with all its helpers, or the processes of one name
    struct Program: Identifiable {
        let id: String, name: String, isApp: Bool
        var procs: [Proc]
        var cpu: Double { procs.reduce(0) { $0 + $1.cpu } }
        var mem: Int64 { procs.reduce(0) { $0 + $1.mem } }
        /// an app quits as a whole; of several loose processes each one is quit by itself
        var mayQuit: Bool { !procs.contains { $0.id == getpid() } && (isApp ? procs.contains { $0.mayQuit } : procs.count == 1 && procs[0].mayQuit) }
    }
    /// the outermost .app a path lies in
    static func appPath(_ path: String) -> String? {
        guard path.hasPrefix("/"), let r = path.range(of: ".app/") else { return nil }
        return String(path[..<r.lowerBound]) + ".app"
    }
    static func programs(_ all: [Proc], byMemory: Bool) -> [Program] {
        var d: [String: Program] = [:]
        for p in all {
            let app = appPath(p.path), key = app ?? p.name
            if d[key] == nil { d[key] = Program(id: key, name: app.map { String(URL(fileURLWithPath: $0).lastPathComponent.dropLast(4)) } ?? p.name, isApp: app != nil, procs: []) }
            d[key]!.procs.append(p)
        }
        return d.values.map { g in var g = g; g.procs.sort { byMemory ? $0.mem > $1.mem : $0.cpu > $1.cpu }; return g }
            .sorted { a, b in byMemory ? (a.mem, a.name) > (b.mem, b.name) : (a.cpu, a.mem, a.name) > (b.cpu, b.mem, b.name) }
    }
    /// the number may belong to another program by the time he answers the question
    static func same(_ p: Proc) -> Bool {
        sh("ps -o comm= -p \(p.id)").trimmingCharacters(in: .whitespacesAndNewlines) == p.path.trimmingCharacters(in: .whitespaces)
    }

    static let lsregister = "/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"
    /// newer systems took -kill away: ask the tool itself what it knows
    static func launchServicesCommand(help: String) -> String {
        help.contains("-kill") ? lsregister + " -kill -r -all local,user" : lsregister + " -r -f -all local,user"
    }

    /// "used = 7958.00M" of vm.swapusage in bytes
    static func swapBytes(_ s: String) -> Int64 {
        guard let r = s.range(of: #"used = [\d.,]+[KMGT]"#, options: .regularExpression) else { return 0 }
        let t = s[r].dropFirst(7), unit: [Character: Double] = ["K": 1024, "M": 1048576, "G": 1073741824, "T": 1099511627776]
        return Int64((Double(t.dropLast().replacingOccurrences(of: ",", with: ".")) ?? 0) * (unit[t.last ?? "M"] ?? 1048576))
    }
    struct Health { var diskTotal: Int64 = 0, diskFree: Int64 = 0, memTotal: Int64 = 0, memFreePct = 0, swapUsed: Int64 = 0, load = "", uptime = "" }
    static func health() -> Health {
        var h = Health()
        if let v = try? Disk.home.resourceValues(forKeys: [.volumeTotalCapacityKey, .volumeAvailableCapacityForImportantUsageKey]) {
            h.diskTotal = Int64(v.volumeTotalCapacity ?? 0); h.diskFree = v.volumeAvailableCapacityForImportantUsage ?? 0
        }
        h.memTotal = Int64(ProcessInfo.processInfo.physicalMemory)
        h.memFreePct = number("kern.memorystatus_level") ?? 0      // the percentage `memory_pressure` prints
        h.swapUsed = swapBytes(sh("sysctl -n vm.swapusage"))
        var l = [Double](repeating: 0, count: 3); getloadavg(&l, 3); h.load = String(format: "%.1f", l[0])
        let up = Int(ProcessInfo.processInfo.systemUptime); h.uptime = up >= 86400 ? "\(up / 86400) d \(up % 86400 / 3600) h" : "\(up / 3600) h \(up % 3600 / 60) min"
        return h
    }
    static func number(_ name: String) -> Int? {
        var v: Int32 = 0, n = MemoryLayout<Int32>.size
        return sysctlbyname(name, &v, &n, nil, 0) == 0 ? Int(v) : nil
    }

    /// what the menu bar shows: cheap enough to be read every few seconds, no other program is started
    struct Pulse {
        enum Level { case good, busy, bad }
        var diskFree: Int64, diskTotal: Int64, memFreePct: Int
        var pressure: Int            // macOS's own word for it: 1 normal, 2 warning, 4 critical
        var load: Double, cores: Int
        /// "464 GB 53% 27": free disk, free memory, load
        var words: String {
            let gb = Double(diskFree) / 1e9
            return (gb >= 1000 ? String(format: "%.1f TB", gb / 1000) : "\(Int(gb)) GB") + " \(memFreePct)% " + String(format: load < 9.95 ? "%.1f" : "%.0f", load)
        }
        /// the worst thing first
        private var verdict: (String, Level) {
            if pressure >= 4 { return ("MEMORY FULL", .bad) }
            if diskFree < 10_000_000_000 { return ("DISK FULL", .bad) }
            if pressure >= 2 { return ("MEMORY TIGHT", .busy) }
            if diskFree < 25_000_000_000 { return ("DISK LOW", .busy) }
            return load >= Double(cores) ? ("BUSY", .busy) : ("CALM", .good)
        }
        var state: String { verdict.0 }
        var level: Level { verdict.1 }
        var lines: [String] {
            ["Disk: \(bytes(diskFree)) free of \(bytes(diskTotal))",
             "Memory: \(memFreePct)% free, pressure " + (pressure >= 4 ? "critical" : pressure >= 2 ? "high" : "normal"),
             "Load: " + String(format: "%.1f", load) + " (under \(cores) is calm)"]
        }
    }
    static func pulse() -> Pulse {
        // a fresh URL each time: a URL remembers the values it was asked for
        let v = try? URL(fileURLWithPath: Disk.home.path).resourceValues(forKeys: [.volumeTotalCapacityKey, .volumeAvailableCapacityForImportantUsageKey])
        var l = [Double](repeating: 0, count: 3); getloadavg(&l, 3)
        return Pulse(diskFree: v?.volumeAvailableCapacityForImportantUsage ?? 0, diskTotal: Int64(v?.volumeTotalCapacity ?? 0), memFreePct: number("kern.memorystatus_level") ?? 0,
                     pressure: number("kern.memorystatus_vm_pressure_level") ?? 1, load: l[0], cores: ProcessInfo.processInfo.activeProcessorCount)
    }
}

func bytes(_ n: Int64) -> String { ByteCountFormatter.string(fromByteCount: n, countStyle: .file) }
/// memory is counted in 1024s: 16 GB, not 17.18
func memory(_ n: Int64) -> String { ByteCountFormatter.string(fromByteCount: n, countStyle: .memory) }
