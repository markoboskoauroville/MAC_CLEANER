// Updater.swift: the app updates itself from its own GitHub releases. One file, the same in every Mac app: only the constants in
// Updater.Config change. Marko, 24.12.2026: "Put the version number at the top and when I click it, I go to update and also this
// mixer is automatically detect if there is new version and it start to update. And every new app should have this by default.
// No, no question asked." (Before that, 14.11.2026, it asked "Do you want to update?"; that question is gone.)
//
// At start and every 30 minutes, in the background: `gh release view` on the app's repository (private repos work, gh is signed in
// on the Mac). A Latest tag vN with N > VERSION: the release's app.zip is downloaded to ~/Library/Caches/<bundle id>/update and
// unpacked; then a small script waits for this app to quit, swaps the new .app in at the same path (the old one kept until the new
// one is signed "Mantra Apps", so Accessibility and the other permissions stay) and opens it. A lookup that FAILED is tried again
// after 15 s, 1 min and 5 min (22.12.2026: one `gh release view` hung for 31 s at a start).
// The version at the top of the window is a button: checkAtStart(delay: 0, manual: true). What happens is told to `onStatus` (put it
// beside the version); an app without it gets a small message. `mayRestart` = false holds the swap back (an app that carries sound
// waits for silence); a click does not wait. A version that was tried and did not take is not started again by itself for six hours.
// 23.12.2026: the unpacked copy waits as NAME.app.update and is deleted once installed: a second bundle ending in .app is
// offered by Spotlight, and an old copy was started that way (Marko: "always keep one copy of the app only").
import AppKit

enum Updater {
    struct Config {
        static let repo = "markoboskoauroville/MAC_CLEANER"
        static let asset = "app.zip"
        static let sign = "Mantra Apps"
    }

    enum Answer { case newer(Int, URL), newest, failed }

    static var busy = false, answered = false
    static var onNewer: (Int, URL, Bool) -> Void = { start(version: $0, newApp: $1, manual: $2) }   // a test listens here
    static var onStatus: ((String) -> Void)?                     // one short line for the place beside the version; "" = nothing to say
    static var mayRestart: () -> Bool = { true }                 // asked before the swap, every 5 s until it says yes
    private static var timer: Timer?, waiting: (Int, URL)?
    static var gh = ["/opt/homebrew/bin/gh", "/usr/local/bin/gh"].first { FileManager.default.isExecutableFile(atPath: $0) }
    static var cache = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Caches/\(Bundle.main.bundleIdentifier ?? APP_NAME)/update")

    /// Called once from applicationDidFinishLaunching. `manual` = the click on the version: it also says "up to date".
    static func checkAtStart(delay: Double = 4, manual: Bool = false, retries: [Double] = [15, 60, 300]) {
        if timer == nil { timer = Timer.scheduledTimer(withTimeInterval: 1800, repeats: true) { _ in if waiting == nil { checkAtStart(delay: 0, retries: []) } } }
        if manual, let (v, app) = waiting { waiting = nil; start(version: v, newApp: app, manual: true); return }     // a click does not wait
        guard !busy else { return }
        busy = true
        if manual { onStatus?("looking...") }
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + delay) {
            let found = findAndDownload()
            DispatchQueue.main.async {
                busy = false
                switch found {
                case let .newer(v, app): answered = true; onNewer(v, app, manual)
                case .newest: answered = true; if manual { say("newest version", "\(APP_NAME) v\(VERSION) is the newest version.") }
                case .failed:
                    if manual { say("no answer, try again", "Could not find out if there is a newer version. Try again in a minute.") }
                    else if let wait = retries.first {
                        log("no answer, trying again in \(Int(wait)) s")
                        DispatchQueue.main.asyncAfter(deadline: .now() + wait) {
                            if !answered { checkAtStart(delay: 0, retries: Array(retries.dropFirst())) }
                        }
                    }
                }
            }
        }
    }

    /// The Latest release; downloaded and unpacked when it is newer. `.newer` = (version, path of the new .app).
    static func findAndDownload() -> Answer {
        guard let gh else { log("no gh on this Mac"); return .failed }
        guard let out = run(gh, ["release", "view", "--repo", Config.repo, "--json", "tagName"]),
              let j = try? JSONSerialization.jsonObject(with: Data(out.utf8)) as? [String: Any],
              let tag = j["tagName"] as? String,
              let v = Int(tag.filter(\.isNumber)) else { log("no release info"); return .failed }
        guard v > VERSION else { log("v\(VERSION) is the newest (Latest is \(tag))"); return .newest }
        let fm = FileManager.default
        let dir = cache.appendingPathComponent(tag)
        let zip = dir.appendingPathComponent(Config.asset)
        let unpacked = dir.appendingPathComponent("app")
        let appName = (Bundle.main.bundlePath as NSString).lastPathComponent
        let newApp = unpacked.appendingPathComponent(appName + ".update")   // not .app: Spotlight must not offer it
        if !fm.fileExists(atPath: newApp.path) {       // never download the same version twice (SIM data)
            DispatchQueue.main.async { onStatus?("downloading v\(v)") }
            try? fm.removeItem(at: cache)
            try? fm.createDirectory(at: unpacked, withIntermediateDirectories: true)
            guard run(gh, ["release", "download", tag, "--repo", Config.repo, "--pattern", Config.asset,
                           "-D", dir.path, "--clobber"]) != nil,
                  run("/usr/bin/ditto", ["-x", "-k", zip.path, unpacked.path]) != nil,
                  (try? fm.moveItem(at: unpacked.appendingPathComponent(appName), to: newApp)) != nil else { log("download of \(tag) failed"); try? fm.removeItem(at: dir); return .failed }
        }
        log("v\(v) downloaded")
        return .newer(v, newApp)
    }

    /// No question. By itself: only when the app may restart now, and not again and again for a version that did not take.
    static func start(version v: Int, newApp: URL, manual: Bool) {
        let d = UserDefaults.standard, now = Date().timeIntervalSince1970
        if !manual {
            if d.integer(forKey: "updater.tried") == v, now - d.double(forKey: "updater.triedAt") < 6 * 3600 {
                log("v\(v) was tried and this is still v\(VERSION): not again by itself"); onStatus?("v\(v) did not install, click"); return
            }
            guard mayRestart() else {
                if waiting == nil { log("v\(v) waits: the app is in use") }
                waiting = (v, newApp); onStatus?("v\(v) ready, waits")
                DispatchQueue.main.asyncAfter(deadline: .now() + 5) { if let (w, app) = waiting { waiting = nil; start(version: w, newApp: app, manual: false) } }
                return
            }
        }
        d.set(v, forKey: "updater.tried"); d.set(now, forKey: "updater.triedAt")
        onStatus?("installing v\(v)")
        install(newApp)
    }

    /// The swap runs in a detached shell after this app quits; the old copy comes back if anything fails.
    static func install(_ newApp: URL) {
        let target = Bundle.main.bundlePath
        let script = cache.appendingPathComponent("install.sh")
        let sh = """
        #!/bin/sh
        T="$1"; N="$2"; P="$3"; S="$4"
        while kill -0 "$P" 2>/dev/null; do sleep 0.2; done
        W="$N"; N="${W%.update}"; [ "$W" = "$N" ] || mv "$W" "$N" || { open "$T"; exit 1; }
        back() { [ "$W" = "$N" ] || mv "$N" "$W"; open "$T"; exit 1; }
        xattr -dr com.apple.quarantine "$N" 2>/dev/null
        codesign --force -s "$S" "$N" || back
        rm -rf "$T.old"; mv "$T" "$T.old" || back
        if ditto "$N" "$T"; then rm -rf "$T.old" "$N"; else rm -rf "$T"; mv "$T.old" "$T"; back; fi
        open "$T"
        """
        do { try sh.write(to: script, atomically: true, encoding: .utf8) } catch { tell("Update failed: \(error)"); return }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = [script.path, target, newApp.path, String(getpid()), Config.sign]
        p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { tell("Update failed: \(error)"); return }
        log("installing \(newApp.path) over \(target)")
        NSApp.terminate(nil)
    }

    private static func say(_ short: String, _ long: String) {
        guard let show = onStatus else { tell(long); return }
        show(short); DispatchQueue.main.asyncAfter(deadline: .now() + 6) { if !busy, waiting == nil { show("") } }
    }

    static func tell(_ s: String) {
        let a = NSAlert(); a.messageText = APP_NAME; a.informativeText = s; a.runModal()
    }

    @discardableResult
    static func run(_ exe: String, _ args: [String]) -> String? {
        let p = Process(), out = Pipe()
        p.executableURL = URL(fileURLWithPath: exe); p.arguments = args
        p.standardOutput = out; p.standardError = FileHandle.nullDevice
        var env = ProcessInfo.processInfo.environment
        env["PATH"] = "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin"; env["GH_PROMPT_DISABLED"] = "1"
        p.environment = env
        do { try p.run() } catch { return nil }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return p.terminationStatus == 0 ? String(decoding: data, as: UTF8.self) : nil
    }

    static func log(_ s: String) { NSLog("[Updater] %@", s) }
}
