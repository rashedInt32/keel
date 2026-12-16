import AppKit

// One window, one project folder, one nvim.
final class EditorController: NSObject, NSWindowDelegate {
    let folder: String
    let window: NSWindow
    private(set) var view: EditorView
    private let opts: Options
    private var scale: CGFloat
    private weak var app: AppDelegate?
    private var initialFiles: [String]
    private var kvo: NSKeyValueObservation?
    private var gone = false
    // Set while an app quit waits on this window. Its closing must not rewrite the
    // remembered desk, even if the quit itself timed out meanwhile.
    var leavingWithApp = false

    init(folder: String, files: [String], opts: Options, app: AppDelegate) {
        self.folder = folder
        self.opts = opts
        self.app = app
        initialFiles = files
        scale = opts.scale ?? NSScreen.main?.backingScaleFactor ?? 2
        let name = (folder as NSString).lastPathComponent
        let f = opts.frame ?? CGRect(x: 160, y: 160, width: 1400, height: 900)
        window = NSWindow(
            contentRect: f, styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered, defer: false)
        view = EditorView(frame: CGRect(origin: .zero, size: f.size), opts: opts, scale: scale, title: name)
        super.init()
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.title = name
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.tabbingIdentifier = "keel"
        window.contentView = view
        window.backgroundColor = NSColor(cgColor: view.raster.cg(view.model.defBg))
        if !opts.testMode {
            // Each folder remembers where its window was.
            let auto = "keel " + folder
            if !window.setFrameUsingName(auto) { window.center() }
            window.setFrameAutosaveName(auto)
        }
        wire()
        kvo = window.observe(\.contentLayoutRect) { [weak self] _, _ in self?.updateInsets() }
        updateInsets()
    }

    // The window resizes smoothly, by the point, the way Rex does. The grid keeps its top
    // left corner; whatever is left over beside a whole cell is padding.
    private func wire() {
        view.onDropFolders = { [weak self] folders in
            guard let self else { return }
            for f in folders { self.app?.openFolder(f, files: [], .tabOf(self)) }
        }
        // The close button's dot: unsaved changes somewhere in this window.
        view.onModified = { [weak self] m in self?.window.isDocumentEdited = m }
        view.nvim.onExit = { [weak self] status, signaled in self?.nvimExited(status, signaled) }
    }

    // The title text lines up with the window buttons. The grid starts below the title
    // bar, and below the tab bar when macOS shows one.
    private func updateInsets() {
        if opts.testMode { return }
        view.topInset = max(0, window.frame.height - window.contentLayoutRect.maxY)
        if let b = window.standardWindowButton(.closeButton) {
            view.titleCenter = window.frame.height - b.convert(b.bounds, to: nil).midY
        }
    }

    func start() {
        ShellEnv.shared.whenReady { [weak self] env in
            guard let self, !self.gone else { return }
            guard let path = self.opts.nvimPath ?? ShellEnv.findNvim(env) else {
                self.fail("Keel cannot find nvim", "It looked in your shell's PATH, /opt/homebrew/bin and /usr/local/bin.")
                return
            }
            var args = self.opts.nvimArgs
            if !self.initialFiles.isEmpty { args += ["--"] + self.initialFiles }
            self.initialFiles = []
            do {
                try self.view.start(nvimPath: path, args: args, cwd: self.folder, env: env)
            } catch {
                self.fail("Keel cannot start nvim", "\(path): \(error.localizedDescription)")
                return
            }
            self.app?.started(self)
        }
    }

    func focus() {
        if window.isMiniaturized { window.deminiaturize(nil) }
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(view)
    }

    private var askedAt = 0.0   // when the last close request went out
    private var unanswered = false  // true until nvim shows any sign of life after it

    // Asks nvim to quit. With unsaved buffers nvim shows its own prompt, and the window
    // stays. `stayed` runs if nvim carried on afterwards (the user cancelled the prompt).
    func requestClose(stayed: (() -> Void)? = nil) {
        guard view.nvim.isRunning else {
            // No nvim behind this window: it died, or never started. Nothing to ask.
            if let sheet = window.attachedSheet { window.endSheet(sheet) }
            close()
            return
        }
        let now = CFAbsoluteTimeGetCurrent()
        if unanswered && now - askedAt > 1.5 {
            // The last request got no answer at all, not even to a ping. nvim is stuck.
            offerForceClose()
            stayed?()
            return
        }
        askedAt = now
        unanswered = true
        view.nvim.notify("nvim_command", [.str("confirm qa")])
        // nvim answers this one even while it waits at a prompt. Silence means it is stuck.
        view.nvim.request("nvim_get_mode", []) { [weak self] _, _ in self?.unanswered = false }
        if let stayed { askStayed(stayed) }
    }

    // Whether nvim carried on after a close request. nvim answers this at its own save
    // prompt too, and on its way out while exit autocmds wait (an LSP shutdown).
    // v:exiting is set only on the way out. A mode starting with "r" is a prompt not yet
    // answered, so the question is asked again until the user answers it.
    private func askStayed(_ stayed: @escaping () -> Void) {
        let lua = "return { vim.v.exiting, vim.api.nvim_get_mode().mode }"
        view.nvim.request("nvim_exec_lua", [.str(lua), .array([])]) { [weak self] err, res in
            guard let self, !self.gone, case .null = err, case .array(let a) = res, a.count == 2,
                  case .null = a[0] else { return }
            if case .str(let mode) = a[1], mode.hasPrefix("r") {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in self?.askStayed(stayed) }
                return
            }
            stayed()
        }
    }

    private func offerForceClose() {
        if window.attachedSheet != nil { return }
        ask("nvim is not responding", "Force Close ends it. Unsaved changes in this window will be lost.",
            first: "Force Close", second: "Wait") { [weak self] force in
            guard let self, force else { return }
            self.view.nvim.forceKill()
            self.close()
        }
    }

    private func close() {
        if gone { return }
        gone = true
        view.teardown()
        view.nvim.kill()
        window.close()
        app?.remove(self)
    }

    private func nvimExited(_ status: Int32, _ signaled: Bool) {
        if opts.testMode {
            print("nvim-exit status=\(status) signaled=\(signaled)")
            app?.finish()
            return
        }
        if gone { return }
        if status == 0 && !signaled {
            close()
            return
        }
        var info = signaled ? "A signal ended it (number \(status))." : "It exited with code \(status)."
        info += " Unsaved changes in this window may be lost."
        let tail = String(view.nvim.stderrTail.trimmingCharacters(in: .whitespacesAndNewlines).suffix(600))
        if !tail.isEmpty { info += "\n\n" + tail }
        ask("nvim stopped unexpectedly", info, first: "Reopen", second: "Close Window") { [weak self] again in
            if again { self?.restart() } else { self?.close() }
        }
    }

    private func fail(_ title: String, _ info: String) {
        if opts.testMode {
            FileHandle.standardError.write("\(title): \(info)\n".data(using: .utf8)!)
            exit(1)
        }
        ask(title, info, first: nil, second: "Close Window") { [weak self] _ in self?.close() }
    }

    private func ask(_ title: String, _ info: String, first: String?, second: String, _ done: @escaping (Bool) -> Void) {
        let a = NSAlert()
        a.alertStyle = .warning
        a.messageText = title
        a.informativeText = info
        if let first { a.addButton(withTitle: first) }
        a.addButton(withTitle: second)
        a.beginSheetModal(for: window) { r in done(first != nil && r == .alertFirstButtonReturn) }
    }

    // A fresh nvim in the same window.
    private func restart() {
        view.teardown()
        window.isDocumentEdited = false
        let v = EditorView(frame: view.frame, opts: opts, scale: scale, title: view.title)
        view = v
        window.contentView = v
        wire()
        updateInsets()
        window.makeFirstResponder(v)
        start()
    }

    // MARK: NSWindowDelegate

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        requestClose()
        return false
    }

    func windowWillClose(_ n: Notification) {
        if gone { return }
        gone = true
        view.teardown()
        view.nvim.kill()
        app?.remove(self)
    }

    func windowDidChangeOcclusionState(_ n: Notification) { updateInsets() }

    // Dragged to a display with another pixel density: draw everything again for it.
    func windowDidChangeBackingProperties(_ n: Notification) {
        guard opts.scale == nil else { return }
        scale = window.backingScaleFactor
        view.setScale(scale)
    }
    func windowDidResize(_ n: Notification) { updateInsets() }

    func windowDidBecomeKey(_ n: Notification) {
        updateInsets()
        window.makeFirstResponder(view)
        view.refreshTunables()
        app?.active(self)
    }
}

// Where a newly opened folder goes.
enum Placement {
    case tab                       // a tab of the window in front
    case window                    // a window of its own
    case tabOf(EditorController)   // a tab of that window
}

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    let opts: Options
    private(set) var controllers: [EditorController] = []
    private var timers: [Timer] = []
    private var done = false
    // KEEL_DEBUG=DIR at launch: SIGUSR1 writes every window's state and picture into DIR,
    // SIGUSR2 asks the app to quit the way Cmd+Q does, and windows open without taking
    // focus. For checking a real launch by script.
    private let debugDir: String? = {
        guard let d = ProcessInfo.processInfo.environment["KEEL_DEBUG"], d.hasPrefix("/") else { return nil }
        return d
    }()
    private var debugSignal: DispatchSourceSignal?
    private var quitSignal: DispatchSourceSignal?
    private let launchedAt = CFAbsoluteTimeGetCurrent()

    init(opts: Options) { self.opts = opts }

    func applicationWillFinishLaunching(_ n: Notification) {
        if opts.testMode { return }
        NSApp.mainMenu = buildMenu()
        if let dir = debugDir {
            signal(SIGUSR1, SIG_IGN)
            let s = DispatchSource.makeSignalSource(signal: SIGUSR1, queue: .main)
            s.setEventHandler { [weak self] in self?.debugDump(dir) }
            s.resume()
            debugSignal = s
            signal(SIGUSR2, SIG_IGN)
            let q = DispatchSource.makeSignalSource(signal: SIGUSR2, queue: .main)
            // Not straight from this block: terminate waits for the quit answer in a nested
            // run loop, and nothing else on the main queue could run until the block returned.
            // Cmd+Q arrives as an event, outside the queue, and this mirrors that.
            q.setEventHandler { RunLoop.main.perform(inModes: [.common]) { NSApp.terminate(nil) } }
            q.resume()
            quitSignal = q
        }
    }

    private func debugDump(_ dir: String) {
        try? FileManager.default.createDirectory(
            atPath: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        var wins: [[String: Any]] = []
        for (i, c) in controllers.enumerated() {
            c.view.dump(to: "\(dir)/win-\(i).json")
            // Pictures cost real CPU. Only when asked: touch DIR/want-png.
            if FileManager.default.fileExists(atPath: dir + "/want-png") { c.view.snapshot(to: "\(dir)/win-\(i).png") }
            wins.append([
                "folder": c.folder, "key": c.window.isKeyWindow, "visible": c.window.isVisible,
                "tabs": c.window.tabbedWindows?.count ?? 1, "frame": NSStringFromRect(c.window.frame),
                "topInset": Double(c.view.topInset), "titleCenter": Double(c.view.titleCenter), "nvim": Int(c.view.nvim.pid),
                "scale": Double(c.view.scale),
            ])
        }
        let top: [String: Any] = [
            "windows": wins, "env_probe_ms": ShellEnv.shared.probeMs, "env_probe_ok": ShellEnv.shared.probeOK,
            "uptime_s": CFAbsoluteTimeGetCurrent() - launchedAt,
        ]
        if let data = try? JSONSerialization.data(withJSONObject: top, options: [.sortedKeys, .prettyPrinted]) {
            try? data.write(to: URL(fileURLWithPath: dir + "/app.json"))
        }
    }

    private func activate() {
        if debugDir == nil { NSApp.activate(ignoringOtherApps: true) }
    }

    func applicationDidFinishLaunching(_ n: Notification) {
        if opts.testMode { runTest() }
    }

    // MARK: opening

    // `keel .`, `keel file`, a Finder drop, or any other app's open request.
    func application(_ application: NSApplication, open urls: [URL]) {
        if opts.testMode { return }
        var folders: [String] = []
        var files: [String] = []
        for u in urls.prefix(32) {
            switch validateOpenURL(u) {
            case .folder(let p): if !folders.contains(p) { folders.append(p) }
            case .file(let p): if !files.contains(p) { files.append(p) }
            case nil: break
            }
        }
        if folders.count == 1 {
            // The `keel` command sends the current folder with the file: the file opens there.
            openFolder(folders[0], files: files, .tab)
            return
        }
        if folders.isEmpty && files.isEmpty && controllers.isEmpty {
            NSApp.terminate(nil)
            return
        }
        for f in folders { openFolder(f, files: [], .tab) }
        for file in files {
            // Otherwise a file joins the window whose folder holds it, deepest first.
            let home = controllers.filter { file.hasPrefix($0.folder + "/") }.max { $0.folder.count < $1.folder.count }
            if let home {
                openFolder(home.folder, files: [file], .tab)
            } else {
                openFolder((file as NSString).deletingLastPathComponent, files: [file], .tab)
            }
        }
    }

    // Launched with nothing to open (Dock, Spotlight, a hotkey): the desk comes back as it
    // was at the last quit, every folder in its window and tab, and the one that had focus
    // in front. With none remembered, the last folder; with no last folder, the picker.
    // Windows only: what each nvim shows is the config's business.
    func applicationOpenUntitledFile(_ sender: NSApplication) -> Bool {
        if opts.testMode { return true }
        // A Dock click with every window minimised lands here too. Just bring one back.
        let last = Memory.storedRecents().first
        if let c = controllers.first(where: { $0.folder == last }) ?? controllers.last {
            c.focus()
            return true
        }
        let groups = Memory.openGroups()
        let recent = Memory.recents()
        if !groups.isEmpty {
            restoring = true
            for g in groups {
                var host: EditorController?
                for f in g { host = openFolder(f, files: [], host.map { .tabOf($0) } ?? .window) }
            }
            restoring = false
            if let first = recent.first, let c = controllers.first(where: { $0.folder == first }) { c.focus() }
            saveOpen()
        } else if let last = recent.first {
            openFolder(last, files: [], .tab)
        } else {
            pickFolder(.window)
        }
        return true
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool { true }

    @discardableResult
    func openFolder(_ folder: String, files: [String], _ place: Placement) -> EditorController {
        if let c = controllers.first(where: { $0.folder == folder }) {
            c.focus()
            for f in files { c.view.edit(f) }
            activate()
            return c
        }
        var host: EditorController?
        switch place {
        case .tab: host = NSApp.keyWindow.flatMap { w in controllers.first { $0.window === w } } ?? controllers.last
        case .window: host = nil
        case .tabOf(let h): host = controllers.contains { $0 === h } ? h : nil
        }
        let c = EditorController(folder: folder, files: files, opts: opts, app: self)
        if debugDir != nil { c.view.model.counts = [:] }
        controllers.append(c)
        if let host { host.window.addTabbedWindow(c.window, ordered: .above) }
        c.focus()
        activate()
        c.start()
        saveOpen()
        return c
    }

    private func pickFolder(_ place: Placement) {
        let p = NSOpenPanel()
        p.canChooseDirectories = true
        p.canChooseFiles = false
        p.allowsMultipleSelection = false
        p.prompt = "Open"
        p.message = "Choose a project folder"
        guard p.runModal() == .OK, let url = p.url, case .folder(let path)? = validateOpenURL(url) else {
            // Nothing chosen and nothing open: there is nothing to keep running for.
            if controllers.isEmpty { NSApp.terminate(nil) }
            return
        }
        openFolder(path, files: [], place)
    }

    @objc func openFolderPanel(_ sender: Any?) { pickFolder(.window) }
    @objc func newTab(_ sender: Any?) { pickFolder(.tab) }
    // The "+" in the tab bar.
    @objc func newWindowForTab(_ sender: Any?) { pickFolder(.tab) }

    // MARK: remembered folders

    private var restoring = false

    // The open folders, as windows of tabs in their on-screen order. Kept current as
    // windows come and go, and taken once more when a quit starts, so a cancelled or
    // half-finished quit never shrinks it.
    private func saveOpen() {
        guard !opts.testMode, !quitting, !restoring else { return }
        var seen = Set<ObjectIdentifier>()
        var groups: [[String]] = []
        for c in controllers where !seen.contains(ObjectIdentifier(c.window)) {
            var g: [String] = []
            for w in c.window.tabbedWindows ?? [c.window] {
                seen.insert(ObjectIdentifier(w))
                if let o = controllers.first(where: { $0.window === w }) { g.append(o.folder) }
            }
            if !g.isEmpty { groups.append(g) }
        }
        Memory.setOpenGroups(groups)
    }

    // Recent folders for File > Open Recent and the Dock menu: the folder name, with
    // where it lives when two share a name. Built without touching the disk, so a folder
    // on a share that has gone away cannot hang the menu; a click checks it.
    private func recentItems() -> [NSMenuItem] {
        let paths = Memory.storedRecents()
        let folderIcon = NSImage(named: NSImage.folderName)
        folderIcon?.size = NSSize(width: 16, height: 16)
        let names = paths.map { ($0 as NSString).lastPathComponent }
        return paths.enumerated().map { i, p in
            var title = names[i]
            if names.filter({ $0 == title }).count > 1 {
                title += " — " + ((p as NSString).deletingLastPathComponent as NSString).abbreviatingWithTildeInPath
            }
            let item = NSMenuItem(title: title, action: #selector(openRecent(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = p
            item.toolTip = (p as NSString).abbreviatingWithTildeInPath
            item.image = folderIcon
            return item
        }
    }

    @objc func openRecent(_ sender: NSMenuItem) {
        // Checked again: the folder may have moved since the menu was built.
        guard let p = Memory.folder(sender.representedObject) else {
            NSSound.beep()
            return
        }
        openFolder(p, files: [], .tab)
    }

    @objc func clearRecent(_ sender: Any?) { Memory.clearRecents() }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let items = recentItems()
        for i in items { menu.addItem(i) }
        if !items.isEmpty { menu.addItem(.separator()) }
        let clear = menu.addItem(withTitle: "Clear Menu", action: items.isEmpty ? nil : #selector(clearRecent(_:)), keyEquivalent: "")
        clear.target = self
    }

    func applicationDockMenu(_ sender: NSApplication) -> NSMenu? {
        let m = NSMenu()
        for i in recentItems() { m.addItem(i) }
        if !m.items.isEmpty { m.addItem(.separator()) }
        m.addItem(withTitle: "Open Folder…", action: #selector(openFolderPanel(_:)), keyEquivalent: "").target = self
        return m
    }

    func started(_ c: EditorController) {
        if opts.testMode {
            let v = c.view
            print("info font=\"\(v.raster.fontFamily)\" cell=\(v.raster.cellW)x\(v.raster.cellH) grid=\(v.cols)x\(v.rows) pid=\(ProcessInfo.processInfo.processIdentifier) nvim=\(v.nvim.pid)")
            fflush(stdout)
        }
    }

    func active(_ c: EditorController) {
        if opts.testMode || restoring { return }
        Memory.noteRecent(c.folder)
        // Tabs may have been dragged between windows since the last save.
        saveOpen()
    }

    func remove(_ c: EditorController) {
        controllers.removeAll { $0 === c }
        if !c.leavingWithApp { saveOpen() }
        if quitting && !asking && controllers.isEmpty {
            quitting = false
            NSApp.reply(toApplicationShouldTerminate: true)
        }
    }

    private func cancelQuit() {
        if quitting && !asking {
            quitting = false
            NSApp.reply(toApplicationShouldTerminate: false)
        }
    }

    // MARK: quitting

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { !opts.testMode }

    private var quitting = false
    private var asking = false
    private var quitRound = 0

    // Cmd+Q, logout and restart ask every nvim to quit. macOS waits for the answer:
    // yes once every window has closed, no as soon as one nvim carries on (unsaved work
    // and the user cancelled) or after three seconds with a prompt still open.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if opts.testMode || controllers.isEmpty { return .terminateNow }
        if quitting { return .terminateLater }
        saveOpen()
        quitting = true
        asking = true
        for c in Array(controllers) {
            c.leavingWithApp = true
            c.requestClose(stayed: { [weak self, weak c] in
                c?.leavingWithApp = false
                self?.cancelQuit()
            })
        }
        asking = false
        if controllers.isEmpty {
            quitting = false
            return .terminateNow
        }
        quitRound += 1
        let round = quitRound
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
            // Only the attempt that set this timer may be cancelled by it.
            if self?.quitRound == round { self?.cancelQuit() }
        }
        return .terminateLater
    }

    // MARK: menu

    private func buildMenu() -> NSMenu {
        let main = NSMenu()
        func menu(_ title: String) -> NSMenu {
            let item = NSMenuItem()
            let m = NSMenu(title: title)
            item.submenu = m
            main.addItem(item)
            return m
        }
        @discardableResult
        func add(_ m: NSMenu, _ title: String, _ sel: Selector?, _ key: String = "", _ mods: NSEvent.ModifierFlags = .command) -> NSMenuItem {
            let i = m.addItem(withTitle: title, action: sel, keyEquivalent: key)
            i.keyEquivalentModifierMask = mods
            return i
        }

        let appM = menu("Keel")
        add(appM, "About Keel", #selector(NSApplication.orderFrontStandardAboutPanel(_:)))
        appM.addItem(.separator())
        add(appM, "Hide Keel", #selector(NSApplication.hide(_:)), "h")
        add(appM, "Hide Others", #selector(NSApplication.hideOtherApplications(_:)), "h", [.command, .option])
        add(appM, "Show All", #selector(NSApplication.unhideAllApplications(_:)))
        appM.addItem(.separator())
        add(appM, "Quit Keel", #selector(NSApplication.terminate(_:)), "q")

        let file = menu("File")
        add(file, "Open Folder…", #selector(openFolderPanel(_:)), "o").target = self
        let recent = NSMenu(title: "Open Recent")
        recent.delegate = self
        file.addItem(withTitle: "Open Recent", action: nil, keyEquivalent: "").submenu = recent
        add(file, "New Tab…", #selector(newTab(_:)), "t").target = self
        file.addItem(.separator())
        add(file, "Save", #selector(EditorView.saveBuffer(_:)), "s")
        add(file, "Close", #selector(NSWindow.performClose(_:)), "w")

        let edit = menu("Edit")
        add(edit, "Copy", #selector(EditorView.copy(_:)), "c")
        add(edit, "Paste", #selector(EditorView.paste(_:)), "v")
        edit.addItem(.separator())
        add(edit, "Emoji & Symbols", #selector(NSApplication.orderFrontCharacterPalette(_:)), " ", [.command, .control])

        let view = menu("View")
        add(view, "Bigger", #selector(EditorView.biggerFont(_:)), "+")
        add(view, "Smaller", #selector(EditorView.smallerFont(_:)), "-")
        add(view, "Actual Size", #selector(EditorView.actualFont(_:)), "0")
        view.addItem(.separator())
        add(view, "Enter Full Screen", #selector(NSWindow.toggleFullScreen(_:)), "f", [.command, .control])

        let win = menu("Window")
        add(win, "Minimize", #selector(NSWindow.performMiniaturize(_:)), "m")
        add(win, "Zoom", #selector(NSWindow.performZoom(_:)))
        NSApp.windowsMenu = win
        return main
    }

    // MARK: test mode

    private func after(_ s: Double, _ f: @escaping () -> Void) {
        DispatchQueue.main.asyncAfter(deadline: .now() + s, execute: f)
    }

    private func runTest() {
        let folder = opts.cwd ?? FileManager.default.currentDirectoryPath
        let c = EditorController(folder: folder, files: [], opts: opts, app: self)
        if !opts.dumps.isEmpty { c.view.model.counts = [:] }
        controllers.append(c)
        if !opts.hidden {
            if opts.noActivate {
                c.window.orderFrontRegardless()
            } else {
                c.window.makeKeyAndOrderFront(nil)
                NSApp.activate(ignoringOtherApps: true)
            }
            c.window.makeFirstResponder(c.view)
        }
        c.start()
        for (t, path) in opts.snaps { after(t) { c.view.snapshot(to: path) } }
        for (t, path) in opts.dumps { after(t) { c.view.dump(to: path) } }
        for (t, path) in opts.opens { after(t) { c.view.edit(path) } }
        for (t, text) in opts.types {
            after(t) {
                // Synthetic key presses, sent the way the window would send them.
                for ch in text {
                    let s = String(ch)
                    if let e = NSEvent.keyEvent(
                        with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: c.window.windowNumber,
                        context: nil, characters: s, charactersIgnoringModifiers: s, isARepeat: false, keyCode: 0) {
                        c.view.keyDown(with: e)
                    }
                }
            }
        }
        for (t, name) in opts.actions {
            after(t) {
                switch name {
                case "copy": c.view.copy(nil)
                case "paste": c.view.paste(nil)
                case "save": c.view.saveBuffer(nil)
                case "scale1": c.view.setScale(1)  // as if dragged to a non-Retina display
                case "close":  // as a quit asks each window: prints "stayed" once nvim carries on
                    c.requestClose(stayed: { print("stayed"); fflush(stdout) })
                case "grow":  // 41 pt taller: rows and a part of one, as a drag leaves it
                    if let v = c.window.contentView { c.window.setContentSize(NSSize(width: v.frame.width, height: v.frame.height + 41)) }
                default: FileHandle.standardError.write("unknown action \(name)\n".data(using: .utf8)!)
                }
            }
        }
        for k in opts.keys { after(k.at) { [weak self] in self?.run(c, k.keys, rate: k.rate, count: k.count) } }
        if let q = opts.quitAt {
            after(q) { [weak self] in
                c.view.nvim.notify("nvim_command", [.str("qa!")])
                self?.after(1.5) { self?.finish() }
            }
        }
    }

    // KEYS is nvim key notation, or @wheeldown / @wheelup for a mouse wheel step.
    private func send(_ c: EditorController, _ keys: String) {
        if keys == "@wheeldown" { c.view.wheel("down") }
        else if keys == "@wheelup" { c.view.wheel("up") }
        else { c.view.nvim.input(keys) }
    }

    private func run(_ c: EditorController, _ keys: String, rate: Double, count: Int) {
        if count <= 1 || rate <= 0 {
            send(c, keys)
            return
        }
        var left = count
        let t = Timer(timeInterval: 1.0 / rate, repeats: true) { [weak self] tm in
            self?.send(c, keys)
            left -= 1
            if left <= 0 { tm.invalidate() }
        }
        RunLoop.main.add(t, forMode: .common)
        timers.append(t)
    }

    func finish() {
        if done { return }
        done = true
        for c in controllers {
            c.view.writeStats()
            c.view.nvim.kill()
        }
        exit(0)
    }
}
