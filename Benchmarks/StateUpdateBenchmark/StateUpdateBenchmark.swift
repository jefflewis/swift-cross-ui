// swift run -c release StateUpdateBenchmark
// SCUI_BENCHMARK_VIZ=1 SCUI_DEFAULT_BACKEND=GtkBackend swift run -c release StateUpdateBenchmark
// Use Gtk3Backend for GTK 3. SCUI_PREVIEW=1 leaves each result visible for a second
// outside the timed interval. SCUI_BINDINGS=1 measures access only, without a UI.
import Foundation
@_spi(Backends) import SwiftCrossUI
#if BENCHMARK_VIZ
    import DefaultBackend
    private typealias Toolkit = DefaultBackend
#else
    import DummyBackend
    private typealias Toolkit = DummyBackend
#endif

@MainActor
private final class Run {
    let backend: Toolkit
    let rows = Int(ProcessInfo.processInfo.environment["SCUI_ROWS"] ?? "") ?? 16
    let samples = Int(ProcessInfo.processInfo.environment["SCUI_SAMPLES"] ?? "") ?? 40
    let writes = Int(ProcessInfo.processInfo.environment["SCUI_WRITES"] ?? "") ?? 1
    let preview = ProcessInfo.processInfo.environment["SCUI_PREVIEW"] == "1"
    let warmup = 5
    var node: ViewGraphNode<Content, Toolkit>!
    var environment: EnvironmentValues!
    var step = 0
    var started: UInt64 = 0
    var durations: [UInt64] = []
    var ownerBodies = 0
    var bodies = 0
    var layouts = 0
    var commits = 0
    var readers = 1
    var pending: Set<Int> = []

    init(_ backend: Toolkit) {
        self.backend = backend
        precondition(rows >= 3 && samples > 0 && writes > 0)
    }

    func start() {
        let window = backend.createWindow(withDefaultSize: SIMD2(360, 640), id: "state")
        environment = backend.computeRootEnvironment(defaultEnvironment: EnvironmentValues(backend: backend))
            .with(\.window, window)
        node = ViewGraphNode(for: Content(run: self), backend: backend, environment: environment)
        backend.setChild(ofWindow: window, to: node.widget)
        _ = node.computeLayout(proposedSize: .unspecified, environment: environment)
        _ = node.commit()
        backend.show(window: window)
        backend.runInMainThread { self.advance() }
    }

    func committed(row: Int, value: Int) {
        commits += 1
        guard step != 0, value == step, pending.remove(row) != nil, pending.isEmpty else { return }
        // Wait for the enclosing commit (including later siblings) to return.
        backend.runInMainThread { self.advance() }
    }

    func advance() {
        let now = DispatchTime.now().uptimeNanoseconds
        if step > warmup { durations.append(now - started) }
        if durations.count == samples {
            durations.sort()
            let result: [String: Any] = [
                "backend": String(describing: Toolkit.self), "rows": rows, "readers": readers,
                "samples": samples, "writes": writes, "ownerBodies": ownerBodies, "rowBodies": bodies,
                "rowLayouts": layouts, "rowCommits": commits,
                "p50_us": Double(durations[(samples - 1) / 2]) / 1000,
                "p95_us": Double(durations[(samples * 95 + 99) / 100 - 1]) / 1000,
            ]
            let json = try! JSONSerialization.data(withJSONObject: result, options: .sortedKeys)
            print("SCUI_RESULT " + String(decoding: json, as: UTF8.self))
            if preview {
                // Let the toolkit paint the completed case before changing the reader set.
                DispatchQueue.global().asyncAfter(deadline: .now() + 1) { [backend] in
                    backend.runInMainThread { self.nextCase() }
                }
            } else {
                nextCase()
            }
            return
        }
        if step == warmup {
            ownerBodies = 0
            bodies = 0
            layouts = 0
            commits = 0
        }
        step += 1
        pending = Set(0..<readers)
        let binding = node.view.$value
        started = DispatchTime.now().uptimeNanoseconds
        // Only the final value can acknowledge this step. Intermediate writes
        // exercise merging without ever satisfying the completion condition.
        for i in (1..<writes).reversed() { binding.wrappedValue = -i }
        binding.wrappedValue = step
    }

    func nextCase() {
        if readers == rows { exit(0) }
        readers = readers == 1 ? 2 : rows
        step = 0
        durations.removeAll(keepingCapacity: true)
        // The reader set is a structural input, not part of the timed state mutation.
        node.view.readers = readers
        _ = node.computeLayout(proposedSize: .unspecified, environment: environment)
        _ = node.commit()
        advance()
    }
}

private struct Content: View {
    unowned let run: Run
    var readers = 1
    @State var value = 0
    @State var stationary = 0

    var body: some View {
        let _ = run.ownerBodies += 1
        VStack(spacing: 0) {
            ForEach(0..<run.rows) { index in
                Row(run: run, index: index, value: index < readers ? $value : $stationary)
            }
        }
    }
}

private struct Row: View {
    unowned let run: Run
    let index: Int
    @Binding var value: Int

    var body: some View {
        let _ = run.bodies += 1
        Text("Row \(index): \(value)").frame(width: 300.0, height: 36.0)
    }

    func computeLayout<B: BaseAppBackend>(
        _ widget: B.Widget, children: any ViewGraphNodeChildren, proposedSize: ProposedViewSize,
        environment: EnvironmentValues, backend: B
    ) -> ViewLayoutResult {
        run.layouts += 1
        return defaultComputeLayout(widget, children: children, proposedSize: proposedSize,
                                    environment: environment, backend: backend)
    }

    func commit<B: BaseAppBackend>(
        _ widget: B.Widget, children: any ViewGraphNodeChildren, layout: ViewLayoutResult,
        environment: EnvironmentValues, backend: B
    ) {
        defaultCommit(widget, children: children, layout: layout, environment: environment, backend: backend)
        run.committed(row: index, value: value)
    }
}

@main
private struct StateUpdateBenchmark {
    @MainActor private static var activeRun: Run?
    @MainActor static func main() {
        if ProcessInfo.processInfo.environment["SCUI_BINDINGS"] == "1" {
            benchmarkBindings()
            return
        }
        Toolkit.earlySetup()
        let backend = Toolkit()
        let run = Run(backend)
        activeRun = run
        DispatchQueue.global().asyncAfter(deadline: .now() + 60) {
            fatalError("Not all bound rows committed within 60 seconds")
        }
        backend.runMainLoop { run.start() }
        #if !BENCHMARK_VIZ
            dispatchMain()
        #endif
    }
}
