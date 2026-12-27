import Darwin
import Foundation
import IOKit
import IOKit.ps

/// How hot the Mac is, in macOS's own words. A hot Mac slows itself down.
public enum Heat: Int, Comparable, Sendable {
    case normal, warm, hot, tooHot
    public static func < (a: Heat, b: Heat) -> Bool { a.rawValue < b.rawValue }

    init(_ state: ProcessInfo.ThermalState) {
        switch state {
        case .fair: self = .warm
        case .serious: self = .hot
        case .critical: self = .tooHot
        default: self = .normal
        }
    }
}

public struct Battery: Equatable, Sendable {
    /// 0 to 1
    public let share: Double
    public let isPluggedIn: Bool
    /// Nil while macOS is still working it out.
    public let left: TimeInterval?

    public init(share: Double, isPluggedIn: Bool, left: TimeInterval?) {
        self.share = share
        self.isPluggedIn = isPluggedIn
        self.left = left
    }

    /// Nil on a Mac without a battery.
    public static func current() -> Battery? {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(), let list = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef] else { return nil }
        let sources = list.compactMap { IOPSGetPowerSourceDescription(info, $0)?.takeUnretainedValue() as? [String: Any] }
        guard let own = sources.first(where: { $0[kIOPSTypeKey] as? String == kIOPSInternalBatteryType }),
              let now = own[kIOPSCurrentCapacityKey] as? Int, let full = own[kIOPSMaxCapacityKey] as? Int, full > 0 else { return nil }
        let isPluggedIn = own[kIOPSPowerSourceStateKey] as? String != kIOPSBatteryPowerValue
        let minutes = own[kIOPSTimeToEmptyKey] as? Int ?? -1
        return Battery(share: Double(now) / Double(full), isPluggedIn: isPluggedIn, left: !isPluggedIn && minutes > 0 ? Double(minutes) * 60 : nil)
    }
}

public struct ProcessorSnapshot: Equatable, Sendable {
    /// How much of the whole processor is in use, from 0 to 1.
    public let share: Double
    public let cores: Int
    public let heat: Heat
    /// The part that draws the screen and runs local AI models. Nil if macOS doesn't say.
    public let graphics: Double?
    public let battery: Battery?

    public init(share: Double, cores: Int, heat: Heat = .normal, graphics: Double? = nil, battery: Battery? = nil) {
        self.share = share
        self.cores = cores
        self.heat = heat
        self.graphics = graphics
        self.battery = battery
    }
}

/// Use is always measured between two looks, so this remembers the last one.
public final class ProcessorReader: @unchecked Sendable {
    private let lock = NSLock()
    private var last: (ticks: [UInt32], date: Date)?
    private var share: Double?

    public init() { last = Self.ticks().map { ($0, .now) } }

    /// Nil for a moment at the start, while there's nothing to compare with yet.
    public func look(at now: Date = .now) -> ProcessorSnapshot? {
        use(at: now).map { ProcessorSnapshot(share: $0, cores: ProcessInfo.processInfo.activeProcessorCount, heat: Heat(ProcessInfo.processInfo.thermalState), graphics: Self.graphics(), battery: .current()) }
    }

    private func use(at now: Date) -> Double? {
        lock.lock()
        defer { lock.unlock() }
        // Over less than that, the number would jump around. The first one is needed sooner.
        if let last, last.date.isWithin(share == nil ? 0.25 : 1, of: now) { return share }
        guard let ticks = Self.ticks() else { return share }
        if let last { share = Self.share(from: last.ticks, to: ticks) ?? share }
        last = (ticks, now)
        return share
    }

    /// The counters start again from zero when they're full.
    static func share(from: [UInt32], to: [UInt32]) -> Double? {
        let spent = zip(to, from).map { Double($0 &- $1) }
        let all = spent.reduce(0, +)
        return all > 0 ? 1 - spent[Int(CPU_STATE_IDLE)] / all : nil
    }

    private static let host = mach_host_self()

    static func ticks() -> [UInt32]? {
        var info = host_cpu_load_info()
        var count = mach_msg_type_number_t(MemoryLayout<host_cpu_load_info>.size / MemoryLayout<integer_t>.size)
        let status = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { host_statistics(host, HOST_CPU_LOAD_INFO, $0, &count) }
        }
        guard status == KERN_SUCCESS else { return nil }
        return [info.cpu_ticks.0, info.cpu_ticks.1, info.cpu_ticks.2, info.cpu_ticks.3]
    }

    private static func graphics() -> Double? {
        var list: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOAccelerator"), &list) == KERN_SUCCESS else { return nil }
        defer { IOObjectRelease(list) }
        var most: Double?
        while case let service = IOIteratorNext(list), service != 0 {
            defer { IOObjectRelease(service) }
            let numbers = IORegistryEntryCreateCFProperty(service, "PerformanceStatistics" as CFString, nil, 0)?.takeRetainedValue() as? [String: Any]
            if let use = (numbers?["Device Utilization %"] as? NSNumber)?.doubleValue { most = max(most ?? 0, min(use / 100, 1)) }
        }
        return most
    }
}
