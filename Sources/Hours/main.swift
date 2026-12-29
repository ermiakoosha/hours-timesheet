import AppKit
import SwiftUI
import HoursKit

// A regular windowed app: Dock icon, a normal resizable window, a real menu
// bar. The window and menus are built with AppKit because SwiftUI's scene
// system does not work in a bundle assembled by hand rather than by Xcode —
// see README. The interface inside the window is all SwiftUI.
//
// The menu bar item is kept as a shortcut: it shows the running clock and can
// start or stop it without bringing the window forward.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {

    private var window: NSWindow?
    private var statusItem: NSStatusItem?
    private var controller: StoreController?
    /// A copy opened on a scratch file must never sync it to the real account,
    /// not even if someone signs in from its window: that once put sample hours
    /// into real ones. It can only ever talk to a stand-in on this Mac.
    private let account = storeOverride() == nil ? CloudAccount()
        : CloudAccount(namespace: "scratch", url: scratchURL(ProcessInfo.processInfo.environment["HOURS_SYNC_URL"]), persists: false)
    private static func scratchURL(_ asked: String?) -> String {
        guard let asked, let host = URL(string: asked)?.host, ["localhost", "127.0.0.1"].contains(host) else {
            return "http://127.0.0.1:9"   // nothing listens here
        }
        return asked
    }
    private var titleTimer: Timer?
    private var shownIcon = ""

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)

        let controller = StoreController(fileURL: AppDelegate.storeOverride())
        self.controller = controller

        buildMenuBar()
        buildStatusItem()
        buildWindow(controller: controller)
        LetGo.start()
        account.attach(to: controller)

        let timer = Timer(timeInterval: 1.0, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refreshStatusTitle() }
        }
        RunLoop.main.add(timer, forMode: .common)
        titleTimer = timer
        refreshStatusTitle()

        NSApp.activate(ignoringOtherApps: true)
        log("launched: window=\(window != nil) statusItem=\(statusItem?.button != nil)")

        // `--demo-clock` runs a whole clock-in/clock-out cycle on its own, so
        // the grid's response to it can be checked without a human clicking.
        if CommandLine.arguments.contains("--demo-clock") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
                controller.clockIn(at: Date().addingTimeInterval(-90 * 60))
                self?.log("demo: clocked in 90 minutes ago")
                DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                    controller.clockOut()
                    self?.log("demo: clocked out; stored " + controller.describeDay(Date()))
                }
            }
        }

        // Types and clicks for real, so only ever on a scratch file.
        if CommandLine.arguments.contains("--boxes"), AppDelegate.storeOverride() != nil, let w = window {
            let page = ["period", "weekend"].first(where: CommandLine.arguments.contains) ?? "clock"
            if page == "weekend" { w.setContentSize(NSSize(width: 1180, height: 820)) }
            if page == "clock" { controller.clockIn(at: Date().addingTimeInterval(-40 * 60)) }
            Task { @MainActor in
                for line in await BoxTest.run(w, controller, page: page) { self.log(line) }
                NSApp.terminate(nil)
            }
        }

        if CommandLine.arguments.contains("--selftest") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
                guard let self else { return }
                let size = self.window?.frame.size ?? .zero
                self.log("selftest: visible=\(self.window?.isVisible ?? false) size=\(Int(size.width))x\(Int(size.height))")
                // `--click x,y` presses that point, counted from the top left,
                // and `--picture file` saves what the window then shows. The
                // top bar shares its strip with the title bar, so its buttons
                // are worth pressing for real.
                func value(_ flag: String) -> String? {
                    let a = CommandLine.arguments
                    return a.firstIndex(of: flag).flatMap { a.indices.contains($0 + 1) ? a[$0 + 1] : nil }
                }
                if CommandLine.arguments.contains("--speed") {
                    SpeedTest.run(self.window) { said in
                        self.log("speed: \(said)")
                        NSApp.terminate(nil)
                    }
                    return
                }
                if let w = self.window, let at = value("--click")?.split(separator: ",").compactMap({ Double($0) }), at.count == 2 {
                    let p = NSPoint(x: at[0], y: w.frame.height - at[1])
                    for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                        if let e = NSEvent.mouseEvent(with: type, location: p, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                                      windowNumber: w.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1) {
                            NSApp.postEvent(e, atStart: false)
                        }
                    }
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
                    self.log("selftest: drew \(SceneRenderer.frames) times")
                    if let file = value("--picture"), let w = self.window, let rep = Self.photo(of: w) {
                        try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: file))
                    }
                    NSApp.terminate(nil)
                }
            }
        }
    }

    /// Our own window exactly as it is on the screen, graphics card and all.
    /// Looked up by name because the SDK no longer lists it.
    private static func photo(of w: NSWindow) -> NSBitmapImageRep? {
        typealias Grab = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?
        guard let f = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGWindowListCreateImage") else { return nil }
        // One window, without its shadow, at full detail.
        return unsafeBitCast(f, to: Grab.self)(.null, 1 << 3, UInt32(w.windowNumber), 1 | 1 << 3).map { NSBitmapImageRep(cgImage: $0.takeRetainedValue()) }
    }

    /// A menu bar app would quit on last window close; this one should not, so
    /// the status item keeps working with the window shut.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func applicationWillTerminate(_ notification: Notification) {
        controller?.flush()
    }

    /// Clicking the Dock icon reopens the window.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showWindow()
        return true
    }

    // MARK: Window

    private func buildWindow(controller: StoreController) {
        let host = NSHostingController(rootView: MainWindowView(pane: CommandLine.arguments.contains("--boxes") && !CommandLine.arguments.contains("clock") ? .period : .clock)
            .environmentObject(controller)
            .environmentObject(account))
        let w = NSWindow(contentViewController: host)
        w.title = "Hours"
        w.styleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
        // The sky runs to the top edge, with the window's buttons on it.
        w.titlebarAppearsTransparent = true
        w.titleVisibility = .hidden
        w.appearance = NSAppearance(named: .darkAqua)
        w.backgroundColor = NSColor(red: 0.08, green: 0.10, blue: 0.34, alpha: 1)
        w.setContentSize(NSSize(width: 1180, height: 740))
        w.minSize = NSSize(width: 940, height: 600)
        w.isReleasedWhenClosed = false
        w.setFrameAutosaveName("HoursMainWindow")
        w.center()
        window = w
        showWindow()
    }

    @objc private func showWindow() {
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }

    // MARK: Status item

    private func buildStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.button?.image = NSImage(systemSymbolName: "clock", accessibilityDescription: "Hours")
        item.button?.imagePosition = .imageLeading
        item.button?.toolTip = "Hours"

        let menu = NSMenu()
        menu.delegate = self
        item.menu = menu
        statusItem = item
    }

    /// Rebuilt each time it opens so the clock item reads correctly.
    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        guard let controller else { return }

        if controller.isClockedIn {
            let label = controller.isPaused
                ? "Paused at \(Fmt.stopwatch(controller.runningSeconds))"
                : "Worked \(Fmt.stopwatch(controller.runningSeconds))"
            let running = NSMenuItem(title: label, action: nil, keyEquivalent: "")
            running.isEnabled = false
            menu.addItem(running)
            menu.addItem(NSMenuItem(title: controller.isPaused ? "Resume" : "Pause",
                                    action: #selector(togglePause), keyEquivalent: ""))
            menu.addItem(NSMenuItem(title: "Clock out", action: #selector(toggleClock), keyEquivalent: ""))
        } else {
            menu.addItem(NSMenuItem(title: "Clock in", action: #selector(toggleClock), keyEquivalent: ""))
        }
        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "Open Hours", action: #selector(showWindow), keyEquivalent: ""))
        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "Quit Hours", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))

        for item in menu.items where item.action != nil && item.action != #selector(NSApplication.terminate(_:)) {
            item.target = self
        }
    }

    @objc private func togglePause() {
        controller?.togglePause()
        refreshStatusTitle()
    }

    @objc private func toggleClock() {
        guard let controller else { return }
        if controller.isClockedIn { controller.clockOut() } else { controller.clockIn() }
        refreshStatusTitle()
    }

    private func refreshStatusTitle() {
        guard let controller, let button = statusItem?.button else { return }

        // What the text says is a setting; the icon always reports clock state.
        // Only touched when it differs: setting it redraws the menu bar.
        let title = controller.menuBarText().map { " " + $0 } ?? ""
        if button.title != title { button.title = title }
        let tip = controller.menuBarTooltip()
        if button.toolTip != tip { button.toolTip = tip }

        let icon = !controller.isClockedIn ? ("clock", "Hours")
            : controller.isPaused ? ("pause.circle", "Paused") : ("record.circle", "Clocked in")
        if icon.0 != shownIcon {
            shownIcon = icon.0
            button.image = NSImage(systemSymbolName: icon.0, accessibilityDescription: icon.1)
        }
    }

    // MARK: Menu bar

    /// Built by hand because there is no MainMenu.xib. The Edit menu matters:
    /// without it, copy and paste do not work in any text field.
    private func buildMenuBar() {
        let main = NSMenu()

        let appItem = NSMenuItem()
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "About Hours", action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
        appMenu.addItem(.separator())
        let hide = appMenu.addItem(withTitle: "Hide Hours", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        hide.target = NSApp
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Quit Hours", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appItem.submenu = appMenu
        main.addItem(appItem)

        let editItem = NSMenuItem()
        let editMenu = NSMenu(title: "Edit")
        editMenu.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        editMenu.addItem(withTitle: "Redo", action: Selector(("redo:")), keyEquivalent: "Z")
        editMenu.addItem(.separator())
        editMenu.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editItem.submenu = editMenu
        main.addItem(editItem)

        let windowItem = NSMenuItem()
        let windowMenu = NSMenu(title: "Window")
        windowMenu.addItem(withTitle: "Minimise", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        windowMenu.addItem(withTitle: "Close", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        windowMenu.addItem(.separator())
        let open = windowMenu.addItem(withTitle: "Hours", action: #selector(showWindow), keyEquivalent: "0")
        open.target = self
        windowItem.submenu = windowMenu
        main.addItem(windowItem)

        NSApp.mainMenu = main
        NSApp.windowsMenu = windowMenu
    }

    // MARK: Diagnostics

    /// `--store <path>` runs against a scratch data file instead of the real
    /// one, so a test cannot touch real hours.
    private static func storeOverride() -> URL? {
        let args = CommandLine.arguments
        guard let i = args.firstIndex(of: "--store"), args.count > i + 1 else { return nil }
        return URL(fileURLWithPath: args[i + 1])
    }

    /// Run the binary directly to see these:
    ///   /Applications/Hours.app/Contents/MacOS/Hours --selftest
    private func log(_ message: String) {
        FileHandle.standardError.write(Data("Hours: \(message)\n".utf8))
    }
}

MainActor.assumeIsolated {
    let app = NSApplication.shared
    let delegate = AppDelegate()
    app.delegate = delegate
    // NSApplication holds its delegate weakly, so it needs an owner that
    // outlives this scope.
    objc_setAssociatedObject(app, "hours.delegate", delegate, .OBJC_ASSOCIATION_RETAIN)
    app.run()
}
