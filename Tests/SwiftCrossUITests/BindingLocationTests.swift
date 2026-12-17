import Dispatch
import Foundation
import Testing
import DummyBackend
@testable @_spi(Backends) import SwiftCrossUI

@MainActor
struct BindingLocationTests {
    struct Model {
        var name = "before"
        var count = 0
    }

    @Test func projectedMembersFollowRestoredStorage() {
        let state = State(wrappedValue: Model())
        let member = state.projectedValue.name
        let next = State(wrappedValue: Model())
        next.update(with: ViewGraphHelpers.environment, previousValue: state)
        var notifications = 0
        let token = next.didChange.observe { notifications += 1 }
        defer { token.cancel() }
        next.wrappedValue.count = 41
        member.wrappedValue = "after"
        #expect(next.wrappedValue.name == "after")
        #expect(next.wrappedValue.count == 41)
        #expect(notifications == 2)
    }

    @Test func projectedMemberInvalidatesOnlyItsReader() async {
        struct Label: View {
            @Binding var name: String
            var body: some View { Text(name) }
        }
        struct Page: View {
            @State var model = Model()
            var body: some View { Label(name: $model.name) }
        }
        let node = ViewGraphHelpers.committedNode(for: Page())
        let label = node.widget.firstWidget(ofType: DummyBackend.TextView.self)
        #expect(label?.content == "before")
        node.view.$model.name.wrappedValue = "edited"
        await ViewGraphHelpers.environment.updateScheduler.finishTurn()
        #expect(label?.content == "edited")
    }

    @Test func optionalObjectBindingForwardsOnlyWhilePresent() {
        final class Model: ObservableObject { let didChange = Publisher() }
        let model = Model()
        let state = State<Model?>(wrappedValue: nil)
        let binding = state.projectedValue
        var notifications = 0
        let token = state.didChange.observe { notifications += 1 }
        defer { token.cancel() }
        binding.wrappedValue = model
        model.didChange.send()
        #expect(notifications == 2)
        binding.wrappedValue = nil
        model.didChange.send()
        #expect(notifications == 3)
    }

    @Test func backgroundReadDoesNotSubscribeTheForegroundView() async {
        let reads = StateReads()
        // The worker only reads; the group joins before the first write.
        nonisolated(unsafe) let background = State(wrappedValue: 0).projectedValue
        let foreground = State(wrappedValue: 0).projectedValue
        reads.track {
            let group = DispatchGroup()
            group.enter()
            Thread.detachNewThread {
                _ = background.wrappedValue
                group.leave()
            }
            group.wait()
            _ = foreground.wrappedValue
        }
        let scheduler = ViewGraphHelpers.environment.updateScheduler
        var updates = 0
        reads.subscribe(UIUpdate(scheduler) { updates += 1 })
        background.wrappedValue = 1
        await scheduler.finishTurn()
        #expect(updates == 0)
        foreground.wrappedValue = 1
        await scheduler.finishTurn()
        #expect(updates == 1)
        withExtendedLifetime(reads) {}
    }

    @Test func nestedCapturesRestoreTheirEnclosingReader() async {
        let outer = StateReads()
        let inner = StateReads()
        let parent = State(wrappedValue: 0).projectedValue
        let child = State(wrappedValue: 0).projectedValue
        let unrelated = State(wrappedValue: 0).projectedValue
        outer.track {
            inner.track { _ = child.wrappedValue }
            _ = parent.wrappedValue
        }
        _ = unrelated.wrappedValue
        var readers: [String] = []
        let scheduler = ViewGraphHelpers.environment.updateScheduler
        outer.subscribe(UIUpdate(scheduler) { readers.append("parent") })
        inner.subscribe(UIUpdate(scheduler) { readers.append("child") })
        child.wrappedValue = 1
        await scheduler.finishTurn()
        #expect(readers == ["child"])
        parent.wrappedValue = 2
        await scheduler.finishTurn()
        #expect(readers == ["child", "parent"])
        unrelated.wrappedValue = 3
        await scheduler.finishTurn()
        #expect(readers == ["child", "parent"])
        withExtendedLifetime((outer, inner)) {}
    }

    @Test func optionalProjectionKeepsItsFallbackAndWritesThrough() throws {
        let state = State<Int?>(wrappedValue: 3)
        let value = try #require(Binding(state.projectedValue))
        state.wrappedValue = nil
        #expect(value.wrappedValue == 3)
        #expect(Binding(state.projectedValue) == nil)
        value.wrappedValue = 12
        #expect(state.wrappedValue == 12)
    }

    @Test func referenceAndCustomBindingsPreserveWriteOrder() {
        final class Record { var title = "initial" }
        let record = Record()
        let property = Bindable(wrappedValue: record).title
        var observed = ""
        let custom = Binding(get: { property.wrappedValue }, set: { property.wrappedValue = $0.uppercased() })
        custom.onChange { _ in observed = record.title }.wrappedValue = "updated"
        #expect(observed == "UPDATED")
        #expect(custom.wrappedValue == record.title)
    }
}
