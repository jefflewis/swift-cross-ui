import Testing
import Foundation

@testable import SwiftCrossUI

import DummyBackend

@Suite("Publisher-related tests")
struct PublisherTests {
    @Test("Ensures that basic Publisher operations can be observed")
    func testPublisherObservation() {
        class NestedState: SwiftCrossUI.ObservableObject {
            @SwiftCrossUI.Published
            var count = 0
        }

        class MyState: SwiftCrossUI.ObservableObject {
            @SwiftCrossUI.Published
            var count = 0
            @SwiftCrossUI.Published
            var publishedNestedState = NestedState()
            var unpublishedNestedState = NestedState()
        }

        let state = MyState()
        var observedChange = false
        let cancellable = state.didChange.observe {
            observedChange = true
        }

        // Ensures that published value type mutation triggers observation
        observedChange = false
        state.count += 1
        #expect(observedChange, "Expected value type mutation to trigger observation")

        // Ensure that published nested ObservableObject triggers observation
        observedChange = false
        state.publishedNestedState.count += 1
        #expect(
            observedChange,
            "Expected nested published observable object mutation to trigger observation"
        )

        // Ensure that replacing published nested ObservableObject triggers observation
        observedChange = false
        state.publishedNestedState = NestedState()
        #expect(
            observedChange,
            "Expected replacing nested published observable object to trigger observation"
        )

        // Ensure that replaced published nested ObservableObject triggers observation
        observedChange = false
        state.publishedNestedState.count += 1
        #expect(
            observedChange,
            "Expected replaced nested published observable object mutation to trigger observation"
        )

        // Ensure that non-published nested ObservableObject doesn't trigger observation
        observedChange = false
        state.unpublishedNestedState.count += 1
        #expect(
            !observedChange,
            "Expected nested unpublished observable object mutation to not trigger observation"
        )

        // Ensure that cancelling the observation prevents future observations
        cancellable.cancel()
        observedChange = false
        state.count += 1
        #expect(!observedChange, "Expected mutation not to trigger cancelled observation")
    }

    @MainActor
    @Test("A burst queues once per reader, merging the last animation including nil")
    func sharedReaders() async {
        let scheduler = UIUpdateScheduler(backend: DummyBackend())
        let first = Publisher()
        let second = Publisher()
        var durations: [TimeInterval?] = []
        var independent = 0
        let target = UIUpdate(scheduler) { durations.append(Animation.current?.duration) }
        let subscriptions = [
            first.observe(with: target.request),
            second.observe(with: target.request),
            first.observe(with: UIUpdate(scheduler) { independent += 1 }.request),
        ]
        defer { withExtendedLifetime(subscriptions) {} }
        for _ in 0..<256 { first.send() }
        withAnimation(.linear(duration: 2)) { second.send() }
        await scheduler.finishTurn()
        #expect(durations == [2])
        #expect(independent == 1)
        withAnimation(.default) { first.send() }
        second.send()
        await scheduler.finishTurn()
        #expect(durations == [2, nil])
        #expect(independent == 2)
    }

    @MainActor
    @Test("An in-flight write is delivered after the current batch; a queued reader sees the latest value")
    func reentrantWrites() async {
        let scheduler = UIUpdateScheduler(backend: DummyBackend())
        let publisher = Publisher()
        var values: [Int] = []
        var value = 1
        let later = UIUpdate(scheduler) { values.append(value * 10) }
        let token = publisher.observe(with: UIUpdate(scheduler) {
            values.append(value)
            if value == 1 {
                value = 2
                publisher.send()
                later.request()
            }
        }.request)
        defer { withExtendedLifetime(token) {} }
        publisher.send()
        later.request()
        await scheduler.finishTurn()
        await scheduler.finishTurn()
        #expect(values == [1, 20, 2])
    }

    @MainActor
    @Test("A queued subscription cannot run after its last owner goes away")
    func cancelledBeforeDrain() async {
        let scheduler = UIUpdateScheduler(backend: DummyBackend())
        let publisher = Publisher()
        var count = 0
        let token = publisher.observe(with: UIUpdate(scheduler) { count += 1 }.request)
        publisher.send()
        token.cancel()
        await scheduler.finishTurn()
        #expect(count == 0)
    }
}
