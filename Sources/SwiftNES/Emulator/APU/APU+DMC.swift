extension NES.APU {
    /// Nintendo 2A03 APU Delta Modulation Channel (DMC, `$4010-$4013`).
    ///
    /// Plays 1-bit delta-encoded audio samples read from CPU address space
    /// `$8000-$FFFF`, stepping a 7-bit DAC (`0...127`) by `+2` or `-2` per
    /// output clock. Also supports direct 7-bit DAC loading via `$4011`.
    struct DMCChannel: Sendable {
        /// NTSC DMC timer periods in CPU cycles, indexed by `$4010` bits 3-0.
        static let rateTable: [UInt16] = [
            428, 380, 340, 320, 286, 254, 226, 214,
            190, 160, 142, 128, 106, 84, 72, 54
        ]

        /// CPU stall cycles incurred when the DMC memory reader fetches a sample byte.
        static let dmaFetchStallCycles: UInt16 = 4

        /// Whether completing a non-looping sample asserts the DMC IRQ flag (`$4010` bit 7).
        private(set) var irqEnabled: Bool = false

        /// Whether playback automatically restarts when `bytesRemaining` reaches 0 (`$4010` bit 6).
        private(set) var loop: Bool = false

        /// Selected index into `rateTable` (`$4010` bits 3-0).
        private(set) var rateIndex: UInt8 = 0

        /// Current timer reload period in CPU cycles.
        private(set) var ratePeriod: UInt16 = rateTable[0]

        /// Latched sample start address (`$4012`: `0xC000 + value * 64`).
        private(set) var sampleAddress: UInt16 = 0xC000

        /// Latched sample length in bytes (`$4013`: `value * 16 + 1`).
        private(set) var sampleLength: UInt16 = 1

        /// Whether the DMC interrupt flag is currently asserted (reflected in `$4015` bit 7).
        private(set) var irqFlag: Bool = false

        /// Current 7-bit DAC output level (`0...127`).
        private(set) var outputLevel: UInt8 = 0

        /// Remaining bytes in the active sample (non-zero means `$4015` bit 4 is set).
        private(set) var bytesRemaining: UInt16 = 0

        /// Current CPU address used by the DMC memory reader (`$8000-$FFFF`).
        private(set) var currentAddress: UInt16 = 0xC000

        /// Whether the DMC currently has sample bytes remaining to fetch (`$4015` bit 4).
        var isActive: Bool {
            bytesRemaining > 0
        }

        /// Down-counting timer clocked once per CPU cycle.
        private var timer: UInt16 = rateTable[0]

        /// Single-byte prefetch buffer populated by the memory reader.
        private var sampleBuffer: UInt8? = nil

        /// 8-bit shift register shifted right (LSB first) on each output clock.
        private var shiftRegister: UInt8 = 0

        /// Number of bits left in the current output cycle (`1...8`).
        private var bitsRemaining: UInt8 = 8

        /// When set, the output level is held constant for the current 8-bit output cycle.
        private var silence: Bool = true

        init() {}

        // MARK: - Register Writes

        /// Writes `$4010` (IRQ enable, loop flag, and rate index).
        mutating func writeControl(_ value: UInt8) {
            irqEnabled = (value & 0x80) != 0
            if !irqEnabled {
                irqFlag = false
            }
            loop = (value & 0x40) != 0
            rateIndex = value & 0x0F
            ratePeriod = Self.rateTable[Int(rateIndex)]
        }

        /// Writes `$4011` (direct 7-bit DAC load, `0...127`).
        mutating func writeDirectLoad(_ value: UInt8) {
            outputLevel = value & 0x7F
        }

        /// Writes `$4012` (sample start address: `0xC000 + value * 64`).
        mutating func writeSampleAddress(_ value: UInt8) {
            sampleAddress = 0xC000 &+ (UInt16(value) << 6)
        }

        /// Writes `$4013` (sample length in bytes: `value * 16 + 1`).
        mutating func writeSampleLength(_ value: UInt8) {
            sampleLength = (UInt16(value) << 4) &+ 1
        }

        // MARK: - Status & Enable ($4015)

        /// Clears the DMC interrupt flag.
        mutating func clearIRQ() {
            irqFlag = false
        }

        /// Handles bit 4 of a `$4015` write.
        ///
        /// Always clears `irqFlag`. When `enabled` is `false`, stops further sample
        /// fetches by setting `bytesRemaining = 0`. When `enabled` is `true` and
        /// `bytesRemaining == 0`, restarts the sample and immediately refills the
        /// sample buffer if empty.
        ///
        /// - Returns: CPU DMA stall cycles incurred (`4` if a fetch occurred, `0` otherwise).
        @discardableResult
        mutating func setEnabled(_ enabled: Bool, readMemory: ((UInt16) -> UInt8)? = nil) -> UInt16 {
            irqFlag = false

            guard enabled else {
                bytesRemaining = 0
                return 0
            }

            if bytesRemaining == 0 {
                restartSample()
                return refillSampleBuffer(readMemory: readMemory)
            }

            return 0
        }

        // MARK: - Clocking

        /// Advances the DMC by one CPU cycle.
        ///
        /// - Parameter readMemory: Closure reading a byte from CPU address space (`$8000-$FFFF`).
        /// - Returns: CPU DMA stall cycles incurred (`4` if a fetch occurred, `0` otherwise).
        @discardableResult
        mutating func step(readMemory: ((UInt16) -> UInt8)? = nil) -> UInt16 {
            if timer > 1 {
                timer &-= 1
                return 0
            }

            timer = ratePeriod
            return clockOutputUnit(readMemory: readMemory)
        }

        // MARK: - Lifecycle

        /// Resets the channel to its cold power-on state.
        mutating func powerOn() {
            self = DMCChannel()
        }

        /// Performs a warm/soft reset per 2A03 hardware behavior.
        ///
        /// Stops sample playback and clears the DMC IRQ flag while preserving
        /// the current DAC `outputLevel`.
        mutating func softReset() {
            bytesRemaining = 0
            irqFlag = false
            sampleBuffer = nil
            shiftRegister = 0
            bitsRemaining = 8
            silence = true
        }

        // MARK: - Internal Helpers

        private mutating func restartSample() {
            currentAddress = sampleAddress
            bytesRemaining = sampleLength
        }

        private mutating func clockOutputUnit(readMemory: ((UInt16) -> UInt8)?) -> UInt16 {
            if !silence {
                if (shiftRegister & 1) != 0 {
                    if outputLevel <= 125 {
                        outputLevel &+= 2
                    }
                } else {
                    if outputLevel >= 2 {
                        outputLevel &-= 2
                    }
                }
            }

            shiftRegister >>= 1
            bitsRemaining &-= 1

            if bitsRemaining == 0 {
                bitsRemaining = 8
                if let byte = sampleBuffer {
                    silence = false
                    shiftRegister = byte
                    sampleBuffer = nil
                    return refillSampleBuffer(readMemory: readMemory)
                } else {
                    silence = true
                }
            }

            return 0
        }

        private mutating func refillSampleBuffer(readMemory: ((UInt16) -> UInt8)?) -> UInt16 {
            guard sampleBuffer == nil, bytesRemaining > 0 else {
                return 0
            }

            sampleBuffer = readMemory?(currentAddress) ?? 0

            if currentAddress == 0xFFFF {
                currentAddress = 0x8000
            } else {
                currentAddress &+= 1
            }

            bytesRemaining &-= 1
            if bytesRemaining == 0 {
                if loop {
                    restartSample()
                } else if irqEnabled {
                    irqFlag = true
                }
            }

            return Self.dmaFetchStallCycles
        }
    }
}
