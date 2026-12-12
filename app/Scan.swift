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
    var name: String { url.lastPathComponent }
}

struct Group: Identifiable {
    let id: String
    let title: String
    let hint: String
    var items: [Item] = []
    var total: Int64 { items.reduce(0) { $0 + $1.size } }
}

enum Disk {
    static let fm = FileManager.default
    static let home = fm.homeDirectoryForCurrentUser

    /// the size on disk of a file or of everything under a folder
    static func size(_ u: URL) -> Int64 {
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: u.path, isDirectory: &isDir) else { return 0 }
        let keys: Set<URLResourceKey> = [.totalFileAllocatedSizeKey, .fileAllocatedSizeKey, .isRegularFileKey]
        if !isDir.boolValue {
            let v = try? u.resourceValues(forKeys: keys)
            return Int64(v?.totalFileAllocatedSize ?? v?.fileAllocatedSize ?? 0)
        }
        var n: Int64 = 0
        guard let e = fm.enumerator(at: u, includingPropertiesForKeys: Array(keys), options: [], errorHandler: { _, _ in true }) else { return 0 }
        for case let f as URL in e {
            if let v = try? f.resourceValues(forKeys: keys), v.isRegularFile == true { n += Int64(v.totalFileAllocatedSize ?? v.fileAllocatedSize ?? 0) }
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

    // MARK: System Junk
    static func junk() -> [Group] {
        var g: [Group] = []
        g.append(Group(id: "caches", title: "User caches", hint: "Files that apps keep to start faster. They are made again when needed.",
                       items: children(lib("Caches"), min: 1_000_000)))
        g.append(Group(id: "logs", title: "User logs", hint: "Diaries of apps and crash reports.",
                       items: children(lib("Logs"), min: 100_000)))
        var dev: [Item] = []
        for p in ["Library/Developer/Xcode/DerivedData", "Library/Developer/Xcode/iOS DeviceSupport", "Library/Developer/CoreSimulator/Caches",
                  ".gradle/caches", ".npm/_cacache", ".cache", "Library/Caches/Homebrew"] {
            let u = home.appendingPathComponent(p); let s = size(u)
            if s > 1_000_000 { dev.append(Item(url: u, size: s)) }
        }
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
        var items: [Item] = []
        for p in ["Containers/com.apple.mail/Data/Library/Mail Downloads", "Mail Downloads"] { items += children(lib(p), min: 1) }
        return [Group(id: "mail", title: "Mail downloads", hint: "Copies of attachments you opened in Mail. The originals stay in your mailbox.", items: items.sorted { $0.size > $1.size })]
    }

    // MARK: Trash Bins
    static func trashFolders() -> [URL] {
        var t = [home.appendingPathComponent(".Trash")]
        let uid = getuid()
        if let vols = fm.mountedVolumeURLs(includingResourceValuesForKeys: nil, options: [.skipHiddenVolumes]) {
            for v in vols where v.path != "/" { t.append(v.appendingPathComponent(".Trashes/\(uid)")) }
        }
        return t
    }
    static func trash() -> [Group] {
        trashFolders().compactMap { t in
            let it = children(t)
            if it.isEmpty && t.path != home.appendingPathComponent(".Trash").path { return nil }
            let name = t.path.hasPrefix("/Volumes/") ? "Trash on " + t.pathComponents[2] : "Trash"
            return Group(id: t.path, title: name, hint: "Emptying deletes these for good.", items: it)
        }
    }

    // MARK: Large & Old Files
    static func large(min: Int64 = 100_000_000, limit: Int = 300) -> [Item] {
        var out: [Item] = []
        let keys: [URLResourceKey] = [.totalFileAllocatedSizeKey, .isRegularFileKey, .contentAccessDateKey, .isPackageKey]
        let skip = ["Library", ".Trash", "Applications"]
        guard let top = try? fm.contentsOfDirectory(at: home, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) else { return [] }
        let df = DateFormatter(); df.dateStyle = .medium
        for t in top where !skip.contains(t.lastPathComponent) {
            guard let e = fm.enumerator(at: t, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles, .skipsPackageDescendants], errorHandler: { _, _ in true }) else { continue }
            for case let f as URL in e {
                guard let v = try? f.resourceValues(forKeys: Set(keys)), v.isRegularFile == true, let s = v.totalFileAllocatedSize, Int64(s) >= min else { continue }
                out.append(Item(url: f, size: Int64(s), note: v.contentAccessDate.map { "opened " + df.string(from: $0) } ?? ""))
            }
        }
        return Array(out.sorted { $0.size > $1.size }.prefix(limit))
    }

    // MARK: Uninstaller
    static func apps() -> [Item] {
        var out: [Item] = []
        for d in [URL(fileURLWithPath: "/Applications"), home.appendingPathComponent("Applications")] {
            guard let c = try? fm.contentsOfDirectory(at: d, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) else { continue }
            for a in c where a.pathExtension == "app" {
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

    // MARK: Extensions
    static func extensions() -> [Group] {
        func list(_ id: String, _ title: String, _ hint: String, _ paths: [String]) -> Group {
            var it: [Item] = []
            for p in paths { it += children(p.hasPrefix("/") ? URL(fileURLWithPath: p) : lib(p), hidden: false) }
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
    @discardableResult static func toTrash(_ urls: [URL]) -> (done: Int, failed: [String]) {
        var ok = 0; var bad: [String] = []
        for u in urls {
            guard u.path.hasPrefix(home.path + "/"), u.path != home.path else { bad.append(u.lastPathComponent + " (outside your home folder)"); continue }
            do { try fm.trashItem(at: u, resultingItemURL: nil); ok += 1 } catch { bad.append(u.lastPathComponent + ": " + error.localizedDescription) }
        }
        return (ok, bad)
    }
    /// delete for good (Empty Trash, Shredder). The Shredder first overwrites the file once; on the SSD of an Apple-silicon
    /// Mac that is not a guarantee the old blocks are gone, and the app says so.
    static func destroy(_ urls: [URL], overwrite: Bool) -> (done: Int, failed: [String]) {
        var ok = 0; var bad: [String] = []
        for u in urls {
            if overwrite, let h = try? FileHandle(forWritingTo: u), let n = try? u.resourceValues(forKeys: [.fileSizeKey]).fileSize {
                let block = Data(count: 1 << 20); var left = n
                while left > 0 { let k = Swift.min(left, block.count); h.write(block.prefix(k)); left -= k }
                try? h.synchronize(); try? h.close()
            }
            do { try fm.removeItem(at: u); ok += 1 } catch { bad.append(u.lastPathComponent + ": " + error.localizedDescription) }
        }
        return (ok, bad)
    }
}

enum Sys {
    static func sh(_ cmd: String) -> String {
        let p = Process(); p.executableURL = URL(fileURLWithPath: "/bin/zsh"); p.arguments = ["-c", cmd]
        let o = Pipe(); p.standardOutput = o; p.standardError = Pipe()
        do { try p.run() } catch { return "" }
        let d = o.fileHandleForReading.readDataToEndOfFile(); p.waitUntilExit()
        return String(data: d, encoding: .utf8) ?? ""
    }
    struct Proc: Identifiable { let id: Int32; let cpu: Double; let mem: Int64; let name: String; let path: String }
    static func processes() -> [Proc] {
        sh("ps -Ao pid=,pcpu=,rss=,comm= -r | head -40").split(separator: "\n").compactMap { l in
            let f = l.split(separator: " ", maxSplits: 3, omittingEmptySubsequences: true)
            guard f.count == 4, let pid = Int32(f[0]), let c = Double(f[1]), let r = Int64(f[2]) else { return nil }
            let path = String(f[3])
            return Proc(id: pid, cpu: c, mem: r * 1024, name: URL(fileURLWithPath: path).lastPathComponent, path: path)
        }
    }
    struct Health { var diskTotal: Int64 = 0, diskFree: Int64 = 0, memTotal: Int64 = 0, memFreePct = 0, swapUsed = "", load = "", uptime = "" }
    static func health() -> Health {
        var h = Health()
        if let v = try? Disk.home.resourceValues(forKeys: [.volumeTotalCapacityKey, .volumeAvailableCapacityForImportantUsageKey]) {
            h.diskTotal = Int64(v.volumeTotalCapacity ?? 0); h.diskFree = v.volumeAvailableCapacityForImportantUsage ?? 0
        }
        h.memTotal = Int64(ProcessInfo.processInfo.physicalMemory)
        let mp = sh("memory_pressure | tail -1")
        if let r = mp.range(of: #"(\d+)%"#, options: .regularExpression) { h.memFreePct = Int(mp[r].dropLast()) ?? 0 }
        let sw = sh("sysctl -n vm.swapusage")
        if let r = sw.range(of: #"used = [\d.]+M"#, options: .regularExpression) { h.swapUsed = String(sw[r].dropFirst(7)) }
        var l = [Double](repeating: 0, count: 3); getloadavg(&l, 3); h.load = String(format: "%.1f", l[0])
        let up = Int(ProcessInfo.processInfo.systemUptime); h.uptime = up >= 86400 ? "\(up / 86400) d \(up % 86400 / 3600) h" : "\(up / 3600) h \(up % 3600 / 60) min"
        return h
    }
}

func bytes(_ n: Int64) -> String { ByteCountFormatter.string(fromByteCount: n, countStyle: .file) }
