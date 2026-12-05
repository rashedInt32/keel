import AppKit

let specialKeys: [UInt16: String] = [
    36: "CR", 76: "CR", 48: "Tab", 51: "BS", 53: "Esc", 117: "Del", 114: "Insert", 123: "Left", 124: "Right",
    125: "Down", 126: "Up", 115: "Home", 119: "End", 116: "PageUp", 121: "PageDown", 49: "Space", 122: "F1",
    120: "F2", 99: "F3", 118: "F4", 96: "F5", 97: "F6", 98: "F7", 100: "F8", 101: "F9", 109: "F10", 103: "F11",
    111: "F12",
]

// One key press in nvim's notation. Option is always Meta here: it never types a symbol.
func keyNotation(_ e: NSEvent) -> String? {
    let m = e.modifierFlags.intersection(.deviceIndependentFlagsMask)
    let ctrl = m.contains(.control), opt = m.contains(.option), cmd = m.contains(.command), shift = m.contains(.shift)
    if let name = specialKeys[e.keyCode] {
        if name == "Space" && !ctrl && !opt && !cmd { return " " }
        if !ctrl && !opt && !cmd && !shift { return "<" + name + ">" }
        var s = "<"
        if shift { s += "S-" }
        if ctrl { s += "C-" }
        if opt { s += "M-" }
        if cmd { s += "D-" }
        return s + name + ">"
    }
    if ctrl || opt || cmd {
        guard var ch = e.charactersIgnoringModifiers, !ch.isEmpty else { return nil }
        var s = "<"
        if ctrl { s += "C-" }
        if opt { s += "M-" }
        if cmd { s += "D-" }
        if shift, ch.count == 1, ch.lowercased() != ch.uppercased() {
            s += "S-"
            ch = ch.lowercased()
        }
        if ch == "<" { ch = "lt" }
        return s + ch + ">"
    }
    guard let ch = e.characters, !ch.isEmpty else { return nil }
    return ch == "<" ? "<lt>" : ch
}

// Typed text for nvim_input. Only "<" has a meaning there.
func inputText(_ s: String) -> String { s.replacingOccurrences(of: "<", with: "<lt>") }

func mouseModifiers(_ e: NSEvent) -> String {
    let m = e.modifierFlags.intersection(.deviceIndependentFlagsMask)
    var s = ""
    if m.contains(.shift) { s += "S" }
    if m.contains(.control) { s += "C" }
    if m.contains(.option) { s += "A" }
    if m.contains(.command) { s += "D" }
    return s
}

// macOS text input: input methods, dead keys and the emoji picker all arrive here.
extension EditorView: NSTextInputClient {
    func insertText(_ string: Any, replacementRange: NSRange) {
        let s = (string as? String) ?? (string as? NSAttributedString)?.string ?? ""
        marked = ""
        showMarked()
        if !s.isEmpty { nvim.input(inputText(s)) }
    }

    func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
        marked = (string as? String) ?? (string as? NSAttributedString)?.string ?? ""
        showMarked()
    }

    func unmarkText() {
        marked = ""
        showMarked()
    }

    func selectedRange() -> NSRange { NSRange(location: 0, length: 0) }

    func markedRange() -> NSRange {
        marked.isEmpty ? NSRange(location: NSNotFound, length: 0) : NSRange(location: 0, length: marked.utf16.count)
    }

    func hasMarkedText() -> Bool { !marked.isEmpty }

    func attributedSubstring(forProposedRange range: NSRange, actualRange: NSRangePointer?) -> NSAttributedString? { nil }

    func validAttributesForMarkedText() -> [NSAttributedString.Key] { [] }

    // Where the candidate window should sit: at the cursor.
    func firstRect(forCharacterRange range: NSRange, actualRange: NSRangePointer?) -> NSRect {
        guard let w = window else { return .zero }
        return w.convertToScreen(convert(cursorRect, to: nil))
    }

    func characterIndex(for point: NSPoint) -> Int { 0 }

    override func doCommand(by selector: Selector) {
        // The input system did not want this key. Hand it to nvim as it was pressed.
        if let e = curEvent, let k = keyNotation(e) { nvim.input(k) }
    }
}
