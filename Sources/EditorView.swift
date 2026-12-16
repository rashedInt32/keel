import AppKit
import CryptoKit
import QuartzCore

// Test and measurement switches. The app itself runs with the defaults.
struct Options {
    var testMode = false
    var snaps: [(Double, String)] = []
    var dumps: [(Double, String)] = []
    var opens: [(Double, String)] = []
    var types: [(Double, String)] = []
    var actions: [(Double, String)] = []
    var keys: [(at: Double, rate: Double, count: Int, keys: String)] = []
    var stats: String? = nil
    var quitAt: Double? = nil
    var noActivate = false
    var hidden = false
    var frame: CGRect? = nil
    var scale: CGFloat? = nil
    var scrollMs: Double? = nil
    var smooth: Bool? = nil
    var nvimArgs: [String] = []
    var cwd: String? = nil
    var nvimPath: String? = nil
}

// No implicit animations anywhere. Every move is ours.
let noActions: [String: CAAction] = [
    "position": NSNull(), "bounds": NSNull(), "contents": NSNull(), "hidden": NSNull(), "sublayers": NSNull(),
    "backgroundColor": NSNull(), "zPosition": NSNull(), "opacity": NSNull(), "frame": NSNull(),
    "anchorPoint": NSNull(), "shadowPath": NSNull(), "shadowOpacity": NSNull(), "string": NSNull(),
    "foregroundColor": NSNull(),
]

func mkLayer() -> CALayer {
    let l = CALayer()
    l.actions = noActions
    l.anchorPoint = .zero
    return l
}

extension MP {
    var num: Double? {
        switch self {
        case .int(let v): return Double(v)
        case .double(let d): return d
        default: return nil
        }
    }
}

final class RowLayer {
    let layer = mkLayer()
    var hash = 0
    var valid = false
    init() { layer.isOpaque = true }
}

// One nvim grid on screen. Rows inside the viewport live in `content`, keyed by a
// virtual line index, so a scroll only shifts `content` and adds the new rows.
final class GridView {
    let grid: Grid
    let wrapper = mkLayer()  // position on screen, shadow for floats
    let root = mkLayer()     // clips the grid
    let host = mkLayer()     // clips the scrolling rows
    let content = mkLayer()  // slides
    var rows: [Int: RowLayer] = [:]
    var fixed: [Int: RowLayer] = [:]
    var base = 0
    var p: CGFloat = 0    // points still to travel
    var vel: CGFloat = 0
    var lCols = -1, lRows = -1, lTop = -1, lBottom = -1
    var top = 0
    var inner = 0

    init(grid: Grid) {
        self.grid = grid
        root.masksToBounds = true
        host.masksToBounds = true
        wrapper.addSublayer(root)
        root.addSublayer(host)
        host.addSublayer(content)
    }

    var moving: Bool { p != 0 || vel != 0 }

    func dropRows() {
        for r in rows.values { r.layer.removeFromSuperlayer() }
        for r in fixed.values { r.layer.removeFromSuperlayer() }
        rows = [:]
        fixed = [:]
        base = 0
        p = 0
        vel = 0
    }
}

final class EditorView: NSView {
    let model = Model()
    let nvim = Nvim()
    let opts: Options
    let scale: CGFloat
    var raster: Rasterizer
    var views: [Int: GridView] = [:]
    let cursor = mkLayer()
    let titleLayer = CATextLayer()
    let markedLayer = CATextLayer()
    var cols = 0
    var rows = 0
    let padX: CGFloat = 12
    let padBottom: CGFloat = 10

    // `titleCenter`: how far below the top edge the window buttons are centred.
    // `topInset`: everything the window puts above the content (title bar, plus the tab
    // bar when it shows). The window controller keeps both current.
    var titleCenter: CGFloat = 14 { didSet { if titleCenter != oldValue { layoutTitle() } } }
    var topInset: CGFloat = 28 { didSet { if topInset != oldValue { relayout() } } }
    var padTop: CGFloat { topInset + 6 }
    var title = "" { didSet { layoutTitle() } }

    // All of these come from nvim. See applyOptions and refreshTunables.
    private(set) var font = defaultFont
    private(set) var linespace: CGFloat = 0
    private(set) var ligatures = true
    private(set) var scrollMs: Double = 200
    private(set) var smooth = true
    private var lastGuifont: String? = nil
    private var startGuifont: String? = nil
    private(set) var ready = false
    private var pendingFiles: [String] = []

    // Told when the cell size changes, so the window can snap its resizing to cells.
    var onCellSize: (() -> Void)?

    var marked = ""
    var curEvent: NSEvent?
    private(set) var cursorRect = CGRect.zero

    private var link: CADisplayLink?
    private var timer: Timer?
    private var lastTick = 0.0
    private var ticking = false
    private var wheelAccum: CGFloat = 0
    private var lastBg = -1
    private var lastDrag: (Int, Int, Int)? = nil
    private var lastCursorKey = ""
    private let t0 = CACurrentMediaTime()
    private var frames: [(Double, Double)] = []
    private var flushes: [(Double, Double, Int)] = []

    init(frame: NSRect, opts: Options, scale: CGFloat, title: String) {
        self.opts = opts
        self.scale = scale
        self.title = title
        if let v = opts.scrollMs { scrollMs = v }
        if let v = opts.smooth { smooth = v }
        font = pickFont("")
        raster = Rasterizer(model: model, spec: font, linespace: 0, ligatures: true, scale: scale)
        super.init(frame: frame)
        let l = CALayer()
        l.actions = noActions
        layer = l
        wantsLayer = true
        l.backgroundColor = raster.cg(model.defBg)
        cursor.zPosition = 50

        for t in [titleLayer, markedLayer] {
            t.actions = noActions
            t.contentsScale = scale
            t.anchorPoint = .zero
        }
        titleLayer.font = NSFont.systemFont(ofSize: 13, weight: .medium)
        titleLayer.fontSize = 13
        titleLayer.alignmentMode = .center
        titleLayer.truncationMode = .end
        titleLayer.zPosition = 900
        l.addSublayer(titleLayer)
        markedLayer.zPosition = 1000
        markedLayer.isHidden = true
        l.addSublayer(markedLayer)
        layoutTitle()

        model.onFlush = { [weak self] in self?.flush() }
        nvim.onRedraw = { [weak self] ev in self?.model.handleRedraw(ev) }
        nvim.onNotify = { [weak self] name, _ in if name == "keel_ready" { self?.becameReady() } }
    }

    required init?(coder: NSCoder) { fatalError() }

    override var acceptsFirstResponder: Bool { true }

    func gridSize() -> (Int, Int) {
        let c = Int((bounds.width - 2 * padX) / raster.cellW)
        let r = Int((bounds.height - padTop - padBottom) / raster.cellH)
        return (min(1000, max(20, c)), min(500, max(5, r)))
    }

    func start(nvimPath: String, args: [String], cwd: String?, env: [String: String]) throws {
        let (c, r) = gridSize()
        cols = c
        rows = r
        try nvim.start(path: nvimPath, args: args, cwd: cwd, env: env)
        // nvim holds its startup until a UI attaches, so the user's config can test `vim.g.keel`.
        nvim.request("nvim_set_var", [.str("keel"), .bool(true)])
        nvim.request("nvim_get_chan_info", [.int(0)]) { [weak self] _, info in
            guard let self else { return }
            if let chan = info.dict["id"]?.int, chan > 0 {
                self.nvim.request("nvim_command", [.str("autocmd VimEnter * ++once call rpcnotify(\(chan), 'keel_ready')")])
            }
            // One wheel step is one line here. The spring does the smoothing.
            self.nvim.request("nvim_command", [.str("autocmd VimEnter * ++once set mousescroll=ver:1,hor:6")])
            let o: [(MP, MP)] = [(.str("rgb"), .bool(true)), (.str("ext_linegrid"), .bool(true)), (.str("ext_multigrid"), .bool(true))]
            self.nvim.request("nvim_ui_attach", [.int(Int64(self.cols)), .int(Int64(self.rows)), .map(o)]) { err, _ in
                if case .null = err { return }
                FileHandle.standardError.write("nvim_ui_attach failed: \(err)\n".data(using: .utf8)!)
            }
        }
    }

    // Stops everything that could keep this view alive or ticking after its window closes.
    func teardown() {
        stopTicker()
        link?.invalidate()
        link = nil
        model.onFlush = nil
        nvim.onRedraw = nil
        nvim.onNotify = nil
        nvim.onExit = nil
    }

    // MARK: settings from nvim

    private func becameReady() {
        ready = true
        // Whatever the config left in guifont is what "reset font size" goes back to.
        startGuifont = model.options["guifont"]?.str ?? ""
        refreshTunables()
        for f in pendingFiles { edit(f) }
        pendingFiles = []
    }

    // vim.g.keel_scroll_ms, vim.g.keel_smooth, vim.g.keel_ligatures. Read at startup and
    // again whenever the window gets focus, so a config edit applies without a restart.
    func refreshTunables() {
        guard ready, nvim.isRunning else { return }
        let lua = "return { scroll_ms = vim.g.keel_scroll_ms, smooth = vim.g.keel_smooth, ligatures = vim.g.keel_ligatures }"
        nvim.request("nvim_exec_lua", [.str(lua), .array([])]) { [weak self] err, res in
            guard let self, case .null = err else { return }
            let d = res.dict
            self.scrollMs = self.opts.scrollMs ?? min(1000, max(20, d["scroll_ms"]?.num ?? 200))
            self.smooth = self.opts.smooth ?? (d["smooth"]?.bool ?? true)
            let lig = d["ligatures"]?.bool ?? true
            if lig != self.ligatures {
                self.ligatures = lig
                self.rebuildRaster()
                self.flush()
            }
        }
    }

    private func applyOptions() {
        let gf = model.options["guifont"]?.str ?? ""
        let ls = CGFloat(min(40, max(-4, model.options["linespace"]?.int ?? 0)))
        if gf == lastGuifont && ls == linespace { return }
        lastGuifont = gf
        let f = pickFont(gf)
        if f == font && ls == linespace { return }
        font = f
        linespace = ls
        rebuildRaster()
    }

    private func rebuildRaster() {
        raster = Rasterizer(model: model, spec: font, linespace: linespace, ligatures: ligatures, scale: scale)
        lastCursorKey = ""
        for gv in views.values {
            gv.dropRows()
            gv.lCols = -1
        }
        model.touchAll()
        resizeGrid()
        onCellSize?()
    }

    func changeFontSize(_ delta: CGFloat) {
        var f = font
        f.size = min(maxFontSize, max(minFontSize, f.size + delta))
        setGuifont(f.guifont)
    }

    func resetFontSize() { setGuifont(startGuifont ?? "") }

    // The size shortcuts go through nvim's own option, so nvim stays the one source.
    private func setGuifont(_ s: String) {
        nvim.notify("nvim_set_option_value", [.str("guifont"), .str(s), .map([])])
    }

    // Opens a file in this window. The path travels as one structured argument,
    // so no character in a file name can act as a command.
    func edit(_ path: String) {
        if !ready {
            pendingFiles.append(path)
            return
        }
        let cmd: MP = .map([
            (.str("cmd"), .str("edit")), (.str("args"), .array([.str(path)])),
            (.str("magic"), .map([(.str("file"), .bool(false)), (.str("bar"), .bool(false))])),
        ])
        nvim.request("nvim_cmd", [cmd, .map([])])
    }

    // MARK: layout

    private func layoutTitle() {
        let h: CGFloat = 18
        titleLayer.string = title
        titleLayer.frame = CGRect(x: 90, y: bounds.height - titleCenter - h / 2, width: max(0, bounds.width - 180), height: h)
        // Full screen has no title bar to sit in.
        titleLayer.isHidden = topInset < 20
        // Dimmed: halfway between the text colour and the background.
        func mix(_ s: Int) -> CGFloat {
            (CGFloat((model.defFg >> s) & 0xff) * 0.5 + CGFloat((model.defBg >> s) & 0xff) * 0.5) / 255
        }
        titleLayer.foregroundColor = CGColor(srgbRed: mix(16), green: mix(8), blue: mix(0), alpha: 1)
    }

    private func resizeGrid() {
        let (c, r) = gridSize()
        if (c != cols || r != rows) && nvim.isRunning {
            cols = c
            rows = r
            nvim.notify("nvim_ui_try_resize", [.int(Int64(c)), .int(Int64(r))])
        }
    }

    private func relayout() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for gv in views.values { place(gv) }
        layoutTitle()
        updateCursor()
        CATransaction.commit()
        resizeGrid()
    }

    private func place(_ gv: GridView) {
        let g = gv.grid
        let W = CGFloat(g.cols) * raster.cellW, H = CGFloat(g.rows) * raster.cellH
        let x = padX + CGFloat(g.posCol) * raster.cellW
        let yTop = bounds.height - padTop - CGFloat(g.posRow) * raster.cellH
        gv.wrapper.frame = CGRect(x: x, y: yTop - H, width: W, height: H)
        gv.root.frame = CGRect(x: 0, y: 0, width: W, height: H)
        gv.wrapper.zPosition = CGFloat(g.z)
        gv.wrapper.isHidden = g.hidden
        gv.root.backgroundColor = raster.cg(model.defBg)
        if g.kind == .float {
            gv.wrapper.shadowColor = CGColor(gray: 0, alpha: 1)
            gv.wrapper.shadowOpacity = 0.45
            gv.wrapper.shadowRadius = 16
            gv.wrapper.shadowOffset = CGSize(width: 0, height: -6)
            gv.wrapper.shadowPath = CGPath(rect: CGRect(x: 0, y: 0, width: W, height: H), transform: nil)
        } else {
            gv.wrapper.shadowOpacity = 0
        }
    }

    private func applyOffset(_ gv: GridView) {
        let W = CGFloat(gv.grid.cols) * raster.cellW
        let off = (gv.p * raster.scale).rounded() / raster.scale
        gv.content.bounds = CGRect(
            x: 0, y: -CGFloat(gv.base + gv.inner) * raster.cellH + off, width: W, height: CGFloat(gv.inner) * raster.cellH)
        gv.content.position = .zero
    }

    // Rows that slid out stay alive while the spring moves, so they can be seen leaving.
    private func gc(_ gv: GridView) {
        let lo = gv.moving ? gv.base - gv.inner : gv.base
        let hi = gv.moving ? gv.base + 2 * gv.inner : gv.base + gv.inner
        for v in Array(gv.rows.keys) where v < lo || v >= hi {
            gv.rows[v]?.layer.removeFromSuperlayer()
            gv.rows[v] = nil
        }
    }

    private func sync(_ gv: GridView) {
        let g = gv.grid
        let r = raster
        place(gv)
        let top = min(g.mTop, g.rows)
        let bottom = min(g.mBottom, g.rows - top)
        let inner = g.rows - top - bottom
        var full = g.fullCheck
        var d = g.scrollDelta
        g.scrollDelta = 0
        if gv.lCols != g.cols || gv.lRows != g.rows || gv.lTop != top || gv.lBottom != bottom {
            gv.dropRows()
            gv.lCols = g.cols
            gv.lRows = g.rows
            gv.lTop = top
            gv.lBottom = bottom
            full = true
            d = 0
        }
        gv.top = top
        gv.inner = inner
        gv.host.frame = CGRect(
            x: 0, y: CGFloat(bottom) * r.cellH, width: CGFloat(g.cols) * r.cellW, height: CGFloat(inner) * r.cellH)

        if d != 0 {
            full = true
            if smooth && abs(d) < inner {
                gv.base += d
                let lim = CGFloat(inner) * r.cellH
                gv.p = max(-lim, min(lim, gv.p + CGFloat(d) * r.cellH))
                startTicker()
            } else {
                // A jump of a screen or more has nothing to slide past. Land at once.
                gv.p = 0
                gv.vel = 0
            }
        }

        for row in 0..<g.rows {
            if !full && !g.dirtyRows.contains(row) { continue }
            let cells = g.cells[row]
            let used = r.usedCols(cells)
            let h = r.hash(cells, used)
            let isInner = row >= top && row < top + inner
            let rl: RowLayer
            var y: CGFloat
            if isInner {
                let v = gv.base + (row - top)
                if let e = gv.rows[v] { rl = e } else {
                    rl = RowLayer()
                    gv.rows[v] = rl
                    gv.content.addSublayer(rl.layer)
                }
                y = -CGFloat(v + 1) * r.cellH
            } else {
                if let e = gv.fixed[row] { rl = e } else {
                    rl = RowLayer()
                    rl.layer.zPosition = 5
                    gv.fixed[row] = rl
                    gv.root.addSublayer(rl.layer)
                }
                y = CGFloat(g.rows - 1 - row) * r.cellH
            }
            if !rl.valid || rl.hash != h {
                rl.layer.contents = used > 0 ? r.image(cells, used) : nil
                rl.layer.contentsScale = r.scale
                rl.hash = h
                rl.valid = true
            }
            y = (y * r.scale).rounded() / r.scale
            rl.layer.frame = CGRect(x: 0, y: y, width: CGFloat(used) * r.cellW, height: r.cellH)
        }
        g.dirtyRows.removeAll()
        g.fullCheck = false
        gc(gv)
        applyOffset(gv)
    }

    private func updateCursor() {
        let row = model.curRow, col = model.curCol
        guard !model.busy, let g = model.grids[model.curGrid], let gv = views[model.curGrid],
              row >= 0, col >= 0, row < g.rows, col < g.cols else {
            if !cursor.isHidden { cursor.isHidden = true }
            lastCursorKey = ""
            return
        }
        if cursor.isHidden { cursor.isHidden = false }
        let mode: [String: MP] = model.modeIdx >= 0 && model.modeIdx < model.modes.count ? model.modes[model.modeIdx] : [:]
        let shape = mode["cursor_shape"]?.str ?? "block"
        var pct = CGFloat(mode["cell_percentage"]?.int ?? 100) / 100
        if pct <= 0 { pct = 1 }
        var cbg = model.defFg, cfg = model.defBg
        if let attr = mode["attr_id"]?.int, attr != 0, let h = model.hls[attr] {
            var f = h.fg ?? model.defBg, b = h.bg ?? model.defFg
            if h.reverse { swap(&f, &b) }
            cfg = f
            cbg = b
        }
        let isInner = row >= gv.top && row < gv.top + gv.inner
        let parent = isInner ? gv.content : gv.root
        let y = isInner ? -CGFloat(gv.base + (row - gv.top) + 1) * raster.cellH : CGFloat(g.rows - 1 - row) * raster.cellH
        let x = CGFloat(col) * raster.cellW
        let wide = col + 1 < g.cols && g.cells[row][col + 1].text.isEmpty
        let cw = raster.cellW * (wide ? 2 : 1)
        // nvim redraws now and then with nothing changed. An unchanged cursor must cost
        // nothing: no new image, no layer change, so nothing for the compositor to do.
        let cell = g.cells[row][col]
        let key = "\(model.curGrid) \(isInner) \(x) \(y) \(shape) \(pct) \(cfg) \(cbg) \(wide) \(cell.hl) \(model.epoch) \(raster.cellW) \(raster.cellH) \(cell.text)"
        if key == lastCursorKey && cursor.superlayer === parent {
            let o = gv.wrapper.frame.origin
            cursorRect = CGRect(x: o.x + x, y: o.y + CGFloat(g.rows - 1 - row) * raster.cellH, width: cw, height: raster.cellH)
            return
        }
        lastCursorKey = key
        if cursor.superlayer !== parent { parent.addSublayer(cursor) }
        switch shape {
        case "vertical":
            cursor.contents = nil
            cursor.backgroundColor = raster.cg(cbg)
            cursor.frame = CGRect(x: x, y: y, width: max(1, (raster.cellW * pct).rounded()), height: raster.cellH)
        case "horizontal":
            cursor.contents = nil
            cursor.backgroundColor = raster.cg(cbg)
            cursor.frame = CGRect(x: x, y: y, width: cw, height: max(1, (raster.cellH * pct).rounded()))
        default:
            cursor.backgroundColor = nil
            cursor.contents = raster.cursorImage(g.cells[row][col], wide: wide, fg: cfg, bg: cbg)
            cursor.contentsScale = raster.scale
            cursor.frame = CGRect(x: x, y: y, width: cw, height: raster.cellH)
        }
        // The same cell in view coordinates, for the input method's candidate window.
        let o = gv.wrapper.frame.origin
        cursorRect = CGRect(x: o.x + x, y: o.y + CGFloat(g.rows - 1 - row) * raster.cellH, width: cw, height: raster.cellH)
        if !marked.isEmpty { showMarked() }
    }

    // Text an input method is still composing, drawn at the cursor.
    func showMarked() {
        if marked.isEmpty {
            markedLayer.isHidden = true
            return
        }
        let attr = NSAttributedString(string: marked, attributes: [
            .font: raster.font as NSFont, .foregroundColor: NSColor(cgColor: raster.cg(model.defFg)) ?? .white,
            .underlineStyle: NSUnderlineStyle.single.rawValue,
        ])
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        markedLayer.string = attr
        markedLayer.backgroundColor = raster.cg(model.defBg)
        markedLayer.frame = CGRect(
            x: cursorRect.minX, y: cursorRect.minY, width: ceil(attr.size().width) + 2, height: raster.cellH)
        markedLayer.isHidden = false
        CATransaction.commit()
    }

    private func flush() {
        let s = CACurrentMediaTime()
        if model.optionsDirty {
            model.optionsDirty = false
            applyOptions()
        }
        let c0 = raster.count
        if model.touched.isEmpty && model.removed.isEmpty && model.defBg == lastBg {
            // nvim flushed with no grid change (a cursor move, or nothing at all).
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            updateCursor()
            CATransaction.commit()
            return
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if model.defBg != lastBg {
            lastBg = model.defBg
            layer?.backgroundColor = raster.cg(model.defBg)
            window?.backgroundColor = NSColor(cgColor: raster.cg(model.defBg))
            // Window buttons and the tab bar follow the colorscheme: dark on dark, light on light.
            let b = model.defBg
            let lum = (0.299 * Double((b >> 16) & 0xff) + 0.587 * Double((b >> 8) & 0xff) + 0.114 * Double(b & 0xff)) / 255
            window?.appearance = NSAppearance(named: lum < 0.5 ? .darkAqua : .aqua)
            layoutTitle()
        }
        for gid in model.removed {
            if let gv = views.removeValue(forKey: gid) { gv.wrapper.removeFromSuperlayer() }
        }
        model.removed.removeAll()
        for gid in model.touched.sorted() {
            guard let g = model.grids[gid] else { continue }
            if g.kind == .none {
                if let gv = views.removeValue(forKey: gid) { gv.wrapper.removeFromSuperlayer() }
                g.fullCheck = true
                g.scrollDelta = 0
                continue
            }
            let gv: GridView
            if let e = views[gid] { gv = e } else {
                gv = GridView(grid: g)
                views[gid] = gv
                layer?.addSublayer(gv.wrapper)
            }
            sync(gv)
        }
        model.touched.removeAll()
        updateCursor()
        CATransaction.commit()
        if opts.stats != nil { flushes.append((s - t0, (CACurrentMediaTime() - s) * 1000, raster.count - c0)) }
    }

    // MARK: spring

    private func startTicker() {
        if ticking { return }
        ticking = true
        lastTick = 0
        if opts.hidden {
            // No window on screen means no display link. A plain timer stands in for tests.
            let t = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self] _ in self?.step(CACurrentMediaTime()) }
            RunLoop.main.add(t, forMode: .common)
            timer = t
        } else {
            if link == nil {
                let l = displayLink(target: self, selector: #selector(onLink(_:)))
                // 60 fps cap, also on a 120 Hz display.
                l.preferredFrameRateRange = CAFrameRateRange(minimum: 30, maximum: 60, preferred: 60)
                l.add(to: .main, forMode: .common)
                link = l
            }
            link?.isPaused = false
        }
    }

    private func stopTicker() {
        ticking = false
        timer?.invalidate()
        timer = nil
        link?.isPaused = true
    }

    @objc private func onLink(_ l: CADisplayLink) { step(l.timestamp) }

    // Critically damped spring, solved exactly per frame. Speed carries across new input.
    private func step(_ now: Double) {
        let dt = lastTick == 0 ? 1.0 / 60 : min(0.05, max(0.001, now - lastTick))
        lastTick = now
        let w = 4.0 / (scrollMs / 1000)
        var any = false
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for gv in views.values where gv.moving {
            let a = Double(gv.p), b = Double(gv.vel) + w * a, e = exp(-w * dt)
            gv.p = CGFloat((a + b * dt) * e)
            gv.vel = CGFloat((b - w * (a + b * dt)) * e)
            if abs(gv.p) < 0.3 && abs(gv.vel) < 8 {
                gv.p = 0
                gv.vel = 0
                gc(gv)
            } else {
                any = true
            }
            applyOffset(gv)
            // What the eye sees: where the text sits, in points, after this frame.
            if opts.stats != nil { frames.append((now, Double(CGFloat(gv.base) * raster.cellH - gv.p))) }
        }
        CATransaction.commit()
        if !any { stopTicker() }
    }

    // MARK: keyboard

    override func keyDown(with e: NSEvent) {
        let m = e.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if marked.isEmpty {
            // Chords and named keys go straight to nvim. Option is Meta, so it never composes.
            if m.contains(.control) || m.contains(.option) || m.contains(.command) || specialKeys[e.keyCode] != nil {
                if let k = keyNotation(e) { nvim.input(k) }
                return
            }
            // Function-row extras arrive as private-use characters. They are not text.
            if let u = e.characters?.unicodeScalars.first, u.value >= 0xf700 && u.value <= 0xf8ff { return }
        }
        // Plain typing goes through the macOS input system: input methods, dead keys, emoji.
        curEvent = e
        interpretKeyEvents([e])
        curEvent = nil
    }

    override func performKeyEquivalent(with e: NSEvent) -> Bool {
        guard e.type == .keyDown, window?.firstResponder === self else { return false }
        let m = e.modifierFlags.intersection(.deviceIndependentFlagsMask)
        guard m.contains(.command) else { return false }
        if e.keyCode == 50 { return false }  // Cmd+` cycles windows; macOS owns it
        if !m.contains(.control) && !m.contains(.option) {
            switch e.charactersIgnoringModifiers {
            case "=", "+":
                changeFontSize(1)
                return true
            case "-":
                changeFontSize(-1)
                return true
            case "0":
                resetFontSize()
                return true
            default: break
            }
        }
        // The menu owns its fixed set (quit, close, open, tab, copy, paste, hide, minimise).
        if NSApp.mainMenu?.performKeyEquivalent(with: e) == true { return true }
        // Every other Cmd key is nvim's, as <D-x>.
        if let k = keyNotation(e) { nvim.input(k) }
        return true
    }

    @objc func copy(_ sender: Any?) {
        // Only a selection has something to copy. Elsewhere `"+y` would wait for a motion.
        // The redraw mode name is "visual" in Select mode too, where the keys would be typed
        // over the selection. nvim_get_mode tells them apart; Select switches to Visual first.
        guard model.modeName.hasPrefix("visual") else { return }
        nvim.request("nvim_get_mode", []) { [weak self] err, res in
            guard let self, case .null = err, let m = res.dict["mode"]?.str, let c = m.unicodeScalars.first else { return }
            switch c {
            case "v", "V", "\u{16}": self.nvim.input("\"+y")
            case "s", "S", "\u{13}": self.nvim.input("<C-g>\"+y")
            default: break
            }
        }
    }

    @objc func paste(_ sender: Any?) {
        if let s = NSPasteboard.general.string(forType: .string) {
            nvim.notify("nvim_paste", [.str(s), .bool(true), .int(-1)])
        }
    }

    @objc func biggerFont(_ sender: Any?) { changeFontSize(1) }
    @objc func smallerFont(_ sender: Any?) { changeFontSize(-1) }
    @objc func actualFont(_ sender: Any?) { resetFontSize() }

    // MARK: mouse

    private func locate(_ pt: CGPoint) -> (Int, Int, Int)? {
        var best: GridView? = nil
        for gv in views.values where !gv.grid.hidden && gv.wrapper.frame.contains(pt) {
            if best == nil || gv.grid.z > best!.grid.z { best = gv }
        }
        guard let gv = best else { return nil }
        let f = gv.wrapper.frame
        let row = min(gv.grid.rows - 1, max(0, Int((f.maxY - pt.y) / raster.cellH)))
        let col = min(gv.grid.cols - 1, max(0, Int((pt.x - f.minX) / raster.cellW)))
        return (gv.grid.id, row, col)
    }

    private func mouse(_ button: String, _ action: String, _ e: NSEvent) {
        guard let (gid, row, col) = locate(convert(e.locationInWindow, from: nil)) else { return }
        if action == "drag" {
            // One event per cell crossed, not one per pixel moved.
            if let l = lastDrag, l == (gid, row, col) { return }
            lastDrag = (gid, row, col)
        } else {
            lastDrag = nil
        }
        nvim.notify("nvim_input_mouse", [
            .str(button), .str(action), .str(mouseModifiers(e)), .int(Int64(gid)), .int(Int64(row)), .int(Int64(col)),
        ])
    }

    override func mouseDown(with e: NSEvent) {
        window?.makeFirstResponder(self)
        mouse("left", "press", e)
    }
    override func mouseDragged(with e: NSEvent) { mouse("left", "drag", e) }
    override func mouseUp(with e: NSEvent) { mouse("left", "release", e) }
    override func rightMouseDown(with e: NSEvent) { mouse("right", "press", e) }
    override func rightMouseDragged(with e: NSEvent) { mouse("right", "drag", e) }
    override func rightMouseUp(with e: NSEvent) { mouse("right", "release", e) }
    override func otherMouseDown(with e: NSEvent) { if e.buttonNumber == 2 { mouse("middle", "press", e) } }
    override func otherMouseUp(with e: NSEvent) { if e.buttonNumber == 2 { mouse("middle", "release", e) } }

    // The trackpad moves in whole lines. The spring smooths them; nothing tracks the finger.
    override func scrollWheel(with e: NSEvent) {
        var lines = 0
        if e.hasPreciseScrollingDeltas {
            if e.phase == .began { wheelAccum = 0 }
            wheelAccum += e.scrollingDeltaY
            lines = Int(wheelAccum / raster.cellH)
            wheelAccum -= CGFloat(lines) * raster.cellH
        } else if e.scrollingDeltaY != 0 {
            let n = max(1, Int(abs(e.scrollingDeltaY).rounded()))
            lines = e.scrollingDeltaY > 0 ? n : -n
        }
        if lines == 0 { return }
        let dir = lines > 0 ? "up" : "down"
        for _ in 0..<min(200, abs(lines)) { mouse("wheel", dir, e) }
    }

    override func setFrameSize(_ s: NSSize) {
        super.setFrameSize(s)
        relayout()
    }

    // MARK: test hooks

    // One wheel step at the middle of the view, as a trackpad would send it.
    func wheel(_ dir: String) {
        guard let (gid, row, col) = locate(CGPoint(x: bounds.midX, y: bounds.midY)) else { return }
        nvim.notify("nvim_input_mouse", [.str("wheel"), .str(dir), .str(""), .int(Int64(gid)), .int(Int64(row)), .int(Int64(col))])
    }

    // Renders the layer tree to a PNG from inside the app. Needs no screen capture.
    // PATH.sha gets a hash of the raw pixels, which is what the tests compare.
    func snapshot(to path: String) {
        guard let l = layer else { return }
        let s = raster.scale
        guard let ctx = CGContext(
            data: nil, width: Int(bounds.width * s), height: Int(bounds.height * s), bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        ) else { return }
        ctx.scaleBy(x: s, y: s)
        l.render(in: ctx)
        if let p = ctx.data {
            let digest = SHA256.hash(data: Data(bytesNoCopy: p, count: ctx.bytesPerRow * ctx.height, deallocator: .none))
            let hex = digest.map { String(format: "%02x", $0) }.joined()
            try? (hex + "\n").write(toFile: path + ".sha", atomically: true, encoding: .utf8)
        }
        guard let img = ctx.makeImage(),
              let dest = CGImageDestinationCreateWithURL(URL(fileURLWithPath: path) as CFURL, "public.png" as CFString, 1, nil)
        else { return }
        CGImageDestinationAddImage(dest, img, nil)
        CGImageDestinationFinalize(dest)
    }

    // The state the tests assert on, as JSON.
    func dump(to path: String) {
        var grids: [[String: Any]] = []
        for (id, g) in model.grids.sorted(by: { $0.key < $1.key }) {
            let kind: String
            switch g.kind {
            case .none: kind = "none"
            case .window: kind = "window"
            case .float: kind = "float"
            case .message: kind = "message"
            }
            grids.append([
                "id": id, "kind": kind, "cols": g.cols, "rows": g.rows, "pos": [g.posRow, g.posCol], "hidden": g.hidden,
                "lines": g.cells.map { $0.map { $0.text }.joined() },
            ])
        }
        let d: [String: Any] = [
            "font": raster.fontFamily, "guifont": model.options["guifont"]?.str ?? "", "size": Double(font.size), "bold": font.bold, "italic": font.italic,
            "linespace": Double(linespace), "cell": [Double(raster.cellW), Double(raster.cellH)], "grid": [cols, rows],
            "scroll_ms": scrollMs, "smooth": smooth, "ligatures": ligatures, "title": title, "ready": ready,
            "mode": model.modeName, "cursor": [model.curGrid, model.curRow, model.curCol],
            "bg": model.defBg, "fg": model.defFg, "ticking": ticking, "grids": grids,
            "events": model.counts ?? [:], "rows_drawn": raster.count,
        ]
        if let data = try? JSONSerialization.data(withJSONObject: d, options: [.sortedKeys]) {
            try? data.write(to: URL(fileURLWithPath: path))
        }
    }

    func writeStats() {
        guard let path = opts.stats else { return }
        var s = "{\"cell\":[\(raster.cellW),\(raster.cellH)],\"grid\":[\(cols),\(rows)],\"frames\":["
        s += frames.map { String(format: "[%.4f,%.2f]", $0.0, $0.1) }.joined(separator: ",")
        s += "],\"flushes\":["
        s += flushes.map { String(format: "[%.4f,%.3f,%d]", $0.0, $0.1, $0.2) }.joined(separator: ",")
        s += "]}\n"
        try? s.write(toFile: path, atomically: true, encoding: .utf8)
    }
}
