import Testing
@testable import SwiftNES

@Suite("APU Shared Sub-Unit Tests")
struct APUUnitTests {

    // MARK: - LengthCounter

    @Test("LengthCounter table matches exact 32-entry NESDev lookup table")
    func testLengthCounterTableValues() {
        let expected: [UInt8] = [
            10, 254, 20,  2, 40,  4, 80,  6,
            160,  8, 60, 10, 14, 12, 26, 14,
            12,  16, 24, 18, 48, 20, 96, 22,
            192, 24, 72, 26, 16, 28, 32, 30
        ]

        #expect(NES.APU.LengthCounter.table.count == 32)
        #expect(NES.APU.LengthCounter.table == expected)

        var lc = NES.APU.LengthCounter()
        lc.setEnabled(true)

        for (index, expectedLength) in expected.enumerated() {
            lc.load(tableIndex: UInt8(index))
            #expect(lc.counter == expectedLength, "Index \(index) should load \(expectedLength)")
            #expect(lc.isActive)
        }
    }

    @Test("LengthCounter masks table index to 5 bits")
    func testLengthCounterIndexMasking() {
        var lc = NES.APU.LengthCounter()
        lc.setEnabled(true)

        lc.load(tableIndex: 0x20) // masks to 0 -> 10
        #expect(lc.counter == 10)

        lc.load(tableIndex: 0x21) // masks to 1 -> 254
        #expect(lc.counter == 254)

        lc.load(tableIndex: 0xFF) // masks to 31 -> 30
        #expect(lc.counter == 30)
    }

    @Test("LengthCounter reload is blocked when disabled and disabling clears counter")
    func testLengthCounterEnableDisable() {
        var lc = NES.APU.LengthCounter()
        #expect(!lc.enabled)
        #expect(lc.counter == 0)
        #expect(!lc.isActive)

        // Reload while disabled must have no effect.
        lc.load(tableIndex: 1)
        #expect(lc.counter == 0)
        #expect(!lc.isActive)

        // Enabling allows reload.
        lc.setEnabled(true)
        #expect(lc.enabled)
        lc.load(tableIndex: 3) // 2
        #expect(lc.counter == 2)
        #expect(lc.isActive)

        // Disabling immediately clears counter.
        lc.setEnabled(false)
        #expect(!lc.enabled)
        #expect(lc.counter == 0)
        #expect(!lc.isActive)

        // Re-enabling does not restore old counter.
        lc.setEnabled(true)
        #expect(lc.counter == 0)
        #expect(!lc.isActive)
    }

    @Test("LengthCounter clock decrements, saturates at zero, and respects halt")
    func testLengthCounterClockAndHalt() {
        var lc = NES.APU.LengthCounter()
        lc.setEnabled(true)
        lc.load(tableIndex: 5) // 4
        #expect(lc.counter == 4)

        lc.clock()
        #expect(lc.counter == 3)

        // Halting freezes the counter across clocks.
        lc.halt = true
        lc.clock()
        lc.clock()
        #expect(lc.counter == 3)
        #expect(lc.isActive)

        // Unhalting resumes countdown and saturates at 0.
        lc.halt = false
        lc.clock()
        #expect(lc.counter == 2)
        lc.clock()
        #expect(lc.counter == 1)
        lc.clock()
        #expect(lc.counter == 0)
        #expect(!lc.isActive)

        // Further clocks stay at 0 without underflow.
        lc.clock()
        #expect(lc.counter == 0)
    }

    @Test("LengthCounter reset clears enabled, halt, and counter")
    func testLengthCounterReset() {
        var lc = NES.APU.LengthCounter()
        lc.setEnabled(true)
        lc.halt = true
        lc.load(tableIndex: 1)

        lc.reset()
        #expect(!lc.enabled)
        #expect(!lc.halt)
        #expect(lc.counter == 0)
        #expect(!lc.isActive)
    }

    // MARK: - Envelope

    @Test("Envelope configure parses loop, constant volume, and volume parameter")
    func testEnvelopeConfigure() {
        var env = NES.APU.Envelope()
        env.configure(0b0011_1010)
        #expect(env.loop)
        #expect(env.constantVolume)
        #expect(env.volumeParameter == 0x0A)
        #expect(env.output == 0x0A)

        env.configure(0b0000_0101)
        #expect(!env.loop)
        #expect(!env.constantVolume)
        #expect(env.volumeParameter == 0x05)
        #expect(env.output == 0) // decayLevel is 0
    }

    @Test("Envelope constant volume overrides decay level")
    func testEnvelopeConstantVolume() {
        var env = NES.APU.Envelope()
        env.configure(0b0001_0111) // constantVolume = true, volumeParameter = 7
        env.restart()
        env.clock()

        #expect(env.decayLevel == 15)
        #expect(env.output == 7)

        // Switching to decay mode exposes the underlying decay level.
        env.constantVolume = false
        #expect(env.output == 15)
    }

    @Test("Envelope decay curve follows divider period and stops at zero without loop")
    func testEnvelopeDecayCurveNoLoop() {
        var env = NES.APU.Envelope()
        env.configure(0b0000_0010) // loop = false, constant = false, period = 2
        env.restart()
        #expect(env.startFlag)

        // First clock consumes startFlag -> decayLevel = 15, divider = 2.
        env.clock()
        #expect(!env.startFlag)
        #expect(env.decayLevel == 15)
        #expect(env.divider == 2)
        #expect(env.output == 15)

        // Each decay step takes (period + 1) = 3 clocks.
        for expectedLevel in stride(from: UInt8(14), through: 0, by: -1) {
            env.clock() // divider: 2 -> 1
            #expect(env.divider == 1)
            #expect(env.decayLevel == expectedLevel + 1)

            env.clock() // divider: 1 -> 0
            #expect(env.divider == 0)
            #expect(env.decayLevel == expectedLevel + 1)

            env.clock() // divider: 0 -> reload 2, decayLevel decrements
            #expect(env.divider == 2)
            #expect(env.decayLevel == expectedLevel)
            #expect(env.output == expectedLevel)
        }

        // Without loop, further divider expirations stay at 0.
        for _ in 0..<10 {
            env.clock()
        }
        #expect(env.decayLevel == 0)
        #expect(env.output == 0)
    }

    @Test("Envelope loop wraps decay level from 0 back to 15")
    func testEnvelopeLoopWrap() {
        var env = NES.APU.Envelope()
        env.configure(0b0010_0000) // loop = true, constant = false, period = 0
        env.restart()

        // Clock 1: startFlag reload -> decayLevel = 15, divider = 0.
        env.clock()
        #expect(env.decayLevel == 15)

        // Next 15 clocks step 14 down to 0 (since period == 0, every clock steps decayLevel).
        for expected in stride(from: UInt8(14), through: 0, by: -1) {
            env.clock()
            #expect(env.decayLevel == expected)
        }

        // Next clock wraps 0 -> 15.
        env.clock()
        #expect(env.decayLevel == 15)
        #expect(env.output == 15)

        // Continues decaying from 15.
        env.clock()
        #expect(env.decayLevel == 14)
    }

    @Test("Envelope restart reloads decay level and divider on next clock")
    func testEnvelopeRestartMidDecay() {
        var env = NES.APU.Envelope()
        env.configure(0b0000_0001) // period = 1
        env.restart()
        env.clock() // decay = 15, divider = 1
        env.clock() // divider = 0
        env.clock() // decay = 14, divider = 1
        #expect(env.decayLevel == 14)

        env.volumeParameter = 5
        env.restart()
        #expect(env.startFlag)
        // Before clock, state is unchanged.
        #expect(env.decayLevel == 14)

        env.clock()
        #expect(!env.startFlag)
        #expect(env.decayLevel == 15)
        #expect(env.divider == 5)
    }

    @Test("Envelope reset zeroes all fields")
    func testEnvelopeReset() {
        var env = NES.APU.Envelope()
        env.configure(0b0011_1111)
        env.restart()
        env.clock()
        env.restart()

        env.reset()
        #expect(!env.loop)
        #expect(!env.constantVolume)
        #expect(env.volumeParameter == 0)
        #expect(!env.startFlag)
        #expect(env.divider == 0)
        #expect(env.decayLevel == 0)
        #expect(env.output == 0)
    }

    // MARK: - Sweep

    @Test("Sweep configure parses register fields and sets reload flag")
    func testSweepConfigure() {
        var sweep = NES.APU.Sweep(negateMode: .onesComplement)
        sweep.configure(0b1101_1011) // enabled=1, period=5, negate=1, shift=3

        #expect(sweep.enabled)
        #expect(sweep.period == 5)
        #expect(sweep.negate)
        #expect(sweep.shift == 3)
        #expect(sweep.reloadFlag)
    }

    @Test("Sweep Pulse 1 ones-complement vs Pulse 2 twos-complement target period")
    func testSweepNegateModes() {
        var pulse1 = NES.APU.Sweep(negateMode: .onesComplement)
        var pulse2 = NES.APU.Sweep(negateMode: .twosComplement)

        // Negate enabled, shift = 2 (change = 0x100 >> 2 = 0x40 = 64).
        pulse1.configure(0b1000_1010)
        pulse2.configure(0b1000_1010)

        #expect(pulse1.targetPeriod(from: 0x100) == 0x100 - 0x40 - 1) // 0xBF
        #expect(pulse2.targetPeriod(from: 0x100) == 0x100 - 0x40)     // 0xC0

        // Edge case at period 0: ones-complement yields -1, twos-complement yields 0.
        #expect(pulse1.targetPeriod(from: 0) == -1)
        #expect(pulse2.targetPeriod(from: 0) == 0)

        // When negate is false, both add change identically.
        pulse1.configure(0b1000_0010)
        pulse2.configure(0b1000_0010)
        #expect(pulse1.targetPeriod(from: 0x100) == 0x140)
        #expect(pulse2.targetPeriod(from: 0x100) == 0x140)
    }

    @Test("Sweep mutes for currentPeriod < 8 and targetPeriod > 0x7FF even when disabled")
    func testSweepMutingConditions() {
        var sweep = NES.APU.Sweep(negateMode: .onesComplement)
        // Disabled, period=0, negate=false, shift=0.
        sweep.configure(0x00)
        #expect(!sweep.enabled)

        // Periods 0...7 always mute.
        for period: UInt16 in 0..<8 {
            #expect(sweep.isMuting(currentPeriod: period), "Period \(period) must mute")
        }

        // Period 8 with shift 0 -> target 16 <= 0x7FF -> not muting.
        #expect(!sweep.isMuting(currentPeriod: 8))

        // Period 0x3FF with shift 0, negate=false -> target 0x7FE <= 0x7FF -> not muting.
        #expect(!sweep.isMuting(currentPeriod: 0x3FF))

        // Period 0x400 with shift 0, negate=false -> target 0x800 > 0x7FF -> mutes even though disabled!
        #expect(sweep.isMuting(currentPeriod: 0x400))

        // With negate=true, period 0x7FF does not overflow 0x7FF and does not mute.
        sweep.configure(0b0000_1000) // disabled, negate=true, shift=0
        #expect(!sweep.isMuting(currentPeriod: 0x7FF))
        // Still mutes for period < 8 even when negate=true.
        #expect(sweep.isMuting(currentPeriod: 7))

        // Period 0x700 with shift 3 (change = 0xE0) -> target 0x7E0 (not muting);
        // Period 0x720 with shift 3 (change = 0xE4) -> target 0x804 (muting).
        sweep.configure(0b0000_0011) // disabled, negate=false, shift=3
        #expect(!sweep.isMuting(currentPeriod: 0x700))
        #expect(sweep.isMuting(currentPeriod: 0x720))
    }

    @Test("Sweep clock updates period only when divider == 0, enabled, shift > 0, and not muting")
    func testSweepClockBehavior() {
        var sweep = NES.APU.Sweep(negateMode: .onesComplement)
        // enabled=true, period=2, negate=true, shift=1
        sweep.configure(0b1010_1001)

        var period: UInt16 = 0x100
        // Initial divider is 0 and reloadFlag is true -> updates period AND reloads divider to 2.
        sweep.clock(period: &period)
        #expect(period == 0x7F) // 0x100 - 0x80 - 1
        #expect(sweep.divider == 2)
        #expect(!sweep.reloadFlag)

        // Next 2 clocks only decrement divider (2 -> 1 -> 0); period unchanged.
        sweep.clock(period: &period)
        #expect(period == 0x7F)
        #expect(sweep.divider == 1)

        sweep.clock(period: &period)
        #expect(period == 0x7F)
        #expect(sweep.divider == 0)

        // Next clock has divider == 0 -> updates period again and reloads divider to 2.
        sweep.clock(period: &period)
        // 0x7F - (0x7F >> 1) - 1 = 127 - 63 - 1 = 63 (0x3F)
        #expect(period == 0x3F)
        #expect(sweep.divider == 2)
    }

    @Test("Sweep clock respects reloadFlag when divider is non-zero")
    func testSweepReloadFlagWhileDividerNonZero() {
        var sweep = NES.APU.Sweep(negateMode: .twosComplement)
        sweep.configure(0b1100_0001) // enabled=true, period=4, negate=false, shift=1
        var period: UInt16 = 0x100

        // Clock 1: divider was 0 -> period updates to 0x180, divider reloads to 4.
        sweep.clock(period: &period)
        #expect(period == 0x180)
        #expect(sweep.divider == 4)

        // Clock 2: divider 4 -> 3.
        sweep.clock(period: &period)
        #expect(sweep.divider == 3)

        // Reconfigure with period = 6 -> sets reloadFlag while divider is 3.
        sweep.configure(0b1110_0001) // enabled=true, period=6, negate=false, shift=1
        #expect(sweep.reloadFlag)

        // Clock 3: divider is non-zero so period must NOT update, but divider reloads to 6.
        sweep.clock(period: &period)
        #expect(period == 0x180)
        #expect(sweep.divider == 6)
        #expect(!sweep.reloadFlag)
    }

    @Test("Sweep with shift 0 or disabled or muting does not modify period")
    func testSweepNoUpdateConditions() {
        // Shift == 0: enabled & divider == 0 & not muting -> period unchanged.
        var shiftZero = NES.APU.Sweep(negateMode: .twosComplement)
        shiftZero.configure(0b1001_0000) // enabled=true, period=1, negate=false, shift=0
        var p1: UInt16 = 0x100
        shiftZero.clock(period: &p1)
        #expect(p1 == 0x100)
        #expect(shiftZero.divider == 1)

        // Disabled: shift > 0 & divider == 0 & not muting -> period unchanged.
        var disabled = NES.APU.Sweep(negateMode: .twosComplement)
        disabled.configure(0b0001_0001) // enabled=false, period=1, negate=false, shift=1
        var p2: UInt16 = 0x100
        disabled.clock(period: &p2)
        #expect(p2 == 0x100)
        #expect(disabled.divider == 1)

        // Muting (target > 0x7FF): enabled & shift > 0 & divider == 0 -> period unchanged.
        var overflow = NES.APU.Sweep(negateMode: .twosComplement)
        overflow.configure(0b1001_0001) // enabled=true, period=1, negate=false, shift=1
        var p3: UInt16 = 0x600 // target = 0x900 > 0x7FF
        overflow.clock(period: &p3)
        #expect(p3 == 0x600)

        // Muting (currentPeriod < 8): period unchanged.
        var tooLow = NES.APU.Sweep(negateMode: .twosComplement)
        tooLow.configure(0b1001_0001)
        var p4: UInt16 = 4
        tooLow.clock(period: &p4)
        #expect(p4 == 4)
    }

    @Test("Sweep reset clears mutable state while preserving negateMode")
    func testSweepResetPreservesNegateMode() {
        var pulse1 = NES.APU.Sweep(negateMode: .onesComplement)
        pulse1.configure(0b1111_1111)
        var period: UInt16 = 0x100
        pulse1.clock(period: &period)
        pulse1.configure(0b1111_1111)

        pulse1.reset()
        #expect(pulse1.negateMode == .onesComplement)
        #expect(!pulse1.enabled)
        #expect(pulse1.period == 0)
        #expect(!pulse1.negate)
        #expect(pulse1.shift == 0)
        #expect(pulse1.divider == 0)
        #expect(!pulse1.reloadFlag)

        var pulse2 = NES.APU.Sweep(negateMode: .twosComplement)
        pulse2.configure(0b1010_1010)
        pulse2.reset()
        #expect(pulse2.negateMode == .twosComplement)
        #expect(!pulse2.enabled)
    }
}
