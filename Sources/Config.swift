import AppKit
import CoreText

// Keel has no settings of its own. The font comes from nvim's `guifont`, the line gap
// from `linespace`, colours from the colorscheme, and the few tunables from `vim.g.keel_*`.

struct FontSpec: Equatable {
    var name: String
    var size: CGFloat
    var bold = false
    var italic = false

    // The guifont string that selects this font again.
    var guifont: String {
        var s = name + ":h" + (size == size.rounded() ? String(Int(size)) : String(format: "%.1f", Double(size)))
        if bold { s += ":b" }
        if italic { s += ":i" }
        return s
    }
}

// Used only while `guifont` is empty.
let defaultFont = FontSpec(name: "JetBrainsMono Nerd Font", size: 20)
let minFontSize: CGFloat = 6
let maxFontSize: CGFloat = 72

// "Name:h20:b,Other Name:h18" -> specs, in order. Underscores stand for spaces.
func parseGuifont(_ s: String) -> [FontSpec] {
    var out: [FontSpec] = []
    for part in s.split(separator: ",") {
        let fields = part.split(separator: ":", omittingEmptySubsequences: false)
            .map { $0.trimmingCharacters(in: .whitespaces) }
        guard let first = fields.first, !first.isEmpty else { continue }
        var spec = FontSpec(name: first.replacingOccurrences(of: "_", with: " "), size: defaultFont.size)
        for f in fields.dropFirst() {
            guard let k = f.first else { continue }
            let rest = String(f.dropFirst())
            switch k {
            case "h":
                if let v = Double(rest), v.isFinite { spec.size = min(maxFontSize, max(minFontSize, CGFloat(v))) }
            case "b": if rest.isEmpty { spec.bold = true }
            case "i": if rest.isEmpty { spec.italic = true }
            default: break
            }
        }
        out.append(spec)
    }
    return out
}

// CoreText hands back Helvetica for a name it does not know. Check that it really matched.
func fontExists(_ name: String) -> Bool {
    func norm(_ s: String) -> String { s.lowercased().filter { $0.isLetter || $0.isNumber } }
    let f = CTFontCreateWithName(name as CFString, 12, nil)
    let want = norm(name)
    let got = [CTFontCopyFamilyName(f), CTFontCopyFullName(f), CTFontCopyPostScriptName(f)].map { norm($0 as String) }
    return !want.isEmpty && got.contains(want)
}

// First installed font in `guifont`. With none, the default name at the size that was asked for.
func pickFont(_ guifont: String) -> FontSpec {
    let specs = parseGuifont(guifont)
    for s in specs where fontExists(s.name) { return s }
    var d = fontExists(defaultFont.name) ? defaultFont : FontSpec(name: "Menlo", size: defaultFont.size)
    if let first = specs.first {
        d.size = first.size
        d.bold = first.bold
        d.italic = first.italic
    }
    return d
}

// MARK: paths from outside

enum OpenTarget: Equatable {
    case folder(String)
    case file(String)
}

// Open events can come from any app. Accept only real local paths, fully resolved,
// with no control characters. The result is used as a working directory or as one
// argument to nvim, never as part of a command string.
func validateOpenURL(_ url: URL) -> OpenTarget? {
    guard url.isFileURL else { return nil }
    // realpath, not Foundation: Foundation leaves /tmp and /var unresolved.
    guard let c = realpath(url.path, nil) else { return nil }
    let p = String(cString: c)
    free(c)
    guard p.hasPrefix("/"), p.utf8.count < 4096,
          !p.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7f }) else { return nil }
    // Folders and regular files only. A FIFO or a device would hang nvim in open(2).
    var st = stat()
    guard stat(p, &st) == 0 else { return nil }
    switch st.st_mode & S_IFMT {
    case S_IFDIR: return .folder(p)
    case S_IFREG: return .file(p)
    default: return nil
    }
}

// MARK: what Keel remembers

// Between launches Keel keeps folder paths and the last theme colours. Never file
// contents, never the environment. Another process can edit the defaults file, so
// everything read back is checked again: paths through validateOpenURL, lists capped,
// colours clamped.
enum Memory {
    static let maxRecent = 10
    static let maxOpen = 32
    private static let recentKey = "recentFolders"
    private static let openKey = "openFolders"
    private static let colorsKey = "colors"
    private static let legacyKey = "lastFolder"
    // The self-test swaps in a scratch suite, so it never touches the real settings.
    static var d: UserDefaults = .standard

    static func folder(_ v: Any?) -> String? {
        guard let s = v as? String, s.hasPrefix("/"), s.utf8.count < 4096,
              case .folder(let p)? = validateOpenURL(URL(fileURLWithPath: s)) else { return nil }
        return p
    }

    // Most recent first. The folder of the window that last had focus leads.
    static func recents() -> [String] {
        var raw = Array((d.array(forKey: recentKey) ?? []).prefix(maxRecent * 2))
        if let l = d.string(forKey: legacyKey) { raw.append(l) }
        var out: [String] = []
        for v in raw {
            if let p = folder(v), !out.contains(p) { out.append(p) }
            if out.count == maxRecent { break }
        }
        return out
    }

    // The list as stored, for showing only: absolute, sane strings, no disk access.
    // Anything opened from it goes through folder() first.
    static func storedRecents() -> [String] {
        var raw = Array((d.array(forKey: recentKey) ?? []).prefix(maxRecent * 2))
        if let l = d.string(forKey: legacyKey) { raw.append(l) }
        var out: [String] = []
        for v in raw {
            guard let s = v as? String, s.hasPrefix("/"), s.utf8.count < 4096,
                  !s.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7f }), !out.contains(s) else { continue }
            out.append(s)
            if out.count == maxRecent { break }
        }
        return out
    }

    static func noteRecent(_ p: String) {
        var r = ((d.array(forKey: recentKey) as? [String]) ?? []).filter { $0 != p }
        r.insert(p, at: 0)
        d.set(Array(r.prefix(maxRecent)), forKey: recentKey)
        d.removeObject(forKey: legacyKey)
    }

    static func clearRecents() {
        d.removeObject(forKey: recentKey)
        d.removeObject(forKey: legacyKey)
    }

    // The folders open at the last quit, as windows of tabs.
    static func openGroups() -> [[String]] {
        var seen = Set<String>()
        var out: [[String]] = []
        for g in (d.array(forKey: openKey) ?? []).prefix(maxOpen) {
            var group: [String] = []
            for v in ((g as? [Any]) ?? []).prefix(maxOpen) where seen.count < maxOpen {
                if let p = folder(v), seen.insert(p).inserted { group.append(p) }
            }
            if !group.isEmpty { out.append(group) }
        }
        return out
    }

    static func setOpenGroups(_ g: [[String]]) { d.set(g, forKey: openKey) }

    static func colors() -> (bg: Int, fg: Int)? {
        guard let a = d.array(forKey: colorsKey) as? [Int], a.count == 2,
              (0...0xffffff).contains(a[0]), (0...0xffffff).contains(a[1]) else { return nil }
        return (a[0], a[1])
    }

    static func setColors(bg: Int, fg: Int) {
        guard (0...0xffffff).contains(bg), (0...0xffffff).contains(fg) else { return }
        if let c = colors(), c.bg == bg, c.fg == fg { return }
        d.set([bg, fg], forKey: colorsKey)
    }
}

// MARK: shell environment

// A Dock or hotkey launch has almost no environment: no Homebrew, no node, no keys the
// user's tools expect. One login-shell probe per app launch fills that in. The result
// lives in memory only. It is never logged and never written to disk.
final class ShellEnv {
    static let shared = ShellEnv()
    private var env: [String: String]?
    private var waiters: [([String: String]) -> Void] = []
    private var started = false
    // How long the probe took and whether it worked. Timing only; never the contents.
    private(set) var probeMs = -1.0
    private(set) var probeOK = false

    static let beginMark = "__KEEL_ENV_BEGIN__"
    static let endMark = "__KEEL_ENV_END__"

    // Main thread only.
    func whenReady(_ f: @escaping ([String: String]) -> Void) {
        if let env {
            f(env)
            return
        }
        waiters.append(f)
        if started { return }
        started = true
        DispatchQueue.global(qos: .userInitiated).async {
            let t = CFAbsoluteTimeGetCurrent()
            let probed = ShellEnv.probe()
            let ms = (CFAbsoluteTimeGetCurrent() - t) * 1000
            let e = ShellEnv.clean(probed ?? ShellEnv.fallback())
            DispatchQueue.main.async {
                self.probeMs = ms
                self.probeOK = probed != nil
                self.env = e
                let w = self.waiters
                self.waiters = []
                for f in w { f(e) }
            }
        }
    }

    // Tests skip the probe and use the environment they were started with.
    func useProcessEnv() {
        env = ShellEnv.clean(ProcessInfo.processInfo.environment)
    }

    static func loginShell() -> String {
        var shell = "/bin/zsh"
        if let pw = getpwuid(getuid()), let s = pw.pointee.pw_shell {
            let cand = String(cString: s)
            let allowed = (try? String(contentsOfFile: "/etc/shells", encoding: .utf8))?
                .split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) } ?? []
            if allowed.contains(cand), FileManager.default.isExecutableFile(atPath: cand) { shell = cand }
        }
        return shell
    }

    // Normally this takes a fraction of a second. The long limit is for the first launch:
    // if a shell startup file lives in Documents, macOS asks for folder access and holds
    // the shell until the answer. nvim would be held by the same question anyway.
    static func probe(timeout: Double = 10) -> [String: String]? {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: loginShell())
        // A fixed command. Nothing from outside is spliced into it.
        p.arguments = ["-ilc", "printf '%s\\0' \(beginMark); /usr/bin/env -0; printf '%s\\0' \(endMark)"]
        p.standardInput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        let pipe = Pipe()
        p.standardOutput = pipe
        do { try p.run() } catch { return nil }

        let lock = NSLock()
        var data = Data()
        let done = DispatchSemaphore(value: 0)
        DispatchQueue.global(qos: .userInitiated).async {
            let d = pipe.fileHandleForReading.readDataToEndOfFile()
            lock.lock()
            data = d
            lock.unlock()
            done.signal()
        }
        if done.wait(timeout: .now() + timeout) == .timedOut {
            // An interactive shell ignores a polite terminate. It has to be killed, or it
            // stays behind for good.
            kill(p.processIdentifier, SIGKILL)
            return nil
        }
        lock.lock()
        let bytes = [UInt8](data)
        lock.unlock()
        return parse(bytes)
    }

    // Reads the NUL-separated `env -0` block between the two marks. Anything the shell
    // printed before or after is ignored.
    static func parse(_ bytes: [UInt8]) -> [String: String]? {
        let parts = bytes.split(separator: 0, omittingEmptySubsequences: false).map { String(decoding: $0, as: UTF8.self) }
        guard let b = parts.firstIndex(where: { $0.hasSuffix(beginMark) }),
              let e = parts.lastIndex(of: endMark), e > b else { return nil }
        var out: [String: String] = [:]
        for entry in parts[(b + 1)..<e] {
            guard let eq = entry.firstIndex(of: "=") else { continue }
            let key = String(entry[..<eq])
            guard let first = key.unicodeScalars.first, first == "_" || (first.isASCII && first.properties.isAlphabetic),
                  key.unicodeScalars.allSatisfy({ $0 == "_" || ($0.isASCII && ($0.properties.isAlphabetic || ("0"..."9").contains($0))) })
            else { continue }
            out[key] = String(entry[entry.index(after: eq)...])
        }
        guard let path = out["PATH"], !path.isEmpty else { return nil }
        return out
    }

    static func fallback() -> [String: String] {
        var e = ProcessInfo.processInfo.environment
        e["PATH"] = "/opt/homebrew/bin:/usr/local/bin:" + (e["PATH"] ?? "/usr/bin:/bin:/usr/sbin:/sbin")
        return e
    }

    // nvim runs in a window here, not in a terminal. Drop what says otherwise.
    static func clean(_ env: [String: String]) -> [String: String] {
        var e = env
        for k in ["TERM_PROGRAM", "TERM_PROGRAM_VERSION", "TERM", "COLORTERM", "NVIM", "NVIM_LISTEN_ADDRESS",
                  "PWD", "OLDPWD", "SHLVL", "_"] {
            e[k] = nil
        }
        for k in e.keys where k.hasPrefix("REX_") || k.hasPrefix("TMUX") || k.hasPrefix("ZMX") { e[k] = nil }
        return e
    }

    static func findNvim(_ env: [String: String]) -> String? {
        var dirs = (env["PATH"] ?? "").split(separator: ":").map(String.init).filter { $0.hasPrefix("/") }
        dirs += ["/opt/homebrew/bin", "/usr/local/bin", "/usr/bin"]
        for d in dirs {
            let c = d + "/nvim"
            if FileManager.default.isExecutableFile(atPath: c) { return c }
        }
        return nil
    }
}
