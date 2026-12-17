import Testing
import DummyBackend
@testable @_spi(Backends) import SwiftCrossUI

extension UIUpdateScheduler {
    /// A FIFO sentinel on the real scheduler, not a timing assumption about the backend.
    @MainActor func finishTurn() async {
        var marker: UIUpdate?
        await withCheckedContinuation { done in
            marker = UIUpdate(self) { done.resume() }
            marker?.request()
        }
        withExtendedLifetime(marker) {}
    }
}

@MainActor
private final class Probe {
    var counts: [String: Int] = [:]
    func tick(_ name: String) { counts[name, default: 0] += 1 }
}

private struct Leaf: View {
    let probe: Probe
    let name: String
    @Binding var value: Int

    var body: some View {
        let _ = probe.tick(name)
        Text("\(name): \(value)")
    }
}

private struct Switcher: View {
    let probe: Probe
    @Binding var useA: Bool
    @Binding var a: Int
    @Binding var b: Int

    var body: some View {
        let _ = probe.tick("s")
        if useA { Text("s: \(a)") } else { Text("s: \(b)") }
    }
}

private struct Sibling: View {
    let probe: Probe
    var body: some View {
        let _ = probe.tick("sib")
        Text("sibling")
    }
}

/// `unread` is never read; `title` is read by the owner; `value`/`other` only by children.
private struct Owner: View {
    let probe: Probe
    @State var value = 1
    @State var other = 1
    @State var unread = 1
    @State var title = 1
    @State var useA = true
    @State var shows = true

    var body: some View {
        let _ = probe.tick("owner")
        VStack {
            Text("t: \(title)")
            Leaf(probe: probe, name: "a", value: $value)
            Leaf(probe: probe, name: "b", value: $value)
            Switcher(probe: probe, useA: $useA, a: $value, b: $other)
            if shows {
                Leaf(probe: probe, name: "g", value: $value)
            } else {
                Text("g: -")
            }
            Sibling(probe: probe)
        }
    }
}

@MainActor
private final class Rig {
    let probe = Probe()
    let node: ViewGraphNode<Owner, DummyBackend>
    private var snapshot: [String: Int]

    init() {
        node = ViewGraphHelpers.committedNode(for: Owner(probe: probe))
        snapshot = probe.counts
    }

    /// Mutates state, awaits all updates, returns the bodies that reran.
    func change(_ edit: (Owner) -> Void) async -> Set<String> {
        edit(node.view)
        await ViewGraphHelpers.environment.updateScheduler.finishTurn()
        defer { snapshot = probe.counts }
        return Set(probe.counts.filter { $0.value > snapshot[$0.key, default: 0] }.keys)
    }

    func text(_ prefix: String) -> String? {
        let views = node.widget.descendantsMatching { (_: DummyBackend.TextView) in true }
        return views.map(\.content).first { $0.hasPrefix(prefix) }
    }
}

@Suite("State read tracking")
struct StateReadTests {
    @MainActor
    @Test("Only readers update: shared leaves, never unread state, siblings or the owner")
    func leafReadersOnly() async {
        let rig = Rig()
        var ran = await rig.change { $0.unread = 5 }
        #expect(ran.isEmpty)
        ran = await rig.change { $0.value = 2 }
        #expect(ran == ["a", "b", "s", "g"])  // not the owner, not the sibling
        #expect(rig.text("a:") == "a: 2" && rig.text("b:") == "b: 2")
        #expect(rig.text("t:") == "t: 1" && rig.text("sibling") == "sibling")

        ran = await rig.change { $0.$value.wrappedValue = 3 }  // via the projected binding
        #expect(ran == ["a", "b", "s", "g"] && rig.text("b:") == "b: 3")

        ran = await rig.change { $0.title = 2 }  // the owner reads `title`
        #expect(ran.contains("owner") && rig.text("t:") == "t: 2")
    }

    @MainActor
    @Test("Dynamic branch swaps the read set; stale subscriptions are removed")
    func dynamicBranch() async {
        let rig = Rig()
        var ran = await rig.change { $0.other = 5 }  // not read while `useA`
        #expect(ran.isEmpty && rig.text("s:") == "s: 1")
        ran = await rig.change { $0.useA = false }
        #expect(ran == ["s"] && rig.text("s:") == "s: 5")
        ran = await rig.change { $0.value = 3 }  // `s` no longer reads `value`
        #expect(ran == ["a", "b", "g"])
        ran = await rig.change { $0.other = 6 }
        #expect(ran == ["s"] && rig.text("s:") == "s: 6")

        ran = await rig.change { $0.useA = true }
        #expect(ran == ["s"] && rig.text("s:") == "s: 3")
        ran = await rig.change { $0.other = 7 }  // `other` is stale again
        #expect(ran.isEmpty)
    }

    @MainActor
    @Test("Two state properties dirty one view only once per turn")
    func multipleInputs() async {
        struct Pair: View {
            let probe: Probe
            @State var a = 1
            @State var b = 1
            var body: some View {
                let _ = probe.tick("pair")
                Text("\(a):\(b)")
            }
        }
        let probe = Probe()
        let node = ViewGraphHelpers.committedNode(for: Pair(probe: probe))
        let label = node.widget.firstWidget(ofType: DummyBackend.TextView.self)
        probe.counts.removeAll()
        node.view.a = 2
        await ViewGraphHelpers.environment.updateScheduler.finishTurn()
        let single = probe.counts["pair"]
        #expect(label?.content == "2:1")
        probe.counts.removeAll()
        node.view.a = 3
        node.view.b = 4
        await ViewGraphHelpers.environment.updateScheduler.finishTurn()
        #expect(label?.content == "3:4")
        #expect(probe.counts["pair"] == single)
    }

    @MainActor
    @Test("Growing a reader still propagates a changed size to its parent")
    func resize() async {
        struct Bar: View {
            @Binding var width: Double
            var body: some View { Color.blue.frame(width: width, height: 20.0) }
        }
        struct Chart: View {
            @State var width = 40.0
            var body: some View { Bar(width: $width) }
        }

        var sizes: [ViewSize] = []
        let environment = ViewGraphHelpers.environment.with(\.onResize) { sizes.append($0) }
        let node = ViewGraphNode(for: Chart(), backend: ViewGraphHelpers.backend, environment: environment)
        let initial = node.computeLayout(proposedSize: .unspecified, environment: environment)
        _ = node.commit()
        #expect(initial.size.width == 40)
        node.view.width = 120
        await ViewGraphHelpers.environment.updateScheduler.finishTurn()
        #expect(sizes.last?.width == 120)
    }

    @MainActor
    @Test("A removed child stops observing and is re-created with current state")
    func removedChild() async {
        let rig = Rig()
        var ran = await rig.change { $0.shows = false }
        #expect(ran.contains("owner") && rig.text("g:") == "g: -")
        ran = await rig.change { $0.value = 2 }  // neither the removed `g` nor the owner
        #expect(ran == ["a", "b", "s"])
        ran = await rig.change { $0.shows = true }
        #expect(ran.contains("owner") && rig.text("g:") == "g: 2")

        ran = await rig.change { $0.value = 3 }
        #expect(ran == ["a", "b", "s", "g"] && rig.text("g:") == "g: 3")
    }
}
