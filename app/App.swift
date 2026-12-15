import AppKit
import SwiftUI

let VERSION = 9
let APP_NAME = "Workers (Mantra)"

@main
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate, NSWindowDelegate {
    static let shared = AppDelegate()
    var window: NSWindow?
    var clock: Timer?
    let store = Store.shared
    let limits = LimitReader()
    let guardReader = GuardReader()

    static let size: (Int, Int) = {
        let a = CommandLine.arguments
        guard let i = a.firstIndex(of: "--size"), i + 1 < a.count else { return (600, 780) }
        let n = a[i + 1].split(separator: "x").compactMap { Int($0) }
        return n.count == 2 ? (n[0], n[1]) : (600, 780)
    }()
    static let behind = CommandLine.arguments.contains("--behind")

    static func main() {
        if CommandLine.arguments.contains("--dump") { _ = Scanner.shared.dump(); exit(0) }
        let app = NSApplication.shared
        app.delegate = AppDelegate.shared
        app.setActivationPolicy(behind ? .accessory : .regular)
        app.run()
    }

    func applicationDidFinishLaunching(_ n: Notification) {
        mainMenu()
        if store.filter == .all { Scanner.shared.setHorizon(days: 7) }
        Scanner.shared.onUpdate = { [weak self] ws, progress in
            guard let self else { return }
            self.store.workers = ws
            self.store.progress = progress
            self.store.loaded = true
            self.dockBadge()
        }
        Scanner.shared.ledger.onProgress = { [weak self] _, _ in
            DispatchQueue.main.async { self?.store.count() }
        }
        Scanner.shared.start()
        limits.onChange = { [weak self] l in
            guard let self, self.store.limits != l else { return }
            self.store.limits = l
        }
        limits.start()
        guardReader.onChange = { [weak self] v in
            guard let self else { return }
            self.store.guardView = v
            self.dockBadge()
        }
        guardReader.start()

        let t = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
            guard let self, let w = self.window, w.isVisible, w.occlusionState.contains(.visible) else { return }
            self.store.now = Date()
        }
        RunLoop.main.add(t, forMode: .common)
        clock = t

        let args = CommandLine.arguments
        if let i = args.firstIndex(of: "--usage"), i + 1 < args.count, let s = Span(rawValue: args[i + 1].uppercased()) { store.span = s; store.usageOpen = true }
        if !args.contains("--no-window") { showWindow() }
        if !AppDelegate.behind { Updater.checkAtStart() }
    }

    func applicationWillTerminate(_ n: Notification) { Scanner.shared.ledger.saveNow() }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool { showWindow(); return true }


    func showWindow() {
        if window == nil {
            let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: AppDelegate.size.0, height: AppDelegate.size.1),
                             styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                             backing: .buffered, defer: false)
            w.title = APP_NAME
            w.titlebarAppearsTransparent = true
            w.titleVisibility = .hidden
            w.isMovableByWindowBackground = true
            w.backgroundColor = Site.nsBg
            w.appearance = NSAppearance(named: .darkAqua)
            w.isReleasedWhenClosed = false
            w.minSize = NSSize(width: 440, height: 360)
            w.delegate = self
            w.contentView = NSHostingView(rootView: MainView().environmentObject(store))
            w.center()
            if !AppDelegate.behind { w.setFrameAutosaveName("workers.window") }
            w.level = UserDefaults.standard.bool(forKey: "top") ? .floating : .normal
            window = w
        }
        store.now = Date()
        if AppDelegate.behind { window?.orderBack(nil); return }
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }

    func show(worker id: String) {
        if store.filter == .running, !store.running.contains(where: { $0.id == id }) { store.filter = .today }
        store.expanded.insert(id)
        showWindow()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { self.store.focus = id }
    }


    func dockBadge() {
        let n = store.running.count
        let g = store.guardView
        if g.tone == .ok && !g.down {
            NSApp.dockTile.contentView = nil
            NSApp.dockTile.badgeLabel = n > 0 ? "\(n)" : nil
        } else {
            NSApp.dockTile.badgeLabel = nil
            let v = DockBadgeView(frame: NSRect(x: 0, y: 0, width: 128, height: 128))
            v.text = n > 0 ? "\(n)" : "!"
            v.color = NSColor(GuardStyle.color(g.tone, down: g.down))
            NSApp.dockTile.contentView = v
        }
        NSApp.dockTile.display()
    }

    func fill(_ menu: NSMenu) {
        menu.removeAllItems()
        let run = store.running
        let head = NSMenuItem(title: run.isEmpty ? "No worker is running" : "\(run.count) running \u{00B7} \(store.finishedToday) finished today",
                              action: nil, keyEquivalent: "")
        head.isEnabled = false
        menu.addItem(head)
        if !run.isEmpty { menu.addItem(.separator()) }
        for w in run.prefix(25) {
            let mi = NSMenuItem(title: Words.clip("\(w.desc)  \u{2014}  \(w.doing)", 90), action: #selector(openWorker(_:)), keyEquivalent: "")
            mi.target = self
            mi.representedObject = w.id
            mi.toolTip = "\(w.modelName) \u{00B7} \(w.session)"
            mi.image = AppDelegate.dot(Site.modelColor(w.modelName))
            menu.addItem(mi)
        }
        menu.addItem(.separator())
        menu.addItem(withTitle: "Open Workers", action: #selector(openWindow), keyEquivalent: "o").target = self
        menu.addItem(withTitle: "Check for update", action: #selector(checkUpdate), keyEquivalent: "").target = self
    }

    func menuNeedsUpdate(_ menu: NSMenu) { fill(menu) }

    func applicationDockMenu(_ sender: NSApplication) -> NSMenu? {
        let m = NSMenu(); fill(m); return m
    }

    @objc func openWorker(_ sender: NSMenuItem) { if let id = sender.representedObject as? String { show(worker: id) } }
    @objc func openWindow() { showWindow() }
    @objc func checkUpdate() { Updater.checkAtStart(delay: 0, manual: true) }
    @objc func quit() { NSApp.terminate(nil) }

    func mainMenu() {
        let bar = NSMenu()
        let appItem = NSMenuItem(); bar.addItem(appItem)
        let am = NSMenu()
        am.addItem(withTitle: "Check for update", action: #selector(checkUpdate), keyEquivalent: "").target = self
        am.addItem(.separator())
        am.addItem(withTitle: "Quit \(APP_NAME)", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appItem.submenu = am
        let wkItem = NSMenuItem(); bar.addItem(wkItem)
        let wk = NSMenu(title: "Workers")
        wk.delegate = self
        wkItem.submenu = wk
        let editItem = NSMenuItem(); bar.addItem(editItem)
        let em = NSMenu(title: "Edit")
        em.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        em.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editItem.submenu = em
        let winItem = NSMenuItem(); bar.addItem(winItem)
        let wm = NSMenu(title: "Window")
        wm.addItem(withTitle: "Close", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        winItem.submenu = wm
        NSApp.mainMenu = bar
    }


    static func dot(_ c: Color) -> NSImage {
        let ns = NSColor(c)
        let img = NSImage(size: NSSize(width: 10, height: 10), flipped: false) { r in
            ns.setFill(); NSBezierPath(ovalIn: r.insetBy(dx: 1.5, dy: 1.5)).fill(); return true
        }
        return img
    }
}

final class DockBadgeView: NSView {
    var text = "", color = NSColor.red
    override func draw(_ r: NSRect) {
        NSApp.applicationIconImage?.draw(in: bounds)
        let d: CGFloat = 52, box = NSRect(x: bounds.maxX - d - 2, y: bounds.maxY - d - 2, width: d, height: d)
        color.setFill(); NSBezierPath(ovalIn: box).fill()
        let a: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 32, weight: .bold), .foregroundColor: NSColor.black]
        let sz = (text as NSString).size(withAttributes: a)
        (text as NSString).draw(at: NSPoint(x: box.midX - sz.width / 2, y: box.midY - sz.height / 2), withAttributes: a)
    }
}
