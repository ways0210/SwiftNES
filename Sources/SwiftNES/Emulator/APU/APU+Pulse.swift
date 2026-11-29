extension NES.APU {
    /// Nintendo 2A03 APU Pulse (Square Wave) Channel (`$4000-$4003` for Pulse 1, `$4004-$4007` for Pulse 2).
    ///
    /// Generates a variable-duty pulse wave driven by an 11-bit timer clocked once per
    /// APU cycle (every 2 CPU cycles), modulated by a 4-bit volume envelope, a length
    /// counter, and a hardware period sweep unit.
    struct PulseChannel: Sendable {
        /// Identifies Pulse 1 (`$4000-$4003`, ones'-complement sweep negation) vs
        /// Pulse 2 (`$4004-$4007`, two's-complement sweep negation).
        enum Channel: Sendable {
            case one
            case two
        }

        /// Standard 2A03 8-step duty cycle waveforms indexed by `dutyMode` (`0...3`)
        /// and `dutyStep` (`0...7`):
        /// - `0`: 12.5% (`0 1 0 0 0 0 0 0`)
        /// - `1`: 25.0% (`0 1 1 0 0 0 0 0`)
        /// - `2`: 50.0% (`0 1 1 1 1 0 0 0`)
        /// - `3`: 25.0% negated / 75.0% (`1 0 0 1 1 1 1 1`)
        static let dutyTable: [[UInt8]] = [
            [0, 1, 0, 0, 0, 0, 0, 0],
            [0, 1, 1, 0, 0, 0, 0, 0],
            [0, 1, 1, 1, 1, 0, 0, 0],
            [1, 0, 0, 1, 1, 1, 1, 1]
        ]

        /// Bitmask form of `dutyTable` for branchless, zero-bounds-check hot-path lookup:
        /// bit `dutyStep` is set iff `dutyTable[dutyMode][dutyStep] == 1`.
        private static let dutyMasks: (UInt8, UInt8, UInt8, UInt8) = (
            0b0000_0010, // 0 1 0 0 0 0 0 0
            0b0000_0110, // 0 1 1 0 0 0 0 0
            0b0001_1110, // 0 1 1 1 1 0 0 0
            0b1111_1001  // 1 0 0 1 1 1 1 1
        )

        /// Which pulse channel instance this represents (`.one` or `.two`).
        let channel: Channel

        /// Automatic note-duration counter clocked on half-frame ticks.
        var lengthCounter = LengthCounter()

        /// Volume envelope generator clocked on quarter-frame ticks.
        var envelope = Envelope()

        /// Period sweep unit clocked on half-frame ticks.
        var sweep: Sweep

        /// Selected duty cycle waveform (`0...3`, `$4000`/`$4004` bits 7–6).
        private(set) var dutyMode: UInt8 = 0

        /// Current position in the 8-step duty sequencer (`0...7`).
        private(set) var dutyStep: UInt8 = 0

        /// 11-bit timer reload period (`0...0x7FF`, `$4002`/`$4006` + `$4003`/`$4007` bits 2–0).
        private(set) var timerPeriod: UInt16 = 0

        /// Down-counting timer clocked once per APU cycle (every 2nd CPU cycle).
        private(set) var timerValue: UInt16 = 0

        /// Creates a pulse channel with the appropriate sweep negation mode.
        init(channel: Channel) {
            self.channel = channel
            switch channel {
            case .one:
                self.sweep = Sweep(negateMode: .onesComplement)
            case .two:
                self.sweep = Sweep(negateMode: .twosComplement)
            }
        }

        // MARK: - Register Writes

        /// Writes `$4000` (Pulse 1) or `$4004` (Pulse 2): duty mode, length halt / envelope loop,
        /// constant volume flag, and 4-bit volume / envelope divider period.
        mutating func writeControl(_ value: UInt8) {
            dutyMode = (value >> 6) & 0x03
            lengthCounter.halt = (value & 0x20) != 0
            envelope.configure(value)
        }

        /// Writes `$4001` (Pulse 1) or `$4005` (Pulse 2): sweep enable, divider period,
        /// negate flag, and shift count.
        mutating func writeSweep(_ value: UInt8) {
            sweep.configure(value)
        }

        /// Writes `$4002` (Pulse 1) or `$4006` (Pulse 2): low 8 bits of the 11-bit timer period.
        mutating func writeTimerLow(_ value: UInt8) {
            timerPeriod = (timerPeriod & 0x0700) | UInt16(value)
        }

        /// Writes `$4003` (Pulse 1) or `$4007` (Pulse 2): length counter load index (bits 7–3)
        /// and high 3 bits of the 11-bit timer period (bits 2–0). Also resets the duty sequencer
        /// phase to `0` and restarts the envelope on the next quarter-frame tick.
        mutating func writeTimerHigh(_ value: UInt8) {
            timerPeriod = (timerPeriod & 0x00FF) | (UInt16(value & 0x07) << 8)
            lengthCounter.load(tableIndex: value >> 3)
            dutyStep = 0
            envelope.restart()
        }

        /// Handles bit 0 (Pulse 1) or bit 1 (Pulse 2) of a `$4015` status write.
        mutating func setEnabled(_ enabled: Bool) {
            lengthCounter.setEnabled(enabled)
        }

        // MARK: - Clocking

        /// Advances the pulse timer by one APU cycle (every 2nd CPU cycle).
        ///
        /// When `timerValue` reaches `0`, it reloads from `timerPeriod` and advances
        /// `dutyStep` modulo 8.
        mutating func stepTimer() {
            if timerValue == 0 {
                timerValue = timerPeriod
                dutyStep = (dutyStep &+ 1) & 0x07
            } else {
                timerValue -= 1
            }
        }

        /// Clocks the envelope generator on a quarter-frame tick.
        mutating func clockQuarterFrame() {
            envelope.clock()
        }

        /// Clocks the length counter and sweep unit on a half-frame tick.
        mutating func clockHalfFrame() {
            lengthCounter.clock()
            sweep.clock(period: &timerPeriod)
        }

        // MARK: - Output & Status

        /// `true` while the length counter is non-zero (reflected in `$4015` bit 0/1).
        var isActive: Bool {
            lengthCounter.isActive
        }

        /// Current 4-bit DAC output sample (`0...15`).
        ///
        /// Returns `0` when the length counter is zero, when the sweep unit is muting
        /// (`timerPeriod < 8` or sweep target period `> 0x7FF`), or when the current
        /// duty sequence step is `0`.
        var output: UInt8 {
            guard lengthCounter.isActive,
                  !sweep.isMuting(currentPeriod: timerPeriod) else {
                return 0
            }

            let mask: UInt8 = switch dutyMode {
            case 0: Self.dutyMasks.0
            case 1: Self.dutyMasks.1
            case 2: Self.dutyMasks.2
            default: Self.dutyMasks.3
            }

            guard ((mask >> dutyStep) & 1) != 0 else {
                return 0
            }
            return envelope.output
        }

        // MARK: - Lifecycle

        /// Resets all channel state to cold power-on defaults while preserving `channel`.
        mutating func powerOn() {
            self = PulseChannel(channel: channel)
        }

        /// Performs a warm/soft reset: disables the length counter and silences the channel.
        mutating func softReset() {
            lengthCounter.setEnabled(false)
        }
    }
}
