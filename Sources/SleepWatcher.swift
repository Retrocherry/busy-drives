import Foundation
import IOKit
import IOKit.pwr_mgt

/// Holds off sleep for a moment so drives can be ejected first, and hears about waking up.
@MainActor
final class SleepWatcher {
    // From IOKit/IOMessage.h, which Swift can't import.
    private static let canSleep: UInt32 = 0xE000_0270, willSleep: UInt32 = 0xE000_0280, hasWoken: UInt32 = 0xE000_0300
    /// macOS sleeps anyway after 30 seconds, so finish before that.
    private static let limit = Duration.seconds(20)

    private let beforeSleep: () async -> Void
    private let afterWake: () async -> Void
    private var rootPort: io_connect_t = 0
    private var notifier: io_object_t = 0
    private var port: IONotificationPortRef?

    init(beforeSleep: @escaping () async -> Void, afterWake: @escaping () async -> Void) {
        self.beforeSleep = beforeSleep
        self.afterWake = afterWake
        rootPort = IORegisterForSystemPower(Unmanaged.passUnretained(self).toOpaque(), &port, { context, _, message, argument in
            guard let context else { return }
            let id = Int(bitPattern: argument)
            // Delivered on the main queue, set below.
            MainActor.assumeIsolated {
                Unmanaged<SleepWatcher>.fromOpaque(context).takeUnretainedValue().handle(message, id: id)
            }
        }, &notifier)
        if let port { IONotificationPortSetDispatchQueue(port, .main) }
    }

    /// Call before letting go of the watcher.
    func stop() {
        IODeregisterForSystemPower(&notifier)
        if let port { IONotificationPortDestroy(port) }
        IOServiceClose(rootPort)
        port = nil
    }

    private func handle(_ message: UInt32, id: Int) {
        switch message {
        case Self.canSleep:
            IOAllowPowerChange(rootPort, id)
        case Self.willSleep:
            var isAllowed = false
            func allow() {
                guard !isAllowed else { return }
                isAllowed = true
                IOAllowPowerChange(rootPort, id)
            }
            Task { await beforeSleep(); allow() }
            Task { try? await Task.sleep(for: Self.limit); allow() }
        case Self.hasWoken:
            Task { await afterWake() }
        default: break
        }
    }
}
