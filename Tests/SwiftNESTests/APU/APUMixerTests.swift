import Foundation
import Testing
@testable import SwiftNES

@Suite("APU Mixer, Filter & Resampler Tests")
struct APUMixerTests {
    typealias Mixer = NES.APU.Mixer
    typealias AudioFilterChain = NES.APU.AudioFilterChain
    typealias Resampler = NES.APU.Resampler

    // MARK: - Mixer

    @Test("Pulse lookup table matches NESDev non-linear formula")
    func testPulseTableValues() {
        #expect(Mixer.pulseTable.count == 31)
        #expect(Mixer.pulseTable[0] == 0.0)

        let expected1 = Float(95.88 / ((8128.0 / 1.0) + 100.0))
        let expected15 = Float(95.88 / ((8128.0 / 15.0) + 100.0))
        let expected30 = Float(95.88 / ((8128.0 / 30.0) + 100.0))

        #expect(abs(Mixer.pulseTable[1] - expected1) < 1e-6)
        #expect(abs(Mixer.pulseTable[15] - expected15) < 1e-6)
        #expect(abs(Mixer.pulseTable[30] - expected30) < 1e-6)

        // Spot-check approximate NESDev reference values.
        #expect(abs(Mixer.pulseTable[1] - 0.01165) < 0.0005)
        #expect(abs(Mixer.pulseTable[15] - 0.14938) < 0.0005)
        #expect(abs(Mixer.pulseTable[30] - 0.25848) < 0.0005)

        // Verify strict monotonic increase across 0...30.
        for i in 1...30 {
            #expect(Mixer.pulseTable[i] > Mixer.pulseTable[i - 1])
        }
    }

    @Test("Pulse output sums symmetrically and clamps safely out-of-range inputs")
    func testPulseOutputBoundsAndSymmetry() {
        #expect(Mixer.pulseOutput(pulse1: 0, pulse2: 0) == 0.0)
        #expect(Mixer.pulseOutput(pulse1: 15, pulse2: 0) == Mixer.pulseTable[15])
        #expect(Mixer.pulseOutput(pulse1: 0, pulse2: 15) == Mixer.pulseTable[15])
        #expect(Mixer.pulseOutput(pulse1: 7, pulse2: 8) == Mixer.pulseTable[15])
        #expect(Mixer.pulseOutput(pulse1: 15, pulse2: 15) == Mixer.pulseTable[30])

        // Out-of-range inputs clamp safely to table index 30 without overflow.
        #expect(Mixer.pulseOutput(pulse1: 20, pulse2: 20) == Mixer.pulseTable[30])
        #expect(Mixer.pulseOutput(pulse1: 255, pulse2: 255) == Mixer.pulseTable[30])
    }

    @Test("TND output matches NESDev non-linear formula across silence, single max, and combined max")
    func testTNDOutputValues() {
        #expect(Mixer.tndOutput(triangle: 0, noise: 0, dmc: 0) == 0.0)

        let triMax = Mixer.tndOutput(triangle: 15, noise: 0, dmc: 0)
        let expectedTriMax = Float(159.79 / ((1.0 / (15.0 / 8227.0)) + 100.0))
        #expect(abs(triMax - expectedTriMax) < 1e-6)

        let noiseMax = Mixer.tndOutput(triangle: 0, noise: 15, dmc: 0)
        let expectedNoiseMax = Float(159.79 / ((1.0 / (15.0 / 12241.0)) + 100.0))
        #expect(abs(noiseMax - expectedNoiseMax) < 1e-6)

        let dmcMax = Mixer.tndOutput(triangle: 0, noise: 0, dmc: 127)
        let expectedDMCMax = Float(159.79 / ((1.0 / (127.0 / 22638.0)) + 100.0))
        #expect(abs(dmcMax - expectedDMCMax) < 1e-6)

        let combinedMax = Mixer.tndOutput(triangle: 15, noise: 15, dmc: 127)
        let combinedDenom = 15.0 / 8227.0 + 15.0 / 12241.0 + 127.0 / 22638.0
        let expectedCombinedMax = Float(159.79 / ((1.0 / combinedDenom) + 100.0))
        #expect(abs(combinedMax - expectedCombinedMax) < 1e-6)
        #expect(combinedMax >= 0.73 && combinedMax <= 0.75)

        // Non-linear compression: combined output is less than the linear sum of individual outputs.
        #expect(combinedMax < triMax + noiseMax + dmcMax)
    }

    @Test("Total mix returns 0.0 for silence and stays at or below 1.0 at full scale")
    func testFullMixRange() {
        let silence = Mixer.mix(pulse1: 0, pulse2: 0, triangle: 0, noise: 0, dmc: 0)
        #expect(silence == 0.0)

        let fullScale = Mixer.mix(pulse1: 15, pulse2: 15, triangle: 15, noise: 15, dmc: 127)
        #expect(fullScale <= 1.0)
        #expect(fullScale > 0.99)
        #expect(
            abs(
                fullScale
                    - (Mixer.pulseOutput(pulse1: 15, pulse2: 15)
                        + Mixer.tndOutput(triangle: 15, noise: 15, dmc: 127))
            ) < 1e-6
        )
    }

    // MARK: - AudioFilterChain

    @Test("AudioFilterChain blocks constant DC offset toward zero")
    func testFilterChainDCBlocking() {
        var filter = AudioFilterChain(sampleRate: 44_100)
        var lastOutput: Float = 0.0

        for _ in 0..<4_000 {
            lastOutput = filter.process(0.5)
            #expect(lastOutput.isFinite)
        }

        #expect(abs(lastOutput) < 1e-4)
    }

    @Test("AudioFilterChain attenuates Nyquist oscillation while passing 1 kHz sine wave")
    func testFilterChainFrequencyResponse() {
        let sampleRate = 44_100.0

        // 1. Nyquist alternating square wave (+0.5 / -0.5)
        var nyquistFilter = AudioFilterChain(sampleRate: sampleRate)
        var nyquistSteadyPeak: Float = 0.0
        for i in 0..<2_000 {
            let sample: Float = (i % 2 == 0) ? 0.5 : -0.5
            let out = nyquistFilter.process(sample)
            #expect(out.isFinite)
            if i >= 1_000 {
                nyquistSteadyPeak = max(nyquistSteadyPeak, abs(out))
            }
        }
        // First-order 14 kHz LPF at 44.1 kHz attenuates Nyquist amplitude by roughly half (~0.25 for 0.5 input).
        #expect(nyquistSteadyPeak < 0.30)

        // 2. Mid-band 1 kHz sine wave (amplitude 0.5)
        var sineFilter = AudioFilterChain(sampleRate: sampleRate)
        var sineSteadyPeak: Float = 0.0
        for i in 0..<4_000 {
            let phase = 2.0 * Double.pi * 1_000.0 * Double(i) / sampleRate
            let sample = Float(0.5 * sin(phase))
            let out = sineFilter.process(sample)
            #expect(out.isFinite)
            #expect(out >= -1.0 && out <= 1.0)
            if i >= 2_000 {
                sineSteadyPeak = max(sineSteadyPeak, abs(out))
            }
        }
        // 1 kHz passes through 90 Hz HPF + 440 Hz HPF + 14 kHz LPF at ~91% gain (~0.455 for 0.5 input).
        #expect(sineSteadyPeak > 0.40)
        #expect(sineSteadyPeak > nyquistSteadyPeak * 1.4)
    }

    @Test("AudioFilterChain sanitizes non-finite samples, clamps outputs, and resets cleanly")
    func testFilterChainSafetyAndReset() {
        var filter = AudioFilterChain(sampleRate: 44_100)

        let nanOut = filter.process(.nan)
        let infOut = filter.process(.infinity)
        let negInfOut = filter.process(-.infinity)
        #expect(nanOut == 0.0)
        #expect(infOut == 0.0)
        #expect(negInfOut == 0.0)

        // Extreme input must clamp to [-1.0, 1.0].
        let clampedPos = filter.process(100.0)
        #expect(clampedPos <= 1.0 && clampedPos >= -1.0)

        let clampedNeg = filter.process(-100.0)
        #expect(clampedNeg <= 1.0 && clampedNeg >= -1.0)

        // Reset restores identical impulse response to a fresh filter.
        filter.reset()
        var fresh = AudioFilterChain(sampleRate: 44_100)
        for i in 0..<16 {
            let input: Float = (i == 0) ? 0.5 : 0.0
            #expect(filter.process(input) == fresh.process(input))
        }
    }

    @Test("AudioFilterChain configure updates sample rate and ignores invalid rates")
    func testFilterChainConfigure() {
        var filter = AudioFilterChain(sampleRate: 44_100)
        filter.configure(sampleRate: 48_000)

        var reference = AudioFilterChain(sampleRate: 48_000)
        #expect(filter.process(0.5) == reference.process(0.5))

        // Invalid sample rate must not produce NaN or change behavior.
        filter.configure(sampleRate: 0)
        filter.configure(sampleRate: -44_100)
        #expect(filter.process(0.25) == reference.process(0.25))
    }

    // MARK: - Resampler

    @Test("Resampler produces ~735 samples per NTSC frame at 44.1 kHz")
    func testResampler44100SampleCount() {
        var resampler = Resampler(sampleRate: 44_100)

        for cycle in 0..<29_781 {
            let sample: Float = (cycle % 200 < 100) ? 0.25 : 0.0
            resampler.pushCycleSample(sample)
        }

        #expect(resampler.bufferedSampleCount == 735)

        // Running a second frame (total 59,561 cycles = 2 * 29,780.5) yields exact 1,470 samples.
        for cycle in 0..<29_780 {
            let sample: Float = (cycle % 200 < 100) ? 0.25 : 0.0
            resampler.pushCycleSample(sample)
        }
        #expect(resampler.bufferedSampleCount == 1_470)
    }

    @Test("Resampler produces ~800 samples per NTSC frame at 48 kHz")
    func testResampler48000SampleCount() {
        var resampler = Resampler(sampleRate: 48_000)

        for cycle in 0..<29_781 {
            let sample: Float = (cycle % 200 < 100) ? 0.25 : 0.0
            resampler.pushCycleSample(sample)
        }

        #expect(resampler.bufferedSampleCount == 800)

        // Total 59,561 cycles yields exact 1,600 samples at 48 kHz.
        for cycle in 0..<29_780 {
            let sample: Float = (cycle % 200 < 100) ? 0.25 : 0.0
            resampler.pushCycleSample(sample)
        }
        #expect(resampler.bufferedSampleCount == 1_600)
    }

    @Test("Resampler clamps output samples, drains cleanly, and clears state on reset")
    func testResamplerDrainClampAndReset() {
        var resampler = Resampler(sampleRate: 44_100)

        for cycle in 0..<5_000 {
            let extreme: Float = (cycle % 40 < 20) ? 10.0 : -10.0
            resampler.pushCycleSample(extreme)
        }

        #expect(resampler.bufferedSampleCount > 0)

        var drained: [Float] = [99.0, 99.0]
        resampler.drain(into: &drained)

        #expect(resampler.bufferedSampleCount == 0)
        #expect(!drained.isEmpty)
        for sample in drained {
            #expect(sample.isFinite)
            #expect(sample >= -1.0 && sample <= 1.0)
        }

        // Subsequent drain produces empty output.
        resampler.drain(into: &drained)
        #expect(drained.isEmpty)

        // Reset clears buffer and filter/phase state to match a freshly constructed resampler.
        for _ in 0..<2_000 {
            resampler.pushCycleSample(0.5)
        }
        #expect(resampler.bufferedSampleCount > 0)
        resampler.reset()
        #expect(resampler.bufferedSampleCount == 0)

        var fresh = Resampler(sampleRate: 44_100)
        for cycle in 0..<1_000 {
            let input: Float = (cycle % 100 < 50) ? 0.4 : 0.0
            resampler.pushCycleSample(input)
            fresh.pushCycleSample(input)
        }

        var resetSamples: [Float] = []
        var freshSamples: [Float] = []
        resampler.drain(into: &resetSamples)
        fresh.drain(into: &freshSamples)
        #expect(resetSamples == freshSamples)
    }

    @Test("Resampler configure switches sample rate and clearBuffer discards buffered samples")
    func testResamplerConfigureAndClear() {
        var resampler = Resampler(sampleRate: 44_100)
        for _ in 0..<1_000 {
            resampler.pushCycleSample(0.2)
        }
        #expect(resampler.bufferedSampleCount > 0)

        resampler.clearBuffer()
        #expect(resampler.bufferedSampleCount == 0)

        resampler.configure(sampleRate: 48_000)
        #expect(resampler.sampleRate == 48_000)

        // Invalid sample rate is ignored.
        resampler.configure(sampleRate: -1)
        #expect(resampler.sampleRate == 48_000)

        for _ in 0..<29_781 {
            resampler.pushCycleSample(0.1)
        }
        #expect(resampler.bufferedSampleCount == 800)
    }

    @Test("Resampler caps buffer size when never drained")
    func testResamplerBoundsUndrainedBuffer() {
        var resampler = Resampler(sampleRate: 44_100)

        // Push ~25,000 output samples (~1,015,000 CPU cycles) without ever draining.
        for cycle in 0..<1_015_000 {
            resampler.pushCycleSample((cycle & 1 == 0) ? 0.25 : 0.0)
        }

        #expect(resampler.bufferedSampleCount > 0)
        #expect(resampler.bufferedSampleCount <= Resampler.maxBufferedSamples)
    }
}
