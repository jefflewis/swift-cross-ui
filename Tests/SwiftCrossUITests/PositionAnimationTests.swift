import Dispatch
import Testing
import DummyBackend
@testable @_spi(Backends) import SwiftCrossUI

@MainActor
private final class TestClock: AnimationClock {
    var now = 0.0
    var frames: [@MainActor @Sendable () -> Void] = []
    func next(_ frame: @escaping @MainActor @Sendable () -> Void) { frames.append(frame) }
    func advance(by delta: Double) {
        now += delta
        let ready = frames
        frames = []
        for frame in ready { frame() }
    }
}

@MainActor
private final class Visits {
    var bodies = 0
    var layouts = 0
}

private struct Track: View {
    let visits: Visits
    @Binding var trailing: Bool
    var body: some View {
        let _ = visits.bodies += 1
        Color.blue.frame(width: 20.0, height: 20.0)
            .frame(width: 140.0, height: 20.0, alignment: trailing ? .trailing : .leading)
    }

    func computeLayout<B: BaseAppBackend>(
        _ widget: B.Widget, children: any ViewGraphNodeChildren, proposedSize: ProposedViewSize,
        environment: EnvironmentValues, backend: B
    ) -> ViewLayoutResult {
        visits.layouts += 1
        return defaultComputeLayout(widget, children: children, proposedSize: proposedSize,
                                    environment: environment, backend: backend)
    }
}

private struct Tracks: View {
    let moving = Visits()
    let stationary = Visits()
    @State var first = false
    @State var second = false

    var body: some View {
        VStack {
            Track(visits: moving, trailing: $first)
            Track(visits: stationary, trailing: $second)
        }
    }

    func change(_ value: Bool, animation: Animation?) async {
        withAnimation(animation) { first = value }
        await ViewGraphHelpers.environment.updateScheduler.finishTurn()
    }
}

@MainActor
struct PositionAnimationTests {
    @Test func ticksOnlyMoveThePresentedWidget() async throws {
        let node = ViewGraphHelpers.committedNode(for: Tracks())
        let frame = try node.widget.locateDescendant { (c: DummyBackend.Container) in
            c.size.x == 140 && c.children.first?.widget.size.x == 20
        }
        let still = node.view.stationary
        let moving = node.view.moving
        let siblingBodies = still.bodies
        let siblingLayouts = still.layouts
        let clock = TestClock()
        var animation = Animation.linear(duration: 1)
        animation.clock = clock
        await node.view.change(true, animation: animation)
        let bodies = moving.bodies
        let layouts = moving.layouts
        #expect(frame.children[0].position.x == 0)
        for tick in 1...60 {
            clock.advance(by: 1.0 / 60)
            #expect(frame.children[0].position.x == tick * 2)
        }
        #expect(moving.bodies == bodies && moving.layouts == layouts)
        #expect(still.bodies == siblingBodies && still.layouts == siblingLayouts)
        #expect(clock.frames.isEmpty)

        await node.view.change(false, animation: animation)
        clock.advance(by: 0.5)
        #expect(frame.children[0].position.x == 60)
        await node.view.change(true, animation: animation)
        clock.advance(by: 0.5)
        #expect(frame.children[0].position.x == 90)
        await node.view.change(false, animation: nil)
        clock.advance(by: 2)
        #expect(frame.children[0].position.x == 0)
        #expect(clock.frames.isEmpty)
    }
}
