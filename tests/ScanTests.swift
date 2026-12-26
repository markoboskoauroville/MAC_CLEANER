// ScanTests.swift: the promises of Mac Cleaner, proven on a made-up home folder. Run by the workflow before every release.
import Foundation
import AppKit

@main struct ScanTests {
    static var bad = 0
    static func check(_ what: String, _ ok: Bool, _ more: String = "") {
        print((ok ? "pass  " : "FAIL  ") + what + (ok || more.isEmpty ? "" : "  [" + more + "]")); if !ok { bad += 1 }
    }
    static let fm = FileManager.default
    static let base = NSTemporaryDirectory() + "mac-cleaner-test-\(getpid())"
    static let homePath = base + "/home"
    static func url(_ p: String) -> URL { Disk.home.appendingPathComponent(p) }
    @discardableResult static func file(_ p: String, _ size: Int = 2_000_000, outside: Bool = false) -> URL {
        let u = outside ? URL(fileURLWithPath: base + "/" + p) : url(p)
        try! fm.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
        try! Data(repeating: 7, count: size).write(to: u); return u
    }
    static func there(_ u: URL) -> Bool { var s = stat(); return lstat(u.path, &s) == 0 }
    static func du(_ u: URL) -> Int64 { Int64(Sys.run("/usr/bin/du", ["-sk", u.path]).out.split(whereSeparator: { $0 == "\t" || $0 == " " }).first ?? "-1") ?? -1 }
    static func app(_ name: String, _ id: String) -> URL {
        let u = url("Applications/\(name).app"); file("Applications/\(name).app/Contents/MacOS/x", 5000)
        let d = try! PropertyListSerialization.data(fromPropertyList: ["CFBundleIdentifier": id, "CFBundleName": name], format: .xml, options: 0)
        try! d.write(to: u.appendingPathComponent("Contents/Info.plist")); return u
    }

    static func main() {
        try! fm.createDirectory(atPath: homePath, withIntermediateDirectories: true)
        setenv("MAC_CLEANER_HOME", homePath, 1)
        defer { try? fm.removeItem(atPath: base) }
        check("the made-up home is used", Disk.home.path.hasSuffix("/home") && Disk.home.path != fm.homeDirectoryForCurrentUser.path)

        // removing only inside the home folder
        let out = file("outside/keep.txt", outside: true)
        try! fm.createSymbolicLink(at: url("door"), withDestinationURL: out.deletingLastPathComponent())
        let r = Disk.toTrash([out, url("door/keep.txt"), url("../outside/keep.txt"), Disk.home])
        check("toTrash refuses outside the home, also through a link and ..", r.done == 0 && r.failed.count == 4 && there(out), "\(r)")
        let one = file("Library/Caches/one/a"); let r1 = Disk.toTrash([one.deletingLastPathComponent()])
        check("toTrash moves into the Trash", r1.done == 1 && !there(one) && there(url(".Trash/one/a")), "\(r1)")
        let e = Disk.emptyTrash([out, url(".Trash/one")])
        check("Empty Trash deletes only what is in the Trash", e.done == 1 && e.failed.count == 1 && there(out) && !there(url(".Trash/one")), "\(e)")

        // Tick all
        for f in ["Google", "Firefox", "org.example.idle", "claude-cli-nodejs", "community.auroville.maccleaner"] { file("Library/Caches/\(f)/x") }
        for i in 0..<80 { file("Library/Caches/small\(i)/x", 1_100_000) }
        for f in ["huggingface", "torch", "whisper", "pip", "somebody"] { file(".cache/\(f)/x") }
        let run = Disk.Running(ids: ["com.google.Chrome", "org.mozilla.firefox", "community.auroville.maccleaner"], names: ["claude", "Google Chrome"])
        let g = Disk.junk(run), t = Set(Disk.tickAll(g).map { $0.lastPathComponent })
        check("Tick all leaves out running apps", t.isDisjoint(with: ["Google", "Firefox", "claude-cli-nodejs", "community.auroville.maccleaner"]), "\(t)")
        check("Tick all leaves out models and unknown caches", t.isDisjoint(with: ["huggingface", "torch", "whisper", "somebody", ".cache"]), "\(t)")
        check("Tick all takes the idle ones", t.isSuperset(of: ["org.example.idle", "pip", "small79"]), "\(t)")
        check("every .cache folder has its own line", g.first { $0.id == "dev" }!.items.filter { $0.url.deletingLastPathComponent().lastPathComponent == ".cache" }.count == 5)
        let items = g.flatMap { $0.items }, gone = url("Library/Caches/none")
        check("ticks of things that are gone are dropped", Disk.still([items[0].url, gone], in: items) == [items[0].url])

        // sizes
        file("m/plain", 3_333_333); file("m/deep/er/b", 10); file("m/hard1", 4_000_000)
        try! fm.linkItem(at: url("m/hard1"), to: url("m/hard2")); try! fm.createSymbolicLink(at: url("m/link"), withDestinationURL: url("m/plain"))
        for p in ["m", "Library", ".cache", "Library/Caches/Google", "Applications"] {
            try? fm.createDirectory(at: url(p), withIntermediateDirectories: true)
            let a = (Disk.size(url(p)) + 1023) / 1024, b = du(url(p)); check("size of \(p) equals du", a == b, "\(a) \(b)")
        }
        check("a link has no size of its target", Disk.size(url("m/link")) < 10_000)

        // Shredder
        let target = file("s/target", 5000), linked = url("s/link"); try! fm.createSymbolicLink(at: linked, withDestinationURL: target)
        let h1 = file("s/h1", 5000), h2 = url("s/h2"); try! fm.linkItem(at: h1, to: h2)
        let plain = file("s/plain", 3_000_000), dir = file("s/pack.app/x").deletingLastPathComponent()
        let keep = open(plain.path, O_RDONLY)
        check("a hard link is said before", Disk.shredWarning(h1)?.contains("1 more name") == true && Disk.shredWarning(plain) == nil)
        let s = Disk.shred([linked, h1, plain, dir])
        check("Shredder leaves the target of a link alone", !there(linked) && (try? Data(contentsOf: target)) == Data(repeating: 7, count: 5000))
        check("Shredder leaves the other hard link whole", !there(h1) && (try? Data(contentsOf: h2)) == Data(repeating: 7, count: 5000))
        check("Shredder leaves a folder alone", there(dir) && s.failed.count == 1 && s.done == 3, "\(s)")
        var buf = [UInt8](repeating: 1, count: 3_000_000); let n = read(keep, &buf, buf.count); close(keep)
        check("Shredder overwrites a plain file", !there(plain) && n == 3_000_000 && buf.allSatisfy { $0 == 0 })

        // no access
        let mail = url("Library/Mail Downloads"); file("Library/Mail Downloads/x")
        chmod(mail.path, 0); check("an unreadable folder is said, not zero", Disk.mail()[0].denied); chmod(mail.path, 0o755)
        check("a readable one is not denied", !Disk.mail()[0].denied && !Disk.denied(url("nowhere")))

        // Quit
        func p(_ path: String, _ uid: UInt32 = getuid(), _ pid: Int32 = 4242) -> Bool { Sys.Proc(id: pid, uid: uid, cpu: 0, mem: 0, name: "", path: path).mayQuit }
        check("no Quit for root, macOS and itself", !p("/Applications/A.app/a", 0) && !p("/System/Library/x/WindowServer") && !p("/usr/libexec/x") && !p("/Applications/M.app/m", getuid(), getpid()))
        check("Quit for his own programs", p("/Applications/A.app/a") && p("/usr/local/bin/x"))
        check("processes are read", Sys.processes().count > 5)

        // Uninstaller
        let a = app("Test One", "org.example.testone"); _ = app("Apple Thing", "com.apple.thing"); _ = app("Self", "community.auroville.maccleaner")
        check("Apple's apps and this app are not offered", Disk.apps().map { $0.name } == ["Test One.app"], "\(Disk.apps().map { $0.name })")
        file("Library/Preferences/org.example.testone.plist", 100)
        let left = Disk.leftovers(of: a)
        chmod(url("Applications").path, 0o555); let no = Disk.uninstall(a, leftovers: left); chmod(url("Applications").path, 0o755)
        check("app stays, then its settings stay", no.done == 0 && there(a) && there(url("Library/Preferences/org.example.testone.plist")), "\(no)")
        let two = url("Applications/Copy.app"); try! fm.copyItem(at: a, to: two); check("a second copy is seen", Disk.twin(of: a) != nil); try! fm.removeItem(at: two)
        // an app owned by root: the administrator is asked; without the password it stays, with it it goes
        let rooted = app("Rooted", "org.example.rooted"); var asked = 0
        Disk.foreignTest = { $0.lastPathComponent == "Rooted.app" }
        chmod(url("Applications").path, 0o555)
        Disk.administrator = { _ in asked += 1; return "the password was not given, left alone" }
        let refused = Disk.uninstall(rooted, leftovers: [])
        check("root's app stays without the password, and says why", refused.done == 0 && there(rooted) && asked == 1 && (refused.failed.first ?? "").contains("password was not given"), "\(refused)")
        _ = Disk.uninstall(a, leftovers: left); check("his own app never asks for the administrator", asked == 1 && there(a))
        Disk.administrator = { _ in asked += 1; chmod(url("Applications").path, 0o755); return nil }
        let given = Disk.uninstall(rooted, leftovers: [])
        check("root's app goes with the password", given.done == 1 && !there(rooted) && asked == 2, "\(given)")
        chmod(url("Applications").path, 0o755); Disk.administrator = nil; Disk.foreignTest = nil
        let yes = Disk.uninstall(a, leftovers: left)
        check("app and settings go", yes.done == 2 && !there(a) && !there(url("Library/Preferences/org.example.testone.plist")), "\(yes)")
        check("nothing else can be uninstalled", Disk.uninstall(URL(fileURLWithPath: "/System/Applications/Chess.app"), leftovers: []).done == 0)

        // Extensions
        file("Library/Audio/Plug-Ins/Components/a.component/x"); file("Library/PreferencePanes/p.prefPane/x")
        let x = Disk.extensions().flatMap { $0.items }
        check("audio is shown only, his own pane can go", x.first { $0.name == "a.component" }?.locked == true && x.first { $0.name == "p.prefPane" }?.locked == false)
        check("a shown-only thing cannot keep a tick", Disk.still(Set(x.map { $0.url }), in: x).count == 1)

        // Large and old
        file("Movies/big", 1_500_000); file("Movies/new", 1_200_000); file("Movies/Lib.photoslibrary/a", 900_000); file("Movies/Lib.photoslibrary/b", 900_000)
        utimes(url("Movies/big").path, [timeval(tv_sec: 1_600_000_000, tv_usec: 0), timeval(tv_sec: 1_600_000_000, tv_usec: 0)])
        let l = Disk.large(min: 1_000_000).filter { $0.url.path.contains("/Movies/") }
        check("a photo library is one thing", Set(l.map { $0.name }) == ["big", "new", "Lib.photoslibrary"], "\(l.map { $0.name })")
        check("not opened for a year", Disk.show(l, min: 0, months: 12, oldestFirst: false).map { $0.name } == ["big"])
        check("longest unopened first", Disk.show(l, min: 0, months: 0, oldestFirst: true).first?.name == "big")

        // v3: many at once
        for i in 0..<40 { for k in 0..<30 { file("wide/\(i % 7)/\(i)/deep/er/f\(k)", 3000 + k) } }
        try! fm.linkItem(at: url("wide/0/0/deep/er/f0"), to: url("wide/1/again")); try! fm.linkItem(at: url("wide/0/0/deep/er/f1"), to: url("wide/top"))
        let roots = [url("wide"), url("m"), url("Library"), url("m/link"), url("nowhere"), url("m/plain")]
        let many = Disk.measure(roots), single = roots.map { Disk.size($0) }
        check("measured together = measured one by one = du", many.compactMap { $0 } == single && (single[0] + 1023) / 1024 == du(roots[0]), "\(many) \(single)")
        var heard: [Int: Int64] = [:]; let hl = NSLock()
        _ = Disk.measure(roots) { i, n in hl.lock(); heard[i] = n; hl.unlock() }
        check("every row is handed over once ready", heard.count == roots.count && heard[0] == single[0])
        let halt = Stop(); halt.stop()
        check("after Cancel there is no half number", Disk.measure(roots, stop: halt).allSatisfy { $0 == nil })
        let mid = Stop(); var got = 0
        let part = Disk.measure((0..<40).map { url("wide/\($0 % 7)/\($0)") }, stop: mid) { _, _ in hl.lock(); got += 1; if got == 3 { mid.stop() }; hl.unlock() }
        check("Cancel in the middle ends, the rest is nil", part.contains { $0 == nil } && part.contains { $0 != nil })

        // the numbers of the scans
        let jobs = Jobs(), first = jobs.start("slow", pages: ["lens"]), second = jobs.start("fast", pages: ["lens"])
        check("the older answer is ignored and stopped", !jobs.mayWrite(first, "lens") && first.stop.on && jobs.mayWrite(second, "lens") && jobs.running.map { $0.number } == [second.number])
        let smart = jobs.start("smart", pages: ["junk", "mail"]), junk = jobs.start("junk", pages: ["junk"])
        check("a Smart Scan keeps the pages nobody asked again", !jobs.mayWrite(smart, "junk") && jobs.mayWrite(smart, "mail") && !smart.stop.on && jobs.mayWrite(junk, "junk"))
        jobs.end(junk); check("the first to end does not hide the others", jobs.running.count == 2)
        let work = jobs.start("moving", pages: ["work"], mayCancel: false), stopped = jobs.cancel()
        check("Cancel stops scans, never a removal", stopped == ["lens", "mail"] && jobs.running.map { $0.number } == [work.number] && !work.stop.on && !jobs.mayWrite(second, "lens"), "\(stopped)")

        // Smart Scan's one line
        func it(_ n: Int64, _ hold: String = "", _ locked: Bool = false) -> Item { Item(url: url("i\(n)"), size: n, hold: hold, locked: locked) }
        let v = Disk.verdict([Group(id: "a", title: "A", hint: "", items: [it(10), it(100, "in use")]), Group(id: "b", title: "B", hint: "", items: [it(30), it(1000, "", true)])])
        check("can go, safe, and the group to review", v.can == 140 && v.safe == 40 && v.biggest?.id == "b", "\(v)")
        check("nothing found, nothing to review", Disk.verdict([Group(id: "a", title: "", hint: "")]).biggest == nil)

        // more kinds of junk
        file(".cargo/registry/x"); file("Library/Caches/pip/x"); file("Library/Caches/CocoaPods/x")
        let half = file("Downloads/film.mkv.crdownload", 10), half2 = file("Downloads/old.iso.part", 10)
        func age(_ u: URL, _ days: Double) { try! fm.setAttributes([.modificationDate: Date().addingTimeInterval(-days * 86400), .creationDate: Date().addingTimeInterval(-days * 86400)], ofItemAtPath: u.path) }
        age(half2, 5)
        age(file("Desktop/Screenshot 2026-01-02 at 10.00.00.png", 10), 200); file("Desktop/Screenshot 2026-12-20 at 10.00.00.png", 10); age(file("Desktop/letter.png", 10), 200)
        file("Library/Developer/Xcode/Archives/2026-01-02/App.xcarchive/x"); file("Library/Application Support/MobileSync/Backup/0001/x"); file("Library/Containers/com.docker.docker/Data/x")
        let j = Disk.junk(run); func group(_ id: String) -> [Item] { j.first { $0.id == id }?.items ?? [] }
        check("package downloads have their own group", Set(group("packages").map { $0.name }) == ["pip", "CocoaPods", "registry"] && !group("caches").contains { $0.name == "pip" }, "\(group("packages").map { $0.name })")
        check("a fresh download is held, an old broken one not", group("broken").first { $0.url.lastPathComponent == half.lastPathComponent }?.hold.isEmpty == false && group("broken").first { $0.url.lastPathComponent == half2.lastPathComponent }?.hold == "")
        check("only old screenshots", group("shots").map { $0.name } == ["Screenshot 2026-01-02 at 10.00.00.png"], "\(group("shots").map { $0.name })")
        check("backups and Docker are shown only", group("backups").count == 1 && group("docker").count == 1 && (group("backups") + group("docker")).allSatisfy { $0.locked })
        let all = Disk.tickAll(j).map { $0.path }
        check("Tick all leaves archives, screenshots, backups and Docker", group("archives").count == 1 && !all.contains { $0.contains("Archives") || $0.contains("Desktop") || $0.contains("MobileSync") || $0.contains("docker") })
        check("nothing is listed twice", Set(j.flatMap { $0.items }.map { $0.url }).count == j.flatMap { $0.items }.count)
        check("simulators are read", Disk.simulators(json: "{\"devices\":{\"r\":[{\"udid\":\"11111111-2222-3333-4444-555555555555\",\"name\":\"iPhone 8\",\"isAvailable\":false},{\"udid\":\"../x\",\"name\":\"bad\",\"isAvailable\":false},{\"udid\":\"11111111-2222-3333-4444-555555555556\",\"name\":\"new\",\"isAvailable\":true}]}}").map { $0.name } == ["iPhone 8"])

        // leftovers, wider
        let big = app("Big", "org.wide.big"); _ = app("Big Beta", "org.wide.big.beta")
        let its = ["Library/Group Containers/AB12CD34EF.org.wide.big/x", "Library/Group Containers/group.org.wide.big.shared/x", "Library/Preferences/ByHost/org.wide.big.1234.plist", "Library/Caches/org.wide.big.helper/x"]
        let notIts = ["Library/Caches/org.wide.big.beta/x", "Library/Preferences/org.wide.big.beta.plist", "Library/Caches/org.wide.bigger/x", "Library/Application Support/Big/x"]
        (its + notIts).forEach { file($0, 100) }
        for (f, l) in [("one", "org.wide.big.agent"), ("two", "org.other.agent")] {
            try! fm.createDirectory(at: url("Library/LaunchAgents"), withIntermediateDirectories: true)
            try! PropertyListSerialization.data(fromPropertyList: ["Label": l], format: .xml, options: 0).write(to: url("Library/LaunchAgents/\(f).plist"))
        }
        let w = Set(Disk.leftovers(of: big).map { $0.url.path.replacingOccurrences(of: Disk.home.path + "/", with: "") })
        let want = Set(its.map { $0.hasSuffix("/x") ? String($0.dropLast(2)) : $0 } + ["Library/LaunchAgents/one.plist"])
        check("leftovers by identifier, not those of another app", w == want, "\(w.symmetricDifference(want))")
        file("Library/Application Support/org.gone.app/x", 100); file("Library/Preferences/org.wide.old.plist", 100); file("Library/Group Containers/AB12CD34EF.org.wide.userdata/x", 100); file("Library/Group Containers/group.org.gone.shared/x", 100); file("Library/Application Support/Loose Name/x", 100); file("Library/Caches/com.apple.thing2/x", 100)
        let o = Disk.orphans(Disk.Running())[0].items, on = Set(o.map { $0.name })
        check("leftovers of apps that are gone", on.isSuperset(of: ["org.gone.app", "group.org.gone.shared", "org.wide.old.plist"]) && on.isDisjoint(with: ["AB12CD34EF.org.wide.userdata", "org.wide.big.helper", "org.wide.big.beta", "Loose Name", "com.apple.thing2"]), "\(on)")
        check("same maker is said", o.first { $0.name == "org.wide.old.plist" }?.hold.isEmpty == false && o.first { $0.name == "org.gone.app" }?.hold == "")

        // Privacy
        let ch = "Library/Application Support/Google/Chrome/", viv = "Library/Application Support/Vivaldi/Default/", ff = "Library/Application Support/Firefox/Profiles/a.default/"
        for f in ["History", "History-journal", "Visited Links", "Top Sites", "Cookies", "Login Data", "Web Data", "Bookmarks", "Sessions/Tabs_1"] { file(ch + "Profile 1/" + f, 5000); file(viv + f, 5000) }
        try! Data("{\"profile\":{\"info_cache\":{\"Profile 1\":{\"name\":\"Work\"}}}}".utf8).write(to: url(ch + "Local State"))
        file("Library/Caches/Google/Chrome/Profile 1/Cache/x"); file("Library/Caches/Vivaldi/Default/Cache/x"); file("Library/Caches/Vivaldi/Odd/Cookies", 5000)
        file(ff + "places.sqlite", 5000); file(ff + "cookies.sqlite", 5000); file("Library/Caches/Firefox/Profiles/a.default/cache2/x")
        file("Library/Safari/History.db", 5000); file("Library/Safari/History.db-wal", 5000); file("Library/Safari/Bookmarks.plist", 5000); file("Library/Caches/com.apple.Safari/x")
        let sfl = "Library/Application Support/com.apple.sharedfilelist/com.apple.LSSharedFileList."
        for f in ["RecentDocuments.sfl3", "RecentServers.sfl3", "FavoriteItems.sfl3", "ProjectsItems.sfl3", "ApplicationRecentDocuments/org.x.sfl3"] { file(sfl + f, 500) }
        let chromeOpen = Disk.Running(ids: ["com.google.Chrome"]), pg = Disk.privacy(chromeOpen), pi = pg.flatMap { $0.items }
        func inG(_ id: String) -> [Item] { pg.first { $0.id == id }?.items ?? [] }
        check("only recent lists, not the favourites", Set(inG("recent").map { $0.name }) == ["Recent documents", "Recent servers", "Open Recent menus of the apps"], "\(inG("recent").map { $0.name })")
        check("each browser has its cache and history", Set(inG("chrome").map { $0.name }) == ["Cache, Work (Profile 1)", "History, Work (Profile 1)"] && inG("safari").count == 2 && inG("vivaldi").count == 3, "\(pi.map { $0.name })")
        check("an open browser is said and held", inG("chrome").allSatisfy { $0.hold.hasPrefix("open") } && Disk.openBrowsers(pi, chromeOpen).map { $0.id } == ["chrome"] && !inG("vivaldi").contains { $0.hold.hasPrefix("open") })
        check("a browser without a window counts as open", Disk.openBrowsers(pi, Disk.Running(names: ["Google Chrome"])).map { $0.id } == ["chrome"])
        check("Firefox history is shown only, it holds the bookmarks", inG("firefox").first { $0.url.lastPathComponent == "places.sqlite" }?.locked == true)
        check("no row is a cookie, password or bookmark file that may go", !pi.contains { i in !i.locked && ([i.url] + i.also).contains { Disk.isSacred($0.lastPathComponent) } })
        let pt = Disk.tickAll(pg).map { $0.path }
        check("Tick all takes caches of closed browsers, no history, no list", !pt.isEmpty && pt.allSatisfy { $0.contains("/Library/Caches/") } && !pt.contains { $0.contains("Google") }, "\(pt)")
        check("a row counts its helper files", inG("vivaldi").first { $0.name.hasPrefix("History") }.map { $0.size == Disk.size($0.url) + $0.also.reduce(Int64(0)) { $0 + Disk.size($1) } && $0.also.count == 3 } == true)
        let stray = Item(url: file("Documents/letter", 100), size: 100), cookie = Item(url: url(viv + "Cookies"), size: 1), forced = Item(url: url(viv + "History"), size: 1, also: [url(viv + "Login Data")])
        let bad1 = Disk.clear([stray, cookie, forced], Disk.Running())
        check("cookies, passwords and strangers are refused", bad1.done == 0 && bad1.failed.count == 3 && [stray.url, cookie.url, url(viv + "Login Data"), url(viv + "History")].allSatisfy(there), "\(bad1)")
        let pr1 = Disk.clear(pi, chromeOpen)
        let stays = ["Cookies", "Login Data", "Web Data", "Bookmarks", "Sessions/Tabs_1"].flatMap { [ch + "Profile 1/" + $0, viv + $0] } + [ch + "Profile 1/History", "Library/Caches/Google/Chrome/Profile 1/Cache/x", "Library/Caches/Vivaldi/Odd/Cookies", ff + "places.sqlite", ff + "cookies.sqlite", "Library/Safari/Bookmarks.plist", sfl + "FavoriteItems.sfl3", sfl + "ProjectsItems.sfl3"]
        let goes = ["History", "History-journal", "Visited Links", "Top Sites"].map { viv + $0 } + ["Library/Caches/Vivaldi/Default", "Library/Caches/Firefox/Profiles/a.default", "Library/Safari/History.db", "Library/Safari/History.db-wal", "Library/Caches/com.apple.Safari", sfl + "RecentDocuments.sfl3", sfl + "RecentServers.sfl3", sfl + "ApplicationRecentDocuments"]
        check("clearing leaves cookies, passwords, bookmarks, tabs and the open browser", stays.allSatisfy { there(url($0)) }, "\(stays.filter { !there(url($0)) })")
        check("clearing takes the rest", goes.allSatisfy { !there(url($0)) } && pr1.done == 8 && pr1.failed.count == 4, "\(goes.filter { there(url($0)) }) \(pr1)")

        var sizes: [Int64] = [100, 100, 100, 40, 2, 2, 2]
        check("waits until macOS has emptied the pictures", Disk.settled(100, pause: 0) { sizes.count > 1 ? sizes.removeFirst() : sizes[0] } == 2)
        check("does not wait for ever", Disk.settled(100, tries: 3, pause: 0) { 100 } == 100)
        check("the Trash is promised only for what goes there", !Disk.clearText(quickLook: true, others: false).contains("Trash") && Disk.clearText(quickLook: true, others: true).contains("Trash") && !Disk.clearText(quickLook: false, others: true).contains("Quick Look"))

        // Space Lens and programs
        check("Space Lens never offers the folders of the home itself", !Disk.lensMayTrash(url("Library")) && !Disk.lensMayTrash(url("Documents")) && !Disk.lensMayTrash(url("Library/Caches")) && !Disk.lensMayTrash(url("Developer")) && !Disk.lensMayTrash(url(".claude")) && !Disk.lensMayTrash(out) && Disk.lensMayTrash(url("m")) && Disk.lensMayTrash(url("m/plain")))
        func pr(_ id: Int32, _ path: String, _ cpu: Double, _ mem: Int64) -> Sys.Proc { Sys.Proc(id: id, uid: getuid(), cpu: cpu, mem: mem, name: URL(fileURLWithPath: path).lastPathComponent, path: path) }
        let c = "/Applications/Google Chrome.app/Contents/", ps = [pr(901, c + "MacOS/Google Chrome", 5, 10), pr(902, c + "Frameworks/H.app/Contents/MacOS/H", 20, 20), pr(903, "/opt/node", 22, 5), pr(904, "node", 1, 1)]
        let byCPU = Sys.programs(ps, byMemory: false), byMem = Sys.programs(ps + [pr(905, "/opt/big", 0, 99)], byMemory: true)
        check("helpers are summed with their app", byCPU.map { $0.name } == ["Google Chrome", "node"] && byCPU[0].cpu == 25 && byCPU[0].mem == 30 && byCPU[0].procs.count == 2, "\(byCPU)")
        check("sorted by memory", byMem.map { $0.name } == ["big", "Google Chrome", "node"])
        check("several loose programs are not quit as one", byCPU[0].mayQuit && !byCPU[1].mayQuit && byMem[0].mayQuit)

        // Updater
        check("versions are compared by number", Updates.newer("3.7.10", than: "3.7.9") && Updates.newer("5.8", than: "5.6.1") && !Updates.newer("3.3.3,5004", than: "3.3.3") && !Updates.newer("2.0", than: "2.0.0"))
        check("only vN is a version", Updates.number(tag: "v12") == 12 && Updates.number(tag: "backup-v12") == nil && Updates.number(tag: "v1.2") == nil)
        func mapp(_ dir: String, _ name: String, _ id: String, _ v: String, _ build: String, _ says: String) -> URL {
            let u = url(dir + "/" + name + ".app"), x = file(dir + "/" + name + ".app/Contents/MacOS/x", 10)
            try! Data(("\0\u{1}" + says + "\0").utf8).write(to: x); try! fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: x.path)
            try! PropertyListSerialization.data(fromPropertyList: ["CFBundleIdentifier": id, "CFBundleName": name, "CFBundleExecutable": "x", "CFBundlePackageType": "APPL", "CFBundleShortVersionString": v, "CFBundleVersion": build], format: .xml, options: 0).write(to: u.appendingPathComponent("Contents/Info.plist"))
            return u
        }
        let me = Updates.owner + "/"
        let ua = [mapp("Up", "One (Mantra)", "org.m.one", "2", "2", me + "ONE"), mapp("Up", "Two", "org.m.two", "4", "5", me + "TWO"), mapp("Up", "Three", "org.m.three", "3", "3", me + "THREE"),
                  mapp("Up", "Four", "org.m.four", "35", "35", me + "HELPER\0" + me + "FOUR.git"), mapp("Up", "Five", "org.m.five", "1", "1", me + "FIVE"), mapp("Up", "Six", "org.m.six", "1", "1", "nothing"), mapp("Up", "Seven", "org.m.seven", "7", "7", me + "GONE")]
        check("the repositories a program names", Updates.repos(in: ua[3].appendingPathComponent("Contents/MacOS/x")) == ["HELPER", "FOUR"])
        // the shape of a real answer of `gh api graphql`, 23.12.2026
        let latest = ["ONE": ("v3", ["notes.txt", "app.zip"]), "TWO": ("v5", ["app.zip"]), "THREE": ("backup-v9", ["THREE.zip"]), "HELPER": ("v31", ["app.zip"]), "FOUR": ("v35", ["app.zip"]), "FIVE": ("v25", ["five.apk"])]
        let answer: ([String]) -> String = { rs in
            "{\"data\":{" + rs.enumerated().map { i, r in latest[r].map { l in "\"r\(i)\":{\"latestRelease\":{\"tagName\":\"\(l.0)\",\"releaseAssets\":{\"nodes\":[" + l.1.map { "{\"name\":\"\($0)\"}" }.joined(separator: ",") + "]}}}" } ?? "\"r\(i)\":null" }.joined(separator: ",") + "},\"errors\":[{\"type\":\"NOT_FOUND\"}]}"
        }
        let um = Updates.mantra(ua, open: Updates.Open(), github: answer)
        check("only the app with a newer app release is offered", um?.list.map { $0.name } == ["One (Mantra)"] && um?.asked == 6 && um?.list.first?.new == "3", "\(String(describing: um))")
        check("no answer is not 'all new'", Updates.mantra(ua, open: Updates.Open(), github: { _ in "" }) == nil && Updates.brew(outdated: "", info: "", folder: url("Up"), open: Updates.Open()) == nil)
        let oneOpen = Updates.Open(paths: [ua[0].path + "/Contents/MacOS/x"])
        check("an open app carries no tick", Updates.mantra(ua, open: oneOpen, github: answer)?.list.first.map { Updates.item($0).locked && $0.hold == Updates.isOpen } == true)
        _ = mapp("Up", "Self", "org.c.self", "9.1", "1", ""); _ = mapp("Up", "Term", "org.c.term", "3.6.11", "1", ""); _ = mapp("Up", "Plain", "org.c.plain", "5.6.1", "0", "")
        func ck(_ n: String, _ old: String, _ new: String) -> String { "{\"name\":\"\(n)\",\"installed_versions\":[\"\(old)\"],\"current_version\":\"\(new)\",\"pinned\":false}" }
        func inf(_ n: String, _ arts: String) -> String { "{\"token\":\"\(n)\",\"full_token\":\"\(n)\",\"name\":[\"\(n.capitalized)\"],\"artifacts\":[\(arts)]}" }
        let ub = Updates.brew(outdated: "{\"formulae\":[],\"casks\":[" + [ck("self", "8.0", "9.1,77"), ck("term", "3.6.11", "3.7.10"), ck("plain", "5.6", "5.8"), ck("gone", "1.1", "1.4"), ck("pack", "1", "2"), ck("late", "latest", "latest"), ck("cli", "1.0", "1.1")].joined(separator: ",") + "]}",
                              info: "{\"casks\":[" + [inf("self", "{\"app\":[\"Self.app\"]}"), inf("term", "{\"uninstall\":[{\"quit\":\"org.c.term\"}]},{\"app\":[\"Term.app\"]}"), inf("plain", "{\"app\":[\"Plain.app\"]}"), inf("gone", "{\"app\":[\"Gone.app\"]}"), inf("pack", "{\"pkg\":[\"p.pkg\"]}"), inf("late", ""), inf("cli", "{\"binary\":[\"cli\"]}")].joined(separator: ",") + "]}",
                              folder: url("Up"), open: Updates.Open(ids: ["org.c.term"]))
        let uh = Dictionary(uniqueKeysWithValues: (ub?.list ?? []).map { ($0.name, $0.hold) })
        check("brew: updated itself and no number are left out", Set(uh.keys) == ["Term", "Plain", "Gone", "Pack", "Cli"] && ub?.left == 2, "\(uh)")
        check("brew: open, gone and password are held, the rest may go", uh["Term"] == Updates.isOpen && uh["Gone"]?.hasPrefix("not in Applications") == true && uh["Pack"]?.contains("password") == true && uh["Plain"] == "" && uh["Cli"] == "", "\(uh)")
        // the swap, with a made-up release
        func zip(_ v: String, _ id: String, _ to: URL) -> String? {
            try? fm.removeItem(at: url("rel")); let a = mapp("rel", "One (Mantra)", id, v, v, me + "ONE")
            return Sys.run("/usr/bin/ditto", ["-c", "-k", "--keepParent", a.path, to.path]).status == 0 ? nil : "zip"
        }
        let offer = um?.list ?? [], ver = { Updates.whole(Updates.plist(ua[0])) }
        let u1 = Updates.run(offer, open: { oneOpen }, sign: "-") { _, _, _, _ in "never asked" }
        check("an app opened since is left as it is", u1.done == 0 && u1.failed.first?.contains("is open") == true && ver() == 2, "\(u1)")
        let u2 = Updates.run(offer, open: { Updates.Open() }, sign: "-") { _, _, z, d in zip("3", "org.other", d.appendingPathComponent(z)) }
        check("a release with another app changes nothing", u2.done == 0 && u2.failed.first?.contains("another application") == true && ver() == 2, "\(u2)")
        let u3 = Updates.run(offer, open: { Updates.Open() }, sign: "-") { _, _, z, d in zip("2", "org.m.one", d.appendingPathComponent(z)) }
        check("a release that is not newer changes nothing", u3.done == 0 && ver() == 2, "\(u3)")
        let u4 = Updates.run(offer, open: { Updates.Open() }, sign: "no such identity") { _, _, z, d in zip("3", "org.m.one", d.appendingPathComponent(z)) }
        check("a failed signature changes nothing", u4.done == 0 && u4.failed.first?.contains("signing") == true && ver() == 2, "\(u4)")
        let u5 = Updates.run(offer, open: { Updates.Open() }, sign: "-") { _, _, z, d in zip("3", "org.m.one", d.appendingPathComponent(z)) }
        check("the update stands, the old one is in the Trash", u5.done == 1 && u5.failed.isEmpty && ver() == 3 && there(url(".Trash/One (Mantra) (old v2).app")) && !there(url("Up/One (Mantra) (old v2).app")), "\(u5)")
        check("nothing is left of the download", Disk.list(Disk.lib("Caches/community.auroville.maccleaner/updates")).isEmpty)

        // numbers and tools
        check("memory is 16 GB", memory(17_179_869_184).hasPrefix("16"), memory(17_179_869_184))
        check("swap is read", Sys.swapBytes("total = 9216.00M  used = 7958.00M  free = 1258.00M") == 7958 * 1_048_576)
        // the menu-bar monitor
        func pulse(_ gb: Double, _ pct: Int, _ pressure: Int, _ load: Double) -> Sys.Pulse { Sys.Pulse(diskFree: Int64(gb * 1e9), diskTotal: 994_000_000_000, memFreePct: pct, pressure: pressure, load: load, cores: 10) }
        check("the menu bar says disk, memory, load", pulse(464.9, 53, 1, 3.24).words == "464 GB 53% 3.2" && pulse(1240, 7, 1, 41.6).words == "1.2 TB 7% 42", pulse(464.9, 53, 1, 3.24).words + " / " + pulse(1240, 7, 1, 41.6).words)
        let states = [pulse(464, 53, 1, 3), pulse(464, 53, 1, 27), pulse(20, 53, 1, 27), pulse(464, 9, 2, 27), pulse(5, 9, 2, 3), pulse(5, 2, 4, 3)].map { $0.state }
        check("the worst thing is named first", states == ["CALM", "BUSY", "DISK LOW", "MEMORY TIGHT", "DISK FULL", "MEMORY FULL"], "\(states)")
        let now = Sys.pulse(), said = Sys.sh("memory_pressure | tail -1")
        let pct = said.range(of: #"\d+(?=%)"#, options: .regularExpression).flatMap { Int(said[$0]) } ?? -100
        check("memory is what memory_pressure says", abs(now.memFreePct - pct) <= 5, "\(now.memFreePct) and \(pct)")
        check("this machine's own reading", now.diskFree > 0 && now.diskFree < now.diskTotal && [1, 2, 4].contains(now.pressure) && now.load > 0 && now.cores > 0, "\(now)")
        check("much error output does not hang", Sys.sh("head -c 300000 /dev/zero | tr '\\0' x 1>&2").count == 300_000)
        check("both forms of Launch Services", Sys.launchServicesCommand(help: "-kill Reset").contains("-kill") && !Sys.launchServicesCommand(help: "-gc").contains("-kill"))
        if getenv("CI") != nil {      // a machine that is thrown away
            let c = Sys.launchServicesCommand(help: Sys.run(Sys.lsregister, ["-h"]).out), o = Sys.run("/bin/zsh", ["-c", c])
            print("      " + c + " -> \(o.status) " + o.out.prefix(300)); check("Launch Services rebuild runs", o.status == 0)
        }
        print(bad == 0 ? "ALL PASS" : "\(bad) FAILED")
        if bad > 0 { try? fm.removeItem(atPath: base); exit(1) }
    }
}
