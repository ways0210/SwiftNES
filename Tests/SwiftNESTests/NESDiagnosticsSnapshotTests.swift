import Testing
@testable import SwiftNES

@Suite("Live diagnostics snapshot")
struct NESDiagnosticsSnapshotTests {
    @Test("Snapshot reports CPU, PPU, and mapper state without advancing emulation")
    func snapshotIsReadOnlyAndIncludesMapperIdentity() throws {
        var rom = [UInt8](repeating: 0, count: 16)
        rom[0] = 0x4E
        rom[1] = 0x45
        rom[2] = 0x53
        rom[3] = 0x1A
        rom[4] = 1 // 16KB PRG
        rom[5] = 0 // CHR-RAM
        rom[6] = 0x20 // Mapper 2
        rom.append(contentsOf: [UInt8](repeating: 0xEA, count: 16 * 1024))
        // NMI/reset/IRQ vectors point into the mirrored 16KB PRG bank.
        rom[16 + 0x3FFA] = 0x00
        rom[16 + 0x3FFB] = 0x80
        rom[16 + 0x3FFC] = 0x00
        rom[16 + 0x3FFD] = 0x80
        rom[16 + 0x3FFE] = 0x00
        rom[16 + 0x3FFF] = 0x80

        let cartridge = try NES.Cartridge(bytes: rom)
        let nes = NES(cartridge: cartridge)
        let before = nes.diagnosticsSnapshot()
        let after = nes.diagnosticsSnapshot()

        #expect(before == after)
        #expect(before.mapperNumber == 2)
        #expect(before.cpuCycleCount == 0)
        #expect(before.ppuFrame == 0)
        #expect(before.cpuProgramCounter == 0x8000)
    }

    @Test("Snapshot reflects advancing emulation counters")
    func snapshotTracksExecution() throws {
        var rom = [UInt8](repeating: 0, count: 16)
        rom[0] = 0x4E
        rom[1] = 0x45
        rom[2] = 0x53
        rom[3] = 0x1A
        rom[4] = 1
        rom[5] = 0
        rom.append(contentsOf: [UInt8](repeating: 0xEA, count: 16 * 1024))
        rom[16 + 0x3FFC] = 0x00
        rom[16 + 0x3FFD] = 0x80

        let nes = NES(cartridge: try NES.Cartridge(bytes: rom))
        nes.stepInstruction()
        let snapshot = nes.diagnosticsSnapshot()

        #expect(snapshot.cpuCycleCount > 0)
        #expect(snapshot.cpuProgramCounter == 0x8001)
        #expect(snapshot.mapperNumber == 0)
    }
}
