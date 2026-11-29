@testable import SwiftNES
import Testing

@Suite("APU Integration Tests")
struct APUIntegrationTests {

    // MARK: - Helpers

    /// Builds a valid 1×16KB PRG-ROM + 1×8KB CHR-ROM Mapper 0 (NROM-128) cartridge.
    ///
    /// Code placed at `$8000` is mirrored to `$C000`. Optional `dmcSampleData` is placed
    /// at `$9000` (mirrored to `$D000`, corresponding to `$4012 = $40`).
    private static func makeCartridge(
        mainCode: [UInt8],
        irqHandler: [UInt8] = [0x40], // RTI
        dmcSampleData: [UInt8] = []
    ) throws -> NES.Cartridge {
        var bytes = [UInt8](repeating: 0, count: 16 + 16_384 + 8_192)
        // iNES header: "NES\x1A", 1×16KB PRG-ROM, 1×8KB CHR-ROM
        bytes[0] = 0x4E
        bytes[1] = 0x45
        bytes[2] = 0x53
        bytes[3] = 0x1A
        bytes[4] = 1
        bytes[5] = 1

        let prgBase = 16

        // Main program at $8000 (PRG offset 0x0000)
        for (index, byte) in mainCode.enumerated() {
            bytes[prgBase + index] = byte
        }

        // IRQ handler at $8100 (PRG offset 0x0100)
        for (index, byte) in irqHandler.enumerated() {
            bytes[prgBase + 0x0100 + index] = byte
        }

        // Optional DMC sample data at $9000 / mirrored $D000 (PRG offset 0x1000)
        for (index, byte) in dmcSampleData.enumerated() {
            bytes[prgBase + 0x1000 + index] = byte
        }

        // Reset vector ($FFFC/$FFFD -> PRG offset 0x3FFC) -> $8000
        bytes[prgBase + 0x3FFC] = 0x00
        bytes[prgBase + 0x3FFD] = 0x80

        // IRQ vector ($FFFE/$FFFF -> PRG offset 0x3FFE) -> $8100
        bytes[prgBase + 0x3FFE] = 0x00
        bytes[prgBase + 0x3FFF] = 0x81

        return try NES.Cartridge(bytes: bytes)
    }

    private static func appendStore(_ value: UInt8, to address: UInt16, into code: inout [UInt8]) {
        code.append(0xA9) // LDA #imm
        code.append(value)
        code.append(0x8D) // STA abs
        code.append(UInt8(address & 0x00FF))
        code.append(UInt8((address >> 8) & 0x00FF))
    }

    private static func appendInfiniteLoop(baseAddress: UInt16 = 0x8000, into code: inout [UInt8]) {
        let loopAddress = baseAddress &+ UInt16(code.count)
        code.append(0x4C) // JMP abs
        code.append(UInt8(loopAddress & 0x00FF))
        code.append(UInt8((loopAddress >> 8) & 0x00FF))
    }

    private static func rms(of samples: [Float]) -> Float {
        guard !samples.isEmpty else { return 0 }
        let sumSquares = samples.reduce(Float(0)) { $0 + $1 * $1 }
        return (sumSquares / Float(samples.count)).squareRoot()
    }

    // MARK: - End-to-End Synthesis

    @Test("6502 ROM driving Pulse 1, Triangle, and Noise produces ~735 samples/frame @ 44.1 kHz and ~800 @ 48 kHz")
    func testEndToEndAudioSynthesisAndSampleRates() throws {
        var code: [UInt8] = []
        // Inhibit Frame IRQ
        Self.appendStore(0x40, to: 0x4017, into: &code)
        // Enable Pulse 1, Triangle, and Noise
        Self.appendStore(0x0D, to: 0x4015, into: &code)
        // Pulse 1: 50% duty, halt, constant vol 15, ~440 Hz (period $0FD)
        Self.appendStore(0xBF, to: 0x4000, into: &code)
        Self.appendStore(0x00, to: 0x4001, into: &code)
        Self.appendStore(0xFD, to: 0x4002, into: &code)
        Self.appendStore(0x08, to: 0x4003, into: &code)
        // Triangle: linear control + max reload, ~440 Hz (period $07E)
        Self.appendStore(0xFF, to: 0x4008, into: &code)
        Self.appendStore(0x7E, to: 0x400A, into: &code)
        Self.appendStore(0x08, to: 0x400B, into: &code)
        // Noise: halt, constant vol 10, period index 4
        Self.appendStore(0x3A, to: 0x400C, into: &code)
        Self.appendStore(0x04, to: 0x400E, into: &code)
        Self.appendStore(0x08, to: 0x400F, into: &code)
        Self.appendInfiniteLoop(into: &code)

        let cartridge = try Self.makeCartridge(mainCode: code)
        let nes = NES(cartridge: cartridge)

        // Advance past the initial partial boot frame (PPU starts at scanline 0 -> first VBlank at 241)
        _ = try nes.stepFrame()
        _ = nes.apu.takeAudioSamples()

        // Full 262-scanline frame at default 44.1 kHz (~735 samples)
        _ = try nes.stepFrame()
        let samples44k = nes.apu.takeAudioSamples()

        #expect((730...740).contains(samples44k.count))
        #expect(samples44k.allSatisfy { $0.isFinite && $0 >= -1.0 && $0 <= 1.0 })
        #expect(Self.rms(of: samples44k) > 0.01)

        // Reconfigure to 48 kHz and run another full 262-scanline frame (~800 samples)
        nes.configureAudio(sampleRate: 48_000)
        #expect(nes.apu.sampleRate == 48_000)

        _ = try nes.stepFrame()
        let samples48k = nes.apu.takeAudioSamples()

        #expect((795...805).contains(samples48k.count))
        #expect(samples48k.allSatisfy { $0.isFinite && $0 >= -1.0 && $0 <= 1.0 })
        #expect(Self.rms(of: samples48k) > 0.01)
    }

    @Test("Each APU channel independently generates audible PCM audio when driven by 6502 code")
    func testIndividualChannelSynthesisViaCPU() throws {
        // 1. Pulse 1 solo
        do {
            var code: [UInt8] = []
            Self.appendStore(0x40, to: 0x4017, into: &code)
            Self.appendStore(0x01, to: 0x4015, into: &code)
            Self.appendStore(0xBF, to: 0x4000, into: &code)
            Self.appendStore(0xFD, to: 0x4002, into: &code)
            Self.appendStore(0x08, to: 0x4003, into: &code)
            Self.appendInfiniteLoop(into: &code)

            let nes = NES(cartridge: try Self.makeCartridge(mainCode: code))
            _ = try nes.stepFrame()
            let samples = nes.apu.takeAudioSamples()
            #expect(Self.rms(of: samples) > 0.01)
            #expect(samples.allSatisfy { $0.isFinite && $0 >= -1.0 && $0 <= 1.0 })
        }

        // 2. Triangle solo
        do {
            var code: [UInt8] = []
            Self.appendStore(0x00, to: 0x4017, into: &code) // Let quarter-frame reload linear counter
            Self.appendStore(0x04, to: 0x4015, into: &code)
            Self.appendStore(0xFF, to: 0x4008, into: &code)
            Self.appendStore(0x7E, to: 0x400A, into: &code)
            Self.appendStore(0x08, to: 0x400B, into: &code)
            Self.appendInfiniteLoop(into: &code)

            let nes = NES(cartridge: try Self.makeCartridge(mainCode: code))
            _ = try nes.stepFrame()
            let samples = nes.apu.takeAudioSamples()
            #expect(Self.rms(of: samples) > 0.01)
            #expect(samples.allSatisfy { $0.isFinite && $0 >= -1.0 && $0 <= 1.0 })
        }

        // 3. Noise solo
        do {
            var code: [UInt8] = []
            Self.appendStore(0x40, to: 0x4017, into: &code)
            Self.appendStore(0x08, to: 0x4015, into: &code)
            Self.appendStore(0x3F, to: 0x400C, into: &code)
            Self.appendStore(0x04, to: 0x400E, into: &code)
            Self.appendStore(0x08, to: 0x400F, into: &code)
            Self.appendInfiniteLoop(into: &code)

            let nes = NES(cartridge: try Self.makeCartridge(mainCode: code))
            _ = try nes.stepFrame()
            let samples = nes.apu.takeAudioSamples()
            #expect(Self.rms(of: samples) > 0.01)
            #expect(samples.allSatisfy { $0.isFinite && $0 >= -1.0 && $0 <= 1.0 })
        }
    }

    // MARK: - End-to-End APU IRQs

    @Test("6502 CPU services APU Frame Counter IRQ and acknowledges via $4015 read")
    func testEndToEndAPUFrameIRQ() throws {
        var code: [UInt8] = []
        // Clear RAM $00 (IRQ count) and $01 (observed $4015 status)
        Self.appendStore(0x00, to: 0x0000, into: &code)
        Self.appendStore(0x00, to: 0x0001, into: &code)
        // Enable 4-step mode with Frame IRQ uninhibited
        Self.appendStore(0x00, to: 0x4017, into: &code)
        code.append(0x58) // CLI
        Self.appendInfiniteLoop(into: &code)

        // IRQ handler at $8100: read $4015 (clears Frame IRQ), store status at $01, INC $00, RTI
        let irqHandler: [UInt8] = [
            0xAD, 0x15, 0x40, // LDA $4015
            0x85, 0x01,       // STA $01
            0xE6, 0x00,       // INC $00
            0x40              // RTI
        ]

        let cartridge = try Self.makeCartridge(mainCode: code, irqHandler: irqHandler)
        let nes = NES(cartridge: cartridge)

        // Run 2 frames (~59,561 CPU cycles) so at least one 29,829-cycle Frame IRQ fires
        _ = try nes.stepFrame()
        _ = try nes.stepFrame()

        let irqCount = nes.cpu.memoryManager.read(from: 0x0000)
        let capturedStatus = nes.cpu.memoryManager.read(from: 0x0001)

        #expect(irqCount >= 1 && irqCount <= 2)
        #expect((capturedStatus & 0x40) != 0)
        #expect(nes.apu.frameCounter.irqFlag == false)
        #expect(nes.apu.irqAsserted == false)
    }

    @Test("Inhibiting Frame IRQ via $4017 bit 6 prevents CPU IRQ firing")
    func testFrameIRQInhibitPreventsCPUIRQ() throws {
        var code: [UInt8] = []
        Self.appendStore(0x00, to: 0x0000, into: &code)
        Self.appendStore(0x40, to: 0x4017, into: &code) // IRQ inhibit = true
        code.append(0x58) // CLI
        Self.appendInfiniteLoop(into: &code)

        let irqHandler: [UInt8] = [
            0xE6, 0x00, // INC $00
            0x40        // RTI
        ]

        let nes = NES(cartridge: try Self.makeCartridge(mainCode: code, irqHandler: irqHandler))
        _ = try nes.stepFrame()
        _ = try nes.stepFrame()

        #expect(nes.cpu.memoryManager.read(from: 0x0000) == 0)
        #expect(nes.apu.irqAsserted == false)
    }

    @Test("6502 CPU plays DMC PRG-ROM sample via DMA, produces audio, and services DMC IRQ on completion")
    func testEndToEndDMCDMAAndIRQ() throws {
        // 17-byte alternating delta stream at $D000 (mirrored from $9000)
        let sampleData: [UInt8] = (0..<17).map { $0.isMultiple(of: 2) ? 0xFF : 0x00 }

        var code: [UInt8] = []
        Self.appendStore(0x00, to: 0x0000, into: &code) // IRQ count
        Self.appendStore(0x00, to: 0x0001, into: &code) // Captured $4015 status
        Self.appendStore(0x40, to: 0x4017, into: &code) // Inhibit Frame IRQ (isolate DMC IRQ)
        Self.appendStore(0x40, to: 0x4011, into: &code) // Direct DAC starting level = 64
        Self.appendStore(0x40, to: 0x4012, into: &code) // Sample address = $C000 + $40 * 64 = $D000
        Self.appendStore(0x01, to: 0x4013, into: &code) // Sample length = 1 * 16 + 1 = 17 bytes
        Self.appendStore(0x8F, to: 0x4010, into: &code) // IRQ enabled, no loop, fastest rate (54 cycles/bit)
        Self.appendStore(0x10, to: 0x4015, into: &code) // Enable DMC -> immediate DMA fetch
        code.append(0x58) // CLI
        Self.appendInfiniteLoop(into: &code)

        // IRQ handler at $8100: capture $4015, write $4015 = $00 to clear DMC IRQ, INC $00, RTI
        let irqHandler: [UInt8] = [
            0xAD, 0x15, 0x40, // LDA $4015
            0x85, 0x01,       // STA $01
            0xA9, 0x00,       // LDA #$00
            0x8D, 0x15, 0x40, // STA $4015 (acknowledge/clear DMC IRQ)
            0xE6, 0x00,       // INC $00
            0x40              // RTI
        ]

        let cartridge = try Self.makeCartridge(
            mainCode: code,
            irqHandler: irqHandler,
            dmcSampleData: sampleData
        )
        let nes = NES(cartridge: cartridge)

        // 17 bytes at 54 cycles/bit completes well within 1 frame (~7,700 cycles < 29,780)
        _ = try nes.stepFrame()
        let samples = nes.apu.takeAudioSamples()

        let irqCount = nes.cpu.memoryManager.read(from: 0x0000)
        let capturedStatus = nes.cpu.memoryManager.read(from: 0x0001)

        #expect(irqCount == 1)
        #expect((capturedStatus & 0x80) != 0)
        #expect(nes.apu.dmc.currentAddress == 0xD011) // All 17 bytes fetched from $D000-$D010
        #expect(nes.apu.dmc.bytesRemaining == 0)
        #expect(nes.apu.dmc.irqFlag == false)
        #expect(nes.apu.irqAsserted == false)
        #expect(samples.allSatisfy { $0.isFinite && $0 >= -1.0 && $0 <= 1.0 })
        #expect(Self.rms(of: samples) > 0.005)
    }

    // MARK: - Multi-Frame Consistency & Length Counter Expiration

    @Test("Multi-frame audio maintains accurate sample pacing, bounded range, and zero DC runaway")
    func testMultiFrameAudioConsistency() throws {
        var code: [UInt8] = []
        Self.appendStore(0x40, to: 0x4017, into: &code)
        Self.appendStore(0x03, to: 0x4015, into: &code) // Enable Pulse 1 & Pulse 2
        // Pulse 1: ~440 Hz
        Self.appendStore(0xBF, to: 0x4000, into: &code)
        Self.appendStore(0xFD, to: 0x4002, into: &code)
        Self.appendStore(0x08, to: 0x4003, into: &code)
        // Pulse 2: ~659 Hz (fifth above A4)
        Self.appendStore(0x7C, to: 0x4004, into: &code)
        Self.appendStore(0xA9, to: 0x4006, into: &code)
        Self.appendStore(0x08, to: 0x4007, into: &code)
        Self.appendInfiniteLoop(into: &code)

        let nes = NES(cartridge: try Self.makeCartridge(mainCode: code))

        // Advance past the initial partial boot frame (241 scanlines from reset to first VBlank)
        _ = try nes.stepFrame()
        _ = nes.apu.takeAudioSamples()

        var totalSamples = 0
        var lastFrameSamples: [Float] = []

        for frameIndex in 0..<10 {
            _ = try nes.stepFrame()
            let samples = nes.apu.takeAudioSamples()
            #expect((730...740).contains(samples.count), "Frame \(frameIndex) had unexpected sample count \(samples.count)")
            #expect(samples.allSatisfy { $0.isFinite && $0 >= -1.0 && $0 <= 1.0 })
            #expect(Self.rms(of: samples) > 0.01)
            totalSamples += samples.count
            lastFrameSamples = samples
        }

        // 10 full 262-scanline frames @ 60 FPS * 44,100 Hz == 7,350 samples
        #expect((7_340...7_360).contains(totalSamples))

        // After 10 frames (~167 ms), the 90 Hz / 440 Hz high-pass stages settle DC near zero
        let mean = lastFrameSamples.reduce(Float(0), +) / Float(lastFrameSamples.count)
        #expect(abs(mean) < 0.05)
    }

    @Test("Pulse 1 length counter expires after half-frame ticks and clears $4015 bit 0")
    func testLengthCounterExpirationAcrossFrame() throws {
        var code: [UInt8] = []
        Self.appendStore(0x40, to: 0x4017, into: &code) // 4-step mode, IRQ inhibited
        Self.appendStore(0x01, to: 0x4015, into: &code) // Enable Pulse 1
        Self.appendStore(0x9F, to: 0x4000, into: &code) // Duty 2, halt = FALSE, constant vol 15
        Self.appendStore(0xFD, to: 0x4002, into: &code)
        Self.appendStore(0x18, to: 0x4003, into: &code) // Length index 3 -> length = 2 half-frames
        Self.appendInfiniteLoop(into: &code)

        let nes = NES(cartridge: try Self.makeCartridge(mainCode: code))

        // Execute setup instructions (~20 instructions) and confirm Pulse 1 is active
        for _ in 0..<15 {
            nes.stepInstruction()
        }
        #expect((nes.apu.readStatus() & 0x01) == 0x01)

        // Two frames deliver 4 half-frame ticks, expiring the length-2 counter
        _ = try nes.stepFrame()
        _ = try nes.stepFrame()

        #expect((nes.apu.readStatus() & 0x01) == 0x00)
        #expect(nes.apu.pulse1.isActive == false)
    }
}
