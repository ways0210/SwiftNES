import Testing
@testable import SwiftNES

@Suite("APU DMC Channel Tests")
struct APUDMCTests {
    typealias DMC = NES.APU.DMCChannel

    /// Advances the DMC channel by `cycles` CPU cycles, returning the total DMA stall cycles.
    @discardableResult
    private func step(
        _ dmc: inout DMC,
        cycles: Int,
        readMemory: ((UInt16) -> UInt8)? = nil
    ) -> Int {
        var totalStall = 0
        for _ in 0..<cycles {
            totalStall += Int(dmc.step(readMemory: readMemory))
        }
        return totalStall
    }

    // MARK: - Rate Table & Timer Timing

    @Test("NTSC rate table matches 2A03 hardware specification")
    func testNTSCRateTable() {
        let expected: [UInt16] = [
            428, 380, 340, 320, 286, 254, 226, 214,
            190, 160, 142, 128, 106, 84, 72, 54
        ]
        #expect(DMC.rateTable.count == 16)
        #expect(DMC.rateTable == expected)
    }

    @Test(
        "Each rate index clocks the output unit at the exact NTSC CPU-cycle interval",
        arguments: Array(0..<16)
    )
    func testExactCPUCycleIntervalPerRateIndex(rateIndex: Int) {
        let expectedPeriod = Int(DMC.rateTable[rateIndex])
        var dmc = DMC()
        dmc.writeControl(UInt8(rateIndex))
        #expect(dmc.rateIndex == UInt8(rateIndex))
        #expect(dmc.ratePeriod == DMC.rateTable[rateIndex])

        dmc.writeDirectLoad(0)
        dmc.writeSampleAddress(0x00)
        dmc.writeSampleLength(0x00) // 1 byte

        // All bits set -> outputLevel increments by +2 on every active output clock (8 changes).
        let reader: (UInt16) -> UInt8 = { _ in 0xFF }
        let enableStall = dmc.setEnabled(true, readMemory: reader)
        #expect(enableStall == 4)

        var changeCycles: [Int] = []
        var lastLevel = dmc.outputLevel
        let maxCycles = Int(DMC.rateTable[0]) + expectedPeriod * 20

        for cycle in 1...maxCycles {
            dmc.step(readMemory: reader)
            if dmc.outputLevel != lastLevel {
                changeCycles.append(cycle)
                lastLevel = dmc.outputLevel
                if changeCycles.count == 8 {
                    break
                }
            }
        }

        #expect(changeCycles.count == 8)
        for i in 1..<changeCycles.count {
            #expect(changeCycles[i] - changeCycles[i - 1] == expectedPeriod)
        }
    }

    // MARK: - Register Decoding ($4011, $4012, $4013)

    @Test("$4011 direct load masks output level to 7 bits (0...127)")
    func testDirectLoadMasking() {
        var dmc = DMC()

        dmc.writeDirectLoad(0x00)
        #expect(dmc.outputLevel == 0)

        dmc.writeDirectLoad(0x7F)
        #expect(dmc.outputLevel == 127)

        dmc.writeDirectLoad(0x80)
        #expect(dmc.outputLevel == 0)

        dmc.writeDirectLoad(0xFF)
        #expect(dmc.outputLevel == 127)

        dmc.writeDirectLoad(0xA5)
        #expect(dmc.outputLevel == 0x25)
    }

    @Test("$4012 computes sample address as 0xC000 + value * 64")
    func testSampleAddressRegister() {
        var dmc = DMC()

        dmc.writeSampleAddress(0x00)
        #expect(dmc.sampleAddress == 0xC000)

        dmc.writeSampleAddress(0x01)
        #expect(dmc.sampleAddress == 0xC040)

        dmc.writeSampleAddress(0x80)
        #expect(dmc.sampleAddress == 0xE000)

        dmc.writeSampleAddress(0xFF)
        #expect(dmc.sampleAddress == 0xFFC0)
    }

    @Test("$4013 computes sample length as value * 16 + 1")
    func testSampleLengthRegister() {
        var dmc = DMC()

        dmc.writeSampleLength(0x00)
        #expect(dmc.sampleLength == 1)

        dmc.writeSampleLength(0x01)
        #expect(dmc.sampleLength == 17)

        dmc.writeSampleLength(0x0F)
        #expect(dmc.sampleLength == 241)

        dmc.writeSampleLength(0xFF)
        #expect(dmc.sampleLength == 4081)
    }

    @Test("Memory reader wraps currentAddress from $FFFF to $8000")
    func testAddressWrapFromFFFFTo8000() {
        var dmc = DMC()
        dmc.writeControl(0x0F) // Fastest rate: 54 cycles
        dmc.writeSampleAddress(0xFF) // 0xFFC0 (64 bytes before 0xFFFF inclusive)
        dmc.writeSampleLength(0x04)  // 4 * 16 + 1 = 65 bytes -> 0xFFC0...0xFFFF + 0x8000

        var fetchedAddresses: [UInt16] = []
        let reader: (UInt16) -> UInt8 = { address in
            fetchedAddresses.append(address)
            return 0x55
        }

        let initialStall = dmc.setEnabled(true, readMemory: reader)
        #expect(initialStall == 4)
        #expect(fetchedAddresses == [0xFFC0])
        #expect(dmc.currentAddress == 0xFFC1)
        #expect(dmc.bytesRemaining == 64)

        // Advance through enough output clocks to fetch the remaining 64 bytes.
        // First timer tick uses power-on period (428); subsequent ticks use 54 cycles.
        // 8 output ticks per byte -> 65 bytes require ~520 output ticks.
        var totalStepStalls = 0
        let maxCycles = 428 + 54 * 600
        for _ in 0..<maxCycles {
            totalStepStalls += Int(dmc.step(readMemory: reader))
            if fetchedAddresses.count == 65 {
                break
            }
        }

        #expect(fetchedAddresses.count == 65)
        for offset in 0..<64 {
            #expect(fetchedAddresses[offset] == UInt16(0xFFC0 + offset))
        }
        #expect(fetchedAddresses[64] == 0x8000)
        #expect(dmc.currentAddress == 0x8001)
        #expect(dmc.bytesRemaining == 0)
        #expect(dmc.isActive == false)
        #expect(totalStepStalls == 64 * 4)
    }

    // MARK: - Delta Modulation Output Unit & Clamping

    @Test("Output unit shifts LSB first and steps output level by +2/-2")
    func testLSBFirstDeltaStepping() {
        var dmc = DMC()
        dmc.writeControl(0x0F) // rate = 54
        dmc.writeDirectLoad(64)
        dmc.writeSampleAddress(0x00)
        dmc.writeSampleLength(0x00) // 1 byte

        // 0b1011_0100 -> LSB-first bits: 0, 0, 1, 0, 1, 1, 0, 1
        // From 64: 62, 60, 62, 60, 62, 64, 62, 64
        let reader: (UInt16) -> UInt8 = { _ in 0b1011_0100 }
        dmc.setEnabled(true, readMemory: reader)

        // Clock 8 initial silent output ticks so the shift register loads sampleBuffer.
        // Tick 1 at cycle 428, ticks 2..8 each 54 cycles later.
        step(&dmc, cycles: 428 + 7 * 54, readMemory: reader)
        #expect(dmc.outputLevel == 64)

        let expectedLevels: [UInt8] = [62, 60, 62, 60, 62, 64, 62, 64]
        var observedLevels: [UInt8] = []
        for _ in 0..<8 {
            step(&dmc, cycles: 54, readMemory: reader)
            observedLevels.append(dmc.outputLevel)
        }
        #expect(observedLevels == expectedLevels)

        // After all 8 bits play and sampleBuffer is empty, channel enters silence
        // and outputLevel remains unchanged on further clocks.
        step(&dmc, cycles: 54 * 16, readMemory: reader)
        #expect(dmc.outputLevel == 64)
    }

    @Test("Output level clamps at 0 and 127 without wrapping or odd/even drift")
    func testOutputLevelClamping() {
        // Upper clamping from odd value (125 -> 127 -> stays 127)
        do {
            var dmc = DMC()
            dmc.writeControl(0x0F)
            dmc.writeDirectLoad(125)
            dmc.writeSampleLength(0x00)
            let reader: (UInt16) -> UInt8 = { _ in 0xFF }
            dmc.setEnabled(true, readMemory: reader)

            step(&dmc, cycles: 428 + 7 * 54, readMemory: reader)
            step(&dmc, cycles: 54, readMemory: reader)
            #expect(dmc.outputLevel == 127)
            step(&dmc, cycles: 54 * 7, readMemory: reader)
            #expect(dmc.outputLevel == 127)
        }

        // Upper clamping from even value (124 -> 126 -> stays 126, does NOT become 127)
        do {
            var dmc = DMC()
            dmc.writeControl(0x0F)
            dmc.writeDirectLoad(124)
            dmc.writeSampleLength(0x00)
            let reader: (UInt16) -> UInt8 = { _ in 0xFF }
            dmc.setEnabled(true, readMemory: reader)

            step(&dmc, cycles: 428 + 7 * 54, readMemory: reader)
            step(&dmc, cycles: 54, readMemory: reader)
            #expect(dmc.outputLevel == 126)
            step(&dmc, cycles: 54 * 7, readMemory: reader)
            #expect(dmc.outputLevel == 126)
        }

        // Lower clamping from even value (2 -> 0 -> stays 0)
        do {
            var dmc = DMC()
            dmc.writeControl(0x0F)
            dmc.writeDirectLoad(2)
            dmc.writeSampleLength(0x00)
            let reader: (UInt16) -> UInt8 = { _ in 0x00 }
            dmc.setEnabled(true, readMemory: reader)

            step(&dmc, cycles: 428 + 7 * 54, readMemory: reader)
            step(&dmc, cycles: 54, readMemory: reader)
            #expect(dmc.outputLevel == 0)
            step(&dmc, cycles: 54 * 7, readMemory: reader)
            #expect(dmc.outputLevel == 0)
        }

        // Lower clamping from odd value (3 -> 1 -> stays 1, does NOT become 0)
        do {
            var dmc = DMC()
            dmc.writeControl(0x0F)
            dmc.writeDirectLoad(3)
            dmc.writeSampleLength(0x00)
            let reader: (UInt16) -> UInt8 = { _ in 0x00 }
            dmc.setEnabled(true, readMemory: reader)

            step(&dmc, cycles: 428 + 7 * 54, readMemory: reader)
            step(&dmc, cycles: 54, readMemory: reader)
            #expect(dmc.outputLevel == 1)
            step(&dmc, cycles: 54 * 7, readMemory: reader)
            #expect(dmc.outputLevel == 1)
        }
    }

    // MARK: - Loop Mode vs One-Shot & IRQ Behavior

    @Test("One-shot sample stops when exhausted and asserts IRQ only when irqEnabled")
    func testOneShotAndIRQAssertion() {
        // One-shot with IRQ enabled on a 17-byte sample
        var dmc = DMC()
        dmc.writeControl(0x8F) // irqEnabled = true, loop = false, rate = 54
        dmc.writeSampleAddress(0x00) // 0xC000
        dmc.writeSampleLength(0x01)  // 17 bytes

        var readCount = 0
        let reader: (UInt16) -> UInt8 = { _ in
            readCount += 1
            return 0xAA
        }

        let enableStall = dmc.setEnabled(true, readMemory: reader)
        #expect(enableStall == 4)
        #expect(readCount == 1)
        #expect(dmc.bytesRemaining == 16)
        #expect(dmc.isActive == true)
        #expect(dmc.irqFlag == false)

        // Fetch 15 more bytes (total 16): IRQ must still be false while bytesRemaining > 0.
        step(&dmc, cycles: 428 + 54 * (8 * 15 - 1), readMemory: reader)
        #expect(readCount == 16)
        #expect(dmc.bytesRemaining == 1)
        #expect(dmc.isActive == true)
        #expect(dmc.irqFlag == false)

        // Next 8 output ticks fetch the 17th (final) byte, triggering IRQ.
        let finalFetchStall = step(&dmc, cycles: 54 * 8, readMemory: reader)
        #expect(finalFetchStall == 4)
        #expect(readCount == 17)
        #expect(dmc.bytesRemaining == 0)
        #expect(dmc.isActive == false)
        #expect(dmc.irqFlag == true)

        // One-shot with IRQ disabled must NOT set irqFlag.
        var quietDMC = DMC()
        quietDMC.writeControl(0x0F) // irqEnabled = false, loop = false
        quietDMC.writeSampleLength(0x00) // 1 byte
        quietDMC.setEnabled(true, readMemory: { _ in 0x00 })
        #expect(quietDMC.bytesRemaining == 0)
        #expect(quietDMC.isActive == false)
        #expect(quietDMC.irqFlag == false)
    }

    @Test("Loop mode restarts seamlessly and suppresses IRQ even when irqEnabled is set")
    func testLoopModeSeamlessRestartAndNoIRQ() {
        var dmc = DMC()
        // Both irqEnabled (bit 7) and loop (bit 6) set; loop takes precedence per hardware spec.
        dmc.writeControl(0xCF) // irqEnabled = true, loop = true, rate = 54
        dmc.writeSampleAddress(0x01) // 0xC040
        dmc.writeSampleLength(0x01)  // 17 bytes (0xC040...0xC050)

        var fetchedAddresses: [UInt16] = []
        let reader: (UInt16) -> UInt8 = { address in
            fetchedAddresses.append(address)
            return 0xFF
        }

        let initialStall = dmc.setEnabled(true, readMemory: reader)
        #expect(initialStall == 4)
        #expect(dmc.isActive == true)
        #expect(dmc.irqFlag == false)

        // Step across 3 full loops (51 total fetches).
        var totalStalls = Int(initialStall)
        let maxCycles = 428 + 54 * 8 * 60
        for _ in 0..<maxCycles {
            totalStalls += Int(dmc.step(readMemory: reader))
            #expect(dmc.irqFlag == false)
            #expect(dmc.isActive == true)
            if fetchedAddresses.count == 51 {
                break
            }
        }

        #expect(fetchedAddresses.count == 51)
        #expect(totalStalls == 51 * 4)
        for index in 0..<51 {
            let expectedAddr = UInt16(0xC040 + (index % 17))
            #expect(fetchedAddresses[index] == expectedAddr)
        }
    }

    // MARK: - IRQ Clearing & $4015 Enable / Disable Semantics

    @Test("Clearing $4010 bit 7, clearIRQ(), and $4015 writes clear irqFlag")
    func testIRQClearingPaths() {
        // Path 1: clearing $4010 bit 7 clears irqFlag
        do {
            var dmc = DMC()
            dmc.writeControl(0x8F) // irqEnabled = true
            dmc.writeSampleLength(0x00) // 1 byte -> immediate fetch drops bytesRemaining to 0
            dmc.setEnabled(true, readMemory: { _ in 0x00 })
            #expect(dmc.irqFlag == true)

            dmc.writeControl(0x0F) // bit 7 cleared
            #expect(dmc.irqEnabled == false)
            #expect(dmc.irqFlag == false)
        }

        // Path 2: clearIRQ() clears irqFlag while keeping irqEnabled intact
        do {
            var dmc = DMC()
            dmc.writeControl(0x8F)
            dmc.writeSampleLength(0x00)
            dmc.setEnabled(true, readMemory: { _ in 0x00 })
            #expect(dmc.irqFlag == true)

            dmc.clearIRQ()
            #expect(dmc.irqFlag == false)
            #expect(dmc.irqEnabled == true)
        }

        // Path 3: writing $4015 (disabled) clears irqFlag
        do {
            var dmc = DMC()
            dmc.writeControl(0x8F)
            dmc.writeSampleLength(0x00)
            dmc.setEnabled(true, readMemory: { _ in 0x00 })
            #expect(dmc.irqFlag == true)

            let disableStall = dmc.setEnabled(false, readMemory: { _ in 0x00 })
            #expect(disableStall == 0)
            #expect(dmc.irqFlag == false)
        }

        // Path 4: writing $4015 (enabled) also clears irqFlag
        do {
            var dmc = DMC()
            dmc.writeControl(0x8F)
            dmc.writeSampleLength(0x00)
            dmc.setEnabled(true, readMemory: { _ in 0x00 })
            #expect(dmc.irqFlag == true)

            // Re-enabling clears irqFlag; sampleBuffer is still occupied so no immediate fetch occurs.
            let enableStall = dmc.setEnabled(true, readMemory: { _ in 0x00 })
            #expect(enableStall == 0)
            #expect(dmc.irqFlag == false)
            #expect(dmc.bytesRemaining == 1)
        }
    }

    @Test("$4015 enable restarts only when bytesRemaining == 0 and preserves an occupied sample buffer")
    func testEnableDisableSemantics() {
        var dmc = DMC()
        dmc.writeControl(0x8F) // irqEnabled = true, rate = 54
        dmc.writeSampleAddress(0x02) // 0xC080
        dmc.writeSampleLength(0x01)  // 17 bytes

        var fetchCount = 0
        let reader: (UInt16) -> UInt8 = { _ in
            fetchCount += 1
            return 0xFF
        }

        // First enable fetches 1 byte -> bytesRemaining = 16
        let stall1 = dmc.setEnabled(true, readMemory: reader)
        #expect(stall1 == 4)
        #expect(fetchCount == 1)
        #expect(dmc.bytesRemaining == 16)
        #expect(dmc.currentAddress == 0xC081)

        // Re-enabling while bytesRemaining > 0 must NOT restart or fetch
        let stall2 = dmc.setEnabled(true, readMemory: reader)
        #expect(stall2 == 0)
        #expect(fetchCount == 1)
        #expect(dmc.bytesRemaining == 16)
        #expect(dmc.currentAddress == 0xC081)

        // Disabling clears bytesRemaining immediately without DMA stall
        let stall3 = dmc.setEnabled(false, readMemory: reader)
        #expect(stall3 == 0)
        #expect(dmc.bytesRemaining == 0)
        #expect(dmc.isActive == false)

        // Now bytesRemaining == 0, but sampleBuffer STILL holds the previously fetched byte!
        // Re-enabling must restart bytesRemaining/currentAddress, clear irqFlag, and NOT
        // overwrite sampleBuffer (0 DMA stall cycles until sampleBuffer is consumed).
        let stall4 = dmc.setEnabled(true, readMemory: reader)
        #expect(stall4 == 0)
        #expect(fetchCount == 1)
        #expect(dmc.bytesRemaining == 17)
        #expect(dmc.currentAddress == 0xC080)
        #expect(dmc.isActive == true)

        // Once 8 output ticks consume the buffered byte, the memory reader immediately
        // fetches from 0xC080 and returns 4 DMA stall cycles.
        let stall5 = step(&dmc, cycles: 428 + 7 * 54, readMemory: reader)
        #expect(stall5 == 4)
        #expect(fetchCount == 2)
        #expect(dmc.bytesRemaining == 16)
        #expect(dmc.currentAddress == 0xC081)
    }

    @Test("DMA fetch with nil readMemory defaults to 0x00 and still reports 4 stall cycles")
    func testNilReadMemoryFallback() {
        var dmc = DMC()
        dmc.writeControl(0x0F)
        dmc.writeDirectLoad(10)
        dmc.writeSampleAddress(0x00)
        dmc.writeSampleLength(0x00)

        let stall = dmc.setEnabled(true, readMemory: nil)
        #expect(stall == 4)
        #expect(dmc.currentAddress == 0xC001)
        #expect(dmc.bytesRemaining == 0)

        // Shift out 0x00 (all 0 bits) -> steps down from 10 to 0 across 8 bits
        step(&dmc, cycles: 428 + 15 * 54, readMemory: nil)
        #expect(dmc.outputLevel == 0)
    }

    // MARK: - Power-On vs. Soft Reset

    @Test("softReset preserves outputLevel while clearing active sample, IRQ, and shift unit")
    func testSoftResetPreservesOutputLevel() {
        var dmc = DMC()
        dmc.writeControl(0x8F) // irqEnabled = true, rate = 54
        dmc.writeDirectLoad(73)
        dmc.writeSampleAddress(0x01)
        dmc.writeSampleLength(0x00) // 1 byte -> sets irqFlag = true on fetch

        dmc.setEnabled(true, readMemory: { _ in 0xFF })
        #expect(dmc.outputLevel == 73)
        #expect(dmc.irqFlag == true)

        dmc.softReset()

        #expect(dmc.outputLevel == 73)
        #expect(dmc.bytesRemaining == 0)
        #expect(dmc.isActive == false)
        #expect(dmc.irqFlag == false)

        // Stepping after softReset must keep outputLevel completely untouched
        let stall = step(&dmc, cycles: 428 + 54 * 32, readMemory: { _ in 0xFF })
        #expect(stall == 0)
        #expect(dmc.outputLevel == 73)
    }

    @Test("powerOn resets all DMC state including outputLevel and ratePeriod")
    func testPowerOnResetsAllState() {
        var dmc = DMC()
        dmc.writeControl(0xCF)
        dmc.writeDirectLoad(99)
        dmc.writeSampleAddress(0x55)
        dmc.writeSampleLength(0x10)
        dmc.setEnabled(true, readMemory: { _ in 0xAA })

        dmc.powerOn()

        #expect(dmc.outputLevel == 0)
        #expect(dmc.rateIndex == 0)
        #expect(dmc.ratePeriod == 428)
        #expect(dmc.irqEnabled == false)
        #expect(dmc.loop == false)
        #expect(dmc.irqFlag == false)
        #expect(dmc.sampleAddress == 0xC000)
        #expect(dmc.sampleLength == 1)
        #expect(dmc.currentAddress == 0xC000)
        #expect(dmc.bytesRemaining == 0)
        #expect(dmc.isActive == false)
    }
}
