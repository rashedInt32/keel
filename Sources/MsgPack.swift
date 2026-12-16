import Foundation

// Minimal msgpack: just what nvim's RPC needs.
enum MP {
    case null
    case bool(Bool)
    case int(Int64)
    case double(Double)
    case str(String)
    case bin([UInt8])
    case array([MP])
    case map([(MP, MP)])
    case ext(Int8, [UInt8])

    var int: Int? {
        switch self {
        case .int(let v): return Int(v)
        case .double(let d): return Int(exactly: d.rounded(.towardZero))  // nil for NaN, infinity, out of range
        case .bool(let b): return b ? 1 : 0
        case .ext(_, let bytes):
            // nvim handles (window, buffer, tabpage) are an ext wrapping a msgpack int.
            var r = MPReader(bytes: bytes, pos: 0)
            if let v = try? r.read(), case .int(let i) = v { return Int(i) }
            return nil
        default: return nil
        }
    }
    var str: String? { if case .str(let s) = self { return s }; return nil }
    var arr: [MP]? { if case .array(let a) = self { return a }; return nil }
    var bool: Bool? {
        switch self {
        case .bool(let b): return b
        case .int(let i): return i != 0
        default: return nil
        }
    }
    var dict: [String: MP] {
        var d: [String: MP] = [:]
        if case .map(let m) = self { for (k, v) in m { if let ks = k.str { d[ks] = v } } }
        return d
    }
}

enum MPError: Error { case needMore, invalid }

struct MPReader {
    let bytes: [UInt8]
    var pos: Int

    private mutating func u8() throws -> UInt8 {
        guard pos < bytes.count else { throw MPError.needMore }
        defer { pos += 1 }
        return bytes[pos]
    }
    private mutating func be(_ n: Int) throws -> UInt64 {
        guard pos + n <= bytes.count else { throw MPError.needMore }
        var v: UInt64 = 0
        for i in 0..<n { v = (v << 8) | UInt64(bytes[pos + i]) }
        pos += n
        return v
    }
    private mutating func take(_ n: Int) throws -> [UInt8] {
        guard pos + n <= bytes.count else { throw MPError.needMore }
        defer { pos += n }
        return Array(bytes[pos..<pos + n])
    }
    private mutating func readStr(_ n: Int) throws -> MP {
        guard pos + n <= bytes.count else { throw MPError.needMore }
        defer { pos += n }
        return .str(String(decoding: bytes[pos..<pos + n], as: UTF8.self))
    }
    private mutating func readArray(_ n: Int) throws -> MP {
        var a: [MP] = []
        // The length comes off the wire. Never reserve more than the bytes left could hold.
        a.reserveCapacity(min(n, bytes.count - pos))
        for _ in 0..<n { a.append(try read()) }
        return .array(a)
    }
    private mutating func readMap(_ n: Int) throws -> MP {
        var m: [(MP, MP)] = []
        m.reserveCapacity(min(n, bytes.count - pos))
        for _ in 0..<n { let k = try read(); let v = try read(); m.append((k, v)) }
        return .map(m)
    }
    private mutating func readExt(_ n: Int) throws -> MP {
        let t = Int8(bitPattern: try u8())
        return .ext(t, try take(n))
    }

    private mutating func advance(_ n: Int) throws {
        guard n <= bytes.count - pos else { throw MPError.needMore }
        pos += n
    }

    // Walks one value without building it, so a message that is still arriving costs a
    // quick scan instead of a full parse each time more bytes come in. Iterative: a
    // deeply nested value cannot run the stack out.
    mutating func skip() throws {
        var left = 1
        while left > 0 {
            left -= 1
            let b = try u8()
            switch b {
            case 0x00...0x7f, 0xc0, 0xc2, 0xc3, 0xe0...0xff: break
            case 0x80...0x8f: left += 2 * Int(b & 0x0f)
            case 0x90...0x9f: left += Int(b & 0x0f)
            case 0xa0...0xbf: try advance(Int(b & 0x1f))
            case 0xc4, 0xd9: try advance(Int(try be(1)))
            case 0xc5, 0xda: try advance(Int(try be(2)))
            case 0xc6, 0xdb: try advance(Int(try be(4)))
            case 0xc7: try advance(Int(try be(1)) + 1)
            case 0xc8: try advance(Int(try be(2)) + 1)
            case 0xc9: try advance(Int(try be(4)) + 1)
            case 0xca, 0xce, 0xd2: try advance(4)
            case 0xcb, 0xcf, 0xd3: try advance(8)
            case 0xcc, 0xd0: try advance(1)
            case 0xcd, 0xd1: try advance(2)
            case 0xd4: try advance(2)
            case 0xd5: try advance(3)
            case 0xd6: try advance(5)
            case 0xd7: try advance(9)
            case 0xd8: try advance(17)
            case 0xdc: left += Int(try be(2))
            case 0xdd: left += Int(try be(4))
            case 0xde: left += 2 * Int(try be(2))
            case 0xdf: left += 2 * Int(try be(4))
            default: throw MPError.invalid
            }
        }
    }

    mutating func read() throws -> MP {
        let b = try u8()
        switch b {
        case 0x00...0x7f: return .int(Int64(b))
        case 0x80...0x8f: return try readMap(Int(b & 0x0f))
        case 0x90...0x9f: return try readArray(Int(b & 0x0f))
        case 0xa0...0xbf: return try readStr(Int(b & 0x1f))
        case 0xc0: return .null
        case 0xc2: return .bool(false)
        case 0xc3: return .bool(true)
        case 0xc4: return .bin(try take(Int(try be(1))))
        case 0xc5: return .bin(try take(Int(try be(2))))
        case 0xc6: return .bin(try take(Int(try be(4))))
        case 0xc7: return try readExt(Int(try be(1)))
        case 0xc8: return try readExt(Int(try be(2)))
        case 0xc9: return try readExt(Int(try be(4)))
        case 0xca: return .double(Double(Float(bitPattern: UInt32(try be(4)))))
        case 0xcb: return .double(Double(bitPattern: try be(8)))
        case 0xcc: return .int(Int64(try be(1)))
        case 0xcd: return .int(Int64(try be(2)))
        case 0xce: return .int(Int64(try be(4)))
        case 0xcf: return .int(Int64(truncatingIfNeeded: try be(8)))
        case 0xd0: return .int(Int64(Int8(bitPattern: UInt8(try be(1)))))
        case 0xd1: return .int(Int64(Int16(bitPattern: UInt16(try be(2)))))
        case 0xd2: return .int(Int64(Int32(bitPattern: UInt32(try be(4)))))
        case 0xd3: return .int(Int64(bitPattern: try be(8)))
        case 0xd4: return try readExt(1)
        case 0xd5: return try readExt(2)
        case 0xd6: return try readExt(4)
        case 0xd7: return try readExt(8)
        case 0xd8: return try readExt(16)
        case 0xd9: return try readStr(Int(try be(1)))
        case 0xda: return try readStr(Int(try be(2)))
        case 0xdb: return try readStr(Int(try be(4)))
        case 0xdc: return try readArray(Int(try be(2)))
        case 0xdd: return try readArray(Int(try be(4)))
        case 0xde: return try readMap(Int(try be(2)))
        case 0xdf: return try readMap(Int(try be(4)))
        case 0xe0...0xff: return .int(Int64(Int8(bitPattern: b)))
        default: throw MPError.invalid
        }
    }
}

struct MPWriter {
    var out: [UInt8] = []

    private mutating func be(_ v: UInt64, _ n: Int) {
        for i in stride(from: n - 1, through: 0, by: -1) { out.append(UInt8((v >> (UInt64(i) * 8)) & 0xff)) }
    }

    mutating func write(_ v: MP) {
        switch v {
        case .null: out.append(0xc0)
        case .bool(let b): out.append(b ? 0xc3 : 0xc2)
        case .int(let i):
            if i >= 0 {
                if i < 128 { out.append(UInt8(i)) }
                else if i <= 0xff { out.append(0xcc); be(UInt64(i), 1) }
                else if i <= 0xffff { out.append(0xcd); be(UInt64(i), 2) }
                else if i <= 0xffff_ffff { out.append(0xce); be(UInt64(i), 4) }
                else { out.append(0xcf); be(UInt64(i), 8) }
            } else {
                if i >= -32 { out.append(UInt8(bitPattern: Int8(i))) }
                else if i >= -128 { out.append(0xd0); be(UInt64(bitPattern: i), 1) }
                else if i >= -32768 { out.append(0xd1); be(UInt64(bitPattern: i), 2) }
                else if i >= Int64(Int32.min) { out.append(0xd2); be(UInt64(bitPattern: i), 4) }
                else { out.append(0xd3); be(UInt64(bitPattern: i), 8) }
            }
        case .double(let d): out.append(0xcb); be(d.bitPattern, 8)
        case .str(let s):
            let u = Array(s.utf8)
            if u.count < 32 { out.append(0xa0 | UInt8(u.count)) }
            else if u.count < 256 { out.append(0xd9); be(UInt64(u.count), 1) }
            else if u.count < 65536 { out.append(0xda); be(UInt64(u.count), 2) }
            else { out.append(0xdb); be(UInt64(u.count), 4) }
            out.append(contentsOf: u)
        case .bin(let b):
            if b.count < 256 { out.append(0xc4); be(UInt64(b.count), 1) }
            else if b.count < 65536 { out.append(0xc5); be(UInt64(b.count), 2) }
            else { out.append(0xc6); be(UInt64(b.count), 4) }
            out.append(contentsOf: b)
        case .array(let a):
            if a.count < 16 { out.append(0x90 | UInt8(a.count)) }
            else if a.count < 65536 { out.append(0xdc); be(UInt64(a.count), 2) }
            else { out.append(0xdd); be(UInt64(a.count), 4) }
            for x in a { write(x) }
        case .map(let m):
            if m.count < 16 { out.append(0x80 | UInt8(m.count)) }
            else if m.count < 65536 { out.append(0xde); be(UInt64(m.count), 2) }
            else { out.append(0xdf); be(UInt64(m.count), 4) }
            for (k, x) in m { write(k); write(x) }
        case .ext(let t, let b):
            out.append(0xc7); be(UInt64(b.count), 1); out.append(UInt8(bitPattern: t)); out.append(contentsOf: b)
        }
    }
}
