@testable import SwiftNES
import Testing

@Suite("CPU Memory Management Tests")
class MemoryManagementTests {
    
    // MARK: - RAM Mirroring

    @Test("Single write affects all mirrors")
    func testBasicMirroring() {
        let mmu = NES.CPU.MMU(usingTestMapper: true)
        
        mmu.write(0xFF, to: 0x0200)
        
        // Check each mirror 0x200 + (0x800 * n) up to 0x1FFF
        #expect(mmu.read(from: 0x0200) == 0xFF) // n = 0
        #expect(mmu.read(from: 0x0A00) == 0xFF) // n = 1
        #expect(mmu.read(from: 0x1200) == 0xFF) // n = 2
        #expect(mmu.read(from: 0x1A00) == 0xFF) // n = 3
    }

    @Test("Writing to different mirrors affects all mirrors")
    func testMirrorWriteVariations() {
        let mmu = NES.CPU.MMU(usingTestMapper: true)
        
        // Write to each mirror and verify all mirrors update
        mmu.write(0xFF, to: 0x0200)  // First mirror
        #expect(mmu.read(from: 0x0A00) == 0xFF)
        
        mmu.write(0xEE, to: 0x0A00)  // Second mirror
        #expect(mmu.read(from: 0x0200) == 0xEE)
        
        mmu.write(0xDD, to: 0x1200)  // Third mirror
        #expect(mmu.read(from: 0x0200) == 0xDD)
        
        mmu.write(0xCC, to: 0x1A00)  // Fourth mirror
        #expect(mmu.read(from: 0x0200) == 0xCC)
    }

    @Test("Writing at start/end of mirror regions")
    func testMirrorBoundaries() {
        let mmu = NES.CPU.MMU(usingTestMapper: true)
        
        // Test first byte of each mirror
        mmu.write(0xAA, to: 0x0000)
        #expect(mmu.read(from: 0x0800) == 0xAA)
        #expect(mmu.read(from: 0x1000) == 0xAA)
        #expect(mmu.read(from: 0x1800) == 0xAA)
        
        // Test last byte of each mirror
        mmu.write(0xBB, to: 0x07FF)
        #expect(mmu.read(from: 0x0FFF) == 0xBB)
        #expect(mmu.read(from: 0x17FF) == 0xBB)
        #expect(mmu.read(from: 0x1FFF) == 0xBB)
    }

    @Test("Reading/writing across mirror boundaries")
    func testCrossMirrorOperations() {
        let mmu = NES.CPU.MMU(usingTestMapper: true)
        
        // Write a pattern across mirror boundary
        for i in 0..<16 {
            mmu.write(UInt8(i), to: 0x07F8 + UInt16(i))
        }
        
        // Verify pattern wraps correctly
        for i in 0..<8 {
            #expect(mmu.read(from: 0x07F8 + UInt16(i)) == UInt8(i))
            #expect(mmu.read(from: 0x0000 + UInt16(i)) == UInt8(i + 8))
        }
    }

    @Test("RAM mirrors don't affect other memory regions")
    func testMirrorToRegionIsolation() {
        let mmu = NES.CPU.MMU(usingTestMapper: true)
        
        // Write pattern to first mirror
        mmu.write(0xAA, to: 0x0200)
        
        // Check regions just outside mirror boundaries
        #expect(mmu.read(from: 0x2000) != 0xAA, "PPU registers should not be affected")
        #expect(mmu.read(from: 0x4000) != 0xAA, "APU registers should not be affected")
        #expect(mmu.read(from: 0x4020) != 0xAA, "Cartridge space should not be affected")
        
        // Write to non-mirrored regions shouldn't affect RAM
        mmu.write(0xBB, to: 0x2000)
        #expect(mmu.read(from: 0x0200) == 0xAA, "Writing to PPU registers shouldn't affect RAM")
    }

    @Test("Memory regions are properly isolated")
    func testRegionIsolation() {
        let nes = NES(cartridge: .init(mapper: NES.Cartridge.MapperTest()))
        let mmu = nes.cpu.memoryManager
        
        // Write near region boundaries
        mmu.write(0x42, to: 0x1FFF) // End of RAM mirrors
        mmu.write(0x43, to: 0x2000) // Start of PPU registers
        mmu.write(0x44, to: 0x3FFF) // End of PPU registers
        mmu.write(0x45, to: 0x4000) // Start of APU registers (Pulse 1 control)

        // RAM keeps its value: none of the writes above leaked into it
        #expect(mmu.read(from: 0x1FFF) == 0x42)

        // The PPU write landed in PPUCTRL rather than anywhere else
        #expect(nes.ppu.registers.ctrl.rawValue == 0x43)

        // The APU write landed in Pulse 1 control ($4000 = 0x45 -> duty 1, volume 5)
        #expect(nes.apu.pulse1.dutyMode == 1)
        #expect(nes.apu.pulse1.envelope.volumeParameter == 5)
        // Write-only APU registers ($4000-$4014) return open bus ($40) on read
        #expect(mmu.read(from: 0x4000) == 0x40)
    }
    
    // MARK: - PPU Register Mapping
    
    @Test("PPU register mirroring behavior")
    func testPPURegisterMirroring() {
        let nes = NES(cartridge: .init(mapper: NES.Cartridge.MapperTest()))
        let mmu = nes.cpu.memoryManager
        
        mmu.write(0x42, to: 0x2000) // PPUCTRL
        #expect(nes.ppu.registers.ctrl.rawValue == 0x42)

        mmu.write(0x11, to: 0x2008) // First mirror
        #expect(nes.ppu.registers.ctrl.rawValue == 0x11)

        mmu.write(0x22, to: 0x2010) // Second mirror
        #expect(nes.ppu.registers.ctrl.rawValue == 0x22)

        mmu.write(0x33, to: 0x3FF8) // Last mirror
        #expect(nes.ppu.registers.ctrl.rawValue == 0x33)
    }

    @Test("PPU register individual access")
    func testPPURegisterAccess() {
        let nes = NES(cartridge: .init(mapper: NES.Cartridge.MapperTest()))
        let mmu = nes.cpu.memoryManager
        
        // TODO: - Add all PPU registers
        let statusBeforeWrite = nes.ppu.registers.status

        mmu.write(0x42, to: 0x2000) // PPUCTRL
        mmu.write(0x43, to: 0x2001) // PPUMASK
        mmu.write(0x44, to: 0x2002) // PPUSTATUS - Write should have no effect
        // ... etc

        // Each write-only register has to be checked where the value lands, not by
        // reading the address back
        #expect(nes.ppu.registers.ctrl.rawValue == 0x42)
        #expect(nes.ppu.registers.mask.rawValue == 0x43)
        #expect(nes.ppu.registers.status == statusBeforeWrite) // PPUSTATUS (0x2002) is read-only
    }
    
    // MARK: - APU Register Mapping
    
    @Test("APU register access")
    func testAPURegisterAccess() {
        let nes = NES(cartridge: .init(mapper: NES.Cartridge.MapperTest()))
        let mmu = nes.cpu.memoryManager
        
        mmu.write(0x42, to: 0x4000) // Pulse 1 control: duty 1, no halt, decay period 2
        mmu.write(0x43, to: 0x4001) // Pulse 1 sweep: disabled, period 4, shift 3

        // Write-only registers must be verified via APU state; reads return open bus ($40)
        #expect(nes.apu.pulse1.dutyMode == 1)
        #expect(nes.apu.pulse1.lengthCounter.halt == false)
        #expect(nes.apu.pulse1.envelope.constantVolume == false)
        #expect(nes.apu.pulse1.envelope.volumeParameter == 2)
        #expect(nes.apu.pulse1.sweep.enabled == false)
        #expect(nes.apu.pulse1.sweep.period == 4)
        #expect(nes.apu.pulse1.sweep.negate == false)
        #expect(nes.apu.pulse1.sweep.shift == 3)

        #expect(mmu.read(from: 0x4000) == 0x40)
        #expect(mmu.read(from: 0x4001) == 0x40)
        #expect(mmu.read(from: 0x4014) == 0x40)

        // $4015 is readable and reports active channel status
        mmu.write(0x01, to: 0x4015) // Enable Pulse 1
        mmu.write(0x08, to: 0x4003) // Load Pulse 1 length counter
        #expect(mmu.read(from: 0x4015) == 0x01)
    }
    
    // MARK: - IO Register Mapping

    @Test("Controller ports read through $4016 and $4017")
    func testControllerPortAccess() {
        let nes = NES(cartridge: .init(mapper: NES.Cartridge.MapperTest()))
        let mmu = nes.cpu.memoryManager
        nes.setInputs(playerOne: .a, playerTwo: .b)
        
        // Strobe both controllers through $4016
        mmu.write(0x01, to: 0x4016)
        mmu.write(0x00, to: 0x4016)
        
        #expect(mmu.read(from: 0x4016) == 0x41, "Player one: A held, with open bus")
        #expect(mmu.read(from: 0x4016) == 0x40, "Player one: B not held")
        #expect(mmu.read(from: 0x4017) == 0x40, "Player two: A not held")
        #expect(mmu.read(from: 0x4017) == 0x41, "Player two: B held")
    }
    
    @Test("Writes to $4017 don't strobe the controllers")
    func testControllerIgnoresFrameCounterWrites() {
        let nes = NES(cartridge: .init(mapper: NES.Cartridge.MapperTest()))
        let mmu = nes.cpu.memoryManager
        nes.setInputs(playerOne: .a, playerTwo: .a)
        
        // $4017 writes belong to the APU frame counter
        mmu.write(0x01, to: 0x4017)
        
        #expect(mmu.read(from: 0x4016) == 0x40, "Player one shouldn't have latched A")
        #expect(mmu.read(from: 0x4017) == 0x40, "Player two shouldn't have latched A")
    }
    
    // MARK: - Cartridge Mapping
    
    @Test("Basic cartridge space access")
    func testCartridgeSpaceAccess() {
        let mmu = NES.CPU.MMU(usingTestMapper: true)
        
        // Test basic read/write to cartridge space (0x4020-0xFFFF)
        mmu.write(0x42, to: 0x4020)
        mmu.write(0x42, to: 0xFFFF)
        
        #expect(mmu.read(from: 0x4020) == 0x42, "Should be able to read from cartridge space")
        #expect(mmu.read(from: 0xFFFF) == 0x42, "Should be able to access end of cartridge space")
    }

    @Test("Cartridge space boundaries")
    func testCartridgeSpaceBoundaries() {
        let nes = NES(cartridge: .init(mapper: NES.Cartridge.MapperTest()))
        let mmu = nes.cpu.memoryManager
        
        // Write at boundaries between APU/IO and cartridge space
        mmu.write(0x42, to: 0x4017) // APU frame counter
        mmu.write(0x43, to: 0x4020) // First cartridge address
        
        // $4017 reads come from player two's controller, not back from the write
        #expect(mmu.read(from: 0x4017) == 0x40, "Nothing latched, so only open bus")

        #expect(mmu.read(from: 0x4020) == 0x43, "Cartridge access should work")
    }

    @Test("Missing cartridge handling")
    func testMissingCartridge() {
        let mmu = NES.CPU.MMU() // No cartridge
        
        // Writing to cartridge space with no cartridge should have no effect
        mmu.write(0xFF, to: 0x4020)
        mmu.write(0x42, to: 0xFFFF)
        // Reading from cartridge space with no cartridge should return a default value
        let beginningOfCartridgeSpace = mmu.read(from: 0x4020)
        let endOfCartridgeSpace = mmu.read(from: 0xFFFF)
        #expect(beginningOfCartridgeSpace == 0, "Reading with no cartridge should return 0")
        #expect(endOfCartridgeSpace == 0, "Reading with no cartridge should return 0")
    }
    
    // MARK: - Game Genie

    @Test("Decodes the standard 8-character Dr. Mario code")
    func testGameGenieDecodeKnownVector() {
        let code = GameGenieCode.decode("ZEXPYGLA")
        #expect(code?.address == 0x94A7)
        #expect(code?.replacement == 0x02)
        #expect(code?.compare == 0x03)
    }

    @Test("NES exposes Game Genie enable and disable controls")
    func testGameGeniePublicControl() {
        let nes = NES(cartridge: .init(mapper: NES.Cartridge.MapperTest()))
        let mmu = nes.cpu.memoryManager
        mmu.write(0x03, to: 0x94A7)

        nes.setGameGenieCodes([
            GameGenieCode(address: 0x94A7, replacement: 0x02, compare: 0x03)
        ])
        #expect(mmu.read(from: 0x94A7) == 0x02)

        nes.setGameGenieCodes([])
        #expect(mmu.read(from: 0x94A7) == 0x03)
    }

    @Test("Game Genie replaces cartridge reads only when compare matches")
    func testGameGenieRuntimeReadReplacement() {
        let mmu = NES.CPU.MMU(usingTestMapper: true)
        mmu.write(0x03, to: 0x94A7)

        mmu.setGameGenieCodes([
            GameGenieCode(address: 0x94A7, replacement: 0x02, compare: 0x03)
        ])
        #expect(mmu.read(from: 0x94A7) == 0x02)

        mmu.setGameGenieCodes([
            GameGenieCode(address: 0x94A7, replacement: 0x01, compare: 0x04)
        ])
        #expect(mmu.read(from: 0x94A7) == 0x03)

        mmu.setGameGenieCodes([
            GameGenieCode(address: 0x94A7, replacement: 0x07)
        ])
        #expect(mmu.read(from: 0x94A7) == 0x07)

        mmu.write(0x03, to: 0x4020)
        #expect(mmu.read(from: 0x4020) == 0x03)
    }

}
