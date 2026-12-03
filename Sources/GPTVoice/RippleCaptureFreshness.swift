import Foundation

/// A complete frame or an idle notification proves the stream is still responding.
/// Once expired, idle alone cannot bring a discarded old image back.
struct RippleCaptureFreshness {
    static let timeout: TimeInterval = 1
    private(set) var lastActivity: TimeInterval?
    private(set) var hasFrame = false

    mutating func receivedFrame(at time: TimeInterval) {
        guard time.isFinite else { return }
        lastActivity = time
        hasFrame = true
    }

    mutating func receivedIdle(at time: TimeInterval) {
        guard time.isFinite else { return }
        lastActivity = time
    }

    mutating func expire(at time: TimeInterval) -> Bool {
        guard hasFrame, let lastActivity, time.isFinite,
              time - lastActivity > Self.timeout else { return false }
        hasFrame = false
        return true
    }
}
