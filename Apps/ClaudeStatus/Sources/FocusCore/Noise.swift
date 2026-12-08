import Foundation

public enum NoiseKind: String, Codable, CaseIterable, Sendable {
    case white, pink, brown

    public var title: String { rawValue.capitalized }
}

/// Generates white, pink or brown noise sample by sample. Pure and deterministic for a
/// given seed. Output is bounded to [-1, 1] and calibrated to a similar RMS (~0.2) for
/// all three kinds, so switching does not jump in loudness.
public struct NoiseGenerator: Sendable {
    public private(set) var kind: NoiseKind
    private var rng: UInt64
    // Pink (Paul Kellet's refined filter) state.
    private var b0: Float = 0, b1: Float = 0, b2: Float = 0, b3: Float = 0, b4: Float = 0, b5: Float = 0, b6: Float = 0
    // Brown (leaky integrator) state.
    private var brown: Float = 0

    /// Output scale per kind (calibrated in FocusCoreTests to RMS ≈ 0.2).
    static let whiteScale: Float = 0.35
    static let pinkScale: Float = 0.111
    static let brownScale: Float = 3.1
    /// Leak of the brown integrator: removes DC drift (a pure integrator would wander).
    static let brownLeak: Float = 0.02

    public init(kind: NoiseKind, seed: UInt64 = UInt64.random(in: 1...UInt64.max)) {
        self.kind = kind
        self.rng = seed == 0 ? 0x9E37_79B9_7F4A_7C15 : seed
    }

    /// Changes the kind and resets filter state (call while silent).
    public mutating func setKind(_ k: NoiseKind) {
        kind = k
        b0 = 0; b1 = 0; b2 = 0; b3 = 0; b4 = 0; b5 = 0; b6 = 0; brown = 0
    }

    /// Uniform in [-1, 1) (xorshift64*).
    @inline(__always)
    mutating func uniform() -> Float {
        rng ^= rng >> 12; rng ^= rng << 25; rng ^= rng >> 27
        let x = rng &* 0x2545_F491_4F6C_DD1D
        return Float(x >> 40) / Float(1 << 23) - 1
    }

    @inline(__always)
    public mutating func next() -> Float {
        let w = uniform()
        let v: Float
        switch kind {
        case .white:
            v = w * Self.whiteScale
        case .pink:
            b0 = 0.99886 * b0 + w * 0.0555179
            b1 = 0.99332 * b1 + w * 0.0750759
            b2 = 0.96900 * b2 + w * 0.1538520
            b3 = 0.86650 * b3 + w * 0.3104856
            b4 = 0.55000 * b4 + w * 0.5329522
            b5 = -0.7616 * b5 - w * 0.0168980
            let p = b0 + b1 + b2 + b3 + b4 + b5 + b6 + w * 0.5362
            b6 = w * 0.115926
            v = p * Self.pinkScale
        case .brown:
            brown = (brown + Self.brownLeak * w) / (1 + Self.brownLeak)
            v = brown * Self.brownScale
        }
        return max(-1, min(1, v))
    }

    public mutating func fill(_ out: UnsafeMutableBufferPointer<Float>) {
        for i in out.indices { out[i] = next() }
    }

    public mutating func samples(_ count: Int) -> [Float] {
        var a = [Float](repeating: 0, count: count)
        a.withUnsafeMutableBufferPointer { fill($0) }
        return a
    }
}

/// Noise generator + click-free gain ramp + click-free kind switching. Runs on the
/// audio thread (behind a lock in the app); pure, so it is unit-tested offline.
public struct FocusMixer: Sendable {
    public private(set) var generator: NoiseGenerator
    public let sampleRate: Double
    /// Current linear gain (ramps toward `target`).
    public private(set) var gain: Float = 0
    public private(set) var target: Float = 0
    /// Duration of the current transition: the ramp from the gain at `setTarget` time to
    /// the target takes this long, whatever the distance (so "fade out over 5 s" is 5 s).
    public private(set) var fadeSeconds: Double = 1.5
    /// Per-sample gain step of the current ramp.
    private var step: Float = 0
    /// Smallest distance a ramp is sized for, so tiny changes do not crawl.
    static let minRampDistance: Float = 0.05
    /// Kind to switch to once the current one has faded out.
    public private(set) var pendingKind: NoiseKind?
    /// Debug silent mode: everything runs, but the output buffer is zeros.
    public var muted: Bool
    /// RMS of the generated (pre-mute) signal and peak of the written output, last buffer.
    public private(set) var lastRMS: Float = 0
    public private(set) var lastOutputPeak: Float = 0

    public static let switchFadeSeconds = 0.3

    public init(kind: NoiseKind, sampleRate: Double, muted: Bool = false, seed: UInt64 = UInt64.random(in: 1...UInt64.max)) {
        generator = NoiseGenerator(kind: kind, seed: seed)
        self.sampleRate = sampleRate
        self.muted = muted
    }

    public var kind: NoiseKind { pendingKind ?? generator.kind }
    public var isSilent: Bool { gain == 0 && target == 0 }

    public mutating func setTarget(_ t: Float, fadeSeconds: Double) {
        let t = max(0, min(1, t))
        // Re-asserting the same transition (the app re-evaluates its policy on every tick)
        // must not re-size the ramp, or the fade would stretch out.
        if t == target && fadeSeconds == self.fadeSeconds { return }
        target = t
        self.fadeSeconds = max(0.01, fadeSeconds)
        step = rampStep(distance: abs(target - gain), seconds: self.fadeSeconds)
    }

    private func rampStep(distance: Float, seconds: Double) -> Float {
        max(distance, Self.minRampDistance) / Float(seconds * sampleRate)
    }

    /// Switches with a short fade out → swap → fade in (immediate if silent).
    public mutating func setKind(_ k: NoiseKind) {
        if k == generator.kind { pendingKind = nil; return }
        if gain == 0 { generator.setKind(k); pendingKind = nil } else {
            pendingKind = k
            switchStep = rampStep(distance: gain, seconds: Self.switchFadeSeconds)
        }
    }
    private var switchStep: Float = 0

    public mutating func render(_ out: UnsafeMutableBufferPointer<Float>) {
        var sumSq: Float = 0, peak: Float = 0
        for i in out.indices {
            let switching = pendingKind != nil
            let goal = switching ? 0 : target
            let step = switching ? switchStep : self.step
            if gain < goal { gain = min(goal, gain + step) } else if gain > goal { gain = max(goal, gain - step) }
            if switching && gain == 0, let k = pendingKind {
                generator.setKind(k)
                pendingKind = nil
                // Back up to the target over the switch fade.
                self.step = rampStep(distance: target, seconds: Self.switchFadeSeconds)
            }
            let s = gain == 0 ? 0 : generator.next() * gain
            sumSq += s * s
            let o: Float = muted ? 0 : s
            peak = max(peak, abs(o))
            out[i] = o
        }
        lastRMS = out.isEmpty ? 0 : (sumSq / Float(out.count)).squareRoot()
        lastOutputPeak = peak
    }
}
