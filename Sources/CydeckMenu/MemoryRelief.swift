import CydeckCore
import Foundation
import UserNotifications

enum MemoryReliefState: Equatable, Sendable {
    case idle, requesting, armed, delivering, denied, failed, notified

    var canCancel: Bool { self == .requesting || self == .armed || self == .delivering }

    func canRequest(for sample: Snapshot?) -> Bool {
        guard !canCancel, let sample, sample.isAvailable("memoryPressure") else { return false }
        return sample.memory.pressure == "warning" || sample.memory.pressure == "critical"
    }
}

@MainActor
final class MemoryRelief {
    struct Notifications {
        let authorize: @MainActor () async throws -> Bool
        let send: @MainActor (UUID) async throws -> Void
        let remove: @MainActor (UUID) -> Void

        static let live = Self(authorize: {
            guard OriginAlertRule.supportsNotifications else { throw ServiceError.unavailable }
            return try await OriginAlertRule.requestPermission()
        }, send: { id in
            let content = UNMutableNotificationContent()
            content.title = L10n.text("memory.relief.notificationTitle")
            content.body = L10n.text("memory.relief.notificationBody")
            let request = UNNotificationRequest(identifier: id.uuidString, content: content, trigger: nil)
            try await UNUserNotificationCenter.current().add(request)
        }, remove: { id in
            let center = UNUserNotificationCenter.current()
            center.removePendingNotificationRequests(withIdentifiers: [id.uuidString])
            center.removeDeliveredNotifications(withIdentifiers: [id.uuidString])
        })
    }

    private enum ServiceError: Error { case unavailable }

    private let notifications: Notifications
    private var requestID: UUID?
    // A sleeping Mac or a stalled sampler must not bridge two normal readings.
    private static let maxGap = Duration.seconds(3 * AppModel.refreshInterval)
    private var lastObservedAt: ContinuousClock.Instant?
    private var lastTimestamp: Date?
    private var normalCount = 0
    private(set) var state = MemoryReliefState.idle {
        didSet { if state != oldValue { onChange?(state) } }
    }
    var onChange: ((MemoryReliefState) -> Void)?

    init(notifications: Notifications) { self.notifications = notifications }

    @discardableResult
    func request(for sample: Snapshot?, at now: ContinuousClock.Instant = .now) -> Task<Void, Never>? {
        guard let sample, state.canRequest(for: sample) else { return nil }
        let id = UUID()
        requestID = id
        lastObservedAt = now
        lastTimestamp = sample.timestamp
        normalCount = 0
        state = .requesting
        return Task { [weak self, notifications] in
            guard self?.requestID == id else { return }
            do {
                let authorized = try await notifications.authorize()
                guard let self, self.requestID == id else { return }
                if authorized {
                    self.state = .armed
                    self.deliverIfReady()
                } else {
                    self.finish(.denied)
                }
            } catch {
                guard let self, self.requestID == id else { return }
                self.finish(.failed)
            }
        }
    }

    func cancel() {
        guard state.canCancel, let id = requestID else { return }
        let wasDelivering = state == .delivering
        finish(.idle)
        if wasDelivering { notifications.remove(id) }
    }

    @discardableResult
    func observe(_ sample: Snapshot, at now: ContinuousClock.Instant = .now) -> Task<Void, Never>? {
        if state == .notified, state.canRequest(for: sample) { state = .idle }
        guard state == .requesting || state == .armed,
              let lastObservedAt, now > lastObservedAt, sample.timestamp != lastTimestamp else { return nil }
        if now - lastObservedAt > Self.maxGap { normalCount = 0 }
        self.lastObservedAt = now
        lastTimestamp = sample.timestamp
        let normal = sample.isAvailable("memoryPressure") && sample.memory.pressure == "normal"
        normalCount = normal ? min(normalCount + 1, Waiter.requiredConsecutive) : 0
        return deliverIfReady()
    }

    @discardableResult
    private func deliverIfReady() -> Task<Void, Never>? {
        guard state == .armed, normalCount == Waiter.requiredConsecutive, let id = requestID else { return nil }
        return Task { [weak self, notifications] in
            // Keep observing until this task actually runs. A newer warning, cancellation,
            // or a sleep between scheduling and delivery invalidates the earlier decision.
            guard let self, self.requestID == id, self.state == .armed,
                  self.normalCount == Waiter.requiredConsecutive else { return }
            guard let last = self.lastObservedAt, ContinuousClock.now - last <= Self.maxGap else {
                self.normalCount = 0
                return
            }
            self.state = .delivering
            let result: MemoryReliefState
            do {
                try await notifications.send(id)
                result = .notified
            } catch {
                result = .failed
            }
            guard self.requestID == id else {
                // A canceled request can finish registering after the first removal.
                notifications.remove(id)
                return
            }
            self.finish(result)
        }
    }

    private func finish(_ result: MemoryReliefState) {
        requestID = nil
        lastObservedAt = nil
        lastTimestamp = nil
        normalCount = 0
        state = result
    }
}
