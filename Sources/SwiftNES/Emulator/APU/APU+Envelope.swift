extension NES.APU {
    /// Volume envelope generator shared by the Pulse and Noise channels.
    ///
    /// Clocked at the quarter-frame rate (~240 Hz in 4-step mode, ~192 Hz in 5-step mode).
    /// Produces a 4-bit volume level (`0...15`) either from a decaying sawtooth or a
    /// constant volume register.
    struct Envelope: Sendable {
        /// When `true`, `decayLevel` wraps from `0` back to `15` instead of staying at `0`.
        var loop: Bool = false

        /// When `true`, `output` returns `volumeParameter` directly instead of `decayLevel`.
        var constantVolume: Bool = false

        /// 4-bit parameter (`0...15`) acting as the divider reload period in decay mode
        /// or the direct volume level in constant-volume mode.
        var volumeParameter: UInt8 = 0

        /// Set when the channel's 4th register is written; reloads `decayLevel` and `divider`
        /// on the next quarter-frame clock.
        private(set) var startFlag: Bool = false

        /// Divider counter that steps `decayLevel` each time it clocks from `0`.
        private(set) var divider: UInt8 = 0

        /// Current decaying volume level (`0...15`).
        private(set) var decayLevel: UInt8 = 0

        /// Current 4-bit output volume (`0...15`).
        var output: UInt8 {
            constantVolume ? volumeParameter : decayLevel
        }

        init() {}

        /// Configures loop, constant-volume, and 4-bit volume/period parameter from
        /// the channel's control register (`$4000`, `$4004`, or `$400C`).
        mutating func configure(_ value: UInt8) {
            loop = (value & 0x20) != 0
            constantVolume = (value & 0x10) != 0
            volumeParameter = value & 0x0F
        }

        /// Marks the envelope to restart on the next quarter-frame clock.
        mutating func restart() {
            startFlag = true
        }

        /// Clocks the envelope generator on a quarter-frame tick.
        mutating func clock() {
            if startFlag {
                startFlag = false
                decayLevel = 15
                divider = volumeParameter
            } else if divider == 0 {
                divider = volumeParameter
                if decayLevel > 0 {
                    decayLevel -= 1
                } else if loop {
                    decayLevel = 15
                }
            } else {
                divider -= 1
            }
        }

        /// Resets all envelope state to zero.
        mutating func reset() {
            loop = false
            constantVolume = false
            volumeParameter = 0
            startFlag = false
            divider = 0
            decayLevel = 0
        }
    }
}
