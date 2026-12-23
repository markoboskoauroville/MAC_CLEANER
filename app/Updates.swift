// Updates.swift: the page Updater, for the other apps on this Mac (Updater.swift is this app's own question at start). Three sources:
// Homebrew casks (brew outdated), Mantra apps (the GitHub repository named inside the program, against its Latest release), and
// App Store apps, which are shown only. Nothing is updated without a tick and a question, and never while it is open.
import Foundation
import AppKit

struct Update {
    enum Source: Equatable { case brew(String), mantra(repo: String, tag: String, zips: [String]), store }
    let url: URL, name: String, have: String, new: String, source: Source
    var hold = ""            // why it cannot be updated now; then it carries no tick
    var quits: [String] = [] // bundle identifiers Homebrew quits on the way
}

enum Updates {
    static let owner = "markoboskoauroville"
    static let sign = "Mantra Apps"
    static func tool(_ n: String) -> String? { ["/opt/homebrew/bin/", "/usr/local/bin/"].map { $0 + n }.first { FileManager.default.isExecutableFile(atPath: $0) } }

    // MARK: what is open
    struct Open {
        var paths: [String] = [], ids: [String] = []
        static func now() -> Open {
            Open(paths: Sys.sh("ps -Axo comm=").split(separator: "\n").map(String.init), ids: NSWorkspace.shared.runningApplications.compactMap { $0.bundleIdentifier })
        }
        /// a program that runs from inside this app counts, also one without a window
        func has(_ app: URL, _ quits: [String] = []) -> Bool {
            let p = app.path + "/", r = Disk.real(app.path) + "/"
            return paths.contains { $0.hasPrefix(p) || $0.hasPrefix(r) } || quits.contains { ids.contains($0) }
        }
    }
    static let isOpen = "open: quit it, then Scan again"

    // MARK: versions
    static func parts(_ v: String) -> [Int] { v.split(separator: ",")[0...].first.map { $0.split { !$0.isNumber }.compactMap { Int($0) } } ?? [] }
    static func newer(_ a: String, than b: String) -> Bool {
        let x = parts(a), y = parts(b)
        for i in 0..<max(x.count, y.count) { let p = i < x.count ? x[i] : 0, q = i < y.count ? y[i] : 0; if p != q { return p > q } }
        return false
    }
    static func plist(_ app: URL) -> [String: Any] { (NSDictionary(contentsOf: app.appendingPathComponent("Contents/Info.plist")) as? [String: Any]) ?? [:] }
    /// Mantra apps count in whole numbers; the higher of the two numbers an app carries
    static func whole(_ p: [String: Any]) -> Int? {
        guard let s = p["CFBundleShortVersionString"] as? String, let a = Int(s) else { return nil }
        return max(a, (p["CFBundleVersion"] as? String).flatMap { Int($0) } ?? 0)
    }
    /// "v12" and nothing else: "backup-v12" is a copy of the code, not a version of the app
    static func number(tag: String) -> Int? { tag.hasPrefix("v") ? Int(tag.dropFirst()).flatMap { $0 > 0 ? $0 : nil } : nil }

    // MARK: Homebrew
    static func brew(outdated: String, info: String, folder: URL, open: Open) -> (list: [Update], left: Int)? {
        func casks(_ s: String) -> [[String: Any]]? { ((try? JSONSerialization.jsonObject(with: Data(s.utf8))) as? [String: Any])?["casks"] as? [[String: Any]] }
        guard let old = casks(outdated) else { return nil }
        if old.isEmpty { return ([], 0) }
        guard let about = casks(info) else { return nil }
        var out: [Update] = [], left = 0
        for c in old {
            guard let token = c["name"] as? String, let new = c["current_version"] as? String else { continue }
            // "latest" carries no number, so nobody can say whether it is newer
            if new == "latest" || c["pinned"] as? Bool == true { left += 1; continue }
            let i = about.first { $0["token"] as? String == token || $0["full_token"] as? String == token }
            let arts = (i?["artifacts"] as? [[String: Any]]) ?? []
            let app = arts.compactMap { ($0["app"] as? [Any])?.first as? String }.first.map { folder.appendingPathComponent(($0 as NSString).lastPathComponent) }
            var have = (c["installed_versions"] as? [String])?.last ?? "", hold = ""
            let quits = arts.flatMap { ($0["uninstall"] as? [[String: Any]]) ?? [] }.flatMap { ($0["quit"] as? [String]) ?? ($0["quit"] as? String).map { [$0] } ?? [] }
            if let app {
                if FileManager.default.fileExists(atPath: app.path) {
                    // many apps update themselves and Homebrew does not know it: the app's own number decides
                    if let v = plist(app)["CFBundleShortVersionString"] as? String, !parts(v).isEmpty { have = v; if !newer(new, than: v) { left += 1; continue } }
                } else { hold = "not in Applications any more: an update would bring it back" }
            }
            let url = app.flatMap { FileManager.default.fileExists(atPath: $0.path) ? $0 : nil } ?? URL(fileURLWithPath: "/opt/homebrew/Caskroom/" + token)
            if hold.isEmpty, i == nil { hold = "Homebrew says nothing about it" }
            if hold.isEmpty, arts.contains(where: { $0["pkg"] != nil }) { hold = "asks for the password: in Terminal, brew upgrade --cask " + token }
            if hold.isEmpty, open.has(url, quits) { hold = isOpen }
            let title = ((i?["name"] as? [String])?.first) ?? token
            out.append(Update(url: url, name: title, have: have, new: String(new.split(separator: ",").first ?? ""), source: .brew(token), hold: hold, quits: quits))
        }
        return (out, left)
    }

    // MARK: Mantra apps
    /// the repositories of his account that a program names in its own code
    static func repos(in program: URL) -> [String] {
        guard let d = try? Data(contentsOf: program, options: .alwaysMapped) else { return [] }
        let key = Array((owner + "/").utf8); var found: [String] = []
        d.withUnsafeBytes { (b: UnsafeRawBufferPointer) in
            guard var p = b.baseAddress else { return }
            let end = p + b.count
            while let hit = memmem(p, end - p, key, key.count) {
                var q = UnsafeRawPointer(hit) + key.count, name: [UInt8] = []
                while q < end, name.count < 100 {
                    let c = q.load(as: UInt8.self)
                    guard (48...57).contains(c) || (65...90).contains(c) || (97...122).contains(c) || c == 45 || c == 46 || c == 95 else { break }
                    name.append(c); q += 1
                }
                var n = String(decoding: name, as: UTF8.self); if n.hasSuffix(".git") { n = String(n.dropLast(4)) }
                while n.hasSuffix(".") { n.removeLast() }
                if !n.isEmpty, !found.contains(n) { found.append(n) }
                p = q
            }
        }
        return found
    }
    static func query(_ repos: [String]) -> String {
        "{" + repos.enumerated().map { "r\($0.offset):repository(owner:\"\(owner)\",name:\"\($0.element)\"){latestRelease{tagName releaseAssets(first:30){nodes{name}}}}" }.joined(separator: " ") + "}"
    }
    /// the Latest release of each repository, when it is a version of an app: tag vN and a zip. A repository that is gone answers null.
    static func releases(_ json: String, _ repos: [String]) -> [String: (tag: String, zips: [String])]? {
        guard let d = ((try? JSONSerialization.jsonObject(with: Data(json.utf8))) as? [String: Any])?["data"] as? [String: Any] else { return nil }
        var out: [String: (tag: String, zips: [String])] = [:]
        for (i, r) in repos.enumerated() {
            guard let l = (d["r\(i)"] as? [String: Any])?["latestRelease"] as? [String: Any], let tag = l["tagName"] as? String, number(tag: tag) != nil,
                  let n = (l["releaseAssets"] as? [String: Any])?["nodes"] as? [[String: Any]] else { continue }
            let zips = n.compactMap { $0["name"] as? String }.filter { $0.hasSuffix(".zip") }.sorted { ($0 == "app.zip" ? 0 : 1, $0) < ($1 == "app.zip" ? 0 : 1, $1) }
            if !zips.isEmpty { out[r] = (tag, zips) }
        }
        return out
    }
    static func mantra(_ apps: [URL], open: Open, stop: Stop? = nil, github: ([String]) -> String) -> (list: [Update], asked: Int)? {
        var named: [(url: URL, have: Int, repos: [String])] = []
        for a in apps where stop?.on != true {
            let p = plist(a)
            guard let id = p["CFBundleIdentifier"] as? String, Disk.mayUninstall(id), let have = whole(p), let exe = p["CFBundleExecutable"] as? String else { continue }
            let r = repos(in: a.appendingPathComponent("Contents/MacOS/" + exe)); if !r.isEmpty { named.append((a, have, r)) }
        }
        let all = Array(Set(named.flatMap { $0.repos })).sorted()
        if all.isEmpty || stop?.on == true { return ([], 0) }
        guard let rel = releases(github(all), all) else { return nil }
        var out: [Update] = []
        for n in named {
            // a program may name a second repository (a helper, an older home): the highest version is the app's own
            guard let best = n.repos.compactMap({ r in rel[r].map { (r, $0.tag, $0.zips, number(tag: $0.tag)!) } }).max(by: { $0.3 < $1.3 }), best.3 > n.have else { continue }
            out.append(Update(url: n.url, name: n.url.deletingPathExtension().lastPathComponent, have: "\(n.have)", new: "\(best.3)", source: .mantra(repo: best.0, tag: best.1, zips: best.2), hold: open.has(n.url) ? isOpen : ""))
        }
        return (out, named.count)
    }

    static func fromStore(_ app: URL) -> Bool { FileManager.default.fileExists(atPath: app.appendingPathComponent("Contents/_MASReceipt").path) }

    // MARK: the page
    static func look(stop: Stop? = nil, arrive: Disk.Arrive? = nil) -> (groups: [Group], updates: [Update]) {
        let open = Open.now(), apps = Disk.appFolders.flatMap { Disk.list($0, hidden: false) }.filter { $0.pathExtension == "app" }
        let store = apps.filter(fromStore).map { Update(url: $0, name: $0.deletingPathExtension().lastPathComponent, have: (plist($0)["CFBundleShortVersionString"] as? String) ?? "", new: "", source: .store) }
        var all: [Update] = [], groups: [Group] = []
        func add(_ id: String, _ title: String, _ hint: String, _ u: [Update]) {
            all += u
            groups.append(Group(id: id, title: title, hint: hint, items: u.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }.map(item)))
            arrive?(groups)
        }
        let gh = tool("gh")
        let m = gh.flatMap { g in mantra(apps.filter { !fromStore($0) }, open: open, stop: stop) { Sys.run(g, ["api", "graphql", "-f", "query=" + query($0)], errors: false).out } }
        if stop?.on == true { return (groups, all) }
        add("mantra", "Mantra apps", gh == nil ? "gh is not on this Mac, so GitHub cannot be asked." : m == nil ? "GitHub did not answer. Is the Mac online and gh signed in?" : "\(m!.asked) apps name their GitHub repository; these have a newer release.", m?.list ?? [])
        // Homebrew knows only the real Mac, never the made-up home
        if Disk.testHome == nil {
            let b = tool("brew")
            var r: (list: [Update], left: Int)?
            if let b {
                let o = Sys.run(b, ["outdated", "--cask", "--greedy", "--json=v2"], errors: false).out
                if stop?.on == true { return (groups, all) }
                let names = ((((try? JSONSerialization.jsonObject(with: Data(o.utf8))) as? [String: Any])?["casks"] as? [[String: Any]]) ?? []).compactMap { $0["name"] as? String }
                r = brew(outdated: o, info: names.isEmpty ? "" : Sys.run(b, ["info", "--cask", "--json=v2"] + names, errors: false).out, folder: URL(fileURLWithPath: "/Applications"), open: open)
            }
            if stop?.on == true { return (groups, all) }
            let left = r?.left ?? 0
            add("brew", "Homebrew", b == nil ? "Homebrew is not on this Mac." : r == nil ? "Homebrew did not answer." : "Installed with brew." + (left > 0 ? " \(left) left out: already new, pinned, or without a version number." : ""), r?.list ?? [])
        }
        add("store", "App Store", "Shown only: the App Store updates these itself.", store)
        return (groups, all)
    }
    static func item(_ u: Update) -> Item {
        Item(url: u.url, size: 0, note: u.source == .store ? "version " + u.have : "\(u.have) → \(u.new)", hold: u.hold, locked: u.source == .store || !u.hold.isEmpty, title: u.name)
    }

    // MARK: updating
    typealias Fetch = (_ repo: String, _ tag: String, _ zip: String, _ into: URL) -> String?      // nil when it worked, else the reason
    static func download(_ repo: String, _ tag: String, _ zip: String, _ into: URL) -> String? {
        guard let gh = tool("gh") else { return "gh is not on this Mac" }
        let r = Sys.run(gh, ["release", "download", tag, "--repo", owner + "/" + repo, "--pattern", zip, "-D", into.path, "--clobber"])
        return r.status == 0 ? nil : last(r.out)
    }
    static func last(_ s: String) -> String { String((s.split(separator: "\n").last { !$0.trimmingCharacters(in: .whitespaces).isEmpty } ?? "no reason given").prefix(300)) }

    /// what is open is looked at again before each one: it may have been opened since the list was made
    static func run(_ list: [Update], open: () -> Open = Open.now, sign: String = sign, fetch: Fetch = download) -> Disk.Result {
        var r = Disk.Result()
        for u in list {
            if case .store = u.source { r.failed.append(u.name + ": the App Store updates it"); continue }
            if !u.hold.isEmpty { r.failed.append(u.name + ": " + u.hold); continue }
            if open().has(u.url, u.quits) { r.failed.append(u.name + " is open; it was left as it is"); continue }
            let bad: String?
            if case .mantra(let repo, let tag, let zips) = u.source { bad = replace(u.url, repo, tag, zips, open: open, sign: sign, fetch: fetch) }
            else if case .brew(let token) = u.source { bad = upgrade(token) } else { bad = nil }
            if let bad { r.failed.append(u.name + ": " + bad) } else { r.done += 1; r.notes.append("\(u.name): \(u.have) → \(u.new)") }
        }
        return r
    }
    private static func upgrade(_ token: String) -> String? {
        guard let b = tool("brew") else { return "Homebrew is not on this Mac" }
        let r = Sys.run(b, ["upgrade", "--cask", "--greedy", token], env: ["HOMEBREW_NO_AUTO_UPDATE": "1", "HOMEBREW_NO_INSTALL_CLEANUP": "1", "HOMEBREW_NO_ENV_HINTS": "1", "HOMEBREW_NO_ASK": "1"])
        guard r.status == 0 else { return r.out.split(separator: "\n").last { $0.hasPrefix("Error:") }.map { String($0.prefix(300)) } ?? last(r.out) }
        // brew also ends well when it did nothing
        let o = Sys.run(b, ["outdated", "--cask", "--greedy", "--quiet", token], errors: false).out
        return o.split(separator: "\n").contains { $0.hasPrefix(token) } ? "Homebrew ended without an error, but still lists it" : nil
    }
    /// Download, unpack and check first; only then the old app steps aside. It goes to the Trash when the new one stands, and comes back when not.
    static func replace(_ app: URL, _ repo: String, _ tag: String, _ zips: [String], open: () -> Open, sign: String, fetch: Fetch) -> String? {
        let fm = FileManager.default, old = plist(app)
        guard let id = old["CFBundleIdentifier"] as? String, let have = whole(old) else { return "its version cannot be read" }
        let dir = Disk.lib("Caches/community.auroville.maccleaner/updates/" + UUID().uuidString)
        defer { try? fm.removeItem(at: dir) }
        var new: URL?, why = "the release holds no zip"
        for (k, z) in zips.enumerated() where new == nil {
            let d = dir.appendingPathComponent("\(k)"), x = d.appendingPathComponent("x")
            do { try fm.createDirectory(at: x, withIntermediateDirectories: true) } catch { return error.localizedDescription }
            if let bad = fetch(repo, tag, z, d) { why = "download failed: " + bad; continue }
            let un = Sys.run("/usr/bin/ditto", ["-x", "-k", d.appendingPathComponent(z).path, x.path])
            guard un.status == 0 else { why = "the download cannot be unpacked"; continue }
            let inside = Disk.list(x, hidden: false).flatMap { $0.pathExtension == "app" ? [$0] : Disk.list($0, hidden: false).filter { $0.pathExtension == "app" } }
            guard let a = inside.first(where: { plist($0)["CFBundleIdentifier"] as? String == id }) else { why = "the release holds another application"; continue }
            guard let v = whole(plist(a)), v > have else { why = "the release holds no newer version"; continue }
            guard let exe = plist(a)["CFBundleExecutable"] as? String, fm.isExecutableFile(atPath: a.appendingPathComponent("Contents/MacOS/" + exe).path) else { why = "the new app has no program in it"; continue }
            new = a
        }
        guard let new else { return why + "; nothing was changed" }
        // the same signature every time, so macOS keeps the permissions he gave
        _ = Sys.run("/usr/bin/xattr", ["-dr", "com.apple.quarantine", new.path])
        guard Sys.run("/usr/bin/codesign", ["--force", "--deep", "-s", sign, new.path]).status == 0, Sys.run("/usr/bin/codesign", ["--verify", "--deep", "--strict", new.path]).status == 0 else { return "signing failed; nothing was changed" }
        if open().has(app) { return "it was opened meanwhile; nothing was changed" }
        let aside = app.deletingLastPathComponent().appendingPathComponent(app.deletingPathExtension().lastPathComponent + " (old v\(have)).app")
        guard !fm.fileExists(atPath: aside.path) else { return aside.lastPathComponent + " is in the way; nothing was changed" }
        do { try fm.moveItem(at: app, to: aside) } catch { return error.localizedDescription + " Nothing was changed." }
        let c = Sys.run("/usr/bin/ditto", [new.path, app.path])
        guard c.status == 0, plist(app)["CFBundleIdentifier"] as? String == id else {
            try? fm.removeItem(at: app)
            do { try fm.moveItem(at: aside, to: app) } catch { return "copying failed, and the old app is now called " + aside.lastPathComponent }
            return "copying failed; the old app is back"
        }
        do { try Disk.trashOne(aside) } catch { return "updated, but the old one could not go to the Trash: " + aside.path }
        return nil
    }
}
