import Darwin
import Foundation

/// Left in a program's environment by the agent that started it. It stays after the agent has gone.
public struct AgentMark: Hashable, Sendable {
    public let agent: String
    public let session: String?

    public init(agent: String, session: String?) {
        self.agent = agent
        self.session = session
    }
}

public struct Proc: Identifiable, Hashable, Sendable {
    /// Where a program is, and what follows from that. Hundreds of them are asked for these at every look, so it's worked out once.
    struct Place: Hashable, Sendable {
        let path: String
        let name: String
        /// What people would call it.
        let title: String
        let bundle: String?

        init(_ path: String) {
            self.path = path
            name = (path as NSString).lastPathComponent
            title = AppUsage.programName(path)
            bundle = AppUsage.bundle(path)
        }
    }

    public let pid: pid_t
    public internal(set) var parent: pid_t
    /// Together with the pid this names one program for good: macOS reuses pids.
    public let started: Date
    let place: Place
    public let arguments: [String]
    public let folder: String?
    public let mark: AgentMark?
    public let memory: Int64
    /// Processor time used so far, in seconds.
    public let cpu: Double
    /// What the programs it started had used by the time they ended.
    public let childCPU: Double
    /// Processor use since the last look. 1 is one core, all of the time.
    public var load = 0.0
    /// Used the processor since the last look.
    public var isBusy = false
    /// The terminal it runs in, such as "/dev/ttys003".
    public let terminal: String?
    /// Some programs give themselves another name in their first seconds.
    let isSettled: Bool

    public var id: String { "\(pid)@\(Int(started.timeIntervalSince1970 * 1000))" }
    public var path: String { place.path }
    public var name: String { place.name }
    /// The app it's a part of.
    public var bundle: String? { place.bundle }
    public var hasTerminal: Bool { terminal != nil }

    public init(pid: pid_t, parent: pid_t, started: Date, path: String, arguments: [String] = [], folder: String? = nil,
                mark: AgentMark? = nil, memory: Int64 = 0, cpu: Double = 0, childCPU: Double = 0, terminal: String? = nil) {
        self.init(pid: pid, parent: parent, started: started, place: Place(path), arguments: arguments, folder: folder, mark: mark, memory: memory, cpu: cpu, childCPU: childCPU, terminal: terminal, isSettled: true)
    }

    init(pid: pid_t, parent: pid_t, started: Date, place: Place, arguments: [String], folder: String?, mark: AgentMark?, memory: Int64, cpu: Double, childCPU: Double, terminal: String?, isSettled: Bool) {
        self.pid = pid
        self.parent = parent
        self.started = started
        self.place = place
        self.arguments = arguments
        self.folder = folder
        self.mark = mark
        self.memory = memory
        self.cpu = cpu
        self.childCPU = childCPU
        self.terminal = terminal
        self.isSettled = isSettled
    }
}

/// Every program the user has running, read in one go.
public struct ProcessTable: Sendable {
    public let all: [pid_t: Proc]
    /// Counted in the time the Mac has been awake, so changing the clock makes nobody seem busy.
    public let taken: TimeInterval
    private let children: [pid_t: [pid_t]]

    public init(_ list: [Proc], taken: TimeInterval = Uptime.now) {
        self.taken = taken
        all = Dictionary(list.map { ($0.pid, $0) }, uniquingKeysWith: { a, _ in a })
        children = Dictionary(grouping: list, by: \.parent).mapValues { $0.map(\.pid) }
    }

    /// The program and everything it started, the deepest last.
    public func tree(_ pid: pid_t) -> [Proc] {
        var result: [Proc] = [], queue = [pid], seen: Set<pid_t> = []
        while let next = queue.first {
            queue.removeFirst()
            guard seen.insert(next).inserted, let p = all[next] else { continue }
            result.append(p)
            queue += children[next] ?? []
        }
        return result
    }

    public func ancestors(_ pid: pid_t) -> [Proc] {
        var result: [Proc] = [], next = all[pid]?.parent ?? 0
        while next > 1, let p = all[next], result.count < 40 { result.append(p); next = p.parent }
        return result
    }

    /// `previous` shows which programs did something since then.
    public static func current(after previous: ProcessTable? = nil) -> ProcessTable {
        // Only the user's own. Half of what runs belongs to macOS, and wouldn't answer anyway.
        let size = MemoryLayout<pid_t>.size
        var pids = [pid_t](repeating: 0, count: Int(proc_listpids(UInt32(PROC_UID_ONLY), getuid(), nil, 0)) / size + 256)
        let count = Int(proc_listpids(UInt32(PROC_UID_ONLY), getuid(), &pids, Int32(pids.count * size))) / size
        let now = Uptime.now
        let list: [Proc] = pids.prefix(max(count, 0)).compactMap { pid in
            guard pid > 0, var p = read(pid, known: previous?.all[pid]) else { return nil }
            if let previous {
                let before = previous.all[pid].flatMap { $0.id == p.id ? $0 : nil }
                let used = p.cpu - (before?.cpu ?? 0)
                p.isBusy = before != nil && used > 0.3
                let passed = now - previous.taken, age = Date.now.timeIntervalSince(p.started)
                p.load = max(used, 0) / max(before == nil && age > 0 ? min(age, passed) : passed, 0.5)
            }
            return p
        }
        return ProcessTable(connect(list, parent: parent), taken: now)
    }

    /// Terminals start a shell through "login", which belongs to macOS and so isn't in the list. This connects both sides of it.
    static func connect(_ list: [Proc], parent: (pid_t) -> pid_t) -> [Proc] {
        let known = Set(list.map(\.pid))
        return list.map { p in
            var p = p, steps = 0
            while p.parent > 1, !known.contains(p.parent), steps < 5 { p.parent = parent(p.parent); steps += 1 }
            return p
        }
    }

    /// The only thing macOS tells about programs of somebody else.
    private static func parent(of pid: pid_t) -> pid_t {
        var info = proc_bsdshortinfo()
        let size = Int32(MemoryLayout<proc_bsdshortinfo>.size)
        return proc_pidinfo(pid, PROC_PIDT_SHORTBSDINFO, 0, &info, size) == size ? pid_t(info.pbsi_ppid) : 0
    }

    /// How much of the processor these used since `before`, in cores. `then` is the same group as it was at that time.
    /// Counts programs that ended in between too: a build starts hundreds that live for less than a second.
    static func load(_ members: [Proc], since then: [Proc], over seconds: TimeInterval) -> Double {
        guard seconds > 0.4 else { return 0 }
        let total = members.reduce(0) { $0 + $1.cpu + $1.childCPU } - then.reduce(0) { $0 + $1.cpu + $1.childCPU }
        // If something in the group ended without being counted by the one that started it, the total is too low.
        let known = Dictionary(then.map { ($0.id, $0.cpu) }, uniquingKeysWith: { a, _ in a })
        let alive = members.reduce(0) { $0 + max($1.cpu - (known[$1.id] ?? 0), 0) }
        return max(total, alive, 0) / seconds
    }

    /// `known` is the program that had this number at the last look. How it was started is only read again if it's another one, or was still starting up.
    static func read(_ pid: pid_t, known: Proc? = nil) -> Proc? {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size, info.pbi_uid == getuid(), info.pbi_status != UInt32(SZOMB) else { return nil }
        let started = Date(timeIntervalSince1970: Double(info.pbi_start_tvsec) + Double(info.pbi_start_tvusec) / 1_000_000)
        let path = withUnsafeTemporaryAllocation(of: CChar.self, capacity: 4 * Int(MAXPATHLEN)) { buffer in
            proc_pidpath(pid, buffer.baseAddress, UInt32(buffer.count)) > 0 ? String(cString: buffer.baseAddress!) : nil
        }
        guard let path else { return nil }
        let place = known.flatMap { $0.path == path ? $0.place : nil } ?? Proc.Place(path)
        let same = known.flatMap { $0.started == started && $0.path == path && $0.isSettled ? $0 : nil }
        var usage = rusage_info_v4()
        let status = withUnsafeMutablePointer(to: &usage) {
            $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V4, $0) }
        }
        let start = same.map { (arguments: $0.arguments, mark: $0.mark) } ?? { let (arguments, environment) = launchDetails(pid); return (arguments, mark(environment)) }()
        let terminal = info.e_tdev != UInt32.max && info.e_tdev != 0 ? same?.terminal ?? devname(dev_t(bitPattern: info.e_tdev), S_IFCHR).map { "/dev/" + String(cString: $0) } : nil
        // Only what people type into goes from folder to folder.
        let folder = same.flatMap { terminal != nil ? nil : $0.folder } ?? folder(of: pid)
        return Proc(pid: pid, parent: pid_t(info.pbi_ppid), started: started, place: place, arguments: start.arguments, folder: folder, mark: start.mark,
                    memory: status == 0 ? Int64(usage.ri_phys_footprint) : 0,
                    cpu: status == 0 ? seconds(usage.ri_user_time + usage.ri_system_time) : 0,
                    childCPU: status == 0 ? seconds(usage.ri_child_user_time + usage.ri_child_system_time) : 0,
                    terminal: terminal, isSettled: Date.now.timeIntervalSince(started) > 30)
    }

    private static func folder(of pid: pid_t) -> String? {
        var info = proc_vnodepathinfo()
        let size = Int32(MemoryLayout<proc_vnodepathinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &info, size) == size else { return nil }
        return withUnsafeBytes(of: &info.pvi_cdir.vip_path) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
    }

    private static let timebase: Double = {
        var t = mach_timebase_info()
        mach_timebase_info(&t)
        return Double(t.numer) / Double(t.denom) / 1_000_000_000
    }()
    static func seconds(_ ticks: UInt64) -> Double { Double(ticks) * timebase }

    /// macOS hands out a program's arguments and environment for the user's own programs only.
    private static func launchDetails(_ pid: pid_t) -> ([String], [String]) {
        var mib = [CTL_KERN, KERN_PROCARGS2, pid], size = 0
        guard sysctl(&mib, 3, nil, &size, nil, 0) == 0, size > 4 else { return ([], []) }
        var bytes = [UInt8](repeating: 0, count: size)
        guard sysctl(&mib, 3, &bytes, &size, nil, 0) == 0 else { return ([], []) }
        return launchDetails(in: Array(bytes.prefix(size)))
    }

    /// The number of arguments, the program's path, the arguments, and the environment. All of them are texts that end with a zero.
    static func launchDetails(in bytes: [UInt8]) -> (arguments: [String], environment: [String]) {
        let size = bytes.count
        guard size > 4 else { return ([], []) }
        let count = Int(bytes.withUnsafeBytes { $0.loadUnaligned(as: Int32.self) })
        var i = 4
        while i < size, bytes[i] != 0 { i += 1 }
        while i < size, bytes[i] == 0 { i += 1 }
        var parts: [String] = []
        while i < size {
            var end = i
            while end < size, bytes[end] != 0 { end += 1 }
            if end == i, parts.count >= count { break }
            parts.append(String(decoding: bytes[i..<end], as: UTF8.self))
            i = end + 1
            // A program that gives itself another name writes it over its arguments, and leaves the rest of them empty.
            if parts.count == count { while i < size, bytes[i] == 0 { i += 1 } }
        }
        var arguments = Array(parts.prefix(count))
        while arguments.count > 1, arguments.last == "" { arguments.removeLast() }
        return (arguments, Array(parts.dropFirst(count)))
    }

    static func mark(_ environment: [String]) -> AgentMark? {
        var values: [String: String] = [:]
        for line in environment {
            guard let split = line.firstIndex(of: "=") else { continue }
            let key = line[..<split]
            if key.hasPrefix("CLAUDE") || key.hasPrefix("CODEX_") || key.hasPrefix("GEMINI_CLI") || key == "AI_AGENT" { values[String(key)] = String(line[line.index(after: split)...]) }
        }
        if values["CLAUDECODE"] != nil { return AgentMark(agent: "Claude Code", session: values["CLAUDE_CODE_SESSION_ID"]) }
        if let thread = values["CODEX_THREAD_ID"] { return AgentMark(agent: "Codex", session: thread) }
        if values.keys.contains(where: { $0.hasPrefix("CODEX_SANDBOX") }) { return AgentMark(agent: "Codex", session: nil) }
        if values["GEMINI_CLI"] != nil { return AgentMark(agent: "Gemini", session: nil) }
        return nil
    }
}

// MARK: Open files and ports

private func open(by pid: pid_t, _ type: Int32) -> [Int32] {
    let bytes = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, nil, 0)
    guard bytes > 0 else { return [] }
    var list = [proc_fdinfo](repeating: proc_fdinfo(), count: Int(bytes) / MemoryLayout<proc_fdinfo>.size + 16)
    let read = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, &list, Int32(list.count * MemoryLayout<proc_fdinfo>.size))
    return list.prefix(max(Int(read), 0) / MemoryLayout<proc_fdinfo>.size).filter { $0.proc_fdtype == UInt32(type) }.map(\.proc_fd)
}

extension Proc {
    /// Started with "nohup", so that closing the terminal or the agent doesn't end it. Node forgets that at once, so for its programs nobody can tell.
    public static func goesOn(_ pid: pid_t) -> Bool {
        var info = kinfo_proc(), size = MemoryLayout<kinfo_proc>.size, mib = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        return sysctl(&mib, 4, &info, &size, nil, 0) == 0 && size > 0 && info.kp_proc.p_sigignore & (1 << UInt32(SIGHUP - 1)) != 0
    }

    /// The files a program has open right now.
    public static func files(_ pid: pid_t) -> [String] {
        open(by: pid, PROX_FDTYPE_VNODE).compactMap { fd in
            var file = vnode_fdinfowithpath()
            let size = Int32(MemoryLayout<vnode_fdinfowithpath>.size)
            guard proc_pidfdinfo(pid, fd, PROC_PIDFDVNODEPATHINFO, &file, size) == size else { return nil }
            return withUnsafeBytes(of: &file.pvip.vip_path) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        }
    }
}

public struct Port: Hashable, Sendable {
    public let number: Int
    /// Someone is connected to it right now.
    public let inUse: Bool

    public init(number: Int, inUse: Bool) {
        self.number = number
        self.inUse = inUse
    }

    /// The ports a program answers on, and whether anything is connected to them.
    public static func of(_ pid: pid_t) -> [Port] {
        let look = look(pid)
        return look.listening.sorted().map { Port(number: $0, inUse: look.connected.contains($0)) }
    }

    /// It has opened a line to something else, such as a database or a service. Then it may be at a job, even if nobody asks it for anything.
    public static func reachesOut(_ pid: pid_t) -> Bool {
        let look = look(pid)
        return look.reachesOut || !look.connected.isSubset(of: look.listening)
    }

    private static func look(_ pid: pid_t) -> (listening: Set<Int>, connected: Set<Int>, reachesOut: Bool) {
        var listening: Set<Int> = [], connected: Set<Int> = [], reachesOut = false
        for fd in open(by: pid, PROX_FDTYPE_SOCKET) {
            var socket = socket_fdinfo()
            let size = Int32(MemoryLayout<socket_fdinfo>.size)
            guard proc_pidfdinfo(pid, fd, PROC_PIDFDSOCKETINFO, &socket, size) == size else { continue }
            switch Int(socket.psi.soi_kind) {
            case SOCKINFO_TCP:
                let tcp = socket.psi.soi_proto.pri_tcp
                let port = Int(UInt16(bigEndian: UInt16(truncatingIfNeeded: tcp.tcpsi_ini.insi_lport)))
                switch tcp.tcpsi_state {
                case TSI_S_LISTEN: listening.insert(port)
                case TSI_S_ESTABLISHED: connected.insert(port)
                case TSI_S_SYN_SENT: reachesOut = true
                default: break
                }
            case SOCKINFO_IN:
                // The faster way to a website that came after TCP.
                if socket.psi.soi_proto.pri_in.insi_fport != 0 { reachesOut = true }
            case SOCKINFO_UN:
                // Databases on the same Mac are often reached through a file. macOS's own helpers are reached like that as well.
                let other = withUnsafeBytes(of: &socket.psi.soi_proto.pri_un.unsi_caddr.ua_sun.sun_path) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
                if other.hasPrefix("/"), !other.hasPrefix("/var/run/"), !other.hasPrefix("/private/var/run/") { reachesOut = true }
            default: break
            }
        }
        return (listening, connected, reachesOut)
    }
}
