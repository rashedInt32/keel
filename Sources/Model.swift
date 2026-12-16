import Foundation

struct HL: Equatable {
    var fg: Int? = nil
    var bg: Int? = nil
    var sp: Int? = nil
    var reverse = false
    var italic = false
    var bold = false
    var underline = false
    var undercurl = false
    var strike = false
    var blend = 0  // 0 to 100: how much of a float's background lets through
}

struct Cell {
    var text: String
    var hl: Int
}

let blankCell = Cell(text: " ", hl: 0)

final class Grid {
    enum Kind { case none, window, float, message }

    let id: Int
    var cols = 0
    var rows = 0
    var cells: [[Cell]] = []
    var dirtyRows = Set<Int>()
    var fullCheck = true
    var scrollDelta = 0
    var mTop = 0
    var mBottom = 0
    var kind: Kind = .none
    var posRow = 0
    var posCol = 0
    var z = 0
    var hidden = false

    init(id: Int) { self.id = id }

    func resize(cols c: Int, rows r: Int) {
        var n = [[Cell]](repeating: [Cell](repeating: blankCell, count: c), count: r)
        for y in 0..<min(r, rows) {
            for x in 0..<min(c, cols) { n[y][x] = cells[y][x] }
        }
        cells = n
        cols = c
        rows = r
        fullCheck = true
    }

    func clear() {
        cells = [[Cell]](repeating: [Cell](repeating: blankCell, count: cols), count: rows)
        fullCheck = true
    }
}

// The editor state, built from nvim's redraw events.
final class Model {
    var hls: [Int: HL] = [:]
    var defFg = 0xd6deeb
    var defBg = 0x011627
    var defSp = 0xff5874
    var epoch = 0
    var grids: [Int: Grid] = [:]
    var touched = Set<Int>()
    var removed: [Int] = []
    var curGrid = 1
    var curRow = 0
    var curCol = 0
    var modes: [[String: MP]] = []
    var modeIdx = 0
    var modeName = "normal"
    var busy = false
    // UI options nvim reports: guifont, linespace and friends. They arrive on attach
    // and again whenever the user's config changes one.
    var options: [String: MP] = [:]
    var optionsDirty = false
    var onFlush: (() -> Void)?
    // Debug only: how many of each redraw event arrived. Nil unless switched on.
    var counts: [String: Int]? = nil

    private func grid(_ id: Int) -> Grid {
        if let g = grids[id] { return g }
        let g = Grid(id: id)
        if id == 1 { g.kind = .window; g.z = 0 }
        grids[id] = g
        return g
    }

    func touchAll() {
        for (id, g) in grids { g.fullCheck = true; touched.insert(id) }
    }

    func handleRedraw(_ events: [MP]) {
        for ev in events {
            guard let a = ev.arr, a.count >= 1, let name = a[0].str else { continue }
            if a.count == 1 { apply(name, []); continue }
            for i in 1..<a.count {
                guard let args = a[i].arr else { continue }
                apply(name, args)
            }
        }
    }

    func apply(_ name: String, _ args: [MP]) {
        if counts != nil { counts![name, default: 0] += 1 }
        switch name {
        case "grid_line":
            guard args.count >= 4, let gid = args[0].int, let row = args[1].int, var col = args[2].int,
                  let cells = args[3].arr, let g = grids[gid], row >= 0, row < g.rows else { return }
            var hl = 0
            for c in cells {
                guard let ca = c.arr, let text = ca.first?.str else { continue }
                if ca.count > 1, let h = ca[1].int { hl = h }
                // A repeat count never needs to exceed the row.
                var rep = min(g.cols, ca.count > 2 ? (ca[2].int ?? 1) : 1)
                let cell = Cell(text: text, hl: hl)
                while rep > 0 {
                    if col >= 0 && col < g.cols { g.cells[row][col] = cell }
                    col += 1
                    rep -= 1
                }
            }
            g.dirtyRows.insert(row)
            touched.insert(gid)

        case "grid_scroll":
            guard args.count >= 6, let gid = args[0].int, let top = args[1].int, let bot = args[2].int,
                  let left = args[3].int, let right = args[4].int, let n = args[5].int, let g = grids[gid] else { return }
            guard top >= 0, bot <= g.rows, left >= 0, right <= g.cols, top <= bot, left <= right,
                  n >= -g.rows, n <= g.rows else { return }
            func copy(_ from: Int, _ to: Int) {
                if left == 0 && right == g.cols { g.cells[to] = g.cells[from] }
                else { for c in left..<right { g.cells[to][c] = g.cells[from][c] } }
            }
            if n > 0 {
                var r = top
                while r < bot - n { copy(r + n, r); r += 1 }
            } else if n < 0 {
                var r = bot - 1
                while r >= top - n { copy(r + n, r); r -= 1 }
            }
            g.fullCheck = true
            touched.insert(gid)

        case "grid_resize":
            guard args.count >= 3, let gid = args[0].int, let w = args[1].int, let h = args[2].int,
                  w > 0, h > 0, w <= 4000, h <= 2000 else { return }
            let g = grid(gid)
            if g.cols != w || g.rows != h { g.resize(cols: w, rows: h) }
            touched.insert(gid)

        case "grid_clear":
            guard let gid = args.first?.int, let g = grids[gid] else { return }
            g.clear()
            touched.insert(gid)

        case "grid_destroy":
            guard let gid = args.first?.int else { return }
            grids[gid] = nil
            touched.remove(gid)
            removed.append(gid)

        case "grid_cursor_goto":
            guard args.count >= 3, let gid = args[0].int, let r = args[1].int, let c = args[2].int else { return }
            curGrid = gid
            curRow = r
            curCol = c

        case "win_pos":
            guard args.count >= 6, let gid = args[0].int, let r = args[2].int, let c = args[3].int else { return }
            let g = grid(gid)
            g.kind = .window
            g.posRow = r
            g.posCol = c
            g.z = 1
            g.hidden = false
            touched.insert(gid)

        case "win_float_pos":
            guard args.count >= 6, let gid = args[0].int else { return }
            let g = grid(gid)
            g.kind = .float
            g.hidden = false
            if args.count >= 11, let sr = args[9].int, let sc = args[10].int {
                g.posRow = sr
                g.posCol = sc
                g.z = 100 + (args[8].int ?? 0)
            } else {
                let ag = args[3].int.flatMap { grids[$0] }
                g.posRow = (ag?.posRow ?? 0) + (args[4].int ?? 0)
                g.posCol = (ag?.posCol ?? 0) + (args[5].int ?? 0)
                g.z = 100
            }
            touched.insert(gid)

        case "msg_set_pos":
            guard args.count >= 2, let gid = args[0].int, gid > 1, let r = args[1].int else { return }
            let g = grid(gid)
            g.kind = .message
            g.posRow = r
            g.posCol = 0
            g.z = 400
            g.hidden = false
            touched.insert(gid)

        case "win_hide":
            guard let gid = args.first?.int, let g = grids[gid] else { return }
            g.hidden = true
            touched.insert(gid)

        case "win_close":
            guard let gid = args.first?.int, let g = grids[gid] else { return }
            g.kind = .none
            touched.insert(gid)

        case "win_viewport":
            guard args.count >= 8, let gid = args[0].int, let d = args[7].int, let g = grids[gid] else { return }
            if d != 0 {
                g.scrollDelta += d
                touched.insert(gid)
            }

        case "win_viewport_margins":
            guard args.count >= 4, let gid = args[0].int, let t = args[2].int, let b = args[3].int,
                  t >= 0, b >= 0 else { return }
            let g = grid(gid)
            if g.mTop != t || g.mBottom != b {
                g.mTop = t
                g.mBottom = b
                g.fullCheck = true
                touched.insert(gid)
            }

        case "default_colors_set":
            guard args.count >= 3 else { return }
            if let v = args[0].int, v >= 0 { defFg = v }
            if let v = args[1].int, v >= 0 { defBg = v }
            if let v = args[2].int, v >= 0 { defSp = v }
            epoch += 1
            touchAll()

        case "hl_attr_define":
            guard args.count >= 2, let id = args[0].int else { return }
            let d = args[1].dict
            var h = HL()
            h.fg = d["foreground"]?.int
            h.bg = d["background"]?.int
            h.sp = d["special"]?.int
            h.reverse = d["reverse"]?.bool ?? false
            h.italic = d["italic"]?.bool ?? false
            h.bold = d["bold"]?.bool ?? false
            h.underline = (d["underline"]?.bool ?? false) || (d["underdouble"]?.bool ?? false)
                || (d["underdotted"]?.bool ?? false) || (d["underdashed"]?.bool ?? false)
            h.undercurl = d["undercurl"]?.bool ?? false
            h.strike = d["strikethrough"]?.bool ?? false
            h.blend = min(100, max(0, d["blend"]?.int ?? 0))
            if let old = hls[id], old != h {
                // A rendered row may use this id. Force every row to be checked again.
                epoch += 1
                touchAll()
            }
            hls[id] = h

        case "mode_info_set":
            guard args.count >= 2, let list = args[1].arr else { return }
            modes = list.map { $0.dict }

        case "mode_change":
            guard args.count >= 2, let i = args[1].int else { return }
            modeIdx = i
            modeName = args[0].str ?? ""

        case "option_set":
            guard args.count >= 2, let key = args[0].str else { return }
            options[key] = args[1]
            optionsDirty = true

        case "busy_start": busy = true
        case "busy_stop": busy = false
        case "flush": onFlush?()
        default: break
        }
    }
}
