import AppKit

// Launched by macOS (Dock, `open`, the `keel` command) this is the app: no arguments.
// Any argument selects test mode, one window driven by flags:
//
//   Keel [flags] [-- nvim args...]
//   --selftest         run the built-in checks and exit
//   --cwd DIR          folder for the window (default: current directory)
//   --nvim PATH        nvim binary (default: first `nvim` in PATH)
//   --frame W,H,X,Y    window frame in points
//   --scale N          backing scale for --hidden runs (default: main screen)
//   --scroll-ms N      override vim.g.keel_scroll_ms
//   --no-smooth        override vim.g.keel_smooth
//   --no-activate      show the window without taking focus
//   --hidden           never show the window
//   --snap SEC:PATH    write a PNG of the window at SEC, plus PATH.sha
//   --dump SEC:PATH    write the editor state as JSON at SEC
//   --open SEC:PATH    open PATH at SEC, the way an open event would
//   --type SEC:TEXT    press TEXT key by key at SEC, through the real keyDown path
//   --action SEC:NAME  run an action at SEC: copy, paste, save, close, scale1 (a display change), or grow
//   --keys AT:RATE:COUNT:KEYS   send KEYS COUNT times at RATE Hz, starting at AT seconds
//   --stats PATH       write frame and flush timings as JSON on exit
//   --quit-at SEC

var opts = Options()
var argv = Array(CommandLine.arguments.dropFirst())
// Held keys must repeat (hjkl). The accent popup would swallow them.
UserDefaults.standard.register(defaults: ["ApplePressAndHoldEnabled": false])

// The debug hooks listen for these two. Until they do, a stray one must not end the app.
signal(SIGUSR1, SIG_IGN)
signal(SIGUSR2, SIG_IGN)

if argv.first == "--selftest" { exit(selfTest() ? 0 : 1) }

opts.testMode = !argv.isEmpty
var i = 0
func next() -> String {
    i += 1
    guard i < argv.count else {
        FileHandle.standardError.write("missing value for \(argv[i - 1])\n".data(using: .utf8)!)
        exit(2)
    }
    return argv[i]
}
func timed(_ s: String) -> (Double, String)? {
    let p = s.split(separator: ":", maxSplits: 1).map(String.init)
    if p.count == 2, let t = Double(p[0]) { return (t, p[1]) }
    return nil
}
while i < argv.count {
    let a = argv[i]
    switch a {
    case "--cwd": opts.cwd = next()
    case "--nvim": opts.nvimPath = next()
    case "--scale": opts.scale = Double(next()).map { CGFloat($0) }
    case "--scroll-ms": opts.scrollMs = Double(next())
    case "--no-smooth": opts.smooth = false
    case "--no-activate": opts.noActivate = true
    case "--hidden": opts.hidden = true
    case "--stats": opts.stats = next()
    case "--quit-at": opts.quitAt = Double(next())
    case "--frame":
        let p = next().split(separator: ",").compactMap { Double($0) }
        if p.count == 4 { opts.frame = CGRect(x: p[2], y: p[3], width: p[0], height: p[1]) }
    case "--snap": if let v = timed(next()) { opts.snaps.append(v) }
    case "--dump": if let v = timed(next()) { opts.dumps.append(v) }
    case "--open": if let v = timed(next()) { opts.opens.append(v) }
    case "--type": if let v = timed(next()) { opts.types.append(v) }
    case "--action": if let v = timed(next()) { opts.actions.append(v) }
    case "--keys":
        let p = next().split(separator: ":", maxSplits: 3, omittingEmptySubsequences: false).map(String.init)
        if p.count == 4, let at = Double(p[0]), let rate = Double(p[1]), let n = Int(p[2]) {
            opts.keys.append((at: at, rate: rate, count: n, keys: p[3]))
        }
    case "--":
        opts.nvimArgs = Array(argv[(i + 1)...])
        i = argv.count
    default:
        FileHandle.standardError.write("unknown flag \(a)\n".data(using: .utf8)!)
        exit(2)
    }
    i += 1
}

// Tests use the environment they were started with. The app asks the login shell once.
if opts.testMode { ShellEnv.shared.useProcessEnv() }

let app = NSApplication.shared
let delegate = AppDelegate(opts: opts)
app.delegate = delegate
app.setActivationPolicy(opts.testMode && (opts.noActivate || opts.hidden) ? .accessory : .regular)
app.run()
