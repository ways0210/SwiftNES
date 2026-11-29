extension NES.APU {
    /// Period sweep unit for the two Pulse channels (`$4001` / `$4005`).
    ///
    /// Clocked at the half-frame rate. Continuously computes a target period and mutes
    /// the channel whenever the current period is `< 8` or the target period exceeds `$7FF`,
    /// regardless of whether the sweep unit is enabled.
    struct Sweep: Sendable {
        /// Negation arithmetic used when sweeping upward in pitch (`negate == true`).
        ///
        /// - `onesComplement`: Pulse 1 subtracts `change + 1` (adder carry-in = 0).
        /// - `twosComplement`: Pulse 2 subtracts `change` (adder carry-in = 1).
        enum NegateMode: Sendable {
            case onesComplement
            case twosComplement
        }

        /// Channel-specific negation mode (`onesComplement` for Pulse 1, `twosComplement` for Pulse 2).
        let negateMode: NegateMode

        /// Whether period updates are enabled (bit 7).
        private(set) var enabled: Bool = false

        /// 3-bit divider reload period (bits 6–4).
        private(set) var period: UInt8 = 0

        /// Sweep direction flag (bit 3): `true` sweeps toward shorter periods (higher pitch).
        private(set) var negate: Bool = false

        /// 3-bit right-shift count (bits 2–0) used to compute `change = currentPeriod >> shift`.
        private(set) var shift: UInt8 = 0

        /// Current sweep divider counter.
        private(set) var divider: UInt8 = 0

        /// Reload flag set whenever the sweep register is written.
        private(set) var reloadFlag: Bool = false

        init(negateMode: NegateMode) {
            self.negateMode = negateMode
        }

        /// Parses a sweep register write (`$4001` / `$4005`) and sets `reloadFlag`.
        mutating func configure(_ value: UInt8) {
            enabled = (value & 0x80) != 0
            period = (value >> 4) & 0x07
            negate = (value & 0x08) != 0
            shift = value & 0x07
            reloadFlag = true
        }

        /// Computes the raw target period from `currentPeriod`.
        /// May be negative when `negate` is `true` with `onesComplement` (e.g. `currentPeriod == 0`)
        /// or exceed `0x7FF` when `negate` is `false`.
        func targetPeriod(from currentPeriod: UInt16) -> Int {
            let change = Int(currentPeriod >> shift)
            if negate {
                switch negateMode {
                case .onesComplement:
                    return Int(currentPeriod) - change - 1
                case .twosComplement:
                    return Int(currentPeriod) - change
                }
            } else {
                return Int(currentPeriod) + change
            }
        }

        /// Returns `true` if the sweep unit mutes the pulse channel for `currentPeriod`.
        ///
        /// Muting occurs whenever `currentPeriod < 8` or `targetPeriod > 0x7FF`,
        /// even if the sweep unit is disabled or `shift == 0`.
        func isMuting(currentPeriod: UInt16) -> Bool {
            currentPeriod < 8 || targetPeriod(from: currentPeriod) > 0x7FF
        }

        /// Clocks the sweep unit on a half-frame tick, updating `currentPeriod` when active.
        mutating func clock(period currentPeriod: inout UInt16) {
            let target = targetPeriod(from: currentPeriod)
            let muting = isMuting(currentPeriod: currentPeriod)

            if divider == 0 && enabled && shift > 0 && !muting {
                currentPeriod = UInt16(max(0, target))
            }

            if divider == 0 || reloadFlag {
                divider = self.period
                reloadFlag = false
            } else {
                divider -= 1
            }
        }

        /// Resets all mutable sweep state while preserving `negateMode`.
        mutating func reset() {
            enabled = false
            period = 0
            negate = false
            shift = 0
            divider = 0
            reloadFlag = false
        }
    }
}
