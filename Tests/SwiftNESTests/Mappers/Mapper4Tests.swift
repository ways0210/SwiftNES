import Testing
@testable import SwiftNES

// MARK: - Helpers

private func makeTaggedPRG(bankCount: Int) -> [UInt8] {
    var rom = [UInt8](repeating: 0, count: bankCount * 0x2000)
    for bank in 0..<bankCount {
        let base = bank * 0x2000
        rom[base] = UInt8(bank & 0xFF)
        rom[base + 1] = UInt8((bank >> 8) & 0xFF)
        rom[base + 0x1FFF] = UInt8(truncatingIfNeeded: bank ^ 0xA5)
    }
    return rom
}

private func makeTaggedCHR(bankCount: Int) -> [UInt8] {
    var rom = [UInt8](repeating: 0, count: bankCount * 0x0400)
    for bank in 0..<bankCount {
        let base = bank * 0x0400
        rom[base] = UInt8(bank & 0xFF)
        rom[base + 0x03FF] = UInt8(truncatingIfNeeded: bank ^ 0x5A)
    }
    return rom
}

private func selectAndWriteBank(
    _ mapper: NES.Cartridge.Mapper4,
    register: UInt8,
    value: UInt8,
    prgMode1: Bool = false,
    chrInvert: Bool = false
) {
    let select = (register & 0x07) | (prgMode1 ? 0x40 : 0x00) | (chrInvert ? 0x80 : 0x00)
    mapper.write(select, to: 0x8000)
    mapper.write(value, to: 0x8001)
}

/// Emits a qualifying A12 low -> high cycle pair spaced by `lowDuration` PPU dots.
private func clockA12(
    _ mapper: NES.Cartridge.Mapper4,
    cycle: inout UInt64,
    lowDuration: UInt64 = 20
) {
    mapper.ppuAddressChanged(0x0000, ppuCycle: cycle)
    cycle += lowDuration
    mapper.ppuAddressChanged(0x1000, ppuCycle: cycle)
    cycle += 4
}

/// Builds a 32KB (4 x 8KB) PRG-ROM with code placed at `$E000` (fixed last bank) and vectors set.
private func makeExecutablePRG(
    codeAtE000: [UInt8],
    irqHandlerAtF000: [UInt8] = [0x40], // RTI
    nmiHandlerAtF800: [UInt8] = [0x40], // RTI
    resetVector: UInt16 = 0xE000,
    irqVector: UInt16 = 0xF000,
    nmiVector: UInt16 = 0xF800
) -> [UInt8] {
    var prg = [UInt8](repeating: 0xEA, count: 4 * 0x2000) // 32KB filled with NOP
    let lastBankBase = 3 * 0x2000 // maps to $E000-$FFFF

    for (i, byte) in codeAtE000.enumerated() {
        prg[lastBankBase + i] = byte
    }
    for (i, byte) in irqHandlerAtF000.enumerated() {
        prg[lastBankBase + 0x1000 + i] = byte
    }
    for (i, byte) in nmiHandlerAtF800.enumerated() {
        prg[lastBankBase + 0x1800 + i] = byte
    }

    // NMI vector ($FFFA-$FFFB)
    prg[lastBankBase + 0x1FFA] = UInt8(nmiVector & 0xFF)
    prg[lastBankBase + 0x1FFB] = UInt8(nmiVector >> 8)
    // Reset vector ($FFFC-$FFFD)
    prg[lastBankBase + 0x1FFC] = UInt8(resetVector & 0xFF)
    prg[lastBankBase + 0x1FFD] = UInt8(resetVector >> 8)
    // IRQ/BRK vector ($FFFE-$FFFF)
    prg[lastBankBase + 0x1FFE] = UInt8(irqVector & 0xFF)
    prg[lastBankBase + 0x1FFF] = UInt8(irqVector >> 8)

    return prg
}

// MARK: - Unit Tests

@Suite("Mapper 4 (MMC3) Unit Tests")
struct Mapper4UnitTests {

    @Test("Power-on defaults, typealias, and fixed PRG banks")
    func testPowerOnState() {
        let prg = makeTaggedPRG(bankCount: 16) // 128KB (banks 0..15)
        let chr = makeTaggedCHR(bankCount: 32) // 32KB (banks 0..31)
        let mapper: NES.Cartridge.MMC3 = NES.Cartridge.Mapper4(
            programMemory: prg,
            characterMemory: chr,
            mirroringMode: .vertical
        )

        #expect(!mapper.hasCHRRAM)
        #expect(mapper.mirroringMode == .vertical)
        #expect(!mapper.irqPending)

        // Fixed banks in PRG mode 0: $C000 = second-to-last (14), $E000 = last (15)
        #expect(mapper.read(from: 0xC000) == 14)
        #expect(mapper.read(from: 0xDFFF) == UInt8(14 ^ 0xA5))
        #expect(mapper.read(from: 0xE000) == 15)
        #expect(mapper.read(from: 0xFFFF) == UInt8(15 ^ 0xA5))

        // Switchable power-on banks: R6 = 0, R7 = 1
        #expect(mapper.read(from: 0x8000) == 0)
        #expect(mapper.read(from: 0xA000) == 1)

        // Expansion area ($4020-$5FFF) returns 0 safely
        #expect(mapper.read(from: 0x4020) == 0)
        #expect(mapper.read(from: 0x5FFF) == 0)
    }

    @Test("PRG-ROM banking in mode 0 and mode 1")
    func testPRGBankingModes() {
        let mapper = NES.Cartridge.Mapper4(
            programMemory: makeTaggedPRG(bankCount: 16), // banks 0..15
            characterMemory: makeTaggedCHR(bankCount: 8)
        )

        // Mode 0: $8000 = R6 (3), $A000 = R7 (9), $C000 = 14, $E000 = 15
        selectAndWriteBank(mapper, register: 6, value: 3, prgMode1: false)
        selectAndWriteBank(mapper, register: 7, value: 9, prgMode1: false)

        #expect(mapper.read(from: 0x8000) == 3)
        #expect(mapper.read(from: 0x9FFF) == UInt8(3 ^ 0xA5))
        #expect(mapper.read(from: 0xA000) == 9)
        #expect(mapper.read(from: 0xBFFF) == UInt8(9 ^ 0xA5))
        #expect(mapper.read(from: 0xC000) == 14)
        #expect(mapper.read(from: 0xE000) == 15)

        // Switch to PRG mode 1 via $8000 bit 6 alone (without rewriting $8001)
        mapper.write(0x40, to: 0x8000)

        #expect(mapper.read(from: 0x8000) == 14) // second-to-last
        #expect(mapper.read(from: 0xA000) == 9)  // R7 unchanged
        #expect(mapper.read(from: 0xC000) == 3)  // R6 swapped to $C000
        #expect(mapper.read(from: 0xE000) == 15) // last fixed

        // Update R6 while in mode 1 -> affects $C000-$DFFF
        selectAndWriteBank(mapper, register: 6, value: 5, prgMode1: true)
        #expect(mapper.read(from: 0x8000) == 14)
        #expect(mapper.read(from: 0xC000) == 5)

        // Switch back to PRG mode 0 -> R6 (5) immediately moves back to $8000
        mapper.write(0x00, to: 0x8000)
        #expect(mapper.read(from: 0x8000) == 5)
        #expect(mapper.read(from: 0xC000) == 14)
    }

    @Test("PRG bank registers ignore bits 6-7 and wrap safely for non-max sizes")
    func testPRGMaskingAndWrapping() {
        // Test 6-bit masking on a >64-bank ROM so bits 6-7 would otherwise select bank >= 64
        let oversized = NES.Cartridge.Mapper4(
            programMemory: makeTaggedPRG(bankCount: 128),
            characterMemory: makeTaggedCHR(bankCount: 8)
        )
        selectAndWriteBank(oversized, register: 6, value: 0xC5) // 0xC5 & 0x3F == 5
        selectAndWriteBank(oversized, register: 7, value: 0x8A) // 0x8A & 0x3F == 10
        #expect(oversized.read(from: 0x8000) == 5)
        #expect(oversized.read(from: 0xA000) == 10)

        // Small ROM (4 x 8KB = 32KB) wraps modulo 4
        let small = NES.Cartridge.Mapper4(
            programMemory: makeTaggedPRG(bankCount: 4),
            characterMemory: makeTaggedCHR(bankCount: 8)
        )
        selectAndWriteBank(small, register: 6, value: 0x3F) // 63 % 4 == 3
        selectAndWriteBank(small, register: 7, value: 6)    // 6 % 4 == 2
        #expect(small.read(from: 0x8000) == 3)
        #expect(small.read(from: 0xA000) == 2)
        #expect(small.read(from: 0xC000) == 2)
        #expect(small.read(from: 0xE000) == 3)

        // 16KB ROM (2 x 8KB)
        let tiny16K = NES.Cartridge.Mapper4(
            programMemory: makeTaggedPRG(bankCount: 2),
            characterMemory: makeTaggedCHR(bankCount: 8)
        )
        #expect(tiny16K.read(from: 0xC000) == 0)
        #expect(tiny16K.read(from: 0xE000) == 1)

        // 8KB ROM (1 bank) and empty ROM (0 bytes) must never crash
        let single8K = NES.Cartridge.Mapper4(
            programMemory: makeTaggedPRG(bankCount: 1),
            characterMemory: makeTaggedCHR(bankCount: 1)
        )
        #expect(single8K.read(from: 0x8000) == 0)
        #expect(single8K.read(from: 0xC000) == 0)
        #expect(single8K.read(from: 0xE000) == 0)

        let empty = NES.Cartridge.Mapper4(programMemory: [], characterMemory: [])
        #expect(empty.read(from: 0x8000) == 0)
        #expect(empty.read(from: 0xFFFF) == 0)
    }

    @Test("CHR-ROM banking, 2KB alignment on R0/R1, and A12 inversion")
    func testCHRBankingAndInversion() {
        let mapper = NES.Cartridge.Mapper4(
            programMemory: makeTaggedPRG(bankCount: 4),
            characterMemory: makeTaggedCHR(bankCount: 256) // Full 256KB CHR-ROM
        )

        // Odd values for R0 and R1 must ignore bit 0
        selectAndWriteBank(mapper, register: 0, value: 0x05) // aligned -> banks 4 & 5
        selectAndWriteBank(mapper, register: 1, value: 0xFF) // aligned -> banks 254 & 255
        selectAndWriteBank(mapper, register: 2, value: 10)
        selectAndWriteBank(mapper, register: 3, value: 20)
        selectAndWriteBank(mapper, register: 4, value: 30)
        selectAndWriteBank(mapper, register: 5, value: 250)

        // CHR A12 inversion = 0: $0000-$0FFF = R0, R1 (2KB); $1000-$1FFF = R2..R5 (1KB)
        #expect(mapper.read(from: 0x0000) == 4)
        #expect(mapper.read(from: 0x0400) == 5)
        #expect(mapper.read(from: 0x0800) == 254)
        #expect(mapper.read(from: 0x0C00) == 255)
        #expect(mapper.read(from: 0x1000) == 10)
        #expect(mapper.read(from: 0x1400) == 20)
        #expect(mapper.read(from: 0x1800) == 30)
        #expect(mapper.read(from: 0x1C00) == 250)

        // Writes to CHR-ROM must be ignored
        mapper.write(0x99, to: 0x0000)
        #expect(mapper.read(from: 0x0000) == 4)

        // Flip CHR A12 inversion = 1 via $8000 bit 7 alone
        mapper.write(0x80, to: 0x8000)

        #expect(mapper.read(from: 0x0000) == 10)
        #expect(mapper.read(from: 0x0400) == 20)
        #expect(mapper.read(from: 0x0800) == 30)
        #expect(mapper.read(from: 0x0C00) == 250)
        #expect(mapper.read(from: 0x1000) == 4)
        #expect(mapper.read(from: 0x1400) == 5)
        #expect(mapper.read(from: 0x1800) == 254)
        #expect(mapper.read(from: 0x1C00) == 255)

        // Flip back to 0
        mapper.write(0x00, to: 0x8000)
        #expect(mapper.read(from: 0x0000) == 4)
        #expect(mapper.read(from: 0x1C00) == 250)
    }

    @Test("CHR-RAM allocation, banking, writing, and A12 inversion")
    func testCHRRAMSupport() {
        let mapper = NES.Cartridge.Mapper4(
            programMemory: makeTaggedPRG(bankCount: 4),
            characterMemory: [] // No CHR-ROM -> 8KB CHR-RAM
        )

        #expect(mapper.hasCHRRAM)

        // Write distinct markers to all eight 1KB banks using power-on identity mapping
        for bank in 0..<8 {
            let addr = UInt16(bank * 0x0400)
            mapper.write(UInt8(0xB0 + bank), to: addr)
        }
        for bank in 0..<8 {
            let addr = UInt16(bank * 0x0400)
            #expect(mapper.read(from: addr) == UInt8(0xB0 + bank))
        }

        // Remap R2 ($1000) to bank 1 (wrapping 9 % 8 == 1) and verify read & write
        selectAndWriteBank(mapper, register: 2, value: 9)
        #expect(mapper.read(from: 0x1000) == 0xB1)
        mapper.write(0x77, to: 0x1000)
        #expect(mapper.read(from: 0x0400) == 0x77) // Same underlying bank 1

        // Invert CHR A12 -> R2 now at $0000, R0 (banks 0, 1) now at $1000-$17FF
        mapper.write(0x80, to: 0x8000)
        #expect(mapper.read(from: 0x0000) == 0x77)
        #expect(mapper.read(from: 0x1400) == 0x77)
    }

    @Test("Mirroring control via $A000 and four-screen preservation")
    func testMirroringAndFourScreen() {
        let standard = NES.Cartridge.Mapper4(
            programMemory: makeTaggedPRG(bankCount: 4),
            characterMemory: makeTaggedCHR(bankCount: 8),
            mirroringMode: .horizontal
        )
        #expect(standard.mirroringMode == .horizontal)

        standard.write(0x00, to: 0xA000)
        #expect(standard.mirroringMode == .vertical)

        standard.write(0x01, to: 0xA000)
        #expect(standard.mirroringMode == .horizontal)

        // Upper bits ignored; mirrored even address $BFFE also selects mirroring
        standard.write(0xFE, to: 0xBFFE)
        #expect(standard.mirroringMode == .vertical)
        standard.write(0xFF, to: 0xBFFE)
        #expect(standard.mirroringMode == .horizontal)

        // Four-screen cartridges MUST ignore $A000 writes
        let fourScreen = NES.Cartridge.Mapper4(
            programMemory: makeTaggedPRG(bankCount: 4),
            characterMemory: makeTaggedCHR(bankCount: 8),
            mirroringMode: .fourScreen
        )
        fourScreen.write(0x00, to: 0xA000)
        #expect(fourScreen.mirroringMode == .fourScreen)
        fourScreen.write(0x01, to: 0xA000)
        #expect(fourScreen.mirroringMode == .fourScreen)
        fourScreen.write(0x00, to: 0xBFFE)
        #expect(fourScreen.mirroringMode == .fourScreen)
    }

    @Test("PRG-RAM read/write and $A001 enable & write-protect bits")
    func testPRGRAMProtect() {
        let mapper = NES.Cartridge.Mapper4(
            programMemory: makeTaggedPRG(bankCount: 4),
            characterMemory: makeTaggedCHR(bankCount: 8)
        )

        // Power-on enabled & writable
        mapper.write(0x42, to: 0x6000)
        mapper.write(0x99, to: 0x7FFF)
        #expect(mapper.read(from: 0x6000) == 0x42)
        #expect(mapper.read(from: 0x7FFF) == 0x99)

        // Enable + Write Protect ($C0): reads allowed, writes denied
        mapper.write(0xC0, to: 0xA001)
        mapper.write(0x11, to: 0x6000)
        #expect(mapper.read(from: 0x6000) == 0x42)

        // Disable chip ($00): reads return 0, writes denied
        mapper.write(0x00, to: 0xA001)
        #expect(mapper.read(from: 0x6000) == 0x00)
        mapper.write(0x22, to: 0x6000)

        // Disabled + Write Protect ($40): still disabled
        mapper.write(0x40, to: 0xBFFF) // mirrored odd address
        #expect(mapper.read(from: 0x6000) == 0x00)
        mapper.write(0x33, to: 0x6000)

        // Re-enable writable ($80): original data preserved, writes work again
        mapper.write(0x80, to: 0xA001)
        #expect(mapper.read(from: 0x6000) == 0x42)
        mapper.write(0x55, to: 0x6000)
        #expect(mapper.read(from: 0x6000) == 0x55)
    }

    @Test("Register address mirroring across even/odd addresses in each 8KB block")
    func testRegisterMirroring() {
        let mapper = NES.Cartridge.Mapper4(
            programMemory: makeTaggedPRG(bankCount: 8),
            characterMemory: makeTaggedCHR(bankCount: 8)
        )

        // $9FFE (even) = Bank Select, $9FFF (odd) = Bank Data
        mapper.write(0x06, to: 0x9FFE)
        mapper.write(0x04, to: 0x9FFF)
        #expect(mapper.read(from: 0x8000) == 4)

        // $DFFE (even) = IRQ Latch, $DFFF (odd) = IRQ Reload
        // $FFFF (odd) = IRQ Enable, $FFFE (even) = IRQ Disable/Ack
        mapper.write(0x01, to: 0xDFFE)
        mapper.write(0x00, to: 0xDFFF)
        mapper.write(0x00, to: 0xFFFF)

        var cycle: UInt64 = 0
        clockA12(mapper, cycle: &cycle) // reload 1
        #expect(!mapper.irqPending)
        clockA12(mapper, cycle: &cycle) // decrement 1 -> 0 -> fire
        #expect(mapper.irqPending)

        mapper.write(0x00, to: 0xFFFE) // disable & ack
        #expect(!mapper.irqPending)
    }

    @Test("IRQ counter countdown, reload timing, disable/ack, and Sharp Rev B latch=0 behavior")
    func testIRQCounterBehavior() {
        let mapper = NES.Cartridge.Mapper4(
            programMemory: makeTaggedPRG(bankCount: 4),
            characterMemory: makeTaggedCHR(bankCount: 8)
        )
        var cycle: UInt64 = 0

        // Latch = 3, reload, enable -> fires on clock 4 (1 reload + 3 decrements)
        mapper.write(3, to: 0xC000)
        mapper.write(0, to: 0xC001)
        mapper.write(0, to: 0xE001)
        #expect(!mapper.irqPending) // Never fires immediately on register write

        clockA12(mapper, cycle: &cycle) // reload -> 3
        #expect(!mapper.irqPending)
        clockA12(mapper, cycle: &cycle) // 2
        #expect(!mapper.irqPending)
        clockA12(mapper, cycle: &cycle) // 1
        #expect(!mapper.irqPending)
        clockA12(mapper, cycle: &cycle) // 0 -> IRQ!
        #expect(mapper.irqPending)

        // Acknowledge/disable clears irqPending
        mapper.write(0, to: 0xE000)
        #expect(!mapper.irqPending)

        // While disabled, counter still runs without asserting irqPending
        mapper.write(1, to: 0xC000)
        mapper.write(0, to: 0xC001)
        clockA12(mapper, cycle: &cycle) // reload 1
        clockA12(mapper, cycle: &cycle) // 0 (disabled -> no IRQ)
        #expect(!mapper.irqPending)

        // Re-enabling does NOT retroactively assert IRQ
        mapper.write(0, to: 0xE001)
        #expect(!mapper.irqPending)

        // Next clock reloads 1 (counter was 0), then following clock decrements to 0 -> fires
        clockA12(mapper, cycle: &cycle) // reload 1
        #expect(!mapper.irqPending)
        clockA12(mapper, cycle: &cycle) // 0 -> IRQ!
        #expect(mapper.irqPending)
        mapper.write(0, to: 0xE000)

        // Sharp / Rev B behavior: latch = 0 fires on EVERY qualifying A12 rising edge
        mapper.write(0, to: 0xC000)
        mapper.write(0, to: 0xC001)
        mapper.write(0, to: 0xE001)
        #expect(!mapper.irqPending)

        clockA12(mapper, cycle: &cycle) // reload 0 -> 0 -> IRQ!
        #expect(mapper.irqPending)

        mapper.write(0, to: 0xE000)
        mapper.write(0, to: 0xE001)
        clockA12(mapper, cycle: &cycle) // counter == 0 -> reload 0 -> IRQ again!
        #expect(mapper.irqPending)
    }

    @Test("Changing latch without $C001 only takes effect on next reload; $C001 forces reload on next clock")
    func testIRQLatchVsReload() {
        let mapper = NES.Cartridge.Mapper4(
            programMemory: makeTaggedPRG(bankCount: 4),
            characterMemory: makeTaggedCHR(bankCount: 8)
        )
        var cycle: UInt64 = 0

        mapper.write(4, to: 0xC000)
        mapper.write(0, to: 0xC001)
        mapper.write(0, to: 0xE001)

        clockA12(mapper, cycle: &cycle) // reload -> 4
        clockA12(mapper, cycle: &cycle) // 3

        // Change latch to 1 WITHOUT writing $C001 -> current countdown continues from 3
        mapper.write(1, to: 0xC000)
        clockA12(mapper, cycle: &cycle) // 2
        #expect(!mapper.irqPending)
        clockA12(mapper, cycle: &cycle) // 1
        #expect(!mapper.irqPending)
        clockA12(mapper, cycle: &cycle) // 0 -> IRQ!
        #expect(mapper.irqPending)

        // Acknowledge, re-enable; next clock reloads new latch (1)
        mapper.write(0, to: 0xE000)
        mapper.write(0, to: 0xE001)
        clockA12(mapper, cycle: &cycle) // reload -> 1
        #expect(!mapper.irqPending)
        clockA12(mapper, cycle: &cycle) // 0 -> IRQ!
        #expect(mapper.irqPending)

        // Now test mid-countdown $C001 reload
        mapper.write(0, to: 0xE000)
        mapper.write(5, to: 0xC000)
        mapper.write(0, to: 0xC001)
        mapper.write(0, to: 0xE001)
        clockA12(mapper, cycle: &cycle) // reload -> 5
        clockA12(mapper, cycle: &cycle) // 4

        // Write latch = 1 AND $C001 -> next clock reloads 1, clock after fires
        mapper.write(1, to: 0xC000)
        mapper.write(0, to: 0xC001)
        clockA12(mapper, cycle: &cycle) // reload -> 1
        #expect(!mapper.irqPending)
        clockA12(mapper, cycle: &cycle) // 0 -> IRQ!
        #expect(mapper.irqPending)
    }

    @Test("A12 low-pass filter ignores short glitches and clocks only after sufficient low time")
    func testA12LowPassFilter() {
        let mapper = NES.Cartridge.Mapper4(
            programMemory: makeTaggedPRG(bankCount: 4),
            characterMemory: makeTaggedCHR(bankCount: 8)
        )

        // Latch = 0 so every qualifying clock immediately asserts irqPending
        mapper.write(0, to: 0xC000)
        mapper.write(0, to: 0xC001)
        mapper.write(0, to: 0xE001)

        // First rising edge (A12 low since power-up) -> clocks!
        mapper.ppuAddressChanged(0x1000, ppuCycle: 100)
        #expect(mapper.irqPending)

        // Ack & re-enable
        mapper.write(0, to: 0xE000)
        mapper.write(0, to: 0xE001)

        // Repeated high accesses without going low -> must NOT clock
        mapper.ppuAddressChanged(0x1008, ppuCycle: 200)
        #expect(!mapper.irqPending)

        // Drop low for 4 dots (intra-tile/intra-sprite gap) -> filtered out
        mapper.ppuAddressChanged(0x2000, ppuCycle: 202)
        mapper.ppuAddressChanged(0x1000, ppuCycle: 206)
        #expect(!mapper.irqPending)

        // Drop low for 9 dots (end-of-scanline HBlank gap when BG=$1000/SP=$0000) -> filtered out
        mapper.ppuAddressChanged(0x2000, ppuCycle: 210)
        mapper.ppuAddressChanged(0x1000, ppuCycle: 219)
        #expect(!mapper.irqPending)

        // Drop low for 10 dots (threshold) -> clocks!
        mapper.ppuAddressChanged(0x2000, ppuCycle: 220)
        mapper.ppuAddressChanged(0x1000, ppuCycle: 230)
        #expect(mapper.irqPending)

        // Timeline restart (e.g. cartridge moved to fresh PPU with ppuCycle starting at 0)
        mapper.write(0, to: 0xE000)
        mapper.write(0, to: 0xE001)
        mapper.ppuAddressChanged(0x0000, ppuCycle: 0)
        mapper.ppuAddressChanged(0x1000, ppuCycle: 20)
        #expect(mapper.irqPending)
    }
}

// MARK: - Full NES CPU + PPU Integration Tests

@Suite("Mapper 4 (MMC3) Integration Tests")
struct Mapper4IntegrationTests {

    @Test("Scanline IRQ fires at expected scanline during rendering (BG $0000, Sprites $1000)")
    func testScanlineIRQStandardPatternTables() {
        // Program at $E000:
        //   LDA #$0A      ; latch = 10 -> fires after 11 clocks
        //   STA $C000
        //   STA $C001     ; reload on next A12 rising edge
        //   STA $E001     ; enable MMC3 IRQ
        //   LDA #$08      ; PPUCTRL: BG=$0000, Sprites=$1000, NMI off
        //   STA $2000
        //   LDA #$18      ; PPUMASK: show BG + sprites
        //   STA $2001
        //   CLI
        // loop:
        //   JMP loop
        //
        // IRQ handler at $F000:
        //   INC $10       ; count IRQs in ZP $10
        //   STA $E000     ; acknowledge & disable IRQ
        //   RTI
        let code: [UInt8] = [
            0xA9, 0x0A,       // LDA #$0A
            0x8D, 0x00, 0xC0, // STA $C000
            0x8D, 0x01, 0xC0, // STA $C001
            0x8D, 0x01, 0xE0, // STA $E001
            0xA9, 0x08,       // LDA #$08 (sprite table $1000, BG $0000)
            0x8D, 0x00, 0x20, // STA $2000
            0xA9, 0x18,       // LDA #$18 (show BG & sprites)
            0x8D, 0x01, 0x20, // STA $2001
            0x58,             // CLI
            0x4C, 0x16, 0xE0  // JMP $E016
        ]
        let irqHandler: [UInt8] = [
            0xE6, 0x10,       // INC $10
            0x8D, 0x00, 0xE0, // STA $E000 (ack & disable)
            0x40              // RTI
        ]

        let prg = makeExecutablePRG(codeAtE000: code, irqHandlerAtF000: irqHandler)
        let mapper = NES.Cartridge.Mapper4(programMemory: prg, characterMemory: makeTaggedCHR(bankCount: 8))
        let nes = NES(cartridge: NES.Cartridge(mapper: mapper))

        // Run up to 1 full frame (~30,000 CPU cycles); stop once ZP $10 increments.
        var irqScanline: Int?
        for _ in 0..<15_000 {
            nes.stepInstruction()
            if nes.cpu.memoryManager.read(from: 0x0010) == 1 {
                irqScanline = nes.ppu.scanline
                break
            }
        }

        // Starting from scanline 0, setup finishes on scanline 0 before dot 262.
        // Scanline 0 reloads latch=10, scanlines 1..10 decrement 10 -> 0 -> IRQ fires on scanline 10!
        #expect(nes.cpu.memoryManager.read(from: 0x0010) == 1)
        #expect(irqScanline == 10 || irqScanline == 11)
        // Finish the remaining two instructions of the IRQ handler (STA $E000, RTI).
        nes.stepInstruction()
        nes.stepInstruction()
        #expect(!mapper.irqPending)
    }

    @Test("Reversed pattern tables (BG $1000, Sprites $0000) clock exactly once per scanline")
    func testScanlineIRQReversedPatternTables() {
        // Same as above but PPUCTRL = $10 (BG=$1000, Sprites=$0000) and latch = 10.
        // If end-of-scanline HBlank gap (9 dots) were not filtered, it would double-clock (~half the scanlines).
        let code: [UInt8] = [
            0xA9, 0x0A,       // LDA #$0A
            0x8D, 0x00, 0xC0, // STA $C000
            0x8D, 0x01, 0xC0, // STA $C001
            0x8D, 0x01, 0xE0, // STA $E001
            0xA9, 0x10,       // LDA #$10 (BG=$1000, Sprites=$0000)
            0x8D, 0x00, 0x20, // STA $2000
            0xA9, 0x18,       // LDA #$18
            0x8D, 0x01, 0x20, // STA $2001
            0x58,             // CLI
            0x4C, 0x16, 0xE0  // JMP $E016
        ]
        let irqHandler: [UInt8] = [
            0xE6, 0x10,       // INC $10
            0x8D, 0x00, 0xE0, // STA $E000
            0x40              // RTI
        ]

        let prg = makeExecutablePRG(codeAtE000: code, irqHandlerAtF000: irqHandler)
        let mapper = NES.Cartridge.Mapper4(programMemory: prg, characterMemory: makeTaggedCHR(bankCount: 8))
        let nes = NES(cartridge: NES.Cartridge(mapper: mapper))

        // Move all 64 OAM sprites off-screen ($FF), as NES games do on boot.
        // (Zero-filled OAM places 8x16 tile-0 sprites from $0000 across scanlines 1..16.)
        for i in 0..<256 {
            nes.ppu.memoryManager.writeOAM(0xFF, to: UInt8(i))
        }

        var irqScanline: Int?
        for _ in 0..<15_000 {
            nes.stepInstruction()
            if nes.cpu.memoryManager.read(from: 0x0010) == 1 {
                irqScanline = nes.ppu.scanline
                break
            }
        }

        // First clock happens on scanline 0 (first BG $1000 fetch after power-on A12=0),
        // then 1 clock per scanline at cycle 326 on scanlines 0..9 -> fires at scanline 9 or 10 (NOT scanline 5!).
        #expect(nes.cpu.memoryManager.read(from: 0x0010) == 1)
        #expect(irqScanline != nil)
        if let line = irqScanline {
            #expect(line >= 9 && line <= 11, "Expected ~10 scanlines (1 clock/line), got scanline \(line)")
        }
    }

    @Test("BG-only rendering (sprites hidden, empty OAM) still clocks MMC3 scanline counter")
    func testScanlineIRQBackgroundOnlyEmptyOAM() {
        let code: [UInt8] = [
            0xA9, 0x05,       // LDA #$05
            0x8D, 0x00, 0xC0, // STA $C000
            0x8D, 0x01, 0xC0, // STA $C001
            0x8D, 0x01, 0xE0, // STA $E001
            0xA9, 0x08,       // LDA #$08 (BG=$0000, Sprites=$1000)
            0x8D, 0x00, 0x20, // STA $2000
            0xA9, 0x08,       // LDA #$08 (PPUMASK: BG ON, sprites OFF!)
            0x8D, 0x01, 0x20, // STA $2001
            0x58,             // CLI
            0x4C, 0x16, 0xE0  // JMP $E016
        ]
        let irqHandler: [UInt8] = [
            0xE6, 0x10,       // INC $10
            0x8D, 0x00, 0xE0, // STA $E000
            0x40              // RTI
        ]

        let prg = makeExecutablePRG(codeAtE000: code, irqHandlerAtF000: irqHandler)
        let mapper = NES.Cartridge.Mapper4(programMemory: prg, characterMemory: makeTaggedCHR(bankCount: 8))
        let nes = NES(cartridge: NES.Cartridge(mapper: mapper))

        // Clear all OAM sprites off-screen ($FF) so secondary OAM is genuinely empty on every scanline.
        for i in 0..<256 {
            nes.ppu.memoryManager.writeOAM(0xFF, to: UInt8(i))
        }

        for _ in 0..<5_000 {
            nes.stepInstruction()
            if nes.cpu.memoryManager.read(from: 0x0010) == 1 {
                break
            }
        }

        #expect(nes.cpu.memoryManager.read(from: 0x0010) == 1)
    }

    @Test("Rendering disabled produces zero scanline IRQ clocks across a full frame")
    func testNoSpuriousIRQWhenRenderingDisabled() throws {
        let code: [UInt8] = [
            0xA9, 0x00,       // LDA #$00 (latch = 0 -> fires on first clock!)
            0x8D, 0x00, 0xC0, // STA $C000
            0x8D, 0x01, 0xC0, // STA $C001
            0x8D, 0x01, 0xE0, // STA $E001
            0xA9, 0x08,       // LDA #$08 (PPUCTRL sprites=$1000)
            0x8D, 0x00, 0x20, // STA $2000
            0xA9, 0x00,       // LDA #$00 (PPUMASK rendering OFF)
            0x8D, 0x01, 0x20, // STA $2001
            0x58,             // CLI
            0x4C, 0x16, 0xE0  // JMP $E016
        ]
        let irqHandler: [UInt8] = [
            0xE6, 0x10,
            0x8D, 0x00, 0xE0,
            0x40
        ]

        let prg = makeExecutablePRG(codeAtE000: code, irqHandlerAtF000: irqHandler)
        let mapper = NES.Cartridge.Mapper4(programMemory: prg, characterMemory: makeTaggedCHR(bankCount: 8))
        let nes = NES(cartridge: NES.Cartridge(mapper: mapper))

        _ = try nes.stepFrame()

        #expect(nes.cpu.memoryManager.read(from: 0x0010) == 0)
        #expect(!mapper.irqPending)
    }

    @Test("Pre-render scanline 261 still clocks MMC3 even when VBlank palette upload leaves v >= $3F00")
    func testPreRenderScanlineClocksAfterPaletteUpload() {
        let prg = makeExecutablePRG(codeAtE000: [0x4C, 0x00, 0xE0])
        let mapper = NES.Cartridge.Mapper4(programMemory: prg, characterMemory: makeTaggedCHR(bankCount: 8))
        let nes = NES(cartridge: NES.Cartridge(mapper: mapper))

        // Advance PPU into VBlank (scanline 245)
        while nes.ppu.scanline != 245 {
            nes.ppu.step()
        }

        // Simulate palette upload leaving v = $3F01 (A12 = 1)
        nes.ppu.write(0x3F, to: 0x06)
        nes.ppu.write(0x00, to: 0x06)
        nes.ppu.write(0x0F, to: 0x07) // v becomes $3F01 (A12 still HIGH!)

        // Configure MMC3 latch = 0, reload, enable, BG=$0000, Sprites=$1000, rendering ON
        mapper.write(0, to: 0xC000)
        mapper.write(0, to: 0xC001)
        mapper.write(0, to: 0xE001)
        nes.ppu.write(0x08, to: 0x00) // PPUCTRL: BG=$0000, Sprites=$1000
        nes.ppu.write(0x18, to: 0x01) // PPUMASK: rendering ON

        // Step through end of scanline 261 (before scanline 0 starts)
        while nes.ppu.scanline != 0 {
            nes.ppu.step()
        }

        // Pre-render scanline 261 must have dropped A12 during cycles 1..256 and clocked on cycle 262!
        #expect(mapper.irqPending)
    }

    @Test("Manual $2006 A12 toggling clocks MMC3 IRQ with rendering disabled")
    func testManualPPUAddrA12Clocking() {
        // Program at $E000:
        //   LDA #$02       ; latch = 2 -> fires on 3rd A12 rising edge
        //   STA $C000
        //   STA $C001
        //   STA $E001
        //   CLI
        //   LDX #$03       ; perform 3 rising edges via $2006 ($0000 -> $1000)
        // toggle_loop:
        //   LDA #$00
        //   STA $2006
        //   STA $2006      ; v = $0000 (A12 = 0)
        //   LDA #$10
        //   STA $2006
        //   LDA #$00
        //   STA $2006      ; v = $1000 (A12 = 1) -> rising edge!
        //   DEX
        //   BNE toggle_loop
        // done:
        //   JMP done
        let code: [UInt8] = [
            0xA9, 0x02,       // LDA #$02
            0x8D, 0x00, 0xC0, // STA $C000
            0x8D, 0x01, 0xC0, // STA $C001
            0x8D, 0x01, 0xE0, // STA $E001
            0x58,             // CLI
            0xA2, 0x03,       // LDX #$03
            // toggle_loop ($E00E):
            0xA9, 0x00,       // LDA #$00
            0x8D, 0x06, 0x20, // STA $2006
            0x8D, 0x06, 0x20, // STA $2006 -> v = $0000
            0xA9, 0x10,       // LDA #$10
            0x8D, 0x06, 0x20, // STA $2006
            0xA9, 0x00,       // LDA #$00
            0x8D, 0x06, 0x20, // STA $2006 -> v = $1000
            0xCA,             // DEX
            0xD0, 0xEB,       // BNE $E00E (-21)
            // done ($E023):
            0x4C, 0x23, 0xE0  // JMP $E023
        ]
        let irqHandler: [UInt8] = [
            0xE6, 0x10,       // INC $10
            0x8D, 0x00, 0xE0, // STA $E000
            0x40              // RTI
        ]

        let prg = makeExecutablePRG(codeAtE000: code, irqHandlerAtF000: irqHandler)
        let mapper = NES.Cartridge.Mapper4(programMemory: prg, characterMemory: makeTaggedCHR(bankCount: 8))
        let nes = NES(cartridge: NES.Cartridge(mapper: mapper))

        for _ in 0..<200 {
            nes.stepInstruction()
        }

        #expect(nes.cpu.memoryManager.read(from: 0x0010) == 1)
        #expect(!mapper.irqPending)
    }

    @Test("Level-triggered IRQ is preserved while I flag is set and fires once CLI executes")
    func testLevelTriggeredIRQPreservedAcrossSEIAndCLI() {
        // Program at $E000 (starts with I=1 after reset):
        //   NOP
        //   NOP
        //   CLI          ; unmask IRQ -> level-triggered mapper IRQ must fire!
        //   NOP
        //   JMP $E004
        let code: [UInt8] = [
            0xEA,             // $E000: NOP
            0xEA,             // $E001: NOP
            0x58,             // $E002: CLI
            0xEA,             // $E003: NOP
            0x4C, 0x04, 0xE0  // $E004: JMP $E004
        ]
        let irqHandler: [UInt8] = [
            0xE6, 0x10,       // INC $10
            0x8D, 0x00, 0xE0, // STA $E000 (ack)
            0x40              // RTI
        ]

        let prg = makeExecutablePRG(codeAtE000: code, irqHandlerAtF000: irqHandler)
        let mapper = NES.Cartridge.Mapper4(programMemory: prg, characterMemory: makeTaggedCHR(bankCount: 8))
        let nes = NES(cartridge: NES.Cartridge(mapper: mapper))

        // Assert MMC3 IRQ while CPU I flag is set
        mapper.write(0, to: 0xC000)
        mapper.write(0, to: 0xC001)
        mapper.write(0, to: 0xE001)
        var cycle: UInt64 = 100
        clockA12(mapper, cycle: &cycle)
        #expect(mapper.irqPending)

        // Execute two NOPs while I=1 -> IRQ must NOT fire yet, and mapper.irqPending stays true
        nes.stepInstruction()
        #expect(nes.cpu.memoryManager.read(from: 0x0010) == 0)
        #expect(mapper.irqPending)
        nes.stepInstruction()
        #expect(nes.cpu.memoryManager.read(from: 0x0010) == 0)
        #expect(mapper.irqPending)

        // Execute CLI -> IRQ fires and jumps to $F000!
        nes.stepInstruction()
        #expect(nes.cpu.registers.programCounter == 0xF000)

        // Run the IRQ handler (INC $10, STA $E000, RTI)
        nes.stepInstruction()
        nes.stepInstruction()
        nes.stepInstruction()

        #expect(nes.cpu.memoryManager.read(from: 0x0010) == 1)
        #expect(!mapper.irqPending)
        #expect(nes.cpu.registers.programCounter == 0xE003)
    }

    @Test("Level-triggered IRQ re-fires after RTI if handler did not acknowledge $E000")
    func testLevelTriggeredIRQRefiresWithoutAcknowledge() {
        // Program at $E000:
        //   CLI
        //   NOP
        //   JMP $E002
        //
        // IRQ handler at $F000:
        //   INC $10       ; increment count
        //   LDA $10
        //   CMP #$02      ; only acknowledge on the 2nd entry!
        //   BNE skip_ack
        //   STA $E000     ; acknowledge & disable IRQ on 2nd entry
        // skip_ack:
        //   RTI
        let code: [UInt8] = [
            0x58,             // $E000: CLI
            0xEA,             // $E001: NOP
            0x4C, 0x02, 0xE0  // $E002: JMP $E002
        ]
        let irqHandler: [UInt8] = [
            0xE6, 0x10,       // INC $10
            0xA5, 0x10,       // LDA $10
            0xC9, 0x02,       // CMP #$02
            0xD0, 0x03,       // BNE +3 (skip STA $E000)
            0x8D, 0x00, 0xE0, // STA $E000
            0x40              // RTI
        ]

        let prg = makeExecutablePRG(codeAtE000: code, irqHandlerAtF000: irqHandler)
        let mapper = NES.Cartridge.Mapper4(programMemory: prg, characterMemory: makeTaggedCHR(bankCount: 8))
        let nes = NES(cartridge: NES.Cartridge(mapper: mapper))

        // Assert MMC3 IRQ
        mapper.write(0, to: 0xC000)
        mapper.write(0, to: 0xC001)
        mapper.write(0, to: 0xE001)
        var cycle: UInt64 = 100
        clockA12(mapper, cycle: &cycle)
        #expect(mapper.irqPending)

        // Step enough instructions to enter IRQ, return without ack, IMMEDIATELY re-enter IRQ, ack, and settle
        for _ in 0..<25 {
            nes.stepInstruction()
        }

        // IRQ must have entered twice: once before ack (re-fired on RTI), second time acknowledged $E000 and stopped
        #expect(nes.cpu.memoryManager.read(from: 0x0010) == 2)
        #expect(!mapper.irqPending)
    }

    @Test("CPU bank switching and dynamic nametable mirroring with PPU MMU")
    func testCPUBankSwitchAndDynamicMirroring() {
        var prg = makeTaggedPRG(bankCount: 8) // 64KB (banks 0..7)
        // Put a small program in fixed last bank 7 ($E000):
        //   LDA #$06; STA $8000; LDA #$03; STA $8001   ; R6 = 3
        //   LDA $8000; STA $20                         ; ZP $20 = bank 3 tag (0x03)
        //   LDA #$46; STA $8000                        ; PRG mode 1 -> $8000 = bank 6, $C000 = bank 3
        //   LDA $8000; STA $21                         ; ZP $21 = bank 6 tag (0x06)
        //   LDA $C000; STA $22                         ; ZP $22 = bank 3 tag (0x03)
        //   JMP $E01D
        let program: [UInt8] = [
            0xA9, 0x06, 0x8D, 0x00, 0x80,
            0xA9, 0x03, 0x8D, 0x01, 0x80,
            0xAD, 0x00, 0x80, 0x85, 0x20,
            0xA9, 0x46, 0x8D, 0x00, 0x80,
            0xAD, 0x00, 0x80, 0x85, 0x21,
            0xAD, 0x00, 0xC0, 0x85, 0x22,
            0x4C, 0x1E, 0xE0
        ]
        let bank7 = 7 * 0x2000
        for (i, b) in program.enumerated() {
            prg[bank7 + i] = b
        }
        prg[bank7 + 0x1FFC] = 0x00
        prg[bank7 + 0x1FFD] = 0xE0

        let mapper = NES.Cartridge.Mapper4(
            programMemory: prg,
            characterMemory: makeTaggedCHR(bankCount: 8),
            mirroringMode: .horizontal
        )
        let nes = NES(cartridge: NES.Cartridge(mapper: mapper))

        for _ in 0..<20 {
            nes.stepInstruction()
        }

        #expect(nes.cpu.memoryManager.read(from: 0x0020) == 3)
        #expect(nes.cpu.memoryManager.read(from: 0x0021) == 6)
        #expect(nes.cpu.memoryManager.read(from: 0x0022) == 3)

        // Verify live nametable mirroring change through PPU MMU:
        // Horizontal mirroring: $2000 and $2400 share VRAM; $2800 is distinct
        nes.ppu.memoryManager.write(0xAA, to: 0x2000)
        nes.ppu.memoryManager.write(0xBB, to: 0x2800)
        #expect(nes.ppu.memoryManager.read(from: 0x2400) == 0xAA)
        #expect(nes.ppu.memoryManager.read(from: 0x2C00) == 0xBB)

        // Switch to vertical mirroring via $A000 = 0: $2000 and $2800 share VRAM; $2400 is distinct
        nes.cpu.memoryManager.write(0x00, to: 0xA000)
        #expect(nes.ppu.memoryManager.read(from: 0x2800) == 0xAA)
        #expect(nes.ppu.memoryManager.read(from: 0x2400) == 0xBB)

        // Verify four-screen cartridge preserves 4 distinct nametables despite $A000 writes
        let fourScreenMapper = NES.Cartridge.Mapper4(
            programMemory: prg,
            characterMemory: makeTaggedCHR(bankCount: 8),
            mirroringMode: .fourScreen
        )
        let nes4 = NES(cartridge: NES.Cartridge(mapper: fourScreenMapper))
        nes4.cpu.memoryManager.write(0x00, to: 0xA000)
        nes4.cpu.memoryManager.write(0x01, to: 0xA000)
        nes4.ppu.memoryManager.write(0x11, to: 0x2000)
        nes4.ppu.memoryManager.write(0x22, to: 0x2400)
        nes4.ppu.memoryManager.write(0x33, to: 0x2800)
        nes4.ppu.memoryManager.write(0x44, to: 0x2C00)
        #expect(nes4.ppu.memoryManager.read(from: 0x2000) == 0x11)
        #expect(nes4.ppu.memoryManager.read(from: 0x2400) == 0x22)
        #expect(nes4.ppu.memoryManager.read(from: 0x2800) == 0x33)
        #expect(nes4.ppu.memoryManager.read(from: 0x2C00) == 0x44)
    }

    @Test("$2006/$2007 writes during active rendering do not spuriously clock A12; disabling rendering exposes v")
    func testPPUAddrDuringActiveRenderingDoesNotSpuriouslyClock() {
        let prg = makeExecutablePRG(codeAtE000: [0x4C, 0x00, 0xE0])
        let mapper = NES.Cartridge.Mapper4(programMemory: prg, characterMemory: makeTaggedCHR(bankCount: 8))
        let nes = NES(cartridge: NES.Cartridge(mapper: mapper))

        // Enable rendering: BG=$0000, Sprites=$1000
        nes.ppu.write(0x08, to: 0x00) // PPUCTRL
        nes.ppu.write(0x18, to: 0x01) // PPUMASK (BG + sprites ON)

        // Advance into visible rendering on scanline 5, cycle 100 (A12 has been LOW since scanline 4 cycle 322)
        while !(nes.ppu.scanline == 5 && nes.ppu.cycle == 100) {
            nes.ppu.step()
        }

        // Arm MMC3 with latch = 0 so ANY spurious A12 rising edge immediately asserts irqPending
        mapper.write(0, to: 0xC000)
        mapper.write(0, to: 0xC001)
        mapper.write(0, to: 0xE001)
        #expect(!mapper.irqPending)

        // Mid-scanline split-screen $2006 write setting v = $1000 (odd fine Y = 1 -> bit 12 set!)
        nes.ppu.write(0x10, to: 0x06)
        nes.ppu.write(0x00, to: 0x06)
        #expect(!mapper.irqPending, "$2006 write during active rendering must not drive A12 onto external bus")

        // $2007 write/read during active rendering must also not spuriously clock A12
        nes.ppu.write(0x55, to: 0x07)
        _ = nes.ppu.read(from: 0x07)
        #expect(!mapper.irqPending, "$2007 access during active rendering must not drive A12 onto external bus")

        // Disabling rendering mid-frame via $2001 = 0 immediately releases the bus back to v ($1002, A12 = 1)
        nes.ppu.write(0x00, to: 0x01)
        #expect(mapper.irqPending, "Disabling rendering mid-frame must place v (A12=1) onto external bus")

        // Acknowledge and re-enable; now with rendering OFF, manual $2006 ($0000 -> $1000) MUST clock MMC3
        mapper.write(0, to: 0xE000)
        mapper.write(0, to: 0xE001)
        nes.ppu.write(0x00, to: 0x06)
        nes.ppu.write(0x00, to: 0x06) // v = $0000 (A12 = 0)
        for _ in 0..<12 {
            nes.ppu.step()
        }
        #expect(!mapper.irqPending)

        nes.ppu.write(0x10, to: 0x06)
        nes.ppu.write(0x00, to: 0x06) // v = $1000 (A12 = 1) -> rising edge!
        #expect(mapper.irqPending, "$2006 write with rendering disabled must clock MMC3")
    }

    @Test("8x16 sprite mode (PPUCTRL = $20, bit 3 clear) clocks MMC3 once per scanline via empty $FF slots")
    func test8x16SpriteModeClocksOncePerScanline() {
        let code: [UInt8] = [
            0xA9, 0x0A,       // LDA #$0A (latch = 10 -> fires after 11 clocks)
            0x8D, 0x00, 0xC0, // STA $C000
            0x8D, 0x01, 0xC0, // STA $C001
            0x8D, 0x01, 0xE0, // STA $E001
            0xA9, 0x20,       // LDA #$20 (PPUCTRL: 8x16 sprites, BG=$0000, bit 3 clear)
            0x8D, 0x00, 0x20, // STA $2000
            0xA9, 0x18,       // LDA #$18 (PPUMASK: show BG + sprites)
            0x8D, 0x01, 0x20, // STA $2001
            0x58,             // CLI
            0x4C, 0x16, 0xE0  // JMP $E016
        ]
        let irqHandler: [UInt8] = [
            0xE6, 0x10,       // INC $10
            0x8D, 0x00, 0xE0, // STA $E000 (ack & disable)
            0x40              // RTI
        ]

        let prg = makeExecutablePRG(codeAtE000: code, irqHandlerAtF000: irqHandler)
        let mapper = NES.Cartridge.Mapper4(programMemory: prg, characterMemory: makeTaggedCHR(bankCount: 8))
        let nes = NES(cartridge: NES.Cartridge(mapper: mapper))

        // Move all 64 OAM sprites off-screen ($FF), as NES games do on boot.
        // (Zero-filled OAM places 8x16 tile-0 sprites from $0000 across scanlines 1..16.)
        for i in 0..<256 {
            nes.ppu.memoryManager.writeOAM(0xFF, to: UInt8(i))
        }

        var irqScanline: Int?
        for _ in 0..<15_000 {
            nes.stepInstruction()
            if nes.cpu.memoryManager.read(from: 0x0010) == 1 {
                irqScanline = nes.ppu.scanline
                break
            }
        }

        #expect(nes.cpu.memoryManager.read(from: 0x0010) == 1)
        #expect(irqScanline == 10 || irqScanline == 11)
        // Finish STA $E000 and RTI
        nes.stepInstruction()
        nes.stepInstruction()
        #expect(!mapper.irqPending)
    }

    @Test("NMI takes priority over simultaneous MMC3 IRQ, and MMC3 IRQ immediately fires after NMI RTI")
    func testNMIAndMMC3IRQCollision() {
        // Main program at $E000:
        //   $E000: CLI
        //   $E001: NOP
        //   $E002: JMP $E002
        let code: [UInt8] = [
            0x58,             // $E000: CLI
            0xEA,             // $E001: NOP
            0x4C, 0x02, 0xE0  // $E002: JMP $E002
        ]
        // NMI handler at $F800: log 0xAA to $30,X; INC $20; RTI
        let nmiHandler: [UInt8] = [
            0xA9, 0xAA,       // LDA #$AA
            0xA6, 0x20,       // LDX $20
            0x95, 0x30,       // STA $30,X
            0xE6, 0x20,       // INC $20
            0x40              // RTI
        ]
        // IRQ handler at $F000: log 0xBB to $30,X; INC $20; STA $E000; RTI
        let irqHandler: [UInt8] = [
            0xA9, 0xBB,       // LDA #$BB
            0xA6, 0x20,       // LDX $20
            0x95, 0x30,       // STA $30,X
            0xE6, 0x20,       // INC $20
            0x8D, 0x00, 0xE0, // STA $E000 (ack & disable)
            0x40              // RTI
        ]

        let prg = makeExecutablePRG(
            codeAtE000: code,
            irqHandlerAtF000: irqHandler,
            nmiHandlerAtF800: nmiHandler
        )
        let mapper = NES.Cartridge.Mapper4(programMemory: prg, characterMemory: makeTaggedCHR(bankCount: 8))
        let nes = NES(cartridge: NES.Cartridge(mapper: mapper))

        // Step CLI so I flag is clear and PC is at $E001 (NOP)
        nes.stepInstruction()
        #expect(nes.cpu.registers.programCounter == 0xE001)
        #expect(!nes.cpu.registers.status.contains(.interrupt))

        // Simultaneously assert both NMI and MMC3 level-triggered IRQ
        mapper.write(0, to: 0xC000)
        mapper.write(0, to: 0xC001)
        mapper.write(0, to: 0xE001)
        var cycle: UInt64 = 100
        clockA12(mapper, cycle: &cycle)
        nes.cpu.triggerNMI()
        #expect(mapper.irqPending)

        // Execute NOP at $E001 -> NMI must take priority ($F800), while mapper.irqPending stays asserted
        nes.stepInstruction()
        #expect(nes.cpu.registers.programCounter == 0xF800)
        #expect(mapper.irqPending)

        // Execute all 5 instructions of NMI handler (LDA, LDX, STA, INC, RTI)
        // RTI restores I=0 -> level-triggered MMC3 IRQ must immediately fire and vector to $F000!
        for _ in 0..<5 {
            nes.stepInstruction()
        }
        #expect(nes.cpu.registers.programCounter == 0xF000)
        #expect(nes.cpu.memoryManager.read(from: 0x0020) == 1)
        #expect(nes.cpu.memoryManager.read(from: 0x0030) == 0xAA)

        // Execute all 6 instructions of IRQ handler (LDA, LDX, STA, INC, STA $E000, RTI)
        for _ in 0..<6 {
            nes.stepInstruction()
        }
        #expect(!mapper.irqPending)
        #expect(nes.cpu.registers.programCounter == 0xE002)
        #expect(nes.cpu.memoryManager.read(from: 0x0020) == 2)
        #expect(nes.cpu.memoryManager.read(from: 0x0030) == 0xAA)
        #expect(nes.cpu.memoryManager.read(from: 0x0031) == 0xBB)
    }

    @Test("iNES header with mapper 4 dispatches to Mapper4")
    func testINESHeaderDispatchToMapper4() throws {
        var rom = [UInt8](repeating: 0, count: 16)
        rom[0] = 0x4E // 'N'
        rom[1] = 0x45 // 'E'
        rom[2] = 0x53 // 'S'
        rom[3] = 0x1A
        rom[4] = 2    // 32KB PRG (4 x 8KB banks)
        rom[5] = 1    // 8KB CHR (8 x 1KB banks)
        rom[6] = 0x41 // Mapper 4 low nibble (4 << 4) | vertical mirroring
        rom[7] = 0x00
        rom.append(contentsOf: makeTaggedPRG(bankCount: 4))
        rom.append(contentsOf: makeTaggedCHR(bankCount: 8))

        let cartridge = try NES.Cartridge(bytes: rom)
        #expect(cartridge.mapper is NES.Cartridge.Mapper4)
        #expect(cartridge.mapper.mirroringMode == .vertical)
        #expect(cartridge.read(from: 0xE000) == 3) // Fixed last 8KB bank
    }
}
