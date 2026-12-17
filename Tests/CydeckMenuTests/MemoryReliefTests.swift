import CydeckCore
import Foundation
import Testing
@testable import CydeckMenu

@MainActor
struct MemoryReliefTests {
    private enum Failure: Error { case notification }

    private func sample(_ pressure: String, at second: Int = 0, available: Bool = true) throws -> Snapshot {
        var sample = try #require(try PanelFixtures.screen().sample)
        sample.timestamp = Date(timeIntervalSince1970: TimeInterval(second))
        sample.memory.pressure = pressure
        var unavailable = (sample.unavailable ?? []).filter { $0 != "memoryPressure" }
        if !available { unavailable.append("memoryPressure") }
        sample.unavailable = unavailable
        return sample
    }

    @Test func onlyElevatedPressureCanArmAndRecoveryNotifiesOnce() async throws {
        let normal = try sample("normal", at: 1)
        let warning = try sample("warning")
        let unavailable = try sample("critical", available: false)
        var authorizations = 0
        var sent: [UUID] = []
        let relief = MemoryRelief(notifications: .init(authorize: {
            authorizations += 1
            return true
        }, send: { sent.append($0) }, remove: { _ in }))

        #expect(relief.request(for: nil) == nil)
        #expect(relief.request(for: normal) == nil)
        #expect(relief.request(for: unavailable) == nil)
        #expect(relief.observe(normal) == nil)
        #expect(authorizations == 0)
        let authorization = try #require(relief.request(for: warning))
        #expect(relief.request(for: warning) == nil)
        await authorization.value
        #expect(relief.state == .armed)

        let resetting = try [normal, sample("unknown", at: 2), sample("normal", at: 3),
                             sample("normal", at: 4, available: false), sample("normal", at: 5),
                             sample("warning", at: 6), sample("normal", at: 7)]
        for reading in resetting {
            #expect(relief.observe(reading) == nil)
        }
        #expect(sent.isEmpty)
        let recovered = try sample("normal", at: 8)
        let delivery = try #require(relief.observe(recovered))
        await delivery.value
        #expect(relief.state == .notified)
        #expect(relief.observe(normal) == nil)
        #expect(authorizations == 1)
        #expect(sent.count == 1)
        let nextWarning = try sample("warning", at: 9)
        #expect(relief.observe(nextWarning) == nil)
        #expect(relief.state == .idle)
        #expect(sent.count == 1)
    }

    @Test func distinguishesDeniedAuthorizationAndDeliveryFailure() async throws {
        let warning = try sample("warning")
        let normal = try sample("normal", at: 1)
        var authorized = false
        let relief = MemoryRelief(notifications: .init(authorize: { authorized }, send: { _ in
            throw Failure.notification
        }, remove: { _ in }))

        let denied = try #require(relief.request(for: warning))
        await denied.value
        #expect(relief.state == .denied)
        #expect(relief.observe(normal) == nil)
        authorized = true
        let retry = try #require(relief.request(for: warning))
        await retry.value
        #expect(relief.state == .armed)
        #expect(relief.observe(normal) == nil)
        let recovered = try sample("normal", at: 2)
        let failed = try #require(relief.observe(recovered))
        await failed.value
        #expect(relief.state == .failed)
        #expect(relief.observe(normal) == nil)
    }

    @Test func canceledAuthorizationCannotArmOrNotify() async throws {
        let permission = Gate<Bool>()
        let normal = try sample("normal", at: 1)
        let relief = MemoryRelief(notifications: .init(authorize: { await permission.pause() }, send: { _ in
            Issue.record("Canceled authorization must not send a notification")
        }, remove: { _ in }))

        let critical = try sample("critical")
        let request = try #require(relief.request(for: critical))
        await permission.waitUntilPaused()
        relief.observe(normal)
        relief.observe(try sample("normal", at: 2))
        relief.cancel()
        permission.resume(true)
        await request.value
        #expect(relief.state == .idle)
        #expect(relief.observe(normal) == nil)
    }

    @Test func cancelDuringDeliveryRemovesTheSameRequestAfterRegistration() async throws {
        let registration = Gate<Void>()
        var sent: [UUID] = []
        var removed: [UUID] = []
        let relief = MemoryRelief(notifications: .init(authorize: { true }, send: { id in
            sent.append(id)
            await registration.pause()
        }, remove: { removed.append($0) }))

        let warning = try sample("warning")
        let request = try #require(relief.request(for: warning))
        await request.value
        relief.observe(try sample("normal", at: 1))
        let recovered = try sample("normal", at: 2)
        let delivery = try #require(relief.observe(recovered))
        await registration.waitUntilPaused()
        relief.cancel()
        #expect(relief.state == .idle)
        #expect(sent.count == 1)
        #expect(removed == sent)

        registration.resume(())
        await delivery.value
        #expect(removed == sent + sent)
        #expect(relief.state == .idle)
    }

    @Test func duplicateAndOlderTimestampsCannotConfirmRecovery() async throws {
        var sent = 0
        let relief = MemoryRelief(notifications: .init(authorize: { true }, send: { _ in sent += 1 }, remove: { _ in }))
        let warning = try sample("warning", at: 10)
        let base = ContinuousClock.now
        let request = try #require(relief.request(for: warning, at: base + .seconds(10)))
        await request.value

        for second in [8, 10, 12, 12, 11, 9] {
            let reading = try sample("normal", at: second)
            #expect(relief.observe(reading, at: base + .seconds(second)) == nil)
        }
        #expect(relief.state == .armed)
        #expect(sent == 0)

        let recovered = try sample("normal", at: 13)
        let delivery = try #require(relief.observe(recovered, at: base + .seconds(13)))
        await delivery.value
        #expect(sent == 1)
    }

    @Test func deliveryRechecksFreshnessAndNewWarningsBeforeSending() async throws {
        var sent = 0
        let relief = MemoryRelief(notifications: .init(authorize: { true }, send: { _ in sent += 1 }, remove: { _ in }))
        let old = ContinuousClock.now - .seconds(60)
        let warning = try sample("warning")
        let request = try #require(relief.request(for: warning, at: old))
        await request.value
        relief.observe(try sample("normal", at: 1), at: old + .seconds(1))
        let previous = try sample("normal", at: 2)
        let expired = try #require(relief.observe(previous, at: old + .seconds(2)))
        await expired.value
        #expect(relief.state == .armed && sent == 0)
        relief.observe(try sample("normal", at: 3))
        let recovered = try sample("normal", at: 4)
        let pending = try #require(relief.observe(recovered))
        relief.observe(try sample("critical", at: 5))
        await pending.value
        #expect(relief.state == .armed && sent == 0)
    }

    @Test func sleepBreaksTheStreakAndWallClockChangesDoNotStallRecovery() async throws {
        var sent = 0
        let relief = MemoryRelief(notifications: .init(authorize: { true }, send: { _ in sent += 1 }, remove: { _ in }))
        let base = ContinuousClock.now
        let warning = try sample("critical", at: 500)
        let request = try #require(relief.request(for: warning, at: base))
        await request.value
        let before = try sample("normal", at: 501)
        #expect(relief.observe(before, at: base + .seconds(1)) == nil)
        let after = try sample("normal", at: 400)
        #expect(relief.observe(after, at: base + .seconds(3600)) == nil)
        #expect(relief.observe(after, at: base + .seconds(3601)) == nil)
        #expect(sent == 0)
        let confirmed = try sample("normal", at: 401)
        let delivery = try #require(relief.observe(confirmed, at: base + .seconds(3602)))
        await delivery.value
        #expect(sent == 1)
    }

    @MainActor
    private final class Gate<Value: Sendable> {
        private var continuation: CheckedContinuation<Value, Never>?
        private var waiter: CheckedContinuation<Void, Never>?

        func pause() async -> Value {
            await withCheckedContinuation {
                continuation = $0
                waiter?.resume()
                waiter = nil
            }
        }

        func waitUntilPaused() async {
            guard continuation == nil else { return }
            await withCheckedContinuation { waiter = $0 }
        }

        func resume(_ value: Value) {
            continuation?.resume(returning: value)
            continuation = nil
        }
    }
}
