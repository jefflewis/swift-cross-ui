import Foundation
import SwiftCrossUI

// SCUI_BINDINGS=1 swift run -c release StateUpdateBenchmark
private struct Counter { var value = 7 }

// Keep the consumer opaque to the projection loop, as it is across view boundaries.
@inline(never) private func project(_ state: State<Int>) -> Binding<Int> { state.projectedValue }
@inline(never) private func projectMember(_ state: State<Counter>) -> Binding<Int> {
    state.projectedValue.value
}
@inline(never) private func read(_ binding: Binding<Int>) -> Int { binding.wrappedValue }
@inline(never) private func write(_ binding: Binding<Int>, _ value: Int) { binding.wrappedValue = value }

func benchmarkBindings() {
    let count = 50_000
    let state = State(wrappedValue: 7)
    let model = State(wrappedValue: Counter())
    let binding = project(state)
    var last = binding
    var sum = 0
    func measure(_ name: String, _ operation: (Int) -> Void) {
        let start = DispatchTime.now().uptimeNanoseconds
        for i in 0..<count { operation(i) }
        let elapsed = DispatchTime.now().uptimeNanoseconds - start
        print("SCUI_BINDING {\"operation\":\"\(name)\",\"count\":\(count),\"ns\":\(Double(elapsed) / Double(count))}")
    }
    measure("projection") { _ in last = project(state) }
    precondition(last.wrappedValue == 7)
    measure("memberProjection") { _ in last = projectMember(model) }
    precondition(last.wrappedValue == 7)
    measure("read") { _ in sum &+= read(binding) }
    precondition(sum == count * 7)
    measure("write") { write(binding, $0) }
    precondition(state.wrappedValue == count - 1)
}
