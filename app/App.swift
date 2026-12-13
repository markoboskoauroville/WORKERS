import AppKit
import SwiftUI

let VERSION = 3
let APP_NAME = "Workers (Mantra)"

@main
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate, NSWindowDelegate {
    static let shared = AppDelegate()
    var item: NSStatusItem!
    var window: NSWindow?
    var clock: Timer?
    let store = Store.shared

    static func main() {
        if CommandLine.arguments.contains("--dump") { Scanner.shared.dump(); exit(0) }
        let app = NSApplication.shared
        app.delegate = AppDelegate.shared
        app.setActivationPolicy(.accessory)
        app.run()
    }

    func applicationDidFinishLaunching(_ n: Notification) {
        mainMenu()
        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.autosaveName = "workers"
        if let b = item.button {
            b.image = HoverCard.pipedIcon(AppDelegate.mark())
            b.imagePosition = .imageLeading
            b.toolTip = nil
            b.setAccessibilityLabel(APP_NAME)
        }
        let menu = NSMenu()
        menu.delegate = self
        item.menu = menu
        setCount(0)
        HoverCard.attach(to: item) { [weak self] in self?.card() ?? HoverCard.Content(name: APP_NAME, what: "", state: "") }

        if store.filter == .all { Scanner.shared.setHorizon(days: 7) }
        Scanner.shared.onUpdate = { [weak self] ws in
            guard let self else { return }
            self.store.workers = ws
            self.store.loaded = true
            self.setCount(ws.filter { $0.status == .running }.count)
        }
        Scanner.shared.start()

        let t = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
            guard let self, let w = self.window, w.isVisible, w.occlusionState.contains(.visible) else { return }
            self.store.now = Date()
        }
        RunLoop.main.add(t, forMode: .common)
        clock = t

        if !CommandLine.arguments.contains("--no-window") { showWindow() }
        Updater.checkAtStart()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool { showWindow(); return true }


    func showWindow() {
        if window == nil {
            let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 600, height: 780),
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
            w.setFrameAutosaveName("workers.window")
            w.level = UserDefaults.standard.bool(forKey: "top") ? .floating : .normal
            window = w
        }
        store.now = Date()
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }

    func show(worker id: String) {
        if store.filter == .running, !store.running.contains(where: { $0.id == id }) { store.filter = .today }
        store.expanded.insert(id)
        showWindow()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { self.store.focus = id }
    }


    func setCount(_ n: Int) {
        guard let b = item.button else { return }
        let t = NSMutableAttributedString(string: " \(n)", attributes: [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .semibold),
            .foregroundColor: n > 0 ? NSColor.labelColor : NSColor.secondaryLabelColor])
        t.append(HoverCard.rightPipe())
        b.attributedTitle = t
        b.setAccessibilityValue("\(n) running")
    }

    func card() -> HoverCard.Content {
        let run = store.running
        let lines = run.prefix(4).map { w in Words.clip("\(w.modelName) \u{00B7} \(w.desc): \(w.doing)", 70) }
        return HoverCard.Content(
            name: APP_NAME, what: "Claude Code workers on this Mac and what each one does",
            state: run.isEmpty ? "NONE RUNNING" : "\(run.count) RUNNING \u{00B7} \(store.finishedToday) FINISHED TODAY",
            stateColor: run.isEmpty ? .secondaryLabelColor : NSColor(srgbRed: 1, green: 0xb5 / 255.0, blue: 0x6b / 255.0, alpha: 1),
            lines: lines.isEmpty ? ["No worker is running now"] : Array(lines))
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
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
        menu.addItem(.separator())
        menu.addItem(withTitle: "Quit \(APP_NAME)", action: #selector(quit), keyEquivalent: "q").target = self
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


    static func mark() -> NSImage {
        let img = NSImage(size: NSSize(width: 16, height: 16), flipped: false) { r in
            NSColor.black.setFill(); NSColor.black.setStroke()
            let c = NSPoint(x: r.midX, y: r.midY)
            NSBezierPath(ovalIn: NSRect(x: c.x - 3, y: c.y - 3, width: 6, height: 6)).fill()
            let ring = NSBezierPath(ovalIn: NSRect(x: c.x - 6.5, y: c.y - 6.5, width: 13, height: 13))
            ring.lineWidth = 1.6
            ring.stroke()
            return true
        }
        img.isTemplate = true
        img.accessibilityDescription = APP_NAME
        return img
    }

    static func dot(_ c: Color) -> NSImage {
        let ns = NSColor(c)
        let img = NSImage(size: NSSize(width: 10, height: 10), flipped: false) { r in
            ns.setFill(); NSBezierPath(ovalIn: r.insetBy(dx: 1.5, dy: 1.5)).fill(); return true
        }
        return img
    }
}
