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

// Everything place() sets on a grid's layers. The same key means nothing to set.
struct PlaceKey: Equatable {
    var frame: CGRect
    var z: Int
    var hidden: Bool
    var float: Bool
    var clear: Bool
    var bg: Int
    var glass: Bool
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
    let wrapper = mkLayer()  // position on screen
    let plate = mkLayer()    // a shaped float: plain background behind the cut-away edge
    let shade = mkLayer()    // a float's shadow, drawn over the plate and under the float
    let root = mkLayer()     // clips the grid
    let host = mkLayer()     // clips the scrolling rows
    let content = mkLayer()  // slides
    let dim = mkLayer()      // fades an inactive split toward the background
    var rows: [Int: RowLayer] = [:]
    var fixed: [Int: RowLayer] = [:]
    var base = 0
    var p: CGFloat = 0    // points still to travel
    var vel: CGFloat = 0
    var lCols = -1, lRows = -1, lTop = -1, lBottom = -1
    var top = 0
    var inner = 0
    var isFloat = false
    var dimTo: Float = 0
    var clearRows = Set<Int>()  // rows drawn see-through (a blended float)
    var translucent: Bool { !clearRows.isEmpty }
    var shapeKey = ""
    var placed: PlaceKey?
    var shadowBase: Float = 0  // the shadow this float's shape asks for
    var covered = false        // hidden under higher floats, as a layout's root box is
    var flat = false           // stands inside a panel, a split or over everything: no shadow
    var baseHl: Int? = nil     // the highlight most rows end in: this grid's own background
    var plateColors: [UInt32] = []  // premultiplied ARGB, one per cell
    var shapePath: CGPath?     // the border's shape; nil for a plain rectangle
    var cut: CGPath?           // glass: where solid floats above hide this grid
    var frost: CALayer?        // blurs what shows through a blended float (vim.g.keel_blur)

    init(grid: Grid) {
        self.grid = grid
        root.masksToBounds = true
        host.masksToBounds = true
        dim.opacity = 0
        plate.isHidden = true
        // One pixel per cell, stretched to the cell. No blur between neighbours.
        plate.magnificationFilter = .nearest
        plate.zPosition = -2
        shade.zPosition = -1
        dim.zPosition = 1
        for l in [plate, shade, root, dim] { wrapper.addSublayer(l) }
        root.addSublayer(host)
        host.addSublayer(content)
    }

    var moving: Bool { p != 0 || vel != 0 }

    func dropRows() {
        for r in rows.values { r.layer.removeFromSuperlayer() }
        for r in fixed.values { r.layer.removeFromSuperlayer() }
        rows = [:]
        fixed = [:]
        clearRows = []
        base = 0
        p = 0
        vel = 0
    }
}

final class EditorView: NSView {
    let model = Model()
    let nvim = Nvim()
    let opts: Options
    private(set) var scale: CGFloat
    var raster: Rasterizer
    var views: [Int: GridView] = [:]
    let cursor = mkLayer()
    let titleLayer = CATextLayer()
    let markedLayer = CATextLayer()
    var cols = 0
    var rows = 0
    let padX: CGFloat = 12
    // The grid hangs from the bottom edge, so the statusline always sits this far above
    // it. The part of a row that does not fit goes to the top, under the title bar.
    let padBottom: CGFloat = 5

    // `titleCenter`: how far below the top edge the window buttons are centred.
    // `topInset`: everything the window puts above the content (title bar, plus the tab
    // bar when it shows). The window controller keeps both current.
    var titleCenter: CGFloat = 14 { didSet { if titleCenter != oldValue { layoutTitle() } } }
    var topInset: CGFloat = 28 { didSet { if topInset != oldValue { relayout() } } }
    var padTop: CGFloat { topInset + 6 }  // the least room above the first row
    // Rows nvim has drawn. Until the first resize arrives, the rows asked for.
    private var drawnRows: Int { (model.grids[1]?.rows).flatMap { $0 > 0 ? $0 : nil } ?? rows }
    private var placedRows = -1
    var title = "" { didSet { layoutTitle() } }

    // A folder or file dropped on the window. Files open here; folders go to the app.
    var onDropFolders: (([String]) -> Void)?
    // Whether any buffer has changes not yet written. Drives the close button's dot.
    var onModified: ((Bool) -> Void)?

    // All of these come from nvim. See applyOptions and refreshTunables.
    private(set) var font = defaultFont
    private(set) var linespace: CGFloat = 0
    private(set) var ligatures = true
    private(set) var scrollMs: Double = 200
    private(set) var smooth = true
    private(set) var fade = true          // floats fade in and out, splits fade on focus
    private(set) var dimAmount: Float = 0.25  // how far an inactive split fades
    private var activeGrid = 0
    private var lastGuifont: String? = nil
    private var startGuifont: String? = nil
    private(set) var ready = false
    private var pendingFiles: [String] = []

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
        // The last theme's colours, so a new window does not flash another one.
        if !opts.testMode, let c = Memory.colors() {
            model.defBg = c.bg
            model.defFg = c.fg
        }
        raster = Rasterizer(model: model, spec: font, linespace: 0, ligatures: true, scale: scale)
        super.init(frame: frame)
        registerForDraggedTypes([.fileURL])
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
        nvim.onNotify = { [weak self] name, args in
            switch name {
            case "keel_ready": self?.becameReady()
            case "keel_modified": self?.onModified?(args.first?.bool ?? false)
            case "keel_tune": self?.refreshTunables()
            default: break
            }
        }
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
                self.nvim.request("nvim_exec_lua", [.str(EditorView.windowLua), .array([.int(Int64(chan))])]) { err, _ in
                    if case .null = err { return }
                    FileHandle.standardError.write("keel window script failed: \(err)\n".data(using: .utf8)!)
                }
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

    // Runs in nvim before the config. It tells Keel when the unsaved state changes, and
    // after the config it gives Cmd+S its Mac meaning, unless the config gave it another.
    // A fixed script: nothing from outside is spliced into it.
    static let windowLua = """
        local chan = ...
        local group = vim.api.nvim_create_augroup("keel_window", { clear = true })
        local last = nil
        local function changed()
          for _, b in ipairs(vim.fn.getbufinfo({ bufmodified = 1 })) do
            local bt = vim.bo[b.bufnr].buftype
            if bt ~= "nofile" and bt ~= "terminal" and bt ~= "prompt" then return true end
          end
          return false
        end
        -- Checked right away, never scheduled: scheduled work makes nvim settle again,
        -- which would fire SafeState again, for ever.
        local function report()
          local m = changed()
          if m ~= last then
            last = m
            vim.rpcnotify(chan, "keel_modified", m)
          end
        end
        -- SafeState comes each time nvim settles after input, so an undo back to the saved
        -- text counts too. Only events this nvim knows are asked for.
        local events = {}
        for _, e in ipairs({ "BufModifiedSet", "SafeState", "BufWritePost", "BufDelete", "BufWipeout" }) do
          if vim.fn.exists("##" .. e) == 1 then events[#events + 1] = e end
        end
        vim.api.nvim_create_autocmd(events, { group = group, callback = report })
        -- A command line just closed: `:let g:keel_blur = 16` may have changed a setting.
        -- The command runs after CmdlineLeave, so Keel is told once it has run.
        vim.api.nvim_create_autocmd("CmdlineLeave", { group = group, callback = function()
          vim.schedule(function() vim.rpcnotify(chan, "keel_tune") end)
        end })
        -- Cmd+C: copy the selection, decided here so it keeps its place among the keys.
        vim.keymap.set("x", "<Plug>(keel-copy)", '"+y')
        vim.keymap.set("s", "<Plug>(keel-copy)", '<C-g>"+y')
        vim.api.nvim_create_autocmd("VimEnter", { group = group, once = true, callback = function()
          report()
          for _, mode in ipairs({ "n", "i", "x", "s" }) do
            if vim.fn.maparg("<D-s>", mode) == "" then
              vim.keymap.set(mode, "<D-s>", "<Cmd>update<CR>", { desc = "Save (Keel)" })
            end
          end
        end })
        """

    // Stops everything that could keep this view alive or ticking after its window closes.
    func teardown() {
        stopTicker()
        link?.invalidate()
        link = nil
        model.onFlush = nil
        onDropFolders = nil
        onModified = nil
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

    // vim.g.keel_scroll_ms, keel_smooth, keel_ligatures, keel_fade, keel_dim, keel_opacity
    // and keel_blur. Read at startup, whenever the window gets focus and whenever the
    // command line closes, so `:let g:keel_blur = 16` applies at once.
    func refreshTunables() {
        guard ready, nvim.isRunning else { return }
        let lua = "return { scroll_ms = vim.g.keel_scroll_ms, smooth = vim.g.keel_smooth, ligatures = vim.g.keel_ligatures, "
            + "fade = vim.g.keel_fade, dim = vim.g.keel_dim, opacity = vim.g.keel_opacity, blur = vim.g.keel_blur }"
        nvim.request("nvim_exec_lua", [.str(lua), .array([])]) { [weak self] err, res in
            guard let self, case .null = err else { return }
            let d = res.dict
            self.scrollMs = self.opts.scrollMs ?? min(1000, max(20, d["scroll_ms"]?.num ?? 200))
            self.smooth = self.opts.smooth ?? (d["smooth"]?.bool ?? true)
            self.fade = d["fade"]?.bool ?? true
            // A number from 0 to 0.8, or false for none.
            var dv = 0.25
            if case .bool(let b)? = d["dim"] { dv = b ? 0.25 : 0 } else if let n = d["dim"]?.num { dv = n }
            let amount = Float(min(0.8, max(0, dv)))
            if amount != self.dimAmount {
                self.dimAmount = amount
                for gv in self.views.values { gv.dimTo = -1 }
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                self.updateDim()
                CATransaction.commit()
            }
            // Opacity from 0.5 to 1, blur from 0 to 30. Anything else means off.
            let op = CGFloat(min(1, max(0.5, d["opacity"]?.num ?? 1)))
            let bl = Int(min(30, max(0, (d["blur"]?.num ?? 0).rounded())))
            let wasGlass = self.glass
            let glassChanged = op != self.opacity || bl != self.blur
            self.opacity = op
            self.blur = bl
            let lig = d["ligatures"]?.bool ?? true
            if lig != self.ligatures || self.glass != wasGlass {
                // Rows are drawn again: with glass, their default background is clear.
                self.ligatures = lig
                self.rebuildRaster()
                self.flush()
            }
            if glassChanged {
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                self.applyGlass()
                self.roleKey = []
                self.arrangeFloats()
                CATransaction.commit()
            }
        }
    }

    // MARK: glass

    private(set) var opacity: CGFloat = 1  // vim.g.keel_opacity: the window background's share
    private(set) var blur = 0              // vim.g.keel_blur: how far what shows through is blurred
    var glass: Bool { opacity < 1 }
    private(set) var blurredBehind = false

    // The window background: the colorscheme's own, see-through by keel_opacity, with
    // the desktop behind it blurred by keel_blur.
    private func applyGlass() {
        let c = raster.cg(model.defBg)
        layer?.backgroundColor = glass ? c.copy(alpha: opacity) : c
        guard let w = window else { return }
        w.isOpaque = !glass
        w.backgroundColor = glass ? .clear : NSColor(cgColor: c)
        blurredBehind = blurBehind(w, glass ? blur : 0) && glass && blur > 0
        w.invalidateShadow()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        applyGlass()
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
        raster = Rasterizer(model: model, spec: font, linespace: linespace, ligatures: ligatures, scale: scale, glass: glass)
        lastCursorKey = ""
        for gv in views.values {
            gv.dropRows()
            gv.lCols = -1
        }
        model.touchAll()
        resizeGrid()
    }

    // The window moved to a display with another pixel density. Everything is drawn again.
    func setScale(_ s: CGFloat) {
        guard s > 0, s != scale else { return }
        scale = s
        titleLayer.contentsScale = s
        markedLayer.contentsScale = s
        rebuildRaster()
        flush()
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
        arrangeFloats()
        layoutTitle()
        updateCursor()
        CATransaction.commit()
        resizeGrid()
    }

    private func place(_ gv: GridView) {
        let g = gv.grid
        let W = CGFloat(g.cols) * raster.cellW, H = CGFloat(g.rows) * raster.cellH
        let x = padX + CGFloat(g.posCol) * raster.cellW
        let yTop = padBottom + CGFloat(drawnRows - g.posRow) * raster.cellH
        gv.isFloat = g.kind == .float
        if gv.isFloat { shapeFloat(gv, W, H) }
        // This runs on every flush. Setting a layer property, even to the value it has,
        // can cost the compositor a pass, so an unchanged place sets nothing.
        let key = PlaceKey(
            frame: CGRect(x: x, y: yTop - H, width: W, height: H), z: g.z, hidden: g.hidden, float: gv.isFloat,
            clear: gv.translucent, bg: model.defBg, glass: raster.glass)
        if key == gv.placed { return }
        gv.placed = key
        gv.wrapper.frame = key.frame
        gv.root.frame = CGRect(x: 0, y: 0, width: W, height: H)
        gv.dim.frame = gv.root.frame
        gv.dim.backgroundColor = raster.cg(model.defBg)
        gv.wrapper.zPosition = CGFloat(g.z)
        gv.wrapper.isHidden = g.hidden
        // A blended float shows what is under it, not the editor colour. With glass on,
        // the window's own see-through background shows instead.
        gv.root.backgroundColor = (gv.isFloat && gv.translucent) || raster.glass ? nil : raster.cg(model.defBg)
        if !gv.isFloat && !gv.shapeKey.isEmpty {
            gv.shapeKey = ""
            gv.shapePath = nil
            applyMask(gv)
            gv.plate.isHidden = true
            gv.shade.shadowOpacity = 0
            gv.shade.shadowPath = nil
            gv.shade.mask = nil
            gv.frost?.isHidden = true
        }
    }

    // What of a grid shows: its border's shape, less where solid floats above hide it.
    private func applyMask(_ gv: GridView) {
        let full = CGRect(x: 0, y: 0, width: CGFloat(gv.grid.cols) * raster.cellW, height: CGFloat(gv.grid.rows) * raster.cellH)
        var path = gv.shapePath
        if let cut = gv.cut { path = (path ?? CGPath(rect: full, transform: nil)).subtracting(cut) }
        guard let p = path else {
            gv.root.mask = nil
            gv.dim.mask = nil
            return
        }
        for l in [gv.root, gv.dim] {
            let m = (l.mask as? CAShapeLayer) ?? CAShapeLayer()
            m.actions = noActions
            m.frame = full
            m.path = p
            l.mask = m
        }
    }

    // The lines a float border is drawn with. Anything else on the border ring (a title,
    // a footer, a scrollbar) keeps its whole cell.
    private static let borderLines: Set<String> = ["─", "│", "╭", "╮", "╰", "╯", "┌", "┐", "└", "┘"]

    // A float drawn with a box border takes the shape of that border. Corners nvim draws
    // round are cut round, and the shadow follows the same shape. The half cells outside
    // the line show the plain editor background, as in a terminal with a transparent
    // border, so no sliver of the text underneath peeks out. A title on the border stays
    // whole, like a tab on the edge.
    private func shapeFloat(_ gv: GridView, _ W: CGFloat, _ H: CGFloat) {
        let g = gv.grid, cw = raster.cellW, ch = raster.cellH, s = raster.scale
        var radius: CGFloat = -1
        var chips: [CGRect] = []
        if g.rows >= 3 && g.cols >= 3 {
            let last = g.cols - 1, bottom = g.rows - 1
            let tl = g.cells[0][0].text, tr = g.cells[0][last].text
            let bl = g.cells[bottom][0].text, br = g.cells[bottom][last].text
            if tl == "╭" && tr == "╮" && bl == "╰" && br == "╯" { radius = cw / 2 }
            else if tl == "┌" && tr == "┐" && bl == "└" && br == "┘" { radius = 0 }
            if radius >= 0 {
                func across(_ row: Int, _ y: CGFloat) {
                    var c = 1
                    while c < last {
                        if EditorView.borderLines.contains(g.cells[row][c].text) { c += 1; continue }
                        let c0 = c
                        while c < last && !EditorView.borderLines.contains(g.cells[row][c].text) { c += 1 }
                        chips.append(CGRect(x: CGFloat(c0) * cw, y: y, width: CGFloat(c - c0) * cw, height: ch))
                    }
                }
                func down(_ col: Int, _ x: CGFloat) {
                    var r = 1
                    while r < bottom {
                        if EditorView.borderLines.contains(g.cells[r][col].text) { r += 1; continue }
                        let r0 = r
                        while r < bottom && !EditorView.borderLines.contains(g.cells[r][col].text) { r += 1 }
                        chips.append(CGRect(x: x, y: H - CGFloat(r) * ch, width: cw, height: CGFloat(r - r0) * ch))
                    }
                }
                across(0, H - ch)
                across(bottom, 0)
                down(0, 0)
                down(last, W - cw)
            }
        }
        let key = "\(radius) \(W) \(H) \(s) \(chips) \(gv.translucent) \(model.defBg) \(raster.glass)"
        if key == gv.shapeKey { return }
        gv.shapeKey = key
        let full = CGRect(x: 0, y: 0, width: W, height: H)
        var outline = CGPath(rect: full, transform: nil)
        if radius >= 0 {
            // Where the sprite draws the lines: the middle of the edge cells.
            let t = max(1 / s, (1.0 * s).rounded() / s)
            let ox = ((cw - t) / 2 * s).rounded() / s, oy = ((ch - t) / 2 * s).rounded() / s
            let panel = CGRect(x: ox, y: oy, width: W - cw + t, height: H - ch + t)
            let r = min(radius > 0 ? radius + t / 2 : 0, panel.width / 2, panel.height / 2)
            var shape = CGPath(roundedRect: panel, cornerWidth: r, cornerHeight: r, transform: nil)
            for c in chips {
                let cr = min(4, c.width / 2, c.height / 2)
                shape = shape.union(CGPath(roundedRect: c, cornerWidth: cr, cornerHeight: cr, transform: nil))
            }
            gv.shapePath = shape
            outline = shape
        } else {
            gv.shapePath = nil
        }
        applyMask(gv)
        gv.shade.shadowPath = outline
        // With glass on, a float may be see-through inside. Its shadow then falls only
        // outside its shape, so the float is not darkened from below.
        if raster.glass {
            let m = CAShapeLayer()
            m.actions = noActions
            m.frame = full
            let p = CGMutablePath()
            p.addRect(full.insetBy(dx: -80, dy: -80))
            p.addPath(outline)
            m.path = p
            m.fillRule = .evenOdd
            gv.shade.mask = m
        } else {
            gv.shade.mask = nil
        }
        gv.plate.frame = full
        gv.shade.frame = full
        // A see-through float shows what is under it, so it gets no plate.
        gv.plate.isHidden = radius < 0 || gv.translucent
        gv.plate.backgroundColor = raster.glass ? nil : raster.cg(model.defBg)
        gv.plate.contents = nil
        gv.plateColors = []
        gv.shade.shadowColor = CGColor(gray: 0, alpha: 1)
        gv.shade.shadowRadius = 14
        gv.shade.shadowOffset = CGSize(width: 0, height: -5)
        // A shadow under a see-through float would darken what shows through it. A float
        // under three columns wide is a scrollbar or a gutter beside another float, and
        // its own shadow would only smudge that one. arrangeFloats decides whether the
        // float casts it at all.
        gv.shadowBase = g.cols < 3 ? 0 : gv.translucent ? 0.12 : 0.36
    }

    // MARK: what a float stands on

    private var roleKey: [Int] = []

    // A float's shadow and the colour of its cut-away edge depend on what is under it.
    // - A float hidden under higher floats (a picker's empty root box) casts nothing.
    // - A float inside an opaque float below it is part of that panel: no shadow.
    // - A float as wide as the split it sits in is docked there (a sidebar's list or
    //   prompt): no shadow.
    // - A float over the whole editor is a backdrop, and one across its whole width on
    //   the top or bottom edge is a bar (a cmdline): no shadow.
    // - The cut-away edge shows the background of what is under it: a dimmed backdrop,
    //   a sidebar's own colour, an inactive split's fade. A hidden float is looked through.
    //   Text under the edge stays hidden, so no half glyph peeks out.
    // Runs on every flush, scrolling included. With no float on screen it does nothing.
    private func arrangeFloats() {
        let live = views.values.filter { !$0.grid.hidden && $0.grid.kind != .none }
        guard live.contains(where: { $0.isFloat }) else {
            if !roleKey.isEmpty {
                roleKey = []
                for gv in views.values where gv.cut != nil {
                    gv.cut = nil
                    applyMask(gv)
                }
            }
            return
        }
        let screen = model.grids[1].map { ($0.rows, $0.cols) } ?? (rows, cols)
        var key = [screen.0, screen.1, raster.glass ? 1 : 0, Int(raster.cellW * 64), Int(raster.cellH * 64)]
        for gv in live.sorted(by: { $0.grid.id < $1.grid.id }) {
            let g = gv.grid
            key += [g.id, g.posRow, g.posCol, g.cols, g.rows, g.z, gv.translucent ? 1 : 0]
        }
        if key != roleKey {
            roleKey = key
            assignRoles(live, screen)
            cutUnder(live)
        }
        let below = live.sorted { $0.grid.z > $1.grid.z }
        for gv in live where gv.isFloat {
            let want: Float = gv.flat ? 0 : gv.shadowBase
            if gv.shade.shadowOpacity != want { gv.shade.shadowOpacity = want }
            if !gv.plate.isHidden { paintPlate(gv, below) }
            applyFrost(gv)
        }
    }

    // With glass on, a grid's default background is clear, so a grid under a solid float
    // would show through that float. Each grid is cut where solid floats above cover it,
    // as nvim's own compositor would leave only the float there. A blended float cuts
    // nothing: what is under it is meant to show.
    private func cutUnder(_ live: [GridView]) {
        let cw = raster.cellW, ch = raster.cellH
        let solid = raster.glass ? live.filter { $0.isFloat && !$0.translucent } : []
        for gv in live {
            let g = gv.grid, s = Span(g), H = CGFloat(g.rows) * ch
            var cut: CGPath? = nil
            for f in solid where f !== gv && f.grid.z > g.z {
                let fs = Span(f.grid)
                let r0 = max(s.r0, fs.r0), r1 = min(s.r1, fs.r1), c0 = max(s.c0, fs.c0), c1 = min(s.c1, fs.c1)
                if r0 >= r1 || c0 >= c1 { continue }
                let r = CGRect(
                    x: CGFloat(c0 - s.c0) * cw, y: H - CGFloat(r1 - s.r0) * ch,
                    width: CGFloat(c1 - c0) * cw, height: CGFloat(r1 - r0) * ch)
                let p = CGPath(rect: r, transform: nil)
                cut = cut.map { $0.union(p) } ?? p
            }
            if cut == nil && gv.cut == nil { continue }
            gv.cut = cut
            applyMask(gv)
        }
    }

    // vim.g.keel_blur also frosts what shows through a blended float. The blur is the
    // window server's own, the one macOS menus use. It is not public API, so it is
    // looked up by name; when it is missing nothing is blurred.
    private func applyFrost(_ gv: GridView) {
        let want = blur > 0 && gv.translucent && !gv.covered
        if !want {
            if let f = gv.frost, !f.isHidden { f.isHidden = true }
            return
        }
        if gv.frost == nil {
            guard let cls = NSClassFromString("CABackdropLayer") as? CALayer.Type else { return }
            let l = cls.init()
            l.actions = noActions
            l.anchorPoint = .zero
            l.zPosition = -0.5
            gv.wrapper.insertSublayer(l, below: gv.root)
            gv.frost = l
        }
        guard let f = gv.frost else { return }
        let full = CGRect(x: 0, y: 0, width: CGFloat(gv.grid.cols) * raster.cellW, height: CGFloat(gv.grid.rows) * raster.cellH)
        let key = "\(blur) \(full) \(gv.shapeKey)"
        if f.name == key && !f.isHidden { return }
        f.name = key
        f.isHidden = false
        f.frame = full
        let m = (f.mask as? CAShapeLayer) ?? CAShapeLayer()
        m.actions = noActions
        m.frame = full
        m.path = gv.shapePath ?? CGPath(rect: full, transform: nil)
        f.mask = m
        f.filters = blurFilter(blur).map { [$0] }
    }

    private func blurFilter(_ radius: Int) -> NSObject? {
        guard let cls = NSClassFromString("CAFilter") as? NSObject.Type else { return nil }
        let make = NSSelectorFromString("filterWithType:")
        guard cls.responds(to: make), let f = cls.perform(make, with: "gaussianBlur")?.takeUnretainedValue() as? NSObject
        else { return nil }
        f.setValue(radius, forKey: "inputRadius")
        return f
    }

    private struct Span {
        var r0, c0, r1, c1: Int  // rows r0..<r1, columns c0..<c1, in screen cells
        init(_ g: Grid) { r0 = g.posRow; c0 = g.posCol; r1 = g.posRow + g.rows; c1 = g.posCol + g.cols }
        init(rows: Int, cols: Int) { r0 = 0; c0 = 0; r1 = rows; c1 = cols }
        func holds(_ o: Span) -> Bool { o.r0 >= r0 && o.c0 >= c0 && o.r1 <= r1 && o.c1 <= c1 }
    }

    private func assignRoles(_ live: [GridView], _ screen: (Int, Int)) {
        let floats = live.filter { $0.isFloat }
        for gv in floats { gv.covered = covered(gv, floats) }
        let all = Span(rows: screen.0, cols: screen.1)
        // The rows the splits use. Above is the tab line; below, statuslines and the cmdline.
        let splits = live.filter { $0.grid.kind == .window && $0.grid.id != 1 }.map { Span($0.grid) }
        let top = splits.map(\.r0).min() ?? 0, bottom = splits.map(\.r1).max() ?? all.r1
        for gv in floats {
            let g = gv.grid, s = Span(g)
            // A bar across the whole editor on its top or bottom edge sits flat, like a statusline.
            let bar = s.c0 <= 0 && s.c1 >= all.c1 && (s.r0 <= top || s.r1 >= bottom)
            var flat = gv.covered || s.holds(all) || bar
            for o in live where !flat && o !== gv {
                let og = o.grid, os = Span(og)
                guard os.holds(s) else { continue }
                if o.isFloat {
                    flat = og.z < g.z && !o.covered && !o.translucent
                } else if og.kind == .window && og.id != 1 {
                    flat = og.posCol == g.posCol && og.cols == g.cols
                }
            }
            gv.flat = flat
        }
    }

    // Every cell of the float lies under an opaque float drawn above it.
    private func covered(_ gv: GridView, _ floats: [GridView]) -> Bool {
        let g = gv.grid, s = Span(g)
        let above = floats.filter { $0.grid.z > g.z && !$0.translucent }
        if above.isEmpty || g.rows <= 0 || g.cols <= 0 { return false }
        var hit = [Bool](repeating: false, count: g.rows * g.cols)
        for o in above {
            let os = Span(o.grid)
            let r0 = max(s.r0, os.r0), r1 = min(s.r1, os.r1), c0 = max(s.c0, os.c0), c1 = min(s.c1, os.c1)
            if r0 >= r1 || c0 >= c1 { continue }
            for r in r0..<r1 {
                let base = (r - s.r0) * g.cols - s.c0
                for c in c0..<c1 { hit[base + c] = true }
            }
        }
        return !hit.contains(false)
    }

    // The plate is one pixel per cell. Only the border ring shows; the rest is masked.
    private func paintPlate(_ gv: GridView, _ byZ: [GridView]) {
        let g = gv.grid
        guard g.rows > 0, g.cols > 0 else { return }
        let under = byZ.filter { $0 !== gv && $0.grid.z < g.z && !$0.covered }
        var colors = [UInt32](repeating: 0, count: g.rows * g.cols)
        for r in 0..<g.rows {
            let edge = r == 0 || r == g.rows - 1
            var c = 0
            while c < g.cols {
                colors[r * g.cols + c] = surface(g.posRow + r, g.posCol + c, under)
                c = edge || c == g.cols - 1 ? c + 1 : g.cols - 1
            }
        }
        if colors == gv.plateColors { return }
        gv.plateColors = colors
        gv.plate.contents = plateImage(colors, g.cols, g.rows)
    }

    // The background a screen cell shows from the grids in `under` (top first): each
    // grid's own background, an inactive split's fade, a blended float's share. The
    // result is premultiplied ARGB. With glass on, the default background is clear, so
    // a veil over it keeps only its own share.
    private func surface(_ row: Int, _ col: Int, _ under: [GridView]) -> UInt32 {
        var veils: [(Int, CGFloat)] = []
        var base: (rgb: Int, a: CGFloat) = raster.glass ? (0, 0) : (model.defBg, 1)
        for o in under {
            let og = o.grid
            let r = row - og.posRow, c = col - og.posCol
            guard r >= 0, c >= 0, r < og.rows, c < og.cols else { continue }
            let p = raster.paint(baseHl(o))
            // An inactive split's dim layer lies over its own background.
            if og.kind == .window && o.dimTo > 0 { veils.append((model.defBg, CGFloat(o.dimTo))) }
            let a = o.isFloat && o.translucent ? CGFloat(100 - p.hl.blend) / 100 : 1
            if a >= 1 {
                base = raster.glass && p.bg == model.defBg ? (0, 0) : (p.bg, 1)
                break
            }
            veils.append((p.bg, a))
        }
        var ch = [16, 8, 0].map { CGFloat((base.rgb >> $0) & 0xff) * base.a }
        var alpha = base.a
        for (rgb, a) in veils.reversed() {
            for (i, s) in [16, 8, 0].enumerated() {
                ch[i] = (CGFloat((rgb >> s) & 0xff) * a + ch[i] * (1 - a)).rounded()
            }
            alpha = a + alpha * (1 - a)
        }
        let a8 = UInt32((alpha * 255).rounded())
        return a8 << 24 | UInt32(ch[0].rounded()) << 16 | UInt32(ch[1].rounded()) << 8 | UInt32(ch[2].rounded())
    }

    // A grid's own background: the highlight most rows end in. A cursor line or a
    // coloured statusline section does not change it. Worked out only when a plate asks.
    private func baseHl(_ gv: GridView) -> Int {
        if let h = gv.baseHl { return h }
        let g = gv.grid
        var votes: [Int: Int] = [:]
        if g.cols > 0 { for row in 0..<g.rows { votes[g.cells[row][g.cols - 1].hl, default: 0] += 1 } }
        let h = votes.max { $0.value < $1.value || ($0.value == $1.value && $0.key > $1.key) }?.key ?? 0
        gv.baseHl = h
        return h
    }

    private func plateImage(_ colors: [UInt32], _ cols: Int, _ rows: Int) -> CGImage? {
        var px = colors
        let data = Data(bytes: &px, count: px.count * 4)
        guard let provider = CGDataProvider(data: data as CFData) else { return nil }
        return CGImage(
            width: cols, height: rows, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: cols * 4,
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue),
            provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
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
        let isFloat = g.kind == .float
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
            // A float is drawn edge to edge: its own colour, or see-through where it blends.
            let clear = isFloat && r.hasBlend(cells)
            let used = isFloat ? cells.count : r.usedCols(cells)
            let h = r.hash(cells, used, clear)
            if clear { gv.clearRows.insert(row) } else { gv.clearRows.remove(row) }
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
                rl.layer.isOpaque = !clear && !r.glass
                rl.layer.contents = used > 0 ? r.image(cells, used, translucent: clear) : nil
                rl.layer.contentsScale = r.scale
                rl.hash = h
                rl.valid = true
            }
            y = (y * r.scale).rounded() / r.scale
            rl.layer.frame = CGRect(x: 0, y: y, width: CGFloat(used) * r.cellW, height: r.cellH)
        }
        gv.baseHl = nil
        g.dirtyRows.removeAll()
        g.fullCheck = false
        gc(gv)
        applyOffset(gv)
        place(gv)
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
        // Rows added after the cursor would cover it where only the layer order counts
        // (snapshots); on screen its zPosition already keeps it on top.
        if parent.sublayers?.last !== cursor { parent.addSublayer(cursor) }
        if key == lastCursorKey {
            let o = gv.wrapper.frame.origin
            cursorRect = CGRect(x: o.x + x, y: o.y + CGFloat(g.rows - 1 - row) * raster.cellH, width: cw, height: raster.cellH)
            return
        }
        lastCursorKey = key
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
            updateDim()
            arrangeFloats()
            CATransaction.commit()
            return
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if model.defBg != lastBg {
            lastBg = model.defBg
            applyGlass()
            // Window buttons and the tab bar follow the colorscheme: dark on dark, light on light.
            let b = model.defBg
            let lum = (0.299 * Double((b >> 16) & 0xff) + 0.587 * Double((b >> 8) & 0xff) + 0.114 * Double(b & 0xff)) / 255
            window?.appearance = NSAppearance(named: lum < 0.5 ? .darkAqua : .aqua)
            layoutTitle()
            if !opts.testMode { Memory.setColors(bg: model.defBg, fg: model.defFg) }
        }
        let animate = motion
        for gid in model.removed {
            if let gv = views.removeValue(forKey: gid) { retire(gv, animate) }
        }
        model.removed.removeAll()
        for gid in model.touched.sorted() {
            guard let g = model.grids[gid] else { continue }
            if g.kind == .none {
                if let gv = views.removeValue(forKey: gid) { retire(gv, animate) }
                g.fullCheck = true
                g.scrollDelta = 0
                continue
            }
            let gv: GridView
            var appears = false
            if let e = views[gid] {
                gv = e
                appears = e.wrapper.isHidden && !g.hidden
            } else {
                gv = GridView(grid: g)
                views[gid] = gv
                layer?.addSublayer(gv.wrapper)
                appears = !g.hidden
            }
            sync(gv)
            if appears && gv.isFloat && animate { fadeIn(gv.wrapper) }
        }
        model.touched.removeAll()
        // A row more or less moves the top of every grid, including the ones nvim left alone.
        if drawnRows != placedRows {
            placedRows = drawnRows
            for gv in views.values { place(gv) }
        }
        updateCursor()
        updateDim()
        arrangeFloats()
        CATransaction.commit()
        if opts.stats != nil { flushes.append((s - t0, (CACurrentMediaTime() - s) * 1000, raster.count - c0)) }
    }

    // MARK: little motions

    // Floats fading and splits dimming. Off with vim.g.keel_fade = false, and whenever
    // macOS is set to reduce motion.
    private var motion: Bool { fade && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

    // A float settles in: it fades up and drops the last few points into place.
    private func fadeIn(_ l: CALayer) {
        let o = CABasicAnimation(keyPath: "opacity")
        o.fromValue = 0
        o.toValue = 1
        let y = CABasicAnimation(keyPath: "transform.translation.y")
        y.fromValue = 4
        y.toValue = 0
        let g = CAAnimationGroup()
        g.animations = [o, y]
        g.duration = 0.12
        g.timingFunction = CAMediaTimingFunction(name: .easeOut)
        l.add(g, forKey: "appear")
    }

    // A closed float fades out instead of vanishing. It is no longer nvim's, so nothing
    // draws into it while it goes.
    private func retire(_ gv: GridView, _ animate: Bool) {
        let w = gv.wrapper
        guard animate, gv.isFloat, !w.isHidden else {
            w.removeFromSuperlayer()
            return
        }
        CATransaction.begin()
        CATransaction.setCompletionBlock { w.removeFromSuperlayer() }
        let a = CABasicAnimation(keyPath: "opacity")
        a.fromValue = w.presentation()?.opacity ?? 1
        a.toValue = 0
        a.duration = 0.09
        a.timingFunction = CAMediaTimingFunction(name: .easeIn)
        w.add(a, forKey: "leave")
        w.opacity = 0
        CATransaction.commit()
        // The completion block is enough on screen. This makes sure of it anywhere else.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { w.removeFromSuperlayer() }
    }

    // Like inactive panes in Rex: with more than one split, the ones without the cursor
    // fade toward the background. Floats, the message area and grid 1 (tab line and
    // separators) never fade. A float taking the cursor leaves the split under it as it is.
    private func updateDim() {
        if model.curGrid != 1, let g = model.grids[model.curGrid], g.kind == .window { activeGrid = model.curGrid }
        var splits = 0
        for gv in views.values where gv.grid.id != 1 && gv.grid.kind == .window && !gv.grid.hidden { splits += 1 }
        let amount: Float = splits > 1 ? dimAmount : 0
        var animate: Bool?
        for gv in views.values {
            let split = gv.grid.id != 1 && gv.grid.kind == .window
            let to: Float = split && gv.grid.id != activeGrid ? amount : 0
            if to == gv.dimTo { continue }
            gv.dimTo = to
            if animate == nil { animate = motion }
            if animate == true {
                let a = CABasicAnimation(keyPath: "opacity")
                a.fromValue = gv.dim.presentation()?.opacity ?? gv.dim.opacity
                a.toValue = to
                a.duration = 0.18
                a.timingFunction = CAMediaTimingFunction(name: .easeOut)
                gv.dim.add(a, forKey: "dim")
            }
            gv.dim.opacity = to
        }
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
        // The redraw mode name says "visual" in Select mode too, where the keys would be
        // typed over the selection. So nvim decides: <Plug>(keel-copy) is "+y in Visual
        // mode and <C-g>"+y in Select mode (see windowLua), and it travels in key order.
        if model.modeName.hasPrefix("visual") { nvim.input("<Plug>(keel-copy)") }
    }

    @objc func paste(_ sender: Any?) {
        if let s = NSPasteboard.general.string(forType: .string) {
            nvim.notify("nvim_paste", [.str(s), .bool(true), .int(-1)])
        }
    }

    // File > Save. nvim decides what <D-s> does; by default it writes the buffer.
    @objc func saveBuffer(_ sender: Any?) { nvim.input("<D-s>") }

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

    // MARK: drag and drop

    // Anything dropped comes from another app. Only real local folders and files pass,
    // the same check as an open event.
    private func dropped(_ s: NSDraggingInfo) -> [OpenTarget] {
        let urls = s.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        return urls.prefix(32).compactMap(validateOpenURL)
    }

    override func draggingEntered(_ s: NSDraggingInfo) -> NSDragOperation { dropped(s).isEmpty ? [] : .copy }

    override func performDragOperation(_ s: NSDraggingInfo) -> Bool {
        let targets = dropped(s)
        var folders: [String] = []
        for t in targets {
            switch t {
            case .file(let p): edit(p)
            case .folder(let p): folders.append(p)
            }
        }
        if !folders.isEmpty { onDropFolders?(folders) }
        return !targets.isEmpty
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
            let gv = views[id]
            grids.append([
                "id": id, "kind": kind, "cols": g.cols, "rows": g.rows, "pos": [g.posRow, g.posCol], "hidden": g.hidden,
                "lines": g.cells.map { $0.map { $0.text }.joined() },
                "dim": Double(gv?.dimTo ?? 0), "shaped": gv?.root.mask != nil, "translucent": gv?.translucent ?? false,
                "shadow": Double(gv?.shade.shadowOpacity ?? 0), "plate": !(gv?.plate.isHidden ?? true),
                "covered": gv?.covered ?? false, "plate_ring": gv.map(plateRing) ?? [],
                "cut": gv?.cut != nil, "opaque_rows": gv.map { v in v.rows.values.contains { $0.layer.isOpaque } } ?? false,
                "frost": gv.map { v in v.frost.map { !$0.isHidden && !($0.filters ?? []).isEmpty } ?? false } ?? false,
                "frame": gv.map { f in [f.wrapper.frame.minX, f.wrapper.frame.minY, f.wrapper.frame.width, f.wrapper.frame.height].map { Double($0) } } ?? [],
            ])
        }
        let d: [String: Any] = [
            "font": raster.fontFamily, "guifont": model.options["guifont"]?.str ?? "", "size": Double(font.size), "bold": font.bold, "italic": font.italic,
            "linespace": Double(linespace), "cell": [Double(raster.cellW), Double(raster.cellH)], "grid": [cols, rows],
            "scroll_ms": scrollMs, "smooth": smooth, "ligatures": ligatures, "title": title, "ready": ready,
            "fade": fade, "dim": Double(dimAmount), "scale": Double(scale), "edited": window?.isDocumentEdited ?? false,
            "opacity": Double(opacity), "blur": blur, "glass": glass, "blurred_behind": blurredBehind,
            "window_opaque": window?.isOpaque ?? true, "view_alpha": Double(layer?.backgroundColor?.alpha ?? 1),
            "mode": model.modeName, "cursor": [model.curGrid, model.curRow, model.curCol],
            "bg": model.defBg, "fg": model.defFg, "ticking": ticking, "grids": grids,
            "events": model.counts ?? [:], "rows_drawn": raster.count,
            "view": [Double(bounds.width), Double(bounds.height), Double(topInset)],
        ]
        if let data = try? JSONSerialization.data(withJSONObject: d, options: [.sortedKeys]) {
            try? data.write(to: URL(fileURLWithPath: path))
        }
    }

    // The colours on a plate's border ring, the only part of it that shows. A solid
    // colour reads as 0xRRGGBB; a see-through one keeps its alpha, as 0xAARRGGBB.
    private func plateRing(_ gv: GridView) -> [Int] {
        let c = gv.grid.cols, r = gv.grid.rows
        guard c > 0, gv.plateColors.count == c * r else { return [] }
        var s = Set<Int>()
        for (i, v) in gv.plateColors.enumerated() where i / c == 0 || i / c == r - 1 || i % c == 0 || i % c == c - 1 {
            s.insert(v >> 24 == 0xff ? Int(v & 0xffffff) : Int(v))
        }
        return s.sorted()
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

// Blur behind a window: the CoreGraphics call terminals use for a frosted background.
// It is not public API, so it is looked up by name; when it is missing nothing is
// blurred. Radius 0 turns the blur off. True when the window server took it.
private typealias CGSConnectionFn = @convention(c) () -> Int32
private typealias CGSBlurFn = @convention(c) (Int32, UInt32, UInt32) -> Int32

func blurBehind(_ w: NSWindow, _ radius: Int) -> Bool {
    let any = UnsafeMutableRawPointer(bitPattern: -2)  // RTLD_DEFAULT
    guard w.windowNumber > 0, let c = dlsym(any, "CGSMainConnectionID"),
          let b = dlsym(any, "CGSSetWindowBackgroundBlurRadius") else { return false }
    let conn = unsafeBitCast(c, to: CGSConnectionFn.self)()
    return unsafeBitCast(b, to: CGSBlurFn.self)(conn, UInt32(w.windowNumber), UInt32(max(0, radius))) == 0
}
