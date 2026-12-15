import Foundation
import Testing
@testable import CydeckCore

struct GPUAndHardwareTests {
    @Test func liveHardwareAndGPU() throws {
        let mac = MacHardware.current()
        #expect(!mac.modelIdentifier.isEmpty && !mac.chipName.isEmpty)
        #expect(mac.coreCount == ProcessInfo.processInfo.activeProcessorCount)
        #expect(mac.memoryBytes == ProcessInfo.processInfo.physicalMemory)
        #expect(mac.coreCount > 0 && mac.memoryBytes > 0)
        if mac.modelIdentifier == "Mac16,11" {
            #expect(mac.formFactor == .macMini && mac.modelName == "Mac mini")
        }
        let sample = SystemSampler().sample()
        let gpu = try #require(sample.gpu)
        #expect(sample.isAvailable("gpu"))
        #expect((0...100).contains(gpu.usagePercent))
        #expect(sample.summary.contains("GPU \(Format.percent(gpu.usagePercent))"))
        #expect(HistoryPoint(snapshot: sample).gpuPercent == gpu.usagePercent)
        print("Live \(mac.modelIdentifier) \(mac.modelName), \(mac.chipName), \(gpu)")
    }

    @Test func modelFamilies() {
        let families: [(MacFormFactor, String, [String])] = [
            (.macStudio, "Mac Studio", ["Mac13,1", "Mac13,2", "Mac14,13", "Mac14,14", "Mac15,14", "Mac16,9"]),
            (.macMini, "Mac mini", ["Macmini9,1", "Mac14,3", "Mac14,12", "Mac16,10", "Mac16,11"]),
            (.macBookAir, "MacBook Air", ["MacBookAir10,1", "Mac14,2", "Mac14,15", "Mac15,12", "Mac15,13",
                                           "Mac16,12", "Mac16,13"]),
            (.macBookPro, "MacBook Pro", ["MacBookPro18,3", "Mac14,5", "Mac14,6", "Mac14,7", "Mac14,9", "Mac14,10",
                                           "Mac15,3", "Mac15,6", "Mac15,7", "Mac15,8", "Mac15,9", "Mac15,10", "Mac15,11",
                                           "Mac16,1", "Mac16,5", "Mac16,6", "Mac16,7", "Mac16,8"]),
            (.iMac, "iMac", ["iMacPro1,1", "Mac15,4", "Mac15,5", "Mac16,2", "Mac16,3"]),
            (.macPro, "Mac Pro", ["MacPro7,1", "Mac14,8"])
        ]
        #expect(families.count == 6)
        for (factor, name, identifiers) in families {
            #expect(!identifiers.isEmpty)
            for id in identifiers {
                let model = MacHardware.classify(modelIdentifier: id, productName: "Mac Studio")
                #expect(model.formFactor == factor && model.modelName == name, "\(id)")
            }
            let future = MacHardware.classify(modelIdentifier: "Mac99,1", productName: "Apple \(name.uppercased()) 2030")
            #expect(future.formFactor == factor && future.modelName == name)
        }
        let unknown = MacHardware.classify(modelIdentifier: "Mac16,110")
        #expect(unknown.formFactor == .unknown && unknown.modelName == "Mac")
    }

    @Test func parseCounters() throws {
        let gpu = try #require(SystemSampler.parseGPU(statistics: [
            "Device Utilization %": 45.67, "GPU Activity(%)": 99, "Renderer Utilization %": 101,
            "Tiler Utilization %": -2, "In use system memory": 8_000_000_000, "vramUsedBytes": 1,
            "Alloc system memory": UInt64(10_000_000_000)
        ], modelName: "Apple M4 Pro"))
        #expect(gpu == Snapshot.GPU(usagePercent: 45.7, rendererPercent: 100, tilerPercent: 0,
                                    memoryInUseBytes: 8_000_000_000, memoryAllocatedBytes: 10_000_000_000,
                                    name: "Apple M4 Pro"))
        let fallback = SystemSampler.parseGPU(statistics: [
            "Device Utilization %": Double.nan, "GPU Activity(%)": 102, "GPU Core Utilization": 4,
            "In use system memory": -1, "vramUsedBytes": 2048, "Alloc system memory": 2.5
        ], modelName: nil)
        #expect(fallback == Snapshot.GPU(usagePercent: 100, memoryInUseBytes: 2048))
        #expect(SystemSampler.parseGPU(statistics: ["GPU Core Utilization": 0], modelName: nil)
                == Snapshot.GPU(usagePercent: 0))
        #expect(SystemSampler.parseGPU(statistics: ["Renderer Utilization %": 90, "GPU Activity(%)": false,
                                                    "Device Utilization %": Double.infinity], modelName: nil) == nil)
    }

    private func fixture() -> Snapshot {
        let date = Date(timeIntervalSince1970: 1000)
        return Snapshot(timestamp: date, sampleIntervalSeconds: 2,
                        cpu: .init(usagePercent: 12, userPercent: 10, systemPercent: 2, logicalCores: 8,
                                   loadAverage1m: 1, loadAverage5m: 2, loadAverage15m: 3),
                        gpu: .init(usagePercent: 37, rendererPercent: 20, tilerPercent: 5,
                                   memoryInUseBytes: 1024, memoryAllocatedBytes: 4096, name: "Test GPU"),
                        memory: .init(totalBytes: 4096, usedBytes: 1024, appBytes: 512, wiredBytes: 512,
                                      compressedBytes: 0, cachedBytes: 0, swapUsedBytes: 0, pressure: "normal"),
                        disk: .init(mountPath: "/", totalBytes: 8192, availableBytes: 1024,
                                    availableForImportantUsageBytes: nil, readAt: date),
                        network: .init(receivedBytesPerSecond: 1, sentBytesPerSecond: 2, receivedTotalBytes: 10,
                                       sentTotalBytes: 20, interfaces: ["en0"]),
                        uptimeSeconds: 300, thermalState: "nominal")
    }

    @Test func snapshotAvailabilityAndLegacyDecoding() throws {
        var sample = fixture()
        let encoder = JSONEncoder()
        let gpu = try #require(sample.gpu)
        #expect(sample.summary.contains("GPU 37%, 1.0 KB in use"))
        let data = try sample.structuredData(using: encoder)
        #expect(try JSONDecoder().decode(Snapshot.self, from: data).gpu == gpu)
        sample.unavailable = ["gpu"]
        #expect(!sample.summary.contains("GPU"))
        let cleared = try JSONSerialization.jsonObject(with: sample.structuredData(using: encoder))
        let fields = try #require((cleared as? [String: Any])?["gpu"] as? [String: Any])
        #expect(fields["name"] as? String == "Test GPU")
        for key in ["usagePercent", "rendererPercent", "tilerPercent", "memoryInUseBytes", "memoryAllocatedBytes"] {
            #expect(fields[key] is NSNull)
        }
        sample.gpu = nil
        sample.unavailable = nil
        let legacy = try encoder.encode(sample)
        #expect(!String(decoding: legacy, as: UTF8.self).contains("\"gpu\""))
        let decoded = try JSONDecoder().decode(Snapshot.self, from: legacy)
        #expect(decoded.cpu.logicalCores == 8 && decoded.gpu == nil)
    }

    @Test func historyJSONLines() throws {
        var sample = fixture()
        var point = HistoryPoint(snapshot: sample)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let line = point.jsonLine()
        let text = String(decoding: line, as: UTF8.self)
        let disk = try #require(text.range(of: "\"diskReadAt\""))
        let gpu = try #require(text.range(of: "\"gpuPercent\""))
        let memory = try #require(text.range(of: "\"memoryPressure\""))
        #expect(disk.upperBound < gpu.lowerBound && gpu.upperBound < memory.lowerBound)
        #expect(try decoder.decode(HistoryPoint.self, from: line).gpuPercent == 37)
        for invalid in [Double.infinity, Double.nan] {
            point.gpuPercent = invalid
            #expect(!String(decoding: point.jsonLine(), as: UTF8.self).contains("gpuPercent"))
        }
        sample.unavailable = ["gpu"]
        let unavailable = HistoryPoint(snapshot: sample)
        #expect(unavailable.gpuPercent == nil)
        let legacy = unavailable.jsonLine()
        #expect(!String(decoding: legacy, as: UTF8.self).contains("gpuPercent"))
        let decoded = try decoder.decode(HistoryPoint.self, from: legacy)
        #expect(decoded.cpuPercent == 12 && decoded.gpuPercent == nil)
    }

    @Test func gpuSnapshotDelta() throws {
        let cache = SnapshotDelta()
        let base = try cache.response(["gpu": ["name": "A"]], since: nil, now: 0) { _ in true }
        let cursor = try #require(base["cursor"] as? String)
        let renamed = try cache.response(["gpu": ["name": "B"]], since: cursor, now: 1) { _ in true }
        #expect((renamed["gpu"] as? [String: String])?["name"] == "B")
        let removed = try cache.response(["unavailable": ["gpu"]], since: cursor, now: 2) { _ in true }
        #expect(removed["gpu"] is NSNull)
        #expect(removed["unavailable"] as? [String] == ["gpu"])
        for key in ["usagePercent", "rendererPercent", "tilerPercent", "memoryInUseBytes", "memoryAllocatedBytes"] {
            let tolerance: Double = key.hasSuffix("Percent") ? 2 : 67_108_864
            func response(_ value: Double, since: String?) throws -> SnapshotDelta.Object {
                try cache.response(["gpu": [key: value]], since: since, now: 3) { _ in true }
            }
            let first = try response(10, since: nil)
            let within = try response(10 + tolerance, since: #require(first["cursor"] as? String))
            #expect(within["gpu"] == nil)
            #expect((within["unchanged"] as? [String])?.contains("gpu") == true)
            let changed = try response(11 + tolerance, since: #require(within["cursor"] as? String))
            #expect((changed["gpu"] as? [String: Double])?[key] == 11 + tolerance)
        }
    }
}
