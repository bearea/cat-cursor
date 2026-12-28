import CoreGraphics

/// The simulation runs at 60 Hz even when drawing less often. This preserves
/// input latency, one-frame sound cues and the physics engine's 50 ms dt cap.
public struct RenderCadence {
    private var lastPointer: CGPoint?
    private var lastClip: CatClip?
    private var skipped = 0

    public init() {}

    public mutating func shouldDraw(clip: CatClip, pointer: CGPoint) -> Bool {
        defer {
            lastPointer = pointer
            lastClip = clip
        }
        let stride: Int
        switch clip {
        case .sleep: stride = 6
        case .sit, .idle: stride = 2
        default: stride = 1
        }
        if pointer != lastPointer || clip != lastClip || skipped + 1 >= stride {
            skipped = 0
            return true
        }
        skipped += 1
        return false
    }
}
