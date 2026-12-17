import Foundation

/// Timing for changes to the position of a child within its frame.
public struct Animation: Sendable {
    @TaskLocal static var current: Animation?
    enum Curve { case linear, easeInOut }
    let curve: Curve
    let duration: TimeInterval
    var clock: (any AnimationClock)?

    public static let `default` = easeInOut(duration: 0.35)

    public static func linear(duration: TimeInterval) -> Animation {
        Animation(curve: .linear, duration: duration)
    }

    public static func easeInOut(duration: TimeInterval) -> Animation {
        Animation(curve: .easeInOut, duration: duration)
    }

    func progress(elapsed: TimeInterval) -> Double {
        let t = min(1, max(0, elapsed / duration))
        switch curve {
            case .linear: return t
            case .easeInOut: return t * t * (3 - 2 * t)
        }
    }
}

/// Animate state written synchronously in `body`. Pass nil to override an outer animation.
@discardableResult
public func withAnimation<Result>(
    _ animation: Animation? = .default, _ body: () throws -> Result
) rethrows -> Result {
    try Animation.$current.withValue(animation, operation: body)
}

@MainActor
protocol AnimationClock: AnyObject, Sendable {
    var now: TimeInterval { get }
    func next(_ frame: @escaping @MainActor @Sendable () -> Void)
}

/// A monotonic fallback for toolkits without a display link. UI work must
/// return via the backend: its event loop need not drain DispatchQueue.main.
@MainActor
final class BackendAnimationClock<Backend: BaseAppBackend>: AnimationClock {
    let backend: Backend
    init(_ backend: Backend) { self.backend = backend }
    var now: TimeInterval { ProcessInfo.processInfo.systemUptime }

    func next(_ frame: @escaping @MainActor @Sendable () -> Void) {
        DispatchQueue.global().asyncAfter(deadline: .now() + 1.0 / 60) { [backend] in
            backend.runInMainThread(action: frame)
        }
    }
}
