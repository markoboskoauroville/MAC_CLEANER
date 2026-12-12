// Gear.swift (MANTRA_MANIFEST kits/mac-gear): the two things every Mantra Mac app has in its upper right corner.
// Marko, 12.12.2026: "each app should have a gear in the upper right corner, which is settings. In that gear, if no
// settings are needed, at least there is one setting called 'uninstall app', and this is a process to remove this app
// from my system." and "The X in the upper right corner in every app should actually close the app completely ... When
// I hover over it, it gives me the pop-up. It says 'close the app'; 'close the window' is the Mac part, upper left."
//   HStack { ...; GearButton { /* the app's own settings, or nothing */ }; QuitX() }
// Copy this file into the app's sources unchanged. It needs nothing but SwiftUI and AppKit.
import SwiftUI
import AppKit

/// ✕ in the far upper right: quits the app (not the window). Hover says "Close the app".
struct QuitX: View {
    var before: (() -> Void)? = nil            // something the app must do first (stop a recording, save)
    var body: some View {
        Image(systemName: "xmark").font(.system(size: 14, weight: .semibold)).foregroundColor(.secondary)
            .frame(width: 28, height: 28).contentShape(Rectangle())
            .onTapGesture { quit() }
            .help("Close the app")
            .accessibilityElement(children: .ignore).accessibilityLabel("Close the app").accessibilityIdentifier("quit")
            .accessibilityAddTraits(.isButton).accessibilityAction(.default) { quit() }
    }
    private func quit() { before?(); NSApp.terminate(nil) }
}

/// The gear: a popover with the app's own settings on top (when it has any) and "Uninstall app…" always at the bottom.
struct GearButton<Content: View>: View {
    var beforeUninstall: (() -> Void)? = nil   // e.g. close a door, stop a service, remove a launch agent
    @ViewBuilder var content: () -> Content
    @State private var shown = false
    var body: some View {
        Image(systemName: "gearshape").font(.system(size: 15, weight: .regular)).foregroundColor(.secondary)
            .frame(width: 28, height: 28).contentShape(Rectangle())
            .onTapGesture { shown.toggle() }
            .help("Settings")
            .accessibilityElement(children: .ignore).accessibilityLabel("Settings").accessibilityIdentifier("settings")
            .accessibilityAddTraits(.isButton).accessibilityAction(.default) { shown.toggle() }
            .popover(isPresented: $shown, arrowEdge: .bottom) {
                VStack(alignment: .leading, spacing: 12) {
                    Text("Settings").font(.system(size: 13, weight: .semibold))
                    content()
                    Divider()
                    Button(role: .destructive) { shown = false; Uninstall.ask(before: beforeUninstall) } label: {
                        Label("Uninstall app…", systemImage: "trash")
                    }
                    .accessibilityIdentifier("uninstall")
                }
                .padding(16).frame(minWidth: 240, alignment: .leading)
            }
    }
}
extension GearButton where Content == EmptyView {
    init(beforeUninstall: (() -> Void)? = nil) { self.init(beforeUninstall: beforeUninstall, content: { EmptyView() }) }
}

enum Uninstall {
    /// what goes: the app itself (to the Trash, so it can be put back), its preferences, saved window state, caches,
    /// its Application Support folder and its launch agent, when they carry the app's bundle identifier or name
    static func targets() -> [URL] {
        let fm = FileManager.default, home = fm.homeDirectoryForCurrentUser
        let id = Bundle.main.bundleIdentifier ?? "", name = (Bundle.main.infoDictionary?["CFBundleName"] as? String) ?? Bundle.main.bundleURL.deletingPathExtension().lastPathComponent
        var list: [URL] = [Bundle.main.bundleURL]
        guard !id.isEmpty else { return list }
        for rel in ["Library/Preferences/\(id).plist", "Library/Saved Application State/\(id).savedState", "Library/Caches/\(id)",
                    "Library/HTTPStorages/\(id)", "Library/Application Support/\(id)", "Library/Application Support/\(name)",
                    "Library/LaunchAgents/\(id).plist", "Library/Containers/\(id)"] {
            let u = home.appendingPathComponent(rel)
            if fm.fileExists(atPath: u.path) { list.append(u) }
        }
        return list
    }

    static func ask(before: (() -> Void)?) {
        let name = Bundle.main.bundleURL.deletingPathExtension().lastPathComponent
        let t = targets()
        let a = NSAlert()
        a.alertStyle = .warning
        a.messageText = "Uninstall \(name)?"
        a.informativeText = "These go to the Trash:\n" + t.map { "• " + $0.path.replacingOccurrences(of: NSHomeDirectory(), with: "~") }.joined(separator: "\n") + "\n\nYou can put them back from the Trash."
        a.addButton(withTitle: "Uninstall"); a.addButton(withTitle: "Cancel")
        a.buttons.first?.hasDestructiveAction = true
        guard a.runModal() == .alertFirstButtonReturn else { return }
        before?()
        let id = Bundle.main.bundleIdentifier ?? ""
        // a launch agent of this app is unloaded before its file goes
        let agent = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/LaunchAgents/\(id).plist")
        if !id.isEmpty, FileManager.default.fileExists(atPath: agent.path) {
            let p = Process(); p.executableURL = URL(fileURLWithPath: "/bin/launchctl"); p.arguments = ["bootout", "gui/\(getuid())", agent.path]
            try? p.run(); p.waitUntilExit()
        }
        var failed: [String] = []
        for u in t.reversed() {                       // the app itself last
            do { try FileManager.default.trashItem(at: u, resultingItemURL: nil) } catch { failed.append(u.lastPathComponent) }
        }
        if !id.isEmpty { UserDefaults.standard.removePersistentDomain(forName: id) }
        if !failed.isEmpty {
            let b = NSAlert(); b.messageText = "Not everything could be removed"; b.informativeText = failed.joined(separator: "\n"); b.runModal()
        }
        NSApp.terminate(nil)
    }
}
