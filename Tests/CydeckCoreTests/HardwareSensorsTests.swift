import Foundation
import Testing
@testable import CydeckCore

struct HardwareSensorsTests {
    @Test func liveHardware() throws {
        let sample = SystemSampler().measure(interval: 0.3)
        #expect(sample.isAvailable("sensors"))
        print("Hardware:", sample.cpu, sample.disk as Any, sample.sensors as Any)
        guard EnvironmentProbe.sysctlString("hw.model") == "Mac16,11" else { return }
        #expect(try #require(sample.cpu.pCoreCount) > 0)
        #expect(try #require(sample.cpu.eCoreCount) > 0)
        #expect((0...100).contains(try #require(sample.cpu.pCorePercent)))
        #expect((0...100).contains(try #require(sample.cpu.eCorePercent)))
        #expect(try #require(sample.disk?.readBytesPerSecond) >= 0)
        #expect(try #require(sample.disk?.writeBytesPerSecond) >= 0)
        let sensors = try #require(sample.sensors)
        #expect(try #require(sensors.fans.first).rpm > 0)
        #expect((0.5...300).contains(try #require(sensors.systemWatts)))
        #expect([sensors.cpuTempCelsius, sensors.gpuTempCelsius].compactMap { $0 }.contains(where: AppleSMCReader.plausible))
        #expect(try #require(sensors.activeExternalPorts) >= sample.network.interfaces.count)
    }

    @Test func latency() {
        let sampler = SystemSampler(slowMetricsInterval: 30, includeImportantDiskUsage: false)
        _ = sampler.sample()
        let smc = AppleSMCReader()
        func milliseconds(_ work: () -> Void) -> Double {
            let start = DispatchTime.now().uptimeNanoseconds
            work()
            return Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6
        }
        var times: [Double] = [], smcTimes: [Double] = [], preparation: [Double] = []
        for _ in 0..<3 {
            Thread.sleep(forTimeInterval: 2.0)
            let elapsed = milliseconds { _ = sampler.sample(includeProcesses: false) }
            times.append(elapsed)
            #expect(elapsed < 50)
            if let smc {
                var temperatures: Snapshot.HardwareSensors?
                preparation.append(milliseconds { temperatures = smc.prepareTemperatures() })
                smcTimes.append(milliseconds { _ = smc.read(temperatures) })
            }
        }
        print("Steady sample ms", times, "SMC read ms", smcTimes, "temperature preparation ms", preparation)
        #expect(sampler.slowMetricReads == 1)
        #expect(SystemSampler(slowMetricsInterval: .greatestFiniteMagnitude).sample().sensors == nil)
    }

    @Test func coding() throws {
        var sample = Snapshot(timestamp: Date(), sampleIntervalSeconds: 1,
                              cpu: .init(usagePercent: 10, userPercent: 6, systemPercent: 4, logicalCores: 12,
                                         loadAverage1m: 1, loadAverage5m: 2, loadAverage15m: 3),
                              memory: .init(totalBytes: 100, usedBytes: 10, appBytes: 8, wiredBytes: 2,
                                            compressedBytes: 0, cachedBytes: 0, swapUsedBytes: 0, pressure: "normal"),
                              disk: .init(mountPath: "/", totalBytes: 100, availableBytes: 80),
                              network: .init(receivedBytesPerSecond: 0, sentBytesPerSecond: 0, receivedTotalBytes: 0,
                                             sentTotalBytes: 0, interfaces: []),
                              uptimeSeconds: 10, thermalState: "nominal")
        func roundTrip(_ snapshot: Snapshot) throws -> Snapshot {
            try JSONDecoder().decode(Snapshot.self, from: JSONEncoder().encode(snapshot))
        }
        let legacy = try roundTrip(sample)
        #expect(legacy.sensors == nil && legacy.cpu.pCorePercent == nil && legacy.disk?.readBytesPerSecond == nil)
        sample.cpu.pCoreCount = 8
        sample.cpu.eCoreCount = 4
        sample.cpu.pCorePercent = 12
        sample.cpu.eCorePercent = 6
        sample.disk?.readBytesPerSecond = 100
        sample.disk?.writeBytesPerSecond = 200
        sample.sensors = .init(fans: [.init(rpm: 1200, minRPM: 1000, maxRPM: 4900)],
                               cpuTempCelsius: 61, gpuTempCelsius: 57, ssdTempCelsius: 49,
                               systemWatts: 12, cpuWatts: 4, gpuWatts: 1, aneWatts: 0.1, dramWatts: 0.5,
                               activeExternalPorts: 3)
        let decoded = try roundTrip(sample)
        #expect(decoded.sensors == sample.sensors)
        #expect(decoded.cpu.pCoreCount == 8 && decoded.cpu.eCoreCount == 4)
        #expect(decoded.cpu.pCorePercent == 12 && decoded.cpu.eCorePercent == 6)
        #expect(decoded.disk?.readBytesPerSecond == 100 && decoded.disk?.writeBytesPerSecond == 200)
    }

    @Test func sensorResponseBudgetAndDelta() throws {
        typealias Object = [String: Any]
        let harness = MCPHarness()
        defer { harness.close() }
        var sample = SystemSampler().measure(interval: 0.3, includeProcesses: true)
        sample.topProcesses = Array((sample.topProcesses ?? []).prefix(5))
        func response(_ cursor: String? = nil) throws -> Object {
            let message = try harness.server.snapshotResponse(sample, since: cursor, id: 1)
            let line = MCPServer.line(message, toolCall: true)
            #expect(line.count <= 4096)
            guard let rpc = try JSONSerialization.jsonObject(with: line) as? Object,
                  let result = rpc["result"] as? Object,
                  let content = result["structuredContent"] as? Object else {
                Issue.record("Missing structured snapshot response")
                return [:]
            }
            return content
        }
        let full = try response()
        #expect(full["sensors"] != nil)
        let unchanged = try response(try #require(full["cursor"] as? String))
        #expect((unchanged["unchanged"] as? [String])?.contains("sensors") == true)
        sample.sensors = nil
        let removed = try response(try #require(unchanged["cursor"] as? String))
        #expect(removed["sensors"] is NSNull)
    }

    @Test func temperatures() {
        for key in ["Te01", "Tp05", "TC0P", "Tc01"] { #expect(AppleSMCReader.Group(key: key) == .cpu) }
        for key in ["Tg01", "TG0P"] { #expect(AppleSMCReader.Group(key: key) == .gpu) }
        #expect(AppleSMCReader.Group(key: "TH0A") == .ssd)
        #expect(AppleSMCReader.Group(key: "PSTR") == nil)
        #expect(!AppleSMCReader.plausible(2.3))
        #expect(AppleSMCReader.plausible(58.4))
        #expect(!AppleSMCReader.plausible(116))
    }

    @Test func energyUnits() {
        for (unit, energy) in ["mJ": 500, "uJ": 500_000, "nJ": 500_000_000] {
            #expect(IOReportEnergySampler.watts(Int64(energy), unit: unit, elapsed: 0.25) == 2)
        }
        #expect(IOReportEnergySampler.watts(1, unit: "J", elapsed: 1) == nil)
        #expect(IOReportEnergySampler.watts(1, unit: "mJ", elapsed: 0.05) == nil)
        #expect(IOReportEnergySampler.watts(-1, unit: "nJ", elapsed: 1) == nil)
    }
}
