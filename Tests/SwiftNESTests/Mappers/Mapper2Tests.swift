@testable import SwiftNES
import Testing

@Suite("Mapper 2 (UxROM) Tests")
struct Mapper2Tests {
    private static let prgBankSize = 0x4000 // 16 KB
    private static let chrSize = 0x2000     // 8 KB

    /// Creates a `bankCount * 16 KB` PRG-ROM image where each bank has distinct
    /// signature bytes at its start, middle, and end offsets so bank selection
    /// and intra-bank addressing can be verified independently.
    private func makePRG(bankCount: Int) -> [UInt8] {
        var prg = [UInt8](repeating: 0, count: bankCount * Self.prgBankSize)
        for bank in 0..<bankCount {
            let base = bank * Self.prgBankSize
            let tag = UInt8(truncatingIfNeeded: bank)
            prg[base + 0x0000] = tag
            prg[base + 0x0001] = tag ^ 0xA5
            prg[base + 0x1234] = tag &+ 0x11
            prg[base + 0x2ABC] = tag ^ 0x5A
            prg[base + 0x3FFE] = tag &+ 0x33
            prg[base + 0x3FFF] = ~tag
        }
        return prg
    }

    private func expectBank(_ expectedBank: Int, inSwitchableWindowOf mapper: NES.Cartridge.Mapper2) {
        let tag = UInt8(truncatingIfNeeded: expectedBank)
        #expect(mapper.read(from: 0x8000) == tag)
        #expect(mapper.read(from: 0x8001) == (tag ^ 0xA5))
        #expect(mapper.read(from: 0x9234) == (tag &+ 0x11))
        #expect(mapper.read(from: 0xAABC) == (tag ^ 0x5A))
        #expect(mapper.read(from: 0xBFFE) == (tag &+ 0x33))
        #expect(mapper.read(from: 0xBFFF) == ~tag)
    }

    private func expectBank(_ expectedBank: Int, inFixedWindowOf mapper: NES.Cartridge.Mapper2) {
        let tag = UInt8(truncatingIfNeeded: expectedBank)
        #expect(mapper.read(from: 0xC000) == tag)
        #expect(mapper.read(from: 0xC001) == (tag ^ 0xA5))
        #expect(mapper.read(from: 0xD234) == (tag &+ 0x11))
        #expect(mapper.read(from: 0xEABC) == (tag ^ 0x5A))
        #expect(mapper.read(from: 0xFFFE) == (tag &+ 0x33))
        #expect(mapper.read(from: 0xFFFF) == ~tag)
    }

    // MARK: - Protocol Conformance & Metadata

    @Test("UxROM typealias resolves to Mapper2 and exposes expected Mapper metadata")
    func testTypealiasAndProtocolMetadata() {
        let prg = makePRG(bankCount: 8)
        let mapper: NES.Cartridge.UxROM = NES.Cartridge.Mapper2(
            programMemory: prg,
            characterMemory: [],
            mirroringMode: .vertical
        )

        #expect(mapper.prgStart == 0x8000)
        #expect(mapper.prgEnd == 0xFFFF)
        #expect(mapper.prgSize == 0x8000)
        #expect(mapper.prgROM.count == prg.count)
        #expect(mapper.chrROM.isEmpty)
        #expect(mapper.hasCHRRAM)
        #expect(mapper.mirroringMode == .vertical)
    }

    @Test("Mirroring defaults to horizontal and stays fixed across bank switches")
    func testMirroringModeIsFixed() {
        let defaultMapper = NES.Cartridge.Mapper2(programMemory: makePRG(bankCount: 4), characterMemory: [])
        #expect(defaultMapper.mirroringMode == .horizontal)

        let modes: [NametableMirroring] = [
            .horizontal,
            .vertical,
            .singleScreenLower,
            .singleScreenUpper,
            .fourScreen
        ]

        for mode in modes {
            let mapper = NES.Cartridge.Mapper2(
                programMemory: makePRG(bankCount: 8),
                characterMemory: [],
                mirroringMode: mode
            )
            #expect(mapper.mirroringMode == mode)

            for value: UInt8 in [0x00, 0x01, 0x03, 0x07, 0xFF] {
                mapper.write(value, to: 0x8000)
                #expect(mapper.mirroringMode == mode)
            }
        }
    }

    // MARK: - Power-Up State & PRG Banking

    @Test("Power-up maps bank 0 to $8000-$BFFF and the last bank to $C000-$FFFF")
    func testPowerUpState() {
        let mapper = NES.Cartridge.Mapper2(programMemory: makePRG(bankCount: 8), characterMemory: [])

        #expect(mapper.selectedPRGBank == 0)
        expectBank(0, inSwitchableWindowOf: mapper)
        expectBank(7, inFixedWindowOf: mapper)
    }

    @Test("UNROM (128 KB / 8 banks) switches $8000-$BFFF across all banks while $C000-$FFFF stays fixed")
    func testUNROM8Banks() {
        let mapper = NES.Cartridge.Mapper2(programMemory: makePRG(bankCount: 8), characterMemory: [])

        for bank in 0..<8 {
            mapper.write(UInt8(bank), to: 0x8000)
            #expect(mapper.selectedPRGBank == bank)
            expectBank(bank, inSwitchableWindowOf: mapper)
            expectBank(7, inFixedWindowOf: mapper)
        }

        // Selecting the last bank mirrors bank 7 into both windows simultaneously
        mapper.write(7, to: 0xFFFF)
        expectBank(7, inSwitchableWindowOf: mapper)
        expectBank(7, inFixedWindowOf: mapper)

        // Switching back to bank 0 restores bank 0 in $8000-$BFFF
        mapper.write(0, to: 0xC000)
        expectBank(0, inSwitchableWindowOf: mapper)
        expectBank(7, inFixedWindowOf: mapper)

        // Upper bits wrap safely modulo 8 (matching 3-bit UNROM hardware)
        let wrapCases: [(write: UInt8, expectedBank: Int)] = [
            (0x08, 0),
            (0x09, 1),
            (0x0F, 7),
            (0x85, 5),
            (0xFE, 6),
            (0xFF, 7)
        ]
        for testCase in wrapCases {
            mapper.write(testCase.write, to: 0x8000)
            #expect(mapper.selectedPRGBank == testCase.expectedBank)
            expectBank(testCase.expectedBank, inSwitchableWindowOf: mapper)
            expectBank(7, inFixedWindowOf: mapper)
        }
    }

    @Test("UOROM (256 KB / 16 banks) switches across all 16 banks and wraps modulo 16")
    func testUOROM16Banks() {
        let mapper = NES.Cartridge.Mapper2(programMemory: makePRG(bankCount: 16), characterMemory: [])

        expectBank(0, inSwitchableWindowOf: mapper)
        expectBank(15, inFixedWindowOf: mapper)

        for bank in 0..<16 {
            mapper.write(UInt8(bank), to: 0x8000)
            #expect(mapper.selectedPRGBank == bank)
            expectBank(bank, inSwitchableWindowOf: mapper)
            expectBank(15, inFixedWindowOf: mapper)
        }

        mapper.write(0x10, to: 0x8000)
        expectBank(0, inSwitchableWindowOf: mapper)

        mapper.write(0x1B, to: 0xA000)
        expectBank(11, inSwitchableWindowOf: mapper)

        mapper.write(0xFF, to: 0xFFFF)
        expectBank(15, inSwitchableWindowOf: mapper)
        expectBank(15, inFixedWindowOf: mapper)
    }

    @Test("Oversized homebrew UxROM (512 KB / 32 banks and 4 MB / 256 banks) uses all 8 register bits")
    func testOversizedHomebrewUxROM() {
        // 512 KB (32 banks)
        let mapper512K = NES.Cartridge.Mapper2(programMemory: makePRG(bankCount: 32), characterMemory: [])
        expectBank(0, inSwitchableWindowOf: mapper512K)
        expectBank(31, inFixedWindowOf: mapper512K)

        for bank in [0, 1, 15, 16, 23, 31] {
            mapper512K.write(UInt8(bank), to: 0x8000)
            expectBank(bank, inSwitchableWindowOf: mapper512K)
            expectBank(31, inFixedWindowOf: mapper512K)
        }
        mapper512K.write(0x20, to: 0x8000) // 32 % 32 == 0
        expectBank(0, inSwitchableWindowOf: mapper512K)
        mapper512K.write(0xFF, to: 0x8000) // 255 % 32 == 31
        expectBank(31, inSwitchableWindowOf: mapper512K)

        // 4 MB (256 banks, full 8-bit bank register)
        let mapper4MB = NES.Cartridge.Mapper2(programMemory: makePRG(bankCount: 256), characterMemory: [])
        expectBank(0, inSwitchableWindowOf: mapper4MB)
        expectBank(255, inFixedWindowOf: mapper4MB)

        for bank in [0, 1, 7, 8, 15, 16, 63, 127, 128, 200, 254, 255] {
            mapper4MB.write(UInt8(bank), to: 0xC000)
            #expect(mapper4MB.selectedPRGBank == bank)
            expectBank(bank, inSwitchableWindowOf: mapper4MB)
            expectBank(255, inFixedWindowOf: mapper4MB)
        }
    }

    @Test("Any CPU write across $8000-$FFFF latches the PRG bank without mutating PRG-ROM or suffering bus conflicts")
    func testRegisterAddressDecodingAndCleanLatch() {
        // Every address other than our signature offsets holds 0x00, so bus conflicts
        // would force writes to 0x00 if enforced. Verify clean latch behavior across all addresses.
        let mapper = NES.Cartridge.Mapper2(programMemory: makePRG(bankCount: 8), characterMemory: [])

        let registerAddresses: [UInt16] = [
            0x8000, 0x8001, 0x9555, 0xBFFF,
            0xC000, 0xC001, 0xDAAA, 0xE000, 0xFFFE, 0xFFFF
        ]

        for (index, address) in registerAddresses.enumerated() {
            let bank = (index % 7) + 1 // Non-zero banks 1...7
            mapper.write(UInt8(bank), to: address)
            #expect(mapper.selectedPRGBank == bank, "Write to 0x\(address.hexString()) should select bank \(bank)")
            expectBank(bank, inSwitchableWindowOf: mapper)
            expectBank(7, inFixedWindowOf: mapper)
        }

        // Confirm PRG-ROM contents at written addresses were never mutated
        mapper.write(0, to: 0x8000)
        #expect(mapper.read(from: 0x8000) == 0x00)
        #expect(mapper.read(from: 0x9555) == 0x00)
        #expect(mapper.read(from: 0xFFFF) == ~UInt8(7))
    }

    // MARK: - Small, Non-Power-of-Two, Undersized & Empty PRG-ROM Edge Cases

    @Test("16 KB (1 bank) PRG-ROM mirrors bank 0 in both windows and wraps writes safely")
    func testSingle16KBBankPRG() {
        let mapper = NES.Cartridge.Mapper2(programMemory: makePRG(bankCount: 1), characterMemory: [])

        expectBank(0, inSwitchableWindowOf: mapper)
        expectBank(0, inFixedWindowOf: mapper)

        for value: UInt8 in [0, 1, 2, 7, 15, 255] {
            mapper.write(value, to: 0x8000)
            #expect(mapper.selectedPRGBank == 0)
            expectBank(0, inSwitchableWindowOf: mapper)
            expectBank(0, inFixedWindowOf: mapper)
        }
    }

    @Test("32 KB (2 banks) and non-power-of-two 48 KB (3 banks) PRG-ROM wrap safely modulo bank count")
    func testSmallAndNonPowerOfTwoBankCounts() {
        let mapper2Banks = NES.Cartridge.Mapper2(programMemory: makePRG(bankCount: 2), characterMemory: [])
        expectBank(0, inSwitchableWindowOf: mapper2Banks)
        expectBank(1, inFixedWindowOf: mapper2Banks)

        mapper2Banks.write(1, to: 0x8000)
        expectBank(1, inSwitchableWindowOf: mapper2Banks)
        mapper2Banks.write(2, to: 0x8000)
        expectBank(0, inSwitchableWindowOf: mapper2Banks)
        mapper2Banks.write(0xFF, to: 0x8000) // 255 % 2 == 1
        expectBank(1, inSwitchableWindowOf: mapper2Banks)

        let mapper3Banks = NES.Cartridge.Mapper2(programMemory: makePRG(bankCount: 3), characterMemory: [])
        expectBank(0, inSwitchableWindowOf: mapper3Banks)
        expectBank(2, inFixedWindowOf: mapper3Banks)

        let cases3Banks: [(write: UInt8, expected: Int)] = [
            (0, 0), (1, 1), (2, 2), (3, 0), (4, 1), (5, 2), (255, 0)
        ]
        for testCase in cases3Banks {
            mapper3Banks.write(testCase.write, to: 0x8000)
            #expect(mapper3Banks.selectedPRGBank == testCase.expected)
            expectBank(testCase.expected, inSwitchableWindowOf: mapper3Banks)
            expectBank(2, inFixedWindowOf: mapper3Banks)
        }
    }

    @Test("Empty, undersized (< 16 KB), and non-16KB-aligned PRG-ROM never trap or divide by zero")
    func testEmptyUndersizedAndUnalignedPRG() {
        // Empty PRG-ROM
        let emptyMapper = NES.Cartridge.Mapper2(programMemory: [], characterMemory: [])
        #expect(emptyMapper.read(from: 0x8000) == 0)
        #expect(emptyMapper.read(from: 0xBFFF) == 0)
        #expect(emptyMapper.read(from: 0xC000) == 0)
        #expect(emptyMapper.read(from: 0xFFFF) == 0)
        emptyMapper.write(0x05, to: 0x8000)
        emptyMapper.write(0xFF, to: 0xFFFF)
        #expect(emptyMapper.read(from: 0x8000) == 0)
        #expect(emptyMapper.read(from: 0xFFFF) == 0)

        // Undersized PRG-ROM (4 bytes)
        let tinyPRG: [UInt8] = [0xDE, 0xAD, 0xBE, 0xEF]
        let tinyMapper = NES.Cartridge.Mapper2(programMemory: tinyPRG, characterMemory: [])
        #expect(tinyMapper.read(from: 0x8000) == 0xDE)
        #expect(tinyMapper.read(from: 0x8001) == 0xAD)
        #expect(tinyMapper.read(from: 0x8004) == 0xDE)
        #expect(tinyMapper.read(from: 0xBFFF) == 0xEF)
        #expect(tinyMapper.read(from: 0xC000) == 0xDE)
        #expect(tinyMapper.read(from: 0xFFFF) == 0xEF)
        tinyMapper.write(0x07, to: 0x8000)
        #expect(tinyMapper.read(from: 0x8002) == 0xBE)

        // Non-16KB-aligned PRG-ROM (20 KB = 1 full bank + 4 KB trailing bytes)
        var unalignedPRG = makePRG(bankCount: 1)
        unalignedPRG.append(contentsOf: [UInt8](repeating: 0x99, count: 0x1000))
        let unalignedMapper = NES.Cartridge.Mapper2(programMemory: unalignedPRG, characterMemory: [])
        unalignedMapper.write(0x03, to: 0x8000)
        expectBank(0, inSwitchableWindowOf: unalignedMapper)
        expectBank(0, inFixedWindowOf: unalignedMapper)
    }

    // MARK: - CHR-RAM & CHR-ROM

    @Test("Empty characterMemory provides 8 KB zero-initialized writable CHR-RAM preserved across PRG bank switches")
    func testCHRRAM() {
        let mapper = NES.Cartridge.Mapper2(programMemory: makePRG(bankCount: 8), characterMemory: [])

        #expect(mapper.hasCHRRAM)
        #expect(mapper.chrROM.isEmpty)

        // Zero-initialized across full 8 KB
        for address: UInt16 in [0x0000, 0x0001, 0x0FFF, 0x1000, 0x1234, 0x1FFF] {
            #expect(mapper.read(from: address) == 0)
        }

        // Write and verify boundaries and interior addresses
        let testWrites: [(address: UInt16, value: UInt8)] = [
            (0x0000, 0x12),
            (0x0001, 0x34),
            (0x0FFF, 0x56),
            (0x1000, 0x78),
            (0x1555, 0x9A),
            (0x1FFF, 0xBC)
        ]
        for entry in testWrites {
            mapper.write(entry.value, to: entry.address)
        }

        // Writing to CHR-RAM must not disturb the PRG bank latch
        #expect(mapper.selectedPRGBank == 0)

        // Switching PRG banks must not disturb CHR-RAM
        mapper.write(5, to: 0x8000)
        expectBank(5, inSwitchableWindowOf: mapper)

        for entry in testWrites {
            #expect(mapper.read(from: entry.address) == entry.value)
        }
    }

    @Test("Non-empty characterMemory is mapped as read-only CHR-ROM and wrapped safely for any size")
    func testCHRROM() {
        // Standard 8 KB CHR-ROM
        var chr8K = [UInt8](repeating: 0, count: Self.chrSize)
        chr8K[0x0000] = 0x11
        chr8K[0x0FFF] = 0x22
        chr8K[0x1000] = 0x33
        chr8K[0x1FFF] = 0x44

        let mapper = NES.Cartridge.Mapper2(programMemory: makePRG(bankCount: 4), characterMemory: chr8K)
        #expect(!mapper.hasCHRRAM)
        #expect(mapper.chrROM.count == Self.chrSize)

        #expect(mapper.read(from: 0x0000) == 0x11)
        #expect(mapper.read(from: 0x0FFF) == 0x22)
        #expect(mapper.read(from: 0x1000) == 0x33)
        #expect(mapper.read(from: 0x1FFF) == 0x44)

        // Writes to CHR-ROM must be ignored
        mapper.write(0xFF, to: 0x0000)
        mapper.write(0xEE, to: 0x1000)
        mapper.write(0xDD, to: 0x1FFF)
        #expect(mapper.read(from: 0x0000) == 0x11)
        #expect(mapper.read(from: 0x1000) == 0x33)
        #expect(mapper.read(from: 0x1FFF) == 0x44)

        // Undersized CHR-ROM (4 bytes) wraps safely across $0000-$1FFF and remains read-only
        let tinyCHR: [UInt8] = [0xAA, 0xBB, 0xCC, 0xDD]
        let tinyCHRMapper = NES.Cartridge.Mapper2(programMemory: makePRG(bankCount: 2), characterMemory: tinyCHR)
        #expect(!tinyCHRMapper.hasCHRRAM)
        #expect(tinyCHRMapper.read(from: 0x0000) == 0xAA)
        #expect(tinyCHRMapper.read(from: 0x0003) == 0xDD)
        #expect(tinyCHRMapper.read(from: 0x0004) == 0xAA)
        #expect(tinyCHRMapper.read(from: 0x1FFF) == 0xDD)
        tinyCHRMapper.write(0x00, to: 0x0000)
        #expect(tinyCHRMapper.read(from: 0x0000) == 0xAA)

        // Oversized CHR-ROM (16 KB) safely reads the first 8 KB and ignores writes
        var largeCHR = [UInt8](repeating: 0x77, count: Self.chrSize * 2)
        largeCHR[0x0000] = 0x51
        largeCHR[0x1FFF] = 0x52
        largeCHR[0x2000] = 0x99
        let largeCHRMapper = NES.Cartridge.Mapper2(programMemory: makePRG(bankCount: 2), characterMemory: largeCHR)
        #expect(!largeCHRMapper.hasCHRRAM)
        #expect(largeCHRMapper.read(from: 0x0000) == 0x51)
        #expect(largeCHRMapper.read(from: 0x1FFF) == 0x52)
        largeCHRMapper.write(0x00, to: 0x0000)
        #expect(largeCHRMapper.read(from: 0x0000) == 0x51)
    }

    // MARK: - PRG-RAM & Unmapped Regions

    @Test("PRG-RAM ($6000-$7FFF) and unmapped addresses ($2000-$5FFF) return 0 and ignore writes safely")
    func testNoPRGRAMAndUnmappedAddresses() {
        let mapper = NES.Cartridge.Mapper2(programMemory: makePRG(bankCount: 8), characterMemory: [])
        mapper.write(3, to: 0x8000)
        expectBank(3, inSwitchableWindowOf: mapper)

        let unmappedAddresses: [UInt16] = [
            0x2000, 0x3FFF, 0x4020, 0x5FFF,
            0x6000, 0x6001, 0x6789, 0x7FFE, 0x7FFF
        ]

        for address in unmappedAddresses {
            #expect(mapper.read(from: address) == 0)
            mapper.write(0x05, to: address)
            #expect(mapper.read(from: address) == 0)
        }

        // None of those writes may change the PRG bank latch or CHR-RAM
        #expect(mapper.selectedPRGBank == 3)
        expectBank(3, inSwitchableWindowOf: mapper)
        #expect(mapper.read(from: 0x0000) == 0)
    }

    // MARK: - Console Integration (CPU & PPU)

    @Test("CPU boots from fixed last bank reset vector and executes trampoline bank switching")
    func testCPUBankSwitchIntegration() throws {
        var prg = [UInt8](repeating: 0, count: 4 * Self.prgBankSize)

        // Bank 0: marker byte at $8000
        prg[0 * Self.prgBankSize + 0x0000] = 0xA0

        // Bank 1: marker byte at $8000
        prg[1 * Self.prgBankSize + 0x0000] = 0xB1

        // Bank 2: subroutine at $8000 returning A = 0xC2
        let bank2Subroutine: [UInt8] = [
            0xA9, 0xC2, // LDA #$C2
            0x60        // RTS
        ]
        for (i, byte) in bank2Subroutine.enumerated() {
            prg[2 * Self.prgBankSize + i] = byte
        }

        // Bank 3 (fixed at $C000-$FFFF): trampoline program at $C000 and reset vector at $FFFC-$FFFD
        let bank3Base = 3 * Self.prgBankSize
        let trampoline: [UInt8] = [
            0xAD, 0x00, 0x80, // $C000  LDA $8000   ; read bank 0 (power-up default)
            0x85, 0x00,       // $C003  STA $00
            0xA9, 0x01,       // $C005  LDA #$01
            0x8D, 0x00, 0x80, // $C007  STA $8000   ; switch to bank 1 via switchable window
            0xAD, 0x00, 0x80, // $C00A  LDA $8000   ; read bank 1
            0x85, 0x01,       // $C00D  STA $01
            0xA9, 0x02,       // $C00F  LDA #$02
            0x8D, 0xFF, 0xFF, // $C011  STA $FFFF   ; switch to bank 2 via fixed window
            0x20, 0x00, 0x80, // $C014  JSR $8000   ; execute routine in bank 2
            0x85, 0x02,       // $C017  STA $02
            0xA9, 0x03,       // $C019  LDA #$03
            0x8D, 0x34, 0xD2, // $C01B  STA $D234   ; mirror fixed bank 3 into $8000-$BFFF
            0xAD, 0x00, 0x80, // $C01E  LDA $8000   ; reads first opcode of $C000 (0xAD)
            0x85, 0x03,       // $C021  STA $03
            0x4C, 0x23, 0xC0  // $C023  JMP $C023   ; halt
        ]
        for (i, byte) in trampoline.enumerated() {
            prg[bank3Base + i] = byte
        }
        // Reset vector -> $C000
        prg[bank3Base + 0x3FFC] = 0x00
        prg[bank3Base + 0x3FFD] = 0xC0

        let mapper = NES.Cartridge.Mapper2(programMemory: prg, characterMemory: [], mirroringMode: .vertical)
        let nes = NES(cartridge: .init(mapper: mapper))

        #expect(nes.cpu.registers.programCounter == 0xC000)

        let result = try nes.run(options: .specificInstruction([0x4C]))
        guard case .instructionOccurred(0x4C) = result else {
            Issue.record("Expected halt JMP (0x4C), got \(result)")
            return
        }

        let ram = nes.cpu.memoryManager
        #expect(ram.read(from: 0x00) == 0xA0, "Initial switchable bank should be bank 0")
        #expect(ram.read(from: 0x01) == 0xB1, "Write to $8000 should switch to bank 1")
        #expect(ram.read(from: 0x02) == 0xC2, "JSR into bank 2 after write to $FFFF should execute bank 2 code")
        #expect(ram.read(from: 0x03) == 0xAD, "Selecting bank 3 should mirror fixed bank 3 at $8000-$BFFF")
    }

    @Test("PPU reads and writes CHR-RAM pattern tables and respects fixed cartridge mirroring")
    func testPPUCHRRAMAndMirroringIntegration() {
        let mapper = NES.Cartridge.Mapper2(
            programMemory: makePRG(bankCount: 8),
            characterMemory: [],
            mirroringMode: .vertical
        )
        let nes = NES(cartridge: .init(mapper: mapper))
        let ppuMMU = nes.ppu.memoryManager

        // Write a 16-byte tile into pattern table 0 (tile 1 at $0010-$001F) and a marker at $1FFF
        for i in 0..<8 {
            ppuMMU.write(UInt8(0x10 + i), to: UInt16(0x0010 + i))
            ppuMMU.write(UInt8(0x80 + i), to: UInt16(0x0018 + i))
        }
        ppuMMU.write(0xEE, to: 0x1FFF)

        // Switching PRG bank via CPU MMU must not affect CHR-RAM or mirroring
        nes.cpu.memoryManager.write(4, to: 0x8000)
        #expect(nes.cpu.memoryManager.read(from: 0x8000) == 4)

        let (lowPlane, highPlane) = ppuMMU.fetchTileData(tileIndex: 1, table: 0)
        #expect(lowPlane == (0..<8).map { UInt8(0x10 + $0) })
        #expect(highPlane == (0..<8).map { UInt8(0x80 + $0) })
        #expect(ppuMMU.read(from: 0x1FFF) == 0xEE)

        // Vertical mirroring: nametable 0 ($2000) mirrors nametable 2 ($2800), distinct from nametable 1 ($2400)
        ppuMMU.write(0x42, to: 0x2005)
        #expect(ppuMMU.read(from: 0x2805) == 0x42)
        #expect(ppuMMU.read(from: 0x2405) == 0x00)
    }
}
