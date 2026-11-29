import Testing
@testable import SwiftNES

@Suite("APU Triangle Channel Tests")
struct APUTriangleTests {

    /// Helper that enables and primes a TriangleChannel so both length and linear
    /// counters are active and ready to clock the sequencer.
    private func makeActiveTriangle(
        timerPeriod: UInt16 = 2,
        linearReload: UInt8 = 10,
        linearControl: Bool = false,
        lengthTableIndex: UInt8 = 0 // table[0] = 10
    ) -> NES.APU.TriangleChannel {
        var triangle = NES.APU.TriangleChannel()
        triangle.setEnabled(true)
        let controlByte: UInt8 = (linearControl ? 0x80 : 0x00) | (linearReload & 0x7F)
        triangle.writeLinearControl(controlByte)
        triangle.writeTimerLow(UInt8(timerPeriod & 0xFF))
        let highByte = ((lengthTableIndex & 0x1F) << 3) | UInt8((timerPeriod >> 8) & 0x07)
        triangle.writeTimerHigh(highByte)
        triangle.clockQuarterFrame()
        return triangle
    }

    // MARK: - 32-Step Sequence & Wrap-Around

    @Test("32-step triangle waveform sequence matches NESDev table and wraps around cleanly")
    func testWaveformSequenceAndWrapAround() {
        let expectedSequence: [UInt8] = [
            15, 14, 13, 12, 11, 10,  9,  8,
             7,  6,  5,  4,  3,  2,  1,  0,
             0,  1,  2,  3,  4,  5,  6,  7,
             8,  9, 10, 11, 12, 13, 14, 15
        ]

        #expect(NES.APU.TriangleChannel.sequence.count == 32)
        #expect(NES.APU.TriangleChannel.sequence == expectedSequence)

        // Period 2 -> advances every 3 CPU cycles. Initial timerValue is 0 so
        // the very first stepTimer() reloads to 2 and advances to step 1.
        var triangle = makeActiveTriangle(timerPeriod: 2, linearReload: 127, linearControl: true)
        #expect(triangle.sequenceStep == 0)
        #expect(triangle.output == 15)

        var observedOutputs: [UInt8] = [triangle.output]

        // Step across 2 full periods (64 sequencer steps) to verify full table + wrap-around.
        for stepIndex in 1...64 {
            // First step happens immediately when timerValue == 0; subsequent steps take (period + 1) = 3 cycles.
            let cycles = (stepIndex == 1) ? 1 : 3
            for _ in 0..<cycles {
                triangle.stepTimer()
            }
            let expectedStep = UInt8(stepIndex & 0x1F)
            #expect(triangle.sequenceStep == expectedStep)
            #expect(triangle.output == expectedSequence[Int(expectedStep)])
            observedOutputs.append(triangle.output)
        }

        // First 32 samples equal the exact sequence, and samples 32..<64 repeat identically.
        #expect(Array(observedOutputs[0..<32]) == expectedSequence)
        #expect(Array(observedOutputs[32..<64]) == expectedSequence)
        #expect(observedOutputs[64] == 15)
    }

    // MARK: - CPU-Rate Timer Stepping & 11-Bit Period Registers

    @Test("Timer advances sequencer every (timerPeriod + 1) CPU cycles")
    func testCPURateTimerStepping() {
        let period: UInt16 = 7 // 8 CPU cycles per sequencer step
        var triangle = makeActiveTriangle(timerPeriod: period)

        // Initial timerValue is 0 -> first cycle reloads to 7 and advances step 0 -> 1.
        #expect(triangle.timerPeriod == 7)
        #expect(triangle.timerValue == 0)
        #expect(triangle.sequenceStep == 0)

        triangle.stepTimer()
        #expect(triangle.timerValue == 7)
        #expect(triangle.sequenceStep == 1)
        #expect(triangle.output == 14)

        // Next 7 CPU cycles decrement timerValue from 7 down to 0 without advancing step.
        for expectedRemaining in stride(from: UInt16(6), through: 0, by: -1) {
            triangle.stepTimer()
            #expect(triangle.timerValue == expectedRemaining)
            #expect(triangle.sequenceStep == 1)
        }

        // 8th CPU cycle (timerPeriod + 1) reloads timerValue = 7 and advances step 1 -> 2.
        triangle.stepTimer()
        #expect(triangle.timerValue == 7)
        #expect(triangle.sequenceStep == 2)
        #expect(triangle.output == 13)

        // Verify another 4 steps take exactly 4 * (period + 1) = 32 CPU cycles.
        for _ in 0..<(4 * Int(period + 1)) {
            triangle.stepTimer()
        }
        #expect(triangle.sequenceStep == 6)
        #expect(triangle.timerValue == 7)
        #expect(triangle.output == 9)
    }

    @Test("Timer period combines $400A low 8 bits and $400B high 3 bits independently")
    func testElevenBitTimerPeriodRegisters() {
        var triangle = NES.APU.TriangleChannel()
        triangle.setEnabled(true)

        triangle.writeTimerLow(0xA5)
        #expect(triangle.timerPeriod == 0x00A5)

        // High register: bits 7-3 = length index 0b10101 (21), bits 2-0 = timer high 0b101 (5).
        triangle.writeTimerHigh((21 << 3) | 0x05)
        #expect(triangle.timerPeriod == 0x05A5)
        #expect(triangle.lengthCounter.counter == NES.APU.LengthCounter.table[21])
        #expect(triangle.linearReloadFlag)

        // Updating low byte must preserve high 3 bits.
        triangle.writeTimerLow(0x3C)
        #expect(triangle.timerPeriod == 0x053C)

        // Updating high byte must preserve low 8 bits and mask to 3 high bits.
        triangle.writeTimerHigh(0xFF) // high 3 bits = 7, length index = 31 (table[31] = 30)
        #expect(triangle.timerPeriod == 0x073C)
        #expect(triangle.lengthCounter.counter == 30)
    }

    // MARK: - Linear Counter & Control Flag

    @Test("Linear counter clears reload flag and counts down when linearControlFlag is false")
    func testLinearCounterWithControlFlagFalse() {
        var triangle = NES.APU.TriangleChannel()
        triangle.setEnabled(true)

        // Control flag = false, reload value = 3.
        triangle.writeLinearControl(0x03)
        #expect(!triangle.linearControlFlag)
        #expect(!triangle.lengthCounter.halt)
        #expect(triangle.linearReloadValue == 3)
        #expect(triangle.linearCounter == 0)
        #expect(!triangle.linearReloadFlag)

        // Writing $400B sets linearReloadFlag.
        triangle.writeTimerHigh(0x08) // length index 1 (254), high timer 0
        #expect(triangle.linearReloadFlag)

        // Quarter frame 1: loads reloadValue (3) and clears reload flag because control == false.
        triangle.clockQuarterFrame()
        #expect(triangle.linearCounter == 3)
        #expect(!triangle.linearReloadFlag)

        // Quarter frames 2..4: decrement 3 -> 2 -> 1 -> 0.
        triangle.clockQuarterFrame()
        #expect(triangle.linearCounter == 2)
        triangle.clockQuarterFrame()
        #expect(triangle.linearCounter == 1)
        triangle.clockQuarterFrame()
        #expect(triangle.linearCounter == 0)

        // Additional quarter frames saturate at 0.
        triangle.clockQuarterFrame()
        #expect(triangle.linearCounter == 0)
    }

    @Test("Linear counter keeps reload flag set every quarter frame when linearControlFlag is true")
    func testLinearCounterWithControlFlagTrue() {
        var triangle = NES.APU.TriangleChannel()
        triangle.setEnabled(true)

        // Control flag = true (bit 7), reload value = 5.
        triangle.writeLinearControl(0x80 | 5)
        #expect(triangle.linearControlFlag)
        #expect(triangle.lengthCounter.halt)
        #expect(triangle.linearReloadValue == 5)

        // Trigger reload flag via $400B.
        triangle.writeTimerHigh((3 << 3) | 0x00) // length index 3 -> 2
        #expect(triangle.linearReloadFlag)
        #expect(triangle.lengthCounter.counter == 2)

        // Quarter frames repeatedly reload and keep reloadFlag set.
        triangle.clockQuarterFrame()
        #expect(triangle.linearCounter == 5)
        #expect(triangle.linearReloadFlag)

        // Even updating reloadValue while control == true takes effect on next quarter frame.
        triangle.writeLinearControl(0x80 | 12)
        triangle.clockQuarterFrame()
        #expect(triangle.linearCounter == 12)
        #expect(triangle.linearReloadFlag)

        // Half-frame ticks must not decrement length counter while control/halt is true.
        triangle.clockHalfFrame()
        triangle.clockHalfFrame()
        #expect(triangle.lengthCounter.counter == 2)

        // Clearing control flag allows reload once on the next quarter frame, then clears reloadFlag.
        triangle.writeLinearControl(0x00 | 2)
        #expect(!triangle.linearControlFlag)
        #expect(!triangle.lengthCounter.halt)
        #expect(triangle.linearReloadFlag)

        triangle.clockQuarterFrame()
        #expect(triangle.linearCounter == 2)
        #expect(!triangle.linearReloadFlag)

        // Now subsequent quarter frames decrement linearCounter and half frames decrement lengthCounter.
        triangle.clockQuarterFrame()
        #expect(triangle.linearCounter == 1)
        triangle.clockQuarterFrame()
        #expect(triangle.linearCounter == 0)

        triangle.clockHalfFrame()
        #expect(triangle.lengthCounter.counter == 1)
        triangle.clockHalfFrame()
        #expect(triangle.lengthCounter.counter == 0)
        #expect(!triangle.isActive)
    }

    // MARK: - Sequencer Halting & DAC Hold (Anti-Popping)

    @Test("Sequencer halts and holds last DAC value when linearCounter reaches zero")
    func testSequencerHaltsOnLinearCounterZeroAndHoldsDAC() {
        var triangle = makeActiveTriangle(timerPeriod: 2, linearReload: 1, linearControl: false)

        // Advance to step 5 (output = 10, neither 0 nor 15).
        // Step 1 on cycle 1, then 4 more steps * 3 cycles = 13 cycles total.
        for _ in 0..<13 {
            triangle.stepTimer()
        }
        #expect(triangle.sequenceStep == 5)
        #expect(triangle.output == 10)
        #expect(triangle.isActive)

        // Clock quarter frame so linearCounter decrements 1 -> 0 while lengthCounter stays > 0.
        triangle.clockQuarterFrame()
        #expect(triangle.linearCounter == 0)
        #expect(triangle.lengthCounter.isActive)

        // Stepping the timer many cycles must NOT advance sequenceStep and must hold output == 10.
        for _ in 0..<100 {
            triangle.stepTimer()
        }
        #expect(triangle.sequenceStep == 5)
        #expect(triangle.output == 10)

        // Reloading linearCounter resumes smoothly from step 5 -> 6 without resetting to 0.
        triangle.writeTimerHigh((0 << 3) | 0x00) // sets linearReloadFlag
        triangle.clockQuarterFrame()
        #expect(triangle.linearCounter == 1)

        // Advance until step increments once (at most period + 1 = 3 cycles).
        for _ in 0..<3 {
            triangle.stepTimer()
        }
        #expect(triangle.sequenceStep == 6)
        #expect(triangle.output == 9)
    }

    @Test("Sequencer halts and holds last DAC value when lengthCounter reaches zero")
    func testSequencerHaltsOnLengthCounterZeroAndHoldsDAC() {
        // Length index 3 -> lengthCounter = 2; linearReload = 50 so linearCounter stays active.
        var triangle = makeActiveTriangle(
            timerPeriod: 2,
            linearReload: 50,
            linearControl: false,
            lengthTableIndex: 3
        )

        // Advance to step 10 (output = 5).
        // 1 cycle for step 1 + 9 * 3 = 28 cycles.
        for _ in 0..<28 {
            triangle.stepTimer()
        }
        #expect(triangle.sequenceStep == 10)
        #expect(triangle.output == 5)
        #expect(triangle.isActive)

        // Expire length counter via 2 half-frame clocks while linearCounter > 0.
        triangle.clockHalfFrame()
        #expect(triangle.lengthCounter.counter == 1)
        #expect(triangle.isActive)

        triangle.clockHalfFrame()
        #expect(triangle.lengthCounter.counter == 0)
        #expect(!triangle.isActive)
        #expect(triangle.linearCounter == 50)

        // Timer keeps ticking, but sequencer stays halted at step 10 holding DAC output 5 (no snap to 0).
        for _ in 0..<100 {
            triangle.stepTimer()
        }
        #expect(triangle.sequenceStep == 10)
        #expect(triangle.output == 5)
    }

    // MARK: - Ultrasonic Period Guard

    @Test("Ultrasonic timer periods 0 and 1 do not advance the sequencer")
    func testUltrasonicPeriodsSilenced() {
        // Period 0
        var triangle0 = makeActiveTriangle(timerPeriod: 0, linearReload: 50, linearControl: true)
        #expect(triangle0.isActive)
        #expect(triangle0.linearCounter == 50)
        #expect(triangle0.sequenceStep == 0)

        for _ in 0..<64 {
            triangle0.stepTimer()
        }
        #expect(triangle0.sequenceStep == 0)
        #expect(triangle0.timerValue == 0)
        #expect(triangle0.output == 15)

        // Period 1
        var triangle1 = makeActiveTriangle(timerPeriod: 1, linearReload: 50, linearControl: true)
        #expect(triangle1.isActive)
        #expect(triangle1.linearCounter == 50)
        #expect(triangle1.sequenceStep == 0)

        for _ in 0..<64 {
            triangle1.stepTimer()
        }
        #expect(triangle1.sequenceStep == 0)
        #expect(triangle1.output == 15)

        // Raising period to 2 immediately permits advancing again.
        triangle1.writeTimerLow(2)
        for _ in 0..<3 {
            triangle1.stepTimer()
        }
        #expect(triangle1.sequenceStep == 1)
        #expect(triangle1.output == 14)
    }

    // MARK: - $4015 Enable/Disable, Soft Reset & Power-On

    @Test("$4015 disable clears length counter and blocks reloads while still setting linearReloadFlag on $400B")
    func testEnableDisableBehavior() {
        var triangle = NES.APU.TriangleChannel()
        #expect(!triangle.isActive)
        #expect(!triangle.lengthCounter.enabled)

        // Writing $400B while disabled must NOT load lengthCounter, but DOES update timer high bits & linearReloadFlag.
        triangle.writeLinearControl(0x10)
        triangle.writeTimerHigh((1 << 3) | 0x04) // index 1 (254), high timer 4
        #expect(!triangle.isActive)
        #expect(triangle.lengthCounter.counter == 0)
        #expect(triangle.timerPeriod == 0x0400)
        #expect(triangle.linearReloadFlag)

        // Enable, load, advance to step 4 (output = 11).
        triangle.setEnabled(true)
        triangle.writeTimerLow(2)
        triangle.writeTimerHigh(0x00) // index 0 (10), high timer 0 -> period = 2
        triangle.clockQuarterFrame()
        #expect(triangle.isActive)

        for _ in 0..<10 { // 1 + 3*3 = 10 cycles -> step 4
            triangle.stepTimer()
        }
        #expect(triangle.sequenceStep == 4)
        #expect(triangle.output == 11)

        // Disabling via $4015 bit 2 zeroes length counter and freezes sequencer without snapping output to 0.
        triangle.setEnabled(false)
        #expect(!triangle.isActive)
        #expect(triangle.lengthCounter.counter == 0)

        for _ in 0..<30 {
            triangle.stepTimer()
        }
        #expect(triangle.sequenceStep == 4)
        #expect(triangle.output == 11)

        // Re-enabling does not resurrect previous lengthCounter value.
        triangle.setEnabled(true)
        #expect(!triangle.isActive)
        #expect(triangle.lengthCounter.counter == 0)
    }

    @Test("softReset silences counters without popping DAC while powerOn resets all state")
    func testSoftResetAndPowerOn() {
        var triangle = makeActiveTriangle(
            timerPeriod: 3,
            linearReload: 25,
            linearControl: true,
            lengthTableIndex: 1 // 254
        )

        // Advance to step 7 (output = 8).
        // 1 cycle for step 1 + 6 * 4 cycles = 25 cycles.
        for _ in 0..<25 {
            triangle.stepTimer()
        }
        #expect(triangle.sequenceStep == 7)
        #expect(triangle.output == 8)
        #expect(triangle.isActive)
        #expect(triangle.linearCounter == 25)
        #expect(triangle.linearReloadFlag)

        // Soft reset: disables length counter, clears linear counter & reload flag, holds sequenceStep/output.
        triangle.softReset()
        #expect(!triangle.lengthCounter.enabled)
        #expect(triangle.lengthCounter.counter == 0)
        #expect(!triangle.isActive)
        #expect(triangle.linearCounter == 0)
        #expect(!triangle.linearReloadFlag)
        #expect(triangle.sequenceStep == 7)
        #expect(triangle.output == 8)

        // Stepping after softReset must remain halted at step 7.
        for _ in 0..<40 {
            triangle.stepTimer()
        }
        #expect(triangle.sequenceStep == 7)
        #expect(triangle.output == 8)

        // Power-on resets every field back to cold defaults (sequenceStep = 0, output = 15).
        triangle.powerOn()
        #expect(!triangle.lengthCounter.enabled)
        #expect(!triangle.lengthCounter.halt)
        #expect(triangle.lengthCounter.counter == 0)
        #expect(!triangle.isActive)
        #expect(!triangle.linearControlFlag)
        #expect(triangle.linearReloadValue == 0)
        #expect(triangle.linearCounter == 0)
        #expect(!triangle.linearReloadFlag)
        #expect(triangle.timerPeriod == 0)
        #expect(triangle.timerValue == 0)
        #expect(triangle.sequenceStep == 0)
        #expect(triangle.output == 15)
    }
}
