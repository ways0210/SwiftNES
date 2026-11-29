@testable import SwiftNES
import Testing

@Suite("APU Register & Lifecycle Tests")
struct APURegisterTests {

    // MARK: - Register Routing

    @Test("Pulse 1 ($4000-$4003) and Pulse 2 ($4004-$4007) registers route independently")
    func testPulseRegisterRouting() {
        let apu = NES.APU()
        apu.write(0x03, to: 0x4015) // Enable Pulse 1 and Pulse 2

        // Pulse 1: duty=2 (50%), halt=true, constantVolume=true, volume=11
        apu.write(0xBB, to: 0x4000)
        // Pulse 1 sweep: enabled=true, period=3, negate=true, shift=2
        apu.write(0xBA, to: 0x4001)
        // Pulse 1 timer period = 0x35A
        apu.write(0x5A, to: 0x4002)
        // Length index = 4 (table[4] == 40), timer high = 3
        apu.write(0x23, to: 0x4003)

        #expect(apu.pulse1.dutyMode == 2)
        #expect(apu.pulse1.lengthCounter.halt == true)
        #expect(apu.pulse1.envelope.loop == true)
        #expect(apu.pulse1.envelope.constantVolume == true)
        #expect(apu.pulse1.envelope.volumeParameter == 11)
        #expect(apu.pulse1.sweep.enabled == true)
        #expect(apu.pulse1.sweep.period == 3)
        #expect(apu.pulse1.sweep.negate == true)
        #expect(apu.pulse1.sweep.shift == 2)
        #expect(apu.pulse1.timerPeriod == 0x35A)
        #expect(apu.pulse1.lengthCounter.counter == NES.APU.LengthCounter.table[4])
        #expect(apu.pulse1.dutyStep == 0)
        #expect(apu.pulse1.envelope.startFlag == true)

        // Pulse 2 must remain untouched before writing $4004-$4007
        #expect(apu.pulse2.timerPeriod == 0)
        #expect(apu.pulse2.lengthCounter.counter == 0)

        // Pulse 2: duty=3 (75%), halt=false, constantVolume=false, volume=6
        apu.write(0xC6, to: 0x4004)
        // Pulse 2 sweep: enabled=false, period=5, negate=false, shift=1
        apu.write(0x51, to: 0x4005)
        // Pulse 2 timer period = 0x1BC
        apu.write(0xBC, to: 0x4006)
        // Length index = 2 (table[2] == 20), timer high = 1
        apu.write(0x11, to: 0x4007)

        #expect(apu.pulse2.dutyMode == 3)
        #expect(apu.pulse2.lengthCounter.halt == false)
        #expect(apu.pulse2.envelope.constantVolume == false)
        #expect(apu.pulse2.envelope.volumeParameter == 6)
        #expect(apu.pulse2.sweep.enabled == false)
        #expect(apu.pulse2.sweep.period == 5)
        #expect(apu.pulse2.sweep.negate == false)
        #expect(apu.pulse2.sweep.shift == 1)
        #expect(apu.pulse2.timerPeriod == 0x1BC)
        #expect(apu.pulse2.lengthCounter.counter == NES.APU.LengthCounter.table[2])
        #expect(apu.pulse2.dutyStep == 0)
        #expect(apu.pulse2.envelope.startFlag == true)
    }

    @Test("Triangle ($4008, $400A, $400B) and Noise ($400C, $400E, $400F) registers route accurately")
    func testTriangleAndNoiseRegisterRouting() {
        let apu = NES.APU()
        apu.write(0x0C, to: 0x4015) // Enable Triangle (bit 2) and Noise (bit 3)

        // Triangle
        apu.write(0xAA, to: 0x4008) // linearControl = true, reload = 0x2A
        apu.write(0xFF, to: 0x4009) // Unused address — must be a no-op
        apu.write(0x7F, to: 0x400A) // timer low
        apu.write(0x1A, to: 0x400B) // length index = 3 (table[3] == 2), timer high = 2

        #expect(apu.triangle.linearControlFlag == true)
        #expect(apu.triangle.lengthCounter.halt == true)
        #expect(apu.triangle.linearReloadValue == 0x2A)
        #expect(apu.triangle.timerPeriod == 0x27F)
        #expect(apu.triangle.lengthCounter.counter == NES.APU.LengthCounter.table[3])
        #expect(apu.triangle.linearReloadFlag == true)

        // Noise
        apu.write(0x3D, to: 0x400C) // halt=true, constantVolume=true, vol=13
        apu.write(0xFF, to: 0x400D) // Unused address — must be a no-op
        apu.write(0x87, to: 0x400E) // mode=true (93-step), period index=7
        apu.write(0x30, to: 0x400F) // length index = 6 (table[6] == 80)

        #expect(apu.noise.lengthCounter.halt == true)
        #expect(apu.noise.envelope.constantVolume == true)
        #expect(apu.noise.envelope.volumeParameter == 13)
        #expect(apu.noise.mode == true)
        #expect(apu.noise.periodIndex == 7)
        #expect(apu.noise.timerPeriod == NES.APU.NoiseChannel.periodTable[7])
        #expect(apu.noise.lengthCounter.counter == NES.APU.LengthCounter.table[6])
        #expect(apu.noise.envelope.startFlag == true)
    }

    @Test("DMC ($4010-$4013) and $4015 DMA callback routing")
    func testDMCRegisterRoutingAndDMACallback() {
        var dmaStallCycles: [UInt16] = []
        var fetchedAddresses: [UInt16] = []

        let apu = NES.APU(
            readMemory: { address in
                fetchedAddresses.append(address)
                return 0xAA
            },
            onDMCDMACycles: { cycles in
                dmaStallCycles.append(cycles)
            }
        )

        apu.write(0xCF, to: 0x4010) // IRQ enabled, loop enabled, rate index 15 (54 cycles)
        apu.write(0xFE, to: 0x4011) // Masked to 7-bit -> 0x7E (126)
        apu.write(0x10, to: 0x4012) // 0xC000 + 0x10 * 64 = 0xC400
        apu.write(0x02, to: 0x4013) // 2 * 16 + 1 = 33 bytes

        #expect(apu.dmc.irqEnabled == true)
        #expect(apu.dmc.loop == true)
        #expect(apu.dmc.rateIndex == 15)
        #expect(apu.dmc.ratePeriod == 54)
        #expect(apu.dmc.outputLevel == 0x7E)
        #expect(apu.dmc.sampleAddress == 0xC400)
        #expect(apu.dmc.sampleLength == 33)

        // Enabling DMC via $4015 bit 4 starts playback and immediately fetches first byte (4 DMA stall cycles)
        apu.write(0x10, to: 0x4015)

        #expect(fetchedAddresses == [0xC400])
        #expect(dmaStallCycles == [4])
        #expect(apu.dmc.bytesRemaining == 32)
        #expect(apu.dmc.isActive == true)
    }

    @Test("Frame Counter ($4017) 5-step write immediately clocks quarter and half frame")
    func testFrameCounter5StepImmediateClock() {
        let apu = NES.APU()
        apu.write(0x05, to: 0x4015) // Enable Pulse 1 and Triangle
        apu.write(0x00, to: 0x4000) // Halt = false
        apu.write(0x18, to: 0x4003) // Length index 3 -> counter = 2
        apu.write(0x20, to: 0x4008) // Linear reload = 32, control = false
        apu.write(0x18, to: 0x400B) // Length index 3 -> counter = 2, linearReloadFlag = true

        #expect(apu.pulse1.lengthCounter.counter == 2)
        #expect(apu.triangle.linearCounter == 0)

        // Writing $4017 with bit 7 set selects 5-step mode and immediately clocks quarter & half frame
        apu.write(0x80, to: 0x4017)

        #expect(apu.frameCounter.mode == 1)
        #expect(apu.pulse1.lengthCounter.counter == 1) // Half-frame decremented length counter
        #expect(apu.triangle.linearCounter == 32)      // Quarter-frame reloaded linear counter
        #expect(apu.triangle.lengthCounter.counter == 1)
    }

    // MARK: - $4015 Status & IRQ Semantics

    @Test("$4015 status reflects active channels (bits 0-4) and open bus bit 5")
    func testStatusBitsAndOpenBus() {
        let apu = NES.APU(readMemory: { _ in 0x55 })

        // Enable all 5 channels
        apu.write(0x1F, to: 0x4015)
        apu.write(0x08, to: 0x4003) // Pulse 1 active
        apu.write(0x08, to: 0x4007) // Pulse 2 active
        apu.write(0x08, to: 0x400B) // Triangle active
        apu.write(0x08, to: 0x400F) // Noise active
        apu.write(0x01, to: 0x4013) // 17 bytes
        apu.write(0x1F, to: 0x4015) // Ensure DMC active (already started with 1 byte -> refetch)
        // Restart DMC with 17 bytes by toggling off then on
        apu.write(0x0F, to: 0x4015)
        apu.write(0x1F, to: 0x4015)

        // Open bus 0x40 has bit 5 clear
        #expect(apu.readStatus(openBus: 0x40) == 0x1F)
        // Open bus 0x20 or 0xFF has bit 5 set
        #expect(apu.readStatus(openBus: 0x20) == 0x3F)
        #expect(apu.readStatus(openBus: 0xFF) == 0x3F)

        // Disable Pulse 2 (bit 1) and Noise (bit 3)
        apu.write(0x15, to: 0x4015)
        #expect(apu.readStatus(openBus: 0x40) == 0x15)
    }

    @Test("$4015 read clears Frame IRQ without clearing DMC IRQ; $4015 write clears DMC IRQ without clearing Frame IRQ")
    func testStatusIRQClearingSemantics() {
        let apu = NES.APU(readMemory: { _ in 0xAA })

        // Configure 4-step mode with Frame IRQ uninhibited
        apu.write(0x00, to: 0x4017)

        // Configure DMC: IRQ enabled, no loop, 1-byte sample
        apu.write(0x8F, to: 0x4010)
        apu.write(0x00, to: 0x4012)
        apu.write(0x00, to: 0x4013) // length = 1 byte

        // Enable DMC: immediately fetches the 1 byte, bytesRemaining hits 0 -> sets DMC IRQ immediately!
        apu.write(0x10, to: 0x4015)
        #expect(apu.dmc.irqFlag == true)
        #expect(apu.frameCounter.irqFlag == false)
        #expect(apu.irqAsserted == true)

        // Advance until Frame Counter asserts Frame IRQ (~29,832 cycles accounting for 3-cycle reset delay)
        for _ in 0..<29_835 {
            apu.step()
            if apu.frameCounter.irqFlag {
                break
            }
        }
        #expect(apu.frameCounter.irqFlag == true)
        #expect(apu.dmc.irqFlag == true)
        #expect(apu.irqAsserted == true)

        // Reading $4015 returns both bit 6 (Frame IRQ) and bit 7 (DMC IRQ),
        // clears ONLY Frame IRQ, and keeps irqAsserted true because DMC IRQ remains set.
        let statusBoth = apu.readStatus(openBus: 0x40)
        #expect((statusBoth & 0xC0) == 0xC0)
        #expect(apu.frameCounter.irqFlag == false)
        #expect(apu.dmc.irqFlag == true)
        #expect(apu.irqAsserted == true)

        // Trigger Frame IRQ again before testing $4015 write clearing only DMC IRQ
        for _ in 0..<29_835 {
            apu.step()
            if apu.frameCounter.irqFlag {
                break
            }
        }
        #expect(apu.frameCounter.irqFlag == true)
        #expect(apu.dmc.irqFlag == true)

        // Writing $4015 clears DMC IRQ without clearing Frame IRQ
        apu.write(0x00, to: 0x4015)
        #expect(apu.dmc.irqFlag == false)
        #expect(apu.frameCounter.irqFlag == true)
        #expect(apu.irqAsserted == true)

        // Reading $4015 now sees only Frame IRQ (bit 6), clears it, and drops irqAsserted
        let statusFrameOnly = apu.readStatus(openBus: 0x40)
        #expect((statusFrameOnly & 0xC0) == 0x40)
        #expect(apu.frameCounter.irqFlag == false)
        #expect(apu.irqAsserted == false)
    }

    @Test("Clearing $4010 bit 7 clears DMC IRQ and updates irqAsserted")
    func testDMCControlClearsIRQ() {
        let apu = NES.APU(readMemory: { _ in 0x00 })
        apu.write(0x40, to: 0x4017) // Inhibit frame IRQ
        apu.write(0x8F, to: 0x4010) // DMC IRQ enabled
        apu.write(0x00, to: 0x4013) // 1 byte
        apu.write(0x10, to: 0x4015) // Immediately finishes 1-byte fetch -> DMC IRQ asserted

        #expect(apu.dmc.irqFlag == true)
        #expect(apu.irqAsserted == true)

        apu.write(0x0F, to: 0x4010) // Clear IRQ enable bit
        #expect(apu.dmc.irqFlag == false)
        #expect(apu.irqAsserted == false)
    }

    // MARK: - Channel Mask Muting

    @Test("enabledChannels bitmask mutes masked-out channels cleanly")
    func testChannelMaskMuting() {
        let apu = NES.APU()
        apu.write(0x40, to: 0x4017) // Inhibit frame IRQ
        apu.write(0x01, to: 0x4015) // Enable Pulse 1
        apu.write(0xBF, to: 0x4000) // 50% duty, halt, constant vol 15
        apu.write(0x00, to: 0x4001)
        apu.write(0xFD, to: 0x4002) // ~440 Hz
        apu.write(0x08, to: 0x4003)

        // Mute Pulse 1 (and Triangle, whose idle DAC holds level 15 per 2A03 hardware)
        apu.enabledChannels = [.pulse2, .noise, .dmc]
        for _ in 0..<10_000 {
            apu.step()
        }
        let mutedSamples = apu.takeAudioSamples()
        #expect(!mutedSamples.isEmpty)
        #expect(mutedSamples.allSatisfy { $0 == 0.0 })

        // Muting all channels produces exact silence as well
        apu.enabledChannels = []
        for _ in 0..<5_000 {
            apu.step()
        }
        let allMutedSamples = apu.takeAudioSamples()
        #expect(!allMutedSamples.isEmpty)
        #expect(allMutedSamples.allSatisfy { $0 == 0.0 })

        // Unmute Pulse 1 and verify audible waveform is produced
        apu.enabledChannels = .all
        for _ in 0..<10_000 {
            apu.step()
        }
        let activeSamples = apu.takeAudioSamples()
        #expect(!activeSamples.isEmpty)
        let peak = activeSamples.reduce(Float(0)) { max($0, abs($1)) }
        #expect(peak > 0.01)
    }

    // MARK: - Power-On vs Soft Reset

    @Test("Soft reset silences channels while preserving $4017 mode/inhibit and DMC outputLevel; powerOn resets all state")
    func testPowerOnVsSoftReset() {
        let apu = NES.APU(readMemory: { _ in 0xFF })

        // Enable all channels and configure distinct state
        apu.write(0xC0, to: 0x4017) // 5-step mode (1) + IRQ inhibit (true)
        apu.write(0x1F, to: 0x4015)
        apu.write(0xBF, to: 0x4000)
        apu.write(0xFD, to: 0x4002)
        apu.write(0x08, to: 0x4003)
        apu.write(0xBF, to: 0x4004)
        apu.write(0xFD, to: 0x4006)
        apu.write(0x08, to: 0x4007)
        apu.write(0xFF, to: 0x4008)
        apu.write(0x40, to: 0x400A)
        apu.write(0x08, to: 0x400B)
        apu.write(0x3F, to: 0x400C)
        apu.write(0x04, to: 0x400E)
        apu.write(0x08, to: 0x400F)
        apu.write(0x40, to: 0x4011) // DMC outputLevel = 64
        apu.write(0x04, to: 0x4013) // 65 bytes
        apu.write(0x0F, to: 0x4015)
        apu.write(0x1F, to: 0x4015)

        // Step enough cycles to buffer audio samples and advance cpuCycleCount
        for _ in 0..<500 {
            apu.step()
        }
        #expect(apu.bufferedSampleCount > 0)
        #expect(apu.cpuCycleCount == 500)
        let dmcLevelBeforeReset = apu.dmc.outputLevel
        #expect(dmcLevelBeforeReset > 0)

        // Soft reset
        apu.reset()

        #expect(apu.pulse1.isActive == false)
        #expect(apu.pulse2.isActive == false)
        #expect(apu.triangle.isActive == false)
        #expect(apu.noise.isActive == false)
        #expect(apu.dmc.isActive == false)
        #expect(apu.dmc.bytesRemaining == 0)
        #expect(apu.irqAsserted == false)
        #expect(apu.bufferedSampleCount == 0)
        // Soft reset preserves $4017 mode/inhibit and DMC outputLevel
        #expect(apu.frameCounter.mode == 1)
        #expect(apu.frameCounter.irqInhibit == true)
        #expect(apu.dmc.outputLevel == dmcLevelBeforeReset)
        #expect(apu.cpuCycleCount == 500)

        // Cold power-on resets everything to hardware power-on defaults
        apu.powerOn()

        #expect(apu.frameCounter.mode == 0)
        #expect(apu.frameCounter.irqInhibit == false)
        #expect(apu.frameCounter.irqFlag == false)
        #expect(apu.dmc.outputLevel == 0)
        #expect(apu.noise.shiftRegister == 1)
        #expect(apu.cpuCycleCount == 0)
        #expect(apu.irqAsserted == false)
        #expect(apu.bufferedSampleCount == 0)
    }
}
