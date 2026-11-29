import Testing
@testable import SwiftNES

@Suite("Mapper 1 (MMC1) & iNES Header Tests")
struct Mapper1Tests {

    // MARK: - Helpers

    /// Creates a PRG-ROM of `bankCount` 16KB banks where every byte in bank `b`
    /// holds a deterministic tag derived from `b` and its offset, with byte 0
    /// of bank `b` equal to `UInt8(b)` and the last byte (`0x3FFF`) equal to `UInt8(0x80 ^ b)`.
    private static func makeTaggedPRGROM(bankCount: Int) -> [UInt8] {
        var rom = [UInt8](repeating: 0, count: bankCount * 0x4000)
        for bank in 0..<bankCount {
            let base = bank * 0x4000
            for offset in 0..<0x4000 {
                rom[base + offset] = UInt8((bank &+ (offset == 0x3FFF ? 0x80 : 0)) & 0xFF)
            }
            // Stamp distinct marker at offset 0 and 0x3FFF for boundary checks
            rom[base] = UInt8(bank & 0xFF)
            rom[base + 0x1234] = UInt8((bank ^ 0x5A) & 0xFF)
            rom[base + 0x3FFF] = UInt8((bank ^ 0xA5) & 0xFF)
        }
        return rom
    }

    /// Creates a CHR-ROM of `bank4KBCount` 4KB banks where byte 0 of 4KB bank `b`
    /// is `UInt8(b)` and the last byte (`0x0FFF`) is `UInt8(b ^ 0xC3)`.
    private static func makeTaggedCHRROM(bank4KBCount: Int) -> [UInt8] {
        var rom = [UInt8](repeating: 0, count: bank4KBCount * 0x1000)
        for bank in 0..<bank4KBCount {
            let base = bank * 0x1000
            for offset in 0..<0x1000 {
                rom[base + offset] = UInt8(bank & 0xFF)
            }
            rom[base] = UInt8(bank & 0xFF)
            rom[base + 0x0555] = UInt8((bank ^ 0x3C) & 0xFF)
            rom[base + 0x0FFF] = UInt8((bank ^ 0xC3) & 0xFF)
        }
        return rom
    }

    /// Writes a 5-bit value serially (LSB first) into an MMC1 register at `address`.
    private static func writeMMC1Register(
        _ mapper: NES.Cartridge.Mapper1,
        value: UInt8,
        to address: UInt16
    ) {
        for bit in 0..<5 {
            mapper.write((value >> bit) & 0x01, to: address)
        }
    }

    /// Builds an iNES byte image with configurable header fields, optional trainer, and tagged PRG/CHR.
    private static func makeINESImage(
        mapper: UInt16 = 1,
        prgBanks16KB: UInt8 = 2,
        chrBanks8KB: UInt8 = 1,
        verticalMirroring: Bool = false,
        fourScreen: Bool = false,
        trainer: [UInt8]? = nil,
        isNES2: Bool = false,
        prgData: [UInt8]? = nil,
        chrData: [UInt8]? = nil
    ) -> [UInt8] {
        var header = [UInt8](repeating: 0, count: 16)
        header[0] = 0x4E // 'N'
        header[1] = 0x45 // 'E'
        header[2] = 0x53 // 'S'
        header[3] = 0x1A
        header[4] = prgBanks16KB
        header[5] = chrBanks8KB

        var flags6: UInt8 = UInt8((mapper & 0x0F) << 4)
        if verticalMirroring { flags6 |= 0x01 }
        if trainer != nil { flags6 |= 0x04 }
        if fourScreen { flags6 |= 0x08 }
        header[6] = flags6

        var flags7: UInt8 = UInt8(mapper & 0xF0)
        if isNES2 {
            flags7 |= 0x08
            header[8] = UInt8((mapper >> 8) & 0x0F)
        }
        header[7] = flags7

        var image = header
        if let trainer {
            image.append(contentsOf: trainer)
        }

        let prg = prgData ?? makeTaggedPRGROM(bankCount: Int(prgBanks16KB))
        let chr = chrData ?? makeTaggedCHRROM(bank4KBCount: Int(chrBanks8KB) * 2)
        image.append(contentsOf: prg)
        image.append(contentsOf: chr)
        return image
    }

    // MARK: - Power-Up State & CHR-RAM Detection

    @Test("Power-up state uses PRG mode 3, 8KB CHR mode, enabled PRG-RAM, and initial mirroring")
    func testPowerUpState() {
        let prg = Self.makeTaggedPRGROM(bankCount: 8) // 128KB
        let chr = Self.makeTaggedCHRROM(bank4KBCount: 8) // 32KB
        let mapper = NES.Cartridge.MMC1(
            programMemory: prg,
            characterMemory: chr,
            mirroringMode: .vertical
        )

        #expect(mapper.mirroringMode == .vertical)
        #expect(mapper.hasCHRRAM == false)

        // PRG mode 3: $8000-$BFFF is bank 0, $C000-$FFFF is fixed to last bank (bank 7)
        #expect(mapper.read(from: 0x8000) == 0)
        #expect(mapper.read(from: 0xBFFF) == (0 ^ 0xA5))
        #expect(mapper.read(from: 0xC000) == 7)
        #expect(mapper.read(from: 0xFFFF) == (7 ^ 0xA5))

        // 8KB CHR mode: $0000-$0FFF is 4KB bank 0, $1000-$1FFF is 4KB bank 1
        #expect(mapper.read(from: 0x0000) == 0)
        #expect(mapper.read(from: 0x1000) == 1)

        // PRG-RAM enabled at power-up
        mapper.write(0x77, to: 0x6000)
        #expect(mapper.read(from: 0x6000) == 0x77)
    }

    @Test("8KB CHR-ROM is read-only CHR-ROM, not CHR-RAM")
    func test8KBCHRROMIsNotCHRRAM() {
        let prg = Self.makeTaggedPRGROM(bankCount: 2)
        let chr = Self.makeTaggedCHRROM(bank4KBCount: 2) // Exact 8KB CHR-ROM
        let mapper = NES.Cartridge.Mapper1(programMemory: prg, characterMemory: chr)

        #expect(mapper.hasCHRRAM == false)
        #expect(mapper.read(from: 0x0000) == 0)
        #expect(mapper.read(from: 0x1000) == 1)

        // Writes to CHR-ROM must be ignored
        mapper.write(0xDE, to: 0x0000)
        mapper.write(0xAD, to: 0x1000)
        #expect(mapper.read(from: 0x0000) == 0)
        #expect(mapper.read(from: 0x1000) == 1)
    }

    @Test("Empty CHR supplies 8KB writable CHR-RAM")
    func testEmptyCHRSupplies8KBCHRRAM() {
        let prg = Self.makeTaggedPRGROM(bankCount: 2)
        let mapper = NES.Cartridge.Mapper1(programMemory: prg, characterMemory: [])

        #expect(mapper.hasCHRRAM == true)
        #expect(mapper.read(from: 0x0000) == 0)
        #expect(mapper.read(from: 0x1FFF) == 0)

        mapper.write(0x42, to: 0x0000)
        mapper.write(0x99, to: 0x1FFF)
        #expect(mapper.read(from: 0x0000) == 0x42)
        #expect(mapper.read(from: 0x1FFF) == 0x99)
    }

    // MARK: - Serial Shift Register & Reset Behavior

    @Test("Serial shift register latches on 5th write using only 5th write address and ignoring bits 1..6")
    func testSerialShiftRegisterAndFifthWriteAddressSelection() {
        let prg = Self.makeTaggedPRGROM(bankCount: 8)
        let chr = Self.makeTaggedCHRROM(bank4KBCount: 8)
        let mapper = NES.Cartridge.Mapper1(programMemory: prg, characterMemory: chr)

        // Shift value 0b00101 (bank 5) into PRG bank register ($E000-$FFFF),
        // writing the first 4 bits to completely different register regions with noisy bits 1..6!
        // Bits of 5 (LSB first): 1, 0, 1, 0, 0
        mapper.write(0x7F, to: 0x8000) // bit 0 = 1 (bits 1..6 all 1, bit 7 = 0)
        #expect(mapper.read(from: 0x8000) == 0) // Not latched yet
        mapper.write(0x7E, to: 0xA000) // bit 1 = 0
        #expect(mapper.read(from: 0x8000) == 0)
        mapper.write(0x3D, to: 0xC000) // bit 2 = 1
        #expect(mapper.read(from: 0x8000) == 0)
        mapper.write(0x2A, to: 0x9FFF) // bit 3 = 0
        #expect(mapper.read(from: 0x8000) == 0)
        mapper.write(0x54, to: 0xFFFF) // bit 4 = 0, 5th write targets $E000-$FFFF (PRG bank)

        // PRG bank 5 is now mapped at $8000, while mirroring/control/CHR were NOT modified
        #expect(mapper.read(from: 0x8000) == 5)
        #expect(mapper.read(from: 0xC000) == 7)
        #expect(mapper.mirroringMode == .horizontal)

        // Verify consecutive register write works immediately without manual reset
        Self.writeMMC1Register(mapper, value: 0x02, to: 0xE123)
        #expect(mapper.read(from: 0x8000) == 2)
    }

    @Test("Reset write (bit 7 set) clears shift register and locks PRG mode 3 while preserving mirroring and CHR mode")
    func testResetWritePreservesMirroringAndCHRMode() {
        let prg = Self.makeTaggedPRGROM(bankCount: 8)
        let chr = Self.makeTaggedCHRROM(bank4KBCount: 8)
        let mapper = NES.Cartridge.Mapper1(programMemory: prg, characterMemory: chr)

        // Set Control: 4KB CHR mode (bit 4 = 1), PRG mode 2 (bits 3..2 = 10 -> 0x08), single-screen upper (bits 1..0 = 01)
        // Value = 0b11001 = 0x19
        Self.writeMMC1Register(mapper, value: 0x19, to: 0x8000)
        Self.writeMMC1Register(mapper, value: 0x03, to: 0xA000) // chrBank0 = 3
        Self.writeMMC1Register(mapper, value: 0x06, to: 0xC000) // chrBank1 = 6
        Self.writeMMC1Register(mapper, value: 0x04, to: 0xE000) // prgBank = 4

        // Confirm pre-reset state: PRG mode 2 ($8000 = bank 0, $C000 = bank 4), 4KB CHR, singleScreenUpper
        #expect(mapper.mirroringMode == .singleScreenUpper)
        #expect(mapper.read(from: 0x8000) == 0)
        #expect(mapper.read(from: 0xC000) == 4)
        #expect(mapper.read(from: 0x0000) == 3)
        #expect(mapper.read(from: 0x1000) == 6)

        // Start a partial 4-write sequence, then abort on what would be the 5th write with bit 7 set (0x81)
        mapper.write(1, to: 0x8000)
        mapper.write(1, to: 0x8000)
        mapper.write(1, to: 0x8000)
        mapper.write(1, to: 0x8000)
        mapper.write(0x81, to: 0xE000) // Bit 7 set: reset! Bit 0 must NOT be shifted in or latched.

        // Control |= 0x0C -> PRG mode becomes 3 ($8000 = prgBank 4, $C000 = fixed last bank 7)
        #expect(mapper.read(from: 0x8000) == 4)
        #expect(mapper.read(from: 0xC000) == 7)
        // Mirroring and 4KB CHR mode MUST remain untouched!
        #expect(mapper.mirroringMode == .singleScreenUpper)
        #expect(mapper.read(from: 0x0000) == 3)
        #expect(mapper.read(from: 0x1000) == 6)

        // Shift register was cleared: a fresh 5-write sequence targeting PRG bank 2 must succeed cleanly
        Self.writeMMC1Register(mapper, value: 0x02, to: 0xE000)
        #expect(mapper.read(from: 0x8000) == 2)
    }

    @Test("Reset write from 32KB PRG mode 0 locks $C000-$FFFF to last bank")
    func testResetFrom32KBModeLocksLastBank() {
        let prg = Self.makeTaggedPRGROM(bankCount: 8)
        let mapper = NES.Cartridge.Mapper1(programMemory: prg, characterMemory: [])

        // Control: 8KB CHR (0), PRG mode 0 (00), vertical mirroring (10) -> 0x02
        Self.writeMMC1Register(mapper, value: 0x02, to: 0x8000)
        Self.writeMMC1Register(mapper, value: 0x02, to: 0xE000) // 32KB pair: banks 2 & 3
        #expect(mapper.read(from: 0x8000) == 2)
        #expect(mapper.read(from: 0xC000) == 3)

        // Reset write -> PRG mode 3: $8000 stays bank 2, $C000 locks to bank 7
        mapper.write(0x80, to: 0x8000)
        #expect(mapper.read(from: 0x8000) == 2)
        #expect(mapper.read(from: 0xC000) == 7)
        #expect(mapper.mirroringMode == .vertical)
    }

    @Test("Bit-7 reset write to any region resets shift register and sets PRG mode 3 while preserving all other registers")
    func testResetWriteInvariantsAcrossAllRegions() {
        let prg = Self.makeTaggedPRGROM(bankCount: 16)
        let chr = Self.makeTaggedCHRROM(bank4KBCount: 16)

        for resetAddress: UInt16 in [0xA000, 0xC000, 0xE000, 0xFFFF] {
            let mapper = NES.Cartridge.Mapper1(programMemory: prg, characterMemory: chr)

            // Seed PRG-RAM while enabled so we can verify prgRAMEnabled stays false across reset
            mapper.write(0xCC, to: 0x6000)
            #expect(mapper.read(from: 0x6000) == 0xCC)

            // Configure non-default state across every register:
            // Control = 0x19: 4KB CHR mode (1), PRG mode 2 (10), single-screen upper (01)
            Self.writeMMC1Register(mapper, value: 0x19, to: 0x8000)
            Self.writeMMC1Register(mapper, value: 0x05, to: 0xA000) // chrBank0 = 5
            Self.writeMMC1Register(mapper, value: 0x09, to: 0xC000) // chrBank1 = 9
            Self.writeMMC1Register(mapper, value: 0x16, to: 0xE000) // prgBank = 6, prgRAMEnabled = false

            // Confirm pre-reset state (PRG mode 2: $8000 = bank 0, $C000 = bank 6)
            #expect(mapper.read(from: 0x8000) == 0)
            #expect(mapper.read(from: 0xC000) == 6)
            #expect(mapper.read(from: 0x6000) == 0)

            // Partially fill shift register, then issue bit-7 reset write to the target region
            mapper.write(0x01, to: 0x8000)
            mapper.write(0x01, to: 0x8000)
            mapper.write(0x80, to: resetAddress)

            // 1. controlRegister |= 0x0C -> PRG mode 3 ($8000 = preserved prgBank 6, $C000 = last bank 15)
            #expect(mapper.read(from: 0x8000) == 6)
            #expect(mapper.read(from: 0xC000) == 15)

            // 2. chrBankMode (4KB), chrBank0 (5), chrBank1 (9), and mirroringMode (.singleScreenUpper) preserved
            #expect(mapper.mirroringMode == .singleScreenUpper)
            #expect(mapper.read(from: 0x0000) == 5)
            #expect(mapper.read(from: 0x1000) == 9)

            // 3. prgRAMEnabled (false) preserved: reads return 0, writes ignored
            #expect(mapper.read(from: 0x6000) == 0)
            mapper.write(0xEE, to: 0x6000)

            // 4. shiftRegister was cleared: a fresh 5-write sequence re-enables PRG-RAM and selects PRG bank 3
            Self.writeMMC1Register(mapper, value: 0x03, to: 0xE000)
            #expect(mapper.read(from: 0x8000) == 3)
            #expect(mapper.read(from: 0x6000) == 0xCC)
        }
    }

    // MARK: - Nametable Mirroring Control

    @Test("Control register bits 0..1 select all four MMC1 mirroring modes and affect PPU nametable mapping")
    func testMirroringModesAndPPUIntegration() {
        let prg = Self.makeTaggedPRGROM(bankCount: 2)
        let mapper = NES.Cartridge.Mapper1(programMemory: prg, characterMemory: [])
        let cartridge = NES.Cartridge(mapper: mapper)
        let ppuMMU = NES.PPU.MMU()
        ppuMMU.reset(cartridge: cartridge)

        // 0: single-screen lower ($2000, $2400, $2800, $2C00 all alias VRAM 0x000)
        Self.writeMMC1Register(mapper, value: 0x0C, to: 0x8000)
        #expect(mapper.mirroringMode == .singleScreenLower)
        #expect(ppuMMU.resolveNametableAddress(0x2005)?.address == 0x005)
        #expect(ppuMMU.resolveNametableAddress(0x2405)?.address == 0x005)
        #expect(ppuMMU.resolveNametableAddress(0x2805)?.address == 0x005)
        #expect(ppuMMU.resolveNametableAddress(0x2C05)?.address == 0x005)

        // 1: single-screen upper (all nametables alias VRAM 0x400)
        Self.writeMMC1Register(mapper, value: 0x0D, to: 0x9FFF)
        #expect(mapper.mirroringMode == .singleScreenUpper)
        #expect(ppuMMU.resolveNametableAddress(0x2005)?.address == 0x405)
        #expect(ppuMMU.resolveNametableAddress(0x2C05)?.address == 0x405)

        // 2: vertical ($2000/$2800 -> 0x000, $2400/$2C00 -> 0x400)
        Self.writeMMC1Register(mapper, value: 0x0E, to: 0x8555)
        #expect(mapper.mirroringMode == .vertical)
        #expect(ppuMMU.resolveNametableAddress(0x2005)?.address == 0x005)
        #expect(ppuMMU.resolveNametableAddress(0x2405)?.address == 0x405)
        #expect(ppuMMU.resolveNametableAddress(0x2805)?.address == 0x005)
        #expect(ppuMMU.resolveNametableAddress(0x2C05)?.address == 0x405)

        // 3: horizontal ($2000/$2400 -> 0x000, $2800/$2C00 -> 0x400)
        Self.writeMMC1Register(mapper, value: 0x0F, to: 0x9000)
        #expect(mapper.mirroringMode == .horizontal)
        #expect(ppuMMU.resolveNametableAddress(0x2005)?.address == 0x005)
        #expect(ppuMMU.resolveNametableAddress(0x2405)?.address == 0x005)
        #expect(ppuMMU.resolveNametableAddress(0x2805)?.address == 0x405)
        #expect(ppuMMU.resolveNametableAddress(0x2C05)?.address == 0x405)
    }

    // MARK: - PRG-ROM Banking Modes & Wrapping

    @Test("PRG modes 0 and 1 switch 32KB banks and ignore bit 0 of PRG bank register")
    func testPRGMode0And1() {
        let prg = Self.makeTaggedPRGROM(bankCount: 16) // 256KB
        let mapper = NES.Cartridge.Mapper1(programMemory: prg, characterMemory: [])

        for modeBits: UInt8 in [0x00, 0x04] { // PRG mode 0 and mode 1
            Self.writeMMC1Register(mapper, value: modeBits, to: 0x8000)

            for bankValue: UInt8 in 0..<16 {
                Self.writeMMC1Register(mapper, value: bankValue, to: 0xE000)
                let expectedLowBank = bankValue & 0x0E
                let expectedHighBank = expectedLowBank + 1

                #expect(mapper.read(from: 0x8000) == expectedLowBank)
                #expect(mapper.read(from: 0xBFFF) == (expectedLowBank ^ 0xA5))
                #expect(mapper.read(from: 0xC000) == expectedHighBank)
                #expect(mapper.read(from: 0xFFFF) == (expectedHighBank ^ 0xA5))
            }
        }
    }

    @Test("PRG mode 2 fixes first 16KB bank at $8000 and switches $C000")
    func testPRGMode2() {
        let prg = Self.makeTaggedPRGROM(bankCount: 16) // 256KB
        let mapper = NES.Cartridge.Mapper1(programMemory: prg, characterMemory: [])

        Self.writeMMC1Register(mapper, value: 0x08, to: 0x8000) // PRG mode 2

        for bank: UInt8 in 0..<16 {
            Self.writeMMC1Register(mapper, value: bank, to: 0xE000)
            #expect(mapper.read(from: 0x8000) == 0)
            #expect(mapper.read(from: 0xBFFF) == (0 ^ 0xA5))
            #expect(mapper.read(from: 0xC000) == bank)
            #expect(mapper.read(from: 0xFFFF) == (bank ^ 0xA5))
        }
    }

    @Test("PRG mode 3 switches $8000 and fixes last 16KB bank at $C000")
    func testPRGMode3() {
        let prg = Self.makeTaggedPRGROM(bankCount: 16) // 256KB
        let mapper = NES.Cartridge.Mapper1(programMemory: prg, characterMemory: [])

        Self.writeMMC1Register(mapper, value: 0x0C, to: 0x8000) // PRG mode 3

        for bank: UInt8 in 0..<16 {
            Self.writeMMC1Register(mapper, value: bank, to: 0xE000)
            #expect(mapper.read(from: 0x8000) == bank)
            #expect(mapper.read(from: 0xBFFF) == (bank ^ 0xA5))
            #expect(mapper.read(from: 0xC000) == 15)
            #expect(mapper.read(from: 0xFFFF) == (15 ^ 0xA5))
        }
    }

    @Test("PRG bank indices wrap safely for 16KB, 32KB, 64KB, and 128KB ROM sizes")
    func testPRGWrappingForVariousROMSizes() {
        for bankCount in [1, 2, 4, 8] {
            let prg = Self.makeTaggedPRGROM(bankCount: bankCount)
            let mapper = NES.Cartridge.Mapper1(programMemory: prg, characterMemory: [])

            // Mode 3 wrapping
            Self.writeMMC1Register(mapper, value: 0x0C, to: 0x8000)
            Self.writeMMC1Register(mapper, value: 13, to: 0xE000)
            #expect(mapper.read(from: 0x8000) == UInt8(13 % bankCount))
            #expect(mapper.read(from: 0xC000) == UInt8(bankCount - 1))

            // Mode 2 wrapping
            Self.writeMMC1Register(mapper, value: 0x08, to: 0x8000)
            Self.writeMMC1Register(mapper, value: 11, to: 0xE000)
            #expect(mapper.read(from: 0x8000) == 0)
            #expect(mapper.read(from: 0xC000) == UInt8(11 % bankCount))

            // Mode 0 (32KB) wrapping
            Self.writeMMC1Register(mapper, value: 0x00, to: 0x8000)
            Self.writeMMC1Register(mapper, value: 15, to: 0xE000) // 15 & 0x0E = 14
            #expect(mapper.read(from: 0x8000) == UInt8(14 % bankCount))
            #expect(mapper.read(from: 0xC000) == UInt8(15 % bankCount))
        }
    }

    // MARK: - SUROM (512KB PRG-ROM)

    @Test("SUROM 512KB PRG-ROM switches 256KB outer bank via CHR bank 0 bit 4 across all modes and keeps CHR-RAM writable")
    func testSUROM512KBOuterBankSwitching() {
        let prg = Self.makeTaggedPRGROM(bankCount: 32) // 512KB
        let mapper = NES.Cartridge.Mapper1(programMemory: prg, characterMemory: [])

        // Lower 256KB (chrBank0 bit 4 == 0)
        Self.writeMMC1Register(mapper, value: 0x00, to: 0xA000)

        // Mode 3: $8000 = bank 5, $C000 = bank 15 (last bank of lower 256KB)
        Self.writeMMC1Register(mapper, value: 0x0C, to: 0x8000)
        Self.writeMMC1Register(mapper, value: 0x05, to: 0xE000)
        #expect(mapper.read(from: 0x8000) == 5)
        #expect(mapper.read(from: 0xC000) == 15)

        // Upper 256KB (chrBank0 bit 4 == 1 -> 0x10)
        Self.writeMMC1Register(mapper, value: 0x10, to: 0xA000)

        // Mode 3: $8000 = bank 21 (16 + 5), $C000 = bank 31 (last bank of upper 256KB)
        #expect(mapper.read(from: 0x8000) == 21)
        #expect(mapper.read(from: 0xC000) == 31)

        // Mode 2: $8000 = bank 16 (first bank of upper 256KB), $C000 = bank 21
        Self.writeMMC1Register(mapper, value: 0x08, to: 0x8000)
        #expect(mapper.read(from: 0x8000) == 16)
        #expect(mapper.read(from: 0xC000) == 21)

        // Mode 0 (32KB): prgBank 5 -> banks 20 & 21
        Self.writeMMC1Register(mapper, value: 0x00, to: 0x8000)
        #expect(mapper.read(from: 0x8000) == 20)
        #expect(mapper.read(from: 0xC000) == 21)

        // CHR-RAM writes MUST still work via modulo wrapping even when chrBank0 bit 4 (0x10) is set!
        mapper.write(0xAB, to: 0x0123)
        mapper.write(0xCD, to: 0x1456)
        #expect(mapper.read(from: 0x0123) == 0xAB)
        #expect(mapper.read(from: 0x1456) == 0xCD)

        // Switch back to lower 256KB: same 8KB CHR-RAM contents remain visible
        Self.writeMMC1Register(mapper, value: 0x00, to: 0xA000)
        #expect(mapper.read(from: 0x0123) == 0xAB)
        #expect(mapper.read(from: 0x1456) == 0xCD)
        #expect(mapper.read(from: 0x8000) == 4)
        #expect(mapper.read(from: 0xC000) == 5)
    }

    @Test("Standard 256KB PRG-ROM does not treat CHR bank 0 bit 4 as PRG A18")
    func test256KBROMDoesNotUseSUROMOuterBit() {
        let prg = Self.makeTaggedPRGROM(bankCount: 16) // 256KB
        let chr = Self.makeTaggedCHRROM(bank4KBCount: 32) // 128KB
        let mapper = NES.Cartridge.Mapper1(programMemory: prg, characterMemory: chr)

        // Set chrBank0 = 0x12 (bit 4 set -> selects CHR 8KB bank starting at 4KB bank 18)
        Self.writeMMC1Register(mapper, value: 0x12, to: 0xA000)
        Self.writeMMC1Register(mapper, value: 0x03, to: 0xE000)

        #expect(mapper.read(from: 0x8000) == 3)
        #expect(mapper.read(from: 0xC000) == 15)
        #expect(mapper.read(from: 0x0000) == 18)
        #expect(mapper.read(from: 0x1000) == 19)
    }

    // MARK: - CHR Banking (8KB & 4KB Modes, CHR-ROM & CHR-RAM)

    @Test("CHR mode 0 (control bit 4 clear) switches 8KB banks, ignores chrBank0 bit 0, and ignores chrBank1")
    func testCHR8KBMode() {
        let prg = Self.makeTaggedPRGROM(bankCount: 2)
        let chr = Self.makeTaggedCHRROM(bank4KBCount: 16) // 64KB (16 × 4KB = 8 × 8KB)
        let mapper = NES.Cartridge.Mapper1(programMemory: prg, characterMemory: chr)

        // Control bit 4 = 0 -> 8KB mode
        Self.writeMMC1Register(mapper, value: 0x0C, to: 0x8000)
        // Set chrBank1 to something distinct; it must be ignored in 8KB mode
        Self.writeMMC1Register(mapper, value: 0x0F, to: 0xC000)

        // Even and odd chrBank0 values select the same 8KB-aligned pair
        Self.writeMMC1Register(mapper, value: 0x04, to: 0xA000)
        #expect(mapper.read(from: 0x0000) == 4)
        #expect(mapper.read(from: 0x0FFF) == (4 ^ 0xC3))
        #expect(mapper.read(from: 0x1000) == 5)
        #expect(mapper.read(from: 0x1FFF) == (5 ^ 0xC3))

        Self.writeMMC1Register(mapper, value: 0x05, to: 0xA000) // bit 0 ignored
        #expect(mapper.read(from: 0x0000) == 4)
        #expect(mapper.read(from: 0x1000) == 5)

        // Wrapping when chrBank0 exceeds CHR-ROM bank count (20 % 16 = 4)
        Self.writeMMC1Register(mapper, value: 21, to: 0xA000) // 21 & 0x1E = 20 -> 4
        #expect(mapper.read(from: 0x0000) == 4)
        #expect(mapper.read(from: 0x1000) == 5)
    }

    @Test("CHR mode 1 (control bit 4 set) independently switches two 4KB banks")
    func testCHR4KBMode() {
        let prg = Self.makeTaggedPRGROM(bankCount: 2)
        let chr = Self.makeTaggedCHRROM(bank4KBCount: 16) // 64KB
        let mapper = NES.Cartridge.Mapper1(programMemory: prg, characterMemory: chr)

        // Control bit 4 = 1 -> 4KB mode (0x1C)
        Self.writeMMC1Register(mapper, value: 0x1C, to: 0x8000)

        // Select odd bank for $0000-$0FFF and another bank for $1000-$1FFF
        Self.writeMMC1Register(mapper, value: 0x07, to: 0xA000)
        Self.writeMMC1Register(mapper, value: 0x02, to: 0xC000)

        #expect(mapper.read(from: 0x0000) == 7)
        #expect(mapper.read(from: 0x0FFF) == (7 ^ 0xC3))
        #expect(mapper.read(from: 0x1000) == 2)
        #expect(mapper.read(from: 0x1FFF) == (2 ^ 0xC3))

        // Wrapping beyond 16 banks: 19 % 16 = 3, 29 % 16 = 13
        Self.writeMMC1Register(mapper, value: 19, to: 0xA000)
        Self.writeMMC1Register(mapper, value: 29, to: 0xC000)
        #expect(mapper.read(from: 0x0000) == 3)
        #expect(mapper.read(from: 0x1000) == 13)
    }

    @Test("CHR-RAM supports 4KB banking and modulo wrapping on both reads and writes")
    func testCHRRAM4KBBankingAndWriteWrapping() {
        let prg = Self.makeTaggedPRGROM(bankCount: 2)
        let mapper = NES.Cartridge.Mapper1(programMemory: prg, characterMemory: [])

        // Enable 4KB CHR mode
        Self.writeMMC1Register(mapper, value: 0x1C, to: 0x8000)

        // Swap the two 4KB halves of 8KB CHR-RAM using high wrapped indices:
        // chrBank0 = 3 (3 % 2 = 1 -> second 4KB half), chrBank1 = 4 (4 % 2 = 0 -> first 4KB half)
        Self.writeMMC1Register(mapper, value: 0x03, to: 0xA000)
        Self.writeMMC1Register(mapper, value: 0x04, to: 0xC000)

        mapper.write(0x11, to: 0x0010) // lands in physical 4KB bank 1 (offset 0x1010)
        mapper.write(0x22, to: 0x1010) // lands in physical 4KB bank 0 (offset 0x0010)
        #expect(mapper.read(from: 0x0010) == 0x11)
        #expect(mapper.read(from: 0x1010) == 0x22)

        // Switch to 8KB mode (chrBank0 = 0): physical layout is bank 0 at $0000, bank 1 at $1000
        Self.writeMMC1Register(mapper, value: 0x0C, to: 0x8000)
        Self.writeMMC1Register(mapper, value: 0x00, to: 0xA000)
        #expect(mapper.read(from: 0x0010) == 0x22)
        #expect(mapper.read(from: 0x1010) == 0x11)
    }

    // MARK: - PRG-RAM Enable / Disable

    @Test("PRG bank bit 4 disables and re-enables $6000-$7FFF PRG-RAM without losing data")
    func testPRGRAMEnableDisable() {
        let prg = Self.makeTaggedPRGROM(bankCount: 4)
        let mapper = NES.Cartridge.Mapper1(programMemory: prg, characterMemory: [])

        // Write while enabled (power-up default)
        mapper.write(0x55, to: 0x6000)
        mapper.write(0xAA, to: 0x7FFF)
        #expect(mapper.read(from: 0x6000) == 0x55)
        #expect(mapper.read(from: 0x7FFF) == 0xAA)

        // Disable PRG-RAM (bit 4 = 1) while selecting PRG bank 2 (0x12)
        Self.writeMMC1Register(mapper, value: 0x12, to: 0xE000)
        #expect(mapper.read(from: 0x8000) == 2) // PRG bank updated simultaneously
        #expect(mapper.read(from: 0x6000) == 0)
        #expect(mapper.read(from: 0x7FFF) == 0)

        // Writes while disabled must be ignored
        mapper.write(0xFF, to: 0x6000)
        mapper.write(0xEE, to: 0x7FFF)

        // Re-enable PRG-RAM (bit 4 = 0) while selecting PRG bank 1 (0x01)
        Self.writeMMC1Register(mapper, value: 0x01, to: 0xE000)
        #expect(mapper.read(from: 0x8000) == 1)
        #expect(mapper.read(from: 0x6000) == 0x55)
        #expect(mapper.read(from: 0x7FFF) == 0xAA)
    }

    // MARK: - Defensive Safety Edge Cases

    @Test("Empty and undersized PRG/CHR buffers and unmapped addresses never crash")
    func testDefensiveSmallAndEmptyBuffers() {
        let emptyMapper = NES.Cartridge.Mapper1(programMemory: [], characterMemory: [])
        #expect(emptyMapper.read(from: 0x8000) == 0)
        #expect(emptyMapper.read(from: 0xC000) == 0)
        #expect(emptyMapper.read(from: 0x5000) == 0)
        emptyMapper.write(0x12, to: 0x5000)
        #expect(emptyMapper.read(from: 0x5000) == 0)

        let tinyPRG: [UInt8] = [0x10, 0x20, 0x30, 0x40]
        let tinyCHR: [UInt8] = [0xA0, 0xB0]
        let tinyMapper = NES.Cartridge.Mapper1(programMemory: tinyPRG, characterMemory: tinyCHR)
        #expect(tinyMapper.hasCHRRAM == false)
        // Mode 3, mode 2, and mode 0 must all wrap cleanly without negative index or div-by-zero
        #expect(tinyMapper.read(from: 0x8000) == 0x10)
        #expect(tinyMapper.read(from: 0xC001) == 0x20)
        #expect(tinyMapper.read(from: 0x0001) == 0xB0)
        Self.writeMMC1Register(tinyMapper, value: 0x00, to: 0x8000)
        #expect(tinyMapper.read(from: 0x8002) == 0x30)
    }

    // MARK: - iNES Header Parsing & Mapper Dispatch

    @Test("iNES header dispatches Mapper 0 and Mapper 1 with correct mirroring and CHR-RAM state")
    func testINESDispatchMapper0And1() throws {
        let rom0 = Self.makeINESImage(mapper: 0, prgBanks16KB: 1, chrBanks8KB: 1, verticalMirroring: true)
        let cart0 = try NES.Cartridge(bytes: rom0)
        #expect(cart0.mapper is NES.Cartridge.Mapper0)
        #expect(cart0.mapper.mirroringMode == .vertical)
        #expect(cart0.mapper.hasCHRRAM == false)

        let rom1CHRRAM = Self.makeINESImage(mapper: 1, prgBanks16KB: 4, chrBanks8KB: 0, verticalMirroring: false)
        let cart1 = try NES.Cartridge(bytes: rom1CHRRAM)
        #expect(cart1.mapper is NES.Cartridge.Mapper1)
        #expect(cart1.mapper.mirroringMode == .horizontal)
        #expect(cart1.mapper.hasCHRRAM == true)
        #expect(cart1.read(from: 0x8000) == 0)
        #expect(cart1.read(from: 0xC000) == 3)

        let rom1CHRROM = Self.makeINESImage(mapper: 1, prgBanks16KB: 2, chrBanks8KB: 1, fourScreen: true)
        let cart1ROM = try NES.Cartridge(bytes: rom1CHRROM)
        #expect(cart1ROM.mapper is NES.Cartridge.Mapper1)
        #expect(cart1ROM.mapper.mirroringMode == .fourScreen)
        #expect(cart1ROM.mapper.hasCHRRAM == false)
    }

    @Test("iNES parser skips 512-byte trainer before reading PRG and CHR")
    func testINESTrainerIsSkipped() throws {
        let trainer = [UInt8](repeating: 0xEE, count: 512)
        var prg = Self.makeTaggedPRGROM(bankCount: 2)
        prg[0] = 0x42
        prg[0x4000] = 0x77
        var chr = Self.makeTaggedCHRROM(bank4KBCount: 2)
        chr[0] = 0x99

        let rom = Self.makeINESImage(
            mapper: 1,
            prgBanks16KB: 2,
            chrBanks8KB: 1,
            trainer: trainer,
            prgData: prg,
            chrData: chr
        )
        let cartridge = try NES.Cartridge(bytes: rom)
        #expect(cartridge.mapper is NES.Cartridge.Mapper1)
        #expect(cartridge.read(from: 0x8000) == 0x42)
        #expect(cartridge.read(from: 0xC000) == 0x77)
        #expect(cartridge.read(from: 0x0000) == 0x99)
    }

    @Test("iNES parser accepts trailing metadata bytes beyond PRG+CHR")
    func testINESTrailingBytesAccepted() throws {
        var rom = Self.makeINESImage(mapper: 1, prgBanks16KB: 2, chrBanks8KB: 1)
        rom.append(contentsOf: [0xDE, 0xAD, 0xBE, 0xEF])

        let cartridge = try NES.Cartridge(bytes: rom)
        #expect(cartridge.mapper is NES.Cartridge.Mapper1)
        #expect(cartridge.mapper.prgROM.count == 2 * 0x4000)
        #expect(cartridge.mapper.chrROM.count == 1 * 0x2000)
    }

    @Test("iNES parser throws unsupportedMapper for clean iNES 1.0 and NES 2.0 unsupported mapper IDs")
    func testINESUnsupportedMapperIDs() {
        // Clean iNES 1.0 lower nibble: Mapper 4 (MMC3)
        let rom4 = Self.makeINESImage(mapper: 4, prgBanks16KB: 2, chrBanks8KB: 1)
        #expect(throws: NESError.cartridge(.unsupportedMapper(4))) {
            _ = try NES.Cartridge(bytes: rom4)
        }

        // Clean iNES 1.0 upper + lower nibble: Mapper 66 (GxROM)
        let rom66 = Self.makeINESImage(mapper: 66, prgBanks16KB: 2, chrBanks8KB: 1)
        #expect(throws: NESError.cartridge(.unsupportedMapper(66))) {
            _ = try NES.Cartridge(bytes: rom66)
        }

        // NES 2.0 12-bit mapper ID: Mapper 257 (0x101)
        let rom257 = Self.makeINESImage(mapper: 257, prgBanks16KB: 2, chrBanks8KB: 1, isNES2: true)
        #expect(throws: NESError.cartridge(.unsupportedMapper(257))) {
            _ = try NES.Cartridge(bytes: rom257)
        }

        // NES 2.0 max 12-bit mapper ID: Mapper 4095 (0xFFF)
        let rom4095 = Self.makeINESImage(mapper: 4095, prgBanks16KB: 1, chrBanks8KB: 0, isNES2: true)
        #expect(throws: NESError.cartridge(.unsupportedMapper(4095))) {
            _ = try NES.Cartridge(bytes: rom4095)
        }
    }

    @Test("NES 2.0 header dispatches Mapper 1 and handles extended size fields safely")
    func testNES2HeaderMapper1() throws {
        let rom = Self.makeINESImage(mapper: 1, prgBanks16KB: 2, chrBanks8KB: 1, isNES2: true)
        let cartridge = try NES.Cartridge(bytes: rom)
        #expect(cartridge.mapper is NES.Cartridge.Mapper1)
        #expect(cartridge.read(from: 0x8000) == 0)
        #expect(cartridge.read(from: 0xC000) == 1)

        // Overflowing NES 2.0 exponent-multiplier PRG size must throw invalidHeader instead of trapping
        var badNES2 = Self.makeINESImage(mapper: 1, prgBanks16KB: 0xFF, chrBanks8KB: 0, isNES2: true, prgData: [], chrData: [])
        badNES2[9] = 0x0F // Exponent-multiplier with E = 63
        #expect {
            _ = try NES.Cartridge(bytes: badNES2)
        } throws: { error in
            guard case NESError.cartridge(.invalidHeader) = error else { return false }
            return true
        }
    }

    @Test("Dirty DiskDude! iNES 1.0 header ignores byte 7 garbage and decodes lower mapper nibble")
    func testDirtyDiskDudeHeader() throws {
        var rom = Self.makeINESImage(mapper: 1, prgBanks16KB: 2, chrBanks8KB: 1)
        // Overwrite bytes 7..15 with "DiskDude!" ASCII signature
        let signature: [UInt8] = Array("DiskDude!".utf8)
        for (i, byte) in signature.enumerated() {
            rom[7 + i] = byte
        }

        let cartridge = try NES.Cartridge(bytes: rom)
        #expect(cartridge.mapper is NES.Cartridge.Mapper1)

        // Also test dirty bytes 12..15 when (flags7 & 0x0C) == 0x00 (e.g. byte 7 = 0x40, byte 12 = 0x41)
        var dirtyTailROM = Self.makeINESImage(mapper: 1, prgBanks16KB: 2, chrBanks8KB: 0)
        dirtyTailROM[7] = 0x40
        dirtyTailROM[12] = 0x41
        let dirtyTailCart = try NES.Cartridge(bytes: dirtyTailROM)
        #expect(dirtyTailCart.mapper is NES.Cartridge.Mapper1)
    }

    @Test("Dirty iNES 1.0 header whose byte 7 matches NES 2.0 signature (e.g. HongKong!) falls back to archaic iNES 1.0")
    func testDirtyHongKongHeaderDoesNotFalsePositiveNES2() throws {
        var rom = Self.makeINESImage(mapper: 1, prgBanks16KB: 2, chrBanks8KB: 1)
        // "HongKong!" in bytes 7..15: byte 7 = 'H' (0x48), so (flags7 & 0x0C) == 0x08!
        let signature: [UInt8] = Array("HongKong!".utf8)
        for (i, byte) in signature.enumerated() {
            rom[7 + i] = byte
        }
        #expect((rom[7] & 0x0C) == 0x08)

        let cartridge = try NES.Cartridge(bytes: rom)
        #expect(cartridge.mapper is NES.Cartridge.Mapper1)
        #expect(cartridge.read(from: 0x8000) == 0)
        #expect(cartridge.read(from: 0xC000) == 1)
    }

    // MARK: - Full NES CPU + PPU End-to-End Integration

    @Test("Full NES execution runs 6502 MMC1 serial bank switching, PRG-RAM gating, CHR switching, and mirroring")
    func testEndToEndNESExecutionWithMapper1() throws {
        // 4 × 16KB PRG banks (64KB): banks 0..2 carry distinct markers at $8000; bank 3 holds 6502 code at $C000.
        var prg = [UInt8](repeating: 0, count: 4 * 0x4000)
        prg[0 * 0x4000] = 0x10 // Bank 0 @ $8000
        prg[1 * 0x4000] = 0x21 // Bank 1 @ $8000
        prg[2 * 0x4000] = 0x32 // Bank 2 @ $8000

        // 2 × 8KB CHR banks (4 × 4KB banks) with distinct markers at offset 0 of each 4KB bank
        var chr = [UInt8](repeating: 0, count: 4 * 0x1000)
        chr[0 * 0x1000] = 0xA0
        chr[1 * 0x1000] = 0xB1
        chr[2 * 0x1000] = 0xC2
        chr[3 * 0x1000] = 0xD3

        // Assemble 6502 program at $C000 (bank 3, offset 0)
        var code: [UInt8] = []
        func emitLDAImm(_ value: UInt8) { code += [0xA9, value] }
        func emitLDAAbs(_ addr: UInt16) { code += [0xAD, UInt8(addr & 0xFF), UInt8(addr >> 8)] }
        func emitSTAZP(_ zp: UInt8) { code += [0x85, zp] }
        func emitSTAAbs(_ addr: UInt16) { code += [0x8D, UInt8(addr & 0xFF), UInt8(addr >> 8)] }
        func emitLSRA() { code.append(0x4A) }
        func emitMMC1SerialWrite(value: UInt8, to addr: UInt16) {
            emitLDAImm(value)
            for step in 0..<5 {
                emitSTAAbs(addr)
                if step < 4 { emitLSRA() }
            }
        }

        // 1. Read power-up bank 0 at $8000 -> RAM $10
        emitLDAAbs(0x8000)
        emitSTAZP(0x10)

        // 2. Reset MMC1 shift register via bit-7 write
        emitLDAImm(0x80)
        emitSTAAbs(0x8000)

        // 3. Control = 0x1E (4KB CHR mode = 1, PRG mode 3 = 11, vertical mirroring = 10)
        emitMMC1SerialWrite(value: 0x1E, to: 0x8000)

        // 4. CHR bank 0 = 3 ($0000 -> 0xD3), CHR bank 1 = 1 ($1000 -> 0xB1)
        emitMMC1SerialWrite(value: 0x03, to: 0xA000)
        emitMMC1SerialWrite(value: 0x01, to: 0xC000)

        // 5. Write 0x5A to PRG-RAM $6000 and read it back -> RAM $11
        emitLDAImm(0x5A)
        emitSTAAbs(0x6000)
        emitLDAAbs(0x6000)
        emitSTAZP(0x11)

        // 6. Select PRG bank 2 AND disable PRG-RAM (0x12)
        emitMMC1SerialWrite(value: 0x12, to: 0xE000)
        emitLDAAbs(0x8000) // Should read 0x32 (bank 2) -> RAM $12
        emitSTAZP(0x12)
        emitLDAAbs(0x6000) // Disabled PRG-RAM -> 0x00 -> RAM $13
        emitSTAZP(0x13)
        emitLDAImm(0xFF)   // Attempted write while disabled must be ignored
        emitSTAAbs(0x6000)

        // 7. Select PRG bank 1 AND re-enable PRG-RAM (0x01)
        emitMMC1SerialWrite(value: 0x01, to: 0xE000)
        emitLDAAbs(0x8000) // Should read 0x21 (bank 1) -> RAM $14
        emitSTAZP(0x14)
        emitLDAAbs(0x6000) // Re-enabled PRG-RAM still holds 0x5A -> RAM $15
        emitSTAZP(0x15)

        // 8. Write 0x77 to PPU nametable $2005 through PPUADDR ($2006) / PPUDATA ($2007)
        emitLDAAbs(0x2002) // Reset PPU address latch
        emitLDAImm(0x20)
        emitSTAAbs(0x2006)
        emitLDAImm(0x05)
        emitSTAAbs(0x2006)
        emitLDAImm(0x77)
        emitSTAAbs(0x2007)

        // 9. Mark completion in RAM $FF and spin
        emitLDAImm(0xAA)
        emitSTAZP(0xFF)
        let loopAddr = UInt16(0xC000 + code.count)
        code += [0x4C, UInt8(loopAddr & 0xFF), UInt8(loopAddr >> 8)] // JMP loopAddr

        let bank3Base = 3 * 0x4000
        for (offset, byte) in code.enumerated() {
            prg[bank3Base + offset] = byte
        }
        // Reset vector at $FFFC/$FFFD -> $C000
        prg[bank3Base + 0x3FFC] = 0x00
        prg[bank3Base + 0x3FFD] = 0xC0

        // Package as iNES Mapper 1 ROM (starting with horizontal mirroring) and boot NES
        let rom = Self.makeINESImage(
            mapper: 1,
            prgBanks16KB: 4,
            chrBanks8KB: 2,
            verticalMirroring: false,
            prgData: prg,
            chrData: chr
        )
        let cartridge = try NES.Cartridge(bytes: rom)
        let nes = NES(cartridge: cartridge)

        var completed = false
        for _ in 0..<250 {
            nes.stepInstruction()
            if nes.cpu.memoryManager.read(from: 0x00FF) == 0xAA {
                completed = true
                break
            }
        }
        #expect(completed, "6502 MMC1 test program should finish within 250 instructions")

        // Verify CPU RAM results
        #expect(nes.cpu.memoryManager.read(from: 0x0010) == 0x10) // Power-up PRG bank 0
        #expect(nes.cpu.memoryManager.read(from: 0x0011) == 0x5A) // PRG-RAM enabled write/read
        #expect(nes.cpu.memoryManager.read(from: 0x0012) == 0x32) // Switched to PRG bank 2
        #expect(nes.cpu.memoryManager.read(from: 0x0013) == 0x00) // PRG-RAM disabled returns 0
        #expect(nes.cpu.memoryManager.read(from: 0x0014) == 0x21) // Switched to PRG bank 1
        #expect(nes.cpu.memoryManager.read(from: 0x0015) == 0x5A) // PRG-RAM re-enabled preserves 0x5A

        // Verify PPU nametable vertical mirroring and CHR pattern table banking end-to-end
        #expect(cartridge.mapper.mirroringMode == .vertical)
        #expect(nes.ppu.memoryManager.read(from: 0x2005) == 0x77)
        #expect(nes.ppu.memoryManager.read(from: 0x2805) == 0x77) // Vertical mirror of $2005
        #expect(nes.ppu.memoryManager.read(from: 0x2405) == 0x00) // Distinct nametable
        #expect(nes.ppu.memoryManager.read(from: 0x0000) == 0xD3) // 4KB CHR bank 3
        #expect(nes.ppu.memoryManager.read(from: 0x1000) == 0xB1) // 4KB CHR bank 1
    }

    @Test("Truncated and malformed iNES ROMs throw invalidHeader without crashing")
    func testTruncatedAndInvalidROMs() {
        // Empty and short buffers (< 16 bytes)
        for shortBytes in [[], [0x4E, 0x45, 0x53, 0x1A], [UInt8](repeating: 0, count: 15)] {
            #expect(throws: NESError.cartridge(.invalidHeader(shortBytes))) {
                _ = try NES.Cartridge(bytes: shortBytes)
            }
        }

        // Wrong magic bytes
        var badMagic = Self.makeINESImage(mapper: 0, prgBanks16KB: 1, chrBanks8KB: 0)
        badMagic[3] = 0x00
        #expect(throws: NESError.cartridge(.invalidHeader(Array(badMagic[0..<16])))) {
            _ = try NES.Cartridge(bytes: badMagic)
        }

        // Zero PRG banks
        let zeroPRG = Self.makeINESImage(mapper: 0, prgBanks16KB: 0, chrBanks8KB: 0, prgData: [], chrData: [])
        #expect(throws: NESError.cartridge(.invalidHeader(Array(zeroPRG[0..<16])))) {
            _ = try NES.Cartridge(bytes: zeroPRG)
        }

        // Truncated PRG-ROM
        let fullPRG = Self.makeINESImage(mapper: 1, prgBanks16KB: 2, chrBanks8KB: 0)
        let truncatedPRG = Array(fullPRG.dropLast(1))
        #expect(throws: NESError.cartridge(.invalidHeader(Array(truncatedPRG[0..<16])))) {
            _ = try NES.Cartridge(bytes: truncatedPRG)
        }

        // Truncated CHR-ROM
        let fullCHR = Self.makeINESImage(mapper: 1, prgBanks16KB: 1, chrBanks8KB: 1)
        let truncatedCHR = Array(fullCHR.dropLast(100))
        #expect(throws: NESError.cartridge(.invalidHeader(Array(truncatedCHR[0..<16])))) {
            _ = try NES.Cartridge(bytes: truncatedCHR)
        }

        // Trainer bit set, but file lacks the 512 trainer bytes
        var missingTrainer = Self.makeINESImage(mapper: 1, prgBanks16KB: 1, chrBanks8KB: 0)
        missingTrainer[6] |= 0x04
        #expect(throws: NESError.cartridge(.invalidHeader(Array(missingTrainer[0..<16])))) {
            _ = try NES.Cartridge(bytes: missingTrainer)
        }
    }
}
