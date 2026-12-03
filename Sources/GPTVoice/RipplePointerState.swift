import CoreGraphics
import QuartzCore

/// Positions use the water window's logical points with a top-left origin.
struct RipplePointerSpot {
    var position: CGPoint
    var strength: Float
}

struct RipplePointerSnapshot {
    var current: RipplePointerSpot?
    var trails: [RipplePointerSpot]

    static let inactive = RipplePointerSnapshot(current: nil, trails: [])
}

/// The current protection region snaps to the cursor. Only departed regions fade;
/// interpolation must never leave sampled screen pixels under the actual cursor.
struct RipplePointerState {
    static let coreRadius: CGFloat = 56
    static let featherRadius: CGFloat = 92
    static let refillDuration: CFTimeInterval = 0.2

    private struct DepartedSpot {
        var position: CGPoint
        var departedAt: CFTimeInterval
    }

    private var current: CGPoint?
    private var departed: [DepartedSpot] = []
    private var lastUpdate: CFTimeInterval?

    mutating func update(position: CGPoint?, at time: CFTimeInterval) {
        guard time.isFinite else { reset(); return }
        if let lastUpdate, time < lastUpdate { reset() }
        lastUpdate = time
        let next = position.flatMap { $0.x.isFinite && $0.y.isFinite ? $0 : nil }
        departed.removeAll { time - $0.departedAt >= Self.refillDuration }
        if next != current, let current {
            departed.insert(DepartedSpot(position: current, departedAt: time), at: 0)
            if departed.count > 3 { departed.removeLast(departed.count - 3) }
        }
        current = next
    }

    func snapshot(at time: CFTimeInterval) -> RipplePointerSnapshot {
        guard time.isFinite else { return .inactive }
        let trails = departed.compactMap { spot -> RipplePointerSpot? in
            let progress = min(1, max(0, (time - spot.departedAt) / Self.refillDuration))
            guard progress < 1 else { return nil }
            // Ease-out refill: protection fades quickly at first, then settles.
            let remaining = 1 - progress
            return RipplePointerSpot(position: spot.position, strength: Float(remaining * remaining))
        }
        return RipplePointerSnapshot(current: current.map { RipplePointerSpot(position: $0, strength: 1) },
                                     trails: trails)
    }

    mutating func reset() {
        current = nil
        departed.removeAll()
        lastUpdate = nil
    }
}
