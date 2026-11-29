extension NES.APU {
    /// Nintendo 2A03 APU Noise Channel (`$400C`, `$400E`, `$400F`).
    ///
    /// Generates pseudo-random noise using a 15-bit linear-feedback shift register (LFSR)
    /// clocked by a programmable divider, gated by a length counter and shaped by a
    /// 4-bit volume envelope. Supports both long 32,767-step white noise (mode 0) and
    /// short 93-step metallic/periodic noise (mode 1).
    struct NoiseChannel: Sendable {
        /// NTSC noise timer periods in CPU cycles, indexed by `$400E` bits 3–0.
        static let periodTable: [UInt16] = [
            4, 8, 16, 32, 64, 96, 128, 160,
            202, 254, 380, 508, 762, 1016, 2034, 4068
        ]

        /// Note-duration counter clocked at the half-frame rate.
        var lengthCounter = LengthCounter()

        /// Volume envelope generator clocked at the quarter-frame rate.
        var envelope = Envelope()

        /// LFSR feedback mode (`$400E` bit 7):
        /// `false` = long 32,767-step sequence (bit 0 XOR bit 1),
        /// `true` = short 93-step metallic sequence (bit 0 XOR bit 6).
        private(set) var mode: Bool = false

        /// Selected index into `periodTable` (`$400E` bits 3–0, `0...15`).
        private(set) var periodIndex: UInt8 = 0

        /// Current timer reload period in CPU cycles.
        private(set) var timerPeriod: UInt16 = NoiseChannel.periodTable[0]

        /// Down-counting timer clocked once per CPU cycle.
        private(set) var timerValue: UInt16 = 0

        /// 15-bit linear-feedback shift register. Must initialize to `1` on power-on
        /// so the LFSR does not lock up in the all-zero state.
        private(set) var shiftRegister: UInt16 = 1

        /// Whether the noise channel's length counter is currently non-zero (`$4015` bit 3).
        var isActive: Bool {
            lengthCounter.isActive
        }

        /// Current 4-bit mixer output (`0...15`).
        ///
        /// Returns `0` when LFSR bit 0 is `1` or the length counter is zero;
        /// otherwise returns the current envelope volume (`0...15`).
        var output: UInt8 {
            if (shiftRegister & 1) != 0 || !lengthCounter.isActive {
                return 0
            }
            return envelope.output
        }

        init() {}

        // MARK: - Register Writes

        /// Writes `$400C` (length counter halt / envelope loop, constant volume flag,
        /// and 4-bit volume / envelope period parameter).
        mutating func writeControl(_ value: UInt8) {
            lengthCounter.halt = (value & 0x20) != 0
            envelope.configure(value)
        }

        /// Writes `$400E` (noise mode flag in bit 7 and NTSC period table index in bits 3–0).
        mutating func writeModeAndPeriod(_ value: UInt8) {
            mode = (value & 0x80) != 0
            periodIndex = value & 0x0F
            timerPeriod = Self.periodTable[Int(periodIndex)]
        }

        /// Writes `$400F` (length counter load from bits 7–3 and envelope restart).
        mutating func writeLength(_ value: UInt8) {
            lengthCounter.load(tableIndex: value >> 3)
            envelope.restart()
        }

        /// Updates the channel enable state from `$4015` bit 3.
        /// Disabling immediately zeroes the length counter.
        mutating func setEnabled(_ enabled: Bool) {
            lengthCounter.setEnabled(enabled)
        }

        // MARK: - Clocking

        /// Advances the noise timer by one **CPU cycle**.
        ///
        /// When `timerValue` reaches `0`, reloads `timerValue` to `timerPeriod - 1`
        /// (so the LFSR shifts once every `timerPeriod` CPU cycles) and clocks the
        /// 15-bit shift register using either bit 1 (mode 0) or bit 6 (mode 1) as the tap.
        mutating func stepTimer() {
            if timerValue == 0 {
                timerValue = timerPeriod - 1
                let tapBit: UInt16 = mode ? ((shiftRegister >> 6) & 1) : ((shiftRegister >> 1) & 1)
                let feedback = (shiftRegister & 1) ^ tapBit
                shiftRegister = (shiftRegister >> 1) | (feedback << 14)
            } else {
                timerValue -= 1
            }
        }

        /// Clocks the envelope generator on a quarter-frame tick.
        mutating func clockQuarterFrame() {
            envelope.clock()
        }

        /// Clocks the length counter on a half-frame tick.
        mutating func clockHalfFrame() {
            lengthCounter.clock()
        }

        // MARK: - Lifecycle

        /// Resets the noise channel to its cold power-on state (`shiftRegister = 1`).
        mutating func powerOn() {
            self = NoiseChannel()
        }

        /// Performs a warm/soft reset per 2A03 hardware behavior.
        ///
        /// Disables and zeroes the length counter while keeping `shiftRegister` non-zero.
        mutating func softReset() {
            lengthCounter.setEnabled(false)
            if shiftRegister == 0 {
                shiftRegister = 1
            }
        }
    }
}
