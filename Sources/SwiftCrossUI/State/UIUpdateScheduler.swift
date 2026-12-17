import Dispatch
import Mutex

/// One target per consumer, shared by all the publishers that it reads.
/// Subscriptions retain the target; queued work does not keep a removed view alive.
final class UIUpdate: Sendable {
    let scheduler: UIUpdateScheduler
    let action: @MainActor @Sendable () -> Void

    init(_ scheduler: UIUpdateScheduler, action: @escaping @MainActor @Sendable () -> Void) {
        self.scheduler = scheduler
        self.action = action
    }

    func request() { scheduler.enqueue(self) }
}

/// Shared by copies of a root environment. Only one backend callback may be
/// outstanding, even if a mutation invalidates many different nodes.
final class UIUpdateScheduler: Sendable {
    private struct Pending: Sendable {
        weak var target: UIUpdate?
        var animation: Animation?
    }

    private struct Queue: Sendable {
        var order: [ObjectIdentifier] = []
        var posting = false
        var pending: [ObjectIdentifier: Pending] = [:]
    }

    private let queue = Mutex(Queue())
    private let backend: any BaseAppBackend

    init(backend: any BaseAppBackend) { self.backend = backend }

    fileprivate func enqueue(_ target: UIUpdate) {
        let first = queue.withLock { queue in
            let id = ObjectIdentifier(target)
            // Replace the transaction even when the latest write is unanimated.
            let pending = Pending(target: target, animation: Animation.current)
            guard queue.pending.updateValue(pending, forKey: id) == nil else { return false }
            queue.order.append(id)
            guard queue.order.count == 1 else { return false }
            queue.posting = true
            return true
        }
        guard first else { return }
        // For asynchronous backends the backend callback is already the
        // required hop. If it runs inline, defer it off the publisher's stack.
        backend.runInMainThread { self.drain() }
        queue.withLock { $0.posting = false }
    }

    private func schedule(after delay: UInt64) {
        Task.detached { [self] in
            if delay > 0 { try? await Task.sleep(nanoseconds: delay) }
            backend.runInMainThread { self.drain(deferred: true) }
        }
    }

    @MainActor
    private func drain(deferred: Bool = false) {
        let count = queue.withLock { $0.posting && !deferred ? 0 : $0.order.count }
        guard count != 0 else {
            schedule(after: 0)
            return
        }
        let start = DispatchTime.now().uptimeNanoseconds
        // Fix the boundary for this turn. Writes to an upcoming target merge
        // into its slot; writes to a running target go into the next turn.
        for index in 0..<count {
            let pending = queue.withLock { queue in
                queue.pending.removeValue(forKey: queue.order[index])
            }
            if let pending, let target = pending.target {
                withAnimation(pending.animation) { target.action() }
            }
        }
        let more = queue.withLock { queue in
            queue.order.removeFirst(count)
            return !queue.order.isEmpty
        }
        if more {
            // Yield to input and painting under sustained load. No delay on
            // the idle path, and no more than a frame of additional latency.
            let elapsed = DispatchTime.now().uptimeNanoseconds - start
            schedule(after: min(elapsed / 2, 16_666_667))
        }
    }
}
