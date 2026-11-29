extension NES.APU {
    /// First-order discrete RC high-pass IIR filter using pure Swift arithmetic.
    ///
    /// Difference equation: `y[n] = alpha * (y[n-1] + x[n] - x[n-1])`
    /// where `rc = 1 / (2 * pi * cutoffHz)`, `dt = 1 / sampleRate`, and `alpha = rc / (rc + dt)`.
    struct FirstOrderHighPassFilter: Sendable {
        /// Threshold below which filter state is flushed to zero to prevent subnormal slowdowns.
        private static let denormalThreshold: Float = 1e-20

        /// Cutoff frequency in Hz.
        private(set) var cutoffHz: Double

        /// Precomputed filter coefficient `rc / (rc + dt)`.
        private(set) var alpha: Float

        private var prevX: Float = 0.0
        private var prevY: Float = 0.0

        init(cutoffHz: Double, sampleRate: Double) {
            self.cutoffHz = cutoffHz
            self.alpha = Self.computeAlpha(cutoffHz: cutoffHz, sampleRate: sampleRate)
        }

        mutating func configure(sampleRate: Double) {
            guard sampleRate > 0 else { return }
            alpha = Self.computeAlpha(cutoffHz: cutoffHz, sampleRate: sampleRate)
        }

        mutating func process(_ x: Float) -> Float {
            let input: Float = x.isFinite ? x : 0.0
            var y = alpha * (prevY + input - prevX)
            if !y.isFinite || abs(y) < Self.denormalThreshold {
                y = 0.0
            }
            prevX = input
            prevY = y
            return y
        }

        mutating func reset() {
            prevX = 0.0
            prevY = 0.0
        }

        private static func computeAlpha(cutoffHz: Double, sampleRate: Double) -> Float {
            guard cutoffHz > 0, sampleRate > 0 else { return 1.0 }
            let rc = 1.0 / (2.0 * Double.pi * cutoffHz)
            let dt = 1.0 / sampleRate
            return Float(rc / (rc + dt))
        }
    }

    /// First-order discrete RC low-pass IIR filter using pure Swift arithmetic.
    ///
    /// Difference equation: `y[n] = y[n-1] + alpha * (x[n] - y[n-1])`
    /// where `rc = 1 / (2 * pi * cutoffHz)`, `dt = 1 / sampleRate`, and `alpha = dt / (rc + dt)`.
    struct FirstOrderLowPassFilter: Sendable {
        /// Threshold below which filter state is flushed to zero to prevent subnormal slowdowns.
        private static let denormalThreshold: Float = 1e-20

        /// Cutoff frequency in Hz.
        private(set) var cutoffHz: Double

        /// Precomputed filter coefficient `dt / (rc + dt)`.
        private(set) var alpha: Float

        private var prevY: Float = 0.0

        init(cutoffHz: Double, sampleRate: Double) {
            self.cutoffHz = cutoffHz
            self.alpha = Self.computeAlpha(cutoffHz: cutoffHz, sampleRate: sampleRate)
        }

        mutating func configure(sampleRate: Double) {
            guard sampleRate > 0 else { return }
            alpha = Self.computeAlpha(cutoffHz: cutoffHz, sampleRate: sampleRate)
        }

        mutating func process(_ x: Float) -> Float {
            let input: Float = x.isFinite ? x : 0.0
            var y = prevY + alpha * (input - prevY)
            if !y.isFinite || abs(y) < Self.denormalThreshold {
                y = 0.0
            }
            prevY = y
            return y
        }

        mutating func reset() {
            prevY = 0.0
        }

        private static func computeAlpha(cutoffHz: Double, sampleRate: Double) -> Float {
            guard cutoffHz > 0, sampleRate > 0 else { return 1.0 }
            let rc = 1.0 / (2.0 * Double.pi * cutoffHz)
            let dt = 1.0 / sampleRate
            return Float(dt / (rc + dt))
        }
    }

    /// Authentic NES analog output filter chain:
    /// 1. First-order high-pass at 90 Hz (DC blocking / coupling capacitor)
    /// 2. First-order high-pass at 440 Hz (NES RF/AV stage shaping)
    /// 3. First-order low-pass at 14 kHz (high-frequency roll-off)
    struct AudioFilterChain: Sendable {
        static let highPass90CutoffHz: Double = 90.0
        static let highPass440CutoffHz: Double = 440.0
        static let lowPass14kCutoffHz: Double = 14_000.0

        private var highPass90: FirstOrderHighPassFilter
        private var highPass440: FirstOrderHighPassFilter
        private var lowPass14k: FirstOrderLowPassFilter

        init(sampleRate: Double = NES.APU.defaultSampleRate) {
            let validSampleRate = sampleRate > 0 ? sampleRate : NES.APU.defaultSampleRate
            self.highPass90 = FirstOrderHighPassFilter(
                cutoffHz: Self.highPass90CutoffHz,
                sampleRate: validSampleRate
            )
            self.highPass440 = FirstOrderHighPassFilter(
                cutoffHz: Self.highPass440CutoffHz,
                sampleRate: validSampleRate
            )
            self.lowPass14k = FirstOrderLowPassFilter(
                cutoffHz: Self.lowPass14kCutoffHz,
                sampleRate: validSampleRate
            )
        }

        mutating func configure(sampleRate: Double) {
            guard sampleRate > 0 else { return }
            highPass90.configure(sampleRate: sampleRate)
            highPass440.configure(sampleRate: sampleRate)
            lowPass14k.configure(sampleRate: sampleRate)
        }

        mutating func process(_ sample: Float) -> Float {
            let input: Float = sample.isFinite ? sample : 0.0
            var y = highPass90.process(input)
            y = highPass440.process(y)
            y = lowPass14k.process(y)
            guard y.isFinite else { return 0.0 }
            return min(max(y, -1.0), 1.0)
        }

        mutating func reset() {
            highPass90.reset()
            highPass440.reset()
            lowPass14k.reset()
        }
    }
}
