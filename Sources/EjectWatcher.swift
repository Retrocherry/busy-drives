import DiskArbitration
import Foundation

/// Hears about every eject attempt on this Mac, including ones made in Finder.
/// It always lets the eject go ahead; it only takes note that one was tried.
final class EjectWatcher {
    private let session: DASession?
    private let queue = DispatchQueue(label: "busydrives.eject-watcher")
    private let onAttempt: @Sendable (String) -> Void

    init(onAttempt: @escaping @Sendable (String) -> Void) {
        self.onAttempt = onAttempt
        session = DASessionCreate(kCFAllocatorDefault)
        guard let session else { return }
        DARegisterDiskUnmountApprovalCallback(session, nil, { disk, context in
            if let context,
               let details = DADiskCopyDescription(disk) as? [CFString: Any],
               let url = details[kDADiskDescriptionVolumePathKey] as? URL {
                Unmanaged<EjectWatcher>.fromOpaque(context).takeUnretainedValue().onAttempt(url.path)
            }
            return nil // nil means "no objection"
        }, Unmanaged.passUnretained(self).toOpaque())
        DASessionSetDispatchQueue(session, queue)
    }

    deinit {
        if let session { DASessionSetDispatchQueue(session, nil) }
    }
}
