import Foundation

/// Only frames need to retain a presentation position. Store it with the
/// mounted child, not the short-lived view value produced by body.
@MainActor
final class FrameChildren<Child: View>: TupleViewChildren1<Child> {
    private var displayed: SIMD2<Int>?
    private var destination: SIMD2<Int>?
    private var generation: UInt64 = 0

    func place<B: BaseAppBackend>(at position: SIMD2<Int>, in widget: B.Widget, backend: B) {
        guard position != destination else { return }
        generation &+= 1
        destination = position
        guard let from = displayed, from != position, let animation = Animation.current,
            animation.duration > 0, animation.duration.isFinite
        else {
            displayed = position
            backend.setPosition(ofChildAt: 0, in: widget, to: position)
            return
        }
        let clock = animation.clock ?? BackendAnimationClock(backend)
        let start = clock.now
        let version = generation
        // Layout has already committed the final size and alignment. Ticks
        // change only the presentation coordinate. Interrupted runs restart
        // at the last displayed pixel, not their previous destination.
        @MainActor func tick(_ owner: FrameChildren<Child>) {
            guard owner.generation == version else { return }
            let progress = animation.progress(elapsed: clock.now - start)
            let point = SIMD2<Double>(from) + (SIMD2<Double>(position) - SIMD2<Double>(from)) * progress
            let pixel = progress == 1 ? position : SIMD2<Int>(point.rounded(.toNearestOrAwayFromZero))
            if pixel != owner.displayed {
                owner.displayed = pixel
                backend.setPosition(ofChildAt: 0, in: widget, to: pixel)
                backend.showUpdate(of: widget)
            }
            if progress < 1 {
                clock.next { [weak owner] in
                    if let owner { tick(owner) }
                }
            }
        }
        clock.next { [weak self] in
            if let self { tick(self) }
        }
    }
}
