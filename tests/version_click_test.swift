// version_click_test.swift [app]: the version at the top is a button, and pressing it runs the updater (v10).
// Starts the built app itself (default build/, or give the .app), presses by Accessibility only (no mouse, no key), quits it
// again. Its window is kept on the MacBook's own display, its preferences are put back as they were.
//   /usr/bin/swift tests/version_click_test.swift ["/Applications/Mac Cleaner (Mantra).app"]
import AppKit
import ApplicationServices

let id = "community.auroville.maccleaner"
let here = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
let app = URL(fileURLWithPath: CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : here.appendingPathComponent("build/Mac Cleaner (Mantra).app").path)
let plist = NSDictionary(contentsOf: app.appendingPathComponent("Contents/Info.plist"))
let version = "v" + (plist?["CFBundleShortVersionString"] as? String ?? "?")
guard NSRunningApplication.runningApplications(withBundleIdentifier: id).isEmpty else { print("FAIL: the app already runs; not touched"); exit(2) }
guard AXIsProcessTrusted() else { print("FAIL: no Accessibility permission for this terminal"); exit(2) }

let prefs = UserDefaults.standard.persistentDomain(forName: id)
// the built-in display, in AppKit's coordinates, for the frame the app reads at start
let inner = NSScreen.screens.first { CGDisplayIsBuiltin($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as! CGDirectDisplayID) != 0 }
let logURL = FileManager.default.temporaryDirectory.appendingPathComponent("version_click_\(getpid()).log")
FileManager.default.createFile(atPath: logURL.path, contents: nil)
let p = Process()
p.executableURL = app.appendingPathComponent("Contents/MacOS/MacCleaner")
if let s = inner?.visibleFrame, let all = inner?.frame {
    let frame = "\(Int(s.minX) + 20) \(Int(s.minY)) 1180 760 \(Int(all.minX)) \(Int(all.minY)) \(Int(all.width)) \(Int(all.height))"
    p.arguments = ["-NSWindow Frame main", frame, "-NSWindow Frame MacCleaner.Root-1-AppWindow-1", frame]
}
p.standardError = try! FileHandle(forWritingTo: logURL); p.standardOutput = FileHandle.nullDevice

func finish(_ text: String, _ code: Int32) -> Never {
    if p.isRunning { p.terminate(); p.waitUntilExit() }
    if let prefs { UserDefaults.standard.setPersistentDomain(prefs, forName: id) } else { UserDefaults.standard.removePersistentDomain(forName: id) }
    UserDefaults.standard.synchronize()
    try? FileManager.default.removeItem(at: logURL)
    print(text); exit(code)
}
func attr(_ e: AXUIElement, _ name: String) -> Any? { var v: CFTypeRef?; return AXUIElementCopyAttributeValue(e, name as CFString, &v) == .success ? v : nil }
func words(_ e: AXUIElement) -> [String] { ["AXTitle", "AXDescription", "AXValue"].compactMap { attr(e, $0) as? String }.filter { !$0.isEmpty } }
func all(_ e: AXUIElement, _ depth: Int = 0) -> [AXUIElement] { depth > 12 ? [e] : [e] + ((attr(e, "AXChildren") as? [AXUIElement]) ?? []).flatMap { all($0, depth + 1) } }

do { try p.run() } catch { finish("FAIL: could not start \(app.path): \(error)", 1) }
let ax = AXUIElementCreateApplication(p.processIdentifier)
var window: AXUIElement?
for _ in 0..<100 where window == nil { usleep(100_000); window = (attr(ax, "AXWindows") as? [AXUIElement])?.first }
guard let window else { finish("FAIL: no window", 1) }
// still on another display: our own window is moved over
let builtin = CGDisplayBounds(CGMainDisplayID()), inside = inner.map { CGDisplayBounds($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as! CGDirectDisplayID) } ?? builtin
var at = CGPoint.zero
if let v = attr(window, "AXPosition") { AXValueGetValue(v as! AXValue, .cgPoint, &at) }
if !inside.contains(at) {
    var to = CGPoint(x: inside.minX + 20, y: inside.minY + 40)
    AXUIElementSetAttributeValue(window, "AXPosition" as CFString, AXValueCreate(.cgPoint, &to)!)
    print("window moved to the built-in display from \(at)")
}
sleep(10)   // the check at start (4 s + gh) is over, so what appears now comes from the press
guard let button = all(window).first(where: { words($0).contains(version) }) else { finish("FAIL: nothing titled \(version) in the window", 1) }
let role = attr(button, "AXRole") as? String ?? "?"
guard role == "AXButton" else { finish("FAIL: \(version) is \(role), not a button", 1) }
let said = ["looking...", "newest version", "no answer, try again"]
func status() -> String? { all(window).flatMap(words).first { w in said.contains(w) || w.hasPrefix("downloading v") || w.hasPrefix("installing v") } }
if let s = status() { finish("FAIL: '\(s)' stands there before the press", 1) }
let logBefore = (try? String(contentsOf: logURL, encoding: .utf8))?.count ?? 0
let pressed = Date()
guard AXUIElementPerformAction(button, "AXPress" as CFString) == .success else { finish("FAIL: AXPress refused", 1) }
var line: String?, shown: [String] = []
for _ in 0..<300 {
    if let s = status(), !shown.contains(s) { shown.append(s) }
    let log = (try? String(contentsOf: logURL, encoding: .utf8)) ?? ""
    line = log.dropFirst(logBefore).split(separator: "\n").first { $0.contains("[Updater]") }.map(String.init)
    if line != nil && shown.contains(where: { $0 != "looking..." }) { break }
    usleep(100_000)
}
if shown.isEmpty { finish("FAIL: pressed, no status line beside the version", 1) }
guard let line else { finish("FAIL: status \(shown) but no [Updater] log line after the press", 1) }
let f = DateFormatter(); f.dateFormat = "HH:mm:ss.SSS"
finish("PASS: \(version) is a button; pressed \(f.string(from: pressed)); status \(shown); log: \(line)", 0)
