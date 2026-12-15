import CoreAudio
import CoreGraphics
import Foundation
import IOKit

/// Six canonical Cyberdeck Implant slots for connected external hardware (Concept B Ripperdoc Bay).
public enum ImplantSlotID: String, Codable, Sendable, CaseIterable, Hashable {
    case dock
    case optics
    case audio
    case storage
    case link
    case uplink

    public static let left: [Self] = [.dock, .optics, .audio]
    public static let right: [Self] = [.storage, .link, .uplink]
}

public struct ExternalDevice: Codable, Sendable, Equatable {
    public var slot: ImplantSlotID
    public var name: String
    public var vendor: String?
    public var bus: String
    public var detail: String?

    public init(slot: ImplantSlotID, name: String, vendor: String? = nil, bus: String, detail: String? = nil) {
        self.slot = slot
        self.name = name
        self.vendor = vendor
        self.bus = bus
        self.detail = detail
    }
}

public struct ImplantSlotSummary: Codable, Sendable, Equatable {
    public var slot: ImplantSlotID
    public var connected: Bool
    public var primaryName: String?
    public var badge: String?
    public var count: Int
    public var detail: String?
    public var vendor: String?
    public var bus: String?
    public var fillFraction: Double
    public var devices: [ExternalDevice]

    public init(slot: ImplantSlotID, connected: Bool = false, primaryName: String? = nil, badge: String? = nil,
                count: Int = 0, detail: String? = nil, vendor: String? = nil, bus: String? = nil,
                fillFraction: Double = 0, devices: [ExternalDevice] = []) {
        self.slot = slot
        self.connected = connected
        self.primaryName = primaryName
        self.badge = badge
        self.count = count
        self.detail = detail
        self.vendor = vendor
        self.bus = bus
        self.fillFraction = max(0, min(1, fillFraction))
        self.devices = devices
    }

    public static func vacant(_ slot: ImplantSlotID) -> Self {
        ImplantSlotSummary(slot: slot)
    }
}

public struct ExternalDeviceReport: Codable, Sendable, Equatable {
    public var observedAt: Date
    public var slots: [ImplantSlotSummary]
    public var linkedCount: Int
    public var totalDeviceCount: Int
    public var omittedDevices: Int?

    public init(observedAt: Date = Date(), slots: [ImplantSlotSummary], omittedDevices: Int? = nil) {
        self.observedAt = observedAt
        let byID = Dictionary(uniqueKeysWithValues: slots.map { ($0.slot, $0) })
        self.slots = ImplantSlotID.allCases.map { byID[$0] ?? .vacant($0) }
        self.linkedCount = self.slots.filter(\.connected).count
        self.totalDeviceCount = self.slots.reduce(0) { $0 + $1.count }
        self.omittedDevices = omittedDevices
    }

    public func slot(_ id: ImplantSlotID) -> ImplantSlotSummary {
        slots.first { $0.slot == id } ?? .vacant(id)
    }

    /// Drops the tail device from the longest slot device list until the JSON fits the MCP response budget.
    public mutating func trim() -> Bool {
        guard let index = slots.indices.max(by: { slots[$0].devices.count < slots[$1].devices.count }),
              !slots[index].devices.isEmpty else { return false }
        slots[index].devices.removeLast()
        omittedDevices = (omittedDevices ?? 0) + 1
        return true
    }

    public func text() -> String {
        var lines = ["External devices: \(linkedCount)/\(slots.count) implant slots linked (\(totalDeviceCount) devices)"]
        for s in slots where s.connected {
            let tag = s.slot.rawValue.uppercased()
            let name = s.primaryName ?? tag
            let meta = [s.badge, s.detail].compactMap { $0 }.joined(separator: " · ")
            lines.append("  \(tag): \(name)" + (meta.isEmpty ? "" : " (\(meta))"))
        }
        if linkedCount == 0 {
            lines.append("  No external devices detected.")
        }
        if let omitted = omittedDevices, omitted > 0 {
            lines.append("  (\(omitted) additional devices omitted for response budget)")
        }
        return lines.joined(separator: "\n")
    }
}

/// Zero-TCC, non-root external device collector using IOKit, CoreGraphics, CoreAudio, and FileManager.
public enum ExternalDeviceProbe {
    public struct RawUSBDevice: Sendable, Equatable {
        public var name: String
        public var vendor: String?
        public var speedCode: Int?
        public init(name: String, vendor: String? = nil, speedCode: Int? = nil) {
            self.name = name
            self.vendor = vendor
            self.speedCode = speedCode
        }
    }

    public struct RawThunderboltSwitch: Sendable, Equatable {
        public var depth: Int
        public var name: String?
        public var vendor: String?
        public init(depth: Int, name: String? = nil, vendor: String? = nil) {
            self.depth = depth
            self.name = name
            self.vendor = vendor
        }
    }

    public struct RawExternalVolume: Sendable, Equatable {
        public var name: String
        public var path: String
        public var totalBytes: UInt64
        public var availableBytes: UInt64
        public init(name: String, path: String, totalBytes: UInt64, availableBytes: UInt64) {
            self.name = name
            self.path = path
            self.totalBytes = totalBytes
            self.availableBytes = availableBytes
        }
    }

    public struct RawExternalDisplay: Sendable, Equatable {
        public var name: String
        public var width: Int
        public var height: Int
        public var refreshHz: Double
        public init(name: String, width: Int, height: Int, refreshHz: Double) {
            self.name = name
            self.width = width
            self.height = height
            self.refreshHz = refreshHz
        }
    }

    public struct RawExternalAudio: Sendable, Equatable {
        public var name: String
        public var transport: String
        public init(name: String, transport: String) {
            self.name = name
            self.transport = transport
        }
    }

    public struct RawInputs: Sendable {
        public var thunderbolt: [RawThunderboltSwitch]
        public var usb: [RawUSBDevice]
        public var volumes: [RawExternalVolume]
        public var displays: [RawExternalDisplay]
        public var audio: [RawExternalAudio]
        public init(thunderbolt: [RawThunderboltSwitch] = [], usb: [RawUSBDevice] = [],
                    volumes: [RawExternalVolume] = [], displays: [RawExternalDisplay] = [],
                    audio: [RawExternalAudio] = []) {
            self.thunderbolt = thunderbolt
            self.usb = usb
            self.volumes = volumes
            self.displays = displays
            self.audio = audio
        }
    }

    public static func collect(now: Date = Date()) -> ExternalDeviceReport {
        assemble(probeRaw(), now: now)
    }

    static func usbSpeedLabel(_ code: Int?) -> String {
        switch code {
        case 0: return "USB 1.0"
        case 1: return "USB 1.1"
        case 2: return "USB 2.0"
        case 3: return "USB 3.0"
        case 4: return "USB 3.1"
        case 5: return "USB 3.2"
        default: return "USB"
        }
    }

    static func isHubOrBillboard(_ name: String) -> (isHub: Bool, isBillboard: Bool) {
        let lower = name.lowercased()
        let billboard = lower.contains("billboard")
        let hub = lower.contains("hub") && !lower.contains("dock") && !lower.contains("tbt") && !lower.contains("thunderbolt")
        return (hub, billboard)
    }

    static func classifyUSB(_ device: RawUSBDevice) -> ImplantSlotID? {
        let lower = device.name.lowercased()
        let vendorLower = (device.vendor ?? "").lowercased()
        let combined = lower + " " + vendorLower
        let flags = isHubOrBillboard(device.name)
        if flags.isBillboard { return nil }
        if lower.contains("dock") || lower.contains("tbt") || lower.contains("thunderbolt") || flags.isHub {
            return .dock
        }
        if combined.contains("ethernet") || combined.contains("ax88179") || combined.contains("rtl815")
            || combined.contains("gbe") || combined.contains("1000base") || combined.contains("asix") {
            return .uplink
        }
        if combined.contains("disk") || combined.contains("nvme") || combined.contains("ssd")
            || combined.contains("storage") || combined.contains("jmicron") || combined.contains("rtl9210")
            || combined.contains("asmedia") || combined.contains("asm236") || combined.contains("sandisk")
            || combined.contains("samsung t") {
            return .storage
        }
        if combined.contains("audio") || combined.contains("dac") || combined.contains("microphone")
            || combined.contains("headset") || combined.contains("scarlett") || combined.contains("focusrite")
            || combined.contains("speaker") || combined.contains("codec") {
            return .audio
        }
        return .link
    }

    public static func assemble(_ raw: RawInputs, now: Date = Date()) -> ExternalDeviceReport {
        var dockDevices: [ExternalDevice] = []
        var opticsDevices: [ExternalDevice] = []
        var audioDevices: [ExternalDevice] = []
        var storageDevices: [ExternalDevice] = []
        var linkDevices: [ExternalDevice] = []
        var uplinkDevices: [ExternalDevice] = []

        var hasThunderbolt = false
        var maxTBDepth = 0
        for tb in raw.thunderbolt where tb.depth >= 1 {
            hasThunderbolt = true
            maxTBDepth = max(maxTBDepth, tb.depth)
            let name = tb.name?.isEmpty == false ? tb.name! : "Thunderbolt Bus (Depth \(tb.depth))"
            dockDevices.append(ExternalDevice(slot: .dock, name: name, vendor: tb.vendor,
                                              bus: "TB", detail: "Depth \(tb.depth)"))
        }

        var usbHubCount = 0
        for u in raw.usb {
            guard let slot = classifyUSB(u) else { continue }
            let speed = usbSpeedLabel(u.speedCode)
            let dev = ExternalDevice(slot: slot, name: u.name, vendor: u.vendor, bus: speed)
            switch slot {
            case .dock:
                if isHubOrBillboard(u.name).isHub { usbHubCount += 1 }
                dockDevices.append(dev)
            case .optics: opticsDevices.append(dev)
            case .audio: audioDevices.append(dev)
            case .storage: storageDevices.append(dev)
            case .link: linkDevices.append(dev)
            case .uplink: uplinkDevices.append(dev)
            }
        }

        // External displays -> optics
        for d in raw.displays {
            let hz = d.refreshHz > 0 ? "\(Int(d.refreshHz.rounded()))Hz" : "EXT"
            let detail = d.width > 0 && d.height > 0 ? "\(d.width)×\(d.height) · \(hz)" : hz
            opticsDevices.append(ExternalDevice(slot: .optics, name: d.name, vendor: nil,
                                                bus: "DP/TB", detail: detail))
        }

        // External audio devices (dedupe by name, prefer USB/TB over HDMI monitor audio if dedicated audio exists)
        var seenAudio = Set(audioDevices.map { $0.name.lowercased() })
        for a in raw.audio {
            if seenAudio.insert(a.name.lowercased()).inserted {
                audioDevices.append(ExternalDevice(slot: .audio, name: a.name, vendor: nil,
                                                   bus: a.transport, detail: "\(a.transport) Audio"))
            }
        }

        // External volumes -> storage (placed first so mounted volumes lead the slot)
        var totalCap: UInt64 = 0
        var totalFree: UInt64 = 0
        var volumeEntries: [ExternalDevice] = []
        for vol in raw.volumes {
            totalCap &+= vol.totalBytes
            totalFree &+= vol.availableBytes
            let freeStr = compactBytes(vol.availableBytes)
            let totStr = compactBytes(vol.totalBytes)
            volumeEntries.append(ExternalDevice(slot: .storage, name: vol.name, vendor: nil,
                                                bus: hasThunderbolt ? "TB/USB" : "USB",
                                                detail: "\(freeStr) free / \(totStr)"))
        }
        storageDevices = volumeEntries + storageDevices

        // Deduplicate named devices within each list while preserving order
        dockDevices = dedupe(dockDevices)
        opticsDevices = dedupe(opticsDevices)
        audioDevices = dedupe(audioDevices)
        storageDevices = dedupe(storageDevices)
        linkDevices = dedupe(linkDevices)
        uplinkDevices = dedupe(uplinkDevices)

        // Build canonical 6 slot summaries
        let dockSummary: ImplantSlotSummary = {
            guard !dockDevices.isEmpty else { return .vacant(.dock) }
            let namedDock = dockDevices.first { !$0.name.lowercased().hasPrefix("thunderbolt bus") && !isHubOrBillboard($0.name).isHub }
            let primary = namedDock ?? dockDevices.first!
            let isTB5 = primary.name.lowercased().contains("tbt5") || primary.name.lowercased().contains("tb5")
            let badge = isTB5 ? "TB5" : (hasThunderbolt ? "TB" : "USB")
            let hubLabel = usbHubCount == 1 ? "1 hub" : "\(usbHubCount) hubs"
            let dockLabel = dockDevices.count == 1 ? "1 hub" : "\(dockDevices.count) hubs"
            let detail = usbHubCount > 0 ? "\(hubLabel) · Depth \(max(1, maxTBDepth))"
                : (hasThunderbolt ? "Depth \(max(1, maxTBDepth))" : dockLabel)
            return ImplantSlotSummary(
                slot: .dock, connected: true, primaryName: primary.name, badge: badge,
                count: dockDevices.count, detail: detail, vendor: primary.vendor,
                bus: isTB5 ? "TB5 / USB4" : (hasThunderbolt ? "Thunderbolt" : primary.bus),
                fillFraction: min(1.0, 0.35 + Double(min(dockDevices.count, 8)) * 0.08),
                devices: Array(dockDevices.prefix(6))
            )
        }()

        let opticsSummary: ImplantSlotSummary = {
            guard let first = opticsDevices.first else { return .vacant(.optics) }
            let hz = raw.displays.first.flatMap { $0.refreshHz > 0 ? "\(Int($0.refreshHz.rounded()))Hz" : nil } ?? "EXT"
            return ImplantSlotSummary(
                slot: .optics, connected: true, primaryName: first.name, badge: hz,
                count: opticsDevices.count, detail: first.detail ?? "External Display",
                vendor: first.vendor, bus: "DP/TB", fillFraction: 0.88,
                devices: Array(opticsDevices.prefix(4))
            )
        }()

        let audioSummary: ImplantSlotSummary = {
            guard !audioDevices.isEmpty else { return .vacant(.audio) }
            let preferred = audioDevices.first { !$0.bus.lowercased().contains("hdmi") && !$0.bus.lowercased().contains("displayport") } ?? audioDevices[0]
            return ImplantSlotSummary(
                slot: .audio, connected: true, primaryName: preferred.name, badge: preferred.bus.prefix(5).uppercased(),
                count: audioDevices.count, detail: preferred.detail ?? "External Audio",
                vendor: preferred.vendor, bus: preferred.bus, fillFraction: 0.52,
                devices: Array(audioDevices.prefix(4))
            )
        }()

        let storageSummary: ImplantSlotSummary = {
            guard !storageDevices.isEmpty else { return .vacant(.storage) }
            let volCount = raw.volumes.count
            let primary: String
            let badge: String
            let detail: String
            let fill: Double
            if volCount > 0 {
                primary = volCount == 1 ? raw.volumes[0].name : "\(volCount) EXT VOLS"
                badge = compactBytesShort(totalFree)
                detail = "\(compactBytes(totalFree)) free / \(compactBytes(totalCap))"
                fill = totalCap > 0 ? Double(totalCap - min(totalCap, totalFree)) / Double(totalCap) : 0.4
            } else {
                primary = storageDevices[0].name
                badge = storageDevices[0].bus.replacingOccurrences(of: " ", with: "")
                detail = storageDevices[0].vendor ?? "External Storage"
                fill = 0.45
            }
            return ImplantSlotSummary(
                slot: .storage, connected: true, primaryName: primary, badge: badge,
                count: max(volCount, storageDevices.count), detail: detail,
                vendor: storageDevices.first(where: { $0.vendor != nil })?.vendor,
                bus: hasThunderbolt ? "TB / USB" : storageDevices[0].bus,
                fillFraction: max(0.18, fill),
                devices: Array(storageDevices.prefix(6))
            )
        }()

        let linkSummary: ImplantSlotSummary = {
            guard let first = linkDevices.first else { return .vacant(.link) }
            let badge = first.bus.contains("3") ? "USB-C" : "USB"
            return ImplantSlotSummary(
                slot: .link, connected: true, primaryName: first.name, badge: badge,
                count: linkDevices.count,
                detail: linkDevices.count > 1 ? "\(linkDevices.count) devices · \(first.bus)" : "\(first.bus) · Attached",
                vendor: first.vendor, bus: first.bus,
                fillFraction: min(1.0, 0.45 + Double(min(linkDevices.count, 4)) * 0.12),
                devices: Array(linkDevices.prefix(6))
            )
        }()

        let uplinkSummary: ImplantSlotSummary = {
            guard let first = uplinkDevices.first else { return .vacant(.uplink) }
            return ImplantSlotSummary(
                slot: .uplink, connected: true, primaryName: first.name, badge: "GbE",
                count: uplinkDevices.count, detail: "\(first.bus) Ethernet Bridge",
                vendor: first.vendor, bus: "\(first.bus) · GbE", fillFraction: 0.58,
                devices: Array(uplinkDevices.prefix(4))
            )
        }()

        return ExternalDeviceReport(
            observedAt: now,
            slots: [dockSummary, opticsSummary, audioSummary, storageSummary, linkSummary, uplinkSummary]
        )
    }

    private static func dedupe(_ list: [ExternalDevice]) -> [ExternalDevice] {
        var seen = Set<String>()
        var out: [ExternalDevice] = []
        for item in list {
            let key = "\(item.slot.rawValue)|\(item.name.lowercased())|\(item.detail ?? "")"
            if seen.insert(key).inserted { out.append(item) }
        }
        return out
    }

    static func compactBytes(_ bytes: UInt64) -> String {
        let tb = Double(bytes) / 1_000_000_000_000
        if tb >= 1.0 { return String(format: "%.2f TB", tb) }
        let gb = Double(bytes) / 1_000_000_000
        if gb >= 1.0 { return String(format: "%.0f GB", gb) }
        let mb = Double(bytes) / 1_000_000
        return String(format: "%.0f MB", max(0, mb))
    }

    static func compactBytesShort(_ bytes: UInt64) -> String {
        let tb = Double(bytes) / 1_000_000_000_000
        if tb >= 1.0 { return String(format: "%.2fT", tb) }
        let gb = Double(bytes) / 1_000_000_000
        if gb >= 1.0 { return String(format: "%.0fG", gb) }
        return String(format: "%.0fM", Double(bytes) / 1_000_000)
    }

    // MARK: - Live Probes (IOKit / CoreGraphics / CoreAudio / FileManager)

    private static func probeRaw() -> RawInputs {
        var thunderbolt: [RawThunderboltSwitch] = []
        walkIOService("IOThunderboltSwitch") { s in
            let depth = ioInt(s, "Depth") ?? -1
            guard depth >= 1 else { return }
            thunderbolt.append(RawThunderboltSwitch(
                depth: depth,
                name: registryString(s, key: "Device Name"),
                vendor: registryString(s, key: "Vendor Name")
            ))
        }

        var usb: [RawUSBDevice] = []
        walkIOService("IOUSBHostDevice") { s in
            let builtIn = (IORegistryEntryCreateCFProperty(s, "Built-In" as CFString, nil, 0)?.takeRetainedValue() as? Bool) ?? false
            guard !builtIn, registryString(s, key: "non-removable") != "yes" else { return }
            guard let name = registryString(s, key: "USB Product Name") ?? registryString(s, key: "kUSBProductString"),
                  !name.isEmpty else { return }
            usb.append(RawUSBDevice(
                name: name,
                vendor: registryString(s, key: "USB Vendor Name"),
                speedCode: ioInt(s, "USBSpeed")
            ))
        }

        var volumes: [RawExternalVolume] = []
        let keys: Set<URLResourceKey> = [
            .volumeNameKey, .volumeIsInternalKey, .volumeIsLocalKey,
            .volumeTotalCapacityKey, .volumeAvailableCapacityKey,
        ]
        for url in FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: Array(keys),
                                                         options: .skipHiddenVolumes) ?? [] {
            guard let v = try? url.resourceValues(forKeys: keys),
                  v.volumeIsLocal == true, v.volumeIsInternal == false else { continue }
            volumes.append(RawExternalVolume(
                name: v.volumeName ?? url.lastPathComponent,
                path: url.path,
                totalBytes: UInt64(max(0, v.volumeTotalCapacity ?? 0)),
                availableBytes: UInt64(max(0, v.volumeAvailableCapacity ?? 0))
            ))
        }

        let displays = probeDisplays()
        let audio = probeExternalAudio()
        return RawInputs(thunderbolt: thunderbolt, usb: usb, volumes: volumes, displays: displays, audio: audio)
    }

    private static func probeDisplays() -> [RawExternalDisplay] {
        var ioNames: [String] = []
        walkIOService("IOMobileFramebuffer") { s in
            if let attrs = IORegistryEntryCreateCFProperty(s, "DisplayAttributes" as CFString, nil, 0)?.takeRetainedValue() as? [String: Any],
               let prod = attrs["ProductAttributes"] as? [String: Any],
               let name = prod["ProductName"] as? String, !name.isEmpty {
                ioNames.append(name)
            }
        }
        var count: UInt32 = 0
        CGGetOnlineDisplayList(0, nil, &count)
        guard count > 0 else { return [] }
        var ids = [CGDirectDisplayID](repeating: 0, count: Int(count))
        CGGetOnlineDisplayList(count, &ids, &count)
        var out: [RawExternalDisplay] = []
        var nameIndex = 0
        for id in ids.prefix(Int(count)) where CGDisplayIsBuiltin(id) == 0 {
            let mode = CGDisplayCopyDisplayMode(id)
            let name = nameIndex < ioNames.count ? ioNames[nameIndex] : "External Display \(nameIndex + 1)"
            nameIndex += 1
            out.append(RawExternalDisplay(
                name: name,
                width: mode?.pixelWidth ?? 0,
                height: mode?.pixelHeight ?? 0,
                refreshHz: mode?.refreshRate ?? 0
            ))
        }
        return out
    }

    private static func probeExternalAudio() -> [RawExternalAudio] {
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size) == noErr,
              size > 0 else { return [] }
        var devs = [AudioDeviceID](repeating: 0, count: Int(size) / MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &devs) == noErr else { return [] }
        var out: [RawExternalAudio] = []
        for dev in devs {
            var tAddr = AudioObjectPropertyAddress(
                mSelector: kAudioDevicePropertyTransportType,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            var transport: UInt32 = 0
            var ts = UInt32(MemoryLayout<UInt32>.size)
            guard AudioObjectGetPropertyData(dev, &tAddr, 0, nil, &ts, &transport) == noErr else { continue }
            let label: String
            switch transport {
            case kAudioDeviceTransportTypeUSB: label = "USB"
            case kAudioDeviceTransportTypeThunderbolt: label = "TB"
            case kAudioDeviceTransportTypeHDMI: label = "HDMI"
            case kAudioDeviceTransportTypeDisplayPort: label = "DP"
            case kAudioDeviceTransportTypeFireWire: label = "FW"
            default: continue
            }
            var nAddr = AudioObjectPropertyAddress(
                mSelector: kAudioObjectPropertyName,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            var cfName: Unmanaged<CFString>?
            var ns = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
            guard AudioObjectGetPropertyData(dev, &nAddr, 0, nil, &ns, &cfName) == noErr,
                  let name = cfName?.takeRetainedValue() as String?, !name.isEmpty else { continue }
            out.append(RawExternalAudio(name: name, transport: label))
        }
        return out
    }

    private static func walkIOService(_ name: String, _ visit: (io_service_t) -> Void) {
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

    private static func ioInt(_ service: io_service_t, _ key: String) -> Int? {
        (IORegistryEntryCreateCFProperty(service, key as CFString, nil, 0)?.takeRetainedValue() as? NSNumber)?.intValue
    }
}
