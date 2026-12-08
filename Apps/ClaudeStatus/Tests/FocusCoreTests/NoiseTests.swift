import Foundation
import Testing
@testable import FocusCore

let sampleRate = 48_000.0

func rms(_ x: ArraySlice<Float>) -> Double {
    (x.reduce(0.0) { $0 + Double($1) * Double($1) } / Double(x.count)).squareRoot()
}
func rms(_ x: [Float]) -> Double { rms(x[...]) }
func mean(_ x: ArraySlice<Float>) -> Double { x.reduce(0.0) { $0 + Double($1) } / Double(x.count) }

/// Average power at `freq` over Hann-windowed blocks (Goertzel).
func bandPower(_ x: [Float], freq: Double, block: Int = 4096) -> Double {
    let k = (Double(block) * freq / sampleRate).rounded()
    let w = 2 * Double.pi * k / Double(block)
    let coeff = 2 * cos(w)
    var total = 0.0, blocks = 0
    var start = 0
    while start + block <= x.count {
        var s1 = 0.0, s2 = 0.0
        for n in 0..<block {
            let hann = 0.5 - 0.5 * cos(2 * Double.pi * Double(n) / Double(block - 1))
            let s = Double(x[start + n]) * hann + coeff * s1 - s2
            s2 = s1; s1 = s
        }
        total += s1 * s1 + s2 * s2 - coeff * s1 * s2
        blocks += 1
        start += block
    }
    return total / Double(blocks)
}

/// Mean power over several neighbouring frequencies (smooths Goertzel variance).
func band(_ x: [Float], around f: Double) -> Double {
    [0.8, 0.9, 1.0, 1.1, 1.2].map { bandPower(x, freq: f * $0) }.reduce(0, +) / 5
}

@Suite struct NoiseTests {
    static let n = 48_000 * 8

    @Test(arguments: NoiseKind.allCases)
    func boundedAndCalibrated(kind: NoiseKind) {
        var g = NoiseGenerator(kind: kind, seed: 42)
        let x = g.samples(Self.n)
        #expect(x.allSatisfy { $0 >= -1 && $0 <= 1 && $0.isFinite })
        let r = rms(x)
        print("calibration \(kind): rms=\(r) peak=\(x.map(abs).max()!)")
        #expect(r > 0.15 && r < 0.25, "\(kind) rms \(r)")
        // Hardly ever clipped.
        #expect(x.filter { abs($0) >= 1 }.count < x.count / 10_000)
    }

    @Test(arguments: NoiseKind.allCases)
    func noDCOrDrift(kind: NoiseKind) {
        var g = NoiseGenerator(kind: kind, seed: 7)
        let x = g.samples(48_000 * 60)   // one minute
        #expect(abs(mean(x[...])) < 0.01)
        // Per-10-second-window means stay near zero (a pure integrator would wander off).
        let w = 48_000 * 10
        for i in stride(from: 0, to: x.count, by: w) {
            #expect(abs(mean(x[i..<min(i + w, x.count)])) < 0.05, "\(kind) window \(i / w)")
        }
    }

    @Test func spectralTilt() {
        func lowHigh(_ k: NoiseKind) -> Double {
            var g = NoiseGenerator(kind: k, seed: 3)
            let x = g.samples(Self.n)
            return band(x, around: 200) / band(x, around: 6400)
        }
        let white = lowHigh(.white), pink = lowHigh(.pink), brown = lowHigh(.brown)
        print("tilt low/high: white=\(white) pink=\(pink) brown=\(brown)")
        // 200 Hz vs 6400 Hz is 5 octaves: white flat (ratio 1), pink -3 dB/oct (~32x),
        // brown -6 dB/oct (~1024x, less where the leak flattens the lowest frequencies).
        #expect(white > 0.6 && white < 1.6)
        #expect(pink > 12 && pink < 80)
        #expect(brown > 300)
        #expect(brown > pink * 8)
    }

    @Test func deterministicForSeed() {
        var a = NoiseGenerator(kind: .pink, seed: 9), b = NoiseGenerator(kind: .pink, seed: 9)
        #expect(a.samples(1000) == b.samples(1000))
    }
}

@Suite struct MixerTests {
    func run(_ m: inout FocusMixer, seconds: Double, chunk: Int = 512) -> (out: [Float], gains: [Float]) {
        var out: [Float] = [], gains: [Float] = []
        let total = Int(seconds * m.sampleRate)
        var buf = [Float](repeating: 0, count: chunk)
        var done = 0
        while done < total {
            buf.withUnsafeMutableBufferPointer { m.render($0) }
            out += buf
            gains.append(m.gain)
            done += chunk
        }
        return (out, gains)
    }

    @Test func fadesInAndOutWithoutJumps() {
        var m = FocusMixer(kind: .white, sampleRate: sampleRate, seed: 1)
        m.setTarget(0.5, fadeSeconds: 1.0)
        let (out, gains) = run(&m, seconds: 1.2)
        #expect(abs(m.gain - 0.5) < 1e-4)
        // Max gain change per 512-sample chunk is bounded by the ramp rate (0.5 per second).
        let maxStep = zip(gains.dropFirst(), gains).map { abs($0 - $1) }.max()!
        #expect(maxStep <= Float(0.5 * 512 / sampleRate) + 1e-4)
        // First samples are near-silent (no click at start).
        #expect(out.prefix(64).allSatisfy { abs($0) < 0.01 })
        m.setTarget(0, fadeSeconds: 0.5)
        _ = run(&m, seconds: 0.6)
        #expect(m.gain == 0 && m.isSilent)
    }

    @Test func kindSwitchFadesThroughSilence() {
        var m = FocusMixer(kind: .white, sampleRate: sampleRate, seed: 1)
        m.setTarget(0.6, fadeSeconds: 0.2)
        _ = run(&m, seconds: 0.3)
        m.setKind(.brown)
        #expect(m.kind == .brown)
        var minGain: Float = 1, maxStep: Float = 0, last = m.gain
        var buf = [Float](repeating: 0, count: 1)
        for _ in 0..<Int(sampleRate * 0.8) {   // per-sample resolution
            buf.withUnsafeMutableBufferPointer { m.render($0) }
            minGain = min(minGain, m.gain)
            maxStep = max(maxStep, abs(m.gain - last)); last = m.gain
        }
        #expect(minGain == 0)                     // swapped while silent
        #expect(m.generator.kind == .brown)
        #expect(abs(m.gain - 0.6) < 1e-4)         // and came back
        // Down and back up over the switch fade.
        let bound = 0.6 / (FocusMixer.switchFadeSeconds * sampleRate)
        #expect(maxStep <= Float(bound) + 1e-6)
    }

    @Test func fadeTakesItsStatedDurationAtAnyLevel() {
        for level: Float in [0.1, 0.49, 1] {
            var m = FocusMixer(kind: .pink, sampleRate: sampleRate, seed: 2)
            m.setTarget(level, fadeSeconds: 0.01)
            _ = run(&m, seconds: 0.05)
            m.setTarget(0, fadeSeconds: 2)
            for _ in 0..<4 {   // re-asserted every 0.25 s like the app's tick
                _ = run(&m, seconds: 0.25)
                m.setTarget(0, fadeSeconds: 2)
            }
            #expect(m.gain > level * 0.45 && m.gain < level * 0.55, "halfway at level \(level): \(m.gain)")
            _ = run(&m, seconds: 1.02)
            #expect(m.isSilent)
        }
    }

    @Test func switchWhileSilentIsImmediate() {
        var m = FocusMixer(kind: .white, sampleRate: sampleRate)
        m.setKind(.pink)
        #expect(m.generator.kind == .pink)
    }

    @Test func mutedRendersZerosButStillGenerates() {
        var m = FocusMixer(kind: .pink, sampleRate: sampleRate, muted: true, seed: 5)
        m.setTarget(1, fadeSeconds: 0.01)
        let (out, _) = run(&m, seconds: 0.2)
        #expect(out.allSatisfy { $0 == 0 })
        #expect(m.lastOutputPeak == 0)
        #expect(m.lastRMS > 0.1)
    }
}
