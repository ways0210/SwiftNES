@testable import SwiftNES
import Testing

@Suite("Mapper 3 (CNROM) Tests")
struct Mapper3Tests {
    private static let prg16KB = 0x4000
    private static let prg32KB = 0x8000
    private static let chrBankSize = 0x2000

    /// Builds a PRG-ROM filled with deterministic non-trivial bytes so address
    /// aliasing or mirroring mistakes are caught immediately.
    private func makePRG(size: Int, markerOffset: UInt8 = 0) -> [UInt8] {
        var data = [UInt8](repeating: 0, count: size)
        for index in 0..<size {
            let page = UInt8((index >> 8) & 0xFF)
            let low = UInt8(index & 0xFF)
            data[index] = page ^ low ^ markerOffset
        }
        return data
    }

    /// Builds a CHR-ROM with `bankCount` distinct 8KB banks.
    /// Every byte encodes its bank index and position within the 8KB bank.
    private func makeCHR(bankCount: Int) -> [UInt8] {
        var data = [UInt8](repeating: 0, count: bankCount * Self.chrBankSize)
        for bank in 0..<bankCount {
            let bankBase = bank * Self.chrBankSize
            let bankTag = UInt8(bank & 0xFF)
            for offset in 0..<Self.chrBankSize {
                let hi = UInt8((offset >> 8) & 0x1F)
                let lo = UInt8(offset & 0xFF)
                data[bankBase + offset] = bankTag &+ (hi ^ lo)
            }
            // Place unambiguous sentinel values at key boundaries of each bank.
            data[bankBase + 0x0000] = bankTag
            data[bankBase + 0x0FFF] = bankTag ^ 0x55
            data[bankBase + 0x1000] = bankTag ^ 0xAA
            data[bankBase + 0x1FFF] = ~bankTag
        }
        return data
    }

    // MARK: - Type Identity, Defaults & Power-Up State

    @Test("CNROM typealias resolves to Mapper3 and initializes with expected defaults")
    func testTypealiasAndPowerUpDefaults() {
        #expect(NES.Cartridge.CNROM.self == NES.Cartridge.Mapper3.self)

        let prg = makePRG(size: Self.prg16KB)
        let chr = makeCHR(bankCount: 4)
        let mapper = NES.Cartridge.CNROM(programMemory: prg, characterMemory: chr)

        #expect(mapper.prgStart == 0x8000)
        #expect(mapper.prgEnd == 0xFFFF)
        #expect(mapper.prgSize == 0x8000)
        #expect(mapper.mirroringMode == .horizontal)
        #expect(mapper.hasCHRRAM == false)
        #expect(mapper.chrBank == 0)

        // Power-up defaults to CHR bank 0 across both pattern tables ($0000-$1FFF).
        #expect(mapper.read(from: 0x0000) == 0x00)
        #expect(mapper.read(from: 0x0FFF) == 0x55)
        #expect(mapper.read(from: 0x1000) == 0xAA)
        #expect(mapper.read(from: 0x1FFF) == 0xFF)
    }

    @Test("Mirroring mode is fixed from cartridge header and unaffected by bank writes")
    func testFixedMirroringMode() {
        let modes: [NametableMirroring] = [
            .horizontal,
            .vertical,
            .singleScreenLower,
            .singleScreenUpper,
            .fourScreen
        ]

        for mode in modes {
            let mapper = NES.Cartridge.Mapper3(
                programMemory: makePRG(size: Self.prg16KB),
                characterMemory: makeCHR(bankCount: 4),
                mirroringMode: mode
            )

            #expect(mapper.mirroringMode == mode)

            // Writing to bank-select registers must never alter mirroring.
            for value: UInt8 in [0x00, 0x01, 0x02, 0x03, 0x80, 0xFF] {
                mapper.write(value, to: 0x8000)
                mapper.write(value, to: 0xFFFF)
                #expect(mapper.mirroringMode == mode)
            }
        }
    }

    // MARK: - PRG-ROM Mapping

    @Test("16KB PRG-ROM is mirrored identically across $8000-$BFFF and $C000-$FFFF")
    func test16KBPRGMirroring() {
        var prg = makePRG(size: Self.prg16KB, markerOffset: 0x3C)
        prg[0x0000] = 0x11
        prg[0x1234] = 0x22
        prg[0x3FFC] = 0x00 // Reset vector low
        prg[0x3FFD] = 0x80 // Reset vector high
        prg[0x3FFF] = 0x99

        let mapper = NES.Cartridge.Mapper3(
            programMemory: prg,
            characterMemory: makeCHR(bankCount: 4)
        )

        #expect(mapper.read(from: 0x8000) == 0x11)
        #expect(mapper.read(from: 0xC000) == 0x11)

        #expect(mapper.read(from: 0x9234) == 0x22)
        #expect(mapper.read(from: 0xD234) == 0x22)

        #expect(mapper.read(from: 0xBFFC) == 0x00)
        #expect(mapper.read(from: 0xFFFC) == 0x00)
        #expect(mapper.read(from: 0xBFFD) == 0x80)
        #expect(mapper.read(from: 0xFFFD) == 0x80)

        #expect(mapper.read(from: 0xBFFF) == 0x99)
        #expect(mapper.read(from: 0xFFFF) == 0x99)

        // Spot-check mirroring across the entire 16KB range.
        for offset in stride(from: 0, to: Self.prg16KB, by: 97) {
            let lower = mapper.read(from: 0x8000 + UInt16(offset))
            let upper = mapper.read(from: 0xC000 + UInt16(offset))
            #expect(lower == prg[offset])
            #expect(upper == prg[offset])
        }
    }

    @Test("32KB PRG-ROM maps flat across $8000-$FFFF without mirroring")
    func test32KBPRGMapping() {
        var prg = makePRG(size: Self.prg32KB, markerOffset: 0x7A)
        prg[0x0000] = 0xA1
        prg[0x3FFF] = 0xA2
        prg[0x4000] = 0xB1
        prg[0x7FFF] = 0xB2

        let mapper = NES.Cartridge.Mapper3(
            programMemory: prg,
            characterMemory: makeCHR(bankCount: 4)
        )

        #expect(mapper.read(from: 0x8000) == 0xA1)
        #expect(mapper.read(from: 0xBFFF) == 0xA2)
        #expect(mapper.read(from: 0xC000) == 0xB1)
        #expect(mapper.read(from: 0xFFFF) == 0xB2)

        for offset in stride(from: 0, to: Self.prg32KB, by: 131) {
            #expect(mapper.read(from: 0x8000 + UInt16(offset)) == prg[offset])
        }
    }

    @Test("PRG-ROM is read-only and remains fixed during CHR bank switches")
    func testPRGImmutableAcrossBankSwitches() {
        let prg = makePRG(size: Self.prg32KB, markerOffset: 0x19)
        let mapper = NES.Cartridge.Mapper3(
            programMemory: prg,
            characterMemory: makeCHR(bankCount: 4)
        )

        let expected8000 = prg[0x0000]
        let expectedC000 = prg[0x4000]
        let expectedFFFF = prg[0x7FFF]

        mapper.write(0x01, to: 0x8000)
        mapper.write(0x02, to: 0xC000)
        mapper.write(0x03, to: 0xFFFF)

        #expect(mapper.read(from: 0x8000) == expected8000)
        #expect(mapper.read(from: 0xC000) == expectedC000)
        #expect(mapper.read(from: 0xFFFF) == expectedFFFF)
    }

    @Test("Empty and non-standard PRG-ROM sizes never trap")
    func testEmptyAndNonStandardPRGSizes() {
        // Empty PRG-ROM
        let emptyMapper = NES.Cartridge.Mapper3(
            programMemory: [],
            characterMemory: makeCHR(bankCount: 4)
        )
        #expect(emptyMapper.read(from: 0x8000) == 0)
        #expect(emptyMapper.read(from: 0xBFFF) == 0)
        #expect(emptyMapper.read(from: 0xC000) == 0)
        #expect(emptyMapper.read(from: 0xFFFF) == 0)

        // Bank switching still works safely when PRG-ROM is empty.
        emptyMapper.write(0x02, to: 0x8000)
        #expect(emptyMapper.read(from: 0x0000) == 0x02)

        // Tiny PRG-ROM (< 16KB) wraps safely without crashing.
        let tinyPRG: [UInt8] = [0xDE, 0xAD, 0xBE, 0xEF]
        let tinyMapper = NES.Cartridge.Mapper3(
            programMemory: tinyPRG,
            characterMemory: makeCHR(bankCount: 2)
        )
        #expect(tinyMapper.read(from: 0x8000) == 0xDE)
        #expect(tinyMapper.read(from: 0x8001) == 0xAD)
        #expect(tinyMapper.read(from: 0x8004) == 0xDE)
        #expect(tinyMapper.read(from: 0xFFFF) == 0xEF)

        // Oversized PRG-ROM (> 32KB) safely accesses the first 32KB window.
        let oversizedPRG = makePRG(size: 0x10000)
        let oversizedMapper = NES.Cartridge.Mapper3(
            programMemory: oversizedPRG,
            characterMemory: makeCHR(bankCount: 2)
        )
        #expect(oversizedMapper.read(from: 0x8000) == oversizedPRG[0x0000])
        #expect(oversizedMapper.read(from: 0xFFFF) == oversizedPRG[0x7FFF])
    }

    // MARK: - CHR-ROM Bank Switching

    @Test("Standard 32KB (4-bank) CNROM switches entire 8KB CHR window ($0000-$1FFF)")
    func testStandard4BankCHRSwitching() {
        let chr = makeCHR(bankCount: 4)
        let mapper = NES.Cartridge.Mapper3(
            programMemory: makePRG(size: Self.prg32KB),
            characterMemory: chr
        )

        for bank in 0..<4 {
            mapper.write(UInt8(bank), to: 0x8000)
            let tag = UInt8(bank)
            #expect(mapper.chrBank == bank)
            #expect(mapper.read(from: 0x0000) == tag)
            #expect(mapper.read(from: 0x0FFF) == (tag ^ 0x55))
            #expect(mapper.read(from: 0x1000) == (tag ^ 0xAA))
            #expect(mapper.read(from: 0x1FFF) == ~tag)

            // Verify interior bytes across both pattern tables match the selected bank.
            let bankBase = bank * Self.chrBankSize
            for offset in [0x0001, 0x0543, 0x0FFE, 0x1001, 0x1876, 0x1FFE] {
                #expect(mapper.read(from: UInt16(offset)) == chr[bankBase + offset])
            }
        }

        // Switching back to earlier banks restores exact bank data.
        mapper.write(0x01, to: 0xC000)
        #expect(mapper.read(from: 0x0000) == 0x01)
        mapper.write(0x00, to: 0xFFFF)
        #expect(mapper.read(from: 0x0000) == 0x00)
    }

    @Test("Any CPU write across $8000-$FFFF latches the CHR bank register")
    func testBankRegisterMirrorsAcrossFullPRGRange() {
        let mapper = NES.Cartridge.Mapper3(
            programMemory: makePRG(size: Self.prg32KB),
            characterMemory: makeCHR(bankCount: 4)
        )

        let registerAddresses: [(address: UInt16, bank: UInt8)] = [
            (0x8000, 1),
            (0x8001, 2),
            (0x9FFF, 3),
            (0xA000, 0),
            (0xBFFF, 1),
            (0xC000, 2),
            (0xDFFF, 3),
            (0xE000, 1),
            (0xFFFE, 2),
            (0xFFFF, 3)
        ]

        for (address, bank) in registerAddresses {
            mapper.write(bank, to: address)
            #expect(mapper.chrBank == Int(bank), "Write to 0x\(address.hexString()) should select bank \(bank)")
            #expect(mapper.read(from: 0x0000) == bank)
            #expect(mapper.read(from: 0x1FFF) == ~bank)
        }
    }

    @Test("Bank selection wraps modulo the number of available 8KB CHR banks", arguments: [1, 2, 3, 4, 8, 16])
    func testBankWrappingForVariousCHRBankCounts(bankCount: Int) {
        let mapper = NES.Cartridge.Mapper3(
            programMemory: makePRG(size: Self.prg16KB),
            characterMemory: makeCHR(bankCount: bankCount)
        )

        for written in 0...255 {
            mapper.write(UInt8(written), to: 0x8000)
            let expectedBank = written % bankCount
            #expect(mapper.chrBank == expectedBank)
            #expect(mapper.read(from: 0x0000) == UInt8(expectedBank))
            #expect(mapper.read(from: 0x1FFF) == ~UInt8(expectedBank))
        }
    }

    @Test("Oversized 8-bit CNROM (256 banks / 2MB) selects full 8-bit bank range")
    func testOversized256BankCNROM() {
        let chr = makeCHR(bankCount: 256)
        let mapper = NES.Cartridge.Mapper3(
            programMemory: makePRG(size: Self.prg32KB),
            characterMemory: chr
        )

        let banksToTest: [UInt8] = [0, 1, 3, 4, 15, 16, 63, 64, 127, 128, 200, 254, 255]
        for bank in banksToTest {
            mapper.write(bank, to: 0x8000)
            #expect(mapper.chrBank == Int(bank))
            #expect(mapper.read(from: 0x0000) == bank)
            #expect(mapper.read(from: 0x0FFF) == (bank ^ 0x55))
            #expect(mapper.read(from: 0x1000) == (bank ^ 0xAA))
            #expect(mapper.read(from: 0x1FFF) == ~bank)
        }
    }

    @Test("Bank writes do not apply destructive bus-conflict masking")
    func testNoDestructiveBusConflictMasking() {
        // PRG-ROM filled with 0x00 would zero out any written bank if bus-conflict ANDing were applied.
        let zeroPRG = [UInt8](repeating: 0x00, count: Self.prg32KB)
        let mapper = NES.Cartridge.Mapper3(
            programMemory: zeroPRG,
            characterMemory: makeCHR(bankCount: 4)
        )

        mapper.write(0x03, to: 0x8000)
        #expect(mapper.chrBank == 3)
        #expect(mapper.read(from: 0x0000) == 0x03)

        // Also test mismatched non-zero PRG byte (0x01 vs written 0x02).
        var customPRG = [UInt8](repeating: 0x01, count: Self.prg16KB)
        customPRG[0x0000] = 0x01
        let mapper2 = NES.Cartridge.Mapper3(
            programMemory: customPRG,
            characterMemory: makeCHR(bankCount: 4)
        )

        mapper2.write(0x02, to: 0x8000)
        #expect(mapper2.chrBank == 2)
        #expect(mapper2.read(from: 0x0000) == 0x02)
    }

    @Test("Writes to CHR-ROM ($0000-$1FFF) are ignored")
    func testCHRROMIsReadOnly() {
        let mapper = NES.Cartridge.Mapper3(
            programMemory: makePRG(size: Self.prg16KB),
            characterMemory: makeCHR(bankCount: 4)
        )

        // Attempt writes in bank 0 and bank 2.
        let originalBank0Start = mapper.read(from: 0x0000)
        let originalBank0End = mapper.read(from: 0x1FFF)
        mapper.write(0x77, to: 0x0000)
        mapper.write(0x88, to: 0x1FFF)
        #expect(mapper.read(from: 0x0000) == originalBank0Start)
        #expect(mapper.read(from: 0x1FFF) == originalBank0End)
        #expect(mapper.chrBank == 0)

        mapper.write(0x02, to: 0x8000)
        let originalBank2Start = mapper.read(from: 0x0000)
        let originalBank2Mid = mapper.read(from: 0x1000)
        mapper.write(0x33, to: 0x0000)
        mapper.write(0x44, to: 0x1000)
        #expect(mapper.read(from: 0x0000) == originalBank2Start)
        #expect(mapper.read(from: 0x1000) == originalBank2Mid)
        #expect(mapper.chrBank == 2)
    }

    // MARK: - CHR-RAM Fallback & Malformed CHR Sizes

    @Test("Empty CHR memory allocates writable 8KB CHR-RAM and survives bank writes")
    func testEmptyCHRUsesWritableCHRRAM() {
        let mapper = NES.Cartridge.Mapper3(
            programMemory: makePRG(size: Self.prg16KB),
            characterMemory: []
        )

        #expect(mapper.hasCHRRAM == true)
        #expect(mapper.chrROM.isEmpty)

        // Power-up CHR-RAM is zero-initialized across $0000-$1FFF.
        #expect(mapper.read(from: 0x0000) == 0)
        #expect(mapper.read(from: 0x0FFF) == 0)
        #expect(mapper.read(from: 0x1000) == 0)
        #expect(mapper.read(from: 0x1FFF) == 0)

        // Full 8KB range is writable.
        mapper.write(0x12, to: 0x0000)
        mapper.write(0x34, to: 0x0FFF)
        mapper.write(0x56, to: 0x1000)
        mapper.write(0x78, to: 0x1FFF)

        #expect(mapper.read(from: 0x0000) == 0x12)
        #expect(mapper.read(from: 0x0FFF) == 0x34)
        #expect(mapper.read(from: 0x1000) == 0x56)
        #expect(mapper.read(from: 0x1FFF) == 0x78)

        // CPU writes to $8000-$FFFF must not divide by zero or disrupt CHR-RAM.
        for bankValue: UInt8 in [0x00, 0x01, 0x03, 0x7F, 0xFF] {
            mapper.write(bankValue, to: 0x8000)
            #expect(mapper.chrBank == 0)
            #expect(mapper.read(from: 0x0000) == 0x12)
            #expect(mapper.read(from: 0x1FFF) == 0x78)
        }
    }

    @Test("Partial CHR-ROM smaller than 8KB wraps safely and never divides by zero")
    func testPartialCHRSmallerThan8KB() {
        let partialCHR: [UInt8] = [0x10, 0x20, 0x30, 0x40]
        let mapper = NES.Cartridge.Mapper3(
            programMemory: makePRG(size: Self.prg16KB),
            characterMemory: partialCHR
        )

        #expect(mapper.hasCHRRAM == false)
        #expect(mapper.read(from: 0x0000) == 0x10)
        #expect(mapper.read(from: 0x0001) == 0x20)
        #expect(mapper.read(from: 0x0004) == 0x10)
        #expect(mapper.read(from: 0x1FFF) == 0x40)

        // Writes to $8000-$FFFF wrap safely to bank 0 without division by zero.
        mapper.write(0x01, to: 0x8000)
        mapper.write(0xFF, to: 0xFFFF)
        #expect(mapper.chrBank == 0)
        #expect(mapper.read(from: 0x0002) == 0x30)

        // Writes to CHR-ROM are still ignored.
        mapper.write(0x99, to: 0x0000)
        #expect(mapper.read(from: 0x0000) == 0x10)
    }

    @Test("Non-multiple CHR-ROM larger than 8KB selects complete 8KB banks safely")
    func testNonMultipleCHRLargerThan8KB() {
        // 2 complete 8KB banks + 0x0500 trailing bytes (20KB + 1280B).
        var chr = makeCHR(bankCount: 2)
        chr.append(contentsOf: [UInt8](repeating: 0xEE, count: 0x0500))

        let mapper = NES.Cartridge.Mapper3(
            programMemory: makePRG(size: Self.prg16KB),
            characterMemory: chr
        )

        #expect(mapper.hasCHRRAM == false)

        for value: UInt8 in [0, 1, 2, 3, 4, 0xFE, 0xFF] {
            mapper.write(value, to: 0x8000)
            let expectedBank = Int(value) % 2
            #expect(mapper.chrBank == expectedBank)
            #expect(mapper.read(from: 0x0000) == UInt8(expectedBank))
            #expect(mapper.read(from: 0x1FFF) == ~UInt8(expectedBank))
        }
    }

    // MARK: - PRG-RAM Absence & Unmapped Regions

    @Test("$6000-$7FFF has no PRG-RAM: reads return 0 and writes are ignored")
    func testNoPRGRAM() {
        let mapper = NES.Cartridge.Mapper3(
            programMemory: makePRG(size: Self.prg16KB),
            characterMemory: makeCHR(bankCount: 4)
        )

        mapper.write(0x02, to: 0x8000)
        #expect(mapper.chrBank == 2)

        for address: UInt16 in [0x6000, 0x6001, 0x6FFF, 0x7000, 0x7FFF] {
            #expect(mapper.read(from: address) == 0)
            mapper.write(0xA5, to: address)
            #expect(mapper.read(from: address) == 0)
        }

        // Writes to $6000-$7FFF must not modify chrBank.
        #expect(mapper.chrBank == 2)
    }

    @Test("Unmapped addresses ($2000-$5FFF) return 0 and ignore writes without side effects")
    func testUnmappedAddresses() {
        let mapper = NES.Cartridge.Mapper3(
            programMemory: makePRG(size: Self.prg16KB),
            characterMemory: makeCHR(bankCount: 4)
        )

        mapper.write(0x03, to: 0x8000)
        #expect(mapper.chrBank == 3)

        for address: UInt16 in [0x2000, 0x3FFF, 0x4020, 0x5000, 0x5FFF] {
            #expect(mapper.read(from: address) == 0)
            mapper.write(0x01, to: address)
            #expect(mapper.read(from: address) == 0)
        }

        #expect(mapper.chrBank == 3)
        #expect(mapper.read(from: 0x0000) == 0x03)
    }

    // MARK: - NES CPU + PPU Integration

    @Test("CPU bank-switch instructions dynamically change PPU pattern table reads")
    func testCPUToPPUBankSwitchIntegration() {
        // 16KB PRG-ROM with a tiny program at $8000 (mirrored to $C000):
        //   $8000: LDA #$02
        //   $8002: STA $8000   ; select CHR bank 2
        //   $8005: LDA #$03
        //   $8007: STA $FFFF   ; select CHR bank 3
        //   $800A: JMP $800A
        var prg = [UInt8](repeating: 0xEA, count: Self.prg16KB)
        let program: [UInt8] = [
            0xA9, 0x02,       // LDA #$02
            0x8D, 0x00, 0x80, // STA $8000
            0xA9, 0x03,       // LDA #$03
            0x8D, 0xFF, 0xFF, // STA $FFFF
            0x4C, 0x0A, 0x80  // JMP $800A
        ]
        for (i, byte) in program.enumerated() {
            prg[i] = byte
        }
        // Reset vector at $FFFC-$FFFD (mirrors $BFFC-$BFFD -> offset 0x3FFC)
        prg[0x3FFC] = 0x00
        prg[0x3FFD] = 0x80

        let mapper = NES.Cartridge.Mapper3(
            programMemory: prg,
            characterMemory: makeCHR(bankCount: 4),
            mirroringMode: .vertical
        )
        let nes = NES(cartridge: NES.Cartridge(mapper: mapper))

        // After reset, CPU starts at $8000 and PPU sees CHR bank 0.
        #expect(nes.cpu.registers.programCounter == 0x8000)
        #expect(nes.ppu.memoryManager.read(from: 0x0000) == 0x00)
        #expect(nes.ppu.memoryManager.read(from: 0x1FFF) == 0xFF)

        // Execute LDA #$02 and STA $8000 -> CHR bank 2.
        nes.stepInstruction()
        nes.stepInstruction()
        #expect(nes.ppu.memoryManager.read(from: 0x0000) == 0x02)
        #expect(nes.ppu.memoryManager.read(from: 0x1000) == (0x02 ^ 0xAA))
        #expect(nes.ppu.memoryManager.read(from: 0x1FFF) == ~UInt8(0x02))

        // Execute LDA #$03 and STA $FFFF -> CHR bank 3.
        nes.stepInstruction()
        nes.stepInstruction()
        #expect(nes.ppu.memoryManager.read(from: 0x0000) == 0x03)
        #expect(nes.ppu.memoryManager.read(from: 0x1000) == (0x03 ^ 0xAA))
        #expect(nes.ppu.memoryManager.read(from: 0x1FFF) == ~UInt8(0x03))

        // Verify vertical mirroring configured on the mapper is active in the PPU MMU.
        nes.ppu.memoryManager.write(0x5A, to: 0x2000)
        #expect(nes.ppu.memoryManager.read(from: 0x2800) == 0x5A)
        #expect(nes.ppu.memoryManager.read(from: 0x2400) == 0x00)
    }

    @Test("PPU reads CHR-RAM writes when CNROM cartridge has no CHR-ROM")
    func testNESCHRRAMIntegration() {
        var prg = [UInt8](repeating: 0xEA, count: Self.prg16KB)
        prg[0x3FFC] = 0x00
        prg[0x3FFD] = 0x80

        let mapper = NES.Cartridge.Mapper3(
            programMemory: prg,
            characterMemory: [],
            mirroringMode: .horizontal
        )
        let nes = NES(cartridge: NES.Cartridge(mapper: mapper))

        nes.ppu.memoryManager.write(0xC3, to: 0x0010)
        nes.ppu.memoryManager.write(0x3C, to: 0x1FF0)

        #expect(nes.ppu.memoryManager.read(from: 0x0010) == 0xC3)
        #expect(nes.ppu.memoryManager.read(from: 0x1FF0) == 0x3C)

        // CPU bank-select write does not disrupt CHR-RAM.
        nes.cpu.memoryManager.write(0x03, to: 0x8000)
        #expect(nes.ppu.memoryManager.read(from: 0x0010) == 0xC3)
        #expect(nes.ppu.memoryManager.read(from: 0x1FF0) == 0x3C)
    }
}
