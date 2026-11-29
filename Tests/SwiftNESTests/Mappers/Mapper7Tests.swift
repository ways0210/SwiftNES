@testable import SwiftNES
import Testing

@Suite("Mapper 7 (AxROM) Tests")
struct Mapper7Tests {
    private static let prgBankSize = 0x8000 // 32KB
    private static let chrSize = 0x2000     // 8KB

    /// Creates a PRG-ROM of `bankCount` 32KB banks where every bank has a unique
    /// signature at its start, middle, and end (plus per-offset variation).
    private func makePRGROM(bankCount: Int) -> [UInt8] {
        var rom = [UInt8](repeating: 0, count: bankCount * Self.prgBankSize)
        for bank in 0..<bankCount {
            let base = bank * Self.prgBankSize
            let bankTag = UInt8(bank)
            rom[base] = 0xA0 ^ bankTag
            rom[base + 0x0001] = bankTag
            rom[base + 0x3FFF] = 0xB0 ^ bankTag
            rom[base + 0x4000] = 0xC0 ^ bankTag
            rom[base + 0x7FFC] = 0xD0 ^ bankTag
            rom[base + 0x7FFF] = 0xE0 ^ bankTag
        }
        return rom
    }

    // MARK: - Power-Up & Initialization

    @Test("AxROM typealias resolves to Mapper7 and exposes expected PRG window")
    func testTypealiasAndProperties() {
        let mapper: NES.Cartridge.AxROM = NES.Cartridge.AxROM(
            programMemory: makePRGROM(bankCount: 4),
            characterMemory: []
        )

        #expect(ObjectIdentifier(NES.Cartridge.AxROM.self) == ObjectIdentifier(NES.Cartridge.Mapper7.self))
        #expect(mapper.prgStart == 0x8000)
        #expect(mapper.prgEnd == 0xFFFF)
        #expect(mapper.prgSize == 0x8000)
        #expect(mapper.hasCHRRAM)
        #expect(mapper.mirroringMode == .singleScreenLower)
    }

    @Test("Power-up selects PRG bank 0 and lower single-screen nametable")
    func testPowerUpState() {
        let mapper = NES.Cartridge.Mapper7(
            programMemory: makePRGROM(bankCount: 8),
            characterMemory: []
        )

        #expect(mapper.mirroringMode == .singleScreenLower)
        #expect(mapper.read(from: 0x8000) == 0xA0)
        #expect(mapper.read(from: 0x8001) == 0x00)
        #expect(mapper.read(from: 0xBFFF) == 0xB0)
        #expect(mapper.read(from: 0xC000) == 0xC0)
        #expect(mapper.read(from: 0xFFFC) == 0xD0)
        #expect(mapper.read(from: 0xFFFF) == 0xE0)
    }

    @Test("Ignores iNES header mirroring flags on initialization")
    func testIgnoresHeaderMirroring() {
        let headerModes: [NametableMirroring] = [
            .horizontal,
            .vertical,
            .fourScreen,
            .singleScreenLower,
            .singleScreenUpper
        ]

        for headerMirroring in headerModes {
            let mapper = NES.Cartridge.Mapper7(
                programMemory: makePRGROM(bankCount: 4),
                characterMemory: [],
                mirroringMode: headerMirroring
            )

            #expect(mapper.mirroringMode == .singleScreenLower)
        }
    }

    // MARK: - PRG-ROM Bank Switching

    @Test("Switches across all 8 32KB PRG banks on standard 256KB AOROM")
    func testStandard256KBPRGBanking() {
        let mapper = NES.Cartridge.Mapper7(
            programMemory: makePRGROM(bankCount: 8),
            characterMemory: []
        )

        for bank in UInt8(0)..<8 {
            mapper.write(bank, to: 0x8000)
            #expect(mapper.read(from: 0x8000) == (0xA0 ^ bank))
            #expect(mapper.read(from: 0x8001) == bank)
            #expect(mapper.read(from: 0xBFFF) == (0xB0 ^ bank))
            #expect(mapper.read(from: 0xC000) == (0xC0 ^ bank))
            #expect(mapper.read(from: 0xFFFC) == (0xD0 ^ bank))
            #expect(mapper.read(from: 0xFFFF) == (0xE0 ^ bank))
            #expect(mapper.mirroringMode == .singleScreenLower)
        }
    }

    @Test("Any address in $8000-$FFFF updates bank and mirroring without mutating PRG-ROM")
    func testRegisterAddressMirroringAndImmutability() {
        let mapper = NES.Cartridge.Mapper7(
            programMemory: makePRGROM(bankCount: 8),
            characterMemory: []
        )

        let registerAddresses: [UInt16] = [
            0x8000, 0x8001, 0x9FFF, 0xA000, 0xBFFF, 0xC000, 0xD555, 0xE000, 0xFFFE, 0xFFFF
        ]

        for (index, address) in registerAddresses.enumerated() {
            let expectedBank = UInt8(index % 8)
            let useUpper = (index % 2) == 1
            let value = expectedBank | (useUpper ? 0x10 : 0x00)

            mapper.write(value, to: address)

            #expect(mapper.read(from: 0x8001) == expectedBank)
            #expect(mapper.mirroringMode == (useUpper ? .singleScreenUpper : .singleScreenLower))
        }

        // Switch back to bank 0 and confirm PRG-ROM bytes were never overwritten
        mapper.write(0x00, to: 0x8000)
        #expect(mapper.read(from: 0x8000) == 0xA0)
        #expect(mapper.read(from: 0xFFFF) == 0xE0)
    }

    @Test("Bus conflicts are not emulated (AOROM compatibility)")
    func testNoBusConflicts() {
        // Fill bank 0 with 0x00 so any AND with ROM contents would yield 0x00.
        var rom = makePRGROM(bankCount: 8)
        for i in 0..<Self.prgBankSize {
            rom[i] = 0x00
        }
        let mapper = NES.Cartridge.Mapper7(programMemory: rom, characterMemory: [])

        // Write 0x15 (bank 5 + upper nametable) to an address reading 0x00
        mapper.write(0x15, to: 0x8000)

        #expect(mapper.read(from: 0x8001) == 5)
        #expect(mapper.mirroringMode == .singleScreenUpper)
    }

    @Test("Wraps bank numbers cleanly for smaller standard ROM sizes", arguments: [
        (bankCount: 1, label: "32KB"),
        (bankCount: 2, label: "64KB AN1ROM"),
        (bankCount: 4, label: "128KB AMROM/ANROM")
    ])
    func testSmallerROMBankWrapping(bankCount: Int, label: String) {
        let mapper = NES.Cartridge.Mapper7(
            programMemory: makePRGROM(bankCount: bankCount),
            characterMemory: []
        )

        for value in UInt8(0)..<8 {
            mapper.write(value, to: 0x8000)
            let expectedBank = UInt8(Int(value) % bankCount)
            #expect(mapper.read(from: 0x8001) == expectedBank, "Failed for \(label) with write \(value)")
        }
    }

    @Test("Standard <= 256KB ROM masks PRG bank to bits 0-2 so bit 3 never disturbs non-power-of-two sizes")
    func testBit3IgnoredOnNonPowerOfTwoStandardROM() {
        // 96KB = 3 banks (<= 256KB, standard 3-bit PRG latch)
        let mapper = NES.Cartridge.Mapper7(
            programMemory: makePRGROM(bankCount: 3),
            characterMemory: []
        )

        // If bit 3 leaked in, 0x09 % 3 would be 0 instead of (0x09 & 0x07) % 3 == 1.
        mapper.write(0x09, to: 0x8000)
        #expect(mapper.read(from: 0x8001) == 1)
        #expect(mapper.mirroringMode == .singleScreenLower)

        // Bit 4 toggles mirroring without disturbing bank selection.
        mapper.write(0x19, to: 0x8000)
        #expect(mapper.read(from: 0x8001) == 1)
        #expect(mapper.mirroringMode == .singleScreenUpper)

        // Upper bits 5-7 also ignored.
        mapper.write(0xE2, to: 0x8000)
        #expect(mapper.read(from: 0x8001) == 2)
        #expect(mapper.mirroringMode == .singleScreenLower)
    }

    @Test("Oversized 512KB (16-bank) AxROM decodes bits 0-3 while preserving bit 4 for mirroring")
    func testOversized512KBPRGBanking() {
        let mapper = NES.Cartridge.Mapper7(
            programMemory: makePRGROM(bankCount: 16),
            characterMemory: []
        )

        for bank in UInt8(0)..<16 {
            // Bit 4 clear -> lower nametable
            mapper.write(bank, to: 0x8000)
            #expect(mapper.read(from: 0x8001) == bank)
            #expect(mapper.read(from: 0xFFFF) == (0xE0 ^ bank))
            #expect(mapper.mirroringMode == .singleScreenLower)

            // Bit 4 set + unused upper bits set -> upper nametable, same bank
            mapper.write(0xE0 | 0x10 | bank, to: 0xFFFF)
            #expect(mapper.read(from: 0x8001) == bank)
            #expect(mapper.read(from: 0xFFFF) == (0xE0 ^ bank))
            #expect(mapper.mirroringMode == .singleScreenUpper)
        }
    }

    @Test("Unused bits 5-7 do not affect PRG bank or mirroring")
    func testUnusedUpperBitsIgnored() {
        let mapper = NES.Cartridge.Mapper7(
            programMemory: makePRGROM(bankCount: 8),
            characterMemory: []
        )

        mapper.write(0xE3, to: 0x8000) // bits 5-7 set, bit 4 clear, bank 3
        #expect(mapper.read(from: 0x8001) == 3)
        #expect(mapper.mirroringMode == .singleScreenLower)

        mapper.write(0xF6, to: 0xC000) // bits 5-7 set, bit 4 set, bank 6
        #expect(mapper.read(from: 0x8001) == 6)
        #expect(mapper.mirroringMode == .singleScreenUpper)
    }

    // MARK: - Nametable Mirroring Bit (Bit 4)

    @Test("Bit 4 dynamically toggles between singleScreenLower and singleScreenUpper")
    func testMirroringBitToggle() {
        let mapper = NES.Cartridge.Mapper7(
            programMemory: makePRGROM(bankCount: 8),
            characterMemory: []
        )

        #expect(mapper.mirroringMode == .singleScreenLower)

        // Toggle mirroring while selecting bank 2
        mapper.write(0x12, to: 0x8000)
        #expect(mapper.mirroringMode == .singleScreenUpper)
        #expect(mapper.read(from: 0x8001) == 2)

        // Change PRG bank while keeping mirroring on upper page
        mapper.write(0x17, to: 0xA000)
        #expect(mapper.mirroringMode == .singleScreenUpper)
        #expect(mapper.read(from: 0x8001) == 7)

        // Return to lower page while keeping bank 7
        mapper.write(0x07, to: 0xFFFF)
        #expect(mapper.mirroringMode == .singleScreenLower)
        #expect(mapper.read(from: 0x8001) == 7)
    }

    // MARK: - CHR-RAM & CHR-ROM

    @Test("Empty character memory provisions 8KB writable CHR-RAM that persists across bank switches")
    func testCHRRAMReadWriteAndPersistence() {
        let mapper = NES.Cartridge.Mapper7(
            programMemory: makePRGROM(bankCount: 4),
            characterMemory: []
        )

        #expect(mapper.hasCHRRAM)

        // Initially zeroed across the 8KB range
        #expect(mapper.read(from: 0x0000) == 0x00)
        #expect(mapper.read(from: 0x0FFF) == 0x00)
        #expect(mapper.read(from: 0x1000) == 0x00)
        #expect(mapper.read(from: 0x1FFF) == 0x00)

        // Write boundaries and interior addresses
        mapper.write(0x11, to: 0x0000)
        mapper.write(0x22, to: 0x0FFF)
        mapper.write(0x33, to: 0x1000)
        mapper.write(0x44, to: 0x1FFF)

        // Switch PRG bank and mirroring; CHR-RAM is unbanked and must remain intact
        mapper.write(0x13, to: 0x8000)

        #expect(mapper.read(from: 0x0000) == 0x11)
        #expect(mapper.read(from: 0x0FFF) == 0x22)
        #expect(mapper.read(from: 0x1000) == 0x33)
        #expect(mapper.read(from: 0x1FFF) == 0x44)
    }

    @Test("Non-empty character memory is read-only CHR-ROM and wraps safely")
    func testCHRROMReadOnlyAndWrapping() {
        // Supply a 4KB CHR-ROM to verify safe wrapping across $0000-$1FFF
        var chrROM = [UInt8](repeating: 0, count: 0x1000)
        chrROM[0x0000] = 0x5A
        chrROM[0x0123] = 0xA5
        chrROM[0x0FFF] = 0x99

        let mapper = NES.Cartridge.Mapper7(
            programMemory: makePRGROM(bankCount: 2),
            characterMemory: chrROM
        )

        #expect(!mapper.hasCHRRAM)
        #expect(mapper.read(from: 0x0000) == 0x5A)
        #expect(mapper.read(from: 0x0123) == 0xA5)
        #expect(mapper.read(from: 0x0FFF) == 0x99)
        // Mirrors cleanly in upper 4KB
        #expect(mapper.read(from: 0x1000) == 0x5A)
        #expect(mapper.read(from: 0x1123) == 0xA5)
        #expect(mapper.read(from: 0x1FFF) == 0x99)

        // Writes to CHR-ROM must be ignored
        mapper.write(0xFF, to: 0x0000)
        mapper.write(0xEE, to: 0x1FFF)
        #expect(mapper.read(from: 0x0000) == 0x5A)
        #expect(mapper.read(from: 0x0FFF) == 0x99)
    }

    // MARK: - Unmapped Regions (No PRG-RAM)

    @Test("No PRG-RAM: $6000-$7FFF and $2000-$5FFF reads return 0 and writes are ignored")
    func testNoPRGRAMAndUnmappedAddresses() {
        let mapper = NES.Cartridge.Mapper7(
            programMemory: makePRGROM(bankCount: 4),
            characterMemory: []
        )

        mapper.write(0x02, to: 0x8000) // Select bank 2, lower mirroring
        #expect(mapper.read(from: 0x8001) == 2)
        #expect(mapper.mirroringMode == .singleScreenLower)

        let unmappedAddresses: [UInt16] = [
            0x2000, 0x3FFF, 0x4020, 0x5FFF, 0x6000, 0x6500, 0x7000, 0x7FFF
        ]

        for address in unmappedAddresses {
            mapper.write(0x13, to: address)
            #expect(mapper.read(from: address) == 0)
        }

        // Neither PRG bank nor mirroring changed from unmapped writes
        #expect(mapper.read(from: 0x8001) == 2)
        #expect(mapper.mirroringMode == .singleScreenLower)
    }

    // MARK: - Edge-Case / Degenerate ROM Sizes

    @Test("Empty PRG-ROM never crashes and returns 0 on reads")
    func testEmptyPRGROMSafe() {
        let mapper = NES.Cartridge.Mapper7(
            programMemory: [],
            characterMemory: []
        )

        #expect(mapper.read(from: 0x8000) == 0)
        #expect(mapper.read(from: 0xFFFF) == 0)

        mapper.write(0x17, to: 0x8000)
        #expect(mapper.mirroringMode == .singleScreenUpper)
        #expect(mapper.read(from: 0x8000) == 0)
        #expect(mapper.read(from: 0xFFFF) == 0)
    }

    @Test("Sub-32KB PRG-ROM mirrors safely without crashing on bank writes")
    func testSub32KBPRGROMSafe() {
        var prg = [UInt8](repeating: 0, count: 0x4000) // 16KB
        prg[0x0000] = 0xDE
        prg[0x3FFF] = 0xAD

        let mapper = NES.Cartridge.Mapper7(
            programMemory: prg,
            characterMemory: []
        )

        #expect(mapper.read(from: 0x8000) == 0xDE)
        #expect(mapper.read(from: 0xBFFF) == 0xAD)
        #expect(mapper.read(from: 0xC000) == 0xDE)
        #expect(mapper.read(from: 0xFFFF) == 0xAD)

        // Switching banks on a sub-32KB ROM stays safely in bounds
        for value: UInt8 in [0x01, 0x07, 0x15, 0xFF] {
            mapper.write(value, to: 0x8000)
            #expect(mapper.read(from: 0x8000) == 0xDE)
            #expect(mapper.read(from: 0xFFFF) == 0xAD)
        }
    }

    @Test("Non-32KB-multiple PRG-ROM sizes never trap out of bounds")
    func testNonMultipleOf32KBPRGROMSafe() {
        // 80KB (2.5 banks) -> 2 full 32KB banks
        var prg = [UInt8](repeating: 0, count: 0x14000)
        prg[0x00000] = 0x11
        prg[0x07FFF] = 0x22
        prg[0x08000] = 0x33
        prg[0x0FFFF] = 0x44

        let mapper = NES.Cartridge.Mapper7(
            programMemory: prg,
            characterMemory: []
        )

        mapper.write(0x00, to: 0x8000)
        #expect(mapper.read(from: 0x8000) == 0x11)
        #expect(mapper.read(from: 0xFFFF) == 0x22)

        mapper.write(0x01, to: 0x8000)
        #expect(mapper.read(from: 0x8000) == 0x33)
        #expect(mapper.read(from: 0xFFFF) == 0x44)

        // Bank 2 wraps cleanly back to bank 0
        mapper.write(0x02, to: 0x8000)
        #expect(mapper.read(from: 0x8000) == 0x11)
        #expect(mapper.read(from: 0xFFFF) == 0x22)
    }

    // MARK: - End-to-End Integration with NES.PPU.MMU

    @Test("Switching bit 4 dynamically remaps PPU.MMU nametables $2000/$2400/$2800/$2C00 between lower and upper 1KB VRAM pages")
    func testPPUMMUDynamicSingleScreenMirroring() {
        // Pass .fourScreen as the header mirroring to also verify PPU.MMU does not
        // allocate extended VRAM because Mapper7 overrides it to .singleScreenLower.
        let mapper = NES.Cartridge.Mapper7(
            programMemory: makePRGROM(bankCount: 4),
            characterMemory: [],
            mirroringMode: .fourScreen
        )
        let cartridge = NES.Cartridge(mapper: mapper)
        let ppuMMU = NES.PPU.MMU()
        ppuMMU.reset(cartridge: cartridge)

        #expect(ppuMMU.extendedVram == nil)

        // Initially bit 4 == 0 (.singleScreenLower): all four nametables alias VRAM $000-$3FF.
        ppuMMU.write(0xAA, to: 0x2000 + 0x0042)
        ppuMMU.write(0xBB, to: 0x2C00 + 0x03FF)

        for ntBase: UInt16 in [0x2000, 0x2400, 0x2800, 0x2C00] {
            #expect(ppuMMU.read(from: ntBase + 0x0042) == 0xAA)
            #expect(ppuMMU.read(from: ntBase + 0x03FF) == 0xBB)
        }
        // Nametable mirror region $3000-$3EFF also reflects the lower page
        #expect(ppuMMU.read(from: 0x3042) == 0xAA)
        #expect(ppuMMU.read(from: 0x3442) == 0xAA)

        // Direct VRAM verification: lower page populated, upper page untouched
        #expect(ppuMMU.vram[0x0042] == 0xAA)
        #expect(ppuMMU.vram[0x03FF] == 0xBB)
        #expect(ppuMMU.vram[0x0442] == 0x00)
        #expect(ppuMMU.vram[0x07FF] == 0x00)

        // Switch bit 4 -> 1 (.singleScreenUpper) via CPU cartridge write
        cartridge.write(0x10, to: 0x8000)
        #expect(mapper.mirroringMode == .singleScreenUpper)

        // All four nametables now point to the upper 1KB page ($400-$7FF), still 0
        for ntBase: UInt16 in [0x2000, 0x2400, 0x2800, 0x2C00] {
            #expect(ppuMMU.read(from: ntBase + 0x0042) == 0x00)
            #expect(ppuMMU.read(from: ntBase + 0x03FF) == 0x00)
        }

        // Write distinct data to the upper page via $2400 and $2800
        ppuMMU.write(0xCC, to: 0x2400 + 0x0042)
        ppuMMU.write(0xDD, to: 0x2800 + 0x03FF)

        for ntBase: UInt16 in [0x2000, 0x2400, 0x2800, 0x2C00] {
            #expect(ppuMMU.read(from: ntBase + 0x0042) == 0xCC)
            #expect(ppuMMU.read(from: ntBase + 0x03FF) == 0xDD)
        }
        #expect(ppuMMU.read(from: 0x3842) == 0xCC)

        // Direct VRAM verification: both pages hold their independent values
        #expect(ppuMMU.vram[0x0042] == 0xAA)
        #expect(ppuMMU.vram[0x03FF] == 0xBB)
        #expect(ppuMMU.vram[0x0442] == 0xCC)
        #expect(ppuMMU.vram[0x07FF] == 0xDD)

        // Switch bit 4 back -> 0 (.singleScreenLower): original lower page reappears intact
        cartridge.write(0x02, to: 0xFFFF)
        #expect(mapper.mirroringMode == .singleScreenLower)

        for ntBase: UInt16 in [0x2000, 0x2400, 0x2800, 0x2C00] {
            #expect(ppuMMU.read(from: ntBase + 0x0042) == 0xAA)
            #expect(ppuMMU.read(from: ntBase + 0x03FF) == 0xBB)
        }
    }

    @Test("PPU.MMU reads and writes CHR-RAM pattern tables through Mapper7 cartridge")
    func testPPUMMUCHRRAMAccess() {
        let mapper = NES.Cartridge.Mapper7(
            programMemory: makePRGROM(bankCount: 2),
            characterMemory: []
        )
        let cartridge = NES.Cartridge(mapper: mapper)
        let ppuMMU = NES.PPU.MMU()
        ppuMMU.reset(cartridge: cartridge)

        ppuMMU.write(0x81, to: 0x0000)
        ppuMMU.write(0x42, to: 0x1FFF)

        #expect(ppuMMU.read(from: 0x0000) == 0x81)
        #expect(ppuMMU.read(from: 0x1FFF) == 0x42)
    }

    // MARK: - Full NES CPU-Driven End-to-End Test

    @Test("CPU program switches PRG bank and single-screen nametable page mid-execution")
    func testFullNESCPUBankAndNametableSwitch() throws {
        var prg = [UInt8](repeating: 0xEA, count: 2 * Self.prgBankSize) // Fill with NOP

        // Reset vector in Bank 0 -> $8000
        prg[0x7FFC] = 0x00
        prg[0x7FFD] = 0x80

        // Bank 0 program at $8000:
        //   $8000: LDA #$20 ; STA $2006  (PPUADDR high = $20)
        //   $8005: LDA #$05 ; STA $2006  (PPUADDR low  = $05 -> $2005 in lower VRAM page)
        //   $800A: LDA #$3A ; STA $2007  (Write $3A to lower page offset $005)
        //   $800F: LDA #$11 ; STA $8000  (Switch to Bank 1 + .singleScreenUpper!)
        //   Next instruction executes from $8014 in Bank 1!
        let bank0Program: [UInt8] = [
            0xA9, 0x20,       // LDA #$20
            0x8D, 0x06, 0x20, // STA $2006
            0xA9, 0x05,       // LDA #$05
            0x8D, 0x06, 0x20, // STA $2006
            0xA9, 0x3A,       // LDA #$3A
            0x8D, 0x07, 0x20, // STA $2007
            0xA9, 0x11,       // LDA #$11 (bank 1, bit 4 = 1 -> singleScreenUpper)
            0x8D, 0x00, 0x80  // STA $8000
        ]
        for (i, byte) in bank0Program.enumerated() {
            prg[i] = byte
        }

        // Bank 1 continuation at $8014 (offset 0x8000 + 0x0014):
        //   $8014: LDA $9000 ; STA $00   (Read Bank 1 data marker into CPU RAM $00)
        //   $8019: LDA #$28 ; STA $2006  (PPUADDR high = $28)
        //   $801E: LDA #$05 ; STA $2006  (PPUADDR low  = $05 -> $2805 in upper VRAM page)
        //   $8023: LDA #$7C ; STA $2007  (Write $7C to upper page offset $005 -> VRAM $405)
        //   $8028: LDA #$00 ; STA $FFFF  (Switch back to Bank 0 + .singleScreenLower)
        //   Next instruction executes at $802D in Bank 0!
        let bank1Base = Self.prgBankSize
        let bank1Program: [UInt8] = [
            0xAD, 0x00, 0x90, // LDA $9000
            0x85, 0x00,       // STA $00
            0xA9, 0x28,       // LDA #$28
            0x8D, 0x06, 0x20, // STA $2006
            0xA9, 0x05,       // LDA #$05
            0x8D, 0x06, 0x20, // STA $2006
            0xA9, 0x7C,       // LDA #$7C
            0x8D, 0x07, 0x20, // STA $2007
            0xA9, 0x00,       // LDA #$00 (bank 0, bit 4 = 0 -> singleScreenLower)
            0x8D, 0xFF, 0xFF  // STA $FFFF
        ]
        for (i, byte) in bank1Program.enumerated() {
            prg[bank1Base + 0x0014 + i] = byte
        }
        // Data marker at $9000 in Bank 1 (offset 0x1000 inside Bank 1)
        prg[bank1Base + 0x1000] = 0x5E
        // Distinct byte at $9000 in Bank 0 to prove Bank 1 was actually read
        prg[0x1000] = 0x11

        // Bank 0 landing pad at $802D: halt on JMP $802D (0x4C)
        prg[0x002D] = 0x4C
        prg[0x002E] = 0x2D
        prg[0x002F] = 0x80

        let mapper = NES.Cartridge.Mapper7(programMemory: prg, characterMemory: [])
        let nes = NES(cartridge: NES.Cartridge(mapper: mapper))

        let result = try nes.run(options: .specificInstruction([0x4C]))
        guard case .instructionOccurred(0x4C) = result else {
            Issue.record("Expected execution to reach JMP halt, got \(result)")
            return
        }

        // Bank 1's $9000 marker was read and stored into CPU RAM $00
        #expect(nes.cpu.memoryManager.read(from: 0x00) == 0x5E)
        // Lower VRAM page ($005) received $3A while bit 4 was 0
        #expect(nes.ppu.memoryManager.vram[0x0005] == 0x3A)
        // Upper VRAM page ($405) received $7C while bit 4 was 1
        #expect(nes.ppu.memoryManager.vram[0x0405] == 0x7C)
        // Final state restored to Bank 0 + .singleScreenLower
        #expect(mapper.mirroringMode == .singleScreenLower)
        #expect(nes.cpu.memoryManager.read(from: 0x9000) == 0x11)
    }
}
