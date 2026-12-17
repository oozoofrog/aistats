import Foundation
import Testing
@testable import CydeckCore

struct HistoryWindowTests {
    let now = Date(timeIntervalSince1970: 3609)
    func point(_ second: Int, _ cpu: Double?, _ pressure: String = "normal") throws -> HistoryPoint {
        let data = Data(#"{"t":0,"memoryPressure":"normal"}"#.utf8)
        var p = try JSONDecoder().decode(HistoryPoint.self, from: data)
        p.t = Date(timeIntervalSince1970: Double(second))
        p.cpuPercent = cpu
        p.memoryPressure = pressure
        return p
    }

    @Test func independentPeaksAndMissingSamples() throws {
        let points = try [point(3570, 100), point(3571, 43, "critical"), point(3571, nil, "unknown"),
                          point(3599, 19), point(3600, 15), point(3610, 99, "critical"), point(2729, 90)]
        let w = HistoryWindow(points: points, span: .quarterHour, through: now)
        #expect(w.bins.count == 30)
        #expect(w.bins[0].count == 0)
        #expect(w.bins[0].pressure == nil)
        let bin = w.bins[28]
        #expect(bin.count == 4 && bin.knownPressure == 3)
        #expect(bin.cpu.count == 3 && bin.cpu.mean == 54 && bin.cpu.peak == 100)
        #expect(bin.pressure == .critical && bin.cpuDuringCritical.peak == 43)
        #expect(bin.gpu.peak == nil)
        #expect(w.bins[29].count == 1 && w.bins[29].cpu.peak == 15)
        #expect(w.latest == points[4].t)
    }

    @Test func cachedDiskReadsAreNotChanges() throws {
        var first = try point(3500, 0)
        first.diskReadAt = first.t
        first.diskAvailableBytes = 150
        var cached = first
        cached.t = Date(timeIntervalSince1970: 3520)
        let one = HistoryWindow(points: [first, cached], span: .hour, through: now)
        #expect(one.freeChange == nil && one.diskReads == 1)
        #expect(one.bins[28].cpu.peak == 0)
        var second = try point(3530, 0)
        second.diskReadAt = second.t
        second.diskAvailableBytes = 100
        let w = HistoryWindow(points: [second, first, cached], span: .hour, through: now)
        #expect(w.diskReads == 2 && w.freeChange == -50 && w.bins[28].freeChange == -50)
        #expect(w.bins[29].freeChange == nil)
    }
}
