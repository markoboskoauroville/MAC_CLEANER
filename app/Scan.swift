// Scan.swift: what Mac Cleaner looks at and what it may remove. Everything it removes goes to the Trash first (it can be
// put back), except Empty Trash and the Shredder, which ask and then delete for good. Nothing outside the user's home
// folder is ever removed, and nothing is removed without a tick and a click.
import Foundation
import AppKit

struct Item: Identifiable, Hashable {
    let id = UUID()
    let url: URL
    var size: Int64
    var note = ""
    var hold = ""            // why Tick all leaves it out ("in use"); he can still tick it himself
    var locked = false       // shown only: this app never removes it, so there is no tick
    var opened: Date? = nil
    var name: String { url.lastPathComponent }
}

struct Group: Identifiable {
    let id: String
    let title: String
    let hint: String
    var items: [Item] = []
    var denied = false       // macOS does not let us read it: "needs Full Disk Access", never "Zero KB"
    var total: Int64 { items.reduce(0) { $0 + $1.size } }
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

    /// the size on disk of a file or of everything under a folder, as `du` counts it: blocks really used, a file with several
    /// hard links once, symbolic links never followed
    static func size(_ u: URL) -> Int64 {
        guard let path = strdup(u.path) else { return 0 }
        defer { free(path) }
        var argv: [UnsafeMutablePointer<CChar>?] = [path, nil]
        guard let t = fts_open(&argv, FTS_PHYSICAL | FTS_NOCHDIR, nil) else { return 0 }
        defer { fts_close(t) }
        struct FileID: Hashable { let dev: dev_t; let ino: UInt64 }
        var seen = Set<FileID>(), n: Int64 = 0
        while let e = fts_read(t) {
            let info = Int32(e.pointee.fts_info)
            guard info != FTS_DP, info != FTS_DNR, info != FTS_NS, info != FTS_ERR, let st = e.pointee.fts_statp?.pointee else { continue }
            if info != FTS_D && st.st_nlink > 1 && !seen.insert(FileID(dev: st.st_dev, ino: st.st_ino)).inserted { continue }
            n += Int64(st.st_blocks) * 512
        }
        return n
    }

    /// the things directly inside a folder, each with its size, largest first
    static func children(_ u: URL, min: Int64 = 0, hidden: Bool = true) -> [Item] {
        let opts: FileManager.DirectoryEnumerationOptions = hidden ? [] : [.skipsHiddenFiles]
        guard let c = try? fm.contentsOfDirectory(at: u, includingPropertiesForKeys: nil, options: opts) else { return [] }
        return c.map { Item(url: $0, size: size($0)) }.filter { $0.size >= min }.sorted { $0.size > $1.size }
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
    static func marked(_ items: [Item], _ run: Running) -> [Item] {
        items.map { i in var i = i; if i.hold.isEmpty, run.uses(i.name) { i.hold = "in use" }; return i }
    }

    static let modelWords = ["huggingface", "torch", "whisper", "ollama", "lm-studio", "gpt4all", "speechbrain", "ecapa", "clip", "u2net"]
    static let rebuilt = ["fontconfig", "pip", "uv", "mesa_shader_cache", "pre-commit", "yarn", "go-build", "node", "node-gyp", "typescript", "matplotlib", "bazel", "deno"]
    /// ~/.cache is not one thing: every folder in it on its own line. Models and what we do not know stay out of Tick all.
    static func dotCache() -> [Item] {
        children(home.appendingPathComponent(".cache"), min: 1_000_000).map { i in
            var i = i; let n = i.name.lowercased()
            if modelWords.contains(where: { n.contains($0) }) { i.hold = "models: downloading again takes long" }
            else if !rebuilt.contains(n) { i.hold = "not a known cache: look inside first" }
            return i
        }
    }

    /// what Tick all takes: never something held back or shown only
    static func tickAll(_ groups: [Group]) -> Set<URL> {
        Set(groups.flatMap { $0.items }.filter { $0.hold.isEmpty && !$0.locked }.map { $0.url })
    }
    /// ticks that still stand after a new scan: only things that are on the page and may be ticked
    static func still(_ picked: Set<URL>, in items: [Item]) -> Set<URL> {
        picked.intersection(items.filter { !$0.locked }.map { $0.url })
    }

    // MARK: System Junk
    static func junk(_ run: Running = .now()) -> [Group] {
        var g: [Group] = []
        g.append(Group(id: "caches", title: "User caches", hint: "Files that apps keep to start faster. They are made again when needed.",
                       items: marked(children(lib("Caches"), min: 1_000_000).filter { $0.name != "Homebrew" }, run)))
        g.append(Group(id: "logs", title: "User logs", hint: "Diaries of apps and crash reports.",
                       items: marked(children(lib("Logs"), min: 100_000), run)))
        var dev: [Item] = []
        for p in ["Library/Developer/Xcode/DerivedData", "Library/Developer/Xcode/iOS DeviceSupport", "Library/Developer/CoreSimulator/Caches",
                  ".gradle/caches", ".npm/_cacache", "Library/Caches/Homebrew"] {
            let u = home.appendingPathComponent(p); let s = size(u)
            if s > 1_000_000 { dev.append(Item(url: u, size: s)) }
        }
        dev += marked(dotCache(), run)
        g.append(Group(id: "dev", title: "Developer junk", hint: "Build leftovers of Xcode, Gradle, npm and Homebrew. They are made again at the next build.", items: dev.sorted { $0.size > $1.size }))
        let old = Date().addingTimeInterval(-30 * 86400)
        let inst = children(home.appendingPathComponent("Downloads"), min: 1_000_000, hidden: false).filter {
            ["dmg", "pkg", "zip", "iso"].contains($0.url.pathExtension.lowercased()) &&
            ((try? $0.url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? Date()) < old
        }
        g.append(Group(id: "installers", title: "Old installers", hint: "Disk images, packages and archives in Downloads older than 30 days.", items: inst))
        return g
    }

    // MARK: Mail Attachments
    static func mail() -> [Group] {
        var items: [Item] = [], no = false
        for p in ["Containers/com.apple.mail/Data/Library/Mail Downloads", "Mail Downloads"] {
            no = no || denied(lib(p)); items += children(lib(p), min: 1)
        }
        return [Group(id: "mail", title: "Mail downloads", hint: "Copies of attachments you opened in Mail. The originals stay in your mailbox.", items: items.sorted { $0.size > $1.size }, denied: no)]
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
    static func trash() -> [Group] {
        trashFolders().compactMap { t in
            let it = children(t), no = denied(t)
            if it.isEmpty && !no && t.path != home.appendingPathComponent(".Trash").path { return nil }
            let name = t.path.hasPrefix("/Volumes/") ? "Trash on " + t.pathComponents[2] : "Trash"
            return Group(id: t.path, title: name, hint: "Emptying deletes these for good.", items: it, denied: no)
        }
    }

    // MARK: Large & Old Files
    static let bundles = ["photoslibrary", "fcpbundle", "dvr", "dra", "imovielibrary", "tvlibrary", "musiclibrary", "logicx", "band"]
    static func large(min: Int64 = 100_000_000, limit: Int = 5000) -> [Item] {
        var out: [Item] = []
        let keys: [URLResourceKey] = [.isRegularFileKey, .isDirectoryKey, .contentAccessDateKey, .isPackageKey, .fileSizeKey]
        let skip = ["Library", ".Trash", "Applications"]
        guard let top = try? fm.contentsOfDirectory(at: home, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) else { return [] }
        let df = DateFormatter(); df.dateStyle = .medium
        func add(_ f: URL, _ v: URLResourceValues, package: Bool) {
            if package && denied(f) { out.append(Item(url: f, size: 0, note: "needs Full Disk Access to be measured", locked: true)); return }
            if !package && Int64(v.fileSize ?? 0) < min { return }      // a file never takes much more than its length
            let s = size(f); guard s >= min else { return }
            out.append(Item(url: f, size: s, note: (package ? "one library or project, " : "") + (v.contentAccessDate.map { "opened " + df.string(from: $0) } ?? "never opened"), opened: v.contentAccessDate))
        }
        /// true: a package, taken as one thing and not entered
        func take(_ f: URL) -> Bool {
            guard let v = try? f.resourceValues(forKeys: Set(keys)) else { return false }
            if v.isDirectory == true, v.isPackage == true || bundles.contains(f.pathExtension.lowercased()) { add(f, v, package: true); return true }
            if v.isRegularFile == true { add(f, v, package: false) }
            return false
        }
        for t in top where !skip.contains(t.lastPathComponent) {
            if take(t) { continue }
            guard let e = fm.enumerator(at: t, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles, .skipsPackageDescendants], errorHandler: { _, _ in true }) else { continue }
            for case let f as URL in e where take(f) { e.skipDescendants() }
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
    static func apps() -> [Item] {
        var out: [Item] = []
        for d in appFolders {
            guard let c = try? fm.contentsOfDirectory(at: d, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) else { continue }
            for a in c where a.pathExtension == "app" && mayUninstall(Bundle(url: a)?.bundleIdentifier) {
                let v = (Bundle(url: a)?.infoDictionary?["CFBundleShortVersionString"] as? String) ?? ""
                out.append(Item(url: a, size: size(a), note: v.isEmpty ? "" : "version " + v))
            }
        }
        return out.sorted { $0.size > $1.size }
    }
    /// what an app leaves in the Library: found by its bundle identifier, never by a loose name
    static func leftovers(of app: URL) -> [Item] {
        guard let id = Bundle(url: app)?.bundleIdentifier, id.count > 5 else { return [] }
        var out: [Item] = []
        for p in ["Application Support/\(id)", "Caches/\(id)", "Preferences/\(id).plist", "Saved Application State/\(id).savedState", "Containers/\(id)",
                  "HTTPStorages/\(id)", "WebKit/\(id)", "Logs/\(id)", "LaunchAgents/\(id).plist", "Application Scripts/\(id)", "Cookies/\(id).binarycookies"] {
            let u = lib(p)
            if fm.fileExists(atPath: u.path) { out.append(Item(url: u, size: size(u))) }
        }
        return out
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
            return Result(failed: [app.lastPathComponent + ": " + error.localizedDescription], notes: left.isEmpty ? [] : ["Its settings and files in the Library were left alone."])
        }
        var r = toTrash(left.map { $0.url }); r.done += 1; r.bytes += n
        return r
    }

    // MARK: Extensions
    static func extensions() -> [Group] {
        func list(_ id: String, _ title: String, _ hint: String, _ paths: [String]) -> Group {
            var it: [Item] = []
            for p in paths where !(p.hasPrefix("/") && testHome != nil) {
                it += children(p.hasPrefix("/") ? URL(fileURLWithPath: p) : lib(p), hidden: false).map { i in
                    var i = i
                    if p.hasPrefix("/") || id == "audio" { i.locked = true; i.note = "shown only, " + i.url.deletingLastPathComponent().path.replacingOccurrences(of: home.path, with: "~") }
                    return i
                }
            }
            return Group(id: id, title: title, hint: hint, items: it)
        }
        return [
            list("agents", "Launch agents (yours)", "Small programs that start by themselves when you log in.", ["LaunchAgents"]),
            list("agentsAll", "Launch agents and daemons (all users)", "Shown only: removing these needs an administrator, do it with Clean Start.", ["/Library/LaunchAgents", "/Library/LaunchDaemons"]),
            list("panes", "Preference panes", "Extra pages in System Settings.", ["PreferencePanes", "/Library/PreferencePanes"]),
            list("ql", "Quick Look and Spotlight plug-ins", "Previews and search helpers added by apps.", ["QuickLook", "/Library/QuickLook", "Spotlight", "/Library/Spotlight"]),
            list("audio", "Audio plug-ins", "Shown only: your instruments and effects.", ["Audio/Plug-Ins/Components", "/Library/Audio/Plug-Ins/Components", "/Library/Audio/Plug-Ins/VST3"]),
            list("internet", "Internet plug-ins and services", "Browser plug-ins and Services menu items.", ["Internet Plug-Ins", "/Library/Internet Plug-Ins", "Services"])
        ]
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
    private static func trashOne(_ u: URL) throws {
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
    /// Both outputs in one pipe that is read to its end: nothing can fill up and hang.
    static func run(_ exe: String, _ args: [String]) -> (out: String, status: Int32) {
        let p = Process(); p.executableURL = URL(fileURLWithPath: exe); p.arguments = args
        let o = Pipe(); p.standardOutput = o; p.standardError = o; p.standardInput = FileHandle.nullDevice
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
    static func processes() -> [Proc] { parse(sh("ps -Ao pid=,uid=,pcpu=,rss=,comm= -r | head -40")) }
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
        let mp = sh("memory_pressure | tail -1")
        if let r = mp.range(of: #"(\d+)%"#, options: .regularExpression) { h.memFreePct = Int(mp[r].dropLast()) ?? 0 }
        h.swapUsed = swapBytes(sh("sysctl -n vm.swapusage"))
        var l = [Double](repeating: 0, count: 3); getloadavg(&l, 3); h.load = String(format: "%.1f", l[0])
        let up = Int(ProcessInfo.processInfo.systemUptime); h.uptime = up >= 86400 ? "\(up / 86400) d \(up % 86400 / 3600) h" : "\(up / 3600) h \(up % 3600 / 60) min"
        return h
    }
}

func bytes(_ n: Int64) -> String { ByteCountFormatter.string(fromByteCount: n, countStyle: .file) }
/// memory is counted in 1024s: 16 GB, not 17.18
func memory(_ n: Int64) -> String { ByteCountFormatter.string(fromByteCount: n, countStyle: .memory) }
