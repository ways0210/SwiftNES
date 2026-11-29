import Testing
@testable import SwiftNES

@Suite("APU Pulse Channel Tests")
struct APUPulseTests {

    // MARK: - Duty Cycle Waveforms

    @Test("All 4 duty waveforms match NESDev 8-step sequences and wrap modulo 8")
    func testDutyWaveformsAcrossAllSteps() {
        let expectedWaveforms: [[UInt8]] = [
            [0, 1, 0, 0, 0, 0, 0, 0], // Duty 0: 12.5%
            [0, 1, 1, 0, 0, 0, 0, 0], // Duty 1: 25.0%
            [0, 1, 1, 1, 1, 0, 0, 0], // Duty 2: 50.0%
            [1, 0, 0, 1, 1, 1, 1, 1]  // Duty 3: 25.0% negated (75.0%)
        ]

        #expect(NES.APU.PulseChannel.dutyTable == expectedWaveforms)

        let volume: UInt8 = 11
        let period: UInt16 = 10 // >= 8 so sweep does not mute (target = 20 <= 0x7FF)

        for dutyMode in UInt8(0)...3 {
            var pulse = NES.APU.PulseChannel(channel: .one)
            pulse.setEnabled(true)
            // Control: dutyMode in bits 7-6, constant volume = 1, volume = 11
            pulse.writeControl((dutyMode << 6) | 0x10 | volume)
            pulse.writeTimerLow(UInt8(period & 0xFF))
            pulse.writeTimerHigh(0b0000_1000 | UInt8((period >> 8) & 0x07)) // length index 1 -> 254, dutyStep = 0

            #expect(pulse.dutyMode == dutyMode)
            #expect(pulse.dutyStep == 0)

            // Observe two complete 8-step cycles (16 steps) to verify wrap-around.
            for stepIndex in 0..<16 {
                let expectedStep = UInt8(stepIndex & 0x07)
                #expect(pulse.dutyStep == expectedStep)
                let expectedOutput = expectedWaveforms[Int(dutyMode)][Int(expectedStep)] * volume
                #expect(
                    pulse.output == expectedOutput,
                    "Duty \(dutyMode) step \(expectedStep) expected output \(expectedOutput), got \(pulse.output)"
                )

                // Advance by one duty step: first step reloads immediately if timerValue == 0,
                // subsequent steps take (period + 1) APU cycles.
                if stepIndex == 0 {
                    // Initial timerValue is 0, so a single stepTimer() reloads timerPeriod and advances dutyStep.
                    pulse.stepTimer()
                    #expect(pulse.timerValue == period)
                } else {
                    for _ in 0..<(period + 1) {
                        pulse.stepTimer()
                    }
                }
            }
        }
    }

    // MARK: - Timer Cadence & Register Writes

    @Test("Timer reloads with period + 1 APU cycles per duty step")
    func testTimerReloadCadence() {
        var pulse = NES.APU.PulseChannel(channel: .one)
        pulse.setEnabled(true)
        pulse.writeControl(0b1001_1111) // duty 2 (50%), constant vol 15
        pulse.writeTimerLow(0x13)       // low byte = 19
        pulse.writeTimerHigh(0b0000_1001) // length index 1, high 3 bits = 1 -> period = 0x113 (275)

        #expect(pulse.timerPeriod == 0x0113)
        #expect(pulse.timerValue == 0)
        #expect(pulse.dutyStep == 0)

        // First stepTimer when timerValue == 0 reloads timerValue to 0x0113 and advances dutyStep to 1.
        pulse.stepTimer()
        #expect(pulse.timerValue == 0x0113)
        #expect(pulse.dutyStep == 1)

        // Next timerPeriod (275) ticks count down to 0 without changing dutyStep.
        for remaining in stride(from: UInt16(0x0112), through: 0, by: -1) {
            pulse.stepTimer()
            #expect(pulse.timerValue == remaining)
            #expect(pulse.dutyStep == 1)
        }

        // The (timerPeriod + 1)-th tick reloads timerPeriod and advances dutyStep to 2.
        pulse.stepTimer()
        #expect(pulse.timerValue == 0x0113)
        #expect(pulse.dutyStep == 2)
    }

    @Test("Timer low and high writes preserve the opposite byte and mask to 11 bits")
    func testTimerRegisterBitCombining() {
        var pulse = NES.APU.PulseChannel(channel: .two)
        pulse.writeTimerLow(0xAB)
        #expect(pulse.timerPeriod == 0x00AB)

        // Upper 5 bits are length index, lower 3 bits are timer high (0b101 = 5).
        pulse.writeTimerHigh(0b1111_1101)
        #expect(pulse.timerPeriod == 0x05AB)

        // Updating timer low preserves high 3 bits.
        pulse.writeTimerLow(0x34)
        #expect(pulse.timerPeriod == 0x0534)

        // Updating timer high preserves low 8 bits.
        pulse.writeTimerHigh(0b0000_0010)
        #expect(pulse.timerPeriod == 0x0234)
    }

    @Test("Writing timer high ($4003/$4007) resets dutyStep to 0 and sets envelope restart flag without reloading timerValue")
    func testWriteTimerHighResetsPhaseAndRestartsEnvelope() {
        var pulse = NES.APU.PulseChannel(channel: .one)
        pulse.setEnabled(true)
        pulse.writeControl(0b0100_0001) // duty 1 (25%), decay mode, period = 1
        pulse.writeTimerLow(20)
        pulse.writeTimerHigh(0b0000_1000) // load length, dutyStep = 0, restart envelope

        // Clock envelope down from 15 to 13.
        pulse.clockQuarterFrame() // startFlag consumed -> decay = 15, divider = 1
        #expect(pulse.envelope.decayLevel == 15)
        pulse.clockQuarterFrame() // divider 1 -> 0
        pulse.clockQuarterFrame() // divider reloads, decay -> 14
        pulse.clockQuarterFrame() // divider 1 -> 0
        pulse.clockQuarterFrame() // divider reloads, decay -> 13
        #expect(pulse.envelope.decayLevel == 13)

        // Advance dutyStep to 3 and leave timerValue mid-countdown.
        pulse.stepTimer() // timerValue = 20, dutyStep = 1
        for _ in 0..<21 { pulse.stepTimer() } // dutyStep = 2
        for _ in 0..<21 { pulse.stepTimer() } // dutyStep = 3
        for _ in 0..<5 { pulse.stepTimer() }  // timerValue = 15
        #expect(pulse.dutyStep == 3)
        #expect(pulse.timerValue == 15)

        // Write $4003: resets dutyStep to 0 and sets envelope startFlag; timerValue stays 15.
        pulse.writeTimerHigh(0b0000_1000)
        #expect(pulse.dutyStep == 0)
        #expect(pulse.envelope.startFlag)
        #expect(pulse.timerValue == 15)

        // Next quarter frame restarts envelope back to 15.
        pulse.clockQuarterFrame()
        #expect(!pulse.envelope.startFlag)
        #expect(pulse.envelope.decayLevel == 15)
    }

    // MARK: - Muting Conditions

    @Test("Output is muted when timerPeriod < 8")
    func testMutingWhenPeriodLessThanEight() {
        var pulse = NES.APU.PulseChannel(channel: .one)
        pulse.setEnabled(true)
        pulse.writeControl(0b1101_1111) // duty 3 (step 0 is high = 1), constant vol 15
        pulse.writeSweep(0x00)          // sweep disabled

        for period in UInt8(0)..<8 {
            pulse.writeTimerLow(period)
            pulse.writeTimerHigh(0b0000_1000) // length active, dutyStep = 0 (high for duty 3)
            #expect(pulse.isActive)
            #expect(pulse.output == 0, "Period \(period) < 8 must mute output")
        }

        // Period 8 unmutes immediately.
        pulse.writeTimerLow(8)
        pulse.writeTimerHigh(0b0000_1000)
        #expect(pulse.output == 15)
    }

    @Test("Output is muted when sweep target exceeds 0x7FF even with sweep disabled")
    func testMutingWhenSweepOverflowsEvenIfDisabled() {
        var pulse = NES.APU.PulseChannel(channel: .one)
        pulse.setEnabled(true)
        pulse.writeControl(0b1101_1100) // duty 3 (step 0 = 1), constant vol 12
        pulse.writeSweep(0b0000_0000)   // sweep DISABLED, negate = false, shift = 0

        // Period 0x3FF -> target = 0x3FF + 0x3FF = 0x7FE <= 0x7FF -> audible.
        pulse.writeTimerLow(0xFF)
        pulse.writeTimerHigh(0b0000_1011) // period = 0x3FF, length active, dutyStep = 0
        #expect(!pulse.sweep.enabled)
        #expect(pulse.output == 12)

        // Period 0x400 -> target = 0x400 + 0x400 = 0x800 > 0x7FF -> muted despite sweep disabled!
        pulse.writeTimerLow(0x00)
        pulse.writeTimerHigh(0b0000_1100) // period = 0x400
        #expect(!pulse.sweep.enabled)
        #expect(pulse.output == 0)

        // With shift = 1 (still disabled), period 0x555 -> target = 0x555 + 0x2AA = 0x7FF -> audible.
        pulse.writeSweep(0b0000_0001)
        pulse.writeTimerLow(0x55)
        pulse.writeTimerHigh(0b0000_1101) // period = 0x555
        #expect(pulse.output == 12)

        // Period 0x556 with shift = 1 -> target = 0x556 + 0x2AB = 0x801 > 0x7FF -> muted.
        pulse.writeTimerLow(0x56)
        pulse.writeTimerHigh(0b0000_1101) // period = 0x556
        #expect(pulse.output == 0)

        // Enabling negate (still disabled) prevents upward overflow -> audible again.
        pulse.writeSweep(0b0000_1001) // disabled, negate = true, shift = 1
        #expect(pulse.output == 12)
    }

    @Test("Output is muted when length counter reaches zero and respects halt")
    func testMutingWhenLengthCounterIsZeroAndHalt() {
        var pulse = NES.APU.PulseChannel(channel: .two)
        pulse.setEnabled(true)
        // Duty 3 (step 0 = 1), halt = false, constant vol = 9
        pulse.writeControl(0b1101_1001)
        pulse.writeTimerLow(0x40)
        pulse.writeTimerHigh(0b0001_1000) // length index 3 -> counter = 2

        #expect(pulse.isActive)
        #expect(pulse.lengthCounter.counter == 2)
        #expect(pulse.output == 9)

        // Halt prevents countdown on half-frame clocks.
        pulse.writeControl(0b1111_1001) // bit 5 = 1 -> halt = true
        pulse.clockHalfFrame()
        pulse.clockHalfFrame()
        #expect(pulse.lengthCounter.counter == 2)
        #expect(pulse.output == 9)

        // Clear halt and clock twice to expire length counter.
        pulse.writeControl(0b1101_1001) // halt = false
        pulse.clockHalfFrame()
        #expect(pulse.lengthCounter.counter == 1)
        #expect(pulse.isActive)
        #expect(pulse.output == 9)

        pulse.clockHalfFrame()
        #expect(pulse.lengthCounter.counter == 0)
        #expect(!pulse.isActive)
        #expect(pulse.output == 0)
    }

    // MARK: - Pulse 1 vs Pulse 2 Sweep Negation

    @Test("Pulse 1 uses ones-complement and Pulse 2 uses twos-complement sweep negation via clockHalfFrame")
    func testPulse1VsPulse2SweepNegation() {
        var pulse1 = NES.APU.PulseChannel(channel: .one)
        var pulse2 = NES.APU.PulseChannel(channel: .two)

        #expect(pulse1.sweep.negateMode == .onesComplement)
        #expect(pulse2.sweep.negateMode == .twosComplement)

        forEachInit: do {
            pulse1.setEnabled(true)
            pulse2.setEnabled(true)

            // Duty 3 (step 0 = 1), halt = true (keep length alive), constant vol = 10
            pulse1.writeControl(0b1111_1010)
            pulse2.writeControl(0b1111_1010)

            // Initial period = 0x100 (256)
            pulse1.writeTimerLow(0x00)
            pulse1.writeTimerHigh(0b0000_1001)
            pulse2.writeTimerLow(0x00)
            pulse2.writeTimerHigh(0b0000_1001)

            // Sweep: enabled = 1, period = 1, negate = 1, shift = 2 (change = 0x100 >> 2 = 0x40)
            pulse1.writeSweep(0b1001_1010)
            pulse2.writeSweep(0b1001_1010)
            break forEachInit
        }

        // First half-frame clock: sweep divider is 0 -> updates period and reloads divider to 1.
        pulse1.clockHalfFrame()
        pulse2.clockHalfFrame()

        // Pulse 1: 0x100 - 0x40 - 1 = 0xBF (191)
        // Pulse 2: 0x100 - 0x40     = 0xC0 (192)
        #expect(pulse1.timerPeriod == 0x00BF)
        #expect(pulse2.timerPeriod == 0x00C0)

        // Second half-frame clock: divider 1 -> 0, periods unchanged.
        pulse1.clockHalfFrame()
        pulse2.clockHalfFrame()
        #expect(pulse1.timerPeriod == 0x00BF)
        #expect(pulse2.timerPeriod == 0x00C0)

        // Third half-frame clock: divider == 0 -> updates periods again.
        // Pulse 1: 0xBF - (0xBF >> 2) - 1 = 191 - 47 - 1 = 143 (0x8F)
        // Pulse 2: 0xC0 - (0xC0 >> 2)     = 192 - 48     = 144 (0x90)
        pulse1.clockHalfFrame()
        pulse2.clockHalfFrame()
        #expect(pulse1.timerPeriod == 0x008F)
        #expect(pulse2.timerPeriod == 0x0090)
    }

    // MARK: - Envelope Output & $4015 Enable/Disable

    @Test("Constant volume vs decaying and looping envelope output")
    func testConstantVolumeVsDecayEnvelopeOutput() {
        var pulse = NES.APU.PulseChannel(channel: .one)
        pulse.setEnabled(true)

        // Start in constant-volume mode: duty 3 (step 0 = 1), constant = 1, volume = 6.
        pulse.writeControl(0b1101_0110)
        pulse.writeTimerLow(0x20)
        pulse.writeTimerHigh(0b0000_1000) // length active, dutyStep = 0, restart envelope
        #expect(pulse.output == 6)

        // Quarter-frame clocks update internal decay level (to 15), but output stays 6.
        pulse.clockQuarterFrame()
        #expect(pulse.envelope.decayLevel == 15)
        #expect(pulse.output == 6)

        // Switch to decay mode (loop = false, constant = false, period = 0) -> immediately outputs decayLevel (15).
        pulse.writeControl(0b1100_0000)
        #expect(pulse.output == 15)

        // Clock 15 quarter-frames (with divider = 6 from earlier startFlag reload, let's restart cleanly).
        pulse.writeTimerHigh(0b0000_1000) // restart with period = 0
        pulse.clockQuarterFrame()         // decay = 15, divider = 0
        #expect(pulse.output == 15)

        for expectedVol in stride(from: UInt8(14), through: 0, by: -1) {
            pulse.clockQuarterFrame()
            #expect(pulse.output == expectedVol)
        }

        // Without loop, output remains 0 on further quarter-frames.
        pulse.clockQuarterFrame()
        #expect(pulse.output == 0)

        // Enabling loop (bit 5) wraps 0 back to 15 on the next quarter-frame.
        pulse.writeControl(0b1110_0000) // duty 3, loop/halt = 1, constant = 0, period = 0
        pulse.clockQuarterFrame()
        #expect(pulse.output == 15)
    }

    @Test("Status $4015 disable clears length counter and blocks reload until re-enabled")
    func testEnableDisableBehavior() {
        var pulse = NES.APU.PulseChannel(channel: .one)

        // Initially disabled: writing $4003 must not load length counter.
        pulse.writeControl(0b1101_1111) // duty 3, constant vol 15
        pulse.writeTimerLow(0x40)
        pulse.writeTimerHigh(0b0000_1000)
        #expect(!pulse.isActive)
        #expect(pulse.lengthCounter.counter == 0)
        #expect(pulse.output == 0)

        // Enabling via $4015 allows subsequent $4003 write to load length counter.
        pulse.setEnabled(true)
        #expect(!pulse.isActive)
        #expect(pulse.output == 0)

        pulse.writeTimerHigh(0b0000_1000) // length index 1 -> 254
        #expect(pulse.isActive)
        #expect(pulse.lengthCounter.counter == 254)
        #expect(pulse.output == 15)

        // Disabling via $4015 immediately zeroes length counter and silences channel.
        pulse.setEnabled(false)
        #expect(!pulse.isActive)
        #expect(pulse.lengthCounter.counter == 0)
        #expect(pulse.output == 0)

        // Re-enabling via $4015 does not resurrect the previous counter.
        pulse.setEnabled(true)
        #expect(!pulse.isActive)
        #expect(pulse.lengthCounter.counter == 0)
        #expect(pulse.output == 0)
    }

    // MARK: - Power-On & Soft Reset

    @Test("softReset disables length counter and silences channel while powerOn resets all state")
    func testSoftResetAndPowerOn() {
        var pulse = NES.APU.PulseChannel(channel: .two)
        pulse.setEnabled(true)
        pulse.writeControl(0b1111_1101) // duty 3, halt = true, constant vol = 13
        pulse.writeSweep(0b1010_1001)   // enabled, period 2, negate, shift 1
        pulse.writeTimerLow(0x55)
        pulse.writeTimerHigh(0b0000_1010) // period = 0x255, length = 254
        pulse.stepTimer() // timerValue = 0x255, dutyStep = 1

        // Advance to step 3 (high in duty 3) so output is audible prior to soft reset.
        for _ in 0..<(0x256 * 2) { pulse.stepTimer() }
        #expect(pulse.dutyStep == 3)
        #expect(pulse.output == 13)
        #expect(pulse.isActive)

        // Soft reset disables length counter and silences channel.
        pulse.softReset()
        #expect(!pulse.isActive)
        #expect(!pulse.lengthCounter.enabled)
        #expect(pulse.lengthCounter.counter == 0)
        #expect(pulse.output == 0)

        // Power-on resets all state while preserving channel identity and sweep negate mode.
        pulse.powerOn()
        #expect(pulse.channel == .two)
        #expect(pulse.sweep.negateMode == .twosComplement)
        #expect(!pulse.isActive)
        #expect(!pulse.lengthCounter.enabled)
        #expect(!pulse.lengthCounter.halt)
        #expect(pulse.dutyMode == 0)
        #expect(pulse.dutyStep == 0)
        #expect(pulse.timerPeriod == 0)
        #expect(pulse.timerValue == 0)
        #expect(!pulse.sweep.enabled)
        #expect(pulse.envelope.output == 0)
        #expect(pulse.output == 0)
    }
}
