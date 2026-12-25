import Testing
@testable import SwiftNES

private func mapper91TaggedBanks(count: Int, bankSize: Int) -> [UInt8] {
    (0..<count).flatMap { bank in
        [UInt8](repeating: UInt8(truncatingIfNeeded: bank), count: bankSize)
    }
}

@Suite("Mapper 91")
struct Mapper91Tests {
    @Test("Submapper 0 switches 8KB PRG banks and fixes the final 16KB")
    func prgBanking() {
        let mapper = NES.Cartridge.Mapper91(
            programMemory: mapper91TaggedBanks(count: 64, bankSize: 0x2000),
            characterMemory: mapper91TaggedBanks(count: 512, bankSize: 0x0800)
        )

        #expect(mapper.read(from: 0x8000) == 0)
        #expect(mapper.read(from: 0xA000) == 1)
        #expect(mapper.read(from: 0xC000) == 62)
        #expect(mapper.read(from: 0xE000) == 63)

        mapper.write(7, to: 0x7000)
        mapper.write(9, to: 0x7001)
        #expect(mapper.read(from: 0x8000) == 7)
        #expect(mapper.read(from: 0xA000) == 9)

        mapper.write(0b0000_0110, to: 0x8123)
        mapper.write(3, to: 0x7000)
        #expect(mapper.read(from: 0x8000) == 51) // 3 + outer bank 3 * 16
    }

    @Test("Four independent 2KB CHR banks and CHR RAM are supported")
    func chrBankingAndRAM() {
        let chr = mapper91TaggedBanks(count: 512, bankSize: 0x0800)
        let mapper = NES.Cartridge.Mapper91(
            programMemory: mapper91TaggedBanks(count: 8, bankSize: 0x2000),
            characterMemory: chr
        )

        mapper.write(5, to: 0x6000)
        mapper.write(6, to: 0x6001)
        mapper.write(7, to: 0x6002)
        mapper.write(8, to: 0x6003)
        #expect(mapper.read(from: 0x0000) == 5)
        #expect(mapper.read(from: 0x0800) == 6)
        #expect(mapper.read(from: 0x1000) == 7)
        #expect(mapper.read(from: 0x1800) == 8)

        mapper.write(1, to: 0x8000)
        mapper.write(2, to: 0x6000)
        #expect(mapper.read(from: 0x0000) == 2)

        let ramMapper = NES.Cartridge.Mapper91(
            programMemory: mapper91TaggedBanks(count: 2, bankSize: 0x2000),
            characterMemory: []
        )
        ramMapper.write(0xA5, to: 0x0010)
        #expect(ramMapper.read(from: 0x0010) == 0xA5)
    }

    @Test("Submapper 0 IRQ fires on the 64th unfiltered PPU A12 rise")
    func ppuIRQ() {
        let mapper = NES.Cartridge.Mapper91(
            programMemory: mapper91TaggedBanks(count: 2, bankSize: 0x2000),
            characterMemory: []
        )
        mapper.write(0, to: 0x7007)

        for edge in 0..<63 {
            let cycle = UInt64(edge * 2)
            mapper.ppuAddressChanged(0x0000, ppuCycle: cycle)
            mapper.ppuAddressChanged(0x1000, ppuCycle: cycle + 1)
        }
        #expect(!mapper.irqPending)

        mapper.ppuAddressChanged(0x0000, ppuCycle: 126)
        mapper.ppuAddressChanged(0x1000, ppuCycle: 127)
        #expect(mapper.irqPending)

        mapper.write(0, to: 0x7006)
        #expect(!mapper.irqPending)
    }

    @Test("Submapper 1 uses the M2 divider and selectable mirroring")
    func m2IRQAndMirroring() {
        let mapper = NES.Cartridge.Mapper91(
            programMemory: mapper91TaggedBanks(count: 8, bankSize: 0x2000),
            characterMemory: [],
            submapper: 1,
            mirroringMode: .vertical
        )

        mapper.write(0, to: 0x6004)
        #expect(mapper.mirroringMode == .horizontal)
        mapper.write(0, to: 0x6005)
        #expect(mapper.mirroringMode == .vertical)

        mapper.write(4, to: 0x6006)
        mapper.write(0, to: 0x6007)
        mapper.write(0, to: 0x7007)
        for _ in 0..<3 { mapper.cpuClock() }
        #expect(!mapper.irqPending)
        mapper.cpuClock()
        #expect(mapper.irqPending)
    }
}


    @Test("NES 2.0 header selects Mapper 91 submapper 1")
    func nes2SubmapperParsing() throws {
        var rom = [UInt8](repeating: 0, count: 16 + 0x4000)
        rom[0] = 0x4E
        rom[1] = 0x45
        rom[2] = 0x53
        rom[3] = 0x1A
        rom[4] = 1
        rom[5] = 0
        rom[6] = 0xB0 // Mapper low nibble: 0xB
        rom[7] = 0x58 // Mapper high nibble: 0x5; NES 2.0 marker
        rom[8] = 0x10 // Submapper 1

        let cartridge = try NES.Cartridge(bytes: rom)
        let mapper = cartridge.mapper as? NES.Cartridge.Mapper91
        #expect(mapper?.submapper == 1)
    }
