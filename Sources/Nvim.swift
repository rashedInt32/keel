import Foundation

// Runs `nvim --embed` and speaks msgpack-RPC over its stdin/stdout.
final class Nvim {
    private let proc = Process()
    private let inPipe = Pipe()
    private let outPipe = Pipe()
    private let errPipe = Pipe()
    private var nextId: Int64 = 1
    private var callbacks: [Int64: (MP, MP) -> Void] = [:]
    private let writeQueue = DispatchQueue(label: "nvim.write")
    private var started = false

    var onRedraw: (([MP]) -> Void)?
    var onNotify: ((String, [MP]) -> Void)?
    // Exit status, and whether a signal ended the process.
    var onExit: ((Int32, Bool) -> Void)?
    // The last lines nvim wrote to stderr. Shown when it dies.
    private(set) var stderrTail = ""

    func start(path: String, args: [String], cwd: String?, env: [String: String]) throws {
        signal(SIGPIPE, SIG_IGN)
        proc.executableURL = URL(fileURLWithPath: path)
        // An argument array, never a shell string. File names cannot become commands.
        proc.arguments = ["--embed"] + args
        proc.standardInput = inPipe
        proc.standardOutput = outPipe
        proc.standardError = errPipe
        if let cwd { proc.currentDirectoryURL = URL(fileURLWithPath: cwd) }
        proc.environment = env
        proc.terminationHandler = { [weak self] p in
            let status = p.terminationStatus
            let signaled = p.terminationReason == .uncaughtSignal
            // A failing exit waits a moment, so the last stderr lines arrive before the report.
            let wait = status == 0 && !signaled ? 0 : 0.15
            DispatchQueue.main.asyncAfter(deadline: .now() + wait) { self?.onExit?(status, signaled) }
        }
        try proc.run()
        started = true

        errPipe.fileHandleForReading.readabilityHandler = { [weak self] fh in
            let d = fh.availableData
            if d.isEmpty {
                fh.readabilityHandler = nil
                return
            }
            let s = String(decoding: d, as: UTF8.self)
            DispatchQueue.main.async {
                guard let self else { return }
                self.stderrTail = String((self.stderrTail + s).suffix(2000))
            }
        }

        let fh = outPipe.fileHandleForReading
        let t = Thread { [weak self] in
            var buf: [UInt8] = []
            while true {
                let d = fh.availableData
                if d.isEmpty { break }
                buf.append(contentsOf: d)
                var msgs: [MP] = []
                var r = MPReader(bytes: buf, pos: 0)
                var consumed = 0
                while r.pos < buf.count {
                    // A big redraw arrives in many reads. Until all of it is here, only scan.
                    var probe = r
                    do {
                        try probe.skip()
                        msgs.append(try r.read())
                        consumed = r.pos
                    } catch MPError.needMore {
                        break
                    } catch {
                        consumed = buf.count
                        break
                    }
                }
                if consumed > 0 { buf.removeFirst(consumed) }
                if !msgs.isEmpty {
                    DispatchQueue.main.async { for m in msgs { self?.handle(m) } }
                }
            }
        }
        t.stackSize = 8 << 20
        t.start()
    }

    private func handle(_ m: MP) {
        guard let a = m.arr, let type = a.first?.int else { return }
        switch type {
        case 2:
            guard a.count >= 3, let method = a[1].str else { return }
            if method == "redraw" {
                if let events = a[2].arr { onRedraw?(events) }
            } else {
                onNotify?(method, a[2].arr ?? [])
            }
        case 1:
            guard a.count >= 4, let id = a[1].int else { return }
            if let cb = callbacks.removeValue(forKey: Int64(id)) { cb(a[2], a[3]) }
        case 0:
            // nvim asked us something. We implement no methods.
            guard a.count >= 2 else { return }
            send(.array([.int(1), a[1], .str("not supported"), .null]))
        default: break
        }
    }

    private func send(_ v: MP) {
        guard started else { return }
        var w = MPWriter()
        w.write(v)
        let data = Data(w.out)
        let fh = inPipe.fileHandleForWriting
        writeQueue.async { try? fh.write(contentsOf: data) }
    }

    func request(_ method: String, _ params: [MP], _ cb: ((MP, MP) -> Void)? = nil) {
        let id = nextId
        nextId += 1
        if let cb { callbacks[id] = cb }
        send(.array([.int(0), .int(id), .str(method), .array(params)]))
    }

    // Fire and forget. nvim runs API methods sent as notifications too.
    func notify(_ method: String, _ params: [MP]) {
        send(.array([.int(2), .str(method), .array(params)]))
    }

    func input(_ keys: String) { notify("nvim_input", [.str(keys)]) }

    var isRunning: Bool { started && proc.isRunning }
    var pid: Int32 { started ? proc.processIdentifier : 0 }
    // Asks nvim to stop, then makes sure of it. nvim handles SIGTERM on its event loop,
    // so a blocked nvim would otherwise outlive its window.
    func kill() {
        guard isRunning else { return }
        proc.terminate()
        let p = proc
        DispatchQueue.global().asyncAfter(deadline: .now() + 2) {
            if p.isRunning { Darwin.kill(p.processIdentifier, SIGKILL) }
        }
    }

    func forceKill() { if isRunning { Darwin.kill(proc.processIdentifier, SIGKILL) } }
}
