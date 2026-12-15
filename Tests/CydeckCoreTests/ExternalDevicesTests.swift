import Foundation
import Testing
@testable import CydeckCore

@Test func externalDeviceAssembleClassifiesSixImplantSlotsDeterministically() {
    let raw = ExternalDeviceProbe.RawInputs(
        thunderbolt: [.init(depth: 1, name: nil, vendor: nil)],
        usb: [
            .init(name: "UGREEN TBT5 Docking Station 10-in-1", vendor: "UGREEN", speedCode: 5),
            .init(name: "USB3.1 Hub", vendor: "VIA Labs, Inc.", speedCode: 5),
            .init(name: "USB 2.0 BILLBOARD", vendor: "VLI Inc.", speedCode: 1),
            .init(name: "RTL9210B-CG", vendor: "Realtek", speedCode: 3),
            .init(name: "External Disk 3.0", vendor: "JMicron", speedCode: 3),
            .init(name: "Apple iPad", vendor: "Apple Inc.", speedCode: 3),
            .init(name: "AX88179A", vendor: "ASIX", speedCode: 3),
            .init(name: "USB PnP Audio Device", vendor: nil, speedCode: 1),
        ],
        volumes: [
            .init(name: "eyemac", path: "/", totalBytes: 2_000_000_000_000, availableBytes: 1_118_000_000_000),
            .init(name: "medias", path: "/Volumes/medias", totalBytes: 525_000_000_000, availableBytes: 406_000_000_000),
            .init(name: "datas", path: "/Volumes/datas", totalBytes: 480_000_000_000, availableBytes: 357_000_000_000),
        ],
        displays: [.init(name: "LS32D80xU", width: 3840, height: 2160, refreshHz: 60)],
        audio: [.init(name: "LS32D80xU", transport: "HDMI"), .init(name: "USB PnP Audio Device", transport: "USB")]
    )

    let report = ExternalDeviceProbe.assemble(raw)
    #expect(report.slots.map(\.slot) == ImplantSlotID.allCases)
    #expect(report.linkedCount == 6)

    #expect(report.slot(.dock).primaryName == "UGREEN TBT5 Docking Station 10-in-1")
    #expect(report.slot(.dock).badge == "TB5")
    #expect(report.slot(.optics).primaryName == "LS32D80xU")
    #expect(report.slot(.optics).badge == "60Hz")
    #expect(report.slot(.audio).primaryName == "USB PnP Audio Device")
    #expect(report.slot(.storage).primaryName == "3 EXT VOLS")
    #expect(report.slot(.storage).badge == "1.88T")
    #expect(report.slot(.link).primaryName == "Apple iPad")
    #expect(report.slot(.uplink).primaryName == "AX88179A")
    #expect(report.slot(.uplink).badge == "GbE")
    #expect(!report.text().contains("BILLBOARD"))
}

@Test func externalDeviceReportTrimsWithinMCPBudgetAndAnswersToolCall() throws {
    let big = ExternalDeviceProbe.RawInputs(
        usb: (0..<40).map { i in .init(name: "External Device Number \(i) With A Very Long Product Descriptor", vendor: "Vendor \(i)", speedCode: 3) }
    )
    var report = ExternalDeviceProbe.assemble(big)
    let initialDevices = report.slots.reduce(0) { $0 + $1.devices.count }
    #expect(initialDevices > 0)
    let trimmed = report.trim()
    #expect(trimmed)
    #expect((report.omittedDevices ?? 0) == 1)

    let dir = TestTemp.dir()
    let server = MCPServer(history: HistoryStore(directory: dir),
                           activity: ActivityStore(directory: dir),
                           tracks: TrackManager(),
                           name: "test")
    let reply = try server.externalDevicesResponse(ExternalDeviceProbe.collect(), id: 42)
    let line = MCPServer.line(reply, toolCall: true)
    #expect(line.count <= MCPServer.maxResponseBytes)
    let parsed = try JSONSerialization.jsonObject(with: line)
    let msg = try #require(parsed as? [String: Any])
    let result = try #require(msg["result"] as? [String: Any])
    #expect(result["isError"] as? Bool == false)
    let structured = try #require(result["structuredContent"] as? [String: Any])
    let slots = try #require(structured["slots"] as? [[String: Any]])
    #expect(slots.count == 6)
}
