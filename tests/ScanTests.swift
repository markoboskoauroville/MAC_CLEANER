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

        // numbers and tools
        check("memory is 16 GB", memory(17_179_869_184).hasPrefix("16"), memory(17_179_869_184))
        check("swap is read", Sys.swapBytes("total = 9216.00M  used = 7958.00M  free = 1258.00M") == 7958 * 1_048_576)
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
