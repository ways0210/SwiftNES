import Testing
@testable import SwiftNES

@Suite("APU Frame Counter Tests")
struct APUFrameCounterTests {

    @Test("Mode 0 (4-step) emits exact quarter/half frames, IRQ, and wraps at 29830")
    func testMode0ExactCycleSchedule() {
        var fc = NES.APU.FrameCounter()
        fc.powerOn()

        #expect(fc.mode == 0)
        #expect(!fc.irqInhibit)
        #expect(!fc.irqFlag)
        #expect(fc.cycle == 0)

        var quarterCycles: [Int] = []
        var halfCycles: [Int] = []
        var firstIRQCycle: Int?

        for step in 1...29_830 {
            let result = fc.step()
            if result.quarterFrame {
                quarterCycles.append(step)
            }
            if result.halfFrame {
                halfCycles.append(step)
            }
            if fc.irqFlag && firstIRQCycle == nil {
                firstIRQCycle = step
            }
        }

        #expect(quarterCycles == [7457, 14913, 22371, 29829])
        #expect(halfCycles == [14913, 29829])
        #expect(firstIRQCycle == 29828)
        #expect(fc.irqFlag)
        #expect(fc.cycle == 0)

        // Verify a second consecutive 4-step sequence repeats identically.
        fc.clearIRQ()
        var secondQuarterCycles: [Int] = []
        var secondHalfCycles: [Int] = []
        for step in 1...29_830 {
            let result = fc.step()
            if result.quarterFrame { secondQuarterCycles.append(step) }
            if result.halfFrame { secondHalfCycles.append(step) }
        }
        #expect(secondQuarterCycles == [7457, 14913, 22371, 29829])
        #expect(secondHalfCycles == [14913, 29829])
        #expect(fc.irqFlag)
        #expect(fc.cycle == 0)
    }

    @Test("Mode 0 asserts IRQ on cycles 29828, 29829, and 29830")
    func testMode0IRQThreeCycleWindow() {
        var fc = NES.APU.FrameCounter()
        fc.powerOn()

        for _ in 1...29_827 {
            _ = fc.step()
        }
        #expect(!fc.irqFlag)

        // Cycle 29828: IRQ asserted.
        let r29828 = fc.step()
        #expect(r29828 == NES.APU.FrameCounter.TickResult())
        #expect(fc.irqFlag)

        // Clearing after 29828 -> re-asserted on 29829 along with quarter+half frame.
        fc.clearIRQ()
        #expect(!fc.irqFlag)
        let r29829 = fc.step()
        #expect(r29829 == NES.APU.FrameCounter.TickResult(quarterFrame: true, halfFrame: true))
        #expect(fc.irqFlag)

        // Clearing after 29829 -> re-asserted on 29830 and cycle resets to 0.
        fc.clearIRQ()
        let r29830 = fc.step()
        #expect(r29830 == NES.APU.FrameCounter.TickResult())
        #expect(fc.irqFlag)
        #expect(fc.cycle == 0)

        // Clearing after 29830 stays cleared on cycle 1 of next frame.
        fc.clearIRQ()
        _ = fc.step()
        #expect(!fc.irqFlag)
        #expect(fc.cycle == 1)
    }

    @Test("IRQ inhibit suppresses Frame IRQ and immediately clears existing irqFlag")
    func testIRQInhibit() {
        var fc = NES.APU.FrameCounter()
        fc.powerOn()

        // Run until IRQ is set at 29828.
        for _ in 1...29_828 {
            _ = fc.step()
        }
        #expect(fc.irqFlag)

        // Setting bit 6 (IRQ inhibit) clears irqFlag immediately.
        let writeResult = fc.writeControl(0x40, isOddCPUCycle: false)
        #expect(writeResult == NES.APU.FrameCounter.TickResult())
        #expect(fc.mode == 0)
        #expect(fc.irqInhibit)
        #expect(!fc.irqFlag)

        // Advance past the 3-cycle write delay + full 4-step frame; IRQ must never assert.
        for _ in 0..<(3 + 29_830) {
            _ = fc.step()
            #expect(!fc.irqFlag)
        }
    }

    @Test("Mode 1 (5-step) triggers immediate quarter+half clock on write and follows exact 37282-cycle schedule")
    func testMode1ImmediateClockAndSchedule() {
        var fc = NES.APU.FrameCounter()
        fc.powerOn()

        // Writing mode 1 returns immediate quarter + half frame tick.
        let immediate = fc.writeControl(0x80, isOddCPUCycle: false)
        #expect(immediate == NES.APU.FrameCounter.TickResult(quarterFrame: true, halfFrame: true))
        #expect(fc.mode == 1)
        #expect(!fc.irqInhibit)

        // Flush the 3-cycle write delay so cycle resets cleanly to 0.
        for _ in 0..<3 {
            _ = fc.step()
        }
        #expect(fc.cycle == 0)

        var quarterCycles: [Int] = []
        var halfCycles: [Int] = []

        for step in 1...37_282 {
            let result = fc.step()
            if result.quarterFrame {
                quarterCycles.append(step)
            }
            if result.halfFrame {
                halfCycles.append(step)
            }
            #expect(!fc.irqFlag, "5-step mode must never assert Frame IRQ (failed at cycle \(step))")
        }

        #expect(quarterCycles == [7457, 14913, 22371, 37281])
        #expect(halfCycles == [14913, 37281])
        #expect(fc.cycle == 0)
    }

    @Test("$4017 write delays counter reset by 3 CPU cycles on even cycle and 4 CPU cycles on odd cycle")
    func testWriteControlResetDelay() {
        // Even CPU cycle -> 3-cycle delay.
        var evenFC = NES.APU.FrameCounter()
        for _ in 0..<100 {
            _ = evenFC.step()
        }
        #expect(evenFC.cycle == 100)

        let evenImmediate = evenFC.writeControl(0x00, isOddCPUCycle: false)
        #expect(evenImmediate == NES.APU.FrameCounter.TickResult())

        _ = evenFC.step()
        #expect(evenFC.cycle == 101)
        _ = evenFC.step()
        #expect(evenFC.cycle == 102)
        _ = evenFC.step()
        #expect(evenFC.cycle == 0)

        // Next quarter frame occurs 7457 cycles after reset.
        for _ in 1..<7457 {
            #expect(evenFC.step() == NES.APU.FrameCounter.TickResult())
        }
        #expect(evenFC.step() == NES.APU.FrameCounter.TickResult(quarterFrame: true))

        // Odd CPU cycle -> 4-cycle delay.
        var oddFC = NES.APU.FrameCounter()
        for _ in 0..<100 {
            _ = oddFC.step()
        }
        #expect(oddFC.cycle == 100)

        let oddImmediate = oddFC.writeControl(0x00, isOddCPUCycle: true)
        #expect(oddImmediate == NES.APU.FrameCounter.TickResult())

        _ = oddFC.step()
        #expect(oddFC.cycle == 101)
        _ = oddFC.step()
        #expect(oddFC.cycle == 102)
        _ = oddFC.step()
        #expect(oddFC.cycle == 103)
        _ = oddFC.step()
        #expect(oddFC.cycle == 0)

        // Next quarter frame occurs 7457 cycles after reset.
        for _ in 1..<7457 {
            #expect(oddFC.step() == NES.APU.FrameCounter.TickResult())
        }
        #expect(oddFC.step() == NES.APU.FrameCounter.TickResult(quarterFrame: true))
    }

    @Test("Scheduled events still fire during pending $4017 reset delay")
    func testEventFiresDuringWriteDelay() {
        var fc = NES.APU.FrameCounter()
        for _ in 0..<7455 {
            _ = fc.step()
        }
        #expect(fc.cycle == 7455)

        // Write on even cycle (3-cycle delay): step 1 -> 7456, step 2 -> 7457 (quarter frame), step 3 -> reset to 0.
        _ = fc.writeControl(0x00, isOddCPUCycle: false)

        #expect(fc.step() == NES.APU.FrameCounter.TickResult())
        #expect(fc.cycle == 7456)

        #expect(fc.step() == NES.APU.FrameCounter.TickResult(quarterFrame: true))
        #expect(fc.cycle == 7457)

        #expect(fc.step() == NES.APU.FrameCounter.TickResult())
        #expect(fc.cycle == 0)
    }

    @Test("powerOn clears mode, irqInhibit, irqFlag, cycle, and pending write delay")
    func testPowerOnResetsAllState() {
        var fc = NES.APU.FrameCounter()
        _ = fc.writeControl(0xC0, isOddCPUCycle: true) // mode=1, irqInhibit=true, delay=4
        _ = fc.step()

        fc.powerOn()
        #expect(fc.mode == 0)
        #expect(!fc.irqInhibit)
        #expect(!fc.irqFlag)
        #expect(fc.cycle == 0)

        // Ensure no lingering write delay resets cycle after 3 or 4 steps.
        for expectedCycle: UInt32 in 1...6 {
            _ = fc.step()
            #expect(fc.cycle == expectedCycle)
        }
    }

    @Test("softReset preserves mode and irqInhibit, clears irqFlag, and schedules 3/4-cycle reset")
    func testSoftResetBehavior() {
        // Test preserving mode=1 and irqInhibit=true with even cycle (3-cycle delay).
        var fc1 = NES.APU.FrameCounter()
        _ = fc1.writeControl(0xC0, isOddCPUCycle: false)
        for _ in 0..<50 {
            _ = fc1.step()
        }
        #expect(fc1.cycle == 47)

        fc1.softReset(isOddCPUCycle: false)
        #expect(fc1.mode == 1)
        #expect(fc1.irqInhibit)
        #expect(!fc1.irqFlag)
        #expect(fc1.cycle == 47)

        _ = fc1.step()
        #expect(fc1.cycle == 48)
        _ = fc1.step()
        #expect(fc1.cycle == 49)
        _ = fc1.step()
        #expect(fc1.cycle == 0)

        // Test clearing active irqFlag while preserving mode=0, irqInhibit=false with odd cycle (4-cycle delay).
        var fc2 = NES.APU.FrameCounter()
        for _ in 0..<29_828 {
            _ = fc2.step()
        }
        #expect(fc2.irqFlag)

        fc2.softReset(isOddCPUCycle: true)
        #expect(fc2.mode == 0)
        #expect(!fc2.irqInhibit)
        #expect(!fc2.irqFlag)

        // Wait 4 cycles for reset (note: cycles 29829 and 29830 pass before reset,
        // so test from a mid-frame cycle as well).
        var fc3 = NES.APU.FrameCounter()
        for _ in 0..<200 {
            _ = fc3.step()
        }
        fc3.softReset(isOddCPUCycle: true)
        #expect(fc3.mode == 0)
        #expect(!fc3.irqInhibit)
        _ = fc3.step()
        #expect(fc3.cycle == 201)
        _ = fc3.step()
        #expect(fc3.cycle == 202)
        _ = fc3.step()
        #expect(fc3.cycle == 203)
        _ = fc3.step()
        #expect(fc3.cycle == 0)
    }
}
