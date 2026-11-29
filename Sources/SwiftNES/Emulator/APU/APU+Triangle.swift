extension NES.APU {
    /// Nintendo 2A03 APU Triangle Channel (`$4008`, `$400A`, `$400B`).
    ///
    /// Generates a quantized 32-step triangle wave (`15...0, 0...15`) clocked at
    /// the full CPU clock rate (twice as fast as the Pulse channels). Controlled
    /// by both a standard `LengthCounter` and a quarter-frame linear counter.
    struct TriangleChannel: Sendable {
        /// 32-step 4-bit triangle waveform DAC sequence (`15 -> 0`, `0 -> 15`).
        static let sequence: [UInt8] = [
            15, 14, 13, 12, 11, 10,  9,  8,
             7,  6,  5,  4,  3,  2,  1,  0,
             0,  1,  2,  3,  4,  5,  6,  7,
             8,  9, 10, 11, 12, 13, 14, 15
        ]

        /// Half-frame note duration counter (`$400B` bits 7–3, `$4015` bit 2).
        var lengthCounter = LengthCounter()

        /// Linear counter control flag (`$4008` bit 7); also drives `lengthCounter.halt`.
        private(set) var linearControlFlag: Bool = false

        /// 7-bit reload value for the linear counter (`$4008` bits 6–0, `0...127`).
        private(set) var linearReloadValue: UInt8 = 0

        /// Current quarter-frame linear counter value (`0...127`).
        private(set) var linearCounter: UInt8 = 0

        /// Set on `$400B` writes; causes `linearCounter` to reload on the next quarter frame.
        private(set) var linearReloadFlag: Bool = false

        /// 11-bit timer reload period (`0...0x7FF`), formed by `$400A` (low 8) and `$400B` (high 3).
        private(set) var timerPeriod: UInt16 = 0

        /// Current down-counting timer value, clocked every CPU cycle.
        private(set) var timerValue: UInt16 = 0

        /// Current position in the 32-step triangle waveform table (`0...31`).
        private(set) var sequenceStep: UInt8 = 0

        /// `true` while the length counter is non-zero (`$4015` bit 2 status).
        var isActive: Bool {
            lengthCounter.isActive
        }

        /// Current 4-bit DAC output (`0...15`).
        ///
        /// Hardware accuracy: when either the length counter or linear counter is
        /// zero, the sequencer halts and holds its last output level rather than
        /// snapping to `0`, avoiding audible clicks/pops.
        var output: UInt8 {
            Self.sequence[Int(sequenceStep)]
        }

        init() {}

        // MARK: - Register Writes

        /// Writes `$4008` (linear counter control / length counter halt and 7-bit reload value).
        mutating func writeLinearControl(_ value: UInt8) {
            linearControlFlag = (value & 0x80) != 0
            lengthCounter.halt = linearControlFlag
            linearReloadValue = value & 0x7F
        }

        /// Writes `$400A` (low 8 bits of the 11-bit timer period).
        mutating func writeTimerLow(_ value: UInt8) {
            timerPeriod = (timerPeriod & 0x0700) | UInt16(value)
        }

        /// Writes `$400B` (high 3 bits of timer period, length counter load, and linear reload flag).
        mutating func writeTimerHigh(_ value: UInt8) {
            timerPeriod = (timerPeriod & 0x00FF) | (UInt16(value & 0x07) << 8)
            lengthCounter.load(tableIndex: value >> 3)
            linearReloadFlag = true
        }

        /// Handles bit 2 of a `$4015` status/enable write.
        mutating func setEnabled(_ enabled: Bool) {
            lengthCounter.setEnabled(enabled)
        }

        // MARK: - Clocking

        /// Advances the triangle timer by one CPU cycle.
        ///
        /// Reloads `timerValue` from `timerPeriod` upon reaching `0`, advancing
        /// `sequenceStep` every `timerPeriod + 1` CPU cycles while both counters
        /// are non-zero and `timerPeriod >= 2` (suppressing ultrasonic aliasing).
        mutating func stepTimer() {
            if timerValue == 0 {
                timerValue = timerPeriod
                if lengthCounter.isActive && linearCounter > 0 && timerPeriod >= 2 {
                    sequenceStep = (sequenceStep &+ 1) & 0x1F
                }
            } else {
                timerValue &-= 1
            }
        }

        /// Clocks the linear counter on a quarter-frame tick.
        mutating func clockQuarterFrame() {
            if linearReloadFlag {
                linearCounter = linearReloadValue
            } else if linearCounter > 0 {
                linearCounter -= 1
            }

            if !linearControlFlag {
                linearReloadFlag = false
            }
        }

        /// Clocks the length counter on a half-frame tick.
        mutating func clockHalfFrame() {
            lengthCounter.clock()
        }

        // MARK: - Lifecycle

        /// Resets all triangle channel state to its cold power-on defaults.
        mutating func powerOn() {
            self = TriangleChannel()
        }

        /// Performs a warm/soft reset per 2A03 hardware behavior.
        ///
        /// Disables the length counter and clears linear counter state while
        /// preserving `sequenceStep` so the DAC holds its level without popping.
        mutating func softReset() {
            lengthCounter.setEnabled(false)
            linearCounter = 0
            linearReloadFlag = false
        }
    }
}
