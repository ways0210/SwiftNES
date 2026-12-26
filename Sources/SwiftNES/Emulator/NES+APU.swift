extension NES {
    /// Nintendo 2A03 Audio Processing Unit (APU).
    ///
    /// Pure synchronous Swift implementation with zero external dependencies.
    /// Produces mono `Float` PCM samples in `[-1.0, 1.0]` at the configured
    /// `sampleRate`, ready to be drained by a runner or host frontend.
    public class APU {
        /// Default output sample rate in Hz.
        public static let defaultSampleRate: Double = 44_100


        /// Hardware NTSC CPU clock frequency in Hz.
        public static let ntscCPUClockRate: Double = 1_789_773.0

        /// Effective CPU clock rate when paced at 60.0 FPS (29,780.5 cycles/frame).
        public static let paced60FPSCPUClockRate: Double = 1_786_830.0

        /// Bitmask selecting which APU channels contribute to the mixed output.
        public struct ChannelMask: OptionSet, Sendable {
            public let rawValue: UInt8

            public init(rawValue: UInt8) {
                self.rawValue = rawValue
            }

            public static let pulse1   = ChannelMask(rawValue: 1 << 0)
            public static let pulse2   = ChannelMask(rawValue: 1 << 1)
            public static let triangle = ChannelMask(rawValue: 1 << 2)
            public static let noise    = ChannelMask(rawValue: 1 << 3)
            public static let dmc      = ChannelMask(rawValue: 1 << 4)
            public static let all: ChannelMask = [.pulse1, .pulse2, .triangle, .noise, .dmc]
        }

        /// Current output sample rate in Hz.
        public private(set) var sampleRate: Double

        /// Channels included in the audio mix. Useful for debugging and settings.
        public var enabledChannels: ChannelMask = .all

        /// Whether the APU is currently asserting the CPU's level-triggered IRQ line
        /// (either Frame Counter IRQ or DMC IRQ).
        public internal(set) var irqAsserted: Bool = false

        /// Reads a byte from CPU memory space (`$8000-$FFFF`) for DMC sample DMA.
        var readMemory: ((UInt16) -> UInt8)?

        /// Notifies the console when a DMC DMA fetch stalls the CPU by `cycles`.
        var onDMCDMACycles: ((UInt16) -> Void)?

        /// Pulse 1 square-wave channel (`$4000-$4003`).
        var pulse1 = PulseChannel(channel: .one)

        /// Pulse 2 square-wave channel (`$4004-$4007`).
        var pulse2 = PulseChannel(channel: .two)

        /// Triangle wave channel (`$4008`, `$400A`, `$400B`).
        var triangle = TriangleChannel()

        /// Pseudo-random noise channel (`$400C`, `$400E`, `$400F`).
        var noise = NoiseChannel()

        /// Delta Modulation Channel (`$4010-$4013`).
        var dmc = DMCChannel()

        /// Frame counter sequencer (`$4017`).
        var frameCounter = FrameCounter()

        /// Box-averaging decimator, analog filter chain, and output sample buffer.
        var resampler: Resampler

        /// Total CPU cycles stepped since power-on (used for even/odd APU clock parity).
        private(set) var cpuCycleCount: UInt64 = 0

        /// Cached packed channel-output key and non-linear mixed sample so `Mixer.mix`
        /// is skipped on the ~95%+ of CPU cycles where channel outputs are unchanged.
        private var cachedMixKey: UInt32 = 0
        private var cachedMixedSample: Float = 0.0

        /// Open-bus value reflected in bit 5 of `$4015` reads.
        static let openBusBit5Mask: UInt8 = 0x20

        public init(
            sampleRate: Double = NES.APU.defaultSampleRate,
            readMemory: ((UInt16) -> UInt8)? = nil,
            onDMCDMACycles: ((UInt16) -> Void)? = nil
        ) {
            let resolvedSampleRate = sampleRate > 0 ? sampleRate : Self.defaultSampleRate
            self.sampleRate = resolvedSampleRate
            self.resampler = Resampler(sampleRate: resolvedSampleRate)
            self.readMemory = readMemory
            self.onDMCDMACycles = onDMCDMACycles
            self.powerOn()
        }

        /// Updates the output sample rate used for resampling and analog filtering.
        public func configureAudio(sampleRate: Double) {
            guard sampleRate > 0 else { return }
            self.sampleRate = sampleRate
            resampler.configure(sampleRate: sampleRate)
        }

        /// Number of generated mono PCM samples currently waiting to be drained.
        public var bufferedSampleCount: Int {
            resampler.bufferedSampleCount
        }

        /// Copies buffered mono PCM samples (`[-1.0, 1.0]`) into `destination`
        /// and clears the internal sample buffer.
        public func drainAudioSamples(into destination: inout [Float]) {
            resampler.drain(into: &destination)
        }

        /// Returns buffered mono PCM samples (`[-1.0, 1.0]`) and clears the internal buffer.
        public func takeAudioSamples() -> [Float] {
            var samples: [Float] = []
            drainAudioSamples(into: &samples)
            return samples
        }

        /// Reads the APU status register (`$4015`), returning active channel flags,
        /// Frame IRQ, and DMC IRQ, and clearing the Frame IRQ flag.
        func readStatus(openBus: UInt8 = 0x40) -> UInt8 {
            var status: UInt8 = openBus & Self.openBusBit5Mask
            if pulse1.isActive { status |= 0x01 }
            if pulse2.isActive { status |= 0x02 }
            if triangle.isActive { status |= 0x04 }
            if noise.isActive { status |= 0x08 }
            if dmc.isActive { status |= 0x10 }
            if frameCounter.irqFlag { status |= 0x40 }
            if dmc.irqFlag { status |= 0x80 }

            frameCounter.clearIRQ()
            updateIRQLine()
            return status
        }

        /// Writes an APU register (`$4000-$4013`, `$4015`, `$4017`).
        func write(_ value: UInt8, to address: UInt16) {
            switch address {
            case 0x4000:
                pulse1.writeControl(value)
            case 0x4001:
                pulse1.writeSweep(value)
            case 0x4002:
                pulse1.writeTimerLow(value)
            case 0x4003:
                pulse1.writeTimerHigh(value)

            case 0x4004:
                pulse2.writeControl(value)
            case 0x4005:
                pulse2.writeSweep(value)
            case 0x4006:
                pulse2.writeTimerLow(value)
            case 0x4007:
                pulse2.writeTimerHigh(value)

            case 0x4008:
                triangle.writeLinearControl(value)
            case 0x400A:
                triangle.writeTimerLow(value)
            case 0x400B:
                triangle.writeTimerHigh(value)

            case 0x400C:
                noise.writeControl(value)
            case 0x400E:
                noise.writeModeAndPeriod(value)
            case 0x400F:
                noise.writeLength(value)

            case 0x4010:
                dmc.writeControl(value)
                updateIRQLine()
            case 0x4011:
                dmc.writeDirectLoad(value)
            case 0x4012:
                dmc.writeSampleAddress(value)
            case 0x4013:
                dmc.writeSampleLength(value)

            case 0x4015:
                pulse1.setEnabled((value & 0x01) != 0)
                pulse2.setEnabled((value & 0x02) != 0)
                triangle.setEnabled((value & 0x04) != 0)
                noise.setEnabled((value & 0x08) != 0)
                let dmcDMA = dmc.setEnabled((value & 0x10) != 0, readMemory: readMemory)
                if dmcDMA > 0 {
                    onDMCDMACycles?(dmcDMA)
                }
                updateIRQLine()

            case 0x4017:
                let immediate = frameCounter.writeControl(
                    value,
                    isOddCPUCycle: (cpuCycleCount & 1) != 0
                )
                if immediate.quarterFrame {
                    clockQuarterFrame()
                }
                if immediate.halfFrame {
                    clockHalfFrame()
                }
                updateIRQLine()

            default:
                break
            }
        }

        /// Advances the APU by one CPU cycle.
        func step() {
            triangle.stepTimer()
            noise.stepTimer()

            let dmcDMA = dmc.step(readMemory: readMemory)
            if dmcDMA > 0 {
                onDMCDMACycles?(dmcDMA)
            }

            if (cpuCycleCount & 1) == 0 {
                pulse1.stepTimer()
                pulse2.stepTimer()
            }

            let tick = frameCounter.step()
            if tick.quarterFrame {
                clockQuarterFrame()
            }
            if tick.halfFrame {
                clockHalfFrame()
            }

            updateIRQLine()

            let mask = enabledChannels.rawValue
            let p1: UInt8 = (mask & 0x01) != 0 ? pulse1.output : 0
            let p2: UInt8 = (mask & 0x02) != 0 ? pulse2.output : 0
            let t: UInt8 = (mask & 0x04) != 0 ? triangle.output : 0
            let n: UInt8 = (mask & 0x08) != 0 ? noise.output : 0
            let d: UInt8 = (mask & 0x10) != 0 ? dmc.outputLevel : 0

            let mixKey = UInt32(p1)
                | (UInt32(p2) << 4)
                | (UInt32(t) << 8)
                | (UInt32(n) << 12)
                | (UInt32(d) << 16)
            if mixKey != cachedMixKey {
                cachedMixKey = mixKey
                cachedMixedSample = Mixer.mix(pulse1: p1, pulse2: p2, triangle: t, noise: n, dmc: d)
            }
            resampler.pushCycleSample(cachedMixedSample)

            cpuCycleCount &+= 1
        }

        /// Resets all APU channels, frame counter, and DSP state to cold power-on defaults.
        func powerOn() {
            pulse1.powerOn()
            pulse2.powerOn()
            triangle.powerOn()
            noise.powerOn()
            dmc.powerOn()
            frameCounter.powerOn()
            resampler.reset()
            cpuCycleCount = 0
            cachedMixKey = 0
            cachedMixedSample = 0.0
            irqAsserted = false
        }

        /// Performs a soft console reset (distinct from power-on initialization).
        func reset() {
            pulse1.softReset()
            pulse2.softReset()
            triangle.softReset()
            noise.softReset()
            dmc.softReset()
            frameCounter.softReset(isOddCPUCycle: (cpuCycleCount & 1) != 0)
            resampler.clearBuffer()
            updateIRQLine()
        }

        // MARK: - Private Helpers

        private func clockQuarterFrame() {
            pulse1.clockQuarterFrame()
            pulse2.clockQuarterFrame()
            triangle.clockQuarterFrame()
            noise.clockQuarterFrame()
        }

        private func clockHalfFrame() {
            pulse1.clockHalfFrame()
            pulse2.clockHalfFrame()
            triangle.clockHalfFrame()
            noise.clockHalfFrame()
        }

        private func updateIRQLine() {
            irqAsserted = frameCounter.irqFlag || dmc.irqFlag
        }
    }
}
