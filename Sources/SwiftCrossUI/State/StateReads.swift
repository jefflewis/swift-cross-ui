import Foundation
import Mutex

/// Marker for dynamic properties whose reads are captured by ``StateReads``.
///
/// Observers of these properties subscribe only to the publishers that a view
/// actually read while computing its children, layout or commit, so they must not
/// also be subscribed to unconditionally (that would defeat the granularity and
/// double up updates).
protocol ReadTrackedState {}

/// The set of publishers read by one ``StateReads``.
///
/// The publishers array is only ever touched on `ownerThread`; reads from any
/// other thread are rejected by ``recordStateRead(_:)``.
private final class StateReadFrame: @unchecked Sendable {
    var publishers: [Publisher] = []

    func record(_ publisher: Publisher) {
        // Views almost always read the same few states repeatedly, so a short
        // linear identity scan (newest first) beats hashing.
        var index = publishers.count
        while index > 0 {
            index -= 1
            if publishers[index] === publisher { return }
        }
        publishers.append(publisher)
    }
}

/// The frame currently collecting reads (if any). Only set while a
/// ``StateReads/track(_:)``/``StateReads/trackCommit(_:)`` body is running, and
/// only honoured on the frame's owner thread, so reads from background threads
/// and from tasks or callbacks that run after the body returned are never
/// captured.
private struct Capture: @unchecked Sendable {
    // A backend may resume the main actor on another thread between updates.
    let ownerThread: Thread
    let frame: StateReadFrame
}

private let activeStateReadFrame = Mutex<Capture?>(nil)

/// Records a read of the state backed by `publisher` into the active frame, if
/// there is one and the read is happening synchronously on the frame's thread.
func recordStateRead(_ publisher: Publisher) {
    guard let capture = activeStateReadFrame.withLock({ $0 }),
        capture.ownerThread === Thread.current
    else { return }
    capture.frame.record(publisher)
}

/// Captures which ``State`` values a view reads (directly, or through a
/// ``Binding`` created from `$state`) and keeps UI-update subscriptions in sync
/// with exactly that set.
///
/// A cycle consists of any number of ``track(_:)`` calls and ``trackCommit(_:)``
/// calls followed by one ``subscribe(backend:action:)``. Within a cycle the reads
/// of all calls are unioned (layout may run several times per cycle with
/// different proposals, and commit may be skipped or follow a cached layout);
/// the first ``track(_:)`` after a ``subscribe(backend:action:)`` discards the
/// previous cycle's reads, so publishers that are no longer read get dropped.
/// Nested ``StateReads`` (child nodes) track independently: while a child's
/// body runs, its reads go to the child only.
@MainActor
final class StateReads {
    private struct Subscription {
        let publisher: Publisher
        let cancellable: Cancellable
    }

    private let frame = StateReadFrame()
    private var subscriptions: [Subscription] = []
    /// Set by ``subscribe(backend:action:)`` so that the next ``track(_:)`` starts
    /// a fresh read set.
    private var startsNewCycle = true

    init() {}

    /// Runs `body`, capturing the state it reads. Replaces the reads of the
    /// previous cycle (see the type documentation).
    func track<Result>(_ body: () -> Result) -> Result {
        if startsNewCycle {
            startsNewCycle = false
            frame.publishers.removeAll(keepingCapacity: true)
        }
        return capture(body)
    }

    /// Runs `body`, adding the state it reads to the current read set without
    /// discarding anything.
    func trackCommit<Result>(_ body: () -> Result) -> Result {
        capture(body)
    }

    private func capture<Result>(_ body: () -> Result) -> Result {
        let capture = Capture(ownerThread: .current, frame: frame)
        let previous = activeStateReadFrame.withLock { active -> Capture? in
            let previous = active
            active = capture
            return previous
        }
        defer { activeStateReadFrame.withLock { $0 = previous } }
        return body()
    }

    /// Reconciles subscriptions with the captured read set: subscriptions to
    /// publishers still read are kept (with their original `action`), new ones
    /// are created via ``Publisher/observeAsUIUpdater(backend:action:)``, and
    /// stale ones are cancelled. Subscriptions are released when `self` deinits.
    func subscribe<B: BaseAppBackend>(
        backend: B,
        action: @escaping @MainActor @Sendable () -> Void
    ) {
        startsNewCycle = true
        let reads = frame.publishers

        var index = subscriptions.count
        while index > 0 {
            index -= 1
            let publisher = subscriptions[index].publisher
            if !reads.contains(where: { $0 === publisher }) {
                subscriptions.remove(at: index).cancellable.cancel()
            }
        }

        for publisher in reads
        where !subscriptions.contains(where: { $0.publisher === publisher }) {
            subscriptions.append(
                Subscription(
                    publisher: publisher,
                    cancellable: publisher.observeAsUIUpdater(backend: backend, action: action)
                )
            )
        }
    }
}
