extension NES.APU {
    /// Automatic note-duration counter shared by the Pulse, Triangle, and Noise channels.
    ///
    /// Clocked at the half-frame rate (~120 Hz in 4-step mode, ~96 Hz in 5-step mode).
    /// When `counter` reaches `0`, the owning channel is silenced.
    struct LengthCounter: Sendable {
        /// Standard 2A03 32-entry length lookup table indexed by bits 7–3 of the
        /// channel's high-timer / length register.
        static let table: [UInt8] = [
            10, 254, 20,  2, 40,  4, 80,  6,
            160,  8, 60, 10, 14, 12, 26, 14,
            12,  16, 24, 18, 48, 20, 96, 22,
            192, 24, 72, 26, 16, 28, 32, 30
        ]

        /// Whether the channel is enabled in `$4015`.
        private(set) var enabled: Bool = false

        /// Prevents the counter from decrementing when clocked (also controls
        /// envelope looping on Pulse/Noise and linear counter control on Triangle).
        var halt: Bool = false

        /// Remaining half-frame ticks before the channel is silenced.
        private(set) var counter: UInt8 = 0

        /// `true` while the length counter is non-zero.
        var isActive: Bool {
            counter > 0
        }

        init() {}

        /// Updates the channel enable flag from `$4015`.
        /// Disabling the channel immediately zeroes `counter`.
        mutating func setEnabled(_ enabled: Bool) {
            self.enabled = enabled
            if !enabled {
                counter = 0
            }
        }

        /// Loads `counter` from `Self.table` using the 5-bit `tableIndex`,
        /// if and only if the channel is currently enabled.
        mutating func load(tableIndex: UInt8) {
            if enabled {
                counter = Self.table[Int(tableIndex & 0x1F)]
            }
        }

        /// Clocks the length counter on a half-frame tick.
        /// Decrements `counter` when non-zero and not halted.
        mutating func clock() {
            if !halt && counter > 0 {
                counter -= 1
            }
        }

        /// Resets the length counter to its initial disabled/silent state.
        mutating func reset() {
            enabled = false
            counter = 0
            halt = false
        }
    }
}
