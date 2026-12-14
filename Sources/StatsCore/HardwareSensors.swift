import Darwin
import Foundation
import IOKit

struct PerCoreCPUSampler {
    private let performance = EnvironmentProbe.sysctlInt("hw.perflevel0.logicalcpu")
    private let efficiency = EnvironmentProbe.sysctlInt("hw.perflevel1.logicalcpu")
    private let levels = EnvironmentProbe.sysctlInt("hw.nperflevels")
    private var previous: [integer_t]?

    mutating func sample(host: host_t, into cpu: inout Snapshot.CPU) {
        guard let levels, levels >= 2, let p = performance, let e = efficiency, p > 0, e > 0 else { return }
        var cores: natural_t = 0
        var info: processor_info_array_t?
        var count: mach_msg_type_number_t = 0
        guard host_processor_info(host, PROCESSOR_CPU_LOAD_INFO, &cores, &info, &count) == KERN_SUCCESS,
              let info else { return }
        defer {
            vm_deallocate(mach_task_self_, vm_address_t(bitPattern: info),
                          vm_size_t(Int(count) * MemoryLayout<integer_t>.stride))
        }
        let states = Int(CPU_STATE_MAX)
        guard Int(cores) == p + e, Int(count) == (p + e) * states else { return }
        cpu.pCoreCount = p
        cpu.eCoreCount = e
        let ticks = Array(UnsafeBufferPointer(start: info, count: Int(count)))
        defer { previous = ticks }
        guard let previous else { return }
        func usage(_ range: Range<Int>) -> Double? {
            var busy = 0.0, total = 0.0
            for core in range {
                for state in 0..<states {
                    let i = core * states + state
                    let delta = Double(UInt32(bitPattern: ticks[i] &- previous[i]))
                    total += delta
                    if state != CPU_STATE_IDLE { busy += delta }
                }
            }
            return total > 0 ? SystemSampler.round1(100 * busy / total) : nil
        }
        // Mach CPU indices on Apple Silicon put the efficiency cluster first.
        cpu.eCorePercent = usage(0..<e)
        cpu.pCorePercent = usage(e..<(e + p))
    }
}

private func forEachService(_ name: String, _ visit: (io_service_t) -> Void) {
    var iterator: io_iterator_t = 0
    guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching(name), &iterator) == KERN_SUCCESS else { return }
    defer { IOObjectRelease(iterator) }
    while true {
        let service = IOIteratorNext(iterator)
        guard service != IO_OBJECT_NULL else { break }
        defer { IOObjectRelease(service) }
        visit(service)
    }
}

private func property(_ service: io_service_t, _ key: String) -> AnyObject? {
    IORegistryEntryCreateCFProperty(service, key as CFString, nil, 0)?.takeRetainedValue()
}

struct DiskThroughputSampler {
    private var previous: (read: UInt64, written: UInt64, time: Double)?

    mutating func sample() -> (read: Double?, write: Double?) {
        var read: UInt64 = 0, written: UInt64 = 0
        var found = false
        forEachService("IOBlockStorageDriver") { service in
            guard let stats = property(service, "Statistics") as? NSDictionary,
                  let r = stats["Bytes (Read)"] as? NSNumber,
                  let w = stats["Bytes (Write)"] as? NSNumber else { return }
            found = true
            read &+= r.uint64Value
            written &+= w.uint64Value
        }
        guard found else { previous = nil; return (nil, nil) }
        let now = ProcessInfo.processInfo.systemUptime
        defer { previous = (read, written, now) }
        guard let previous, now > previous.time else { return (nil, nil) }
        let elapsed = now - previous.time
        return (read >= previous.read ? (Double(read - previous.read) / elapsed).rounded() : nil,
                written >= previous.written ? (Double(written - previous.written) / elapsed).rounded() : nil)
    }
}

enum ExternalPortProbe {
    static func countDevices() -> Int {
        var count = 0
        // A controller exists even with no cable. Only count its directly attached switches.
        forEachService("IOThunderboltSwitch") { service in
            if property(service, "Depth") as? Int == 1 { count += 1 }
        }
        forEachService("IOUSBHostDevice") { service in
            if property(service, "Built-In") as? Bool != true,
               registryString(service, key: "non-removable") != "yes" { count += 1 }
        }
        let keys: Set<URLResourceKey> = [.volumeIsInternalKey, .volumeIsLocalKey]
        let volumes = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: Array(keys),
                                                            options: .skipHiddenVolumes) ?? []
        for url in volumes {
            guard let values = try? url.resourceValues(forKeys: keys),
                  values.volumeIsLocal == true, values.volumeIsInternal == false else { continue }
            count += 1
        }
        return count
    }
}

final class AppleSMCReader {
    // AppleSMC user client selector 2 uses an 80-byte in/out record. The version
    // and power limit fields occupy bytes 4..<28 and are unused for reads.
    private struct Message {
        var key: UInt32 = 0
        var reserved: (UInt32, UInt32, UInt32, UInt32, UInt32, UInt32) = (0, 0, 0, 0, 0, 0)
        var size: UInt32 = 0
        var type: UInt32 = 0
        var attributes: UInt32 = 0
        var result: UInt8 = 0
        var status: UInt8 = 0
        var command: UInt8 = 0
        var index: UInt32 = 0
        var bytes: (UInt32, UInt32, UInt32, UInt32, UInt32, UInt32, UInt32, UInt32) = (0, 0, 0, 0, 0, 0, 0, 0)
    }

    enum Group {
        case cpu, gpu, ssd

        init?(key: String) {
            switch key.prefix(2) {
            case "Te", "Tp", "TC", "Tc": self = .cpu
            case "Tg", "TG": self = .gpu
            case "TH": self = .ssd
            default: return nil
            }
        }
    }

    static func plausible(_ value: Double) -> Bool { (20...115).contains(value) }

    private struct FanKeys {
        let actual: Message
        let min: Double?
        let max: Double?
    }

    private var connection: io_connect_t = 0
    private var fans: [FanKeys] = []
    private var power: [Message] = []
    private var temperatures: [Group: [Message]] = [:]

    init?() {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSMC"))
        guard service != IO_OBJECT_NULL else { return nil }
        defer { IOObjectRelease(service) }
        guard MemoryLayout<Message>.size == 80,
              IOServiceOpen(service, mach_task_self_, 0, &connection) == KERN_SUCCESS else { return nil }
        let count = query("FNum").flatMap(readValue) ?? 0
        if (1...10).contains(count) {
            for i in 0..<Int(count) {
                guard let actual = query("F\(i)Ac") else { continue }
                fans.append(FanKeys(actual: actual, min: query("F\(i)Mn").flatMap(readValue),
                                    max: query("F\(i)Mx").flatMap(readValue)))
            }
        }
        power = ["PSTR", "PDTR"].compactMap(query)
        discoverTemperatures()
    }

    deinit { if connection != 0 { IOServiceClose(connection) } }

    private func call(_ request: Message) -> Message? {
        var input = request, output = Message()
        var size = MemoryLayout<Message>.size
        guard IOConnectCallStructMethod(connection, 2, &input, size, &output, &size) == KERN_SUCCESS,
              size == MemoryLayout<Message>.size, output.result == 0 else { return nil }
        return output
    }

    // Cache the read request including the size and type returned by GetKeyInfo.
    private func query(_ name: String) -> Message? {
        let key = name.utf8.reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
        guard let info = call(Message(key: key, command: 9)), (1...32).contains(info.size) else { return nil }
        return Message(key: key, size: info.size, type: info.type, command: 5)
    }

    private func readValue(_ request: Message) -> Double? {
        guard let word = call(request)?.bytes.0 else { return nil }
        let value: Double
        switch request.type {
        case 0x666C7420: value = Double(Float(bitPattern: word)) // flt
        case 0x66706532: value = Double(word.bigEndian >> 16) / 4 // fpe2
        case 0x73703738: value = Double(Int16(bitPattern: UInt16(word.bigEndian >> 16))) / 256 // sp78
        case 0x75693820: value = Double(word & 0xff) // ui8
        default: return nil
        }
        return value.isFinite ? value : nil
    }

    private func discoverTemperatures() {
        guard let request = query("#KEY"), let count = call(request)?.bytes.0.bigEndian, count <= 65536 else { return }
        for i in 0..<count {
            guard let key = call(Message(command: 8, index: i))?.key, key >> 24 == 0x54 else { continue }
            let name = withUnsafeBytes(of: key.bigEndian) { String(decoding: $0, as: UTF8.self) }
            guard let group = Group(key: name), temperatures[group, default: []].count < 3,
                  let request = query(name), let initial = readValue(request), Self.plausible(initial) else { continue }
            temperatures[group, default: []].append(request)
        }
    }

    func prepareTemperatures() -> Snapshot.HardwareSensors {
        func temperature(_ group: Group) -> Double? {
            let values = (temperatures[group] ?? []).compactMap(readValue).filter(Self.plausible)
            return values.isEmpty ? nil : SystemSampler.round1(values.reduce(0, +) / Double(values.count))
        }
        return .init(cpuTempCelsius: temperature(.cpu), gpuTempCelsius: temperature(.gpu),
                     ssdTempCelsius: temperature(.ssd))
    }

    /// Consume the prepared temperatures once. Fan speed and power are sampled at delivery.
    func read(_ prepared: Snapshot.HardwareSensors? = nil) -> Snapshot.HardwareSensors {
        var sensors = prepared ?? prepareTemperatures()
        sensors.fans = fans.compactMap { fan in
            guard let rpm = readValue(fan.actual), rpm >= 0 else { return nil }
            return .init(rpm: rpm, minRPM: fan.min, maxRPM: fan.max)
        }
        for request in power {
            if let watts = readValue(request), watts > 0 {
                sensors.systemWatts = SystemSampler.round2(watts)
                break
            }
        }
        return sensors
    }
}

final class IOReportEnergySampler {
    private typealias CopyGroup = @convention(c) (CFString, CFString?, UInt64, UInt64, UInt64) -> Unmanaged<CFMutableDictionary>?
    private typealias Subscribe = @convention(c) (CFAllocator?, CFMutableDictionary, UnsafeMutablePointer<Unmanaged<CFMutableDictionary>?>, UInt64, CFTypeRef?) -> Unmanaged<CFTypeRef>?
    private typealias Samples = @convention(c) (CFTypeRef, CFMutableDictionary, CFTypeRef?) -> Unmanaged<CFDictionary>?
    private typealias Delta = @convention(c) (CFDictionary, CFDictionary, CFTypeRef?) -> Unmanaged<CFDictionary>?
    private typealias Label = @convention(c) (CFDictionary) -> Unmanaged<CFString>?
    private typealias Value = @convention(c) (CFDictionary, Int32) -> Int64

    private let subscription: CFTypeRef
    private let channels: CFMutableDictionary
    private let samples: Samples
    private let delta: Delta
    private let name: Label
    private let unit: Label
    private let value: Value
    private var previous: (sample: CFDictionary, time: Double)?

    // Keep the library loaded until the subscription and all CF samples are released.
    private final class Library {
        let handle: UnsafeMutableRawPointer
        init?() {
            guard let handle = dlopen("/usr/lib/libIOReport.dylib", RTLD_NOW) else { return nil }
            self.handle = handle
        }
        deinit { dlclose(handle) }

        func symbol<T>(_ name: String, _: T.Type) -> T? {
            dlsym(handle, name).map { unsafeBitCast($0, to: T.self) }
        }
    }
    private let library: Library

    init?() {
        guard let lib = Library(),
              let copy = lib.symbol("IOReportCopyChannelsInGroup", CopyGroup.self),
              let subscribe = lib.symbol("IOReportCreateSubscription", Subscribe.self),
              let samples = lib.symbol("IOReportCreateSamples", Samples.self),
              let delta = lib.symbol("IOReportCreateSamplesDelta", Delta.self),
              let name = lib.symbol("IOReportChannelGetChannelName", Label.self),
              let unit = lib.symbol("IOReportChannelGetUnitLabel", Label.self),
              let value = lib.symbol("IOReportSimpleGetIntegerValue", Value.self),
              let all = copy("Energy Model" as CFString, nil, 0, 0, 0)?.takeRetainedValue(),
              let group = CFDictionaryCreateMutableCopy(nil, 0, all) else { return nil }
        // Avoid sampling hundreds of per-core and diagnostic channels on every tick.
        let wanted = ["CPU Energy", "GPU Energy", "ANE", "DRAM"]
        guard let rows = (group as NSDictionary)["IOReportChannels"] as? [CFDictionary] else { return nil }
        let filtered = rows.filter { row in
            guard let label = name(row)?.takeUnretainedValue() as String? else { return false }
            return wanted.contains(label)
        }
        guard !filtered.isEmpty else { return nil }
        (group as NSMutableDictionary)["IOReportChannels"] = filtered
        var selected: Unmanaged<CFMutableDictionary>?
        let subscription = subscribe(nil, group, &selected, 0, nil)?.takeRetainedValue()
        guard let channels = selected?.takeRetainedValue(), let subscription else { return nil }
        self.library = lib
        self.subscription = subscription
        self.channels = channels
        self.samples = samples
        self.delta = delta
        self.name = name
        self.unit = unit
        self.value = value
    }

    static func watts(_ energy: Int64, unit: String, elapsed: Double) -> Double? {
        guard elapsed > 0.05, energy >= 0 else { return nil }
        let scale: Double
        switch unit {
        case "mJ": scale = 1e3
        case "uJ": scale = 1e6
        case "nJ": scale = 1e9
        default: return nil
        }
        return Double(energy) / scale / elapsed
    }

    func sample(into sensors: inout Snapshot.HardwareSensors) {
        let now = ProcessInfo.processInfo.systemUptime
        if let previous, now - previous.time <= 0.05 { return }
        guard let current = samples(subscription, channels, nil)?.takeRetainedValue() else { return }
        defer { previous = (current, now) }
        guard let previous, let diff = delta(previous.sample, current, nil)?.takeRetainedValue(),
              let rows = (diff as NSDictionary)["IOReportChannels"] as? [CFDictionary] else { return }
        for row in rows {
            guard let label = name(row)?.takeUnretainedValue() as String? else { continue }
            let field: WritableKeyPath<Snapshot.HardwareSensors, Double?>
            switch label {
            case "CPU Energy": field = \.cpuWatts
            case "GPU Energy": field = \.gpuWatts
            case "ANE": field = \.aneWatts
            case "DRAM": field = \.dramWatts
            default: continue
            }
            guard let units = unit(row)?.takeUnretainedValue() as String?,
                  let watts = Self.watts(value(row, 0), unit: units, elapsed: now - previous.time) else { continue }
            sensors[keyPath: field] = (watts * 10000).rounded() / 10000
        }
    }
}

/// Serializes access to the driver handles. A periodic caller can prepare one
/// reading just ahead of its next tick. No repeating timer or work after release.
final class HardwareSampler: @unchecked Sendable {
    struct Reading {
        var sensors: Snapshot.HardwareSensors
        let rates: (read: Double?, write: Double?)
    }

    private let queue = DispatchQueue(label: "aistats.hardware", qos: .utility, autoreleaseFrequency: .workItem)
    private let smc = AppleSMCReader()
    private let energy = IOReportEnergySampler()
    private var throughput = DiskThroughputSampler()
    private var prepared: (time: Double, reading: Reading)?
    private var generation = 0

    private func collect() -> Reading {
        var sensors = smc?.prepareTemperatures() ?? Snapshot.HardwareSensors()
        energy?.sample(into: &sensors)
        return Reading(sensors: sensors, rates: throughput.sample())
    }

    func sample(cadence: Double?) -> Reading {
        queue.sync {
            generation &+= 1
            let ticket = generation
            let now = ProcessInfo.processInfo.systemUptime
            defer { prepared = nil }
            if let cadence, (0.05...5).contains(cadence) {
                queue.asyncAfter(deadline: .now() + cadence * 0.9) { [weak self] in
                    guard let self, generation == ticket else { return }
                    let reading = collect()
                    prepared = (ProcessInfo.processInfo.systemUptime, reading)
                }
            }
            var reading: Reading
            if let prepared, now - prepared.time <= 0.75 { reading = prepared.reading }
            else { reading = collect() }
            if let smc { reading.sensors = smc.read(reading.sensors) }
            return reading
        }
    }
}
