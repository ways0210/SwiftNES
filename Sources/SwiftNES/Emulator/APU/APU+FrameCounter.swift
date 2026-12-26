extension NES.APU {
    /// 2A03 APU Frame Counter (`$4017`).
    ///
    /// Generates low-frequency quarter-frame (envelope / triangle linear counter)
    /// and half-frame (length counter / sweep) clock signals, as well as the
    /// optional 60 Hz frame IRQ in 4-step mode.
    struct FrameCounter: Sendable {
        /// Signals emitted by a single frame-counter tick or `$4017` control write.
        struct TickResult: Equatable, Sendable {
            var quarterFrame: Bool = false
            var halfFrame: Bool = false

            init(quarterFrame: Bool = false, halfFrame: Bool = false) {
                self.quarterFrame = quarterFrame
                self.halfFrame = halfFrame
            }
        }

        /// Sequencer mode: `0` = 4-step (~60 Hz, IRQ capable), `1` = 5-step (~48 Hz, no IRQ).
        private(set) var mode: UInt8 = 0

        /// Interrupt inhibit flag (bit 6 of `$4017`). When `true`, frame IRQ cannot be set.
        /// Frame IRQ inhibit. 上电先按“抑制”处理：大量中文改版/合卡从不写 `$4017`，
        /// 按真实 2A03 上电就允许帧中断的话，它们会一进场就陷进 IRQ 风暴（整屏灰）。
        /// 游戏只要写过 `$4017`，就完全按它写的来。
        private(set) var irqInhibit: Bool = true

        /// Latched Frame IRQ flag (bit 6 of `$4015`).
        private(set) var irqFlag: Bool = false

        /// Current CPU cycle position within the frame counter sequence.
        private(set) var cycle: UInt32 = 0

        /// Countdown in CPU cycles until a pending `$4017` write (or soft reset) zeroes `cycle`.
        /// Set to `3` on even (APU) CPU cycles and `4` on odd CPU cycles.
        private var resetDelay: UInt8 = 0

        init() {}

        /// Handles a write to `$4017` (Frame Counter Control).
        ///
        /// - Parameters:
        ///   - value: Byte written to `$4017` (bit 7 = mode, bit 6 = IRQ inhibit).
        ///   - isOddCPUCycle: `true` if the write occurs on an odd CPU cycle (4-cycle reset delay),
        ///     `false` on an even/APU cycle (3-cycle reset delay).
        /// - Returns: Immediate `TickResult` — both `quarterFrame` and `halfFrame` are `true`
        ///   when 5-step mode (`bit 7 == 1`) is selected; otherwise both are `false`.
        mutating func writeControl(_ value: UInt8, isOddCPUCycle: Bool) -> TickResult {
            mode = (value & 0x80) != 0 ? 1 : 0
            irqInhibit = (value & 0x40) != 0

            if irqInhibit {
                irqFlag = false
            }

            resetDelay = isOddCPUCycle ? 4 : 3

            if mode == 1 {
                return TickResult(quarterFrame: true, halfFrame: true)
            }
            return TickResult()
        }

        /// Advances the frame counter by one CPU cycle.
        ///
        /// - Returns: Any quarter-frame and/or half-frame clock signals triggered on this cycle.
        mutating func step() -> TickResult {
            var result = TickResult()
            cycle += 1

            if mode == 0 {
                switch cycle {
                case 7457:
                    result.quarterFrame = true
                case 14913:
                    result.quarterFrame = true
                    result.halfFrame = true
                case 22371:
                    result.quarterFrame = true
                case 29828:
                    if !irqInhibit {
                        irqFlag = true
                    }
                case 29829:
                    result.quarterFrame = true
                    result.halfFrame = true
                    if !irqInhibit {
                        irqFlag = true
                    }
                case 29830:
                    if !irqInhibit {
                        irqFlag = true
                    }
                    cycle = 0
                default:
                    break
                }
            } else {
                switch cycle {
                case 7457:
                    result.quarterFrame = true
                case 14913:
                    result.quarterFrame = true
                    result.halfFrame = true
                case 22371:
                    result.quarterFrame = true
                case 37281:
                    result.quarterFrame = true
                    result.halfFrame = true
                case 37282:
                    cycle = 0
                default:
                    break
                }
            }

            if resetDelay > 0 {
                resetDelay -= 1
                if resetDelay == 0 {
                    cycle = 0
                }
            }

            return result
        }

        /// Clears the latched Frame IRQ flag (invoked on `$4015` status reads).
        mutating func clearIRQ() {
            irqFlag = false
        }

        /// Resets the frame counter to cold power-on state.
        mutating func powerOn() {
            mode = 0
            irqInhibit = true
            irqFlag = false
            cycle = 0
            resetDelay = 0
        }

        /// Performs a console soft reset per NESDev `apu_reset`:
        /// preserves `mode` and `irqInhibit`, clears `irqFlag`, and schedules
        /// a counter reset after 3 (even) or 4 (odd) CPU cycles.
        mutating func softReset(isOddCPUCycle: Bool) {
            irqFlag = false
            resetDelay = isOddCPUCycle ? 4 : 3
        }
    }
}
