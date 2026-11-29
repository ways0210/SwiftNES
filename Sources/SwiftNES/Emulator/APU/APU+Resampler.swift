extension NES.APU {
    /// Downsamples per-CPU-cycle mixed APU samples to the target PCM output sample rate
    /// using a box-averaging decimator followed by the NES analog filter chain.
    struct Resampler: Sendable {
        /// Initial reserved capacity for the reusable output buffer (covers >2 frames at 48 kHz).
        static let defaultBufferCapacity = 2_048

        /// Maximum buffered sample count before older samples are discarded, preventing
        /// unbounded memory growth if a headless caller never drains audio.
        static let maxBufferedSamples = 16_384

        /// Current PCM output sample rate in Hz.
        private(set) var sampleRate: Double

        /// Effective CPU clock rate in Hz used to compute sample pacing.
        private(set) var cpuClockRate: Double

        private var phaseAccumulator: Double = 0.0
        private var sampleSum: Float = 0.0
        private var sampleCount: Int = 0
        private var filterChain: AudioFilterChain
        private var buffer: [Float]

        /// Number of filtered mono PCM samples currently buffered for draining.
        var bufferedSampleCount: Int { buffer.count }

        init(
            sampleRate: Double = NES.APU.defaultSampleRate,
            cpuClockRate: Double = NES.APU.paced60FPSCPUClockRate
        ) {
            let validSampleRate = sampleRate > 0 ? sampleRate : NES.APU.defaultSampleRate
            let validClockRate = cpuClockRate > 0 ? cpuClockRate : NES.APU.paced60FPSCPUClockRate
            self.sampleRate = validSampleRate
            self.cpuClockRate = validClockRate
            self.filterChain = AudioFilterChain(sampleRate: validSampleRate)
            self.buffer = []
            self.buffer.reserveCapacity(Self.defaultBufferCapacity)
        }

        /// Updates the target output sample rate and reconfigures the analog filter chain.
        mutating func configure(sampleRate: Double) {
            guard sampleRate > 0, sampleRate != self.sampleRate else { return }
            self.sampleRate = sampleRate
            self.phaseAccumulator = 0.0
            self.sampleSum = 0.0
            self.sampleCount = 0
            self.filterChain.configure(sampleRate: sampleRate)
        }

        /// Pushes one CPU-cycle unipolar mixed sample into the box-averaging decimator.
        mutating func pushCycleSample(_ mixedSample: Float) {
            sampleSum += mixedSample
            sampleCount += 1
            phaseAccumulator += sampleRate

            if phaseAccumulator >= cpuClockRate {
                let averaged = sampleSum / Float(sampleCount)
                sampleSum = 0.0
                sampleCount = 0

                while phaseAccumulator >= cpuClockRate {
                    phaseAccumulator -= cpuClockRate
                    let filtered = filterChain.process(averaged)
                    appendSample(filtered)
                }
            }
        }

        /// Copies all buffered PCM samples into `destination` and clears the internal buffer
        /// while retaining capacity on both arrays.
        mutating func drain(into destination: inout [Float]) {
            destination.removeAll(keepingCapacity: true)
            destination.append(contentsOf: buffer)
            buffer.removeAll(keepingCapacity: true)
        }

        /// Discards all buffered PCM samples while retaining allocated buffer capacity.
        mutating func clearBuffer() {
            buffer.removeAll(keepingCapacity: true)
        }

        /// Resets the box-filter accumulator, fractional phase, analog filter state,
        /// and clears the sample buffer.
        mutating func reset() {
            sampleSum = 0.0
            sampleCount = 0
            phaseAccumulator = 0.0
            filterChain.reset()
            buffer.removeAll(keepingCapacity: true)
        }

        private mutating func appendSample(_ sample: Float) {
            if buffer.count >= Self.maxBufferedSamples {
                buffer.removeFirst(Self.maxBufferedSamples / 2)
            }
            buffer.append(sample)
        }
    }
}
