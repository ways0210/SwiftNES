extension NES.APU {
    /// Non-linear NES 2A03 audio DAC mixer implementing the NESDev Wiki formulas.
    ///
    /// The pulse channels and the triangle/noise/DMC (TND) channels each feed
    /// separate resistor-ladder DACs with non-linear compression, which are then
    /// summed into a unipolar mono signal in `[0.0, ~1.0]`.
    struct Mixer: Sendable {
        /// Precomputed lookup table for combined pulse channels (`pulse1 + pulse2` in `0...30`).
        ///
        /// Formula: `95.88 / ((8128.0 / n) + 100.0)` for `n` in `1...30`, and `0.0` for `n == 0`.
        static let pulseTable: [Float] = {
            var table = [Float](repeating: 0.0, count: 31)
            for n in 1...30 {
                table[n] = Float(95.88 / ((8128.0 / Double(n)) + 100.0))
            }
            return table
        }()

        /// Returns the non-linear mixed output for the two pulse channels.
        ///
        /// Clamps `Int(pulse1) + Int(pulse2)` safely into `0...30`.
        static func pulseOutput(pulse1: UInt8, pulse2: UInt8) -> Float {
            let sum = Int(pulse1) + Int(pulse2)
            let clamped = min(max(sum, 0), 30)
            return pulseTable[clamped]
        }

        private static let invTriangleWeight: Double = 1.0 / 8227.0
        private static let invNoiseWeight: Double = 1.0 / 12241.0
        private static let invDMCWeight: Double = 1.0 / 22638.0

        /// Returns the non-linear mixed output for the triangle, noise, and DMC channels.
        ///
        /// Uses the exact NESDev non-linear formula:
        /// `159.79 / ((1.0 / (triangle/8227 + noise/12241 + dmc/22638)) + 100.0)`.
        static func tndOutput(triangle: UInt8, noise: UInt8, dmc: UInt8) -> Float {
            if triangle == 0 && noise == 0 && dmc == 0 {
                return 0.0
            }
            let denom = Double(triangle) * invTriangleWeight
                + Double(noise) * invNoiseWeight
                + Double(dmc) * invDMCWeight
            guard denom > 0.0 else { return 0.0 }
            return Float(159.79 / ((1.0 / denom) + 100.0))
        }

        /// Mixes all five NES 2A03 channels into a single unipolar mono sample.
        static func mix(
            pulse1: UInt8,
            pulse2: UInt8,
            triangle: UInt8,
            noise: UInt8,
            dmc: UInt8
        ) -> Float {
            pulseOutput(pulse1: pulse1, pulse2: pulse2)
                + tndOutput(triangle: triangle, noise: noise, dmc: dmc)
        }
    }
}
