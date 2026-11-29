import Testing
@testable import SwiftNES

@Suite("APU Noise Channel Tests")
struct APUNoiseTests {

    /// Helper that clocks the noise channel's timer enough CPU cycles to produce exactly
    /// one LFSR shift, assuming the timer has already been aligned to fire on the next step
    /// or advancing from a freshly reset state.
    private func clockLFSR(_ channel: inout NES.APU.NoiseChannel, shifts: Int) {
        for _ in 0..<shifts {
            // Advance until timerValue reaches 0, then one step fires the LFSR.
            while channel.timerValue > 0 {
                channel.stepTimer()
            }
            channel.stepTimer()
        }
    }

    // MARK: - Power-On & Reset State

    @Test("LFSR initializes to 1 on power-on and powerOn() resets all state")
    func testPowerOnInitialization() {
        var noise = NES.APU.NoiseChannel()
        #expect(noise.shiftRegister == 1)
        #expect(noise.mode == false)
        #expect(noise.periodIndex == 0)
        #expect(noise.timerPeriod == NES.APU.NoiseChannel.periodTable[0])
        #expect(noise.timerPeriod == 4)
        #expect(noise.timerValue == 0)
        #expect(!noise.isActive)
        #expect(noise.output == 0)

        // Mutate every field.
        noise.setEnabled(true)
        noise.writeControl(0x3F)
        noise.writeModeAndPeriod(0x8F)
        noise.writeLength(0x08) // table index 1 -> 254
        noise.clockQuarterFrame()
        noise.stepTimer()
        noise.stepTimer()

        #expect(noise.isActive)
        #expect(noise.mode == true)
        #expect(noise.periodIndex == 15)
        #expect(noise.timerPeriod == 4068)
        #expect(noise.shiftRegister != 1)
        #expect(noise.timerValue != 0)

        // Power-on restores cold boot state with shiftRegister == 1.
        noise.powerOn()
        #expect(noise.shiftRegister == 1)
        #expect(noise.mode == false)
        #expect(noise.periodIndex == 0)
        #expect(noise.timerPeriod == 4)
        #expect(noise.timerValue == 0)
        #expect(!noise.isActive)
        #expect(noise.lengthCounter.counter == 0)
        #expect(!noise.lengthCounter.enabled)
        #expect(!noise.lengthCounter.halt)
        #expect(noise.envelope.output == 0)
        #expect(noise.output == 0)
    }

    @Test("softReset disables length counter and preserves non-zero shift register")
    func testSoftReset() {
        var noise = NES.APU.NoiseChannel()
        noise.setEnabled(true)
        noise.writeControl(0x1F)
        noise.writeModeAndPeriod(0x02)
        noise.writeLength(0x08) // table index 1 -> 254
        noise.stepTimer()       // shiftRegister -> 0x4000

        let savedShiftRegister = noise.shiftRegister
        #expect(savedShiftRegister == 0x4000)
        #expect(noise.isActive)
        #expect(noise.output == 15)

        noise.softReset()
        #expect(!noise.isActive)
        #expect(!noise.lengthCounter.enabled)
        #expect(noise.lengthCounter.counter == 0)
        #expect(noise.output == 0)
        #expect(noise.shiftRegister == savedShiftRegister)
        #expect(noise.shiftRegister != 0)
    }

    // MARK: - LFSR Mode 0 (Long 32,767-Step Sequence)

    @Test("Mode 0 LFSR produces exact expected initial bit sequence")
    func testMode0InitialSequence() {
        var noise = NES.APU.NoiseChannel()
        noise.writeModeAndPeriod(0x00) // mode 0, period 4

        // Expected shift register states starting from 0x0001 with feedback = bit0 ^ bit1:
        //  1: 0x0001 -> fb=1 -> 0x4000
        //  2: 0x4000 -> fb=0 -> 0x2000
        // ...
        // 14: 0x0004 -> fb=0 -> 0x0002
        // 15: 0x0002 -> fb=1 -> 0x4001
        // 16: 0x4001 -> fb=1 -> 0x6000
        // 17: 0x6000 -> fb=0 -> 0x3000
        let expectedStates: [UInt16] = [
            0x4000, 0x2000, 0x1000, 0x0800, 0x0400, 0x0200, 0x0100, 0x0080,
            0x0040, 0x0020, 0x0010, 0x0008, 0x0004, 0x0002, 0x4001, 0x6000,
            0x3000
        ]

        for (index, expected) in expectedStates.enumerated() {
            clockLFSR(&noise, shifts: 1)
            #expect(
                noise.shiftRegister == expected,
                "Mode 0 shift \(index + 1): expected 0x\(String(expected, radix: 16)), got 0x\(String(noise.shiftRegister, radix: 16))"
            )
        }
    }

    @Test("Mode 0 LFSR visits all 32,767 non-zero states, never hits 0, and repeats at step 32,767")
    func testMode0FullPeriodicity() {
        var noise = NES.APU.NoiseChannel()
        noise.writeModeAndPeriod(0x00) // mode 0, period 4

        var visited = [Bool](repeating: false, count: 32_768)
        visited[Int(noise.shiftRegister)] = true

        for step in 1..<32_767 {
            clockLFSR(&noise, shifts: 1)
            let state = noise.shiftRegister
            #expect(state != 0, "LFSR must never reach 0 (step \(step))")
            #expect(state < 0x8000, "LFSR must remain 15-bit (step \(step))")
            #expect(state != 1, "Mode 0 must not repeat early at step \(step)")
            #expect(!visited[Int(state)], "Duplicate state 0x\(String(state, radix: 16)) at step \(step)")
            visited[Int(state)] = true
        }

        // Step 32,767 returns to initial seed 1.
        clockLFSR(&noise, shifts: 1)
        #expect(noise.shiftRegister == 1)

        // Verify all 32,767 non-zero 15-bit values were visited and 0 was never visited.
        #expect(!visited[0])
        for value in 1..<32_768 {
            #expect(visited[value])
        }

        // Step 32,768 repeats step 1.
        clockLFSR(&noise, shifts: 1)
        #expect(noise.shiftRegister == 0x4000)
    }

    // MARK: - LFSR Mode 1 (Short 93-Step Metallic Sequence)

    @Test("Mode 1 LFSR produces exact 93-step cycle from seed 1 and never becomes 0")
    func testMode1PeriodicityAndSequence() {
        var noise = NES.APU.NoiseChannel()
        noise.writeModeAndPeriod(0x80) // mode 1, period 4
        #expect(noise.mode == true)

        // Expected first 12 shifts from 0x0001 with feedback = bit0 ^ bit6:
        //  1: 0x0001 (b0=1, b6=0 -> fb=1) -> 0x4000
        //  2: 0x4000 (b0=0, b6=0 -> fb=0) -> 0x2000
        //  3: 0x2000 -> 0x1000
        //  4: 0x1000 -> 0x0800
        //  5: 0x0800 -> 0x0400
        //  6: 0x0400 -> 0x0200
        //  7: 0x0200 -> 0x0100
        //  8: 0x0100 -> 0x0080
        //  9: 0x0080 -> 0x0040
        // 10: 0x0040 (b0=0, b6=1 -> fb=1) -> 0x4020
        // 11: 0x4020 (b0=0, b6=0 -> fb=0) -> 0x2010
        // 12: 0x2010 (b0=0, b6=0 -> fb=0) -> 0x1008
        let expectedFirst12: [UInt16] = [
            0x4000, 0x2000, 0x1000, 0x0800, 0x0400, 0x0200,
            0x0100, 0x0080, 0x0040, 0x4020, 0x2010, 0x1008
        ]

        var cycle: [UInt16] = [noise.shiftRegister]
        var seen = Set<UInt16>([noise.shiftRegister])

        for step in 1..<93 {
            clockLFSR(&noise, shifts: 1)
            let state = noise.shiftRegister
            if step <= expectedFirst12.count {
                #expect(state == expectedFirst12[step - 1], "Mode 1 shift \(step) mismatch")
            }
            #expect(state != 0, "Mode 1 LFSR must never reach 0 (step \(step))")
            #expect(state < 0x8000, "Mode 1 LFSR must remain 15-bit (step \(step))")
            #expect(state != 1, "Mode 1 from seed 1 must not repeat before step 93 (step \(step))")
            #expect(!seen.contains(state), "Duplicate state in mode 1 cycle at step \(step)")
            seen.insert(state)
            cycle.append(state)
        }

        // Step 93 returns to initial seed 1.
        clockLFSR(&noise, shifts: 1)
        #expect(noise.shiftRegister == 1)

        // Second 93-step cycle reproduces the exact same sequence.
        for step in 1...93 {
            clockLFSR(&noise, shifts: 1)
            let expected = cycle[step % 93]
            #expect(noise.shiftRegister == expected, "Second mode 1 cycle mismatch at step \(step)")
        }
    }

    // MARK: - NTSC Period Table & Timer Cadence

    @Test("All 16 NTSC period table entries match NESDev spec and clock LFSR at exact CPU cycle intervals")
    func testNTSCPeriodTableAndExactCPUIntervals() {
        let expectedPeriods: [UInt16] = [
            4, 8, 16, 32, 64, 96, 128, 160,
            202, 254, 380, 508, 762, 1016, 2034, 4068
        ]

        #expect(NES.APU.NoiseChannel.periodTable.count == 16)
        #expect(NES.APU.NoiseChannel.periodTable == expectedPeriods)

        for (index, expectedPeriod) in expectedPeriods.enumerated() {
            var noise = NES.APU.NoiseChannel()
            let modeFlag: UInt8 = (index % 2 == 1) ? 0x80 : 0x00
            noise.writeModeAndPeriod(modeFlag | UInt8(index))

            #expect(noise.periodIndex == UInt8(index))
            #expect(noise.timerPeriod == expectedPeriod)
            #expect(noise.mode == (modeFlag != 0))

            // Initial step fires LFSR because timerValue starts at 0, reloading timerValue = period - 1.
            let initialSR = noise.shiftRegister
            noise.stepTimer()
            let afterFirstShift = noise.shiftRegister
            #expect(afterFirstShift != initialSR)
            #expect(noise.timerValue == expectedPeriod - 1)

            // Verify two consecutive full intervals of exactly `expectedPeriod` CPU cycles each.
            var previousSR = afterFirstShift
            for interval in 1...2 {
                // First `expectedPeriod - 1` CPU cycles must count down without shifting the LFSR.
                for cycle in 1..<Int(expectedPeriod) {
                    noise.stepTimer()
                    #expect(
                        noise.shiftRegister == previousSR,
                        "Period index \(index) interval \(interval) shifted early on cycle \(cycle)/\(expectedPeriod)"
                    )
                }

                // Timer has now reached 0; the next CPU cycle (`expectedPeriod`-th) shifts the LFSR.
                #expect(noise.timerValue == 0)
                noise.stepTimer()
                #expect(
                    noise.shiftRegister != previousSR,
                    "Period index \(index) interval \(interval) failed to shift on cycle \(expectedPeriod)"
                )
                #expect(noise.timerValue == expectedPeriod - 1)
                previousSR = noise.shiftRegister
            }
        }
    }

    @Test("Writing $400E ignores unused bits 6–4 and does not reset running timerValue")
    func testWriteModeAndPeriodBitMasking() {
        var noise = NES.APU.NoiseChannel()
        noise.writeModeAndPeriod(0x04) // period 64
        noise.stepTimer()              // reloads timerValue to 63
        #expect(noise.timerValue == 63)

        // Write with unused bits 6–4 set (0x70) and mode=true, index=3 (period 32).
        noise.writeModeAndPeriod(0xF3)
        #expect(noise.mode == true)
        #expect(noise.periodIndex == 3)
        #expect(noise.timerPeriod == 32)
        // Existing countdown continues until reaching 0.
        #expect(noise.timerValue == 63)
    }

    // MARK: - Output Gating

    @Test("Output is gated by LFSR bit 0 and length counter active state")
    func testOutputGatingByLFSRBit0AndLengthCounter() {
        var noise = NES.APU.NoiseChannel()
        noise.writeControl(0x1B)       // halt=0, constantVolume=1, volume=11
        noise.writeModeAndPeriod(0x00) // mode 0, period 4

        // Disabled -> lengthCounter == 0 -> output is 0 even after LFSR bit 0 becomes 0.
        clockLFSR(&noise, shifts: 1) // 0x4000 (bit 0 == 0)
        #expect((noise.shiftRegister & 1) == 0)
        #expect(!noise.isActive)
        #expect(noise.output == 0)

        // Enable and load length counter (table index 3 -> length 2).
        noise.setEnabled(true)
        noise.writeLength(3 << 3)
        #expect(noise.isActive)
        #expect(noise.lengthCounter.counter == 2)
        #expect(noise.output == 11) // bit 0 is 0 -> envelope output

        // Advance to shift 15 (14 more shifts from shift 1): shiftRegister == 0x4001 (bit 0 == 1).
        clockLFSR(&noise, shifts: 14)
        #expect(noise.shiftRegister == 0x4001)
        #expect((noise.shiftRegister & 1) == 1)
        #expect(noise.isActive)
        #expect(noise.output == 0) // gated by LFSR bit 0 == 1

        // Next shift -> 0x6000 (bit 0 == 0) -> output returns to 11.
        clockLFSR(&noise, shifts: 1)
        #expect(noise.shiftRegister == 0x6000)
        #expect((noise.shiftRegister & 1) == 0)
        #expect(noise.output == 11)

        // Clock length counter down to 0 via half-frame ticks.
        noise.clockHalfFrame() // 2 -> 1
        #expect(noise.isActive)
        #expect(noise.output == 11)

        noise.clockHalfFrame() // 1 -> 0
        #expect(!noise.isActive)
        #expect(noise.output == 0) // gated by length counter == 0 even though LFSR bit 0 == 0
    }

    @Test("Disabling channel via setEnabled(false) immediately silences output and clears length counter")
    func testDisableSilencesChannelImmediately() {
        var noise = NES.APU.NoiseChannel()
        noise.setEnabled(true)
        noise.writeControl(0x19) // constant volume = 9
        noise.writeLength(1 << 3) // table index 1 -> 254
        clockLFSR(&noise, shifts: 1) // 0x4000 -> bit 0 == 0

        #expect(noise.isActive)
        #expect(noise.output == 9)

        noise.setEnabled(false)
        #expect(!noise.isActive)
        #expect(noise.lengthCounter.counter == 0)
        #expect(noise.output == 0)
    }

    // MARK: - Register $400C & $400F (Length Counter & Envelope Integration)

    @Test("Writing $400F loads length counter and restarts envelope decay")
    func testWriteLengthLoadsCounterAndRestartsEnvelope() {
        var noise = NES.APU.NoiseChannel()
        noise.setEnabled(true)
        noise.writeControl(0x01)       // halt=0, loop=0, constantVolume=0, period=1
        noise.writeModeAndPeriod(0x00) // mode 0, period 4
        clockLFSR(&noise, shifts: 1)   // 0x4000 -> bit 0 == 0

        // Write $400F with bits 7–3 = 5 (table index 5 -> length 4) and ignored lower bits 0b111.
        noise.writeLength((5 << 3) | 0x07)
        #expect(noise.lengthCounter.counter == 4)
        #expect(noise.isActive)
        #expect(noise.envelope.startFlag == true)

        // First quarter-frame clock handles startFlag: decayLevel = 15, divider = 1.
        noise.clockQuarterFrame()
        #expect(noise.envelope.startFlag == false)
        #expect(noise.envelope.decayLevel == 15)
        #expect(noise.output == 15)

        // Next two quarter-frame clocks: divider 1 -> 0, then 0 -> reload 1 & decayLevel 15 -> 14.
        noise.clockQuarterFrame()
        #expect(noise.output == 15)
        noise.clockQuarterFrame()
        #expect(noise.envelope.decayLevel == 14)
        #expect(noise.output == 14)

        // Two more quarter-frame clocks: decayLevel 14 -> 13.
        noise.clockQuarterFrame()
        noise.clockQuarterFrame()
        #expect(noise.envelope.decayLevel == 13)
        #expect(noise.output == 13)

        // Writing $400F again reloads length counter and sets envelope startFlag.
        noise.writeLength(0 << 3) // table index 0 -> length 10
        #expect(noise.lengthCounter.counter == 10)
        #expect(noise.envelope.startFlag == true)

        // Next quarter-frame clock restarts envelope back to 15.
        noise.clockQuarterFrame()
        #expect(noise.envelope.decayLevel == 15)
        #expect(noise.output == 15)
    }

    @Test("Writing $400C sets both lengthCounter.halt and envelope.loop")
    func testWriteControlHaltAndLoop() {
        var noise = NES.APU.NoiseChannel()
        noise.setEnabled(true)
        noise.writeControl(0x20) // halt/loop = 1, constantVolume = 0, period = 0
        noise.writeLength(3 << 3) // table index 3 -> length 2
        clockLFSR(&noise, shifts: 1) // 0x4000 -> bit 0 == 0

        #expect(noise.lengthCounter.halt == true)
        #expect(noise.envelope.loop == true)

        // Half-frame clocks must not decrement length counter while halted.
        noise.clockHalfFrame()
        noise.clockHalfFrame()
        #expect(noise.lengthCounter.counter == 2)
        #expect(noise.isActive)

        // Quarter-frame clocks decay envelope from 15 down to 0, then loop back to 15.
        noise.clockQuarterFrame() // start -> 15
        #expect(noise.output == 15)

        for expected in stride(from: 14, through: 0, by: -1) {
            noise.clockQuarterFrame()
            #expect(noise.output == UInt8(expected))
        }

        // Loop wraps 0 -> 15.
        noise.clockQuarterFrame()
        #expect(noise.output == 15)
    }

    @Test("Writing $400F while disabled does not load length counter but still restarts envelope")
    func testWriteLengthWhileDisabled() {
        var noise = NES.APU.NoiseChannel()
        noise.writeControl(0x00) // decay mode, period 0
        #expect(!noise.isActive)

        noise.writeLength(1 << 3)
        #expect(noise.lengthCounter.counter == 0)
        #expect(!noise.isActive)
        #expect(noise.envelope.startFlag == true)

        noise.clockQuarterFrame()
        #expect(noise.envelope.decayLevel == 15)
        #expect(noise.output == 0) // still muted because length counter is 0
    }
}
