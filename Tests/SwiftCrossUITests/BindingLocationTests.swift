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
