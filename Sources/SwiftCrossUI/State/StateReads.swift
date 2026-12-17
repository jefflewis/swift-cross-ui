#if canImport(Darwin)
    import Darwin
#elseif canImport(Bionic)
    import Bionic
#elseif canImport(Glibc)
    import Glibc
#elseif canImport(Musl)
    import Musl
#elseif canImport(WinSDK)
    import WinSDK
#endif

/// Marker for dynamic properties whose reads are captured by ``StateReads``.
///
/// Observers of these properties subscribe only to the publishers that a view
/// actually read while computing its children, layout or commit, so they must not
/// also be subscribed to unconditionally (that would defeat the granularity and
/// double up updates).
protocol ReadTrackedState {}

/// The set of publishers read by one ``StateReads``.
///
/// Only the thread executing the synchronous capture can reach this frame.
private final class StateReadFrame {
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

/// A capture is synchronous and must not propagate to child tasks. Each thread
/// borrows the current frame only until `capture` restores the enclosing one.
private enum ActiveFrame {
    #if canImport(WinSDK)
        static let key: DWORD = {
            let key = FlsAlloc(nil)
            precondition(key != FLS_OUT_OF_INDEXES)
            return key
        }()

        static var pointer: UnsafeMutableRawPointer? {
            get { FlsGetValue(key) }
            set {
                let success = FlsSetValue(key, newValue)
                precondition(success)
            }
        }
    #else
        static let key: pthread_key_t = {
            var key = pthread_key_t()
            let result = pthread_key_create(&key, nil)
            precondition(result == 0)
            return key
        }()

        static var pointer: UnsafeMutableRawPointer? {
            get { pthread_getspecific(key) }
            set {
                let result = pthread_setspecific(key, newValue)
                precondition(result == 0)
            }
        }
    #endif
}

func recordStateRead(_ publisher: @autoclosure () -> Publisher) {
    guard let pointer = ActiveFrame.pointer else { return }
    Unmanaged<StateReadFrame>.fromOpaque(pointer).takeUnretainedValue().record(publisher())
}

/// Captures which ``State`` values a view reads (directly, or through a
/// ``Binding`` created from `$state`) and keeps UI-update subscriptions in sync
/// with exactly that set.
///
/// A cycle consists of any number of ``track(_:)`` calls and ``trackCommit(_:)``
/// calls followed by one ``subscribe(_:)``. Within a cycle the reads
/// of all calls are unioned (layout may run several times per cycle with
/// different proposals, and commit may be skipped or follow a cached layout);
/// the first ``track(_:)`` after a ``subscribe(_:)`` discards the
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
    /// Set by ``subscribe(_:)`` so that the next ``track(_:)`` starts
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
        let previous = ActiveFrame.pointer
        return withExtendedLifetime(frame) {
            ActiveFrame.pointer = Unmanaged.passUnretained(frame).toOpaque()
            defer { ActiveFrame.pointer = previous }
            return body()
        }
    }

    /// Request the node's shared target only when installing a new subscription.
    func subscribe(_ update: @autoclosure () -> UIUpdate) {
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
                    cancellable: publisher.observe(with: update().request)
                )
            )
        }
    }
}
