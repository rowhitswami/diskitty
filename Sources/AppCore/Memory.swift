import Darwin
import Foundation

public enum Pressure: Int, Sendable { case normal = 1, warning = 2, critical = 4 }

public struct MemorySnapshot: Equatable, Sendable {
    public let total: Int64
    /// The same sum as "Memory Used" in Activity Monitor: apps, system and compressed.
    public let used: Int64
    public let swap: Int64
    /// macOS's own verdict, which is a better guide than how full memory looks.
    public let pressure: Pressure

    public init(total: Int64, used: Int64, swap: Int64, pressure: Pressure) {
        self.total = total
        self.used = used
        self.swap = swap
        self.pressure = pressure
    }

    private static let host = mach_host_self()

    public static func current() -> MemorySnapshot? {
        var stats = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.size / MemoryLayout<integer_t>.size)
        let status = withUnsafeMutablePointer(to: &stats) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { host_statistics64(host, HOST_VM_INFO64, $0, &count) }
        }
        guard status == KERN_SUCCESS, let swap: xsw_usage = sysctl("vm.swapusage", xsw_usage()) else { return nil }
        let apps = Int64(stats.internal_page_count) - Int64(stats.purgeable_count)
        let pages = apps + Int64(stats.wire_count) + Int64(stats.compressor_page_count)
        let level: Int32 = sysctl("kern.memorystatus_vm_pressure_level", 1) ?? 1
        return MemorySnapshot(total: Int64(ProcessInfo.processInfo.physicalMemory), used: pages * Int64(getpagesize()),
                              swap: Int64(swap.xsu_used), pressure: Pressure(rawValue: Int(level)) ?? .normal)
    }

    private static func sysctl<T>(_ name: String, _ empty: T) -> T? {
        var value = empty
        var size = MemoryLayout<T>.size
        return withUnsafeMutableBytes(of: &value) { sysctlbyname(name, $0.baseAddress, &size, nil, 0) } == 0 ? value : nil
    }
}

/// Memory is counted in 1024s, as in Activity Monitor and "16 GB of RAM".
public func formatMemory(_ bytes: Int64) -> String {
    let mb = Double(max(bytes, 0)) / 1_048_576
    if mb < 1000 { return localized("\(Int(mb.rounded()).formatted()) MB") }
    let gb = mb / 1024
    return localized("\(gb.formatted(.number.precision(.fractionLength(gb >= 100 || gb == gb.rounded() ? 0 : 1)))) GB")
}

// MARK: Which apps use it

public struct ProcessUsage: Sendable {
    public let path: String
    public let pid: Int32
    public let ownerPID: Int32
    public let ownerPath: String
    public let bytes: Int64
    /// Seconds of processor time since it started, its own and that of programs it started that have ended.
    let cpu: Double, ended: Double
    /// Has a page of its own, so it isn't counted for the app around it.
    let isAgent: Bool

    init(path: String, pid: Int32 = 0, ownerPID: Int32, ownerPath: String, bytes: Int64, cpu: Double = 0, ended: Double = 0, isAgent: Bool = false) {
        self.path = path
        self.pid = pid
        self.ownerPID = ownerPID
        self.ownerPath = ownerPath
        self.bytes = bytes
        self.cpu = cpu
        self.ended = ended
        self.isAgent = isAgent
    }
}

public struct AppUsage: Identifiable, Equatable, Sendable {
    public let id: String
    public let name: String
    /// Nil for command-line programs that no app started.
    public let bundlePath: String?
    public let pid: Int32
    public let bytes: Int64
    /// In cores.
    public let load: Double
    public let processes: Int
    /// The largest programs running inside the app that aren't part of it, such as node in an editor's terminal.
    public let guests: [String]

    public init(id: String, name: String, bundlePath: String?, pid: Int32, bytes: Int64, load: Double = 0, processes: Int, guests: [String]) {
        self.id = id
        self.name = name
        self.bundlePath = bundlePath
        self.pid = pid
        self.bytes = bytes
        self.load = load
        self.processes = processes
        self.guests = guests
    }

    /// Quitting parts of macOS would only make it start them again.
    public var canQuit: Bool {
        guard let bundlePath else { return false }
        return !bundlePath.hasPrefix("/System/Library/")
    }

    /// What the processor was used for that belongs to none of the apps. Mostly macOS itself.
    public var isTheRest: Bool { id.isEmpty }

    /// Every app with what it uses, except the agents running inside it. `last` is an earlier look to compare with.
    public static func current(agents: Set<pid_t> = [], since last: Look? = nil) -> (apps: [AppUsage], look: Look) {
        let list = readProcesses(agents), look = Look(list, ticks: ProcessorReader.ticks())
        return (group(list, since: last, until: look), look)
    }

    /// The processor time everything had used at some moment.
    public struct Look: Sendable {
        /// Counted in the time the Mac has been awake, so changing the clock makes nobody seem busy.
        public let taken: TimeInterval
        /// Every program that was running, with what it had started and what had ended.
        let programs: [pid_t: (own: Double, all: Double)]
        /// The same for each app as a whole, agents included.
        let apps: [String: Double]
        let ticks: [UInt32]?
        let cores: Double

        init(_ list: [ProcessUsage], ticks: [UInt32]? = nil, cores: Int = ProcessInfo.processInfo.activeProcessorCount, at taken: TimeInterval = Uptime.now) {
            self.taken = taken
            self.ticks = ticks
            self.cores = Double(cores)
            programs = Dictionary(list.map { ($0.pid, ($0.cpu, $0.cpu + $0.ended)) }, uniquingKeysWith: { a, _ in a })
            apps = Dictionary(list.map { (key($0), $0.cpu + $0.ended) }, uniquingKeysWith: +)
        }
    }

    private static func key(_ p: ProcessUsage) -> String { bundle(p.ownerPath) ?? p.ownerPath }

    /// Adds helpers to the app that started them. Biggest first, and what nobody owns at the end.
    static func group(_ processes: [ProcessUsage], since last: Look? = nil, until now: Look? = nil) -> [AppUsage] {
        var byAgents = 0.0
        var apps = Dictionary(grouping: processes, by: key).compactMap { key, all -> AppUsage? in
            let members = all.filter { !$0.isAgent }
            let agents = all.filter(\.isAgent).reduce(0) { $0 + max($1.cpu + $1.ended - (last?.programs[$1.pid]?.all ?? 0), 0) }
            byAgents += agents
            guard let first = members.first else { return nil }
            let bundlePath = bundle(key + "/")
            var guests: [String: Int64] = [:]
            if let bundlePath {
                for p in members where !p.path.hasPrefix(bundlePath + "/") { guests[programName(p.path), default: 0] += p.bytes }
            }
            let top = guests.filter { $0.value >= 100 << 20 }.sorted { ($1.value, $0.key) < ($0.value, $1.key) }.prefix(3).map(\.key)
            let name = bundlePath.map { URL(fileURLWithPath: $0).deletingPathExtension().lastPathComponent } ?? programName(key)
            return AppUsage(id: key, name: name, bundlePath: bundlePath, pid: first.ownerPID, bytes: members.reduce(0) { $0 + $1.bytes },
                            load: load(members, of: key, without: agents, since: last, until: now), processes: members.count, guests: top)
        }.sorted { ($1.bytes, $0.id) < ($0.bytes, $1.id) }
        if let last, let now, let from = last.ticks, let to = now.ticks, let share = ProcessorReader.share(from: from, to: to) {
            let seconds = now.taken - last.taken
            let rest = share * now.cores - apps.reduce(0) { $0 + $1.load } - (seconds > 0.4 ? byAgents / seconds : 0)
            if rest > 0 { apps.append(AppUsage(id: "", name: localized("Everything else"), bundlePath: nil, pid: 0, bytes: 0, load: rest, processes: 0, guests: [])) }
        }
        return apps
    }

    /// How much of the processor an app used between two looks, in cores.
    /// Programs that ended in between count too: a build starts hundreds that live for less than a second.
    private static func load(_ members: [ProcessUsage], of key: String, without agents: Double, since last: Look?, until now: Look?) -> Double {
        guard let last, let now, now.taken - last.taken > 0.4 else { return 0 }
        let total = (now.apps[key] ?? 0) - (last.apps[key] ?? 0) - agents
        // If something ended without being counted by the one that started it, the total is too low.
        // A number that went down belongs to another program by now.
        let alive = members.reduce(0) { $0 + max($1.cpu - (last.programs[$1.pid]?.own ?? 0), 0) }
        return min(max(total, alive) / (now.taken - last.taken), now.cores)
    }

    /// "/Applications/A.app/…/Helper.app/x" → "/Applications/A.app"
    public static func bundle(_ path: String) -> String? {
        guard let end = path.range(of: ".app/") else { return nil }
        // The language itself is packed as an app, but nobody would call it one.
        return path[..<end.lowerBound].hasSuffix("/Python") ? nil : path[..<end.lowerBound] + ".app"
    }

    /// Some tools name the program after its version: "…/claude/versions/2.1.3" → "claude"
    static func programName(_ path: String) -> String {
        if path.contains("com.apple.Virtualization.VirtualMachine") { return localized("a virtual machine") }
        if let helper = bundle(path) { return URL(fileURLWithPath: helper).deletingPathExtension().lastPathComponent }
        let parts = path.split(separator: "/").map(String.init)
        let isPlain = { (s: String) in s != "versions" && s != "bin" && s.contains(where: \.isLetter) }
        let name = parts.last(where: isPlain) ?? parts.last ?? localized("Unknown")
        return name.hasSuffix(".exe") ? String(name.dropLast(4)) : name
    }

    private typealias Responsible = @convention(c) (pid_t) -> pid_t
    /// How Activity Monitor ties helpers to apps. If macOS ever drops it, each process just counts for itself.
    private static let responsible: Responsible? = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "responsibility_get_pid_responsible_for_pid")
        .map { unsafeBitCast($0, to: Responsible.self) }

    /// The app macOS holds responsible for a program.
    public static func owner(_ pid: pid_t) -> String? { responsible.flatMap { path($0(pid)) }.flatMap(bundle) }

    private static func readProcesses(_ agents: Set<pid_t>) -> [ProcessUsage] {
        var pids = [pid_t](repeating: 0, count: Int(proc_listallpids(nil, 0)) + 256)
        let count = Int(proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.size)))
        return pids.prefix(max(count, 0)).compactMap { pid in
            guard pid > 0 else { return nil }
            var info = rusage_info_v4()
            let status = withUnsafeMutablePointer(to: &info) {
                $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V4, $0) }
            }
            // Fails for macOS's own processes, which the user couldn't quit anyway.
            guard status == 0, let path = path(pid) else { return nil }
            let owner = responsible?(pid) ?? pid
            let ownerPath = owner > 0 ? self.path(owner) : nil
            return ProcessUsage(path: path, pid: pid, ownerPID: ownerPath == nil ? pid : owner, ownerPath: ownerPath ?? path, bytes: Int64(info.ri_phys_footprint),
                                cpu: ProcessTable.seconds(info.ri_user_time + info.ri_system_time), ended: ProcessTable.seconds(info.ri_child_user_time + info.ri_child_system_time), isAgent: agents.contains(pid))
        }
    }

    private static func path(_ pid: pid_t) -> String? {
        var buffer = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        return proc_pidpath(pid, &buffer, UInt32(buffer.count)) > 0 ? String(cString: buffer) : nil
    }
}
