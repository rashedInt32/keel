import AppKit

// `Keel --selftest`: checks for the pure parts. No window, no nvim.
func selfTest() -> Bool {
    var failed = 0
    var ran = 0
    func check(_ name: String, _ ok: Bool) {
        ran += 1
        if !ok {
            failed += 1
            print("FAIL \(name)")
        }
    }
    func key(_ code: UInt16, _ chars: String, _ plain: String, _ mods: NSEvent.ModifierFlags = []) -> String? {
        guard let e = NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: mods, timestamp: 0, windowNumber: 0, context: nil,
            characters: chars, charactersIgnoringModifiers: plain, isARepeat: false, keyCode: code) else { return nil }
        return keyNotation(e)
    }

    // Keys. Key codes are the US layout's; only the special ones matter to the mapping.
    check("plain letter", key(0, "a", "a") == "a")
    check("shift letter", key(0, "A", "A", .shift) == "A")
    check("less-than is escaped", key(43, "<", "<", .shift) == "<lt>")
    check("escape", key(53, "\u{1b}", "\u{1b}") == "<Esc>")
    check("return", key(36, "\r", "\r") == "<CR>")
    check("shift tab", key(48, "\u{19}", "\u{19}", .shift) == "<S-Tab>")
    check("space", key(49, " ", " ") == " ")
    check("ctrl space", key(49, " ", " ", .control) == "<C-Space>")
    check("ctrl letter", key(13, "\u{17}", "w", .control) == "<C-w>")
    check("ctrl bracket", key(33, "\u{1b}", "[", .control) == "<C-[>")
    check("option is meta, not a symbol", key(33, "“", "[", .option) == "<M-[>")
    check("option letter", key(0, "å", "a", .option) == "<M-a>")
    check("option shift letter", key(0, "Å", "A", [.option, .shift]) == "<M-S-a>")
    check("cmd letter", key(1, "s", "s", .command) == "<D-s>")
    check("cmd shift bracket", key(33, "{", "{", [.command, .shift]) == "<D-{>")
    check("ctrl less-than", key(43, "<", "<", [.control, .shift]) == "<C-lt>")
    check("arrow", key(126, "\u{f700}", "\u{f700}", [.function, .numericPad]) == "<Up>")
    check("ctrl arrow", key(124, "\u{f703}", "\u{f703}", [.control, .function]) == "<C-Right>")
    check("typed text escapes only <", inputText("a<b>|\\") == "a<lt>b>|\\")

    // guifont
    let g = parseGuifont("JetBrainsMono_Nerd_Font:h18.5:b, Menlo:h14:i:w3")
    check("guifont count", g.count == 2)
    check("guifont underscores", g.first?.name == "JetBrainsMono Nerd Font")
    check("guifont size", g.first?.size == 18.5)
    check("guifont bold", g.first?.bold == true && g.first?.italic == false)
    check("guifont second", g.last == FontSpec(name: "Menlo", size: 14, bold: false, italic: true))
    check("guifont size is clamped", parseGuifont("Menlo:h900").first?.size == maxFontSize)
    check("guifont junk size keeps default", parseGuifont("Menlo:hx").first?.size == defaultFont.size)
    check("guifont empty", parseGuifont("").isEmpty)
    check("guifont round trip", parseGuifont(FontSpec(name: "Menlo", size: 15, bold: true).guifont).first == FontSpec(name: "Menlo", size: 15, bold: true))
    check("known font exists", fontExists("Menlo"))
    check("unknown font is not Helvetica", !fontExists("No Such Font 12345"))
    check("unknown font falls back, size kept", pickFont("No Such Font 12345:h17").size == 17 && fontExists(pickFont("No Such Font 12345:h17").name))
    check("first installed font wins", pickFont("No Such Font 12345:h17,Menlo:h13") == FontSpec(name: "Menlo", size: 13))

    // msgpack
    func roundTrip(_ v: MP) -> MP? {
        var w = MPWriter()
        w.write(v)
        var r = MPReader(bytes: w.out, pos: 0)
        return try? r.read()
    }
    check("msgpack string", roundTrip(.str("héllo ✓"))?.str == "héllo ✓")
    check("msgpack negative", roundTrip(.int(-70000))?.int == -70000)
    check("msgpack big", roundTrip(.int(5_000_000_000))?.int == 5_000_000_000)
    check("msgpack nested", roundTrip(.array([.int(1), .map([(.str("k"), .bool(true))])]))?.arr?[1].dict["k"]?.bool == true)
    var short = MPReader(bytes: [0x92, 0x01], pos: 0)
    var needMore = false
    do { _ = try short.read() } catch MPError.needMore { needMore = true } catch {}
    check("msgpack truncated input waits", needMore)
    // An array header that claims four billion items, with nothing behind it.
    var hostile = MPReader(bytes: [0xdd, 0xff, 0xff, 0xff, 0xff], pos: 0)
    var survived = false
    do { _ = try hostile.read() } catch { survived = true }
    check("msgpack huge length does not allocate", survived)
    // skip() must land exactly where read() does, and wait on a value cut short.
    var big = MPWriter()
    big.write(.array([.int(2), .str("redraw"), .array([.array([.str("grid_line"), .map([(.str("k"), .double(1.5))]),
        .bin([1, 2, 3]), .ext(3, [0, 1]), .int(-70000), .int(5_000_000_000), .str(String(repeating: "x", count: 300))])])]))
    var sk = MPReader(bytes: big.out, pos: 0)
    check("msgpack skip walks a whole value", (try? sk.skip()) != nil && sk.pos == big.out.count)
    var cut = MPReader(bytes: Array(big.out.dropLast(5)), pos: 0)
    var skipWaits = false
    do { try cut.skip() } catch MPError.needMore { skipWaits = true } catch {}
    check("msgpack skip waits on a cut value", skipWaits)
    var hostileSkip = MPReader(bytes: [0xdd, 0xff, 0xff, 0xff, 0xff], pos: 0)
    var skipSurvived = false
    do { try hostileSkip.skip() } catch MPError.needMore { skipSurvived = true } catch {}
    check("msgpack skip survives a huge length", skipSurvived)

    // model
    let m = Model()
    m.apply("grid_resize", [.int(2), .int(6), .int(2)])
    m.apply("grid_line", [.int(2), .int(0), .int(0), .array([
        .array([.str("a"), .int(0)]), .array([.str("漢")]), .array([.str("")]), .array([.str("b"), .int(0), .int(2)]),
    ])])
    let row = m.grids[2]?.cells[0].map { $0.text } ?? []
    check("wide char keeps its empty cell", row == ["a", "漢", "", "b", "b", " "])
    m.apply("grid_resize", [.int(3), .int(999_999), .int(999_999)])
    check("absurd grid size is refused", m.grids[3] == nil)
    m.apply("grid_line", [.int(2), .int(9), .int(0), .array([.array([.str("x")])])])
    m.apply("grid_scroll", [.int(2), .int(1), .int(0), .int(4), .int(1), .int(1)])
    check("out-of-range rows and regions are ignored", m.grids[2]?.cells[0][0].text == "a")
    m.apply("grid_scroll", [.int(2), .int(0), .int(2), .int(0), .int(6), .int(Int64.min)])
    m.apply("grid_line", [.int(2), .int(1), .int(0), .array([.array([.str("z"), .int(0), .int(Int64.max)])])])
    check("huge scroll and repeat counts are survived", m.grids[2]?.cells[1].map { $0.text } == ["z", "z", "z", "z", "z", "z"])
    check("NaN and huge doubles are not integers", MP.double(.nan).int == nil && MP.double(1e300).int == nil && MP.double(3.9).int == 3)
    m.apply("option_set", [.str("guifont"), .str("Menlo:h14")])
    check("option_set is recorded", m.options["guifont"]?.str == "Menlo:h14" && m.optionsDirty)
    m.apply("mode_change", [.str("visual"), .int(1)])
    check("mode name", m.modeName == "visual")

    // paths from outside
    let tmp = NSTemporaryDirectory()
    check("folder is a folder", validateOpenURL(URL(fileURLWithPath: tmp)) != nil)
    if case .folder? = validateOpenURL(URL(fileURLWithPath: "/usr/bin")) {} else { check("folder kind", false) }
    if case .file? = validateOpenURL(URL(fileURLWithPath: "/bin/sh")) {} else { check("file kind", false) }
    check("missing path is refused", validateOpenURL(URL(fileURLWithPath: "/no/such/place-keel")) == nil)
    check("a device is not a file", validateOpenURL(URL(fileURLWithPath: "/dev/null")) == nil)
    let fifo = tmp + "keel-selftest-fifo"
    unlink(fifo)
    mkfifo(fifo, 0o600)
    check("a FIFO is not a file", validateOpenURL(URL(fileURLWithPath: fifo)) == nil)
    unlink(fifo)
    check("web url is refused", validateOpenURL(URL(string: "https://example.com/x")!) == nil)
    check("dot segments are resolved", validateOpenURL(URL(fileURLWithPath: "/usr/bin/../bin")) == .folder("/usr/bin"))
    check("symlinks are resolved", validateOpenURL(URL(fileURLWithPath: "/tmp")) == .folder("/private/tmp"))
    let odd = tmp + "keel-selftest\nx"
    FileManager.default.createFile(atPath: odd, contents: Data())
    check("control characters are refused", validateOpenURL(URL(fileURLWithPath: odd)) == nil)
    try? FileManager.default.removeItem(atPath: odd)

    // shell environment
    func bytes(_ s: String) -> [UInt8] { Array(s.utf8) }
    let good = bytes("motd noise\n\(ShellEnv.beginMark)\0PATH=/a:/b\0MULTI=line1\nline2\0EMPTY=\0bad key=1\0=x\0\(ShellEnv.endMark)\0trailing")
    let env = ShellEnv.parse(good)
    check("env PATH", env?["PATH"] == "/a:/b")
    check("env value with newline", env?["MULTI"] == "line1\nline2")
    check("env empty value", env?["EMPTY"] == "")
    check("env bad keys dropped", env?.count == 3)
    check("env without marks is refused", ShellEnv.parse(bytes("PATH=/a\0")) == nil)
    check("env without PATH is refused", ShellEnv.parse(bytes("\(ShellEnv.beginMark)\0A=1\0\(ShellEnv.endMark)\0")) == nil)
    let cleaned = ShellEnv.clean(["PATH": "/a", "TERM": "xterm", "REX_BLOCK": "b", "TMUX_PANE": "1", "HOME": "/h", "NVIM": "s"])
    check("terminal variables are dropped", cleaned == ["PATH": "/a", "HOME": "/h"])
    check("nvim is found on PATH", ShellEnv.findNvim(["PATH": "/nowhere"]) != nil)

    // What Keel remembers is read back as untrusted: another process can write it.
    let suite = "io.github.rashedint32.keel.selftest"
    let scratch = UserDefaults(suiteName: suite)!
    scratch.removePersistentDomain(forName: suite)
    let real = Memory.d
    Memory.d = scratch
    scratch.set(["relative/path", "/dev/null", "/usr/bin/../bin", odd, tmp, 42, "/usr/bin"], forKey: "recentFolders")
    let rec = Memory.recents()
    check("memory: only real folders come back, resolved and once", rec == ["/usr/bin", Memory.folder(tmp) ?? "?"])
    scratch.set(Array(repeating: ["/usr/bin", "/usr/lib"], count: 500) + [["/bin"]] + [[7]], forKey: "openFolders")
    check("memory: open folders are deduplicated and capped", Memory.openGroups() == [["/usr/bin", "/usr/lib"]])
    scratch.set([0x1000000, -1], forKey: "colors")
    check("memory: colours out of range are refused", Memory.colors() == nil)
    Memory.setColors(bg: 0x011627, fg: 0xd6deeb)
    check("memory: colours round trip", Memory.colors().map { $0.bg == 0x011627 && $0.fg == 0xd6deeb } == true)
    Memory.noteRecent("/usr/lib")
    check("memory: the newest folder leads", Memory.recents().first == "/usr/lib")
    Memory.clearRecents()
    check("memory: clear empties the list", Memory.recents().isEmpty)
    Memory.d = real
    scratch.removePersistentDomain(forName: suite)

    print(failed == 0 ? "selftest ok (\(ran) checks)" : "selftest FAILED (\(failed) of \(ran))")
    return failed == 0
}
